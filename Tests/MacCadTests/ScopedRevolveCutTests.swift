import AppKit
import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ScopedRevolveCutTests: XCTestCase {
    func testTwoSidedRevolveValidatesEachMagnitudeAndCombinedSweep() throws {
        for sign in [-1.0, 1.0] {
            let partial = try RevolveParameters.angularLimits(angle: sign * .pi / 3, symmetric: false, reverseAngle: .pi / 6)
            XCTAssertEqual(partial.start, -sign * .pi / 6, accuracy: 1e-14)
            XCTAssertEqual(partial.end, sign * .pi / 3, accuracy: 1e-14)
            let full = try RevolveParameters.angularLimits(angle: sign * 11 * .pi / 180, symmetric: false,
                                                          reverseAngle: 349 * .pi / 180)
            XCTAssertEqual(full.start, 0)
            XCTAssertEqual(full.end, sign * 2 * .pi)
        }
        let invalid: [(Double, Double, [ModelInputError.Field])] = [
            (0, 1, [.amount]), (-1e-7, 1, [.amount]), (1, 0, [.reverseAngle]), (1, -1, [.reverseAngle]),
            (1, 1e-7, [.reverseAngle]), (1, .nan, [.reverseAngle]), (-.pi, .pi + 1e-7, [.amount, .reverseAngle])
        ]
        for (angle, reverse, fields) in invalid {
            XCTAssertThrowsError(try RevolveParameters.angularLimits(angle: angle, symmetric: false, reverseAngle: reverse)) {
                XCTAssertEqual(($0 as? ModelInputError)?.fields, fields)
            }
        }
        let conflict = RevolveParameters(angle: .pi, axis: .sketchY, symmetric: true, reverseAngle: .pi / 2)
        let data = try JSONEncoder().encode(conflict)
        XCTAssertThrowsError(try JSONDecoder().decode(RevolveParameters.self, from: data)) {
            XCTAssertEqual(($0 as? ModelInputError)?.fields, [.reverseAngle])
        }
    }

    @MainActor func testTwoSidedRevolveGuidesAndCapsFollowSignedFormulasThroughReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try await turningProfile(in: history)
        func angles(_ forward: Int, _ reverse: Int) throws -> [DocumentParameter] {
            [.init(name: "front_sweep", kind: .angle, formula: try .init("\(forward) deg", unit: .mm)),
             .init(name: "back_sweep", kind: .angle, formula: try .init("\(reverse) deg", unit: .mm))]
        }
        try await setParameters(angles(60, 30), in: history)
        let doc = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { doc.cancelOperations() }
        doc.selectFeature(profile.id)
        doc.beginTwoSidedRevolve()
        doc.setRevolveAxisSource(.sketchY)
        doc.changeCommand { $0.amount = "front_sweep"; $0.reverseAngle = "back_sweep" }
        let limits = doc.viewportRevolveEndGuides
        XCTAssertEqual(limits.count, 8)
        // Sketch Y on XZ is world +Z. Each cap is a 2 × 7 rectangle centered at radius 8.
        func centroid(_ angle: Double) -> SIMD3<Double> { SIMD3(8 * cos(angle), 8 * sin(angle), 2.5) }
        assertDistance(try XCTUnwrap(limits.first).frame.world(Point2(8, 2.5)), centroid(-.pi / 6))
        assertDistance(try XCTUnwrap(limits.last).frame.world(Point2(8, 2.5)), centroid(.pi / 3))
        await doc.previewAndAssert()
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0.reverseAngle = "301 deg" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0.reverseAngle = "back_sweep" }
        let turn = try XCTUnwrap(doc.selectedRecord)
        XCTAssertEqual(Set(turn.expressions.map(\.field)), [.amount, .reverseAngle])
        XCTAssertEqual(InlineSolidDimension.fields(of: turn.parameters).map { $0.0 }, [.amount, .reverseAngle])
        let caps = try XCTUnwrap(turn.outputs.first?.sweepCaps)
        func check(_ body: EvaluatedBody, start: Double, end: Double, volume: Double) async throws {
            assertSolid(body.scene.properties, volume: volume)
            for (key, angle) in [(caps.start, start), (caps.end, end)] {
                let (area, point) = try await service.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, 14, accuracy: 1e-8)
                assertDistance(point, centroid(angle))
            }
        }
        let body = try doc.firstBody()
        try await check(body, start: -.pi / 6, end: .pi / 3, volume: 56 * .pi)
        doc.editFeature(turn.id)
        XCTAssertEqual(doc.command?.usesTwoSidedRevolve, true)
        XCTAssertEqual(doc.command?.amount, "front_sweep")
        XCTAssertEqual(doc.command?.reverseAngle, "back_sweep")
        doc.cancelCommand()

        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(angles(-90, 45), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Two Sides Sector.maccad")
        let saved = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(saved.parameters, .revolve(.init(angle: -.pi / 2, axis: .sketchY, reverseAngle: .pi / 4)))
        XCTAssertEqual(saved.expressions, turn.expressions)
        try await check(XCTUnwrap(reopened.versions[body.version]), start: .pi / 4, end: -.pi / 2, volume: 84 * .pi)
    }

    @MainActor func testTwoSidedRevolveMergesAFullTurnOnAOneSidedWall() async throws {
        let history = makeHistory()
        let line = SketchEntity(.line(Point2(12, 0), Point2(12, 30)))
        let profile = try await add(Feature.sketch(.init(entities: [line])), to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFeature(profile.id)
        doc.beginThinRevolve()
        doc.setRevolveAxisSource(.sketchY)
        doc.setThinWallPlacement(.left)
        doc.setRevolveDirection(.twoSides)
        doc.changeCommand { $0.amount = "-240 deg"; $0.reverseAngle = "120 deg"; $0.thinWallThickness = "2 mm" }
        XCTAssertTrue(doc.viewportRevolveEndGuides.isEmpty)
        await doc.applyAndWait()
        let turn = try XCTUnwrap(doc.selectedRecord)
        XCTAssertNil(turn.outputs.first?.sweepCaps)
        let sleeve = try doc.firstBody()
        assertSolid(sleeve.scene.properties, volume: 1320 * .pi, min: SIMD3(-12, 0, -12), max: SIMD3(12, 30, 12))
        let seam = sleeve.scene.mesh.corners.map(sleeve.scene.mesh.worldPoint)
        XCTAssertTrue(seam.contains { simd_distance($0, SIMD3(12, 30, 0)) < 1e-7 })
        doc.editFeature(turn.id)
        await doc.applyCommand { $0.reverseAngle = "30 deg" }
        let sector = try doc.firstBody()
        XCTAssertEqual(sector.version, sleeve.version)
        XCTAssertNotNil(doc.selectedRecord?.outputs.first?.sweepCaps)
        assertSolid(sector.scene.properties, volume: 990 * .pi)
    }

    @MainActor func testSymmetricRevolveSwapsDirectedCapsAndRestoresThemAfterAFullTurn() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let axis = try await referenceAxis(in: history)
        let profile = try await turningProfile(in: history)
        func angle(_ degrees: Int) throws -> DocumentParameter {
            .init(name: "sector_angle", kind: .angle, formula: try .init("\(degrees) deg", unit: .mm))
        }
        try await setParameters([angle(90)], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectFeature(profile.id)
        document.beginCommand(.revolve)
        XCTAssertEqual(document.command?.revolveSymmetric, false)
        document.setRevolveAxisSource(.referenceEdge)
        document.setRevolveAxisEdge(axis.owner, key: axis.key)
        await document.applyCommand { $0.amount = "sector_angle"; $0.revolveSymmetric = true }
        let turn = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(turn.parameters, .revolve(.init(angle: .pi / 2, axis: .referenceEdge, symmetric: true)))
        let caps = try XCTUnwrap(turn.outputs.first?.sweepCaps)
        let initial = try bodyFor(turn.id, in: document.part)
        document.editFeature(turn.id)
        XCTAssertEqual(document.command?.revolveSymmetric, true)
        XCTAssertEqual(document.command?.amount, "sector_angle")
        document.cancelCommand()

        // The reference edge is parallel to Z through x = 4. Its directed sense can vary.
        func checkSector(_ body: EvaluatedBody, positive: Bool) async throws {
            let c = sqrt(0.5)
            let sign = (axis.angle > 0) == positive ? 1.0 : -1.0
            assertSolid(body.scene.properties, volume: 28 * .pi,
                        min: SIMD3(4 + 3 * c, -5 * c, -1), max: SIMD3(9, 5 * c, 6))
            let start = try await service.frame(of: caps.start, on: body.scene.solid)
            let end = try await service.frame(of: caps.end, on: body.scene.solid)
            assertDistance(start.normal, SIMD3(-c, -sign * c, 0), accuracy: 1e-8)
            assertDistance(end.normal, SIMD3(-c, sign * c, 0), accuracy: 1e-8)
        }
        try await checkSector(initial, positive: true)
        history.open(try await history.prepareOpen(document.part.package))
        try await setParameters([angle(-90)], in: history, checkDownstream: true)
        let reversed = try bodyFor(turn.id, in: history)
        try await checkSector(reversed, positive: false)
        let support = try await service.frame(of: caps.start, on: reversed.scene.solid)
        let detail = try SketchDraft.rectangle(.zero, Point2(1, 1))
        let attached = try await add(.sketch(.init(frame: support, draft: detail)),
                                     inputs: [.face(reversed.version, caps.start)], to: history)
        try await setParameters([angle(-360)], in: history)
        let full = try bodyFor(turn.id, in: history)
        assertSolid(full.scene.properties, volume: 112 * .pi, min: SIMD3(-1, -5, -1), max: SIMD3(9, 5, 6))
        let seam = full.scene.mesh.corners.map(full.scene.mesh.worldPoint)
        XCTAssertTrue(seam.contains { simd_distance($0, SIMD3(9, 0, 6)) < 1e-7 }, "The seam must stay on the authored section.")
        XCTAssertEqual(history.current.states[attached.id]?.title, "Blocked")
        XCTAssertFalse(full.scene.mesh.faceReferences.values.contains(caps.start))
        XCTAssertFalse(full.scene.mesh.faceReferences.values.contains(caps.end))
        try await setParameters([angle(-90)], in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Centered Sector.maccad")
        assertValid(reopened, turn.id, attached.id)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == turn.id })
        XCTAssertEqual(saved.parameters, .revolve(.init(angle: -.pi / 2, axis: .referenceEdge, symmetric: true)))
        XCTAssertEqual(saved.expressions, turn.expressions)
        XCTAssertEqual(saved.outputs.first?.sweepCaps, caps)
        try await checkSector(XCTUnwrap(reopened.versions[initial.version]), positive: false)
    }

    @MainActor func testSymmetricRevolveCutsBothSidesAndPatternsInTheOriginalSketchPlane() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let seed = try await disk(at: 0, depth: 1, name: "Seed Disk", in: history)
        let copy = try await disk(at: 0, depth: 2, centerX: 24, name: "Second Disk", in: history)
        let path = try await turningProfile(in: history)
        let edge = FeatureInput.edge(axis.owner, axis.key)
        var cut = RevolveParameters(angle: axis.angle, mode: .cut, axis: .referenceEdge, symmetric: true)
        let single = Feature(.revolve(cut), inputs: [.profile(path.id), .target(seed.version), edge])
        let trial = try await prepareEdit(history, editing: single.id) { $0.manifest.features.append(single) }
        let cutDisk = try bodyFor(single.id, in: trial.result)
        assertSolid(cutDisk.scene.properties, volume: 32 * .pi)
        for y in [-1.5, 1.5] {
            let removed = try await overlapAt(SIMD3(7.7, y, 0.5), on: cutDisk.scene.solid)
            XCTAssertEqual(removed, 0, accuracy: 1e-10)
        }
        XCTAssertEqual(trial.result.active[copy.id], copy.version)

        // The second column must move along sketch X, even though the start cap is tilted 45°.
        cut.pattern = try .rectangular(.init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0))
        let recipe = Feature(.revolve(cut), inputs: [.profile(path.id), edge])
        let evaluator = PartEvaluator(geometry: geometry)
        let targets = try await evaluator.captureIntersectedProfileCutTargets(recipe, in: history.current)
        XCTAssertEqual(targets, [seed.version, copy.version])
        cut.multipleTargets = true
        let scoped = try await add(.revolve(cut), inputs: [.profile(path.id)] + targets.map(FeatureInput.target) + [edge], to: history)
        let rows = try XCTUnwrap(history.current.scopedCutRemovals[scoped.id])
        XCTAssertEqual(rows.map(\.target), targets)
        let first = try XCTUnwrap(rows.first), second = try XCTUnwrap(rows.last)
        XCTAssertEqual(first.patternDiagnostics?.positionsWithoutMaterial, [2])
        XCTAssertEqual(second.patternDiagnostics?.positionsWithoutMaterial, [1])
        XCTAssertEqual(first.removedVolume, 4 * .pi, accuracy: 1e-7)
        XCTAssertEqual(second.removedVolume, 8 * .pi, accuracy: 1e-7)
    }

    @MainActor func testThinRevolvePreviewsSignedSleevesAndReopensAnEditedWall() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let path = try await add(Feature.sketch(.init(entities: [
            SketchEntity(.line(Point2(12, 0), Point2(12, 30)))
        ])), to: history)
        func wall(_ thickness: Int) throws -> DocumentParameter {
            .init(name: "sleeve_wall", kind: .length, formula: try .init("\(thickness) mm", unit: .mm))
        }
        try await setParameters([wall(2)], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectFeature(path.id)
        document.beginThinRevolve()
        XCTAssertEqual(document.command?.usesThinWall, true)
        XCTAssertEqual(document.command?.acceptsSelectedContours, false)
        document.setRevolveAxisSource(.sketchY)
        await document.previewCommand { $0.amount = "90 deg"; $0.thinWallThickness = "sleeve_wall" }
        // The total wall is centered on radius 12, so the two radii are 11 and 13.
        assertSolid(try document.firstPreviewBody().scene.properties, volume: 360 * .pi,
                    min: SIMD3(0, 0, -13), max: SIMD3(13, 30, 0))
        await document.changeAndAssertPreview { $0.amount = "-90 deg" }
        let reversed = try document.firstPreviewBody()
        assertSolid(reversed.scene.properties, volume: 360 * .pi, min: .zero, max: SIMD3(13, 30, 13))

        await document.changeAndWait { $0.thinWallThickness = "25 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.axis])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === reversed.scene.solid)
        XCTAssertTrue(document.part.active.isEmpty)
        await document.changeAndApply { $0.amount = "360 deg"; $0.thinWallThickness = "sleeve_wall" }
        let turn = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(turn.inputs, [.profile(path.id)])
        XCTAssertEqual(turn.expressions.map(\.field), [.thinWallThickness])
        XCTAssertEqual(InlineSolidDimension.fields(of: turn.parameters).map { $0.0 }, [.amount, .thinWallThickness])
        let sleeve = try document.firstBody()
        assertSolid(sleeve.scene.properties, volume: 1440 * .pi, min: SIMD3(-13, 0, -13), max: SIMD3(13, 30, 13))
        let rim = try await sleeve.planarFace(normal: SIMD3(0, 1, 0), offset: 30, geometry: service)
        document.editFeature(turn.id)
        XCTAssertEqual(document.command?.usesThinWall, true)
        XCTAssertEqual(document.command?.thinWallThickness, "sleeve_wall")
        document.cancelCommand()

        history.open(try await history.prepareOpen(document.part.package))
        try await setParameters([wall(4)], in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Thin Sleeve.maccad")
        let saved = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(saved.parameters, .revolve(.init(angle: 2 * .pi, axis: .sketchY, thinWallThickness: 4)))
        XCTAssertEqual(saved.expressions, turn.expressions)
        let updated = try XCTUnwrap(reopened.versions[sleeve.version])
        assertSolid(updated.scene.properties, volume: 2880 * .pi, min: SIMD3(-14, 0, -14), max: SIMD3(14, 30, 14))
        let (area, _) = try await service.measure(updated.scene.solid, key: rim, kind: .area)
        XCTAssertEqual(area, 96 * .pi, accuracy: 1e-6)
    }

    @MainActor func testThinRevolvePreservesConstructionAxisAndRejectsCollapsedOrBranchedPaths() async throws {
        let history = makeHistory()
        let axis = SketchEntity(.line(.zero, Point2(0, 12)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(20, 0), radius: 4))
        let path = try await add(Feature.sketch(.init(entities: [axis, circle])), to: history)
        let conflict = RevolveParameters(angle: 2 * .pi, axisEntityId: axis.id, profileCurveIDs: [circle.id], thinWallThickness: 2)
        XCTAssertThrowsError(try conflict.validate()) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.profile])
        }
        let (torus, turn) = try await addBody(.revolve(.init(angle: 2 * .pi, axisEntityId: axis.id, thinWallThickness: 2)),
                                             inputs: [.profile(path.id)], to: history)
        // The section is an annulus of radii 3 and 5 traveling around radius 20.
        assertSolid(torus.scene.properties, volume: 640 * .pi * .pi)
        try await assertGeometryFailure("The wall must leave an opening inside the circular section.") {
            _ = try await self.prepareFeatureEdit(turn.id, in: history) {
                $0.parameters = .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id, thinWallThickness: 8))
            }
        } verify: { failure in XCTAssertEqual(failure.fields, [.thinWallThickness]) }
        let joint = Point2(12, 10)
        let branched = try await add(Feature.sketch(.init(entities: [
            SketchEntity(.line(Point2(12, 0), joint)), SketchEntity(.line(joint, Point2(12, 20))),
            SketchEntity(.line(joint, Point2(16, 10)))
        ])), to: history)
        try await assertGeometryFailure("A branched centerline has no unambiguous wall.") {
            try await self.append(Feature(.revolve(.init(angle: .pi, axis: .sketchY, thinWallThickness: 2)),
                                          inputs: [.profile(branched.id)]), to: history)
        } verify: { failure in XCTAssertEqual(failure.fields, [.profile]) }
        XCTAssertEqual(history.current.active, [torus.id: torus.version])
    }

    @MainActor func testThinRevolveCaptureAndScopedCutsUseTheSameCenteredWall() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let lower = try await disk(at: 0, depth: 1, name: "Lower Disk", in: history)
        let upper = try await disk(at: 2, depth: 2, name: "Upper Disk", in: history)
        let hubProfile = try await add(Feature.sketch(.circleDraft(Point2(4, 0), radius: 2), offset: 5), to: history)
        let hub = try await add(Feature.extrude(hubProfile.id, distance: 0.5), to: history)
        let path = try await add(Feature.sketch(.init(entities: [
            SketchEntity(.line(Point2(8, -1), Point2(8, 6)))
        ]), on: .xz), to: history)
        var cut = RevolveParameters(angle: axis.angle, mode: .cut, axis: .referenceEdge, thinWallThickness: 2)
        let edge = FeatureInput.edge(axis.owner, axis.key)
        let recipe = Feature(.revolve(cut), inputs: [.profile(path.id), edge])
        let evaluator = PartEvaluator(geometry: geometry)
        let targets = try await evaluator.captureIntersectedProfileCutTargets(recipe, in: history.current)
        XCTAssertEqual(targets, [lower.version, upper.version])
        cut.multipleTargets = true
        let finish = try await add(.revolve(cut), inputs: [.profile(path.id)] + targets.map(FeatureInput.target) + [edge], to: history)
        let removals = try XCTUnwrap(history.current.scopedCutRemovals[finish.id])
        XCTAssertEqual(removals.map(\.target), targets)
        // A quarter of the annular area between radii 3 and 5 is 4π.
        XCTAssertEqual(try XCTUnwrap(removals.first).removedVolume, 4 * .pi, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(removals.last).removedVolume, 8 * .pi, accuracy: 1e-7)
        XCTAssertEqual(try bodyFor(hub.id, in: history).scene.properties.volume, 2 * .pi, accuracy: 1e-7)
    }

    @MainActor func testTypedMCPRevolveAndHolePreviewAndApplyAsOneEdit() async throws {
        let history = makeHistory()
        let lowerProfile = try Feature.rectSketch(Point2(5, 0), Point2(20, 8), on: .xz)
        let upperProfile = try Feature.rectSketch(Point2(5, 11), Point2(20, 16), on: .xz)
        let centers = [Point2(12, 0), Point2(0, 12), Point2(-12, 0), Point2(0, -12)].map { SketchEntity(.point($0)) }
        let layout = Feature.sketch(SketchDraft(entities: centers), offset: 20, name: "Flange Hole Layout")
        try await append([lowerProfile, upperProfile, layout], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest

        let steps: [MCPServer.Object] = [
            ["command": "maccad_revolve", "as": "lower",
             "arguments": ["sketch": lowerProfile.id.description, "axis": ["type": "sketchY"],
                           "angleDegrees": 360, "name": "Lower Flange"]],
            ["command": "maccad_revolve", "as": "upper",
             "arguments": ["sketch": upperProfile.id.description, "axis": ["type": "sketchY"],
                           "angleDegrees": 360, "name": "Upper Flange"]],
            ["command": "maccad_hole",
             "arguments": ["placement": ["type": "sketchPlane", "sketch": layout.id.description,
                                         "centers": centers.map { $0.id.description }, "direction": "reverse"],
                           "diameter": 4, "depth": ["type": "throughAll"],
                           "targets": ["$upper.bodyID", "$lower.bodyID"]]]
        ]
        let plan = try MacCadModelingPlan(label: "Revolve and Drill Two Flanges", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.showsUncommittedGeometry)

        let proposed = document.displayPart
        let operations = proposed.package.manifest.features.dropFirst(baseline.features.count)
        XCTAssertEqual(operations.count, 3)
        let lower = try XCTUnwrap(operations.first)
        let upper = try XCTUnwrap(operations.dropFirst().first)
        let drilled = try XCTUnwrap(operations.last)
        let lowerStock = BodyVersion(try XCTUnwrap(lower.outputs.first?.bodyId), lower.id)
        let upperStock = BodyVersion(try XCTUnwrap(upper.outputs.first?.bodyId), upper.id)
        XCTAssertEqual(drilled.holeTargets, [upperStock, lowerStock])
        let lowerResult = try XCTUnwrap(proposed.versions[BodyVersion(lowerStock.bodyId, drilled.id)])
        let upperResult = try XCTUnwrap(proposed.versions[BodyVersion(upperStock.bodyId, drilled.id)])
        XCTAssertEqual(lowerResult.scene.properties.volume, 2872 * .pi, accuracy: 1e-6)
        XCTAssertEqual(upperResult.scene.properties.volume, 1795 * .pi, accuracy: 1e-6)
        try await captureDrilledFlangesIfRequested(lower: lowerResult, upper: upperResult)

        try document.applyModelingPlan(id: XCTUnwrap(document.modelingPlan?.id))
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.active, proposed.active)
        document.undo()
        XCTAssertTrue(document.part.active.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor private func captureDrilledFlangesIfRequested(lower: EvaluatedBody, upper: EvaluatedBody) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_MCP_REVOLVE_HOLE_SCREENSHOT"] else { return }
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([lower.scene.mesh, upper.scene.mesh], colors: [SIMD3(0.18, 0.55, 0.80), SIMD3(0.86, 0.49, 0.22)])
        var camera = Camera()
        camera.angles = Camera.angles(facing: SIMD3(1, -2, 1.9))
        camera.fit(minimum: simd_min(lower.scene.properties.minimum, upper.scene.properties.minimum),
                   maximum: simd_max(lower.scene.properties.maximum, upper.scene.properties.maximum))
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 680, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor func testDirectedReferenceEdgeCutsTwoBodiesAndLateMissPublishesNothing() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let lower = try await disk(at: 0, depth: 1, name: "Lower Disk", in: history)
        let upper = try await disk(at: 2, depth: 2, name: "Upper Disk", in: history)
        let unselected = try await disk(at: 5, depth: 0.5, name: "Unselected Disk", in: history)
        let far = try await disk(at: 1, depth: 1, centerX: 40, name: "Disjoint Disk", in: history)
        let profile = try await turningProfile(in: history)
        let baseline = history.current
        let scope = [upper.version, lower.version]
        let cut = revolve(profile.id, axis: axis, targets: scope)
        var package = baseline.package
        package.manifest.features.append(cut)
        let candidate = try await history.prepare(package, editing: cut.id)
        XCTAssertEqual(history.current.active, baseline.active)
        let evaluated = candidate.result
        let removals = try XCTUnwrap(evaluated.scopedCutRemovals[cut.id])
        XCTAssertEqual(removals.map(\.target), scope)
        XCTAssertEqual(removals[0].removedVolume, 8 * .pi, accuracy: 1e-7)
        XCTAssertEqual(removals[1].removedVolume, 4 * .pi, accuracy: 1e-7)
        XCTAssertEqual(evaluated.active[unselected.id], unselected.version)
        XCTAssertEqual(evaluated.active[axis.owner.bodyId], axis.owner)
        let record = try XCTUnwrap(evaluated.package.manifest.features.last)
        XCTAssertTrue(record.isScopedProfileCut)
        XCTAssertEqual(record.inputs.last, .edge(axis.owner, axis.key))
        XCTAssertEqual(record.outputs.map(\.bodyId), [upper.id, lower.id])
        for (source, station) in [(lower, 0.5), (upper, 3.0)] {
            let version = BodyVersion(source.id, cut.id)
            let body = try XCTUnwrap(evaluated.versions[version])
            XCTAssertEqual(evaluated.consumer(of: source.version), cut.id)
            assertDistance(evaluated.authoredPlacement(for: version).translation, baseline.authoredPlacement(for: source.version).translation)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            // Relative to the wrong datum axis (x = 0) this witness is inside radius 7.
            let removed = try await overlapAt(SIMD3(4.7, 3.94, station), on: body.scene.solid)
            let retained = try await overlapAt(SIMD3(4.7, -3.94, station), on: body.scene.solid)
            XCTAssertEqual(removed, 0, accuracy: 1e-10)
            XCTAssertEqual(retained, 0.008, accuracy: 1e-9)
        }
        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, baseline.active)
        history.redo()
        XCTAssertEqual(history.current.active, evaluated.active)

        var rejected = history.current.package
        rejected.manifest.features[rejected.manifest.features.count - 1] = revolve(profile.id, axis: axis,
                                                                                  targets: scope + [far.version], id: cut.id)
        do {
            _ = try await history.prepare(rejected, editing: cut.id)
            XCTFail("A late disjoint target accepted a partial Revolve Cut.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.fields, [.target])
            XCTAssertEqual(error.inputIndex, 2)
            XCTAssertEqual(error.kind, .noMaterialEffect)
            XCTAssertTrue(error.message.contains("Disjoint Disk"), error.message)
        }
        XCTAssertEqual(history.current.active, evaluated.active)
        let failed = try await PartEvaluator(geometry: geometry).evaluate(rejected)
        XCTAssertEqual(failed.active, baseline.active)
        XCTAssertNil(failed.scopedCutRemovals[cut.id])
        XCTAssertTrue(scope.allSatisfy { failed.consumer(of: $0) == nil })

        let reopened = try await roundTrip(history, named: "Quarter Turn Disks.maccad")
        XCTAssertEqual(reopened.active, evaluated.active)
        XCTAssertEqual(reopened.scopedCutRemovals[cut.id]?.map(\.target), scope)
    }

    @MainActor func testPatternedRevolveCaptureAndCutKeepEachTargetsActualCopyResults() async throws {
        let history = makeHistory()
        let axis = try await referenceAxis(in: history)
        let seed = try await disk(at: 0, depth: 1, name: "Seed Material", in: history)
        let copy = try await disk(at: 9, depth: 1, name: "Copy Material", in: history)
        let faceContact = try await disk(at: 6, depth: 1, name: "Face Contact Only", in: history)
        let far = try await disk(at: 0, depth: 1, centerX: 40, name: "Disjoint", in: history)
        let profile = try await turningProfile(in: history)
        let grid = try CutPattern.rectangular(.init(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 9))
        let pattern = revolve(profile.id, axis: axis, targets: [], pattern: grid)
        var hidden = history.current.package
        let copyIndex = try XCTUnwrap(hidden.manifest.bodies.firstIndex { $0.id == copy.id })
        hidden.manifest.bodies[copyIndex].visible = false
        let evaluator = PartEvaluator(geometry: geometry)
        let prefix = try await evaluator.evaluate(hidden)
        let order = try await evaluator.captureIntersectedProfileCutTargets(pattern, in: prefix)
        XCTAssertEqual(order, [seed.version, copy.version])
        XCTAssertEqual(prefix.active[faceContact.id], faceContact.version)
        XCTAssertEqual(prefix.active[far.id], far.version)
        XCTAssertFalse(prefix.visibleBodies.contains { $0.id == copy.id })

        let scoped = revolve(profile.id, axis: axis, targets: order.reversed(), pattern: grid)
        var proposed = prefix.package
        proposed.manifest.features.append(scoped)
        let result = try await evaluator.evaluate(proposed)
        let removals = try XCTUnwrap(result.scopedCutRemovals[scoped.id])
        XCTAssertEqual(removals.map(\.target), [copy.version, seed.version])
        XCTAssertEqual(removals[0].patternDiagnostics?.positionsWithoutMaterial, [1])
        XCTAssertEqual(removals[1].patternDiagnostics?.positionsWithoutMaterial, [2])
        for removal in removals { XCTAssertEqual(removal.removedVolume, 4 * .pi, accuracy: 1e-7) }
        XCTAssertNil(result.patternCutDiagnostics[scoped.id])
        XCTAssertEqual(result.active[faceContact.id], faceContact.version)

        // An existing feature ID limits capture to its historical inputs even when given the whole model.
        let recapture = revolve(profile.id, axis: axis, targets: [], pattern: grid, id: scoped.id)
        let current = try await evaluator.captureIntersectedProfileCutTargets(recapture, in: result)
        XCTAssertEqual(current, order)
    }

    @MainActor func testPatternedExtrudeScopeAndShiftedCaptureUseTheSameTool() async throws {
        let history = makeHistory()
        let seed = try await disk(at: 3, depth: 1, name: "Seed", in: history)
        let copy = try await disk(at: 3, depth: 1, centerX: 24, name: "Copy", in: history)
        let behind = try await disk(at: 0, depth: 2, name: "Behind Start", in: history)
        let profile = try await add(Feature.rectSketch(Point2(3, -1), Point2(5, 1)), to: history)
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0))
        var parameters = ExtrudeParameters(distance: 1, mode: .cut, extent: .throughAll, pattern: grid, startOffset: 2)
        let evaluator = PartEvaluator(geometry: geometry)
        let prefix = history.current
        let recipe = Feature(.extrude(parameters), inputs: [.profile(profile.id)])
        let targets = try await evaluator.captureIntersectedProfileCutTargets(recipe, in: prefix)
        XCTAssertEqual(targets, [seed.version, copy.version])
        parameters.multipleTargets = true
        let scoped = Feature(.extrude(parameters), inputs: [.profile(profile.id)] + targets.map(FeatureInput.target))
        try await append(scoped, to: history)
        let rows = try XCTUnwrap(history.current.scopedCutRemovals[scoped.id])
        XCTAssertEqual(rows[0].patternDiagnostics?.positionsWithoutMaterial, [2])
        XCTAssertEqual(rows[1].patternDiagnostics?.positionsWithoutMaterial, [1])
        for row in rows { XCTAssertEqual(row.removedVolume, 4, accuracy: 1e-8) }
        XCTAssertEqual(history.current.active[behind.id], behind.version)
    }

    @MainActor func testCaptureRejectsMoreThanSixtyFourPositiveTargets() async throws {
        let history = makeHistory()
        let seed = try await disk(at: 0, depth: 1, name: "One of Many", in: history)
        let profile = try await add(Feature.rectSketch(Point2(3, -1), Point2(5, 1)), to: history)
        var package = history.current.package
        for index in 1...64 {
            let placement = RigidTransform(translation: SIMD3(0, 0, Double(index) * 2))
            package.manifest.features.append(Feature(.bodyInstance(placement), inputs: [.target(seed.version)]))
        }
        let evaluator = PartEvaluator(geometry: geometry)
        let evaluated = try await evaluator.evaluate(package)
        XCTAssertEqual(evaluated.active.count, 65)
        let cut = Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll)), inputs: [.profile(profile.id)])
        do {
            _ = try await evaluator.captureIntersectedProfileCutTargets(cut, in: evaluated)
            XCTFail("Capture silently truncated 65 matching bodies.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertTrue(failure.message.contains("64"), failure.message)
        }
    }

    private struct Axis {
        let owner: BodyVersion
        let key: String
        let angle: Double
    }

    @MainActor private func referenceAxis(in history: PartHistory) async throws -> Axis {
        let profile = try await add(Feature.rectSketch(Point2(4, 0), Point2(5, 1), offset: -12), to: history)
        let solid = try await add(Feature.extrude(profile.id, distance: 5), to: history)
        let body = try bodyFor(solid.id, in: history)
        let key = try body.scene.mesh.edgeKey { points in
            points.count > 1 && points.allSatisfy { abs($0.x - 4) < 1e-8 && abs($0.y) < 1e-8 }
        }
        let axis = try await geometry.revolveAxis(ofEdge: key, on: body.scene.solid, in: SketchFrame(.xz))
        XCTAssertEqual(abs(axis.end.y - axis.start.y), 5, accuracy: 1e-9)
        return Axis(owner: body.version, key: key, angle: axis.end.y > axis.start.y ? .pi / 2 : -.pi / 2)
    }

    @MainActor private func turningProfile(in history: PartHistory) async throws -> Feature {
        try await add(Feature.rectSketch(Point2(7, -1), Point2(9, 6), on: .xz), to: history)
    }

    @MainActor private func disk(at z: Double, depth: Double, centerX: Double = 4, name: String,
                                 in history: PartHistory) async throws -> EvaluatedBody {
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(centerX, 0), radius: 6))])
        let profile = try await add(Feature.sketch(draft, offset: z), to: history)
        let solid = try await add(Feature.extrude(profile.id, distance: depth), to: history)
        let body = try bodyFor(solid.id, in: history)
        try await edit(history) { package in
            let slot = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == body.id })
            package.manifest.bodies[slot].name = name
        }
        return try bodyFor(solid.id, in: history)
    }

    private func revolve(_ profile: CADID, axis: Axis, targets: [BodyVersion], pattern: CutPattern? = nil,
                         id: CADID = CADID()) -> Feature {
        Feature(.revolve(.init(angle: axis.angle, mode: .cut, axis: .referenceEdge,
                               pattern: pattern, multipleTargets: !targets.isEmpty)),
                inputs: [.profile(profile)] + targets.map(FeatureInput.target) + [.edge(axis.owner, axis.key)], id: id)
    }

    @MainActor private func overlapAt(_ center: SIMD3<Double>, on solid: Solid) async throws -> Double {
        let probe = try await geometry.box(width: 0.2, depth: 0.2, height: 0.2)
        let placed = try await geometry.transform(probe, by: .init(translation: center - SIMD3(repeating: 0.1)))
        return try await geometry.overlapVolume(between: solid, and: placed)
    }
}

extension ScopedRevolveCutTests {
    func testThinWallInsideAndOutsideRespectBothClosedLoopWindings() async throws {
        let corners = [Point2.zero, Point2(40, 0), Point2(40, 30), Point2(0, 30)]
        for loop in [corners, Array(corners.reversed())] {
            let path = SketchDraft.polygon(loop)
            XCTAssertTrue(try path.thinWallPath().closed)
            for (side, area) in [(ThinWallPlacement.inside, 1200 - 34 * 24), (.outside, 46 * 36 - 1200)] {
                let face = try path.thinWallProfile(thickness: 3, placement: side)
                let plate = try await geometry.extrude(face, frame: SketchFrame(.xy), distance: 5)[0].solid
                assertSolid(try await geometry.properties(of: plate), volume: 5 * Double(area))
            }
            XCTAssertThrowsError(try path.thinWallProfile(thickness: 16, placement: .inside))
            XCTAssertThrowsError(try path.thinWallProfile(thickness: 3, placement: .left, anchor: path.entities[0].id))
        }
    }

    func testOpenThinWallFollowsAuthoredDirectionAcrossReversedSegmentsAndReordering() async throws {
        let stem = SketchEntity(.line(Point2(10, 0), Point2(10, 10)))
        let elbow = SketchEntity(.arc(center: Point2(15, 10), radius: 5, startAngle: .pi, sweep: -.pi / 2))
        let lip = SketchEntity(.line(Point2(25, 15), Point2(15, 15)))
        let path = SketchDraft(entities: [stem, elbow, lip])
        let reordered = SketchDraft(entities: [lip, stem, elbow])
        let left = try path.thinWallProfile(thickness: 2, placement: .left, anchor: stem.id)
        let right = try reordered.thinWallProfile(thickness: 2, placement: .right, anchor: lip.id)
        XCTAssertEqual(left.entities, right.entities)
        let rib = try await geometry.extrude(left, frame: SketchFrame(.xy), distance: 5)[0].solid
        assertSolid(try await geometry.properties(of: rib), volume: 5 * (40 + 6 * .pi),
                    min: SIMD3(8, 0, 0), max: SIMD3(25, 17, 5))
        XCTAssertThrowsError(try path.thinWallProfile(thickness: 2, placement: .right, anchor: CADID()))
        XCTAssertThrowsError(try path.thinWallProfile(thickness: 2, placement: .outside))
        XCTAssertThrowsError(try ExtrudeParameters(distance: 3, thinWallPlacement: .outside).validate())
        XCTAssertThrowsError(try RevolveParameters(angle: .pi, axis: .sketchX, thinWallThickness: 2, thinWallPlacement: .left).validate())
    }

    @MainActor func testThinRevolveFlipsAndPersistsTheWallDirection() async throws {
        let history = makeHistory()
        let line = SketchEntity(.line(Point2(12, 0), Point2(12, 30)))
        let path = try await add(Feature.sketch(.init(entities: [line])), to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFeature(path.id)
        doc.beginThinRevolve()
        doc.setRevolveAxisSource(.sketchY)
        XCTAssertEqual(doc.thinWallPlacementOptions, [.centered, .left, .right])
        doc.setThinWallPlacement(.left)
        let guide = try XCTUnwrap(doc.viewportThinWallGuide)
        XCTAssertEqual(guide.center, SIMD3(12, 15, 0))
        XCTAssertEqual(guide.left, SIMD3(-1, 0, 0))
        XCTAssertEqual(guide.placement, .left)
        await doc.previewCommand { $0.amount = "360 deg"; $0.thinWallThickness = "2 mm" }
        assertSolid(try doc.firstPreviewBody().scene.properties, volume: 30 * 44 * .pi)
        doc.flipThinWallPlacement()
        await doc.applyAndWait()
        let tube = try doc.firstBody()
        assertSolid(tube.scene.properties, volume: 30 * 52 * .pi)
        let turn = try XCTUnwrap(doc.selectedRecord)
        doc.editFeature(turn.id)
        XCTAssertEqual(doc.command?.thinWallAnchor, line.id)
        XCTAssertEqual(doc.command?.thinWallPlacement, .right)
        await doc.applyCommand { $0.thinWallThickness = "4 mm" }
        history.open(try await history.prepareOpen(doc.part.package))
        let reopened = try await roundTrip(history, named: "Fixed bore.maccad")
        let edited = try XCTUnwrap(reopened.versions[tube.version])
        assertSolid(edited.scene.properties, volume: 30 * 112 * .pi)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters,
                       .revolve(.init(angle: 2 * .pi, axis: .sketchY, thinWallThickness: 4,
                                      thinWallPlacement: .right, thinWallAnchor: line.id)))
    }
}

extension ScopedRevolveCutTests {
    @MainActor func testSymmetricRevolveCommandDrawsBothLimitsAndHidesTheSeamOnFullTurns() async throws {
        let history = makeHistory()
        let profile = try await turningProfile(in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFeature(profile.id)
        doc.beginSymmetricRevolve()
        doc.setRevolveAxisSource(.sketchY)
        let limits = doc.viewportRevolveEndGuides
        XCTAssertEqual(limits.count, 8)
        let first = try XCTUnwrap(limits.first).frame.world(Point2(9, 6))
        let last = try XCTUnwrap(limits.last).frame.world(Point2(9, 6))
        XCTAssertEqual(first.x, 9 / sqrt(2), accuracy: 1e-9)
        XCTAssertEqual(first.y, -9 / sqrt(2), accuracy: 1e-9)
        XCTAssertEqual(last.y, -first.y, accuracy: 1e-9)
        XCTAssertEqual(last.z, 6, accuracy: 1e-9)
        doc.changeCommand { $0.amount = "360 deg" }
        XCTAssertTrue(doc.viewportRevolveEndGuides.isEmpty)
        doc.changeCommand { $0.amount = "90 deg"; $0.revolveSymmetric = false }
        XCTAssertTrue(doc.viewportRevolveEndGuides.isEmpty)
    }
}

extension ScopedRevolveCutTests {
    func testSplittingSignedSymmetricRevolveKeepsTheFormulaAndRestoresItOnReturn() throws {
        var draft = ModelCommand(kind: .revolve, amount: "span")
            .usingParameters(["span": ParameterValue(kind: .angle, value: -.pi / 2)])
        draft.setRevolveDirection(.symmetric, unit: .mm)
        draft.setRevolveDirection(.twoSides, unit: .mm)
        let angles = try draft.revolveAngles(unit: .mm)
        XCTAssertEqual(angles.start, .pi / 4, accuracy: 1e-12)
        XCTAssertEqual(angles.end, -.pi / 4, accuracy: 1e-12)
        XCTAssertTrue(draft.amount.contains("span"))
        XCTAssertTrue(draft.reverseAngle.contains("span"))
        draft.setRevolveDirection(.symmetric, unit: .mm)
        XCTAssertEqual(draft.amount, "span")
        XCTAssertNil(try draft.revolveAngles(unit: .mm).reverse)

        var full = ModelCommand(kind: .revolve, amount: "360")
        full.setRevolveDirection(.twoSides, unit: .mm)
        let split = try full.revolveAngles(unit: .mm)
        XCTAssertEqual(split.angle, .pi, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(split.reverse), .pi, accuracy: 1e-12)
    }
}
