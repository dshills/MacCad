import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ManufacturingChecksTests: XCTestCase {
    func testNestedRingsKeepLatePinChecksWithinInterferenceBudget() async throws {
        let service = geometry, center = Point2(31, -8)
        func body(_ rings: [(Point2, Double)]) async throws -> EvaluatedBody {
            let profile = SketchDraft(entities: rings.map { SketchEntity(.circle(center: $0.0, radius: $0.1)) })
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 5)
            let scene = try await service.scene(for: XCTUnwrap(solids.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }

        // All 276 ring pairs have intersecting boxes. A late pin must
        // still be measured for both a running gap and a positive overlap.
        var rings: [EvaluatedBody] = []
        for i in 1...24 {
            let r = Double(i * 2)
            rings.append(try await body([(center, r + 1), (center, r)]))
        }
        func inspect(_ offset: Double, gap: Double) async throws -> AssemblyInterference.Report {
            let pin = try await body([(center + Point2(offset, 0), 1.5)]), parts = rings + [pin]
            return try await AssemblyInterference.check(bodies: parts, moving: Set(parts.map(\.id)),
                                                        minimumClearance: gap, using: service)
        }
        let tight = try await inspect(0.25, gap: 0.3)
        XCTAssertTrue(tight.isComplete); XCTAssertTrue(tight.overlaps.isEmpty)
        XCTAssertEqual(tight.shortfalls.count, 1)
        XCTAssertEqual(try XCTUnwrap(tight.shortfalls.first).distance, 0.25, accuracy: 1e-6)
        let collision = try await inspect(0.75, gap: 0)
        XCTAssertTrue(collision.isComplete); XCTAssertEqual(collision.overlaps.count, 1)
        XCTAssertEqual(collision.overlaps.first?.firstBodyID, rings.first?.id)
    }

    @MainActor func testFDMUsesEachPlacedBodyBaseAndFindsOnlyPositiveNativeInterference() async throws {
        let service = geometry
        let (history, stem, _) = try await makeStockHistory(size: Point2(4, 4), thickness: 6, geometry: service)
        let crown = try await add(Feature.rectSketch(Point2(-4, -2), Point2(8, 6), offset: 5), to: history)
        let join = try await add(Feature.extrude(crown.id, distance: 2, mode: .join, extraInputs: [.target(stem.version)]), to: history)
        let joined = try bodyFor(join.id, in: history)
        _ = try await add(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(0, 0, 12))), inputs: [.target(joined.version)], to: history)
        let (_, first) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(30, 0), thickness: 4)
        let (_, second) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(32, 0), thickness: 4)
        let (_, touching) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(36, 0), thickness: 4)
        let firstID = try bodyFor(first.id, in: history).id, hiddenID = try bodyFor(second.id, in: history).id
        let touchingID = try bodyFor(touching.id, in: history).id
        XCTAssertTrue(try history.setBodyVisibility(false, for: [hiddenID]))
        let base = history.current
        let report = try await ManufacturingChecks.evaluate(base, settings: .defaults(for: .fdm), using: service)
        XCTAssertTrue(report.isComplete, report.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(report.evaluationID, base.evaluationID)
        XCTAssertEqual(report.documentID, base.package.manifest.documentId)
        XCTAssertEqual(report.revision, base.package.manifest.revision)
        XCTAssertGreaterThan(report.trianglesChecked, 0)
        let support = report.findings.filter { $0.kind == .fdmOverhang }
        XCTAssertEqual(support.count, 1)
        let overhang = try XCTUnwrap(support.first)
        XCTAssertEqual(overhang.bodyIDs, [stem.id])
        XCTAssertEqual(try XCTUnwrap(overhang.measuredValue), 80, accuracy: 1e-6)
        let overlaps = report.findings.filter { $0.kind == .interference }
        XCTAssertEqual(overlaps.count, 1)
        let overlap = try XCTUnwrap(overlaps.first)
        XCTAssertEqual(Set(overlap.bodyIDs), [firstID, hiddenID])
        XCTAssertFalse(overlap.bodyIDs.contains(touchingID))
        XCTAssertEqual(try XCTUnwrap(overlap.measuredValue), 32, accuracy: 1e-7)
        let placed = try XCTUnwrap(base.assembledBodies.first { $0.id == stem.id })
        let partial = try ManufacturingChecks.supportFacets(in: placed.scene.mesh, minimumZ: placed.scene.properties.minimum.z,
                                                            overhangNormal: -sin(.pi / 4), budget: 1)
        XCTAssertEqual(partial.trianglesChecked, 1); XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(history.current.package.manifest, base.package.manifest)
    }

    @MainActor func testOverhangAngleIsMeasuredFromTheBuildPlane() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 5, geometry: service)
        // The base now faces down at 40° above the bed and one side at 50°.
        _ = try await add(.transform(.init(rotation: SIMD3(40 * Double.pi / 180, 0, 0), translation: .zero)),
                          inputs: [.target(stock.version)], to: history)
        for (angle, area) in [(30.0, 0.0), (45, 100), (60, 150)] {
            var settings = ManufacturingChecks.Settings.defaults(for: .fdm)
            settings.overhangAngle = angle
            let report = try await ManufacturingChecks.evaluate(history.current, settings: settings, using: service)
            let measured = report.findings.first { $0.kind == .fdmOverhang }?.measuredValue ?? 0
            XCTAssertEqual(measured, area, accuracy: 1e-4, "\(angle)°")
        }
    }

    @MainActor func testThinWallScreenMeasuresTheWholeCenteredOrTwoSidedStock() async throws {
        let service = geometry
        let (history, _, centered) = try await makeStockHistory(size: Point2(10, 10), thickness: 0.5, direction: .symmetric, geometry: service)
        let sketch = try await add(Feature.rectSketch(Point2(20, 0), Point2(30, 10)), to: history)
        let split = try await add(.extrude(.init(distance: 0.4, direction: .twoSides, reverseDistance: 0.3)),
                                  inputs: [.profile(sketch.id)], to: history)
        let found = try ManufacturingChecks.authoredScreen(history.current, minimumWall: 1.2)
            .filter { $0.kind == .extrusionThickness }
        XCTAssertEqual(found.count, 2)
        let first = try XCTUnwrap(found.first { $0.featureID == centered.id })
        XCTAssertEqual(first.measuredValue, 0.5)
        XCTAssertEqual(first.correction?.value, 1.2)
        let second = try XCTUnwrap(found.first { $0.featureID == split.id })
        XCTAssertEqual(try XCTUnwrap(second.measuredValue), 0.7, accuracy: 1e-12)
        XCTAssertNil(second.correction)
        XCTAssertTrue(try ManufacturingChecks.authoredScreen(history.current, minimumWall: 0.5).isEmpty)
    }

    @MainActor func testCNCPreviewChangesOneNamedFieldAndRechecksNativeBodies() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let definitions = try [parameter("pilot", 2.5), parameter("drill_depth", 12)]
        try await setParameters(definitions, in: history)
        let top = try await stock.topFace(at: 16, geometry: service)
        let hole = try await add(.hole(.init(frame: top.frame, center: local(SIMD3(18, 20, 16), in: top.frame),
                                            diameter: 2.5, depth: .blind(12))),
                                 inputs: [.target(stock.version), .face(stock.version, top.key)],
                                 expressions: [try formula(.diameter, "pilot"), try formula(.blindDepth, "drill_depth")], to: history)
        let drilled = try bodyFor(hole.id, in: history)
        let (_, witness) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(70, 0), thickness: 2.5)
        try await edit(history, editing: witness.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == witness.id })
            package.manifest.features[index].expressions = [try formula(.amount, "pilot")]
        }
        var settings = ManufacturingChecks.Settings.defaults(for: .cnc)
        settings.toolDiameter = 4
        let base = history.current
        let report = try await ManufacturingChecks.evaluate(base, settings: settings, using: service)
        let diameter = try XCTUnwrap(report.findings.first { $0.kind == .holeDiameter && $0.featureID == hole.id })
        let reach = try XCTUnwrap(report.findings.first { $0.kind == .holeReach && $0.featureID == hole.id })
        XCTAssertEqual(try XCTUnwrap(diameter.measuredValue), 2.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(reach.measuredValue), 4.8, accuracy: 1e-12)
        let preview = try await history.prepareManufacturingCorrection(in: report, findingID: diameter.id)
        XCTAssertEqual(preview.findingID, diameter.id); XCTAssertEqual(preview.reportID, report.id)
        XCTAssertEqual(history.current.package.manifest, base.package.manifest)
        let candidate = preview.candidate.result
        XCTAssertEqual(candidate.active, base.active)
        let corrected = try bodyFor(hole.id, in: candidate), expectedLoss = Double.pi * (2 * 2 - 1.25 * 1.25) * 12
        XCTAssertEqual(drilled.scene.properties.volume - corrected.scene.properties.volume, expectedLoss, accuracy: 1e-6)
        let correctedFeature = try XCTUnwrap(candidate.package.manifest.features.first { $0.id == hole.id })
        XCTAssertEqual(correctedFeature.expressions.map(\.field), [.blindDepth])
        XCTAssertEqual(candidate.package.manifest.parameters, definitions)
        XCTAssertEqual(try bodyFor(witness.id, in: candidate).scene.properties.volume, 40, accuracy: 1e-7)
        XCTAssertFalse(preview.updatedReport.findings.contains { $0.id == diameter.id || $0.id == reach.id })
        try history.commit(preview.candidate)
        XCTAssertEqual(history.current.package.manifest.revision, base.package.manifest.revision + 1)
        do {
            _ = try await history.prepareManufacturingCorrection(in: report, findingID: diameter.id)
            XCTFail("A report from an older model must not prepare a correction.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Run Manufacturing Checks again"))
        }
        history.undo()
        XCTAssertEqual(try bodyFor(hole.id, in: history).scene.properties.volume, drilled.scene.properties.volume, accuracy: 1e-7)
        history.redo()
        let reopened = try await roundTrip(history, named: "Corrected machining pilot.maccad")
        XCTAssertEqual(reopened.active, candidate.active)
        XCTAssertEqual(try bodyFor(hole.id, in: reopened).scene.properties.volume, corrected.scene.properties.volume, accuracy: 1e-7)
    }

    @MainActor func testFittedWallAndClearanceChecksAndFailedHoleCorrectionKeepHistory() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 15), thickness: 8, geometry: service)
        let fit = try await add(.fittedPart(.init(kind: .enclosure, clearance: 0.05, thickness: 0.6)),
                                inputs: [.target(stock.version)], to: history)
        let shaped = try bodyFor(fit.id, in: history)
        let report = try await ManufacturingChecks.evaluate(history.current, settings: .defaults(for: .fdm), using: service)
        let wall = try XCTUnwrap(report.findings.first { $0.kind == .fittedWall && $0.featureID == fit.id })
        let clearance = try XCTUnwrap(report.findings.first { $0.kind == .fittedClearance && $0.featureID == fit.id })
        XCTAssertEqual(try XCTUnwrap(wall.measuredValue), 0.6, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(clearance.measuredValue), 0.05, accuracy: 1e-12)
        XCTAssertEqual(wall.bodyIDs, [shaped.id])
        let correction = try await history.prepareManufacturingCorrection(in: report, findingID: clearance.id)
        let after = try bodyFor(fit.id, in: correction.candidate.result)
        XCTAssertEqual(after.version, shaped.version)
        let gap = try await service.clearance(between: stock.scene.solid, and: after.scene.solid)
        XCTAssertEqual(gap.distance, 0.3, accuracy: 1e-7)

        let (machining, workpiece, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let top = try await workpiece.topFace(at: 10, geometry: service)
        let preset = HolePreset(size: .m3, kind: .tapDrill)
        let hole = try await add(.hole(.init(frame: top.frame, center: local(SIMD3(20, 15, 10), in: top.frame),
                                            diameter: preset.diameter, depth: .throughAll,
                                            entrance: .counterbore(diameter: 5.5, depth: 2), preset: preset)),
                                 inputs: [.target(workpiece.version), .face(workpiece.version, top.key)], to: machining)
        let before = machining.current
        var cnc = ManufacturingChecks.Settings.defaults(for: .cnc)
        cnc.toolDiameter = 8
        let impossible = try await ManufacturingChecks.evaluate(before, settings: cnc, using: service)
        let smaller = try XCTUnwrap(impossible.findings.first { $0.kind == .holeDiameter && $0.featureID == hole.id })
        do {
            _ = try await machining.prepareManufacturingCorrection(in: impossible, findingID: smaller.id)
            XCTFail("A shaft diameter larger than its counterbore must not produce a candidate.")
        } catch {}
        XCTAssertEqual(machining.current.package.manifest, before.package.manifest)
        cnc.toolDiameter = 4
        let possible = try await ManufacturingChecks.evaluate(before, settings: cnc, using: service)
        let expandable = try XCTUnwrap(possible.findings.first { $0.kind == .holeDiameter && $0.featureID == hole.id })
        let cleared = try await machining.prepareManufacturingCorrection(in: possible, findingID: expandable.id)
        let feature = try XCTUnwrap(cleared.candidate.result.package.manifest.features.first { $0.id == hole.id })
        guard case .hole(let corrected) = feature.parameters else { return XCTFail("Expected Hole.") }
        XCTAssertNil(corrected.preset); XCTAssertEqual(corrected.diameter, 4)
        XCTAssertEqual(corrected.entrance, .counterbore(diameter: 5.5, depth: 2))
    }

    @MainActor func testLaserProvesAxialThroughCutsAndFlagsTiltedAndCounterboredStock() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 3, geometry: service)
        let slotDraft = try await add(Feature.rectSketch(Point2(8, 8), Point2(14, 11)), to: history)
        let cut = try await add(.extrude(.init(distance: 3, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(slotDraft.id), .target(stock.version)], to: history)
        let slotted = try bodyFor(cut.id, in: history), top = try await slotted.topFace(at: 3, geometry: service)
        let hole = try await add(.hole(.init(frame: top.frame, center: local(SIMD3(27, 21, 3), in: top.frame),
                                            diameter: 4, depth: .throughAll)),
                                 inputs: [.target(slotted.version), .face(slotted.version, top.key)], to: history)
        let axial = history.current, laser = ManufacturingChecks.Settings.defaults(for: .laser)
        let verified = try await ManufacturingChecks.evaluate(axial, settings: laser, using: service)
        XCTAssertTrue(verified.isComplete, verified.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(Set(verified.laserVerifiedBodyIDs), [stock.id])
        XCTAssertFalse(verified.findings.contains { $0.kind == .laserProfileUnverified })
        let through = try bodyFor(hole.id, in: history)
        _ = try await add(.transform(.init(rotation: SIMD3(5 * Double.pi / 180, 0, 0), translation: .zero)),
                          inputs: [.target(through.version)], to: history)
        let tilted = try await ManufacturingChecks.evaluate(history.current, settings: laser, using: service)
        XCTAssertTrue(tilted.laserVerifiedBodyIDs.isEmpty)
        XCTAssertTrue(tilted.findings.contains { $0.kind == .laserProfileUnverified && $0.bodyIDs == [stock.id] })
        history.open(axial)
        let face = try await through.topFace(at: 3, geometry: service)
        _ = try await add(.hole(.init(frame: face.frame, center: local(SIMD3(42, 20, 3), in: face.frame),
                                      diameter: 4, depth: .throughAll, entrance: .counterbore(diameter: 7, depth: 1))),
                          inputs: [.target(through.version), .face(through.version, face.key)], to: history)
        let stepped = try await ManufacturingChecks.evaluate(history.current, settings: laser, using: service)
        XCTAssertTrue(stepped.laserVerifiedBodyIDs.isEmpty)
        XCTAssertTrue(stepped.findings.contains { $0.kind == .laserProfileUnverified })
    }

    @MainActor func testLaserUsesTheAuthoredCutAxisAndCurrentSheetOrientation() async throws {
        let service = geometry
        let (history, sideways, _) = try await makeStockHistory(size: Point2(32, 24), thickness: 3, plane: .xz, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(9, 8), Point2(14, 12), on: .xz), to: history)
        let cut = try await add(.extrude(.init(distance: 3, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(sideways.version)], to: history)
        let trimmed = try bodyFor(cut.id, in: history), settings = ManufacturingChecks.Settings.defaults(for: .laser)
        let lateral = try await ManufacturingChecks.evaluate(history.current, settings: settings, using: service)
        XCTAssertTrue(lateral.laserVerifiedBodyIDs.isEmpty)
        _ = try await add(.transform(.init(rotation: SIMD3(-Double.pi / 2, 0, 0), translation: SIMD3(38, 14, 5))),
                          inputs: [.target(trimmed.version)], to: history)
        let upright = try await ManufacturingChecks.evaluate(history.current, settings: settings, using: service)
        XCTAssertEqual(Set(upright.laserVerifiedBodyIDs), [sideways.id])
        XCTAssertFalse(upright.findings.contains { $0.kind == .laserProfileUnverified })
    }

    @MainActor func testLaserDoesNotCertifyIdenticalCapOpeningsSeparatedByAnInteriorWeb() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(30, 20), thickness: 3, geometry: service)
        let firstProfile = try await add(Feature.rectSketch(Point2(10, 8), Point2(16, 13), offset: 1), to: history)
        let firstCut = try await add(.extrude(.init(distance: 3, direction: .reverse, mode: .cut, extent: .throughAll)),
                                     inputs: [.profile(firstProfile.id), .target(stock.version)], to: history)
        let firstBody = try bodyFor(firstCut.id, in: history)
        let secondProfile = try await add(Feature.rectSketch(Point2(10, 8), Point2(16, 13), offset: 2), to: history)
        let secondCut = try await add(.extrude(.init(distance: 3, mode: .cut, extent: .throughAll)),
                                      inputs: [.profile(secondProfile.id), .target(firstBody.version)], to: history)
        let body = try bodyFor(secondCut.id, in: history)
        XCTAssertEqual(body.scene.properties.volume, 30 * 20 * 3 - 2 * 30, accuracy: 1e-6)
        let scan = try await ManufacturingChecks.evaluate(history.current, settings: .defaults(for: .laser), using: service)
        XCTAssertTrue(scan.isComplete, scan.incompleteReasons.joined(separator: "\n"))
        XCTAssertTrue(scan.laserVerifiedBodyIDs.isEmpty)
        XCTAssertTrue(scan.findings.contains { $0.kind == .laserProfileUnverified && $0.bodyIDs == [stock.id] })
    }

    @MainActor func testNativeManufacturingPanelRevealsHiddenStockAndAppliesOneCurrentCorrection() async throws {
        let service = geometry
        let (history, stock, feature) = try await makeStockHistory(size: Point2(20, 10), thickness: 0.8, geometry: service)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [stock.id]))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let initial = document.part
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.beginManufacturingChecks()
        XCTAssertNotNil(document.manufacturingChecksEditorID)
        let fdm = ManufacturingChecks.Settings.defaults(for: .fdm)
        await (try XCTUnwrap(document.runManufacturingChecks(fdm))).value
        let report = try XCTUnwrap(document.manufacturingChecksReport, document.error ?? "")
        let thickness = try XCTUnwrap(report.findings.first { $0.kind == .extrusionThickness })
        XCTAssertEqual(thickness.featureID, feature.id)
        document.selectManufacturingFinding(thickness.id)
        XCTAssertEqual(document.manufacturingHighlightedBodyIDs, [stock.id])
        XCTAssertEqual(document.visibleGeometry.map(\.id), [stock.id])
        XCTAssertEqual(document.part.package.manifest, initial.package.manifest)
        await (try XCTUnwrap(document.previewManufacturingCorrection())).value
        XCTAssertTrue(document.canApplyManufacturingCorrection, document.error ?? "")
        XCTAssertTrue(document.showsManufacturingCorrection)
        XCTAssertEqual(try XCTUnwrap(document.displayPart.assembledBodies.first).scene.properties.maximum.z, 1.2, accuracy: 1e-7)
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 0.8, accuracy: 1e-7)
        document.showCurrentManufacturingGeometry()
        XCTAssertFalse(document.showsManufacturingCorrection)
        XCTAssertEqual(document.part.package.manifest, initial.package.manifest)
        document.showManufacturingCorrectionPreview()
        XCTAssertTrue(document.showsManufacturingCorrection)

        await (try XCTUnwrap(document.runManufacturingChecks(.defaults(for: .laser)))).value
        XCTAssertFalse(document.canApplyManufacturingCorrection)
        document.applyManufacturingCorrection()
        XCTAssertEqual(document.part.package.manifest, initial.package.manifest)
        document.cancelManufacturingChecks()
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.part.package.manifest, initial.package.manifest)

        document.beginManufacturingChecks()
        await (try XCTUnwrap(document.runManufacturingChecks(fdm))).value
        let current = try XCTUnwrap(document.manufacturingChecksReport?.findings.first { $0.kind == .extrusionThickness })
        document.selectManufacturingFinding(current.id)
        await (try XCTUnwrap(document.previewManufacturingCorrection())).value
        XCTAssertTrue(document.canApplyManufacturingCorrection, document.error ?? "")
        document.applyManufacturingCorrection()
        XCTAssertNil(document.manufacturingChecksEditorID)
        XCTAssertEqual(document.part.package.manifest.revision, initial.package.manifest.revision + 1)
        XCTAssertEqual(try document.firstBody().id, stock.id)
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 1.2, accuracy: 1e-7)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 0.8, accuracy: 1e-7)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
    }

    private func parameter(_ name: String, _ value: Double) throws -> DocumentParameter {
        try .init(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
    }

    private func formula(_ field: ModelInputError.Field, _ name: String) throws -> FeatureExpression {
        try .init(field: field, formula: .init(name, unit: .mm))
    }

    private func local(_ start: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
        let offset = start - frame.origin
        return Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
    }
}

extension ManufacturingChecksTests {
    // MOD-113/115/116. Offset consumes clearance even with matching sizes.
    func testJournalLimitsAndMachiningStation() async throws {
        let service = geometry
        func body(_ offset: Double, _ radii: [Double]) async throws -> EvaluatedBody {
            let profile = SketchDraft(entities:radii.map { SketchEntity(.circle(center:[offset,0],radius:$0)) })
            let solids = try await service.extrude(profile,frame:SketchFrame(.xy),distance:5)
            let scene = try await service.scene(for:XCTUnwrap(solids.first?.solid))
            return .init(version:BodyVersion(CADID(),CADID()),scene:scene)
        }
        let pin = try await body(0,[4]), sleeve = try await body(0.02,[6,4.03])
        let limits = JournalReview.Limits(pin:pin.id,sleeve:sleeve.id,pinToleranceMM:0.01,boreToleranceMM:0.01,
                                          positionMM:0.01,minimumEngagementMM:6,maximumPlayMM:0.06)
        let fit = try JournalReview.inspect(limits,bodies:[pin,sleeve])
        XCTAssertEqual(fit.offsetMM,0.02,accuracy:1e-6)
        XCTAssertEqual(fit.minimumRadialMM,-0.01,accuracy:1e-6)
        XCTAssertEqual(fit.maximumRadialMM,0.07,accuracy:1e-6)
        XCTAssertEqual(fit.issues.count,4)
        XCTAssertNil(fit.suggestedBoreMM)
        // MOD-113. The exact feasible boundary must survive roundoff in the
        // measured offset. Reusing a land must not reuse another case's limits.
        var boundary = limits
        boundary.minimumEngagementMM = 5
        boundary.maximumPlayMM = 0.08
        var loose = boundary
        loose.positionMM = 0
        let batch = try JournalReview.inspect([boundary,loose,limits],bodies:[sleeve,pin])
        XCTAssertEqual(try XCTUnwrap(batch[0].suggestedBoreMM),8.08,accuracy:1e-7)
        XCTAssertTrue(batch[1].issues.isEmpty)
        XCTAssertEqual(batch[2].issues,fit.issues)
        var job = FactoryProgram(body:pin.id,blank:.init(diameter:12,length:5),origin:.zero,
                                 operations:[.init(name:"Journal",station:"Turn",seconds:1,
                                                   cut:.init(kind:.turn,start:[4,0,0],end:[4,0,5]))])
        job.operations[0].verifyEndDiameter = true
        XCTAssertTrue(job.designIssues([pin]).isEmpty)
        let half = SketchDraft(entities:[
            SketchEntity(.arc(center:.zero,radius:4,startAngle:0,sweep:.pi)),
            SketchEntity(.line([-4,0],[4,0]))])
        let pieces = try await service.extrude(half,frame:SketchFrame(.xy),distance:5)
        let halfScene = try await service.scene(for:XCTUnwrap(pieces.first?.solid))
        let flat = EvaluatedBody(version:pin.version,scene:halfScene)
        XCTAssertEqual(job.designIssues([flat]).first?.code,"designDiameter")
        job.operations[0].cut?.end.x = 4.1
        XCTAssertEqual(job.designIssues([pin]).first?.availableMM,8)
        job.origin.z = 1
        XCTAssertEqual(job.designIssues([pin]).first?.code,"designDiameter")
        XCTAssertNil(job.designIssues([pin]).first?.availableMM)
    }
}
