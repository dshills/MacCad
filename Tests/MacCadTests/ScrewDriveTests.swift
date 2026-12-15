import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore
import MacCadPersistence

final class ScrewDriveTests: XCTestCase {
    @MainActor func testMCPDrivePlanBindsOriginalHardwareAfterPlacementAndTurnsOnThePlacedAxis() async throws {
        let history = makeHistory(geometry: geometry)
        let (shaft, nut) = try await makePair(in: history)
        let origin = SIMD3<Double>(20, 10, 30)
        let move = try await add(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: origin)),
                                 inputs: [.target(shaft.version)], to: history)
        let placed = try bodyFor(move.id, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        func stage(_ target: Double) async throws {
            let steps: [MacCadMCP.Object] = [
                ["command": "maccad_list_screw_drives", "as": "stock", "arguments": MacCadMCP.Object()],
                ["command": "maccad_create_screw_drive", "as": "feed", "arguments": [
                    "name": "Cross feed", "shaftBodyID": "$stock.availablePairs.0.shaftBodyID",
                    "nutBodyID": "$stock.availablePairs.0.nutBodyID"]],
                ["command": "maccad_set_motion", "arguments": ["motionID": "$feed", "target": target]],
                ["command": "maccad_list_screw_drives", "arguments": MacCadMCP.Object()]
            ]
            let plan = try MacCadModelingPlan(label: "Cross feed", objects: steps)
            try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
            try await waitUntil(iterations: 1000) { document.modelingPlan?.phase != .preparing }
        }
        try await stage(3 * .pi)
        XCTAssertEqual(document.modelingPlan?.phase, .failed)
        XCTAssertTrue(document.modelingPlan?.issue?.contains("Step 3") == true, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        try await stage(.pi / 2)
        let ready = try XCTUnwrap(document.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Drive did not preview") }
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual((ready.results.last?["availablePairs"] as? [MacCadMCP.Object])?.count, 0)
        try document.applyModelingPlan(id: ready.id)
        XCTAssertEqual(document.assemblyMotionScrewDrives.first?.shaft.version, shaft.version)
        try verifyTurn(in: document.part, shaft: placed.version, nut: nut.version,
                       startingShaft: placed, startingNut: nut, origin: origin)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        XCTAssertTrue(document.assemblyMotionScrewDrives.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        await assertDiscardRecovery(document)
    }

    func testDecimalPitchCentersNutOnlyAtTheWholePitchBoundary() throws {
        let nut = try MatchingNutParameters(length: 4, radialClearance: 0.04)
        func travel(_ length: Double) throws -> ScrewDrive.Travel {
            let screw = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 0.8,
                                                starts: 1, hand: .right, length: length)
            return try ScrewDrive.Travel(screw: screw, nut: nut)
        }
        let centered = try travel(5.6)
        XCTAssertEqual(centered.neutralPosition, 0.8, accuracy: 1e-12)
        XCTAssertEqual(centered.minimumAngle, -2 * .pi, accuracy: 1e-12)
        XCTAssertEqual(centered.maximumAngle, 2 * .pi, accuracy: 1e-12)
        XCTAssertEqual(try travel(5.6 - 1e-8).neutralPosition, 0)
    }

    func testAsymmetricScrewTravelUsesPitchPhaseAndThreadHand() throws {
        let nut = try MatchingNutParameters(length: 10, radialClearance: 0.1)
        let cases: [(hand: LeadScrewHand, minimum: Double, maximum: Double,
                     startPosition: Double, endPosition: Double, positionAt45Degrees: Double)] = [
            (.right, -225, 90, 7, 0, 1),
            (.left, -90, 225, 0, 7, 3)
        ]
        for sample in cases {
            let screw = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 8, pitch: 2,
                                                starts: 4, hand: sample.hand, length: 17)
            let travel = try ScrewDrive.Travel(screw: screw, nut: nut)
            XCTAssertEqual(travel.hand, sample.hand)
            XCTAssertEqual(travel.pitch, 2, accuracy: 1e-12)
            XCTAssertEqual(travel.lead, 8, accuracy: 1e-12)
            XCTAssertEqual(travel.maximumTravel, 7, accuracy: 1e-12)
            XCTAssertEqual(travel.neutralPosition, 2, accuracy: 1e-12)
            XCTAssertEqual(travel.minimumAngle, sample.minimum * .pi / 180, accuracy: 1e-12)
            XCTAssertEqual(travel.maximumAngle, sample.maximum * .pi / 180, accuracy: 1e-12)
            XCTAssertEqual(try travel.nutPosition(for: travel.minimumAngle), sample.startPosition, accuracy: 1e-12)
            XCTAssertEqual(try travel.nutPosition(for: travel.maximumAngle), sample.endPosition, accuracy: 1e-12)
            XCTAssertEqual(try travel.nutPosition(for: .pi / 4), sample.positionAt45Degrees, accuracy: 1e-12)
            XCTAssertThrowsError(try travel.nutPosition(for: travel.minimumAngle - 0.01))
            XCTAssertThrowsError(try travel.nutPosition(for: travel.maximumAngle + 0.01))
            XCTAssertThrowsError(try travel.nutPosition(for: .infinity))
        }
    }

    @MainActor func testScrewDrivePreservesNativePoseThroughReopenInsertionAndAtomicDetach() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let (shaft, nut) = try await makePair(in: history)
        let shaftOrigin = SIMD3<Double>(20, 10, 30)
        let move = try await add(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: shaftOrigin)),
                                  inputs: [.target(shaft.version)], to: history)
        let movedShaft = try bodyFor(move.id, in: history)
        let authored = history.current
        let drive = try makeDrive(shaft: shaft, nut: nut)
        let travel = try drive.travel(in: authored)
        XCTAssertEqual(travel.minimumAngle, -2 * .pi, accuracy: 1e-12)
        XCTAssertEqual(travel.maximumAngle, 2 * .pi, accuracy: 1e-12)
        XCTAssertEqual(try travel.nutPosition(for: 0), 1, accuracy: 1e-12)

        let initial = try await history.prepareAssemblyConfiguration(.init(joints: [], drives: [drive]))
        XCTAssertEqual(history.current.package.manifest, authored.package.manifest)
        try history.commit(initial)
        let settled = history.current
        let turned = try drive.withAngle(.pi / 2)
        let moved = try await history.prepareAssemblyConfiguration(.init(joints: [], drives: [turned]))
        XCTAssertEqual(history.current.package.manifest, settled.package.manifest)
        try history.commit(moved)
        XCTAssertEqual(history.current.package.manifest.revision, settled.package.manifest.revision + 1)
        XCTAssertEqual(history.current.package.manifest.features, authored.package.manifest.features)
        try verifyTurn(in: history.current, shaft: movedShaft.version, nut: nut.version,
                       startingShaft: movedShaft, startingNut: nut, origin: shaftOrigin)

        let committed = history.current
        do {
            let outside = try drive.withAngle(2 * .pi + 0.1)
            _ = try await history.prepareAssemblyConfiguration(.init(joints: [], drives: [outside]))
            XCTFail("A saved drive must keep the full nut on the modeled shaft.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        do {
            let competing = try ScrewDrive(name: "Competing drive", shaft: drive.shaft, nut: drive.nut)
            _ = try await history.prepareAssemblyConfiguration(.init(joints: [], drives: [turned, competing]))
            XCTFail("A second drive cannot own the same shaft and nut.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertEqual(history.current.package.manifest, committed.package.manifest)

        history.undo()
        XCTAssertEqual(history.current.package.manifest.screwDrives, [drive])
        history.redo()
        XCTAssertEqual(history.current.package.manifest.screwDrives, [turned])
        let reopened = try await roundTrip(history, named: "Feed Screw.maccad")
        XCTAssertEqual(reopened.package.manifest.screwDrives, [turned])
        try verifyTurn(in: reopened, shaft: movedShaft.version, nut: nut.version,
                       startingShaft: movedShaft, startingNut: nut, origin: shaftOrigin)

        let destination = makeHistory(geometry: service)
        let empty = destination.current.package.manifest
        do {
            _ = try await destination.prepareNativeInsertion(reopened, selection: .body(shaft.id))
            XCTFail("The shaft endpoint alone cannot carry the saved screw drive.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertEqual(destination.current.package.manifest, empty)
        try destination.commit(await destination.prepareNativeInsertion(reopened, selection: .all))
        let inserted = destination.current
        let copied = try XCTUnwrap(inserted.package.manifest.screwDrives.first)
        XCTAssertEqual(inserted.package.manifest.screwDrives.count, 1)
        XCTAssertEqual(copied.angle, turned.angle, accuracy: 1e-12)
        XCTAssertNotEqual(copied.id, turned.id)
        XCTAssertNotEqual(copied.shaft.bodyID, turned.shaft.bodyID)
        XCTAssertNotEqual(copied.nut.bodyID, turned.nut.bodyID)
        XCTAssertNotEqual(copied.shaft.featureID, turned.shaft.featureID)
        XCTAssertNotEqual(copied.nut.featureID, turned.nut.featureID)
        XCTAssertEqual(inserted.states[copied.shaft.featureID], .valid)
        XCTAssertEqual(inserted.states[copied.nut.featureID], .valid)
        try verifyTurn(in: inserted, shaft: XCTUnwrap(inserted.active[copied.shaft.bodyID]),
                       nut: XCTUnwrap(inserted.active[copied.nut.bodyID]),
                       startingShaft: movedShaft, startingNut: nut, origin: shaftOrigin)

        let beforeDetach = history.current
        let detached = try await history.prepareAssemblyDetach(drive.id)
        XCTAssertEqual(history.current.package.manifest, beforeDetach.package.manifest)
        try history.commit(detached)
        let detachedPart = history.current
        XCTAssertEqual(detachedPart.package.manifest.revision, beforeDetach.package.manifest.revision + 1)
        XCTAssertTrue(detachedPart.package.manifest.screwDrives.isEmpty)
        XCTAssertTrue(detachedPart.assembly.screwDriveDiagnostics.isEmpty)
        let added = Array(detachedPart.package.manifest.features.dropFirst(beforeDetach.package.manifest.features.count))
        XCTAssertEqual(added.count, 2)
        let outputs = added.compactMap { feature -> CADID? in
            guard case .transform = feature.parameters, feature.outputs.count == 1,
                  let output = feature.outputs.first, output.disposition == .update else { return nil }
            return output.bodyId
        }
        XCTAssertEqual(Set(outputs), [shaft.id, nut.id])
        try verifyTurn(in: detachedPart, shaft: XCTUnwrap(detachedPart.active[shaft.id]), nut: XCTUnwrap(detachedPart.active[nut.id]),
                       startingShaft: movedShaft, startingNut: nut, origin: shaftOrigin)

        history.undo()
        XCTAssertEqual(history.current.package.manifest.screwDrives, [turned])
        XCTAssertEqual(history.current.package.manifest.features, beforeDetach.package.manifest.features)
        XCTAssertEqual(history.current.active, beforeDetach.active)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.features, detachedPart.package.manifest.features)
        XCTAssertTrue(history.current.package.manifest.screwDrives.isEmpty)
    }

    @MainActor func testFittedPartFollowsScrewSpinAndBrokenTravelRemainsRepairable() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let definition = try ParameterFormula("shaft_length", unit: .mm)
        try await setParameters([.init(name: "shaft_length", kind: .length, formula: .init("7 mm", unit: .mm))], in: history)
        let (shaft, nut) = try await makePair(in: history, lengthExpression: .init(field: .threadLength, formula: definition))
        let fitFeature = try await add(.fittedPart(.init(kind: .bracket, clearance: 1, thickness: 1)),
                                        inputs: [.target(shaft.version)], to: history)
        let fit = try bodyFor(fitFeature.id, in: history)
        let (_, mountFeature) = try await makeStock(in: history, size: Point2(4, 3), origin: Point2(20, 0), thickness: 2)
        let mount = try bodyFor(mountFeature.id, in: history)
        let drive = try makeDrive(shaft: shaft, nut: nut)
        try history.commit(await history.prepareAssemblyConfiguration(.init(drives: [drive])))
        let rest = try XCTUnwrap(history.current.fittedPartPlacement(for: fitFeature.id))

        let turned = try drive.withAngle(.pi / 3)
        let configuration = AssemblyConfiguration(drives: [turned])
        try history.commit(await history.prepareAssemblyConfiguration(configuration))
        let moving = history.current
        let follow = try XCTUnwrap(moving.fittedPartPlacement(for: fitFeature.id))
        let spin = simd_quatd(angle: .pi / 3, axis: SIMD3(0, 0, 1))
        let marker = SIMD3<Double>(1, 3, 2)
        assertDistance(follow.point(marker), spin.act(rest.point(marker)), accuracy: 1e-7)
        XCTAssertGreaterThan(simd_distance(follow.point(marker), rest.point(marker)), 1)
        let posedFit = try XCTUnwrap(moving.assembledBody(fit.version))
        XCTAssertEqual(posedFit.scene.properties.solidCount, 1)
        XCTAssertEqual(posedFit.scene.properties.volume, fit.scene.properties.volume, accuracy: 1e-6)
        XCTAssertEqual(AssemblyJoint.movingBodies(for: turned, with: configuration, in: moving), [shaft.id, nut.id, fit.id])

        let mountFace = try await mount.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let shaftFace = try await shaft.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: service)
        let competing = try AssemblyJoint(name: "Mount shaft", kind: .fixed,
                                          parent: .init(bodyID: mount.id, faceKey: mountFace),
                                          child: .init(bodyID: shaft.id, faceKey: shaftFace))
        let conflict = try await AssemblyJoint.solve([competing], drives: [turned], in: moving, using: service)
        let conflictMessage = try XCTUnwrap(conflict.screwDriveDiagnostics[turned.id])
        XCTAssertTrue(conflictMessage.contains("rooted shaft"), conflictMessage)
        XCTAssertNil(conflict.placements[shaft.id])
        do {
            _ = try await history.prepareAssemblyConfiguration(.init(joints: [competing], drives: [turned]))
            XCTFail("A screw drive's rotating shaft must remain a root.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("screw drive"), error.localizedDescription)
        }
        XCTAssertEqual(history.current.package.manifest, moving.package.manifest)

        let farNut = try await nut.planarFace(normal: SIMD3(0, 0, 1), offset: 5, geometry: service)
        let bottomMount = try await mount.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: service)
        let parentAnchor = try await AssemblyJoint.Anchor(bodyID: nut.id, faceKey: farNut).capturingClocking(for: nut, using: service)
        let childAnchor = try await AssemblyJoint.Anchor(bodyID: mount.id, faceKey: bottomMount).capturingClocking(for: mount, using: service)
        let nutJoint = try AssemblyJoint(name: "Mount follows nut", kind: .fixed, parent: parentAnchor, child: childAnchor)
        let parked = AssemblyConfiguration(joints: [nutJoint], drives: [drive])
        try history.commit(await history.prepareAssemblyConfiguration(parked))
        let reference = try XCTUnwrap(history.current.assembledBody(mount.version))
        let connected = AssemblyConfiguration(joints: [nutJoint], drives: [turned])
        try history.commit(await history.prepareAssemblyConfiguration(connected))
        let connectedPart = history.current
        let translated = try XCTUnwrap(connectedPart.assembledBody(mount.version))
        let shift = translated.scene.properties.minimum - reference.scene.properties.minimum
        assertDistance(shift, SIMD3(0, 0, -1.0 / 6), accuracy: 1e-6)
        XCTAssertEqual(AssemblyJoint.movingBodies(for: turned, with: connected, in: connectedPart), [shaft.id, nut.id, fit.id, mount.id])

        var shortened = connectedPart.package
        shortened.manifest.setParameters([.init(name: "shaft_length", kind: .length, formula: try .init("6 mm", unit: .mm))])
        let proposal = try await history.prepareParameterEdit(shortened)
        XCTAssertEqual(history.current.package.manifest, connectedPart.package.manifest)
        XCTAssertEqual(proposal.result.states[shaft.version.featureId], .valid)
        XCTAssertEqual(proposal.result.states[nut.version.featureId], .valid)
        XCTAssertEqual(proposal.result.states[fitFeature.id]?.title, "Blocked")
        XCTAssertNotNil(proposal.result.versions[fit.version])
        XCTAssertTrue(proposal.downstreamProblems.contains { $0.id == turned.id && $0.isFailure })
        try history.commit(proposal)
        let reopened = try await roundTrip(history, named: "Shortened Feed Screw.maccad")
        XCTAssertEqual(reopened.package.manifest.screwDrives, [turned])
        let diagnosis = try XCTUnwrap(reopened.assembly.screwDriveDiagnostics[turned.id])
        XCTAssertTrue(diagnosis.contains("past the modeled shaft"), diagnosis)
        let document = try await openDocument(copyOf: reopened.package, geometry: geometry)
        defer { document.cancelOperations() }
        XCTAssertTrue(document.exportScope().problems.contains { $0.contains(turned.name) && $0.contains(diagnosis) })
        document.toggleStudio()
        try document.saveCameraView(named: "Broken feed screw")
        let view = try XCTUnwrap(document.part.package.manifest.savedCameraViews.last)
        do {
            _ = try await StudioShots.prepare(document, views: [view.id], variants: [])
            XCTFail("A shot list must not publish the fallback pose of a broken assembly.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("assembly relationships"), error.localizedDescription)
        }
        XCTAssertNil(reopened.assembly.placements[shaft.id])
        XCTAssertNil(reopened.assembly.placements[nut.id])
        XCTAssertNil(reopened.assembledBody(fit.version))
        XCTAssertNotNil(reopened.assembly.diagnostics[nutJoint.id])
        do {
            _ = try await history.prepareAssemblyDetach(turned.id)
            XCTFail("A drive without a valid posed result cannot detach at that pose.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        let repaired = try turned.withAngle(-.pi / 3)
        try history.commit(await history.prepareAssemblyConfiguration(.init(joints: [nutJoint], drives: [repaired])))
        XCTAssertEqual(history.current.package.manifest.screwDrives, [repaired])
        XCTAssertTrue(history.current.assembly.screwDriveDiagnostics.isEmpty)
        XCTAssertTrue(history.current.assembly.diagnostics.isEmpty)
        XCTAssertNotNil(history.current.assembledBody(fit.version))
    }

    @MainActor private func makePair(in history: PartHistory, lengthExpression: FeatureExpression? = nil) async throws
        -> (shaft: EvaluatedBody, nut: EvaluatedBody) {
        let parameters = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                                 starts: 1, hand: .right, length: 7)
        let screw = try await add(.leadScrew(parameters), inputs: [], expressions: lengthExpression.map { [$0] } ?? [], to: history)
        let shaft = try bodyFor(screw.id, in: history)
        let nut = try await add(.matchingNut(.init(length: 5, radialClearance: 0.05)),
                                inputs: [.target(shaft.version)], to: history)
        return (shaft, try bodyFor(nut.id, in: history))
    }

    private func makeDrive(shaft: EvaluatedBody, nut: EvaluatedBody) throws -> ScrewDrive {
        try ScrewDrive(name: "Feed screw", shaft: .init(bodyID: shaft.id, featureID: shaft.version.featureId),
                       nut: .init(bodyID: nut.id, featureID: nut.version.featureId))
    }

    @MainActor func testNativeScrewDriveEditorPreviewsTravelAndAppliesOnlyTheCurrentDraft() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let (shaft, nut) = try await makePair(in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectBody(nut.id)
        XCTAssertEqual(CommandSearch.Command.matching("Screw Drive", in: document).first, .screwDrive)
        document.beginScrewDrive(for: nut.id)
        XCTAssertNotNil(document.assemblyMotionEditorID)
        try await waitUntil(iterations: 6000) { !document.isWorking }
        let pair = try XCTUnwrap(ScrewDrive.availablePairs(in: document.part).first)
        XCTAssertEqual(pair.shaft.bodyID, shaft.id)
        XCTAssertEqual(pair.nut.bodyID, nut.id)
        let drive = try ScrewDrive(name: "Feed drive", shaft: pair.shaft, nut: pair.nut)
        let neutral = AssemblyConfiguration(joints: [], drives: [drive])
        let moved = AssemblyConfiguration(joints: [], drives: [try drive.withAngle(.pi / 2)])
        let original = document.part.package.manifest

        document.previewAssemblyMotion(neutral)
        try await waitUntil(iterations: 6000) { !document.isWorking }
        XCTAssertTrue(document.canApplyAssemblyMotion(neutral), document.error ?? "")
        XCTAssertFalse(document.canApplyAssemblyMotion(moved))
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first { $0.id == nut.id }).scene.properties.minimum.z, 1, accuracy: 1e-6)
        document.cancelAssemblyMotion()
        XCTAssertEqual(document.part.package.manifest, original)
        let canceledNut = try XCTUnwrap(document.visibleGeometry.first { $0.id == nut.id })
        assertDistance(canceledNut.scene.properties.minimum, nut.scene.properties.minimum, accuracy: 1e-7)

        document.beginScrewDrive(for: nut.id)
        try await waitUntil(iterations: 6000) { !document.isWorking }
        document.previewAssemblyMotion(moved)
        try await waitUntil(iterations: 6000) { !document.isWorking }
        XCTAssertTrue(document.canApplyAssemblyMotion(moved), document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, original)
        document.checkAssemblyTravel(drive.id, configuration: moved)
        try await waitUntil(iterations: 8000) { !document.isWorking }
        XCTAssertNil(document.error)
        let samples = document.assemblyMotionTravel
        XCTAssertEqual(samples.count, 5)
        XCTAssertEqual(samples.map(\.value), (0...4).map { Double($0) * .pi / 8 })
        for sample in samples {
            XCTAssertEqual(sample.report, AssemblyInterference.Report(), "Unexpected interference at \(sample.value) radians")
        }
        document.applyAssemblyMotion()
        XCTAssertEqual(document.assemblyMotionScrewDrives, moved.drives)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        let drivenNut = try XCTUnwrap(document.part.assembledBody(nut.version))
        XCTAssertEqual(drivenNut.scene.properties.minimum.z, 0.75, accuracy: 1e-6)

        let file = try temporaryFolder().appendingPathComponent("Driven feed screw.maccad")
        await document.saveAndAssert(to: file)
        let saved = try await NativePackage.open(file)
        XCTAssertEqual(saved.manifest.screwDrives, moved.drives)
    }

    private func verifyTurn(in part: PartEvaluation, shaft: BodyVersion, nut: BodyVersion,
                            startingShaft: EvaluatedBody, startingNut: EvaluatedBody, origin: SIMD3<Double>) throws {
        XCTAssertTrue(part.assembly.screwDriveDiagnostics.isEmpty)
        XCTAssertEqual(part.assembledBodies.count, 2)
        for (version, starting, minX, maxX) in [(shaft, startingShaft, origin.x, origin.x + 7),
                                                (nut, startingNut, origin.x + 0.75, origin.x + 5.75)] {
            let placed = try XCTUnwrap(part.assembledBody(version)).scene.properties
            XCTAssertEqual(placed.solidCount, 1)
            XCTAssertEqual(placed.volume, starting.scene.properties.volume, accuracy: 1e-5)
            XCTAssertEqual(placed.minimum.x, minX, accuracy: 1e-6)
            XCTAssertEqual(placed.maximum.x, maxX, accuracy: 1e-6)
        }
        let shaftPose = part.resolvedPlacement(for: shaft)
        let nutPose = part.resolvedPlacement(for: nut)
        let point = SIMD3<Double>(2, 1, 3)
        assertDistance(shaftPose.point(.zero), origin, accuracy: 1e-7)
        assertDistance(shaftPose.point(point), origin + SIMD3(3, 2, 1), accuracy: 1e-7)
        assertDistance(nutPose.point(.zero), origin + SIMD3(0.75, 0, 0), accuracy: 1e-7)
        assertDistance(nutPose.rotation.act(point), SIMD3(3, 1, -2), accuracy: 1e-7)
    }
}
