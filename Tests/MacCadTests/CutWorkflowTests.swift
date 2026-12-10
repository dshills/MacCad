import CryptoKit
import Foundation
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import XCTest
import simd
@testable import MacCad

final class CutWorkflowTests: XCTestCase {
    private var geometry: GeometryService {
        GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    }

    func testPositionedCircleHasEditableCenterAndRadius() throws {
        var draft = SketchDraft()
        let id = try draft.positionedCircle(center: Point2(12, -5), radius: 2.5)
        let initial = try SketchSolver().solve(draft)
        XCTAssertEqual(initial.status, .fullyConstrained)
        XCTAssertEqual(initial.sketch.point(SketchRef(id, .center)), Point2(12, -5))
        draft.constraints[0].value = .point(Point2(16, 8))
        draft.constraints[1].value = .scalar(3.25)
        let edited = try SketchSolver().solve(draft)
        XCTAssertEqual(edited.status, .fullyConstrained)
        let circle = try XCTUnwrap(edited.sketch.entities.first)
        guard case .circle(let center, let radius) = circle.curve else { return XCTFail("Expected a circle.") }
        XCTAssertEqual(circle.id, id)
        XCTAssertEqual(center.x, 16, accuracy: 1e-5)
        XCTAssertEqual(center.y, 8, accuracy: 1e-5)
        XCTAssertEqual(radius, 3.25, accuracy: 1e-5)
    }

    func testDimensionedSlotKeepsItsSemicirclesAndTangentSidesWhenEdited() throws {
        let solver = SketchSolver()
        for axis in SketchDraft.SlotAxis.allCases {
            var draft = SketchDraft()
            let dimensions = try draft.positionedSlot(firstCenter: Point2(10, 12), centerDistance: 25,
                                                      radius: 4, axis: axis)
            let initial = try solver.solve(draft)
            XCTAssertEqual(initial.status, .fullyConstrained)
            XCTAssertEqual(initial.degreesOfFreedom, 0)
            var edit = initial.sketch
            let position = Point2(14, 16)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.anchor })].value = .point(position)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.centerDistance })].value = .scalar(18)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.radius })].value = .scalar(3)
            let solved = try solver.solve(edit)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.sketch.entities.map(\.id), initial.sketch.entities.map(\.id))
            XCTAssertEqual(solved.sketch.entities.filter(\.construction).count, 1)
            let outline = solved.sketch.entities.filter { !$0.construction }.map(\.curve)
            XCTAssertEqual(outline.count, 4)
            let direction = axis == .horizontal ? Point2(1, 0) : Point2(0, 1)
            let expectedCenters = [position, position + 18 * direction]
            let caps = outline.filter { $0.kind == .arc }
            XCTAssertEqual(caps.count, 2)
            for cap in caps {
                guard case .arc(let center, let radius, _, let sweep) = cap else { return XCTFail("Expected a round cap.") }
                XCTAssertTrue(expectedCenters.contains { simd_distance($0, center) < 1e-7 })
                XCTAssertEqual(radius, 3, accuracy: 1e-7)
                XCTAssertEqual(sweep, .pi, accuracy: 1e-7)
            }
            for (index, curve) in outline.enumerated() {
                let joint = try XCTUnwrap(curve.point(.end))
                let next = try XCTUnwrap(outline[(index + 1) % outline.count].point(.start))
                XCTAssertLessThan(simd_distance(joint, next), 1e-7)
                if case .line(let start, let end) = curve {
                    XCTAssertEqual(simd_length(end - start), 18, accuracy: 1e-7)
                    let center = try XCTUnwrap(outline[(index + 1) % outline.count].point(.center))
                    XCTAssertEqual(simd_dot(end - start, next - center), 0, accuracy: 1e-6)
                }
            }
        }
    }

    @MainActor
    func testNamedSlotWidthRebuildsBothCutsAndReopensWithTheOriginalBody() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        func definition(_ width: Double) throws -> DocumentParameter {
            DocumentParameter(name: "slot_width", kind: .length, formula: try ParameterFormula("\(width) mm", unit: .mm))
        }
        var draft = SketchDraft()
        let dimensions = try draft.positionedSlot(firstCenter: Point2(10, 12), centerDistance: 25,
                                                  radius: 4, axis: .horizontal)
        let slot = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                           expressions: [.init(field: .sketchDimension(.scalar(dimensions.radius)),
                                               formula: try ParameterFormula("slot_width / 2", unit: .mm))])
        var setup = history.current.package
        setup.manifest.setParameters([try definition(8)])
        setup.manifest.features.append(slot)
        try history.commit(try await history.prepare(setup, editing: slot.id))

        let grid = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 15)
        let cut = Feature(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))),
                          inputs: [.profile(slot.id), .target(stock.version)])
        try await append(cut, to: history)
        func volume(width: Double) -> Double {
            (2_400 - 2 * (25 * width + Double.pi * pow(width / 2, 2))) * 8
        }
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, volume(width: 8), accuracy: 0.001)

        var edit = history.current.package
        edit.manifest.setParameters([try definition(10)])
        let prepared = try await history.prepare(edit)
        XCTAssertTrue(prepared.downstreamProblems.isEmpty)
        XCTAssertEqual(history.current.active[stock.id]?.featureId, cut.id)
        try history.commit(prepared)
        let newVolume = volume(width: 10)
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, newVolume, accuracy: 0.001)
        history.undo()
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, volume(width: 8), accuracy: 0.001)
        history.redo()

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("Mounting Slots.maccad")
        try await NativePackage.save(history.current.package, to: path)
        let reopened = try await history.prepareOpen(NativePackage.open(path))
        let body = try XCTUnwrap(reopened.bodies.first)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.scene.properties.volume, newVolume, accuracy: 0.001)
        XCTAssertEqual(reopened.sketches[slot.id]?.solution.status, .fullyConstrained)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == slot.id }?.expressions, slot.expressions)
    }

    @MainActor
    func testPatternedReverseThroughAllStartsAtTheOffsetInsideStock() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let seed = Point2(14, 20)
        let columnSpacing = 28.0
        let copy = seed + Point2(columnSpacing, 0)
        var draft = SketchDraft()
        try draft.positionedCircle(center: seed, radius: 2)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: columnSpacing, rowSpacing: 0)
        func parameters(start: Double) -> Feature.Parameters {
            .extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .throughAll,
                           pattern: .rectangular(grid), startOffset: start))
        }
        let cut = Feature(parameters(start: 4), inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let version = BodyVersion(stock.id, cut.id)

        func checkPockets(_ result: PartEvaluation, start: Double) throws {
            XCTAssertEqual(result.active[stock.id], version)
            XCTAssertEqual(result.patternCutDiagnostics[cut.id]?.positionsWithoutMaterial, [])
            let solid = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(solid.scene.properties.volume, 19_200 - 2 * 4 * .pi * start, accuracy: 1e-7)
            for center in [seed, copy] {
                let opening = try holeRim(in: solid, center: center, height: 0)
                let floor = try holeRim(in: solid, center: center, height: start)
                XCTAssertNotEqual(opening, floor)
            }
        }
        try checkPockets(history.current, start: 4)

        var revised = history.current.package
        let index = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == cut.id })
        revised.manifest.features[index].parameters = parameters(start: 6)
        try history.commit(try await history.prepare(revised, editing: cut.id))
        try checkPockets(history.current, start: 6)
        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: saved)))
        XCTAssertEqual(reopened.package.manifest.features[index].parameters, parameters(start: 6))
        try checkPockets(reopened, start: 6)
    }

    @MainActor
    func testThinWallToFaceUsesOffsetForTheStartAndRejectsAReversedRange() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (support, _) = try await makeStock(in: history, thickness: 8)
        let face = try await Self.topFace(of: support, at: 8, geometry: service)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(80, 20), radius: 4)
        let path = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(path, to: history)
        func parameters(start: Double) -> Feature.Parameters {
            .extrude(.init(distance: 1, extent: .toFace, thinWallThickness: 2, startOffset: start))
        }
        let sweep = Feature(parameters(start: 3), inputs: [.profile(path.id), .face(support.version, face.key)])
        try await append(sweep, to: history)
        let spacer = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == sweep.id })
        XCTAssertEqual(spacer.scene.properties.minimum.z, 3, accuracy: 1e-7)
        XCTAssertEqual(spacer.scene.properties.maximum.z, 8, accuracy: 1e-7)
        XCTAssertEqual(spacer.scene.properties.volume, 80 * .pi, accuracy: 1e-7)

        var revised = history.current.package
        let index = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == sweep.id })
        revised.manifest.features[index].parameters = parameters(start: 6)
        try history.commit(try await history.prepare(revised, editing: sweep.id))
        let shorter = try XCTUnwrap(history.current.versions[spacer.version])
        XCTAssertEqual(history.current.active[spacer.id], spacer.version)
        XCTAssertEqual(history.current.active[support.id], support.version)
        XCTAssertEqual(shorter.scene.properties.minimum.z, 6, accuracy: 1e-7)
        XCTAssertEqual(shorter.scene.properties.maximum.z, 8, accuracy: 1e-7)
        XCTAssertEqual(shorter.scene.properties.volume, 32 * .pi, accuracy: 1e-7)

        let committed = history.current.package.manifest
        revised = history.current.package
        revised.manifest.features[index].parameters = parameters(start: 9)
        do {
            _ = try await history.prepare(revised, editing: sweep.id)
            XCTFail("To Face should reject a start plane beyond the selected end face.")
        } catch let failure as GeometryFailure {
            XCTAssertTrue(failure.fields.contains(.support), failure.message)
        }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[spacer.version]?.scene.solid === shorter.scene.solid)
    }

    @MainActor
    func testCircularJoinPreservesTheAddedVolumeAtTheMinimumSweep() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        var sketch = SketchDraft()
        try sketch.positionedCircle(center: Point2(35, 20), radius: 2)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: sketch)), inputs: [.datum(.xy)])
        try await append(profile, to: history)

        let sweep = 0.000001
        let chord = 20 * sin(sweep / 12)
        let addedAreaPerStep = 8 * asin(chord / 4) + chord * sqrt(16 - chord * chord) / 2
        // At this sweep, earlier discs change the adjacent-disc sum by less than the volume tolerance.
        let expected = 19_200 + 3 * (4 * .pi + 6 * addedAreaPerStep)
        for sign in [1.0, -1] {
            let layout = try CircularCutPattern(count: 7, center: Point2(25, 20), sweep: sign * sweep)
            let join = Feature(.extrude(.init(distance: 4, mode: .join, pattern: .circular(layout), startOffset: 7)),
                               inputs: [.profile(profile.id), .target(stock.version)])
            let version = BodyVersion(stock.id, join.id)
            var package = history.current.package
            package.manifest.features.append(join)
            let proposed = try await history.prepare(package, editing: join.id)
            let joined = try XCTUnwrap(proposed.result.versions[version])
            XCTAssertEqual(proposed.result.active[stock.id], version)
            XCTAssertEqual(joined.scene.properties.solidCount, 1)
            XCTAssertEqual(joined.scene.properties.volume, expected, accuracy: 1e-7)
        }
    }

    @MainActor
    func testCircularJoinToFaceFollowsTheSignedSweepAndReplaysItsRims() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        var stopDraft = SketchDraft()
        try stopDraft.rectangle(Point2(70, 0), Point2(82, 12))
        let stop = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: stopDraft)), inputs: [.datum(.xy)])
        try await append(stop, to: history)
        let stopSweep = Feature(.extrude(.init(distance: 15)), inputs: [.profile(stop.id)])
        try await append(stopSweep, to: history)
        let support = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stopSweep.id })
        let end = try await Self.topFace(of: support, at: 15, geometry: service)

        let centers = [Point2(42, 20), Point2(30, 8), Point2(18, 20)]
        var draft = SketchDraft()
        try draft.positionedCircle(center: centers[0], radius: 2)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let pattern = try CircularCutPattern(count: 3, center: Point2(30, 20), sweep: -.pi)
        let join = Feature(.extrude(.init(distance: 8, mode: .join, extent: .toFace,
                                          pattern: .circular(pattern), startOffset: 6)),
                           inputs: [.profile(profile.id), .target(stock.version), .face(support.version, end.key)])
        try await append(join, to: history)
        let version = BodyVersion(stock.id, join.id)

        func verify(_ result: PartEvaluation, height: Double) throws -> [String] {
            XCTAssertEqual(result.active[stock.id], version)
            XCTAssertEqual(result.active[support.id], support.version)
            XCTAssertNil(result.patternCutDiagnostics[join.id])
            let body = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(body.scene.properties.volume, 19_200 + 12 * .pi * (height - 8), accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.maximum.z, height, accuracy: 1e-7)
            return try centers.map { try holeRim(in: body, center: $0, height: height) }
        }

        let rims = try verify(history.current, height: 15)
        XCTAssertEqual(Set(rims).count, centers.count)
        var taller = history.current.package
        let stopIndex = try XCTUnwrap(taller.manifest.features.firstIndex { $0.id == stopSweep.id })
        taller.manifest.features[stopIndex].parameters = .extrude(.init(distance: 17))
        let replay = try await history.prepare(taller, editing: stopSweep.id)
        XCTAssertTrue(replay.downstreamProblems.isEmpty)
        try history.commit(replay)
        XCTAssertEqual(try verify(history.current, height: 17), rims)

        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: saved)))
        XCTAssertEqual(try verify(reopened, height: 17), rims)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters, join.parameters)

        let committed = history.current.package.manifest
        let committedSolid = try XCTUnwrap(history.current.versions[version]?.scene.solid)
        let detached = try CircularCutPattern(count: 3, center: Point2(15, 20), sweep: -.pi)
        var rejected = history.current.package
        let joinIndex = try XCTUnwrap(rejected.manifest.features.firstIndex { $0.id == join.id })
        rejected.manifest.features[joinIndex].parameters = .extrude(.init(
            distance: 8, mode: .join, extent: .toFace, pattern: .circular(detached), startOffset: 6))
        do {
            _ = try await history.prepare(rejected, editing: join.id)
            XCTFail("Join should reject detached bosses.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
        }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[version]?.scene.solid === committedSolid)

        rejected.manifest.features[joinIndex].inputs = [.profile(profile.id), .target(stock.version)]
        rejected.manifest.features[joinIndex].parameters = .extrude(.init(
            distance: 1, mode: .join, pattern: .circular(pattern), startOffset: 6))
        do {
            _ = try await history.prepare(rejected, editing: join.id)
            XCTFail("Patterned Join should reject bosses that only occupy existing stock.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
        }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[version]?.scene.solid === committedSolid)
    }

    @MainActor
    func testThroughGridReplaysAfterStockChangeAndKeepsPatternEdgeReferences() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, extrusion) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(10, 12), radius: 2)
        let sketch = Feature(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)])
        try await append(sketch, to: history)
        let pattern = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 16, rowSpacing: 12)
        let cut = Feature(.extrude(.init(distance: 2, direction: .reverse, mode: .cut, extent: .throughAll, pattern: .rectangular(pattern))),
                          inputs: [.profile(sketch.id), .target(stock.version)])
        try await append(cut, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(drilled.id, stock.id)
        XCTAssertEqual(drilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 8, accuracy: 0.001)
        let rim = try holeRim(in: drilled, center: Point2(42, 24), height: 8)
        let chamfer = Feature(.chamfer(0.3), inputs: [.target(drilled.version), .edge(drilled.version, rim)])
        try await append(chamfer, to: history)
        let firstOutput = try XCTUnwrap(history.current.bodies.first)
        XCTAssertLessThan(firstOutput.scene.properties.volume, drilled.scene.properties.volume)

        var edited = history.current.package
        edited.manifest.features[1].parameters = .extrude(.init(distance: 20))
        let change = try await history.prepare(edited, editing: extrusion.id)
        XCTAssertTrue(change.downstreamProblems.isEmpty, change.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(change)
        let tallerDrilled = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(tallerDrilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 20, accuracy: 0.001)
        XCTAssertEqual(try holeRim(in: tallerDrilled, center: Point2(42, 24), height: 20), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)

        edited = history.current.package
        let widerGrid = try RectangularCutPattern(columns: 3, rows: 3, columnSpacing: 16, rowSpacing: 12)
        edited.manifest.features[3].parameters = .extrude(.init(distance: 2, direction: .reverse, mode: .cut,
                                                               extent: .throughAll, pattern: .rectangular(widerGrid)))
        let gridChange = try await history.prepare(edited, editing: cut.id)
        XCTAssertTrue(gridChange.downstreamProblems.isEmpty, gridChange.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(gridChange)
        let expanded = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(expanded.scene.properties.volume, (2400 - 9 * .pi * 4) * 20, accuracy: 0.001)
        XCTAssertEqual(try holeRim(in: expanded, center: Point2(42, 24), height: 20), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Hole Pattern.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(url).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[chamfer.id], .valid)
        XCTAssertEqual(document.part.bodies.first?.id, stock.id)
        document.selectFeature(cut.id)
        document.editSelected()
        XCTAssertEqual(document.command?.extent, .throughAll)
        XCTAssertEqual(document.command?.patternKind, .rectangular)
        XCTAssertEqual(document.command?.patternRows, "3")
        XCTAssertEqual(document.command?.patternColumns, "3")
    }

    @MainActor
    func testSemicircularCutCopiesRetainTheirOwnLongitudinalEdges() async throws {
        let service = geometry
        let frame = SketchFrame(.xy)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        func id(_ index: Int) throws -> CADID {
            try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-0000-0000-00000000000\(index)\"".utf8))
        }

        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let largerGrid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pivot = Point2(20, 20)
        let circle = try CircularCutPattern(count: 2, center: pivot, sweep: .pi / 2)
        let largerCircle = try CircularCutPattern(count: 3, center: pivot, sweep: .pi)
        // These rim keys were captured before the endpoint fix. The original
        // naming remains valid on each pattern's second cutout.
        let patterns: [(name: String, initial: CutPattern, expanded: CutPattern, corners: [Point2], legacyRim: String)] = [
            ("Rectangular", .rectangular(grid), .rectangular(largerGrid), [Point2(26, 20), Point2(34, 20)],
             "shape/26ca911b04cacf0958882d68b11186b6aa12f95655f901ad67aaf3d6917d3b5b"),
            ("Circular", .circular(circle), .circular(largerCircle), [Point2(20, 6), Point2(20, 14)],
             "shape/07ef147052d3ffef27d6484f09f916ab21c552d25b790f9ff678cd3f73a69933")
        ]
        for pattern in patterns {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let corners = [Point2.zero, Point2(60, 0), Point2(60, 40), Point2(0, 40)]
            let stockDraft = try SketchDraft(entities: corners.indices.map { index in
                SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]), id: try id(index + 1))
            })
            let stockProfile = Feature(.sketch(.init(frame: frame, draft: stockDraft)), inputs: [.datum(.xy)])
            try await append(stockProfile, to: history)
            try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(stockProfile.id)]), to: history)
            let stock = try XCTUnwrap(history.current.bodies.first)
            let arc = SketchEntity(.arc(center: Point2(10, 20), radius: 4, startAngle: 0, sweep: .pi), id: try id(5))
            let chord = SketchEntity(.line(Point2(14, 20), Point2(6, 20)), id: try id(6))
            let profile = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [arc, chord]))), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            func parameters(_ pattern: CutPattern) -> ExtrudeParameters {
                .init(distance: 1, direction: .normal, mode: .cut, extent: .throughAll, pattern: pattern)
            }
            let cut = Feature(.extrude(parameters(pattern.initial)), inputs: [.profile(profile.id), .target(stock.version)])
            try await append(cut, to: history)
            let original = try XCTUnwrap(history.current.bodies.first)
            let mesh = original.scene.mesh
            let keys = try pattern.corners.map { corner in
                let edge = try XCTUnwrap(mesh.edges.first { item in
                    let points = mesh.edgePoints[item.points].map(mesh.worldPoint)
                    return points.allSatisfy { simd_distance(Point2($0.x, $0.y), corner) < 1e-7 }
                        && points.contains { abs($0.z) < 1e-7 } && points.contains { abs($0.z - 10) < 1e-7 }
                })
                return try XCTUnwrap(mesh.edgeReferences[edge.key], pattern.name)
            }
            XCTAssertEqual(Set(keys).count, 2)
            let (oldRimLength, _) = try await service.measure(original.scene.solid, key: pattern.legacyRim, kind: .length)
            XCTAssertEqual(oldRimLength, 4 * .pi, accuracy: 1e-8)
            let chamfer = Feature(.chamfer(0.2), inputs: [.target(original.version)] + keys.map { .edge(original.version, $0) })
            try await append(chamfer, to: history)

            var changed = history.current.package
            changed.manifest.features[3].parameters = .extrude(parameters(pattern.expanded))
            let prepared = try await history.prepare(changed, editing: cut.id)
            XCTAssertTrue(prepared.downstreamProblems.isEmpty)
            try history.commit(prepared)
            let file = directory.appendingPathComponent("\(pattern.name) Semicircle Chamfer.maccad")
            try await NativePackage.save(history.current.package, to: file)
            let reopened = try await history.prepareOpen(NativePackage.open(file))
            XCTAssertEqual(reopened.states[chamfer.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.last?.inputs, chamfer.inputs)
            let substrate = try XCTUnwrap(reopened.versions[original.version])
            for (key, corner) in zip(keys, pattern.corners) {
                let (length, center) = try await service.measure(substrate.scene.solid, key: key, kind: .length)
                XCTAssertEqual(length, 10, accuracy: 1e-8)
                XCTAssertEqual(center.x, corner.x, accuracy: 1e-8)
                XCTAssertEqual(center.y, corner.y, accuracy: 1e-8)
            }
            let (rimLength, _) = try await service.measure(substrate.scene.solid, key: pattern.legacyRim, kind: .length)
            XCTAssertEqual(rimLength, oldRimLength, accuracy: 1e-8)
        }
    }

    @MainActor
    func testPatternedCutKeepsLegacyRimsThroughDepthAndDirectionEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func id(_ suffix: String) throws -> CADID {
            try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-8000-0000000000\(suffix)\"".utf8))
        }
        let corners = [Point2(0, 0), Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let edges = try corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]), id: try id("0\(index)"))
        }
        let plate = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: edges))), inputs: [.datum(.xy)])
        try await append(plate, to: history)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(plate.id)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let circle = SketchEntity(.circle(center: Point2(20, 20), radius: 2), id: try id("42"))
        let profile = Feature(.sketch(.init(frame: top.frame, draft: SketchDraft(entities: [circle]))), inputs: [.face(stock.version, top.key)])
        try await append(profile, to: history)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0))
        let cut = Feature(.extrude(.init(distance: 10, direction: .reverse, mode: .cut, pattern: pattern)),
                          inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        let upper = try holeRim(in: drilled, center: Point2(40, 20), height: 10)
        let lower = try holeRim(in: drilled, center: Point2(40, 20), height: 0)
        // These were the OCCT history keys for the copied rim when both cutter caps coincided with the plate.
        let previousUpper = "shape/1e949d769126db76041784e532634bb881cc326a30ce1f9d031fec044c8c9496"
        let previousLower = "shape/b036f665d56a3b4a6e4ae64458752cef352ba0a38e1734ad61cde32608c37a1c"
        let oldInputs: [FeatureInput] = [.target(drilled.version), .edge(drilled.version, previousUpper), .edge(drilled.version, previousLower)]
        let draft = Feature(.chamfer(0.3), inputs: oldInputs)
        let encoded = try JSONEncoder().encode(draft)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy["parameters"] = ["distance": 0.3]
        let finish = try JSONDecoder().decode(Feature.self, from: JSONSerialization.data(withJSONObject: legacy))
        var savedLegacy = history.current.package
        savedLegacy.manifest.features.append(finish)
        try history.commit(try await history.prepare(savedLegacy))
        XCTAssertEqual(history.current.states[finish.id], .valid)
        let originalVolume = try XCTUnwrap(history.current.bodies.first).scene.properties.volume

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Drilled Plate.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let original = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(original.states[finish.id], .valid)
        XCTAssertEqual(original.package.manifest.features.last?.inputs, oldInputs)
        history.open(original)

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        document.selectFeature(finish.id)
        document.editSelected()
        let source = try XCTUnwrap(document.part.versions[drilled.version])
        XCTAssertEqual(document.command?.missingEdgeIndices(in: source), [])
        XCTAssertNil(document.command?.replacingEdgeIndex)
        XCTAssertEqual(source.scene.mesh.preferredEdgeReference(previousUpper), upper)
        XCTAssertEqual(source.scene.mesh.preferredEdgeReference(previousLower), lower)

        document.selectCommandEdge(lower, toggling: true)
        XCTAssertEqual(document.command?.edges, [previousUpper])
        document.selectCommandEdge(lower, toggling: true)
        XCTAssertEqual(document.command?.edges, [previousUpper, lower])
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest.features.last?.inputs, oldInputs)

        document.editSelected()
        document.changeCommand { $0.amount = "0.45 mm" }
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let applied = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(applied.parameters, .chamfer(0.45))
        XCTAssertEqual(applied.inputs, oldInputs)
        XCTAssertFalse(applied.requiresExplicitTangentEdges)
        XCTAssertLessThan(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, originalVolume)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, .chamfer(0.3))

        let stableInputs: [FeatureInput] = [.target(drilled.version), .edge(drilled.version, upper), .edge(drilled.version, lower)]
        var thinnerStock = history.current.package
        let extrusion = thinnerStock.manifest.features[1].id
        thinnerStock.manifest.features[1].parameters = .extrude(.init(distance: 8))
        let thinner = try await history.prepare(thinnerStock, editing: extrusion)
        XCTAssertTrue(thinner.downstreamProblems.isEmpty)
        XCTAssertEqual(thinner.result.states[finish.id], .valid)
        XCTAssertEqual(thinner.result.package.manifest.features.last?.inputs, stableInputs)
        let thinnerDrilled = try XCTUnwrap(thinner.result.versions[drilled.version])
        XCTAssertEqual(try holeRim(in: thinnerDrilled, center: Point2(40, 20), height: 0), lower)
        XCTAssertEqual(try holeRim(in: thinnerDrilled, center: Point2(40, 20), height: 8), upper)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, oldInputs)

        for (extent, direction, distance) in [(ExtrudeParameters.Extent.distance, ExtrudeParameters.Direction.reverse, 12.0),
                                              (.throughAll, .reverse, 12), (.throughAll, .symmetric, 12)] {
            var revised = history.current.package
            revised.manifest.features[3].parameters = .extrude(.init(distance: distance, direction: direction,
                                                                     mode: .cut, extent: extent, pattern: pattern))
            let preview = try await history.prepare(revised, editing: cut.id)
            XCTAssertTrue(preview.downstreamProblems.isEmpty)
            XCTAssertEqual(preview.result.package.manifest.features.last?.inputs, stableInputs)
            if extent == .distance {
                XCTAssertEqual(history.current.package.manifest.features.last?.inputs, oldInputs)
            }
            try history.commit(preview)
            XCTAssertEqual(history.current.states[finish.id], .valid)
            XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, originalVolume, accuracy: 1e-8)
        }

        var blind = history.current.package
        blind.manifest.features[3].parameters = .extrude(.init(distance: 8, direction: .reverse, mode: .cut, pattern: pattern))
        let incomplete = try await history.prepare(blind, editing: cut.id)
        XCTAssertEqual(incomplete.downstreamProblems.map(\.id), [finish.id])
        XCTAssertEqual(incomplete.result.states[finish.id]?.title, "Blocked")
        XCTAssertEqual(history.current.states[finish.id], .valid)
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.states[finish.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, stableInputs)
    }

    @MainActor
    func testCircularCutRimFollowsAUniqueNotchAndBlocksOnSplit() async throws {
        let service = geometry
        for (startX, endX, arcCount) in [(56.0, 58.0, 1), (4.0, 2.0, 2)] {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let (stock, _) = try await makeStock(in: history, thickness: 10)
            let frame = SketchFrame(.xy)
            var draft = SketchDraft()
            try draft.positionedCircle(center: Point2(startX, 20), radius: 3)
            let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            let cut = Feature(.extrude(.init(distance: 10, mode: .cut, extent: .throughAll)),
                              inputs: [.profile(profile.id), .target(stock.version)])
            try await append(cut, to: history)
            let drilled = try XCTUnwrap(history.current.bodies.first)
            let rim = try holeRim(in: drilled, center: Point2(startX, 20), height: 10, radius: 3)
            let finish = Feature(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, rim)])
            try await append(finish, to: history)

            var package = history.current.package
            let centerConstraint = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .fixPoint })
            draft.constraints[centerConstraint].value = .point(Point2(endX, 20))
            let profileIndex = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == profile.id })
            package.manifest.features[profileIndex].parameters = .sketch(.init(frame: frame, draft: draft))
            let opened = try await history.prepare(package, editing: profile.id)
            let notched = try XCTUnwrap(opened.result.versions[drilled.version])
            let mesh = notched.scene.mesh
            let arcs = mesh.edges.filter { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                return points.count > 2 && points.allSatisfy {
                    abs($0.z - 10) < 1e-6 && abs(hypot($0.x - endX, $0.y - 20) - 3) < 1e-6
                }
            }
            XCTAssertEqual(arcs.count, arcCount)
            XCTAssertEqual(opened.result.package.manifest.features.last?.inputs, finish.inputs)
            if arcCount > 1 {
                XCTAssertEqual(opened.downstreamProblems.map(\.id), [finish.id])
                XCTAssertEqual(opened.result.states[finish.id]?.title, "Blocked")
                continue
            }

            XCTAssertTrue(opened.downstreamProblems.isEmpty)
            XCTAssertEqual(opened.result.states[finish.id], .valid)
            let newArc = try XCTUnwrap(arcs.first)
            XCTAssertEqual(mesh.edgeReferences[newArc.key], rim)
            try history.commit(opened)
            let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("Plate with Side Notch.maccad")
            try await NativePackage.save(history.current.package, to: file)
            let reopened = try await history.prepareOpen(NativePackage.open(file))
            XCTAssertEqual(reopened.states[finish.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.last?.inputs, finish.inputs)
            let replayed = try XCTUnwrap(reopened.versions[drilled.version])
            let length = try await service.measure(replayed.scene.solid, key: rim, kind: .length).0
            XCTAssertEqual(length, 3 * (2 * .pi - 2 * acos(2.0 / 3)), accuracy: 1e-8)
        }
    }

    @MainActor
    func testExistingRearChamferFollowsTheEdgeTrimmedByASecondCornerChamfer() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        func edge(in body: EvaluatedBody, matching predicate: (SIMD3<Double>) -> Bool) throws -> String {
            let mesh = body.scene.mesh
            let matches = mesh.edges.filter {
                let points = mesh.edgePoints[$0.points].map(mesh.worldPoint)
                return points.count > 1 && points.allSatisfy(predicate)
            }
            XCTAssertEqual(matches.count, 1)
            let selected = try XCTUnwrap(matches.first)
            return try XCTUnwrap(mesh.edgeReferences[selected.key])
        }
        let frontLeft = try edge(in: stock) { abs($0.x) < 1e-7 && abs($0.y) < 1e-7 }
        let rearRight = try edge(in: stock) { abs($0.x - 60) < 1e-7 && abs($0.y - 40) < 1e-7 }
        let corners = Feature(.chamfer(1), inputs: [.target(stock.version), .edge(stock.version, frontLeft)])
        try await append(corners, to: history)
        let first = try XCTUnwrap(history.current.bodies.first)
        let angle = 0.3
        let translation = SIMD3<Double>(3, 4, 2)
        let transform = Feature(.transform(.init(rotation: SIMD3(0, 0, angle), translation: translation)),
                                inputs: [.target(first.version)])
        try await append(transform, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let rearOrigin = SIMD3(-40 * sin(angle), 40 * cos(angle), 10) + translation
        func isRearTop(_ point: SIMD3<Double>) -> Bool {
            let offset = point - rearOrigin
            return abs(-offset.x * sin(angle) + offset.y * cos(angle)) < 1e-6 && abs(offset.z) < 1e-6
        }
        let historical = try edge(in: moved, matching: isRearTop)
        let entrance = Feature(.chamfer(0.2), inputs: [.target(moved.version), .edge(moved.version, historical)])
        try await append(entrance, to: history)
        let before = try await service.measure(moved.scene.solid, key: historical, kind: .length).0
        XCTAssertEqual(before, 60, accuracy: 1e-8)

        var package = history.current.package
        let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == corners.id })
        package.manifest.features[index].inputs.append(.edge(stock.version, rearRight))
        let candidate = try await history.prepare(package, editing: corners.id)
        XCTAssertEqual(candidate.result.states[entrance.id], .valid)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        XCTAssertEqual(candidate.result.package.manifest.features.last?.inputs, entrance.inputs)
        try history.commit(candidate)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Corner Chamfers.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.states[entrance.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, entrance.inputs)
        let replayed = try XCTUnwrap(reopened.versions[moved.version])
        let preferred = try edge(in: replayed, matching: isRearTop)
        XCTAssertNotEqual(preferred, historical)
        XCTAssertEqual(replayed.scene.mesh.preferredEdgeReference(historical), preferred)
        let after = try await service.measure(replayed.scene.solid, key: historical, kind: .length).0
        XCTAssertEqual(after, 59, accuracy: 1e-8)
    }

    @MainActor
    func testThroughCutDirectionAndOutOfStockPatternDoNotChangeHistory() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 12, direction: .symmetric)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(10, 10), radius: 2)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let cut = Feature(.extrude(.init(distance: 1, direction: .normal, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(sketch.id), .target(stock.version)])
        try await append(cut, to: history)
        let partial = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(partial.scene.properties.volume, 2400 * 12 - 24 * .pi, accuracy: 0.001)

        var edit = history.current.package
        edit.manifest.features[3].parameters = .extrude(.init(distance: 1, direction: .symmetric, mode: .cut, extent: .throughAll))
        try history.commit(try await history.prepare(edit, editing: cut.id))
        let through = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(through.scene.properties.volume, 2400 * 12 - 48 * .pi, accuracy: 0.001)
        history.undo()
        XCTAssertEqual(history.current.bodies.first?.scene.properties.volume, partial.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.bodies.first?.scene.properties.volume, through.scene.properties.volume)

        var outside = SketchDraft()
        try outside.positionedCircle(center: Point2(100, 20), radius: 2)
        let unused = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: outside)), inputs: [.datum(.xy)])
        try await append(unused, to: history)
        let previous = history.current.package.manifest
        let pattern = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 15, rowSpacing: 0)
        do {
            try await append(Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(pattern))),
                                     inputs: [.profile(unused.id), .target(through.version)]), to: history)
            XCTFail("A cut must remove material.")
        } catch {
            XCTAssertEqual(history.current.package.manifest, previous)
        }
    }

    @MainActor
    func testTemporarySweepCuttersCanExtendPastTheFinishedBodyEnvelope() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (initial, _) = try await makeStock(in: history, thickness: 10)
        let move = Feature(.transform(.init(translation: SIMD3(0, 0, 99_989))), inputs: [.target(initial.version)])
        try await append(move, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: stock, at: 99_999, geometry: service)
        let support = FeatureInput.face(stock.version, top.key)

        var circle = SketchDraft()
        try circle.positionedCircle(center: Point2(10, 10), radius: 2)
        let pocket = Feature(.sketch(.init(frame: top.frame, draft: circle)), inputs: [support])
        try await append(pocket, to: history)

        let axis = SketchEntity(.line(Point2(20, 20), Point2(30, 20)), construction: true)
        var radialSection = SketchDraft(entities: [axis])
        try radialSection.rectangle(Point2(20, 20), Point2(30, 22))
        let groove = Feature(.sketch(.init(frame: top.frame, draft: radialSection)), inputs: [support])
        try await append(groove, to: history)

        // Both cutters reach Z=100,001. Only the 2 mm pocket and half of the
        // revolved cylinder intersect the stock below its top face.
        let sweeps: [(CADID, Double, (ExtrudeParameters.Mode) -> Feature.Parameters)] = [
            (pocket.id, 8 * .pi, { .extrude(.init(distance: 4, direction: .symmetric, mode: $0)) }),
            (groove.id, 20 * .pi, { .revolve(.init(angle: 2 * .pi, mode: $0, axisEntityId: axis.id)) })
        ]
        var current = stock
        var expectedVolume = stock.scene.properties.volume
        for (profile, removal, parameters) in sweeps {
            let before = history.current.package.manifest
            for mode in [ExtrudeParameters.Mode.newBody, .join] {
                let inputs: [FeatureInput] = mode == .newBody ? [.profile(profile)] : [.profile(profile), .target(current.version)]
                let sweep = Feature(parameters(mode), inputs: inputs)
                var candidate = history.current.package
                candidate.manifest.features.append(sweep)
                do {
                    _ = try await history.prepare(candidate, editing: sweep.id)
                    XCTFail("A \(mode.title) result would exceed the modeling envelope.")
                } catch let failure as GeometryFailure {
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertTrue(failure.message.contains("modeling envelope"))
                    XCTAssertEqual(history.current.package.manifest, before)
                }
            }

            let cut = Feature(parameters(.cut), inputs: [.profile(profile), .target(current.version)])
            try await append(cut, to: history)
            current = try XCTUnwrap(history.current.bodies.first)
            XCTAssertEqual(current.version, BodyVersion(stock.id, cut.id))
            expectedVolume -= removal
            let properties = current.scene.properties
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, expectedVolume, accuracy: 0.001)
            XCTAssertEqual(simd_distance(properties.minimum, stock.scene.properties.minimum), 0, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(properties.maximum, stock.scene.properties.maximum), 0, accuracy: 1e-6)
        }

        let reopened = try await history.prepareOpen(history.current.package)
        let replayed = try XCTUnwrap(reopened.bodies.first)
        XCTAssertEqual(replayed.version, current.version)
        XCTAssertEqual(replayed.scene.properties.volume, expectedVolume, accuracy: 0.001)
    }

    func testInvalidGridCountsAndLegacyExtrudeDecoding() throws {
        XCTAssertThrowsError(try RectangularCutPattern(columns: Int.max, rows: Int.max, columnSpacing: 1, rowSpacing: 1))
        XCTAssertThrowsError(try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 0, rowSpacing: 8))
        XCTAssertThrowsError(try RectangularCutPattern(columns: 1, rows: 1, columnSpacing: 0, rowSpacing: 0))
        let wire = Data(#"{"distance":8,"direction":"normal","mode":"cut"}"#.utf8)
        let legacy = try JSONDecoder().decode(ExtrudeParameters.self, from: wire)
        XCTAssertEqual(legacy.extent, .distance)
        XCTAssertNil(legacy.pattern)
        XCTAssertEqual(try JSONDecoder().decode(ExtrudeParameters.self, from: JSONEncoder().encode(legacy)), legacy)
    }

    @MainActor
    func testFullCircularCutPreservesHoleReferencesAfterCountAndThicknessEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, extrusion) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let center = Point2(30, 20)
        var draft = SketchDraft()
        try draft.positionedCircle(center: center + Point2(12, 0), radius: 2)
        let sketch = Feature(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)])
        try await append(sketch, to: history)

        func parameters(count: Int) throws -> ExtrudeParameters {
            let pattern = try CircularCutPattern(count: count, center: center, sweep: 2 * .pi)
            return .init(distance: 1, direction: .reverse, mode: .cut, extent: .throughAll, pattern: .circular(pattern))
        }
        let cut = Feature(.extrude(try parameters(count: 6)), inputs: [.profile(sketch.id), .target(stock.version)])
        try await append(cut, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(drilled.id, stock.id)
        XCTAssertEqual(drilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 8, accuracy: 0.001)

        let secondHole = center + Point2(6, 6 * sqrt(3))
        let rim = try holeRim(in: drilled, center: secondHole, height: 8)
        let chamfer = Feature(.chamfer(0.3), inputs: [.target(drilled.version), .edge(drilled.version, rim)])
        try await append(chamfer, to: history)

        var package = history.current.package
        package.manifest.features[3].parameters = .extrude(try parameters(count: 8))
        let revisedCount = try await history.prepare(package, editing: cut.id)
        XCTAssertTrue(revisedCount.downstreamProblems.isEmpty, revisedCount.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(revisedCount)

        package = history.current.package
        package.manifest.features[1].parameters = .extrude(.init(distance: 16))
        let tallerStock = try await history.prepare(package, editing: extrusion.id)
        XCTAssertTrue(tallerStock.downstreamProblems.isEmpty, tallerStock.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(tallerStock)
        let tallerDrilled = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(tallerDrilled.scene.properties.volume, (2400 - 8 * .pi * 4) * 16, accuracy: 0.001)
        let movedHole = center + Point2(repeating: 12 / sqrt(2))
        XCTAssertEqual(try holeRim(in: tallerDrilled, center: movedHole, height: 16), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Bolt Circle.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let opened = SceneDocument(geometry: service, recoveryRoot: directory)
        await opened.openPart(url).value
        XCTAssertEqual(opened.part.states[chamfer.id], .valid)
        opened.selectFeature(cut.id)
        opened.editSelected()
        XCTAssertEqual(opened.command?.patternKind, .circular)
        XCTAssertEqual(opened.command?.circularCount, "8")
        XCTAssertEqual(opened.command?.circularCenterX, "30")
        XCTAssertEqual(opened.command?.circularCenterY, "20")
        XCTAssertEqual(opened.command?.circularSweep, "360")
    }

    @MainActor
    func testNegativePartialSweepRotatesSlotOnXZPlane() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 8, plane: .xz)
        var slot = SketchDraft()
        try slot.rectangle(Point2(43, 19), Point2(47, 21))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xz), draft: slot)), inputs: [.datum(.xz)])
        try await append(sketch, to: history)

        let pattern = try CircularCutPattern(count: 2, center: Point2(30, 20), sweep: -.pi / 2)
        let feature = Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern))),
                              inputs: [.profile(sketch.id), .target(stock.version)])
        try await append(feature, to: history)
        let cut = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(cut.scene.properties.volume, (2400 - 2 * 8) * 8, accuracy: 0.001)

        let mesh = cut.scene.mesh
        let worldCorners = mesh.corners.map(mesh.worldPoint)
        let slotCorners = worldCorners.filter { point in
            let x = point.x - 30
            let z = point.z - 5
            return abs(point.y) < 1e-5 && abs(x) < 3 && abs(z) < 3
        }
        XCTAssertEqual(slotCorners.count, 4)
        XCTAssertEqual(try XCTUnwrap(slotCorners.map(\.x).max()) - XCTUnwrap(slotCorners.map(\.x).min()), 2, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(slotCorners.map(\.z).max()) - XCTUnwrap(slotCorners.map(\.z).min()), 4, accuracy: 1e-5)
    }

    func testCircularSweepValidationAndUnmarkedRectangularWire() throws {
        XCTAssertThrowsError(try CircularCutPattern(count: 1, center: .zero, sweep: .pi))
        XCTAssertThrowsError(try CircularCutPattern(count: 6, center: Point2(.nan, 0), sweep: .pi))
        XCTAssertThrowsError(try CircularCutPattern(count: 6, center: .zero, sweep: 3 * .pi))
        let nearTurn = 2 * Double.pi - 1e-8
        let almostFull = try CircularCutPattern(count: 6, center: .zero, sweep: nearTurn)
        XCTAssertEqual(almostFull.sweep.bitPattern, nearTurn.bitPattern)
        XCTAssertEqual(almostFull.angularStep, nearTurn / 5)
        XCTAssertEqual(almostFull.angle(at: 5).bitPattern, nearTurn.bitPattern)
        let fullReverse = try CircularCutPattern(count: 6, center: .zero, sweep: -2 * .pi)
        XCTAssertEqual(fullReverse.angularStep, -.pi / 3, accuracy: 1e-10)
        XCTAssertEqual(fullReverse.angle(at: 5), -5 * .pi / 3, accuracy: 1e-10)
        let partial = try CircularCutPattern(count: 6, center: .zero, sweep: -.pi)
        XCTAssertEqual(partial.angularStep, -.pi / 5, accuracy: 1e-10)

        let wire = Data(#"{"columns":3,"rows":2,"columnSpacing":16,"rowSpacing":12}"#.utf8)
        let decoded = try JSONDecoder().decode(CutPattern.self, from: wire)
        XCTAssertEqual(decoded, .rectangular(try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 16, rowSpacing: 12)))
        let encoded = try JSONEncoder().encode(decoded)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["kind"])
    }

    @MainActor
    func testNearFullCircularSweepKeepsItsEndpointForCutAndHole() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let requested = try Dimensions.angle("359.99998 deg", locale: Locale(identifier: "en_US"))
        let seed = Point2(42, 20)
        let pattern = try CircularCutPattern(count: 2, center: Point2(-80_000, 20), sweep: requested)
        let radius = 0.004
        var draft = SketchDraft()
        try draft.positionedCircle(center: seed, radius: radius)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let cut = Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern))),
                          inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let volume = stock.scene.properties.volume - 2 * .pi * radius * radius * 8
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, volume, accuracy: 1e-7)
        guard case .extrude(let savedCut) = history.current.package.manifest.features.last?.parameters,
              case .circular(let cutPattern) = savedCut.pattern else { return XCTFail("Expected a circular Cut.") }
        XCTAssertEqual(cutPattern.sweep.bitPattern, requested.bitPattern)
        history.undo()

        let support = try await Self.topFace(of: stock, at: 8, geometry: service)
        let parameters = try HoleParameters(frame: support.frame, center: seed, diameter: 2 * radius,
                                            depth: .throughAll, pattern: .circular(pattern))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)])
        try await append(hole, to: history)
        let guide = HolePlacementGuide(parameters: parameters, frame: support.frame)
        let endpoint = try XCTUnwrap(guide.centers.last)
        XCTAssertEqual(endpoint.x, pattern.center.x + (seed.x - pattern.center.x) * cos(requested), accuracy: 1e-10)
        XCTAssertEqual(endpoint.y, seed.y + (seed.x - pattern.center.x) * sin(requested), accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, volume, accuracy: 1e-7)
        let bytes = try JSONEncoder().encode(history.current.package.manifest)
        let decoded = try JSONDecoder().decode(PartManifest.self, from: bytes)
        guard case .hole(let savedHole) = decoded.features.last?.parameters,
              case .circular(let holePattern) = savedHole.pattern else { return XCTFail("Expected a circular Hole.") }
        XCTAssertEqual(holePattern.sweep.bitPattern, requested.bitPattern)
        let replayed = try await history.prepareOpen(PartPackage(manifest: decoded))
        XCTAssertEqual(replayed.states[hole.id], .valid)
        XCTAssertEqual(try XCTUnwrap(replayed.bodies.first).scene.properties.volume, volume, accuracy: 1e-7)
    }

    @MainActor
    func testCloselySpacedCircularThroughHolesKeepTheStockAndBothCuts() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let seed = Point2(30, 20)
        let entrances: [(HoleParameters.Entrance, Double, Double)] = [
            (.standard, 2, 0),
            (.counterbore(diameter: 8, depth: 2), 4, 2)
        ]
        for (orbitRadius, angle) in [(15.0, 1e-5), (1.0, 1e-6), (0.1, 1e-5)] {
            let separation = 2 * orbitRadius * sin(angle / 2)
            func unionArea(radius: Double) -> Double {
                let overlap = 2 * radius * radius * acos(separation / (2 * radius))
                    - separation / 2 * sqrt(4 * radius * radius - separation * separation)
                return 2 * .pi * radius * radius - overlap
            }
            for (entrance, mouthRadius, seatDepth) in entrances {
                let removed = (10 - seatDepth) * unionArea(radius: 2) + seatDepth * unionArea(radius: mouthRadius)
                for sweep in [angle, -angle] {
                    let pattern = try CircularCutPattern(count: 2, center: seed + Point2(orbitRadius, 0), sweep: sweep)
                    let parameters = try HoleParameters(frame: top.frame, center: seed, diameter: 4, depth: .throughAll,
                                                        entrance: entrance, pattern: .circular(pattern))
                    let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
                    try await append(hole, to: history)
                    let drilled = try XCTUnwrap(history.current.bodies.first)
                    XCTAssertEqual(drilled.id, stock.id)
                    XCTAssertEqual(history.current.states[hole.id], .valid)
                    XCTAssertEqual(drilled.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-7,
                                   "\(entrance), radius \(orbitRadius), sweep \(sweep)")
                    history.undo()
                }
            }
        }
    }

    @MainActor
    func testHoleEntrancesRemoveExactVolumesAndRetainTheBlindFloor() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let center = Point2(23, 17)
        let variants: [(HoleParameters.Entrance, Double)] = [
            (.standard, 20),
            (.counterbore(diameter: 8, depth: 2), 44),
            (.countersink(diameter: 8, angle: .pi / 2), 20 + 56.0 / 3 - 8)
        ]
        for (entrance, volumeOverPi) in variants {
            let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: .blind(5), entrance: entrance)
            let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
            try await append(hole, to: history)
            let result = try XCTUnwrap(history.current.bodies.first)
            XCTAssertEqual(result.id, stock.id)
            XCTAssertEqual(result.scene.properties.volume, 2400 * 12 - .pi * volumeOverPi, accuracy: 0.001)
            _ = try holeRim(in: result, center: center, height: 7)
            let floor = try await Self.topFace(of: result, at: 7, geometry: service)
            let (floorArea, _) = try await service.measure(result.scene.solid, key: floor.key, kind: .area)
            XCTAssertEqual(floorArea, 4 * .pi, accuracy: 1e-6)
            if case .counterbore = entrance {
                let seat = try await Self.topFace(of: result, at: 10, geometry: service)
                let (seatArea, _) = try await service.measure(result.scene.solid, key: seat.key, kind: .area)
                XCTAssertEqual(seatArea, 12 * .pi, accuracy: 1e-6)
            }
            history.undo()
        }

        let outside = try HoleParameters(frame: top.frame, center: Point2(-20, 17), diameter: 4, depth: .blind(5))
        do {
            try await append(Feature(.hole(outside), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
            XCTFail("A hole outside the part should fail.")
        } catch {
            XCTAssertEqual(history.current.bodies.first?.version, stock.version)
        }
    }

    @MainActor
    func testCountersinkMinimumDimensionsAcceptRoundoffAndCutValidStock() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let center = Point2(30, 20)
        let rightAngle = Double.pi / 2
        func parameters(_ diameter: Double, _ depth: HoleParameters.Depth, angle: Double = .pi / 2) throws -> HoleParameters {
            try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: depth,
                               entrance: .countersink(diameter: diameter, angle: angle))
        }
        XCTAssertThrowsError(try parameters(8, .blind(2.0009999))) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.blindDepth])
        }
        XCTAssertThrowsError(try parameters(4.0019999, .throughAll)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceDiameter])
        }
        XCTAssertThrowsError(try parameters(4.002, .throughAll, angle: rightAngle + 1e-4)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceAngle, .entranceDiameter])
        }

        let blind = try parameters(8, .blind(2.001))
        let shallow = try parameters(4.002, .throughAll)
        XCTAssertEqual(shallow.seat?.depth, 0.001)
        let shallowRadius = 4.002 / 2
        let extraShallowSeat = 0.001 * ((shallowRadius * shallowRadius + 2 * shallowRadius + 4) / 3 - 4)
        for (holeParameters, removedOverPi) in [(blind, 56.0 / 3 + 0.004), (shallow, 40 + extraShallowSeat)] {
            XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: JSONEncoder().encode(holeParameters)), holeParameters)
            let hole = Feature(.hole(holeParameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
            try await append(hole, to: history)
            let result = try XCTUnwrap(history.current.bodies.first)
            XCTAssertEqual(result.scene.properties.solidCount, 1)
            XCTAssertEqual(result.scene.properties.volume, 24_000 - .pi * removedOverPi, accuracy: 1e-8)
            if case .blind = holeParameters.depth {
                let floor = try await Self.topFace(of: result, at: 10 - 2.001, geometry: service)
                let (area, position) = try await service.measure(result.scene.solid, key: floor.key, kind: .area)
                XCTAssertEqual(area, 4 * .pi, accuracy: 1e-8)
                XCTAssertEqual(position.z, 10 - 2.001, accuracy: 1e-8)
            }
            history.undo()
        }
    }

    @MainActor
    func testTargetedSweepsReportMissingAndConsumedStockBeforeAnOpenProfile() async throws {
        enum CutKind: CaseIterable { case fixed, throughAll, revolve }

        for kind in CutKind.allCases {
            let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
            let (stock, extrusion) = try await makeStock(in: history, thickness: 10)
            let earlier = Feature(.transform(.init(translation: SIMD3(2, 0, 0))), inputs: [.target(stock.version)],
                                  name: "Move Stock", enabled: false)
            try await append(earlier, to: history)

            var draft = SketchDraft()
            let datum: DatumPlane
            let cutParameters: Feature.Parameters
            if kind == .revolve {
                datum = .xz
                try draft.rectangle(Point2(34, 1), Point2(38, 6))
                let axis = SketchEntity(.line(Point2(30, 0), Point2(30, 8)), construction: true)
                draft.entities.append(axis)
                cutParameters = .revolve(.init(angle: .pi / 2, mode: .cut, axisEntityId: axis.id))
            } else {
                datum = .xy
                try draft.rectangle(Point2(12, 12), Point2(22, 22))
                cutParameters = .extrude(.init(distance: 4, mode: .cut, extent: kind == .throughAll ? .throughAll : .distance))
            }
            let frame = SketchFrame(datum)
            let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(datum)])
            try await append(profile, to: history)
            let cut = Feature(cutParameters, inputs: [.profile(profile.id), .target(stock.version)])
            try await append(cut, to: history)
            XCTAssertEqual(history.current.states[cut.id], .valid, "\(kind)")

            draft.delete(try XCTUnwrap(draft.entities.first?.id))
            var open = history.current.package
            let profileIndex = try XCTUnwrap(open.manifest.features.firstIndex { $0.id == profile.id })
            open.manifest.features[profileIndex].parameters = .sketch(.init(frame: frame, draft: draft))
            let rejectedProfile = try await history.prepare(open, editing: profile.id)
            XCTAssertEqual(rejectedProfile.downstreamProblems.map(\.id), [cut.id])
            let openProfile = FeatureState.failed("Close the open endpoints of the sketch profile.")
            XCTAssertEqual(rejectedProfile.result.states[cut.id], openProfile)
            XCTAssertEqual(rejectedProfile.result.active[stock.id], stock.version)
            try history.commit(rejectedProfile)

            var sharedTarget = history.current.package
            let earlierIndex = try XCTUnwrap(sharedTarget.manifest.features.firstIndex { $0.id == earlier.id })
            sharedTarget.manifest.features[earlierIndex].enabled = true
            let consumed = try await history.prepare(sharedTarget, editing: earlier.id)
            XCTAssertEqual(consumed.result.states[earlier.id], .valid)
            XCTAssertEqual(consumed.result.active[stock.id], BodyVersion(stock.id, earlier.id))
            XCTAssertEqual(consumed.downstreamProblems.map(\.id), [cut.id])
            XCTAssertEqual(consumed.result.states[cut.id], .blocked("Move Stock already consumed the target body version."), "\(kind)")

            var suppressed = history.current.package
            let stockIndex = try XCTUnwrap(suppressed.manifest.features.firstIndex { $0.id == extrusion.id })
            suppressed.manifest.features[stockIndex].enabled = false
            let unavailable = try await history.prepare(suppressed, deletingOrSuppressing: extrusion.id)
            let missingTarget = FeatureState.blocked("The target body version is unavailable.")
            XCTAssertEqual(unavailable.result.states[cut.id], missingTarget, "\(kind)")
            XCTAssertEqual(unavailable.result.states[profile.id], .valid)
            XCTAssertEqual(unavailable.downstreamProblems.map(\.id), [earlier.id, cut.id])
            XCTAssertEqual(unavailable.downstreamProblems.map(\.state), [.suppressed, missingTarget])
            try history.commit(unavailable)

            let stored = try JSONEncoder().encode(history.current.package.manifest)
            let restored = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: stored)))
            XCTAssertEqual(restored.states[cut.id], missingTarget)
            XCTAssertEqual(restored.package.manifest.features.last?.inputs, cut.inputs)
            history.undo()
            XCTAssertEqual(history.current.states[cut.id], openProfile)
            XCTAssertEqual(history.current.active[stock.id], stock.version)
        }
    }

    @MainActor
    func testExtrudeCapKeepsDownstreamHoleAfterAddingAndRemovingInnerLoops() async throws {
        let service = geometry
        let evaluator = PartEvaluator(geometry: service)
        let history = PartHistory(evaluator: evaluator)
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        let firstOpening = try draft.positionedCircle(center: Point2(10, 10), radius: 2)
        let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let extrusion = Feature(.extrude(.init(distance: 12)), inputs: [.profile(profile.id)])
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let bore = try HoleParameters(frame: top.frame, center: Point2(45, 30), diameter: 2, depth: .blind(2))
        let hole = Feature(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(hole, to: history)
        XCTAssertEqual(history.current.states[hole.id], .valid)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Stock and Bore.maccad")
        var olderPackage = history.current.package
        let output = try XCTUnwrap(olderPackage.manifest.features[1].outputs.first)
        olderPackage.manifest.features[1].outputs = [FeatureOutput(output.bodyId, output.disposition, output.provenanceKey)]
        try await NativePackage.save(olderPackage, to: file)
        history.open(try await evaluator.evaluate(NativePackage.open(file)))
        XCTAssertEqual(history.current.states[hole.id], .valid)

        _ = try draft.positionedCircle(center: Point2(25, 15), radius: 3)
        var edited = history.current.package
        edited.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft))
        let added = try await history.prepare(edited, editing: profile.id)
        XCTAssertTrue(added.downstreamProblems.isEmpty, added.downstreamProblems.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(added.result.states[hole.id], .valid)
        try history.commit(added)
        var body = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.scene.properties.volume, 28_800 - 158 * .pi, accuracy: 1e-5)

        draft.delete(firstOpening)
        edited = history.current.package
        edited.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft))
        let removed = try await history.prepare(edited, editing: profile.id)
        XCTAssertTrue(removed.downstreamProblems.isEmpty)
        try history.commit(removed)
        XCTAssertEqual(history.current.states[hole.id], .valid)
        body = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(body.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, hole.inputs)
        try await NativePackage.save(history.current.package, to: file)
        let replay = try await evaluator.evaluate(NativePackage.open(file))
        XCTAssertEqual(replay.states[hole.id], .valid)
        XCTAssertEqual(replay.active[body.id], body.version)
        let replayed = try XCTUnwrap(replay.bodies.first)
        XCTAssertEqual(replayed.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)

        var newOutline = SketchDraft()
        try newOutline.rectangle(.zero, Point2(60, 40))
        var replaced = history.current.package
        replaced.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: newOutline))
        let differentBody = try await history.prepare(replaced, editing: profile.id)
        XCTAssertEqual(differentBody.downstreamProblems.map(\.id), [hole.id])
        XCTAssertNil(differentBody.result.active[stock.id])
    }

    @MainActor
    func testProjectedFaceFrameBeyondGeometryEnvelopePreservesNativeSketchAndHole() async throws {
        let service = geometry
        let evaluator = PartEvaluator(geometry: service)
        let history = PartHistory(evaluator: evaluator)
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let angle = Double.pi / 6
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, angle), translation: SIMD3(90_000, 90_000, 0))),
                           inputs: [.target(stock.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let outward = SIMD3(cos(angle), sin(angle), 0)
        let side = try await Self.planarFace(of: moved, geometry: service) { simd_dot($0.normal, outward) > 0.999999 }
        XCTAssertGreaterThan(side.frame.origin.x, 100_000)
        XCTAssertLessThan(moved.scene.properties.maximum.x, 100_000)

        let across = SIMD3(-sin(angle), cos(angle), 0)
        let facePoint = SIMD3<Double>(90_000, 90_000, 4) + outward * 60 + across * 20
        let local = facePoint - side.frame.origin
        let center = Point2(simd_dot(local, side.frame.xDirection), simd_dot(local, side.frame.yDirection))
        let support = FeatureInput.face(moved.version, side.key)
        var draft = SketchDraft()
        try draft.positionedCircle(center: center, radius: 1)
        let sketch = Feature(.sketch(.init(frame: side.frame, draft: draft)), inputs: [support])
        try await append(sketch, to: history)
        let parameters = try HoleParameters(frame: side.frame, center: center, diameter: 2, depth: .blind(2))
        let hole = Feature(.hole(parameters), inputs: [.target(moved.version), support])
        try await append(hole, to: history)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Near World Limit.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let restored = try await evaluator.evaluate(NativePackage.open(file))
        XCTAssertEqual(restored.states[sketch.id], .valid)
        XCTAssertEqual(restored.sketches[sketch.id]?.frame.origin, side.frame.origin)
        XCTAssertEqual(restored.states[hole.id], .valid)
        let body = try XCTUnwrap(restored.bodies.first)
        XCTAssertEqual(body.scene.properties.volume, 19_200 - 2 * .pi, accuracy: 1e-5)
    }

    @MainActor
    func testFarPlanarFaceSketchAndPatternsUseLocalCoordinatesBeyondTheWorldLimit() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let angle = Double.pi / 4
        let translation = SIMD3<Double>(90_000, 90_000, 0)
        let along = SIMD3(cos(angle), sin(angle), 0)
        let across = SIMD3(-sin(angle), cos(angle), 0)
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, angle), translation: translation)),
                           inputs: [.target(stock.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let side = try await Self.planarFace(of: moved, geometry: service) { simd_dot($0.normal, across) > 0.999999 }

        func local(_ world: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
            let delta = world - frame.origin
            return Point2(simd_dot(delta, frame.xDirection), simd_dot(delta, frame.yDirection))
        }

        let sideCenter = local(translation + 30 * along + 40 * across + SIMD3(0, 0, 4), in: side.frame)
        XCTAssertGreaterThan(sideCenter.x, SketchCoordinateSpace.worldLimit)
        let outline = try XCTUnwrap(SketchSupportOutline(mesh: moved.scene.mesh, face: side.key, frame: side.frame))
        XCTAssertEqual(outline.segments.count, 4, "The triangulation diagonal is interior to the face.")
        XCTAssertLessThan(simd_distance((outline.minimum + outline.maximum) / 2, sideCenter), 1e-8)
        XCTAssertEqual(outline.maximum.x - outline.minimum.x, 60, accuracy: 1e-8)
        XCTAssertEqual(outline.maximum.y - outline.minimum.y, 8, accuracy: 1e-8)
        var datum = SketchDraft()
        XCTAssertThrowsError(try datum.positionedCircle(center: sideCenter, radius: 1))
        var face = SketchDraft(coordinateSpace: .planarFace)
        let circle = try face.positionedCircle(center: sideCenter, radius: 1)
        let sketch = Feature(.sketch(.init(frame: side.frame, draft: face)), inputs: [.face(moved.version, side.key)])
        try await append(sketch, to: history)
        let solved = try XCTUnwrap(history.current.sketches[sketch.id]?.solution)
        XCTAssertEqual(solved.sketch.coordinateSpace, .planarFace)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(solved.sketch.point(SketchRef(circle, .center))), sideCenter), 1e-8)

        let sidePattern = try CircularCutPattern(count: 2, center: sideCenter - Point2(5, 0), sweep: .pi)
        XCTAssertThrowsError(try sidePattern.validateCenter(in: .datum)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.patternCenterX])
        }
        let cut = Feature(.extrude(.init(distance: 2, direction: .reverse, mode: .cut, pattern: .circular(sidePattern))),
                          inputs: [.profile(sketch.id), .target(moved.version)])
        try await append(cut, to: history)
        let pockets = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(pockets.id, stock.id)
        XCTAssertEqual(pockets.scene.properties.volume, 19_200 - 4 * .pi, accuracy: 0.0001)
        let perforated = try await Self.planarFace(of: pockets, geometry: service) {
            simd_dot($0.normal, across) > 0.999999 && simd_dot($0.origin - translation, across) > 39.9
        }
        let trimmedOutline = try XCTUnwrap(SketchSupportOutline(mesh: pockets.scene.mesh, face: perforated.key,
                                                               frame: side.frame))
        for center in [sideCenter, sideCenter - Point2(10, 0)] {
            XCTAssertTrue(trimmedOutline.segments.contains { segment in
                abs(simd_distance(segment.start, center) - 1) < 1e-8
                    && abs(simd_distance(segment.end, center) - 1) < 1e-8
            }, "The aperture has its own visible contour.")
        }

        // A frame reattached from the opposite world corner retains its tangential origin.
        let oldFrame = try SketchFrame.planar(origin: SIMD3(-90_000, -90_000, 0), normal: along, preserving: nil)
        let top = try await Self.topFace(of: pockets, at: 8, geometry: service)
        let repaired = try oldFrame.reattached(to: top.frame)
        let topCenter = local(translation + 30 * along + 20 * across + SIMD3(0, 0, 8), in: repaired)
        XCTAssertGreaterThan(abs(topCenter.y), 200_000)
        let topPattern = try CircularCutPattern(count: 2, center: topCenter - Point2(5, 0), sweep: .pi)
        let drilled = try HoleParameters(frame: repaired, center: topCenter, diameter: 2, depth: .blind(2), pattern: .circular(topPattern))
        let hole = Feature(.hole(drilled), inputs: [.target(pockets.version), .face(pockets.version, top.key)])
        try await append(hole, to: history)
        let finished = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(finished.version, BodyVersion(stock.id, hole.id))
        XCTAssertEqual(finished.scene.properties.volume, 19_200 - 8 * .pi, accuracy: 0.0001)
        XCTAssertLessThan(simd_distance(finished.scene.properties.minimum, moved.scene.properties.minimum), 1e-6)
        XCTAssertLessThan(simd_distance(finished.scene.properties.maximum, moved.scene.properties.maximum), 1e-6)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Far Face Patterns.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.states[sketch.id], .valid)
        XCTAssertEqual(reopened.states[cut.id], .valid)
        XCTAssertEqual(reopened.states[hole.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features, history.current.package.manifest.features)
        XCTAssertEqual(reopened.bodies.first?.version, finished.version)
        XCTAssertEqual(try XCTUnwrap(reopened.bodies.first).scene.properties.volume, 19_200 - 8 * .pi, accuracy: 0.0001)
        let outward = try XCTUnwrap(reopened.holeOutwardNormals[hole.id])
        XCTAssertEqual(outward.z, 1, accuracy: 1e-8, "Blueprint callouts use the actual opening side after replay.")
    }

    @MainActor
    func testHoleFromFaceListStartsAtFaceCentroidAndKeepsViewportPlacement() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let bottom = try await Self.planarFace(of: stock, geometry: service) {
            $0.normal.z < -0.9 && abs($0.origin.z) < 1e-5
        }
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Hole Placement.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value

        document.select(.init(kind: .face, version: stock.version, key: bottom.key),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let defaultCommand = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let centered) = try defaultCommand.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole from the face list.")
        }
        XCTAssertLessThan(simd_distance(centered.frame.world(centered.center), SIMD3(30, 20, 0)), 1e-8)

        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let drilled = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(drilled.scene.properties.volume, stock.scene.properties.volume - 31.25 * .pi, accuracy: 1e-6)
        document.undo()

        let click = SIMD3<Double>(12, 18, 0)
        document.select(.init(kind: .face, version: stock.version, key: bottom.key, location: click),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let pickedCommand = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let clicked) = try pickedCommand.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole from the viewport pick.")
        }
        XCTAssertLessThan(simd_distance(clicked.frame.world(clicked.center), click), 1e-8)
        document.cancelEditing()
    }

    @MainActor
    func testHoleStartsOnExactThinAnnularFaceFromListAndViewport() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let bound = SketchEntity(.circle(center: .zero, radius: 30))
        let opening = SketchEntity(.circle(center: .zero, radius: 29.99))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: [bound, opening]))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Thin Annular Stock.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value

        // The display mesh's largest triangle centroid lies inside the exact hole.
        // Also exercise an approximate viewport hit inside the analytic rim.
        let tessellatedHit = SIMD3<Double>(29.95, 0, 10)
        let missesMaterial = try await service.contains(tessellatedHit, onPlanarFace: top.key, of: stock.scene.solid)
        XCTAssertFalse(missesMaterial)
        for hit in [nil, tessellatedHit] {
            document.select(.init(kind: .face, version: stock.version, key: top.key, location: hit),
                            additive: false, generation: document.viewportGeneration)
            document.beginCommand(.hole)
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            let draft = try XCTUnwrap(document.command, document.error ?? "Expected a Hole on the selected face.")
            guard case .hole(let centered) = try draft.feature(unit: document.unit).parameters else {
                return XCTFail("Expected a Hole draft.")
            }
            let point = centered.frame.world(centered.center)
            let liesOnFace = try await service.contains(point, onPlanarFace: top.key, of: stock.scene.solid)
            XCTAssertTrue(liesOnFace)
            XCTAssertEqual(hypot(point.x, point.y), 29.99, accuracy: 1e-8)
            if hit != nil { XCTAssertEqual(point.y, 0, accuracy: 1e-8) }

            func place(at approximateHit: SIMD3<Double>) async throws {
                document.select(.init(kind: .face, version: stock.version, key: top.key, location: approximateHit),
                                additive: false, generation: document.viewportGeneration)
                for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
            }
            try await place(at: SIMD3(0, 29.95, 10))
            let relocated = try XCTUnwrap(document.command?.hole)
            XCTAssertEqual(try relocated.dimensionValue(.centerX, unit: document.unit), 0, accuracy: 1e-8)
            XCTAssertEqual(try relocated.dimensionValue(.centerY, unit: document.unit), 29.99, accuracy: 1e-8)

            document.changeCommand {
                $0.patternKind = .rectangular
                $0.patternRows = "2"
            }
            document.toggleHolePatternPick(.columnStep)
            try await place(at: SIMD3(-29.95, 0, 10))
            document.toggleHolePatternPick(.rowStep)
            try await place(at: SIMD3(0, -29.95, 10))
            guard case .rectangular(let grid) = try document.command?.repetitionPattern(unit: document.unit) else {
                return XCTFail("Expected a rectangular hole pattern.")
            }
            XCTAssertEqual(grid.columnSpacing, -29.99, accuracy: 1e-8)
            XCTAssertEqual(grid.rowSpacing, -59.98, accuracy: 1e-8)

            document.changeCommand { $0.patternKind = .circular }
            document.toggleHolePatternPick(.center)
            try await place(at: tessellatedHit)
            guard case .circular(let circle) = try document.command?.repetitionPattern(unit: document.unit) else {
                return XCTFail("Expected a circular hole pattern.")
            }
            XCTAssertEqual(circle.center.x, 29.99, accuracy: 1e-8)
            XCTAssertEqual(circle.center.y, 0, accuracy: 1e-8)
            XCTAssertEqual(document.command?.hole, relocated, "Pattern picks must keep the authored seed.")
            document.changeCommand { $0.patternKind = .none }
            document.previewCommand()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the center on the trimmed face to preview.")
            document.applyPreview()
            XCTAssertEqual(document.part.states[draft.id], .valid)
            XCTAssertLessThan(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, stock.scene.properties.volume)
            document.undo()
        }
    }

    @MainActor
    func testSupersededHolePointCannotChangeTheDraftOrPreview() async throws {
        let entered = expectation(description: "Initial Hole point lookup entered OCCT")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let armed = hold.withLock { value in
                defer { value = false }
                return value
            }
            if armed {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let side = try await Self.planarFace(of: stock, geometry: service) { $0.normal.x < -0.9 }
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Hole Pick Queries.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        func click(_ x: Double, _ y: Double) {
            document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(x, y, 8)),
                            additive: false, generation: document.viewportGeneration)
        }
        click(20, 20)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        document.changeCommand { $0.patternKind = .circular }
        let before = try XCTUnwrap(document.command)
        document.toggleHolePatternPick(.center)
        hold.withLock { $0 = true }
        click(25, 30)
        await fulfillment(of: [entered], timeout: 4)
        XCTAssertTrue(document.isPlacingHolePoint)
        document.previewCommand()
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.isWorking)
        document.select(.init(kind: .face, version: stock.version, key: side.key, location: SIMD3(0, 20, 4)),
                        additive: false, generation: document.viewportGeneration)
        XCTAssertFalse(document.isPlacingHolePoint)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        XCTAssertEqual(document.holePatternPick, .center)
        XCTAssertEqual(document.command, before)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertFalse(document.isPlacingHolePoint)
        XCTAssertEqual(document.command, before)

        click(31, 16)
        click(42, 22)
        release.signal()
        for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
        let positioned = try XCTUnwrap(document.command)
        guard case .hole(let hole) = try positioned.feature(unit: document.unit).parameters else {
            return XCTFail("Expected the final Hole draft.")
        }
        XCTAssertLessThan(simd_distance(hole.center, Point2(42, 22)), 1e-8)
        XCTAssertEqual(positioned.circularCenterX, before.circularCenterX)
        XCTAssertEqual(positioned.circularCenterY, before.circularCenterY)
        XCTAssertNil(document.error)
        XCTAssertFalse(document.dirty)
    }

    @MainActor
    func testHoleViewportPickNearShiftedFaceEdgePreservesTrimmedCenter() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let move = Feature(.transform(.init(translation: SIMD3(0.00045, 0, 0))), inputs: [.target(stock.version)])
        try await append(move, to: history)
        let shifted = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: shifted, at: 8, geometry: service)
        let click = SIMD3<Double>(0.00048, 20, 8)
        let inside = try await service.contains(click, onPlanarFace: top.key, of: shifted.scene.solid)
        let roundedOutside = try await service.contains(SIMD3(0, 20, 8), onPlanarFace: top.key, of: shifted.scene.solid)
        XCTAssertTrue(inside)
        XCTAssertFalse(roundedOutside)

        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Shifted Hole Placement.maccad")
        try await NativePackage.save(package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        document.select(.init(kind: .face, version: shifted.version, key: top.key, location: click),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let command = try XCTUnwrap(document.command, document.error ?? "")
        let draft = try XCTUnwrap(command.hole)
        XCTAssertEqual(try Dimensions.length(draft.centerX, unit: .m), 0)
        XCTAssertEqual(try draft.dimensionValue(.centerX, unit: .m), click.x, accuracy: 1e-10)

        document.previewCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid hole near the edge.")
        document.applyPreview()
        XCTAssertEqual(document.part.states[command.id], .valid)
        XCTAssertEqual(document.part.bodies.first?.id, shifted.id)
    }

    @MainActor
    func testSketchPatternLayoutPicksTheSolvedCenterAndCommitsTheShownPattern() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let pivot = Point2(30, 20)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(45, 20), radius: 2)
        try draft.positionedCircle(center: pivot, radius: 1)
        draft.entities[1].construction = true
        let sketch = Feature(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)])
        try await append(sketch, to: history)
        let document = SceneDocument(geometry: service, recoveryRoot: try TestScratch.directory)
        await document.openCopy(history.current.package).value
        document.selectFeature(sketch.id)
        document.beginCommand(.cut)
        document.changeCommand {
            $0.extent = .throughAll
            $0.patternKind = .circular
            $0.circularCount = "(6 + 2) / 2"
        }
        document.setUsesStartOffset(true)
        document.changeCommand { $0.startOffset = "5" }
        let startFrame = top.frame.offsetAlongNormal(by: 5)
        document.orient(.isometric, animated: false)
        let size = CGSize(width: 800, height: 600)
        let pane = CGRect(origin: .zero, size: size)
        let camera = document.camera
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let exact = try XCTUnwrap(camera.screenPoint(startFrame.world(pivot), matrix: matrix, size: size))
        let cursor = CGPoint(x: exact.x + 3, y: exact.y - 2)
        document.togglePatternCenterPicking()
        XCTAssertEqual(document.patternCenterPickPrompt, "Click the start plane to place the center.")
        let oldGeneration = document.viewportGeneration
        document.cancelCommand()
        XCTAssertNotNil(document.command)
        XCTAssertFalse(document.isPickingPatternCenter)
        document.togglePatternCenterPicking()
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil, generation: oldGeneration)
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "180" }
        document.changeCommand(livePreview: true) { $0.circularSweep = "360" }
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.isWorking, "Scrubbing should keep the canvas ready to accept the center.")
        XCTAssertNil(document.preview)
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                   generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingPatternCenter)
        let layout = try XCTUnwrap(document.viewportSketchPatternLayout)
        XCTAssertEqual(layout.frame, startFrame)
        guard case .circular(let pattern) = layout.pattern else { return XCTFail("Expected a circular pattern.") }
        let solved = try XCTUnwrap(document.part.sketches[sketch.id]?.solution.sketch)
        let center = try XCTUnwrap(solved.point(SketchRef(draft.entities[1].id, .center)))
        XCTAssertEqual(pattern.center, center)
        let outlines = layout.outlines(in: .init(camera: camera, size: size, aspect: Float(size.width / size.height),
                                                comparesBlueprint: false))
        XCTAssertEqual(outlines.count, 5) // Four cuts and a center marker. The construction circle is omitted.
        let rotatedStart = try XCTUnwrap(outlines[1].spans.first?.first)
        XCTAssertLessThan(simd_distance(rotatedStart, startFrame.world(Point2(30, 37))), 1e-8)

        document.previewCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the cuts shown in the layout.")
        XCTAssertNil(document.viewportSketchPatternLayout)
        document.togglePatternCenterPicking()
        XCTAssertNil(document.preview)
        document.cancelCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Cancel should resume the prior cut preview.")
        document.applyPreview()
        let cut = try XCTUnwrap(document.part.package.manifest.features.last)
        guard case .extrude(let params) = cut.parameters else { return XCTFail("Expected an editable patterned cut.") }
        XCTAssertEqual(params.pattern, layout.pattern)
        XCTAssertEqual(params.startOffset, 5)
        let body = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(body.scene.properties.volume, (2400 - 16 * .pi) * 8, accuracy: 1e-6)
        XCTAssertEqual(body.id, stock.id)
    }

    @MainActor
    func testCircularBodyPatternPicksAnExactDatumCenterAndResumesPreview() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        defer {
            document.cancelOperations()
            try? FileManager.default.removeItem(at: directory)
        }
        await document.openCopy(package).value
        let committed = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.bodyPattern)
        XCTAssertFalse(document.canPickPatternCenter)
        document.changeCommand {
            $0.patternKind = .circular
            $0.patternPlane = .xz
            $0.circularCount = "3"
            $0.circularCenterX = "10 mm"
            $0.circularCenterY = "8 mm"
        }
        XCTAssertTrue(document.canPickPatternCenter)

        let frame = SketchFrame(.xz)
        let size = CGSize(width: 800, height: 600)
        let pane = CGRect(origin: .zero, size: size)
        func matrix() -> simd_float4x4 {
            document.camera.matrix(aspect: Float(size.width / size.height), relativeTo: document.camera.center)
        }
        func click(_ cursor: CGPoint, in viewportPane: CGRect? = nil, section: ViewportSection? = nil,
                   generation: UUID? = nil) {
            document.pickPatternCenter(at: cursor, size: size, matrix: matrix(), pane: viewportPane ?? pane,
                                       section: section, generation: generation ?? document.viewportGeneration)
        }
        func center(of feature: Feature) throws -> Point2 {
            guard case .bodyPattern(let parameters) = feature.parameters,
                  case .circular(let pattern) = parameters.pattern else {
                throw SketchError.invalid("Expected a circular Body Pattern.")
            }
            XCTAssertEqual(parameters.plane, .xz)
            return pattern.center
        }
        func draftCenter() throws -> Point2 {
            try center(of: XCTUnwrap(document.command).feature(unit: document.unit))
        }
        func waitForPreview() async throws {
            for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Body Pattern preview.")
        }

        document.orient(.top, animated: false)
        document.togglePatternCenterPicking()
        let retiredGeneration = document.viewportGeneration
        click(CGPoint(x: 500, y: 400))
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), Point2(10, 8))
        document.cancelCommand()
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertNil(document.preview)

        document.lookAtPatternPlane(animated: false)
        XCTAssertGreaterThan(simd_dot(SIMD3<Double>(document.camera.eyeDirection), frame.normal), 0.9999)
        let origin = try XCTUnwrap(document.camera.screenPoint(frame.origin, matrix: matrix(), size: size))
        let nearOrigin = CGPoint(x: origin.x + 3, y: origin.y - 2)
        XCTAssertTrue(pane.contains(nearOrigin))
        document.togglePatternCenterPicking()
        click(nearOrigin, generation: retiredGeneration)
        click(nearOrigin, in: CGRect(x: nearOrigin.x + 1, y: 0, width: 40, height: size.height))
        click(nearOrigin, section: ViewportSection(axis: .y, offset: 1))
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), Point2(10, 8))
        click(nearOrigin)
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), .zero)
        XCTAssertNil(document.preview)

        document.previewCommand()
        try await waitForPreview()
        document.togglePatternCenterPicking()
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "270" }
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.preview)
        document.cancelCommand()
        try await waitForPreview()
        let originalProposal = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        XCTAssertEqual(try center(of: originalProposal), .zero)

        let exact = Point2(15.00043, 22.00044)
        let offOrigin = try XCTUnwrap(document.camera.screenPoint(frame.world(exact), matrix: matrix(), size: size))
        document.togglePatternCenterPicking()
        click(offOrigin)
        XCTAssertFalse(document.isPickingPatternCenter)
        try await waitForPreview()
        let picked = try draftCenter()
        XCTAssertEqual(picked.x, exact.x, accuracy: 0.00002)
        XCTAssertEqual(picked.y, exact.y, accuracy: 0.00002)
        let updatedProposal = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        XCTAssertEqual(try center(of: updatedProposal), picked)
        let shownX = try XCTUnwrap(document.command?.circularCenterX)
        XCTAssertEqual(try Dimensions.length(shownX, unit: document.unit), 15, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, committed)

        document.togglePatternCenterPicking()
        document.changeCommand { $0.patternPlane = .yz }
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertEqual(document.part.package.manifest, committed)
    }

    @MainActor
    func testFaceBodyPatternCenterSnapsToTheResolvedCentroidAndCancelsFaceLookup() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let tilt = Feature(.transform(RigidTransform(rotation: SIMD3(.pi / 6, 0, 0), translation: SIMD3(12, 5, 10))),
                           inputs: [.target(stock.version)])
        try await append(tilt, to: history)
        let support = try XCTUnwrap(history.current.bodies.first)
        let normal = SIMD3<Double>(0, -0.5, sqrt(3) / 2)
        var key: String?
        for candidate in support.scene.mesh.planarFaceKeys.compactMap({ support.scene.mesh.faceReferences[$0] }) {
            let face = try await geometry.plane(ofFace: candidate, on: support.scene.solid)
            if simd_distance(face.normal, normal) < 1e-8 { key = candidate; break }
        }
        let face = try XCTUnwrap(key)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        defer {
            document.cancelOperations()
            try? FileManager.default.removeItem(at: directory)
        }
        await document.openCopy(history.current.package).value
        let committed = document.part.package.manifest
        document.selectBody(support.id)
        document.beginCommand(.bodyPattern)
        document.changeCommand {
            $0.patternKind = .circular
            $0.circularCenterX = "8 mm"
        }
        let canceled = try XCTUnwrap(document.setBodyPatternFace(support.version, key: face))
        document.cancelCommand()
        await canceled.value
        XCTAssertFalse(document.isPickingModelPlaneFace)
        XCTAssertEqual(document.command?.kind, .bodyPattern)
        XCTAssertNil(document.command?.patternFace)

        let accepted = try XCTUnwrap(document.setBodyPatternFace(support.version, key: face))
        await accepted.value
        XCTAssertEqual(document.command?.patternFace, .face(support.version, face))
        let frame = try XCTUnwrap(document.command?.bodyPatternFrame)
        XCTAssertEqual(document.viewportBodyPatternGuide?.frame, frame)
        XCTAssertEqual(document.viewportBodyPatternGuide?.showsAxes, true)
        document.lookAtPatternPlane(animated: false)
        XCTAssertGreaterThan(simd_dot(SIMD3<Double>(document.camera.eyeDirection), normal), 0.9999)
        let size = CGSize(width: 800, height: 600)
        let matrix = document.camera.matrix(aspect: Float(size.width / size.height), relativeTo: document.camera.center)
        let origin = try XCTUnwrap(document.camera.screenPoint(frame.origin, matrix: matrix, size: size))
        let cursor = CGPoint(x: origin.x + 3, y: origin.y + 2)
        let pane = CGRect(origin: .zero, size: size)
        let formerGeneration = document.viewportGeneration
        document.togglePatternCenterPicking()
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                   generation: formerGeneration)
        XCTAssertTrue(document.isPickingPatternCenter)
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                   generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingPatternCenter)
        let record = try XCTUnwrap(document.command).feature(unit: document.unit)
        guard case .bodyPattern(let parameters) = record.parameters, case .circular(let circular) = parameters.pattern else {
            return XCTFail("Expected a circular Face Body Pattern.")
        }
        XCTAssertEqual(circular.center, .zero)
        XCTAssertEqual(parameters.faceFrame, frame)
        XCTAssertEqual(document.part.package.manifest, committed)
    }

    func testPatternPlanePickingAndSignedLayoutUseTheViewportLens() throws {
        var camera = Camera()
        let frame = SketchFrame(origin: SIMD3(90_000, -90_000, 10), xDirection: SIMD3(0, 1, 0),
                                yDirection: SIMD3(0, 0, 1))
        camera.fit(minimum: frame.origin - SIMD3(repeating: 10), maximum: frame.origin + SIMD3(repeating: 10))
        camera.projection = .perspective
        let size = CGSize(width: 800, height: 600)
        let aspect = Float(size.width / size.height)
        let target = frame.world(Point2(3, 4))
        for lens in [Camera.Projection.perspective, .orthographic] {
            let matrix = camera.matrix(aspect: aspect, projection: lens, relativeTo: camera.center)
            let cursor = try XCTUnwrap(camera.screenPoint(target, matrix: matrix, size: size))
            let intersection = try XCTUnwrap(camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor,
                                                           size: size, matrix: matrix))
            XCTAssertLessThan(simd_distance(intersection, target), 1e-5)
        }
        let entity = SketchEntity(.line(Point2(3, 4), Point2(7, 5)))
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: aspect, comparesBlueprint: true)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -5, rowSpacing: 6)
        let rect = SketchPatternLayout(profile: CADID(), frame: frame, entities: [entity], pattern: .rectangular(grid))
        XCTAssertEqual(rect.outlines(in: projection).last?.spans.first?.first, frame.world(Point2(-2, 10)))
        let circle = try CircularCutPattern(count: 3, center: .zero, sweep: -.pi / 2)
        let circular = SketchPatternLayout(profile: rect.profile, frame: frame, entities: [entity], pattern: .circular(circle))
        let finalCopy = try XCTUnwrap(circular.outlines(in: projection)[2].spans.first?.first)
        XCTAssertLessThan(simd_distance(finalCopy, frame.world(Point2(4, -3))), 1e-8)
        camera.angles = Camera.Orientation.front.angles
        let edgeOn = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        XCTAssertNil(camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: CGPoint(x: 400, y: 300),
                                  size: size, matrix: edgeOn))
    }

    @MainActor
    func testEscapeStopsHolePatternCenterPickingBeforeItDiscardsTheHoleDraft() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Hole Center Pick.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        let part = document.part.package.manifest

        document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(27, 18, 8)),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        document.changeCommand {
            $0.hole?.diameter = "3 mm"
            $0.hole?.depth = "6 mm"
            $0.patternKind = .circular
            $0.circularCount = "3"
            $0.circularCenterX = "22 mm"
            $0.circularCenterY = "19 mm"
        }
        let draft = try XCTUnwrap(document.command)
        document.toggleHolePatternPick(.center)
        XCTAssertEqual(document.holePatternPick, .center)

        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertEqual(document.command, draft)
        XCTAssertEqual(document.part.package.manifest, part)

        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the initial hole pattern to preview.")
        document.toggleHolePatternPick(.center)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "180" }
        XCTAssertEqual(document.holePatternPick, .center)
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.preview)
        document.cancelCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Cancel should restore the hole pattern preview.")
        XCTAssertEqual(document.command?.circularCenterX, draft.circularCenterX)
        XCTAssertEqual(document.command?.circularCenterY, draft.circularCenterY)

        document.toggleHolePatternPick(.center)
        document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(25, 20, 8)),
                        additive: false, generation: document.viewportGeneration)
        for _ in 0..<200 where document.isPlacingHolePoint || document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(document.holePatternPick)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Picking a new center should resume the preview.")
        let result = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        guard case .hole(let parameters) = result.parameters, case .circular(let pattern)? = parameters.pattern else {
            return XCTFail("Expected a circular Hole preview.")
        }
        XCTAssertEqual(pattern.center.x, 25, accuracy: 1e-8)
        XCTAssertEqual(pattern.center.y, 20, accuracy: 1e-8)
        XCTAssertEqual(pattern.sweep, .pi, accuracy: 1e-8)

        document.cancelCommand()
        XCTAssertNil(document.command)
        XCTAssertFalse(document.editing)
        XCTAssertEqual(document.part.package.manifest, part)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor
    func testPlanarSplineFacesFromSTEPCanSupportPatternedHoles() async throws {
        let service = geometry
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/planar-and-bowed-nurbs.step")
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.bodies.count, 2)
        let stock = try XCTUnwrap(document.part.bodies.first { $0.scene.properties.minimum.x < 50 })
        let bowed = try XCTUnwrap(document.part.bodies.first { $0.scene.properties.minimum.x > 50 })
        XCTAssertEqual(stock.scene.mesh.planarFaceKeys.count, 6)
        XCTAssertEqual(bowed.scene.mesh.planarFaceKeys.count, 5)
        let curvedKeys = Set(bowed.scene.mesh.faceKeys).subtracting(bowed.scene.mesh.planarFaceKeys)
        XCTAssertEqual(curvedKeys.count, 1)
        let curved = try XCTUnwrap(bowed.scene.mesh.faceReferences[try XCTUnwrap(curvedKeys.first)])
        do {
            _ = try await service.frame(of: curved, on: bowed.scene.solid)
            XCTFail("The bowed spline must not be treated as a plane.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
        }

        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let moved = try await service.transform(stock.scene.solid,
                                                by: .init(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(5, 50, 15)))
        let movedMesh = try await service.mesh(for: moved)
        XCTAssertEqual(movedMesh.planarFaceKeys.count, 6)
        var oppositePlanes: [Double] = []
        for key in movedMesh.planarFaceKeys.compactMap({ movedMesh.faceReferences[$0] }) {
            let frame = try await service.frame(of: key, on: moved)
            if frame.normal.y < -0.99 {
                XCTAssertEqual(frame.origin.y, 40, accuracy: 1e-6)
                let inside = try await service.contains(SIMD3(35, 40, 35), onPlanarFace: key, of: moved)
                XCTAssertTrue(inside)
                oppositePlanes.append(frame.normal.y)
            } else if frame.normal.y > 0.99 {
                XCTAssertEqual(frame.origin.y, 50, accuracy: 1e-6)
                oppositePlanes.append(frame.normal.y)
            }
        }
        XCTAssertEqual(oppositePlanes.count, 2)

        document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(15, 20, 10)),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        document.changeCommand {
            $0.hole?.diameter = "4"
            $0.hole?.depthKind = .throughAll
            $0.patternKind = .rectangular
            $0.columnSpacing = "20"
        }
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let drilled = try XCTUnwrap(document.part.bodies.first { $0.id == stock.id })
        XCTAssertEqual(drilled.scene.properties.volume, 24_000 - 80 * .pi, accuracy: 1e-6)
        let drilledTop = try await Self.topFace(of: drilled, at: 10, geometry: service)
        for x in [15.0, 35.0] {
            let opening = try await service.contains(SIMD3(x, 20, 10), onPlanarFace: drilledTop.key, of: drilled.scene.solid)
            XCTAssertFalse(opening)
        }
        let bridge = try await service.contains(SIMD3(25, 20, 10), onPlanarFace: drilledTop.key, of: drilled.scene.solid)
        XCTAssertTrue(bridge)
        document.cancelOperations()
    }

    @MainActor
    func testHoleCenterMustBeOnTheTrimmedCounterboreSeat() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let center = Point2(23, 17)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: .throughAll,
                                            entrance: .counterbore(diameter: 8, depth: 2))
        let bore = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(bore, to: history)
        let bored = try XCTUnwrap(history.current.bodies.first)
        let seat = try await Self.topFace(of: bored, at: 10, geometry: service)
        let inputs: [FeatureInput] = [.target(bored.version), .face(bored.version, seat.key)]
        let revision = history.current.package.manifest.revision
        let overVoid = try HoleParameters(frame: seat.frame, center: center + Point2(1.5, 0), diameter: 2, depth: .blind(2))
        do {
            try await append(Feature(.hole(overVoid), inputs: inputs), to: history)
            return XCTFail("The center is inside the seat's opening even though the tool intersects the surrounding wall.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
            XCTAssertEqual(failure.fields, [.centerX, .centerY])
        }
        XCTAssertEqual(history.current.package.manifest.revision, revision)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Counterbore Seat.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        document.select(.init(kind: .face, version: bored.version, key: seat.key),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let command = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let defaultHole) = try command.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole on the seat.")
        }
        let landsOnSeat = try await service.contains(defaultHole.frame.world(defaultHole.center), onPlanarFace: seat.key,
                                                    of: bored.scene.solid)
        XCTAssertTrue(landsOnSeat)
        document.cancelEditing()

        let onSeat = try HoleParameters(frame: seat.frame, center: center + Point2(3, 0), diameter: 1, depth: .blind(2))
        try await append(Feature(.hole(onSeat), inputs: inputs), to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(bored.scene.properties.volume - result.scene.properties.volume, .pi / 2, accuracy: 1e-6)

        history.undo()
        let encoded = try JSONEncoder().encode(overVoid)
        var original = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(original.removeValue(forKey: "centerOnFace") as? Bool, true)
        let oldHole = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: original))
        XCTAssertFalse(oldHole.requiresCenterOnFace)
        let olderFeature = Feature(.hole(oldHole), inputs: inputs)
        try await append(olderFeature, to: history)
        try await NativePackage.save(history.current.package, to: file)
        let replay = try await PartEvaluator(geometry: service).evaluate(NativePackage.open(file))
        XCTAssertEqual(replay.states[olderFeature.id], .valid)
        let oldVolume = try XCTUnwrap(replay.bodies.first).scene.properties.volume
        XCTAssertLessThan(oldVolume, bored.scene.properties.volume)

        await document.openPart(file, replacing: true).value
        document.selectFeature(olderFeature.id)
        document.editSelected()
        let oldDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(try oldDraft.feature(unit: document.unit).parameters, .hole(oldHole))
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), bored.scene.properties.volume - oldVolume, accuracy: 1e-8)
        document.applyPreview()
        XCTAssertNil(document.previewRemovedVolume)
        XCTAssertEqual(document.part.states[olderFeature.id], .valid)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, oldVolume, accuracy: 1e-8)

        document.selectFeature(olderFeature.id)
        document.editSelected()
        document.changeCommand { $0.hole?.centerX = Dimensions.format(oldHole.center.x + 0.1, unit: document.unit) }
        let moved = try XCTUnwrap(document.command)
        guard case .hole(let movedHole) = try moved.feature(unit: document.unit).parameters else {
            return XCTFail("Expected updated Hole parameters.")
        }
        XCTAssertTrue(movedHole.requiresCenterOnFace)
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNil(document.previewRemovedVolume)
        XCTAssertEqual(document.inputIssue?.fields, [.centerX, .centerY])
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, oldVolume, accuracy: 1e-8)
    }

    func testHolePlacementGuideUsesPlanarDimensionsIndependentlyOfDepth() throws {
        let frame = SketchFrame(.xy)
        let target = BodyVersion(CADID(), CADID())
        var command = ModelCommand(kind: .hole, target: target, amount: "")
        command.hole = HoleCommandDraft(frame: frame, support: .face(target, "top"), unit: .mm)
        command.hole?.centerX = "20"
        command.hole?.centerY = "25"
        command.hole?.entrance = .counterbore
        let pattern = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 10, rowSpacing: -15)
        command.loadPattern(.rectangular(pattern), unit: .mm)
        let feature = try command.feature(unit: .mm)
        guard case .hole(let parameters) = feature.parameters else { return XCTFail("Expected a Hole.") }
        let complete = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(complete, HolePlacementGuide(parameters: parameters, frame: frame))
        XCTAssertEqual(complete.centers, [Point2(20, 25), Point2(30, 25), Point2(20, 10), Point2(30, 10)])
        XCTAssertEqual(complete.radii, [2.5, 4])

        command.hole?.depth = "0"
        command.hole?.entranceDepth = ""
        XCTAssertThrowsError(try command.feature(unit: .mm))
        XCTAssertEqual(command.holePlacementGuide(unit: .mm), complete)

        command.hole?.entrance = .countersink
        command.hole?.entranceAngle = "180"
        XCTAssertThrowsError(try command.feature(unit: .mm))
        XCTAssertEqual(command.holePlacementGuide(unit: .mm), complete)

        command.patternRows = "0"
        command.hole?.entranceDiameter = "4"
        let seed = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(seed.centers, [Point2(20, 25)])
        XCTAssertEqual(seed.radii, [2.5])
        command.hole?.diameter = ""
        XCTAssertNil(command.holePlacementGuide(unit: .mm))
    }

    @MainActor
    func testHoleSketchCenterChecklistKeepsItsPreviewAndBlueprintEntrance() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 14)
        let entry = try await Self.topFace(of: stock, at: 14, geometry: service)
        let expectedCenters = [Point2(13, 12), Point2(31, 17), Point2(44, 29)]
        var sketch = SketchDraft()
        let first = try sketch.positionedCircle(center: expectedCenters[0], radius: 2)
        let second = try sketch.positionedCircle(center: expectedCenters[1], radius: 3)
        let arc = SketchEntity(.arc(center: expectedCenters[2], radius: 3, startAngle: 0, sweep: .pi), construction: true)
        sketch.entities.append(arc)
        let outside = try sketch.positionedCircle(center: Point2(66, 29), radius: 2)
        let selected = [first, second, arc.id]
        let layout = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: sketch, planeOffset: 18)),
                             inputs: [.datum(.xy)], name: "Mounting Layout")
        try await append(layout, to: history)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        document.select(.init(kind: .face, version: stock.version, key: entry.key, location: SIMD3(27, 18, 14)),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        func waitForPreview() async throws {
            for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await waitForPreview()
        document.changeCommand {
            $0.hole?.depthKind = .throughAll
            $0.hole?.entrance = .counterbore
            $0.setPatternKind(.rectangular, unit: .mm)
        }
        document.setUsesHoleSketchCenters(true)
        XCTAssertEqual(document.holeLayoutOptions(for: try XCTUnwrap(document.command)).map(\.id), [layout.id])
        document.setHoleLayoutSketch(layout.id)
        XCTAssertEqual(document.command?.hole?.sketchCenters, selected + [outside])
        document.setUsesHoleSketchCenters(false)
        XCTAssertEqual(document.command?.patternKind, .rectangular)
        document.setUsesHoleSketchCenters(true)
        document.setHoleSketchCenters(selected)
        let command = try XCTUnwrap(document.command)
        XCTAssertFalse(command.supportsPattern)
        let guide = try XCTUnwrap(document.holeGuide(for: command))
        XCTAssertEqual(guide.centers, expectedCenters)
        XCTAssertEqual(guide.radii, [2.5, 4])
        XCTAssertTrue(guide.patternedCenters.isEmpty)

        document.previewCommand()
        try await waitForPreview()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let settled = try XCTUnwrap(document.previewBodies.first)
        let removed = 3 * Double.pi * (pow(4, 2) * 2.5 + pow(2.5, 2) * (14 - 2.5))
        XCTAssertEqual(settled.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-6)

        document.setHoleSketchCenters(selected + [outside])
        try await waitForPreview()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertEqual(document.inputIssue?.subshapeKey, outside.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)
        document.setHoleSketchCenters(selected)
        try await waitForPreview()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()

        let feature = try XCTUnwrap(document.selectedRecord)
        let current = try XCTUnwrap(document.part.bodies.first)
        let frame = try XCTUnwrap(document.part.holeLayoutFrames[feature.id])
        XCTAssertEqual(feature.inputs, [.target(stock.version), .face(stock.version, entry.key), .profile(layout.id)])
        guard case .hole(let parameters) = feature.parameters else { return XCTFail("Expected a layout Hole.") }
        XCTAssertEqual(parameters.sketchCenters, selected)
        var camera = Camera()
        camera.fit(minimum: current.scene.properties.minimum, maximum: current.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let lens = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: CGSize(width: 800, height: 600),
                                                     displayScale: 2))
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: current.scene.mesh,
                                           sketchCenters: expectedCenters)
        let leader = try XCTUnwrap(anchors.visiblePoint(in: lens, on: current.version, bodies: [current]))
        let hit = try XCTUnwrap(lens.pick(at: leader, kind: .edge, in: [current], radius: 0.05))
        let rim = try XCTUnwrap(current.scene.mesh.circularEdges.first { $0.key == hit.meshOrdinal })
        XCTAssertEqual(rim.radius, 4, accuracy: 1e-7)
        document.editSelected()
        XCTAssertEqual(document.command?.hole?.layoutSketch, layout.id)
        XCTAssertEqual(document.command?.hole?.sketchCenters, selected)
        document.cancelOperations()
    }

    @MainActor
    func testPatternedHoleReplaysAndReopensAsAnEditableFeature() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, extrusion) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let center = Point2(42, 20)
        let patternCenter = Point2(30, 20)
        let circle = try CircularCutPattern(count: 4, center: patternCenter, sweep: 2 * .pi)
        let sink = HoleParameters.Entrance.countersink(diameter: 8, angle: .pi / 2)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4,
                                            depth: .throughAll, entrance: sink, pattern: .circular(circle))
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let hole = Feature(.hole(parameters), inputs: inputs)
        try await append(hole, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(drilled.scene.properties.volume, 2400 * 8 - 4 * .pi * (32 + 32.0 / 3), accuracy: 0.001)
        let sourceRim = try holeRim(in: drilled, center: center, height: 0)
        let copiedRim = try holeRim(in: drilled, center: Point2(30, 32), height: 0)
        XCTAssertNotEqual(copiedRim, sourceRim)

        var edited = history.current.package
        edited.manifest.features[1].parameters = .extrude(.init(distance: 17))
        try history.commit(try await history.prepare(edited, editing: extrusion.id))
        let thicker = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(thicker.scene.properties.volume, 2400 * 17 - 4 * .pi * (68 + 32.0 / 3), accuracy: 0.001)
        XCTAssertEqual(try holeRim(in: thicker, center: Point2(30, 32), height: 0), copiedRim)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Patterned Countersink.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(url).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[hole.id], .valid)
        guard case .hole(let restored)? = document.part.package.manifest.features.first(where: { $0.id == hole.id })?.parameters else {
            return XCTFail("Expected the original circular Hole to reopen.")
        }
        XCTAssertNil(restored.pitchCircle)
        XCTAssertEqual(restored.center, center)
        document.selectFeature(hole.id)
        document.editSelected()
        var draft = try XCTUnwrap(document.command)
        XCTAssertEqual(try draft.feature(unit: document.unit).parameters, .hole(parameters))
        let layout = try XCTUnwrap(draft.hole?.layoutFrame)
        let guide = HolePlacementGuide(parameters: parameters, frame: layout)
        XCTAssertEqual(guide.radii, [2, 4])
        XCTAssertEqual(guide.centers.count, 4)
        for (actual, expected) in zip(guide.centers, [Point2(42, 20), Point2(30, 32), Point2(18, 20), Point2(30, 8)]) {
            XCTAssertEqual(actual.x, expected.x, accuracy: 1e-8)
            XCTAssertEqual(actual.y, expected.y, accuracy: 1e-8)
        }
        XCTAssertFalse(guide.lines.isEmpty)
        XCTAssertTrue(guide.lines.allSatisfy { abs($0.z - 17) < 1e-6 })
        draft.hole?.entrance = .counterbore
        draft.hole?.entranceDepth = "3"
        draft.hole?.centerX = "15"
        draft.hole?.centerY = "10"
        draft.patternKind = .rectangular
        draft.patternColumns = "2"
        draft.patternRows = "2"
        draft.columnSpacing = "20"
        draft.rowSpacing = "20"
        edited = history.current.package
        edited.manifest.features[2] = try draft.feature(unit: document.unit)
        try history.commit(try await history.prepare(edited, editing: hole.id))
        let counterbored = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(counterbored.scene.properties.volume, 2400 * 17 - 4 * .pi * (68 + 36), accuracy: 0.001)
        for point in [Point2(15, 10), Point2(35, 10), Point2(15, 30), Point2(35, 30)] {
            _ = try holeRim(in: counterbored, center: point, height: 0)
        }
    }

    @MainActor
    func testNamedPitchCircleRebuildsCounterborePositionsAndReopens() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let circular = try CircularCutPattern(count: 3, center: Point2(30, 20), sweep: -.pi)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(40, 20), diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 2),
                                            pattern: .circular(circular), pitchCircle: pitch)
        let fields: [(field: ModelInputError.Field, name: String, kind: ParameterKind)] = [
            (.pitchDiameter, "bolt_pcd", .length), (.seedAngle, "seed_clocking", .angle),
            (.patternCenterX, "bolt_center_x", .length), (.patternCenterY, "bolt_center_y", .length),
            (.sweep, "bolt_sweep", .angle)
        ]
        let expressions = try fields.map { field, name, _ in
            FeatureExpression(field: field, formula: try ParameterFormula(name, unit: .mm))
        }
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                           expressions: expressions)
        let version = BodyVersion(stock.id, hole.id)

        func namedValues(_ values: [String]) throws -> [DocumentParameter] {
            try zip(fields, values).map { field, value in
                .init(name: field.name, kind: field.kind, formula: try ParameterFormula(value, unit: .mm))
            }
        }

        func check(_ part: PartEvaluation, orbit: Point2, diameter: Double, angle: Double, sweep: Double,
                   centers: [Point2]) throws {
            XCTAssertEqual(part.active, [stock.id: version])
            XCTAssertEqual(part.states[hole.id], .valid)
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(saved.expressions, expressions)
            XCTAssertEqual(saved.inputs, hole.inputs)
            guard case .hole(let result) = saved.parameters,
                  case .circular(let pattern)? = result.pattern else { return XCTFail("Expected a circular Hole.") }
            XCTAssertEqual(result.pitchCircle, try .init(diameter: diameter, seedAngle: angle))
            XCTAssertEqual(pattern.center, orbit)
            XCTAssertEqual(pattern.sweep, sweep, accuracy: 1e-12)
            XCTAssertEqual(simd_distance(result.center, try XCTUnwrap(centers.first)), 0, accuracy: 1e-9)

            let body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            let shaftVolume = Double.pi * 4 * 8
            let counterboreVolume = Double.pi * (9 - 4) * 2
            let expectedVolume = 19_200 - Double(centers.count) * (shaftVolume + counterboreVolume)
            XCTAssertEqual(body.scene.properties.volume, expectedVolume, accuracy: 1e-7)
            let mesh = body.scene.mesh
            for (height, radius) in [(0.0, 2.0), (8.0, 3.0)] {
                let rims = mesh.circularEdges.filter {
                    abs($0.radius - radius) < 1e-9 && abs(mesh.worldPoint($0.center).z - height) < 1e-9
                }
                XCTAssertEqual(rims.count, centers.count)
                for center in centers {
                    let world = SIMD3(center.x, center.y, height)
                    XCTAssertTrue(rims.contains { simd_distance(mesh.worldPoint($0.center), world) < 1e-9 },
                                  "Missing the analytic circular rim at \(world).")
                }
            }
        }

        let initialCenters = [Point2(40, 20), Point2(30, 10), Point2(20, 20)]
        var setup = history.current.package
        setup.manifest.setParameters(try namedValues(["20 mm", "0 deg", "30 mm", "20 mm", "-180 deg"]))
        setup.manifest.features.append(hole)
        try history.commit(try await history.prepare(setup, editing: hole.id))
        try check(history.current, orbit: Point2(30, 20), diameter: 20, angle: 0, sweep: -.pi, centers: initialCenters)

        let step = 7 * sqrt(3.0)
        let editedCenters = [Point2(26, 36), Point2(26 + step, 15), Point2(26 - step, 15)]
        var edit = history.current.package
        edit.manifest.setParameters(try namedValues(["28 mm", "90 deg", "26 mm", "22 mm", "-360 deg"]))
        let candidate = try await history.prepare(edit)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try check(history.current, orbit: Point2(26, 22), diameter: 28, angle: .pi / 2, sweep: -2 * .pi, centers: editedCenters)

        var offStock = history.current.package
        offStock.manifest.setParameters(try namedValues(["100 mm", "90 deg", "26 mm", "22 mm", "-360 deg"]))
        do {
            _ = try await history.prepare(offStock, editing: hole.id)
            XCTFail("The seed must remain on the trimmed support face.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(Set(failure.fields), [.pitchDiameter, .seedAngle])
        }

        history.undo()
        try check(history.current, orbit: Point2(30, 20), diameter: 20, angle: 0, sweep: -.pi, centers: initialCenters)
        history.redo()
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Counterbore Bolt Circle.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        try check(reopened, orbit: Point2(26, 22), diameter: 28, angle: .pi / 2, sweep: -2 * .pi, centers: editedCenters)
    }

    @MainActor
    func testFaceCentroidBoltCircleFollowsTheTrimmedStockThroughUndoAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let thickness = 8.0
        let openingRadius = 5.0
        let initialOpening = Point2(8, 8)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: initialOpening, radius: openingRadius)))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let extrusion = Feature(.extrude(.init(distance: thickness)), inputs: [.profile(sketch.id)])
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: stock, at: thickness, geometry: service)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let pattern = try CircularCutPattern(count: 4, center: Point2(2, -1), sweep: 2 * .pi)
        let parameters = try HoleParameters(frame: top.frame, pitchCircle: pitch, diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 2),
                                            circularPattern: pattern, placementOrigin: .faceCentroid)
        let offsetExpression = try FeatureExpression(field: .patternCenterX, formula: ParameterFormula("bolt_offset", unit: .mm))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                           expressions: [offsetExpression])
        let version = BodyVersion(stock.id, hole.id)

        func offsetParameter(_ value: Int) throws -> DocumentParameter {
            try .init(name: "bolt_offset", kind: .length, formula: ParameterFormula("\(value) mm", unit: .mm))
        }

        func check(_ part: PartEvaluation, lower: Point2, width: Double, offset: Double) throws {
            let outerArea = width * 40
            let openingArea = Double.pi * openingRadius * openingRadius
            let outerCenter = lower + Point2(width / 2, 20)
            let opening = lower + initialOpening
            let centroid = (outerCenter * outerArea - opening * openingArea) / (outerArea - openingArea)
            let layout = try XCTUnwrap(part.holeLayoutFrames[hole.id])
            XCTAssertEqual(simd_distance(layout.origin, SIMD3(centroid.x, centroid.y, thickness)), 0, accuracy: 1e-8)
            XCTAssertEqual(layout.xDirection, top.frame.xDirection)
            XCTAssertEqual(layout.yDirection, top.frame.yDirection)
            XCTAssertEqual(part.active, [stock.id: version])
            XCTAssertEqual(part.states[hole.id], .valid)
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])

            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(saved.inputs, hole.inputs)
            XCTAssertEqual(saved.expressions, [offsetExpression])
            guard case .hole(let value) = saved.parameters, case .circular(let pattern)? = value.pattern else {
                return XCTFail("Expected a circular Hole pattern.")
            }
            XCTAssertEqual(value.placementOrigin, .faceCentroid)
            XCTAssertEqual(pattern.center, Point2(offset, -1))

            let body = try XCTUnwrap(part.versions[version])
            let holeVolume = Double.pi * (4 * thickness + (9 - 4) * 2)
            XCTAssertEqual(body.scene.properties.volume, (outerArea - openingArea) * thickness - 4 * holeVolume, accuracy: 1e-7)
            let mesh = body.scene.mesh
            let counterboreRims = mesh.circularEdges.filter {
                abs($0.radius - 3) < 1e-8 && abs(mesh.worldPoint($0.center).z - thickness) < 1e-8
            }
            XCTAssertEqual(counterboreRims.count, 4)
            for radial in [Point2(10, 0), Point2(0, 10), Point2(-10, 0), Point2(0, -10)] {
                let center = centroid + Point2(offset, -1) + radial
                let point = SIMD3(center.x, center.y, thickness)
                XCTAssertTrue(counterboreRims.contains { simd_distance(mesh.worldPoint($0.center), point) < 1e-8 },
                              "No counterbore rim at \(point).")
            }
        }

        var setup = history.current.package
        setup.manifest.setParameters([try offsetParameter(2)])
        setup.manifest.features.append(hole)
        try history.commit(try await history.prepare(setup, editing: hole.id))
        try check(history.current, lower: .zero, width: 60, offset: 2)

        let displacement = Point2(12, -7)
        var resized = draft
        func moved(_ point: Point2) -> Point2 {
            point + displacement + Point2(point.x == 60 ? 10 : 0, 0)
        }
        for index in resized.entities.indices {
            switch resized.entities[index].curve {
            case .line(let first, let second):
                resized.entities[index].curve = .line(moved(first), moved(second))
            case .circle(let center, let radius):
                resized.entities[index].curve = .circle(center: center + displacement, radius: radius)
            default: return XCTFail("Expected the stock rectangle and its round cutout.")
            }
        }
        var edit = history.current.package
        edit.manifest.features[0].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: resized))
        edit.manifest.setParameters([try offsetParameter(5)])
        let candidate = try await history.prepare(edit, editing: sketch.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try check(history.current, lower: displacement, width: 70, offset: 5)

        history.undo()
        try check(history.current, lower: .zero, width: 60, offset: 2)
        history.redo()
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Centroid Bolt Circle.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try check(try await history.prepareOpen(NativePackage.open(file)), lower: displacement, width: 70, offset: 5)
    }

    func testRebasingAHoleLayoutRetainsTheSeedOrbitAndTheirFormulas() throws {
        let frame = SketchFrame(.xy)
        let centroid = SketchFrame(origin: SIMD3(30, 20, 0), xDirection: frame.xDirection, yDirection: frame.yDirection)
        let body = BodyVersion(CADID(), CADID())
        let support = FeatureInput.face(body, "top")
        let pattern = try CircularCutPattern(count: 4, center: Point2(32, 20), sweep: 2 * .pi)
        let hole = try HoleParameters(frame: frame, center: Point2(42, 20), diameter: 4, depth: .throughAll,
                                      pattern: .circular(pattern))
        let seed = try FeatureExpression(field: .centerX, formula: ParameterFormula("seed_x", unit: .mm))
        let orbit = try FeatureExpression(field: .patternCenterX, formula: ParameterFormula("orbit_x", unit: .mm))
        let values: [String: ParameterValue] = ["seed_x": .init(kind: .length, value: 42), "orbit_x": .init(kind: .length, value: 32)]
        var command = ModelCommand(kind: .hole, target: body, amount: "")
        command.hole = HoleCommandDraft(hole, support: support, unit: .mm)
        command.loadPattern(.circular(pattern), unit: .mm)
        command = command.usingParameters(values, expressions: [seed, orbit])

        try command.setHolePlacementOrigin(.faceCentroid, layoutFrame: centroid, unit: .mm)
        let rebased = try command.feature(unit: .mm)
        guard case .hole(let relative) = rebased.parameters, case .circular(let relativePattern)? = relative.pattern else {
            return XCTFail("Expected the circular Hole after changing origins.")
        }
        XCTAssertEqual(relative.placementOrigin, .faceCentroid)
        XCTAssertEqual(relative.center, Point2(12, 0))
        XCTAssertEqual(relativePattern.center, Point2(2, 0))
        let layout = try XCTUnwrap(command.hole?.layoutFrame)
        XCTAssertEqual(layout.world(relative.center), frame.world(hole.center))
        XCTAssertEqual(layout.world(relativePattern.center), frame.world(pattern.center))
        for source in [seed, orbit] {
            let formula = try XCTUnwrap(rebased.expressions.first { $0.field == source.field }?.formula)
            XCTAssertEqual(try formula.references(), try source.formula.references())
        }

        try command.centerHoleOnPlacementOrigin(unit: .mm)
        let centered = try command.feature(unit: .mm)
        guard case .hole(let centeredHole) = centered.parameters, case .circular(let centeredPattern)? = centeredHole.pattern else {
            return XCTFail("Expected the circular Hole after centering the orbit.")
        }
        XCTAssertEqual(centeredPattern.center, .zero)
        XCTAssertEqual(centeredHole.center, Point2(10, 0))
        XCTAssertNil(centered.expressions.first { $0.field == .patternCenterX })
        XCTAssertEqual(try XCTUnwrap(centered.expressions.first { $0.field == .centerX }).formula.references(), ["seed_x"])

        command.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        try command.setHolePlacementOrigin(.authoredFrame, layoutFrame: frame, unit: .mm)
        guard case .hole(let restored) = try command.feature(unit: .mm).parameters,
              case .circular(let restoredPattern)? = restored.pattern else {
            return XCTFail("Expected the circular Hole after restoring the authored origin.")
        }
        XCTAssertEqual(restored.placementOrigin, .authoredFrame)
        XCTAssertEqual(restoredPattern.center, Point2(30, 20))
        XCTAssertEqual(restored.center, Point2(40, 20))
        XCTAssertEqual(restored.pitchCircle, try .init(diameter: 20, seedAngle: 0))
    }

    func testPitchCircleRejectsInvalidDimensions() {
        let invalid: [(diameter: Double, angle: Double, field: ModelInputError.Field)] = [
            (0, 0, .pitchDiameter), (100_001, 0, .pitchDiameter), (.infinity, 0, .pitchDiameter),
            (20, -2 * .pi - 0.001, .seedAngle), (20, 2 * .pi + 0.001, .seedAngle), (20, .nan, .seedAngle)
        ]
        for value in invalid {
            XCTAssertThrowsError(try HoleParameters.PitchCircle(diameter: value.diameter, seedAngle: value.angle)) {
                XCTAssertEqual(($0 as? ModelInputError)?.fields, [value.field])
            }
        }
    }

    @MainActor
    func testHoleDepthKeepsAUniqueStockFaceThroughEditAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        func parameters(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let hole = Feature(.hole(try parameters(.throughAll)), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(hole, to: history)
        let through = try XCTUnwrap(history.current.bodies.first)
        let throughBottom = try await Self.planarFace(of: through, geometry: service) { $0.normal.z < -0.9 }
        let sketch = Feature(.sketch(.init(frame: throughBottom.frame, draft: SketchDraft())),
                             inputs: [.face(through.version, throughBottom.key)])
        try await append(sketch, to: history)

        let areaBefore = try await service.measure(through.scene.solid, key: throughBottom.key, kind: .area).0
        XCTAssertEqual(areaBefore, 2400 - 16 * .pi, accuracy: 1e-8)
        var edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(.blind(6)))
        let blind = try await history.prepare(edited, editing: hole.id)
        XCTAssertTrue(blind.downstreamProblems.isEmpty)
        XCTAssertEqual(blind.result.states[sketch.id], .valid)
        try history.commit(blind)
        let blindBody = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(blindBody.version, through.version)
        let areaAfter = try await service.measure(blindBody.scene.solid, key: throughBottom.key, kind: .area).0
        XCTAssertEqual(areaAfter, 2400, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.states[sketch.id], .valid)
        history.redo()
        XCTAssertEqual(history.current.states[sketch.id], .valid)

        let blindBottom = try await Self.planarFace(of: blindBody, geometry: service) { $0.normal.z < -0.9 }
        let secondSketch = Feature(.sketch(.init(frame: blindBottom.frame, draft: SketchDraft())),
                                   inputs: [.face(blindBody.version, blindBottom.key)])
        try await append(secondSketch, to: history)
        edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(.throughAll))
        let restored = try await history.prepare(edited, editing: hole.id)
        XCTAssertTrue(restored.downstreamProblems.isEmpty)
        XCTAssertEqual(restored.result.states[secondSketch.id], .valid)
        try history.commit(restored)

        let move = Feature(.transform(.init(translation: SIMD3(3, 4, 2))), inputs: [.target(through.version)])
        try await append(move, to: history)
        let movedVersion = try XCTUnwrap(history.current.bodies.first?.version)
        let rotation = 0.25
        let turn = Feature(.transform(.init(rotation: SIMD3(0, 0, rotation), translation: SIMD3(7, -4, 3))),
                           inputs: [.target(movedVersion)])
        try await append(turn, to: history)
        let turned = try XCTUnwrap(history.current.bodies.first)
        let turnedBottom = try await Self.planarFace(of: turned, geometry: service) { $0.normal.z < -0.9 }
        let movedSketch = Feature(.sketch(.init(frame: turnedBottom.frame, draft: SketchDraft())),
                                  inputs: [.face(turned.version, turnedBottom.key)])
        try await append(movedSketch, to: history)
        edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(.blind(6)))
        let movedBlind = try await history.prepare(edited, editing: hole.id)
        XCTAssertTrue(movedBlind.downstreamProblems.isEmpty)
        try history.commit(movedBlind)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Retained Stock Face.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        for feature in [sketch, secondSketch, movedSketch] {
            XCTAssertEqual(reopened.states[feature.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == feature.id }?.inputs, feature.inputs)
        }
        let reopenedBody = try XCTUnwrap(reopened.bodies.first)
        let (area, center) = try await service.measure(reopenedBody.scene.solid, key: turnedBottom.key, kind: .area)
        XCTAssertEqual(area, 2400, accuracy: 1e-8)
        XCTAssertEqual(center.x, 33 * cos(rotation) - 24 * sin(rotation) + 7, accuracy: 1e-8)
        XCTAssertEqual(center.y, 33 * sin(rotation) + 24 * cos(rotation) - 4, accuracy: 1e-8)
        XCTAssertEqual(center.z, 5, accuracy: 1e-8)
    }

    @MainActor
    func testTwoHoleRoleChangesKeepLegacySupportThroughMoveAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, extrusion) = try await makeStock(in: history, thickness: 10)
        let stockTop = try await Self.topFace(of: stock, at: 10, geometry: service)
        var drilled = stock
        for x in [15.0, 45.0] {
            let bottom = try await Self.planarFace(of: drilled, geometry: service) {
                $0.normal.z < -0.9 && abs($0.origin.z) < 1e-6
            }
            let parameters = try HoleParameters(frame: bottom.frame, center: Point2(x, -20),
                                                diameter: 4, depth: .blind(8))
            let drill = Feature(.hole(parameters), inputs: [.target(drilled.version), .face(drilled.version, bottom.key)])
            try await append(drill, to: history)
            drilled = try XCTUnwrap(history.current.bodies.first)
        }
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, 0.3), translation: SIMD3(3, 4, 2))),
                           inputs: [.target(drilled.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: moved, at: 12, geometry: service)
        // The earlier naming stream hashed both retained roles and the final transform.
        let legacyKey = ["retained", "retained", "modified"].reduce(stockTop.key) { key, role in
            let tuple = Data("[\"history\",\"\(role)\",[\"\(key)\"]]".utf8)
            return "shape/" + SHA256.hash(data: tuple).map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertNotEqual(legacyKey, top.key)
        XCTAssertEqual(moved.scene.mesh.preferredFaceReference(legacyKey), top.key)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 2, depth: .blind(1))
        let finish = Feature(.hole(parameters), inputs: [.target(moved.version), .face(moved.version, legacyKey)])
        try await append(finish, to: history)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Multiple Stock Face Revisions.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let legacy = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(legacy.states[finish.id], .valid)
        XCTAssertEqual(legacy.package.manifest.features.last?.inputs, finish.inputs)
        history.open(legacy)

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        document.selectFeature(finish.id)
        document.editSelected()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.command?.hole?.support, .face(moved.version, legacyKey))
        XCTAssertEqual(document.viewportSubshapePicks.map(\.key), [top.key])
        let intended = Point2(31, 20)
        document.select(.init(kind: .face, version: moved.version, key: top.key, location: top.frame.world(intended)),
                        additive: false, generation: document.viewportGeneration)
        for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
        let positioned = try XCTUnwrap(document.command?.hole)
        XCTAssertEqual(try positioned.dimensionValue(.centerX, unit: .mm), intended.x, accuracy: 1e-9)
        XCTAssertEqual(try positioned.dimensionValue(.centerY, unit: .mm), intended.y, accuracy: 1e-9)
        document.cancelEditing()
        let legacySupport = FeatureInput.face(moved.version, legacyKey)
        document.showSketch(.init(frame: top.frame, support: legacySupport))
        XCTAssertNotNil(document.sketch?.supportOutline)
        XCTAssertEqual(document.sketch?.support, legacySupport)
        document.cancelEditing()

        var package = history.current.package
        let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == extrusion.id })
        package.manifest.features[index].parameters = .extrude(.init(distance: 6))
        let thin = try await history.prepare(package, editing: extrusion.id)
        let stableInputs: [FeatureInput] = [.target(moved.version), .face(moved.version, top.key)]
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, finish.inputs)
        XCTAssertTrue(thin.downstreamProblems.isEmpty)
        XCTAssertEqual(thin.result.states[finish.id], .valid)
        XCTAssertEqual(thin.result.package.manifest.features.last?.inputs, stableInputs)
        try history.commit(thin)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, finish.inputs)
        XCTAssertEqual(history.current.states[finish.id], .valid)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, stableInputs)
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.states[finish.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, stableInputs)
        let replayed = try XCTUnwrap(reopened.versions[moved.version])
        let (area, center) = try await service.measure(replayed.scene.solid, key: top.key, kind: .area)
        XCTAssertEqual(area, 2400 - 8 * .pi, accuracy: 1e-8)
        XCTAssertEqual(center.z, 8, accuracy: 1e-8)
    }

    @MainActor
    func testBooleanPocketKeepsToolDerivedFloorAfterTheToolHoleChangesDepth() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        var cutterDraft = SketchDraft()
        try cutterDraft.rectangle(Point2(15, 10), Point2(45, 30))
        let toolProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: cutterDraft)), inputs: [.datum(.xy)])
        try await append(toolProfile, to: history)
        let toolExtrusion = Feature(.extrude(.init(distance: 7)), inputs: [.profile(toolProfile.id)])
        try await append(toolExtrusion, to: history)
        let tool = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == toolExtrusion.id })
        let lift = Feature(.transform(.init(translation: SIMD3(0, 0, 7))), inputs: [.target(tool.version)])
        try await append(lift, to: history)
        let raised = try XCTUnwrap(history.current.bodies.first { $0.id == tool.id })
        let toolTop = try await Self.topFace(of: raised, at: 14, geometry: service)
        func toolPassage(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: toolTop.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let passage = Feature(.hole(try toolPassage(.throughAll)), inputs: [.target(raised.version), .face(raised.version, toolTop.key)])
        try await append(passage, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first { $0.id == tool.id })
        let pocket = Feature(.boolean(.cut), inputs: [.target(stock.version), .tool(drilled.version)])
        try await append(pocket, to: history)
        let cut = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(cut.id, stock.id)
        XCTAssertNil(history.current.active[tool.id])
        let floor = try await Self.topFace(of: cut, at: 7, geometry: service)
        let firstArea = try await service.measure(cut.scene.solid, key: floor.key, kind: .area).0
        XCTAssertEqual(firstArea, 600 - 16 * .pi, accuracy: 1e-8)
        let sketch = Feature(.sketch(.init(frame: floor.frame, draft: SketchDraft())), inputs: [.face(cut.version, floor.key)])
        try await append(sketch, to: history)
        let floorHole = Feature(.hole(try .init(frame: floor.frame, center: Point2(20, 15), diameter: 2, depth: .blind(2))),
                                inputs: [.target(cut.version), .face(cut.version, floor.key)])
        try await append(floorHole, to: history)

        var edited = history.current.package
        let passageIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == passage.id })
        edited.manifest.features[passageIndex].parameters = .hole(try toolPassage(.blind(3)))
        let changed = try await history.prepare(edited, editing: passage.id)
        XCTAssertTrue(changed.downstreamProblems.isEmpty)
        XCTAssertEqual(changed.result.states[sketch.id], .valid)
        XCTAssertEqual(changed.result.states[floorHole.id], .valid)
        try history.commit(changed)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Boolean Pocket Floor.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        for feature in [sketch, floorHole] {
            XCTAssertEqual(reopened.states[feature.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == feature.id }?.inputs, feature.inputs)
        }
        let replayedPocket = try XCTUnwrap(reopened.versions[cut.version])
        let replayedFloor = try await service.measure(replayedPocket.scene.solid, key: floor.key, kind: .area).0
        XCTAssertEqual(replayedFloor, 600, accuracy: 1e-8)
        let result = try XCTUnwrap(reopened.bodies.first)
        XCTAssertEqual(result.version, BodyVersion(stock.id, floorHole.id))
        XCTAssertEqual(result.scene.properties.volume, 22_200 - 2 * .pi, accuracy: 1e-8)

        var joined = history.current.package
        let pocketIndex = try XCTUnwrap(joined.manifest.features.firstIndex { $0.id == pocket.id })
        joined.manifest.features[pocketIndex].parameters = .boolean(.union)
        let removedFloor = try await history.prepare(joined, editing: pocket.id)
        XCTAssertEqual(removedFloor.result.states[pocket.id], .valid)
        XCTAssertEqual(removedFloor.downstreamProblems.map(\.id), [sketch.id, floorHole.id])
        XCTAssertTrue(removedFloor.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
    }

    @MainActor
    func testStockFaceReferenceSurvivesFilletChamferAndSecondCut() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        func holeParameters(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let drill = Feature(.hole(try holeParameters(.throughAll)), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(drill, to: history)

        func stockEdge(_ body: EvaluatedBody, at height: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map { $0 + mesh.origin }
                guard let first = points.first, let last = points.last, simd_distance(first, last) > 59 else { return false }
                return points.allSatisfy { abs($0.z - height) < 1e-8 && abs($0.y) < 1e-8 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let drilled = try XCTUnwrap(history.current.bodies.first)
        let fillet = Feature(.fillet(0.6), inputs: [.target(drilled.version), .edge(drilled.version, try stockEdge(drilled, at: 10))])
        try await append(fillet, to: history)
        let rounded = try XCTUnwrap(history.current.bodies.first)
        let chamfer = Feature(.chamfer(0.5), inputs: [.target(rounded.version), .edge(rounded.version, try stockEdge(rounded, at: 0))])
        try await append(chamfer, to: history)
        let finished = try XCTUnwrap(history.current.bodies.first)

        var pocket = SketchDraft()
        try pocket.positionedCircle(center: Point2(13, 15), radius: 2)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: pocket)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let cut = Feature(.extrude(.init(distance: 3, mode: .cut)), inputs: [.profile(profile.id), .target(finished.version)])
        try await append(cut, to: history)
        let cutBody = try XCTUnwrap(history.current.bodies.first)
        let underside = try await Self.planarFace(of: cutBody, geometry: service) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-8 }
        var childDraft = SketchDraft()
        try childDraft.positionedCircle(center: Point2(12, -12), radius: 2)
        let child = Feature(.sketch(.init(frame: underside.frame, draft: childDraft)), inputs: [.face(cutBody.version, underside.key)])
        try await append(child, to: history)
        let before = try await service.measure(cutBody.scene.solid, key: underside.key, kind: .area).0
        XCTAssertEqual(before, 2370 - 20 * .pi, accuracy: 1e-8)

        var edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try holeParameters(.blind(6)))
        let candidate = try await history.prepare(edited, editing: drill.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        for feature in [fillet, chamfer, cut, child] { XCTAssertEqual(candidate.result.states[feature.id], .valid) }
        try history.commit(candidate)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Finished Stock Face.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        XCTAssertEqual(reopened.states[child.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, child.inputs)
        let reopenedBody = try XCTUnwrap(reopened.bodies.first)
        let after = try await service.measure(reopenedBody.scene.solid, key: underside.key, kind: .area).0
        XCTAssertEqual(after, 2370 - 4 * .pi, accuracy: 1e-8)

        var slot = SketchDraft()
        try slot.rectangle(Point2(28, -5), Point2(32, 45))
        edited = history.current.package
        let profileIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == profile.id })
        edited.manifest.features[profileIndex].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: slot))
        let split = try await history.prepare(edited, editing: profile.id)
        XCTAssertEqual(split.result.states[cut.id], .valid)
        guard case .blocked? = split.result.states[child.id] else { return XCTFail("A split stock face must stay ambiguous.") }
        XCTAssertEqual(split.downstreamProblems.map(\.id), [child.id])
    }

    @MainActor
    func testCutWithTwoStockFaceDescendantsKeepsSupportAmbiguous() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        var pocket = SketchDraft()
        try pocket.positionedCircle(center: Point2(30, 20), radius: 4)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: pocket)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let cut = Feature(.extrude(.init(distance: 4, mode: .cut)), inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let pocketed = try XCTUnwrap(history.current.bodies.first)
        let bottom = try await Self.planarFace(of: pocketed, geometry: service) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-7 }
        let sketch = Feature(.sketch(.init(frame: bottom.frame, draft: SketchDraft())), inputs: [.face(pocketed.version, bottom.key)])
        try await append(sketch, to: history)

        var slot = SketchDraft()
        try slot.rectangle(Point2(28, -5), Point2(32, 45))
        var edited = history.current.package
        edited.manifest.features[2].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: slot))
        let split = try await history.prepare(edited, editing: profile.id)
        XCTAssertEqual(split.result.states[cut.id], .valid)
        XCTAssertEqual(split.downstreamProblems.map(\.id), [sketch.id])
        guard case .blocked? = split.result.states[sketch.id] else { return XCTFail("A split stock face must stay ambiguous.") }
        XCTAssertEqual(try XCTUnwrap(split.result.bodies.first).scene.properties.volume, 24000 - 4 * 40 * 4, accuracy: 1e-8)
        XCTAssertEqual(history.current.states[sketch.id], .valid)
    }

    @MainActor
    func testCoincidentCircularExtrudeCutKeepsLegacyFloorAndReplaysPatternEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let frame = SketchFrame(.xy)
        let center = Point2(30, 20)
        let circleId = try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-9000-000000000051\"".utf8))
        let profile = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [
            SketchEntity(.circle(center: center, radius: 5), id: circleId)
        ]))), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let original = try CircularCutPattern(count: 2, center: center, sweep: .pi / 2)
        let cut = Feature(.extrude(.init(distance: 6, mode: .cut, pattern: .circular(original))),
                          inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let pocketed = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(pocketed.scene.properties.volume, 24_000 - 150 * .pi, accuracy: 1e-8)
        // Previous versions stored the one intact floor with both copied cap names.
        let oldFloor = "shape/1128120502d8e8167f12792cf60ec532f0b671ce9a2b10600c583d1fd9a64bad"
        let (area, location) = try await service.measure(pocketed.scene.solid, key: oldFloor, kind: .area)
        XCTAssertEqual(area, 25 * .pi, accuracy: 1e-8)
        XCTAssertEqual(location.z, 6, accuracy: 1e-8)
        let floorFrame = try await service.frame(of: oldFloor, on: pocketed.scene.solid)
        let layout = Feature(.sketch(.init(frame: floorFrame, draft: SketchDraft())), inputs: [.face(pocketed.version, oldFloor)])
        try await append(layout, to: history)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Legacy Round Pattern.maccad")
        try await NativePackage.save(history.current.package, to: source)
        history.open(try await history.prepareOpen(NativePackage.open(source)))
        XCTAssertEqual(history.current.states[layout.id], .valid)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, layout.inputs)

        let seven = try CircularCutPattern(count: 7, center: center, sweep: 1e-6)
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == cut.id })
        edit.manifest.features[index].parameters = .extrude(.init(distance: 6, mode: .cut, pattern: .circular(seven)))
        let changed = try await history.prepare(edit, editing: cut.id)
        XCTAssertTrue(changed.downstreamProblems.isEmpty)
        try history.commit(changed)
        let revised = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(revised.scene.properties.volume, 24_000 - 150 * .pi, accuracy: 1e-8)
        XCTAssertEqual(Set(revised.scene.mesh.faceKeys).count, Set(pocketed.scene.mesh.faceKeys).count)
        XCTAssertEqual(history.current.states[layout.id], .valid)
        XCTAssertNotEqual(history.current.package.manifest.features.last?.inputs, layout.inputs)
        let revisedFile = directory.appendingPathComponent("Revised Round Pattern.maccad")
        try await NativePackage.save(history.current.package, to: revisedFile)
        let reopened = try await history.prepareOpen(NativePackage.open(revisedFile))
        XCTAssertEqual(reopened.states[layout.id], .valid)

        // Changing the same pattern to Through All removes the floor, but must
        // still cut exactly one through opening at this previously failing sweep.
        edit = history.current.package
        edit.manifest.features[index].parameters = .extrude(.init(distance: 6, mode: .cut, extent: .throughAll,
                                                                  pattern: .circular(seven)))
        let through = try await history.prepare(edit, editing: cut.id)
        XCTAssertEqual(through.downstreamProblems.map(\.id), [layout.id])
        let pierced = try XCTUnwrap(through.result.bodies.first)
        XCTAssertEqual(pierced.scene.properties.volume, 24_000 - 250 * .pi, accuracy: 1e-8)
        _ = try holeRim(in: pierced, center: center, height: 0, radius: 5)
        _ = try holeRim(in: pierced, center: center, height: 10, radius: 5)
    }

    @MainActor
    func testCircularExtrudeCutCoalescesOnlyExactlyCenteredRoundProfiles() async throws {
        func patternedVolume(_ draft: SketchDraft, depth: Double, extent: ExtrudeParameters.Extent,
                             pattern: CircularCutPattern) async throws -> Double {
            let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
            let (stock, _) = try await makeStock(in: history, thickness: 10)
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            let cut = Feature(.extrude(.init(distance: depth, mode: .cut, extent: extent, pattern: .circular(pattern))),
                              inputs: [.profile(profile.id), .target(stock.version)])
            try await append(cut, to: history)
            return try XCTUnwrap(history.current.bodies.first).scene.properties.volume
        }

        let pivot = Point2(30, 20)
        let offset = Point2(30.001, 20)
        let smallOffset = SketchDraft(entities: [SketchEntity(.circle(center: offset, radius: 5))])
        let pair = try CircularCutPattern(count: 2, center: pivot, sweep: 2 * .pi)
        let distance = 2 * (offset.x - pivot.x)
        let overlap = 50 * acos(distance / 10) - distance / 2 * sqrt(100 - distance * distance)
        let throughVolume = try await patternedVolume(smallOffset, depth: 1, extent: .throughAll, pattern: pair)
        XCTAssertEqual(throughVolume, 24_000 - 10 * (50 * .pi - overlap), accuracy: 1e-8)

        let mixed = SketchDraft(entities: [
            SketchEntity(.circle(center: pivot, radius: 5)), SketchEntity(.circle(center: pivot, radius: 2)),
            SketchEntity(.circle(center: Point2(14, 20), radius: 1))
        ])
        let four = try CircularCutPattern(count: 4, center: pivot, sweep: 2 * .pi)
        let pocketVolume = try await patternedVolume(mixed, depth: 6, extent: .distance, pattern: four)
        XCTAssertEqual(pocketVolume, 24_000 - 150 * .pi, accuracy: 1e-8)
    }

    @MainActor
    func testHolePatternReportsStockMissesWithoutFlaggingOverlaps() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: geometry)
        let opening = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 10, depth: .throughAll)
        try await append(Feature(.hole(opening), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let opened = try XCTUnwrap(history.current.bodies.first)
        let face = try await Self.topFace(of: opened, at: 10, geometry: geometry)
        let seed = Point2(10, 20)
        func drilling(_ pattern: CutPattern) throws -> Feature.Parameters {
            .hole(try HoleParameters(frame: face.frame, center: seed, diameter: 4, depth: .throughAll, pattern: pattern))
        }
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let patterned = Feature(try drilling(.rectangular(grid)),
                               inputs: [.target(opened.version), .face(opened.version, face.key)])
        try await append(patterned, to: history)
        let diagnostics = try XCTUnwrap(history.current.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(diagnostics.positionsWithoutMaterial, [2, 4])
        XCTAssertEqual(diagnostics.coincidentPositions, [])
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, 24_000 - 330 * .pi, accuracy: 1e-8)

        let overlap = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 2, rowSpacing: 0)
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == patterned.id })
        edit.manifest.features[index].parameters = try drilling(.rectangular(overlap))
        let revised = try await history.prepare(edit, editing: patterned.id)
        let overlapDiagnostics = try XCTUnwrap(revised.result.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(overlapDiagnostics.positionsWithoutMaterial, [])
        XCTAssertEqual(overlapDiagnostics.coincidentPositions, [])
        let pairOverlap = 8 * acos(0.5) - sqrt(12.0)
        let expected = 24_000 - 10 * (37 * .pi - 2 * pairOverlap)
        XCTAssertEqual(try XCTUnwrap(revised.result.bodies.first).scene.properties.volume, expected, accuracy: 1e-8)

        let exact = try CircularCutPattern(count: 4, center: seed, sweep: 1e-6)
        edit.manifest.features[index].parameters = try drilling(.circular(exact))
        let coalesced = try await history.prepare(edit, editing: patterned.id)
        let circularDiagnostics = try XCTUnwrap(coalesced.result.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(circularDiagnostics.positionsWithoutMaterial, [])
        XCTAssertEqual(circularDiagnostics.coincidentPositions, [2, 3, 4])
        XCTAssertEqual(try XCTUnwrap(coalesced.result.bodies.first).scene.properties.volume, 24_000 - 290 * .pi, accuracy: 1e-8)

        let reused = try await history.prepare(history.current.package)
        XCTAssertEqual(reused.result.patternCutDiagnostics[patterned.id], diagnostics)
        let reopened = try await history.prepareOpen(history.current.package)
        XCTAssertEqual(reopened.patternCutDiagnostics[patterned.id], diagnostics)
    }

    @MainActor
    func testRectangularHoleOmissionsKeepTheirRowsAndColumnsAcrossParametricReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let grid = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 20, rowSpacing: 20)
        let seed = Point2(10, 10)
        func parameters(omitting omissions: Set<HolePatternPosition> = []) throws -> HoleParameters {
            try HoleParameters(frame: top.frame, center: seed, diameter: 4, depth: .throughAll,
                               pattern: .rectangular(grid), omittedPositions: omissions)
        }
        func columns(_ value: Int) throws -> DocumentParameter {
            try .init(name: "grid_columns", kind: .number, formula: ParameterFormula("\(value)", unit: .mm))
        }
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let expression = FeatureExpression(field: .columns, formula: try ParameterFormula("grid_columns", unit: .mm))
        let hole = Feature(.hole(try parameters()), inputs: inputs, expressions: [expression])
        var initial = history.current.package
        initial.manifest.setParameters([try columns(3)])
        initial.manifest.features.append(hole)
        try history.commit(try await history.prepare(initial, editing: hole.id))
        let full = try XCTUnwrap(history.current.bodies.first)
        let stockVolume = 19_200.0
        let boreVolume = 32 * Double.pi
        XCTAssertEqual(full.scene.properties.volume, stockVolume - 6 * boreVolume, accuracy: 1e-7)
        let retained = try holeRim(in: full, center: Point2(10, 30), height: 8)
        let omitted: Set<HolePatternPosition> = [.rectangular(row: 2, column: 2), .rectangular(row: 2, column: 3)]
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == hole.id })
        edit.manifest.features[index].parameters = .hole(try parameters(omitting: omitted))
        try history.commit(try await history.prepare(edit, editing: hole.id))
        let sparse = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(sparse.version, full.version)
        XCTAssertEqual(sparse.scene.properties.volume, stockVolume - 4 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(try holeRim(in: sparse, center: Point2(10, 30), height: 8), retained)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [5, 6])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])

        edit = history.current.package
        edit.manifest.setParameters([try columns(2)])
        try history.commit(try await history.prepare(edit))
        let narrow = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(narrow.scene.properties.volume, stockVolume - 3 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Dormant Grid Position.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        guard case .hole(let restored)? = reopened.package.manifest.features.first(where: { $0.id == hole.id })?.parameters else {
            return XCTFail("The saved rectangular hole pattern did not reopen.")
        }
        XCTAssertEqual(restored.omittedPositions, omitted)
        XCTAssertEqual(reopened.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        history.open(reopened)

        edit = history.current.package
        edit.manifest.setParameters([try columns(4)])
        try history.commit(try await history.prepare(edit))
        let wider = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(wider.version, full.version)
        XCTAssertEqual(wider.scene.properties.volume, stockVolume - 4 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(try holeRim(in: wider, center: Point2(10, 30), height: 8), retained)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [6, 7])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [4, 8])
        history.undo()
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        history.redo()
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [6, 7])
    }

    @MainActor
    func testCircularHoleOmissionKeepsAngularPositionsAndPreviewsTheWholeCountersink() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let orbit = try CircularCutPattern(count: 4, center: Point2(30, 20), sweep: -2 * .pi)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(42, 20), diameter: 4,
                                            depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2),
                                            pattern: .circular(orbit))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(hole, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        let retained = try holeRim(in: drilled, center: Point2(30, 32), height: 0)
        let fullVolume = drilled.scene.properties.volume
        let position = HolePatternPosition.circular(instance: 2)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        document.selectFeature(hole.id)
        document.editSelected()
        document.toggleHolePatternPosition(.circular(instance: 1))
        XCTAssertEqual(try document.command?.feature(unit: .mm).parameters, .hole(parameters))
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.toggleHolePatternPosition(position)
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        let perHole = Double.pi * (32 + 32.0 / 3)
        XCTAssertEqual(preview.scene.properties.volume, fullVolume + perHole, accuracy: 1e-6)
        XCTAssertEqual(try holeRim(in: preview, center: Point2(30, 32), height: 0), retained)
        let mesh = preview.scene.mesh
        XCTAssertFalse(mesh.circularEdges.contains { circle in
            let world = mesh.worldPoint(circle.center)
            return abs(world.x - 30) < 1e-6 && abs(world.y - 8) < 1e-6
        })
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.applyPreview()
        XCTAssertEqual(document.part.active[stock.id], drilled.version)
        XCTAssertEqual(document.part.patternCutDiagnostics[hole.id]?.omittedPositions, [2])

        let file = directory.appendingPathComponent("Omitted Countersink.maccad")
        try await NativePackage.save(document.part.package, to: file)
        await document.openPart(file).value
        document.selectFeature(hole.id)
        document.editSelected()
        guard case .hole(let restored)? = try document.command?.feature(unit: .mm).parameters else {
            return XCTFail("The saved circular hole pattern did not reopen for editing.")
        }
        XCTAssertEqual(restored.omittedPositions, [position])
        document.toggleHolePatternPosition(position)
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, fullVolume, accuracy: 1e-6)
        document.cancelOperations()
    }

    @MainActor
    func testBlindDrillPointsKeepTheBoreShoulderAndReplayThroughOmittedPatternPositions() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, extrusion) = try await makeStock(in: history, thickness: 16)
        let top = try await Self.topFace(of: stock, at: 16, geometry: service)
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let omitted = HolePatternPosition.rectangular(row: 1, column: 2)
        let center = Point2(10, 20)
        let flat = try HoleParameters(frame: top.frame, center: center, diameter: 8, depth: .blind(8),
                                      entrance: .counterbore(diameter: 10, depth: 2), pattern: .rectangular(grid),
                                      omittedPositions: [omitted])
        let hole = Feature(.hole(flat), inputs: [.target(stock.version), .face(stock.version, top.key)])
        func angleParameter(_ degrees: Int) throws -> DocumentParameter {
            try .init(name: "point_angle", kind: .angle, formula: ParameterFormula("\(degrees) deg", unit: .mm))
        }
        var initial = history.current.package
        initial.manifest.setParameters([try angleParameter(118)])
        initial.manifest.features.append(hole)
        try history.commit(try await history.prepare(initial, editing: hole.id))
        let baseline = try XCTUnwrap(history.current.bodies.first)
        let mouth = try holeRim(in: baseline, center: center, height: 16, radius: 5)

        func volume(height: Double, tip: Double) -> Double {
            // The point adds one cone below the full-depth cylinder and its counterbore.
            2_400 * height - 2 * Double.pi * (16 * 8 + (25 - 16) * 2 + 16 * tip / 3)
        }

        func assertPointed(_ body: EvaluatedBody, height: Double, degrees: Double) async throws {
            let tip = 4 / tan(degrees * .pi / 360)
            let shoulder = height - 8
            XCTAssertEqual(body.scene.properties.volume, volume(height: height, tip: tip), accuracy: 1e-7)
            for (z, area) in [(shoulder + 0.5, 2_400 - 32 * Double.pi),
                              (shoulder - tip / 2, 2_400 - 8 * Double.pi),
                              (shoulder - tip - 0.25, 2_400)] {
                let section = try await service.section(of: body.scene.solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
                XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
            }
            XCTAssertFalse(body.scene.mesh.circularEdges.contains { circle in
                let world = body.scene.mesh.worldPoint(circle.center)
                return abs(world.x - 25) < 1e-6 && abs(world.y - 20) < 1e-6
            })
        }

        XCTAssertEqual(baseline.scene.properties.volume, volume(height: 16, tip: 0), accuracy: 1e-7)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        document.selectFeature(hole.id)
        document.editSelected()
        document.changeCommand {
            $0.hole?.usesDrillPoint = true
            $0.hole?.drillPointAngle = "point_angle"
        }
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(try holeRim(in: preview, center: center, height: 16, radius: 5), mouth)
        try await assertPointed(preview, height: 16, degrees: 118)
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2])

        document.changeCommand { $0.hole?.drillPointAngle = "180 deg" }
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.drillPointAngle])
        XCTAssertEqual(document.previewBodies.first?.scene.properties.volume, preview.scene.properties.volume)
        document.changeCommand { $0.hole?.drillPointAngle = "point_angle" }
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let authored = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(authored.expressions.map(\.field), [.drillPointAngle])
        guard case .hole(let pointed) = authored.parameters else { return XCTFail("The edited hole was not committed.") }
        let tip = 4 / tan(118 * Double.pi / 360)
        XCTAssertEqual(try XCTUnwrap(pointed.drillPointDepth), tip, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(pointed.totalBlindDepth), 8 + tip, accuracy: 1e-10)

        history.open(document.part)
        var edited = history.current.package
        edited.manifest.setParameters([try angleParameter(135)])
        let stockIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == extrusion.id })
        edited.manifest.features[stockIndex].parameters = .extrude(.init(distance: 18))
        try history.commit(try await history.prepare(edited, editing: extrusion.id))
        let updated = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(updated.version, baseline.version)
        XCTAssertEqual(try holeRim(in: updated, center: center, height: 18, radius: 5), mouth)
        try await assertPointed(updated, height: 18, degrees: 135)
        let file = directory.appendingPathComponent("Pointed Pattern.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await assertPointed(try XCTUnwrap(reopened.bodies.first), height: 18, degrees: 135)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, authored.expressions)
        document.cancelOperations()
    }

    @MainActor
    func testHoleToFaceFollowsAnIndependentParallelEndFaceThroughReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 16)
        let entry = try await Self.topFace(of: stock, at: 16, geometry: service)
        var stopOutline = SketchDraft()
        try stopOutline.rectangle(Point2(66, 9), Point2(82, 31))
        let stopSketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: stopOutline)), inputs: [.datum(.xy)])
        let stopExtrusion = Feature(.extrude(.init(distance: 6)), inputs: [.profile(stopSketch.id)])
        try await append(stopSketch, to: history)
        try await append(stopExtrusion, to: history)
        let stop = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stopExtrusion.id })
        let end = try await Self.topFace(of: stop, at: 6, geometry: service)
        let center = Point2(30, 20)
        let opening: [FeatureInput] = [.target(stock.version), .face(stock.version, entry.key)]
        let parameters = try HoleParameters(frame: entry.frame, center: center, diameter: 8, depth: .toFace,
                                            entrance: .counterbore(diameter: 12, depth: 2))
        let hole = Feature(.hole(parameters), inputs: opening + [.face(stop.version, end.key)])
        try await append(hole, to: history)
        let boreVersion = BodyVersion(stock.id, hole.id)
        let active = [stock.id: boreVersion, stop.id: stop.version]
        let original = try XCTUnwrap(history.current.versions[boreVersion])
        let floor = try await Self.topFace(of: original, at: 6, geometry: service)
        let rim = try holeRim(in: original, center: center, height: 16, radius: 6)
        XCTAssertEqual(original.scene.properties.volume, 38_400 - 200 * .pi, accuracy: 1e-7)
        XCTAssertEqual(history.current.active, active)
        let retainedStop = try XCTUnwrap(history.current.versions[stop.version])
        XCTAssertEqual(retainedStop.scene.properties.volume, stop.scene.properties.volume, accuracy: 1e-9)

        var resized = history.current.package
        let stopIndex = try XCTUnwrap(resized.manifest.features.firstIndex { $0.id == stopExtrusion.id })
        resized.manifest.features[stopIndex].parameters = .extrude(.init(distance: 9))
        let edit = try await history.prepare(resized, editing: stopExtrusion.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        let rebuilt = try XCTUnwrap(history.current.versions[boreVersion])
        let movedFloor = try await service.plane(ofFace: floor.key, on: rebuilt.scene.solid)
        XCTAssertEqual(movedFloor.origin.z, 9, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.volume, 38_400 - 152 * .pi, accuracy: 1e-7)
        XCTAssertEqual(try holeRim(in: rebuilt, center: center, height: 16, radius: 6), rim)
        XCTAssertEqual(history.current.active, active)
        history.undo()
        XCTAssertEqual(history.current.versions[boreVersion]?.scene.properties.volume, original.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[boreVersion]?.scene.properties.volume, rebuilt.scene.properties.volume)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Hole End Face.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active, active)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, hole.inputs)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters, .hole(parameters))
        XCTAssertEqual(try XCTUnwrap(reopened.versions[boreVersion]).scene.properties.volume,
                       rebuilt.scene.properties.volume, accuracy: 1e-7)

        var suppressed = history.current.package
        suppressed.manifest.features[stopIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: stopExtrusion.id)
        XCTAssertEqual(blocked.result.active[stock.id], stock.version)
        XCTAssertEqual(blocked.result.geometryFailures[hole.id]?.kind, .reference)
        XCTAssertEqual(blocked.result.blockedInput(for: hole.id)?.fields, [.endFace])
        XCTAssertTrue(blocked.downstreamProblems.contains { $0.id == hole.id })
    }

    @MainActor
    func testHolePatternTerminatesOnTheSameObliquePlaneAtEveryIncludedPosition() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 16)
        let entry = try await Self.topFace(of: stock, at: 16, geometry: service)
        var stopOutline = SketchDraft()
        try stopOutline.rectangle(Point2(68, 10), Point2(74, 24))
        let stopSketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: stopOutline)), inputs: [.datum(.xy)])
        let stopExtrusion = Feature(.extrude(.init(distance: 2)), inputs: [.profile(stopSketch.id)])
        try await append(stopSketch, to: history)
        try await append(stopExtrusion, to: history)
        let stopBlank = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stopExtrusion.id })
        let angle = -atan(0.2)
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, 4 - 2 / cos(angle)))
        let moved = Feature(.transform(tilt), inputs: [.target(stopBlank.version)])
        try await append(moved, to: history)
        let stop = try XCTUnwrap(history.current.versions[BodyVersion(stopBlank.id, moved.id)])
        let normal = SIMD3(sin(angle), 0, cos(angle))
        let end = try await Self.planarFace(of: stop, geometry: service) { simd_distance($0.normal, normal) < 1e-8 }
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let omitted = HolePatternPosition.rectangular(row: 1, column: 2)
        func holeParameters(omissions: Set<HolePatternPosition>) throws -> HoleParameters {
            try HoleParameters(frame: entry.frame, center: Point2(10, 20), diameter: 8, depth: .toFace,
                               entrance: .counterbore(diameter: 12, depth: 2), pattern: .rectangular(grid),
                               omittedPositions: omissions)
        }
        let hole = Feature(.hole(try holeParameters(omissions: [omitted])),
                           inputs: [.target(stock.version), .face(stock.version, entry.key), .face(stop.version, end.key)])
        try await append(hole, to: history)
        let version = BodyVersion(stock.id, hole.id)
        let bored = try XCTUnwrap(history.current.versions[version])
        XCTAssertEqual(bored.scene.properties.volume, 38_400 - 304 * .pi, accuracy: 1e-6)
        XCTAssertEqual(history.current.active, [stock.id: version, stop.id: stop.version])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
        let mesh = bored.scene.mesh
        var floors: [(area: Double, center: SIMD3<Double>)] = []
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: bored.scene.solid)
            if simd_distance(plane.normal, normal) < 1e-8 {
                let (area, center) = try await service.measure(bored.scene.solid, key: key, kind: .area)
                floors.append((area, center))
            }
        }
        XCTAssertEqual(floors.count, 2)
        for (x, floor) in zip([10.0, 40.0], floors.sorted { $0.center.x < $1.center.x }) {
            XCTAssertEqual(simd_distance(floor.center, SIMD3(x, 20, 4 + 0.2 * x)), 0, accuracy: 1e-7)
            XCTAssertEqual(floor.area, 16 * .pi * sqrt(1.04), accuracy: 1e-7)
        }

        var raised = history.current.package
        let moveIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == moved.id })
        raised.manifest.features[moveIndex].parameters =
            .transform(.init(rotation: tilt.rotation, translation: tilt.translation + SIMD3(0, 0, 2)))
        let invalid = try await history.prepare(raised, editing: moved.id)
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.kind, .invalidInput)
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.fields, [.endFace])
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.inputIndex, 2)
        let message = try XCTUnwrap(invalid.result.geometryFailures[hole.id]?.message)
        XCTAssertTrue(message.hasPrefix("Column 3, Row 1:"), message)
        XCTAssertTrue(invalid.downstreamProblems.contains { $0.id == hole.id })
        XCTAssertTrue(history.current.versions[version]?.scene.solid === bored.scene.solid)

        // The third position no longer has room for its counterbore, but the seed still reaches the face.
        let holeIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == hole.id })
        let third = HolePatternPosition.rectangular(row: 1, column: 3)
        raised.manifest.features[holeIndex].parameters = .hole(try holeParameters(omissions: [omitted, third]))
        let repaired = try await history.prepare(raised, editing: moved.id)
        XCTAssertTrue(repaired.downstreamProblems.isEmpty, repaired.downstreamProblems.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(try XCTUnwrap(repaired.result.versions[version]).scene.properties.volume,
                       38_400 - 168 * .pi, accuracy: 1e-6)
        XCTAssertEqual(repaired.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2, 3])
    }

    @MainActor
    func testHolePatternCopyOnExistingBoreReportsAMissAndKeepsTheChamfer() async throws {
        let service = geometry
        let radius = 2.0
        let boreCenter = Point2(31, 20)
        let seed = Point2(1, 20)
        let chamferSize = 0.2
        func areaInsidePlate(radius: Double) -> Double {
            let outside = radius * radius * acos(1 / radius) - sqrt(radius * radius - 1)
            return .pi * radius * radius - outside
        }

        for circular in [false, true] {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let (stock, _) = try await makeStock(in: history, thickness: 10)
            let firstSupport = try await Self.topFace(of: stock, at: 10, geometry: service)
            let prior = Feature(.hole(try HoleParameters(frame: firstSupport.frame, center: boreCenter,
                                                          diameter: 4, depth: .throughAll)),
                                inputs: [.target(stock.version), .face(stock.version, firstSupport.key)])
            try await append(prior, to: history)
            let opened = try XCTUnwrap(history.current.bodies.first)
            let support = try await Self.topFace(of: opened, at: 10, geometry: service)
            func parameters(spacing: Double, entrance: HoleParameters.Entrance = .standard) throws -> HoleParameters {
                let pattern: CutPattern = if circular {
                    .circular(try .init(count: 2, center: seed + Point2(spacing / 2, 0), sweep: .pi))
                } else {
                    .rectangular(try .init(columns: 2, rows: 1, columnSpacing: spacing, rowSpacing: 0))
                }
                return try HoleParameters(frame: support.frame, center: seed, diameter: 4, depth: .throughAll,
                                          entrance: entrance, pattern: pattern)
            }

            let pattern = Feature(.hole(try parameters(spacing: 25)),
                                  inputs: [.target(opened.version), .face(opened.version, support.key)])
            try await append(pattern, to: history)
            let original = try XCTUnwrap(history.current.bodies.first)
            let key = try holeRim(in: original, center: boreCenter, height: 10)
            let chamfer = Feature(.chamfer(chamferSize), inputs: [.target(original.version), .edge(original.version, key)])
            try await append(chamfer, to: history)

            var edit = history.current.package
            edit.manifest.features[3].parameters = .hole(try parameters(spacing: 30))
            let candidate = try await history.prepare(edit, editing: pattern.id)
            XCTAssertTrue(candidate.downstreamProblems.isEmpty)
            XCTAssertEqual(candidate.result.states[chamfer.id], .valid)
            let diagnostics = try XCTUnwrap(candidate.result.patternCutDiagnostics[pattern.id])
            XCTAssertEqual(diagnostics.positionsWithoutMaterial, [2])
            XCTAssertTrue(diagnostics.coincidentPositions.isEmpty)
            let drilled = try XCTUnwrap(candidate.result.versions[original.version])
            let expected = 24_000 - 10 * (4 * .pi + areaInsidePlate(radius: radius))
            XCTAssertEqual(drilled.scene.properties.volume, expected, accuracy: 1e-8)
            let rim = try await service.measure(drilled.scene.solid, key: key, kind: .length)
            XCTAssertEqual(rim.0, 2 * .pi * radius, accuracy: 1e-8)
            let chamferVolume = .pi * chamferSize * chamferSize * (radius + chamferSize / 3)
            XCTAssertEqual(try XCTUnwrap(candidate.result.bodies.first).scene.properties.volume, expected - chamferVolume,
                           accuracy: 1e-8)
            try history.commit(candidate)

            let manifest = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(history.current.package.manifest))
            let replayed = try await history.prepareOpen(PartPackage(manifest: manifest))
            XCTAssertEqual(replayed.states[chamfer.id], .valid)
            XCTAssertEqual(replayed.package.manifest.features.last?.inputs, chamfer.inputs)
            XCTAssertEqual(replayed.patternCutDiagnostics[pattern.id], diagnostics)

            // Reusing the shaft removes no material at the copied position,
            // but a wider entrance at that position must still cut an annulus.
            edit = history.current.package
            edit.manifest.features[3].parameters = .hole(try parameters(spacing: 30, entrance: .counterbore(diameter: 8, depth: 2)))
            let seated = try await history.prepare(edit, editing: pattern.id)
            let seatedStock = try XCTUnwrap(seated.result.versions[original.version])
            let enlargedSeed = 8 * areaInsidePlate(radius: radius) + 2 * areaInsidePlate(radius: 4)
            XCTAssertEqual(seatedStock.scene.properties.volume, 24_000 - 40 * .pi - enlargedSeed - 24 * .pi, accuracy: 1e-8)
            XCTAssertEqual(seated.result.patternCutDiagnostics[pattern.id]?.positionsWithoutMaterial, [])
            XCTAssertEqual(seated.result.states[chamfer.id], .blocked("A selected edge is missing or ambiguous."))
        }
    }

    @MainActor
    func testLegacyRemappedDuplicateHoleReferencesSurviveOnColdReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let fixtures = [("legacy-duplicate-hole-rim.maccad", 23_772.980276692295),
                        ("legacy-duplicate-hole-floor.maccad", 23_886.619990842493)]
        for (fixture, volume) in fixtures {
            let file = directory.appendingPathComponent(fixture).appendingPathComponent("manifest.json")
            let manifest = try JSONDecoder().decode(PartManifest.self, from: Data(contentsOf: file))
            let dependent = try XCTUnwrap(manifest.features.last)
            let result = try await history.prepareOpen(PartPackage(manifest: manifest))
            XCTAssertEqual(result.states[dependent.id], .valid)
            XCTAssertEqual(result.package.manifest.features.last?.inputs, dependent.inputs)
            XCTAssertEqual(try XCTUnwrap(result.bodies.first).scene.properties.volume, volume, accuracy: 1e-8)
            let pattern = manifest.features[3]
            XCTAssertEqual(result.patternCutDiagnostics[pattern.id]?.positionsWithoutMaterial, [2])
            if case .face(let stock, let key) = dependent.inputs.first {
                let floor = try XCTUnwrap(result.versions[stock])
                let reading = try await service.measure(floor.scene.solid, key: key, kind: .area)
                XCTAssertEqual(reading.0, 4 * .pi, accuracy: 1e-8)
                XCTAssertEqual(reading.1.z, 5, accuracy: 1e-8)
            }
        }
    }

    @MainActor
    func testExtrudeCutPatternOnlyReportsAMissWhenEveryProfileMisses() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let bore = try HoleParameters(frame: top.frame, center: Point2(31, 20), diameter: 4, depth: .throughAll)
        try await append(Feature(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let opened = try XCTUnwrap(history.current.bodies.first)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let clippedSeedVolume = 10 * (4 * .pi - (4 * acos(0.5) - sqrt(3.0)))

        for (extraProfileX, cuts) in [(28.0, 2), (35.0, 1)] {
            var draft = SketchDraft()
            try draft.positionedCircle(center: Point2(1, 20), radius: 2)
            try draft.positionedCircle(center: Point2(extraProfileX, 35), radius: 1)
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            let sweep = ExtrudeParameters(distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))
            let cut = Feature(.extrude(sweep), inputs: [.profile(sketch.id), .target(opened.version)])
            try await append(cut, to: history)
            let diagnostics = history.current.patternCutDiagnostics[cut.id]
            XCTAssertEqual(diagnostics?.positionsWithoutMaterial, cuts == 2 ? [] : [2])
            let expected = opened.scene.properties.volume - clippedSeedVolume - Double(cuts) * 10 * .pi
            XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, expected, accuracy: 1e-8)
            history.undo()
            history.undo()
        }
    }

    @MainActor
    func testThroughHolePatternsRejectAZeroThicknessJunction() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 5)
        let top = try await Self.topFace(of: stock, at: 5, geometry: geometry)
        let seed = Point2(12, 10)
        let committed = history.current.package
        let overlapArea = 8 * acos(0.75) - 1.5 * sqrt(7.0)
        for spacing in [3.0, 4.0, 5.0] {
            let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: spacing, rowSpacing: 0)
            let circle = try CircularCutPattern(count: 2, center: seed + Point2(spacing / 2, 0), sweep: 2 * .pi)
            for pattern in [CutPattern.rectangular(grid), .circular(circle)] {
                let parameters = try HoleParameters(frame: top.frame, center: seed, diameter: 4,
                                                    depth: .throughAll, pattern: pattern)
                let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
                var candidate = committed
                candidate.manifest.features.append(hole)
                if spacing == 4 {
                    do {
                        _ = try await history.prepare(candidate, editing: hole.id)
                        XCTFail("Two through holes sharing only a tangent edge leave non-manifold stock.")
                    } catch let failure as GeometryFailure {
                        XCTAssertEqual(failure.kind, .invalidShape)
                        XCTAssertTrue(failure.message.contains("zero-thickness edge"), failure.message)
                    }
                    XCTAssertEqual(history.current.package.manifest, committed.manifest)
                    XCTAssertTrue(history.current.bodies.first?.scene.solid === stock.scene.solid)
                } else {
                    let edit = try await history.prepare(candidate, editing: hole.id)
                    let result = try XCTUnwrap(edit.result.bodies.first)
                    let expected = 12_000 - 5 * (8 * .pi - (spacing < 4 ? overlapArea : 0))
                    XCTAssertEqual(result.scene.properties.solidCount, 1)
                    XCTAssertEqual(result.scene.properties.volume, expected, accuracy: 1e-8)
                }
            }
        }
    }

    @MainActor
    func testExtrudeCutPatternTestsTheWholeFootprintAtEachPosition() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let draft = SketchDraft(entities: [
            SketchEntity(.circle(center: Point2(8, 10), radius: 2)),
            SketchEntity(.circle(center: Point2(24, 30), radius: 3))
        ])
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let cut = Feature(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))),
                          inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let diagnostics = try XCTUnwrap(history.current.patternCutDiagnostics[cut.id])
        XCTAssertEqual(diagnostics.positionsWithoutMaterial, [4])
        XCTAssertEqual(diagnostics.coincidentPositions, [])
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, 24_000 - 300 * .pi, accuracy: 1e-8)
    }

    @MainActor
    func testTinyPartialSweepCutsBothOffsetCircularPositions() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(40, 20), radius: 5))])
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        func parameters(_ sweep: Double) throws -> Feature.Parameters {
            let pattern = try CircularCutPattern(count: 2, center: Point2(30, 20), sweep: sweep)
            return .extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern)))
        }
        let cut = Feature(try parameters(0.02), inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: original, at: 10, geometry: geometry)
        let layout = Feature(.sketch(.init(frame: top.frame, draft: SketchDraft())), inputs: [.face(original.version, top.key)])
        try await append(layout, to: history)

        for sweep in [0.0001, -0.0001] {
            var edited = history.current.package
            let cutIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == cut.id })
            edited.manifest.features[cutIndex].parameters = try parameters(sweep)
            let candidate = try await history.prepare(edited, editing: cut.id)
            XCTAssertTrue(candidate.downstreamProblems.isEmpty)
            let cutBody = try XCTUnwrap(candidate.result.bodies.first)
            XCTAssertEqual(cutBody.scene.properties.solidCount, 1)
            let separation = 20 * sin(abs(sweep) / 2)
            let overlap = 50 * acos(separation / 10) - separation / 2 * sqrt(100 - separation * separation)
            XCTAssertEqual(cutBody.scene.properties.volume, 24_000 - 10 * (50 * .pi - overlap), accuracy: 1e-8)
            let topArea = try await geometry.measure(cutBody.scene.solid, key: top.key, kind: .area).0
            XCTAssertEqual(topArea, 2_400 - (50 * .pi - overlap), accuracy: 1e-8)
            try history.commit(candidate)
            XCTAssertEqual(history.current.states[layout.id], .valid)
        }
    }

    @MainActor
    func testCoincidentCircularHoleCutsExactlyOnceWithoutLosingSmallOffsets() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let center = Point2(30, 20)
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let radius = 5.0, entranceRadius = 7.5, seat = 2.0
        let angle = 2 * atan((entranceRadius - radius) / seat)
        let counterbore = seat * (entranceRadius * entranceRadius - radius * radius)
        let countersink = seat * ((entranceRadius * entranceRadius + entranceRadius * radius + radius * radius) / 3
                                  - radius * radius)
        let entrances: [(HoleParameters.Entrance, Double)] = [(.standard, 0), (.counterbore(diameter: 15, depth: seat), counterbore),
                                                              (.countersink(diameter: 15, angle: angle), countersink)]
        let coincident = try CircularCutPattern(count: 7, center: center, sweep: 1e-6)
        for (entrance, extraVolumeOverPi) in entrances {
            let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .throughAll,
                                                entrance: entrance, pattern: .circular(coincident))
            let hole = Feature(.hole(parameters), inputs: inputs)
            var package = history.current.package
            package.manifest.features.append(hole)
            let candidate = try await history.prepare(package, editing: hole.id)
            let cut = try XCTUnwrap(candidate.result.bodies.first)
            XCTAssertEqual(cut.scene.properties.solidCount, 1)
            XCTAssertEqual(cut.scene.properties.volume, 24_000 - .pi * (250 + extraVolumeOverPi), accuracy: 1e-8)
            XCTAssertEqual(candidate.result.package.manifest.features.last?.parameters, .hole(parameters))
        }

        let pivot = Point2(30.0005, 20)
        let orbit = try CircularCutPattern(count: 2, center: pivot, sweep: 2 * .pi)
        let smallOffset = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .throughAll,
                                            pattern: .circular(orbit))
        let shifted = Feature(.hole(smallOffset), inputs: inputs)
        try await append(shifted, to: history)
        let distance = 2 * (pivot.x - center.x)
        let intersection = 2 * radius * radius * acos(distance / (2 * radius))
            - (distance / 2) * sqrt(4 * radius * radius - distance * distance)
        let bothVolumes = 10 * (2 * .pi * radius * radius - intersection)
        let result = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(result.scene.properties.volume, 24_000 - bothVolumes, accuracy: 1e-8)
    }

    @MainActor
    func testCoincidentCounterboreReplaysLegacyFloorAndSeatReferencesThroughPatternEdit() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let center = Point2(30, 20)
        let id = try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-9000-000000000042\"".utf8))
        let original = try CircularCutPattern(count: 2, center: center, sweep: 2 * .pi)
        let entrance = HoleParameters.Entrance.counterbore(diameter: 15, depth: 2)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .blind(6),
                                            entrance: entrance, pattern: .circular(original))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], id: id)
        try await append(hole, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        // Face references captured from OCCT's original two coincident Boolean tools.
        let faces = [
            ("shape/f9c74157527f4e8ed6999cb6674f927e12674e7143c155ac9a83dcb074ef623b", 4.0, 25 * Double.pi),
            ("shape/e86fb78b254bb213bf1392505d912e8d299f0dc2b904630a8af89c72fd6a069f", 8.0, 31.25 * Double.pi)
        ]
        var dependents: [Feature] = []
        for (key, height, area) in faces {
            let (measured, centroid) = try await service.measure(drilled.scene.solid, key: key, kind: .area)
            XCTAssertEqual(measured, area, accuracy: 1e-8)
            XCTAssertEqual(centroid.z, height, accuracy: 1e-8)
            let support = try await service.frame(of: key, on: drilled.scene.solid)
            var draft = SketchDraft()
            try draft.rectangle(Point2(30, 20), Point2(31, 21))
            let sketch = Feature(.sketch(.init(frame: support, draft: draft)), inputs: [.face(drilled.version, key)])
            try await append(sketch, to: history)
            dependents.append(sketch)
        }

        let folder = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Legacy Coincident Counterbore.maccad")
        try await NativePackage.save(history.current.package, to: file)
        history.open(try await history.prepareOpen(NativePackage.open(file)))
        for dependent in dependents { XCTAssertEqual(history.current.states[dependent.id], .valid) }

        let committed = history.current.package
        let changedPattern = try CircularCutPattern(count: 7, center: center, sweep: -1e-6)
        let changed = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .blind(6),
                                         entrance: entrance, pattern: .circular(changedPattern))
        var edit = committed
        edit.manifest.features[2].parameters = .hole(changed)
        let candidate = try await history.prepare(edit, editing: hole.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        XCTAssertEqual(history.current.package.manifest, committed.manifest)
        try history.commit(candidate)
        XCTAssertEqual(history.current.package.manifest.features[2].parameters, .hole(changed))
        let revised = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(revised.scene.properties.volume, 24_000 - 212.5 * .pi, accuracy: 1e-8)
        XCTAssertEqual(revised.version, drilled.version)
        for (index, dependent) in dependents.enumerated() {
            let retained = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == dependent.id })
            XCTAssertNotEqual(retained.inputs, dependent.inputs)
            XCTAssertEqual(history.current.states[dependent.id], .valid, "Support at Z = \(faces[index].1)")
        }
    }

    @MainActor
    func testSecondHoleExitKeepsItsChamferWhenFirstHoleTrimsTheSameStockFace() async throws {
        let service = geometry
        for throughFirst in [false, true] {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let (stock, _) = try await makeStock(in: history, thickness: 10)
            let top = try await Self.topFace(of: stock, at: 10, geometry: service)
            func leftParameters(_ through: Bool) throws -> Feature.Parameters {
                .hole(try .init(frame: top.frame, center: Point2(14, 20), diameter: 6,
                                depth: through ? .throughAll : .blind(6)))
            }
            let left = Feature(try leftParameters(throughFirst), inputs: [.target(stock.version), .face(stock.version, top.key)])
            try await append(left, to: history)
            let first = try XCTUnwrap(history.current.bodies.first)
            let firstTop = try await Self.topFace(of: first, at: 10, geometry: service)
            func rightParameters(_ depth: HoleParameters.Depth) throws -> Feature.Parameters {
                .hole(try .init(frame: firstTop.frame, center: Point2(40, 20), diameter: 6, depth: depth))
            }
            let right = Feature(try rightParameters(.throughAll), inputs: [.target(first.version), .face(first.version, firstTop.key)])
            try await append(right, to: history)
            let drilled = try XCTUnwrap(history.current.bodies.first)
            let move = Feature(.transform(.init(translation: SIMD3(2, 3, 1))), inputs: [.target(drilled.version)])
            try await append(move, to: history)
            let moved = try XCTUnwrap(history.current.bodies.first)
            let rim = try holeRim(in: moved, center: Point2(42, 23), height: 1, radius: 3)
            let finish = Feature(.chamfer(0.2), inputs: [.target(moved.version), .edge(moved.version, rim)])
            try await append(finish, to: history)

            var edited = history.current.package
            let leftIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == left.id })
            edited.manifest.features[leftIndex].parameters = try leftParameters(!throughFirst)
            let changed = try await history.prepare(edited, editing: left.id)
            XCTAssertEqual(changed.result.states[right.id], .valid)
            XCTAssertEqual(changed.result.states[finish.id], .valid)
            XCTAssertTrue(changed.downstreamProblems.isEmpty)
            XCTAssertEqual(changed.result.package.manifest.features.last?.inputs, finish.inputs)
            try history.commit(changed)

            let data = try JSONEncoder().encode(history.current.package.manifest)
            let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: data)))
            XCTAssertEqual(reopened.states[finish.id], .valid)
            let replayed = try XCTUnwrap(reopened.versions[moved.version])
            let preferred = try holeRim(in: replayed, center: Point2(42, 23), height: 1, radius: 3)
            XCTAssertEqual(replayed.scene.mesh.preferredEdgeReference(rim), preferred)
            let (length, center) = try await service.measure(replayed.scene.solid, key: rim, kind: .length)
            XCTAssertEqual(length, 6 * .pi, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(center, SIMD3(42, 23, 1)), 0, accuracy: 1e-8)

            var shortened = history.current.package
            let rightIndex = try XCTUnwrap(shortened.manifest.features.firstIndex { $0.id == right.id })
            shortened.manifest.features[rightIndex].parameters = try rightParameters(.blind(6))
            let removed = try await history.prepare(shortened, editing: right.id)
            XCTAssertEqual(removed.result.states[left.id], .valid)
            XCTAssertEqual(removed.result.states[right.id], .valid)
            XCTAssertEqual(removed.result.states[move.id], .valid)
            XCTAssertEqual(removed.downstreamProblems.map(\.id), [finish.id])
            XCTAssertEqual(removed.result.states[finish.id]?.title, "Blocked")
        }
    }

    @MainActor
    func testPatternedHoleExitRimPersistsAcrossExactBreakthroughAndThroughAll() async throws {
        let service = geometry
        let seed = Point2(14, 20)
        let copy = Point2(41, 20)
        let patterns: [CutPattern] = [
            .rectangular(try .init(columns: 2, rows: 1, columnSpacing: 27, rowSpacing: 0)),
            .circular(try .init(count: 2, center: Point2(27.5, 20), sweep: 2 * .pi))
        ]
        let entrances: [HoleParameters.Entrance] = [
            .standard, .counterbore(diameter: 10, depth: 2), .countersink(diameter: 10, angle: .pi / 2)
        ]
        for pattern in patterns {
            for entrance in entrances {
                let history = PartHistory(evaluator: PartEvaluator(geometry: service))
                let (stock, _) = try await makeStock(in: history, thickness: 10)
                let top = try await Self.topFace(of: stock, at: 10, geometry: service)
                func parameters(_ depth: HoleParameters.Depth, diameter: Double = 6) throws -> HoleParameters {
                    try .init(frame: top.frame, center: seed, diameter: diameter, depth: depth,
                              entrance: entrance, pattern: pattern)
                }
                let hole = Feature(.hole(try parameters(.blind(10))),
                                   inputs: [.target(stock.version), .face(stock.version, top.key)])
                try await append(hole, to: history)
                let drilled = try XCTUnwrap(history.current.bodies.first)
                let rim = try holeRim(in: drilled, center: copy, height: 0, radius: 3)
                let bottom = try await Self.planarFace(of: drilled, geometry: service) {
                    $0.normal.z < -0.9 && abs($0.origin.z) < 1e-8
                }
                let sketch = Feature(.sketch(.init(frame: bottom.frame, draft: SketchDraft())),
                                     inputs: [.face(drilled.version, bottom.key)])
                try await append(sketch, to: history)
                let finish = Feature(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, rim)])
                try await append(finish, to: history)
                let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == hole.id })

                for (depth, diameter) in [(HoleParameters.Depth.throughAll, 6.0), (.blind(12), 7), (.blind(10), 7)] {
                    var edit = history.current.package
                    edit.manifest.features[index].parameters = .hole(try parameters(depth, diameter: diameter))
                    let candidate = try await history.prepare(edit, editing: hole.id)
                    XCTAssertTrue(candidate.downstreamProblems.isEmpty)
                    XCTAssertEqual(candidate.result.states[sketch.id], .valid)
                    XCTAssertEqual(candidate.result.states[finish.id], .valid)
                    XCTAssertEqual(candidate.result.package.manifest.features.last?.inputs, finish.inputs)
                    try history.commit(candidate)
                    let encoded = try JSONEncoder().encode(history.current.package.manifest)
                    let manifest = try JSONDecoder().decode(PartManifest.self, from: encoded)
                    let reopened = try await history.prepareOpen(.init(manifest: manifest))
                    XCTAssertEqual(reopened.states[finish.id], .valid)
                    XCTAssertEqual(reopened.package.manifest.features.last?.inputs, finish.inputs)
                    let replayed = try XCTUnwrap(reopened.versions[drilled.version])
                    let (length, center) = try await service.measure(replayed.scene.solid, key: rim, kind: .length)
                    XCTAssertEqual(length, diameter * .pi, accuracy: 1e-8)
                    XCTAssertEqual(simd_distance(center, SIMD3(copy.x, copy.y, 0)), 0, accuracy: 1e-8)
                }

                var shorter = history.current.package
                shorter.manifest.features[index].parameters = .hole(try parameters(.blind(6)))
                let removed = try await history.prepare(shorter, editing: hole.id)
                XCTAssertEqual(removed.result.states[sketch.id], .valid)
                XCTAssertEqual(removed.downstreamProblems.map(\.id), [finish.id])
                XCTAssertEqual(removed.result.states[finish.id]?.title, "Blocked")
            }
        }
    }

    @MainActor
    func testPatternedBlindHoleFloorRemainsEditableAfterDepthChange() async throws {
        let service = geometry
        let patterns: [(pattern: CutPattern, seed: Point2, copy: Point2, shiftedCopy: Point2)] = [
            (.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)),
             Point2(13, 18), Point2(33, 18), Point2(36.5, 18)),
            (.circular(try .init(count: 2, center: Point2(30, 19), sweep: 2 * .pi)),
             Point2(38, 19), Point2(22, 19), Point2(18.5, 19))
        ]
        for (pattern, seed, copy, shiftedCopy) in patterns {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let (stock, _) = try await makeStock(in: history, thickness: 12)
            let top = try await Self.topFace(of: stock, at: 12, geometry: service)
            let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
            let parent = Feature(.hole(try HoleParameters(frame: top.frame, center: seed, diameter: 6,
                                                          depth: .blind(5), pattern: pattern)), inputs: inputs)
            try await append(parent, to: history)
            let pockets = try XCTUnwrap(history.current.bodies.first)
            var floors: [String] = []
            for key in pockets.scene.mesh.planarFaceKeys.compactMap({ pockets.scene.mesh.faceReferences[$0] }) {
                let frame = try await service.frame(of: key, on: pockets.scene.solid)
                if frame.normal.z > 0.9, abs(frame.origin.z - 7) < 1e-5 { floors.append(key) }
            }
            XCTAssertEqual(Set(floors).count, 2)
            var copiedFloor: String?
            for key in floors {
                if try await service.contains(SIMD3(copy.x, copy.y, 7), onPlanarFace: key, of: pockets.scene.solid) {
                    copiedFloor = key
                }
            }
            let key = try XCTUnwrap(copiedFloor)
            let frame = try await service.frame(of: key, on: pockets.scene.solid)
            let nested = Feature(.hole(try HoleParameters(frame: frame, center: copy, diameter: 2, depth: .blind(2))),
                                 inputs: [.target(pockets.version), .face(pockets.version, key)])
            try await append(nested, to: history)
            let before = try XCTUnwrap(history.current.bodies.first)
            XCTAssertEqual(before.scene.properties.volume, 28_800 - 92 * .pi, accuracy: 1e-5)

            var edit = history.current.package
            edit.manifest.features[2].parameters = .hole(try HoleParameters(frame: top.frame, center: seed, diameter: 6,
                                                                           depth: .blind(6), pattern: pattern))
            let deeper = try await history.prepare(edit, editing: parent.id)
            XCTAssertTrue(deeper.downstreamProblems.isEmpty)
            try history.commit(deeper)
            XCTAssertEqual(history.current.states[nested.id], .valid)
            let after = try XCTUnwrap(history.current.bodies.first)
            XCTAssertEqual(after.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)

            edit = history.current.package
            edit.manifest.features[2].parameters = .hole(try HoleParameters(frame: top.frame, center: seed + Point2(3.5, 0),
                                                                           diameter: 6, depth: .blind(6), pattern: pattern))
            let shifted = try await history.prepare(edit, editing: parent.id)
            let shiftedPockets = try XCTUnwrap(shifted.result.versions[pockets.version])
            let shiftedFaceStillResolves = try await service.contains(SIMD3(shiftedCopy.x, shiftedCopy.y, 6),
                                                                       onPlanarFace: key, of: shiftedPockets.scene.solid)
            XCTAssertTrue(shiftedFaceStillResolves)
            XCTAssertEqual(shifted.downstreamProblems.map(\.id), [nested.id])
            XCTAssertEqual(shifted.downstreamProblems.first?.message, "Place the hole center on the selected face.")
            XCTAssertEqual(history.current.states[nested.id], .valid)
        }
    }

    @MainActor
    func testPatternedHoleKeepsChainedChamfersAndTheirDerivedReferences() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        var spareDraft = SketchDraft()
        try spareDraft.rectangle(Point2(70, 5), Point2(82, 12))
        let spareProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: spareDraft)), inputs: [.datum(.xy)])
        try await append(spareProfile, to: history)
        let spareSweep = Feature(.extrude(.init(distance: 3)), inputs: [.profile(spareProfile.id)])
        try await append(spareSweep, to: history)
        let spare = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == spareSweep.id })

        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 57, rowSpacing: 0)
        func parameters(diameter: Double, depth: HoleParameters.Depth = .blind(5)) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(1.5, 1.5), diameter: diameter, depth: depth, pattern: .rectangular(grid))
        }
        func verticalCorner(of body: EvaluatedBody, at x: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard let first = points.first, let last = points.last, abs(first.z - last.z) > 3 else { return false }
                return points.allSatisfy { abs($0.x - x) < 1e-8 && abs($0.y) < 1e-8 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let pair = Feature(.hole(try parameters(diameter: 8)), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(pair, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let leftKey = try verticalCorner(of: drilled, at: 0)
        let left = Feature(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, leftKey)])
        try await append(left, to: history)
        let leftFinished = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let rightKey = try verticalCorner(of: leftFinished, at: 60)
        let right = Feature(.chamfer(0.2), inputs: [.target(leftFinished.version), .edge(leftFinished.version, rightKey)])
        try await append(right, to: history)
        let finished = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let leftFace = try await Self.planarFace(of: leftFinished, geometry: service) { $0.normal.x < -0.5 && $0.normal.y < -0.5 }
        let rightFace = try await Self.planarFace(of: finished, geometry: service) { $0.normal.x > 0.5 && $0.normal.y < -0.5 }
        let leftSketch = Feature(.sketch(.init(frame: leftFace.frame, draft: SketchDraft())),
                                 inputs: [.face(leftFinished.version, leftFace.key)])
        let rightSketch = Feature(.sketch(.init(frame: rightFace.frame, draft: SketchDraft())),
                                  inputs: [.face(finished.version, rightFace.key)])
        try await append(leftSketch, to: history)
        try await append(rightSketch, to: history)
        let boundaryKey = try verticalCorner(of: finished, at: 0.2)
        let boundary = Feature(.chamfer(0.05), inputs: [.target(finished.version), .edge(finished.version, boundaryKey)])
        try await append(boundary, to: history)
        let dependents = [left, right, leftSketch, rightSketch, boundary]
        let lengthBefore = try await service.measure(drilled.scene.solid, key: leftKey, kind: .length).0
        XCTAssertEqual(lengthBefore, 7, accuracy: 1e-8)

        var edited = history.current.package
        let index = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == pair.id })
        edited.manifest.features[index].parameters = .hole(try parameters(diameter: 2))
        let narrow = try await history.prepare(edited, editing: pair.id)
        XCTAssertTrue(narrow.downstreamProblems.isEmpty)
        for dependent in dependents { XCTAssertEqual(narrow.result.states[dependent.id], .valid) }
        XCTAssertTrue(narrow.result.versions[spare.version]?.scene.solid === spare.scene.solid)
        XCTAssertEqual(narrow.result.active[stock.id], BodyVersion(stock.id, boundary.id))
        try history.commit(narrow)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Corner Chamfers.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        for dependent in dependents {
            XCTAssertEqual(reopened.states[dependent.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == dependent.id }?.inputs, dependent.inputs)
        }
        let replayed = try XCTUnwrap(reopened.bodies.first { $0.id == stock.id })
        let replayedFinished = try XCTUnwrap(reopened.versions[finished.version])
        XCTAssertEqual(replayedFinished.scene.properties.volume, 28_800 - 10 * .pi - 0.48, accuracy: 1e-8)
        XCTAssertLessThan(replayed.scene.properties.volume, replayedFinished.scene.properties.volume)
        let replayedDrilled = try XCTUnwrap(reopened.versions[drilled.version])
        let replayedLeft = try XCTUnwrap(reopened.versions[leftFinished.version])
        let leftLength = try await service.measure(replayedDrilled.scene.solid, key: leftKey, kind: .length).0
        let rightLength = try await service.measure(replayedLeft.scene.solid, key: rightKey, kind: .length).0
        let leftArea = try await service.measure(replayedLeft.scene.solid, key: leftFace.key, kind: .area).0
        let rightArea = try await service.measure(replayedFinished.scene.solid, key: rightFace.key, kind: .area).0
        let boundaryLength = try await service.measure(replayedFinished.scene.solid, key: boundaryKey, kind: .length).0
        XCTAssertEqual(leftLength, 12, accuracy: 1e-8)
        XCTAssertEqual(rightLength, 12, accuracy: 1e-8)
        XCTAssertEqual(leftArea, 12 * 0.2 * sqrt(2), accuracy: 1e-8)
        XCTAssertEqual(rightArea, 12 * 0.2 * sqrt(2), accuracy: 1e-8)
        XCTAssertEqual(boundaryLength, 12, accuracy: 1e-8)

        edited = history.current.package
        edited.manifest.features[index].parameters = .hole(try parameters(diameter: 8, depth: .throughAll))
        let removedCorners = try await history.prepare(edited, editing: pair.id)
        XCTAssertEqual(removedCorners.result.states[pair.id], .valid)
        XCTAssertEqual(removedCorners.downstreamProblems.map(\.id), dependents.map(\.id))
        XCTAssertTrue(removedCorners.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        XCTAssertTrue(removedCorners.result.versions[spare.version]?.scene.solid === spare.scene.solid)
        history.undo()
        XCTAssertEqual(history.current.states[boundary.id], .valid)
        XCTAssertTrue(history.current.versions[drilled.version]?.scene.solid === drilled.scene.solid)
    }

    @MainActor
    func testPatternedHoleDoesNotRebindARimSplitIntoThreeStockEdges() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        func parameters(y: Double) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(20, y), diameter: 8, depth: .blind(5), pattern: .rectangular(grid))
        }
        func frontEdges(of mesh: DisplayMesh) -> [DisplayMesh.Edge] {
            mesh.edges.filter { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard let first = points.first, let last = points.last, simd_distance(first, last) > 1 else { return false }
                return points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 12) < 1e-8 }
            }
        }
        let pair = Feature(.hole(try parameters(y: 10)), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(pair, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        let edges = frontEdges(of: drilled.scene.mesh)
        XCTAssertEqual(edges.count, 1)
        let front = try XCTUnwrap(edges.first)
        let key = try XCTUnwrap(drilled.scene.mesh.edgeReferences[front.key])
        let finish = Feature(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, key)])
        try await append(finish, to: history)

        var edit = history.current.package
        edit.manifest.features[2].parameters = .hole(try parameters(y: 1))
        let split = try await history.prepare(edit, editing: pair.id)
        XCTAssertEqual(split.result.states[pair.id], .valid)
        XCTAssertEqual(split.downstreamProblems.map(\.id), [finish.id])
        XCTAssertEqual(split.result.states[finish.id], .blocked("A selected edge is missing or ambiguous."))
        let revised = try XCTUnwrap(split.result.versions[drilled.version])
        XCTAssertEqual(frontEdges(of: revised.scene.mesh).count, 3)
        XCTAssertEqual(history.current.states[finish.id], .valid)
    }

    @MainActor
    func testPatternedHoleKeepsCopiedFloorWhenItClearsTheStockEdge() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        let top = try await Self.topFace(of: stock, at: 12, geometry: service)
        let seed = Point2(25, 20)
        let nestedCenter = Point2(56, 20)
        func parameters(spacing: Double?) throws -> HoleParameters {
            let pattern = try spacing.map { CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: $0, rowSpacing: 0)) }
            return try HoleParameters(frame: top.frame, center: seed, diameter: 8, depth: .blind(5), pattern: pattern)
        }
        func floor(of body: EvaluatedBody) async throws -> (key: String, frame: SketchFrame) {
            let position = SIMD3(nestedCenter.x, nestedCenter.y, 7)
            for ordinal in body.scene.mesh.planarFaceKeys {
                guard let key = body.scene.mesh.faceReferences[ordinal],
                      try await service.contains(position, onPlanarFace: key, of: body.scene.solid) else { continue }
                return (key, try await service.frame(of: key, on: body.scene.solid))
            }
            throw SketchError.invalid("The copied floor must be selectable.")
        }
        let pair = Feature(.hole(try parameters(spacing: 33)), inputs: [.target(stock.version), .face(stock.version, top.key)])
        try await append(pair, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        let clipped = try await floor(of: drilled)
        let clippedArea = 16 * Double.pi - (16 * acos(0.5) - 2 * sqrt(12.0))
        let measured = try await service.measure(drilled.scene.solid, key: clipped.key, kind: .area).0
        XCTAssertEqual(measured, clippedArea, accuracy: 1e-8)
        let nested = Feature(.hole(try .init(frame: clipped.frame, center: nestedCenter, diameter: 2, depth: .blind(2))),
                             inputs: [.target(drilled.version), .face(drilled.version, clipped.key)])
        try await append(nested, to: history)

        var edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(spacing: 30))
        let moved = try await history.prepare(edited, editing: pair.id)
        XCTAssertTrue(moved.downstreamProblems.isEmpty)
        XCTAssertEqual(moved.result.states[nested.id], .valid)
        try history.commit(moved)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Trimmed Hole Floor.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        history.open(reopened)
        XCTAssertEqual(reopened.states[nested.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, nested.inputs)
        let completeBody = try XCTUnwrap(reopened.versions[drilled.version])
        let area = try await service.measure(completeBody.scene.solid, key: clipped.key, kind: .area).0
        XCTAssertEqual(area, 16 * .pi, accuracy: 1e-8)

        let complete = try await floor(of: completeBody)
        XCTAssertNotEqual(complete.key, clipped.key)
        let sketch = Feature(.sketch(.init(frame: complete.frame, draft: SketchDraft())), inputs: [.face(drilled.version, complete.key)])
        try await append(sketch, to: history)
        edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(spacing: 33))
        let returned = try await history.prepare(edited, editing: pair.id)
        XCTAssertTrue(returned.downstreamProblems.isEmpty)
        XCTAssertEqual(returned.result.states[nested.id], .valid)
        XCTAssertEqual(returned.result.states[sketch.id], .valid)
        try history.commit(returned)

        edited = history.current.package
        edited.manifest.features[2].parameters = .hole(try parameters(spacing: nil))
        let removed = try await history.prepare(edited, editing: pair.id)
        XCTAssertEqual(removed.result.states[pair.id], .valid)
        XCTAssertEqual(removed.downstreamProblems.map(\.id), [nested.id, sketch.id])
        XCTAssertTrue(removed.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        try history.commit(removed)
        history.undo()
        XCTAssertEqual(history.current.states[nested.id], .valid)
        XCTAssertEqual(history.current.states[sketch.id], .valid)
    }

    @MainActor
    func testPatternedHoleFloorDoesNotRebindToOneSideOfASplit() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 12)
        var channel = SketchDraft()
        try channel.rectangle(Point2(48, -5), Point2(49, 45))
        let frame = SketchFrame(.xy)
        let profile = Feature(.sketch(.init(frame: frame, draft: channel)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let cut = Feature(.extrude(.init(distance: 8, mode: .cut)), inputs: [.profile(profile.id), .target(stock.version)])
        try await append(cut, to: history)
        let channeled = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: channeled, at: 12, geometry: service)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0))
        let pair = Feature(.hole(try .init(frame: top.frame, center: Point2(25, 20), diameter: 8, depth: .blind(5), pattern: pattern)),
                           inputs: [.target(channeled.version), .face(channeled.version, top.key)])
        try await append(pair, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        var floor: String?
        for key in drilled.scene.mesh.planarFaceKeys.compactMap({ drilled.scene.mesh.faceReferences[$0] }) {
            if try await service.contains(SIMD3(57, 20, 7), onPlanarFace: key, of: drilled.scene.solid) { floor = key }
        }
        let key = try XCTUnwrap(floor)
        let support = try await service.frame(of: key, on: drilled.scene.solid)
        let child = Feature(.hole(try .init(frame: support, center: Point2(57, 20), diameter: 2, depth: .blind(2))),
                            inputs: [.target(drilled.version), .face(drilled.version, key)])
        try await append(child, to: history)

        var slit = SketchDraft()
        try slit.rectangle(Point2(54, -5), Point2(56, 45))
        var edited = history.current.package
        edited.manifest.features[2].parameters = .sketch(.init(frame: frame, draft: slit))
        let split = try await history.prepare(edited, editing: profile.id)
        XCTAssertEqual(split.result.states[pair.id], .valid)
        XCTAssertEqual(split.result.states[child.id], .blocked("The support face is missing or ambiguous."))
        XCTAssertEqual(split.downstreamProblems.map(\.id), [child.id])
        XCTAssertEqual(split.result.active[stock.id], drilled.version)
        XCTAssertEqual(history.current.states[child.id], .valid)
    }

    @MainActor
    func testHoleClickPlacementUsesTheReplayedFaceAxesAfterRotation() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let transform = Feature(.transform(.init(translation: SIMD3(0, 0, 3))), inputs: [.target(stock.version)])
        try await append(transform, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let top = try await Self.topFace(of: moved, at: 11, geometry: service)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 4, depth: .throughAll)
        let input = FeatureInput.face(moved.version, top.key)
        let hole = Feature(.hole(parameters), inputs: [.target(moved.version), input])
        try await append(hole, to: history)

        var package = history.current.package
        package.manifest.features[2].parameters = .transform(.init(rotation: SIMD3(0, .pi / 6, 0), translation: SIMD3(0, 0, 3)))
        package.manifest.displayLengthUnit = .inch
        try history.commit(try await history.prepare(package, editing: transform.id))
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Rotated Hole Support.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(url).value
        XCTAssertEqual(document.part.states[hole.id], .valid)
        document.selectFeature(hole.id)
        document.editSelected()
        let layout = try XCTUnwrap(document.command?.hole?.layoutFrame)
        XCTAssertEqual(layout.xDirection.z, -0.5, accuracy: 1e-8)
        XCTAssertEqual(document.unit, .inch)
        let requested = Point2(27.123456789, 15.456321987)
        document.select(.init(kind: .face, version: moved.version, key: top.key, location: layout.world(requested)),
                        additive: false, generation: document.viewportGeneration)
        for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
        let command = try XCTUnwrap(document.command)
        guard case .hole(let relocated) = try command.feature(unit: document.unit).parameters else {
            return XCTFail("Expected an editable hole")
        }
        XCTAssertLessThan(simd_distance(relocated.center, requested), 1e-10)
        XCTAssertEqual(relocated.frame, parameters.frame)
        XCTAssertFalse(document.canUndo)

        document.changeCommand {
            $0.patternKind = .rectangular
            $0.patternRows = "2"
        }
        let rectangular = try XCTUnwrap(document.command?.repetitionPattern(unit: .inch))
        XCTAssertEqual(rectangular, .rectangular(try RectangularCutPattern(columns: 2, rows: 2,
                                                                           columnSpacing: 15, rowSpacing: 15)))
        let initialGridDraft = document.command
        XCTAssertTrue(HolePatternPick.columnStep.isAvailable(in: try XCTUnwrap(initialGridDraft)))
        document.toggleHolePatternPick(.columnStep)
        func pickStep(at point: Point2, face: String) async throws {
            document.select(.init(kind: .face, version: moved.version, key: face, location: layout.world(point)),
                            additive: false, generation: document.viewportGeneration)
            for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await pickStep(at: requested + Point2(-9, 6), face: "different face")
        XCTAssertEqual(document.holePatternPick, .columnStep)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        XCTAssertEqual(document.command, initialGridDraft)
        try await pickStep(at: requested + Point2(0, 6), face: top.key)
        XCTAssertEqual(document.inputIssue?.fields, [.columnSpacing])
        XCTAssertEqual(document.holePatternPick, .columnStep)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertNil(document.inputIssue)
        XCTAssertEqual(document.command, initialGridDraft)

        let steps = Point2(-9.123456789, -6.543219876)
        document.toggleHolePatternPick(.columnStep)
        try await pickStep(at: requested + Point2(steps.x, 6), face: top.key)
        XCTAssertNil(document.holePatternPick)
        document.toggleHolePatternPick(.rowStep)
        try await pickStep(at: requested + Point2(7, steps.y), face: top.key)
        XCTAssertNil(document.holePatternPick)
        let gridFeature = try XCTUnwrap(document.command).feature(unit: .inch)
        guard case .hole(let gridHole) = gridFeature.parameters, case .rectangular(let grid) = gridHole.pattern else {
            return XCTFail("Expected an editable rectangular hole pattern.")
        }
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual(grid.rows, 2)
        XCTAssertEqual(grid.columnSpacing, steps.x, accuracy: 1e-10)
        XCTAssertEqual(grid.rowSpacing, steps.y, accuracy: 1e-10)
        XCTAssertLessThan(simd_distance(gridHole.center, requested), 1e-10)
        let gridGuide = HolePlacementGuide(parameters: gridHole, frame: layout)
        XCTAssertEqual(gridGuide.centers.count, 4)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(gridGuide.centers.last), requested + steps), 1e-10)
        XCTAssertEqual(try JSONDecoder().decode(Feature.self, from: JSONEncoder().encode(gridFeature)), gridFeature)
        XCTAssertFalse(document.canUndo)

        document.toggleHolePatternPick(.rowStep)
        document.changeCommand {
            $0.patternKind = .circular
            $0.circularCount = "4"
            $0.circularSweep = "-360"
        }
        XCTAssertNil(document.holePatternPick)
        document.toggleHolePatternPick(.center)
        let center = requested + Point2(0, 5)
        document.select(.init(kind: .face, version: moved.version, key: "different face", location: layout.world(center)),
                        additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.holePatternPick, .center)
        document.select(.init(kind: .face, version: moved.version, key: top.key, location: layout.world(center)),
                        additive: false, generation: document.viewportGeneration)
        for _ in 0..<200 where document.isPlacingHolePoint { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(document.holePatternPick)
        let editable = try XCTUnwrap(document.command)
        let pending = try editable.feature(unit: document.unit)
        guard case .hole(let patterned) = pending.parameters, case .circular(let circle) = patterned.pattern else {
            return XCTFail("Expected an editable circular hole pattern.")
        }
        XCTAssertLessThan(simd_distance(patterned.center, requested), 1e-10)
        XCTAssertLessThan(simd_distance(circle.center, center), 1e-10)
        let guide = HolePlacementGuide(parameters: patterned, frame: layout)
        XCTAssertEqual(guide.centers.count, 4)
        XCTAssertEqual(guide.centers[1].x, center.x - 5, accuracy: 1e-9)
        XCTAssertEqual(guide.centers[1].y, center.y, accuracy: 1e-9)
        let orbit = guide.orbitLines
        XCTAssertGreaterThan(orbit.count, 8)
        XCTAssertTrue(orbit.allSatisfy { abs(simd_dot($0 - layout.origin, layout.normal)) < 1e-5 })

        document.previewCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        let patternedBody = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(patternedBody.scene.properties.volume, 2400 * 8 - 128 * .pi, accuracy: 0.001)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, .hole(parameters))
    }

    func testHoleValidationAndStrictWireRoundTrip() throws {
        let frame = SketchFrame(.xy)
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .blind(2),
                                                entrance: .counterbore(diameter: 8, depth: 3)))
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                                entrance: .countersink(diameter: 8, angle: .pi)))
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                                entrance: .counterbore(diameter: 3, depth: 1)))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .blind(5))
        let encoded = try JSONEncoder().encode(hole)
        XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: encoded), hole)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["placementOrigin"])
        XCTAssertEqual(hole.placementOrigin, .authoredFrame)
        fields["placementOrigin"] = "faceCentroid"
        let centroid = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(centroid.placementOrigin, .faceCentroid)
        XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: JSONEncoder().encode(centroid)), centroid)
        fields.removeValue(forKey: "centerOnFace")
        let current = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertTrue(current.requiresCenterOnFace)
        fields["placementOrigin"] = "unknownReference"
        XCTAssertThrowsError(try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields)))
        fields.removeValue(forKey: "placementOrigin")
        fields["entranceAngle"] = 90
        let invalid = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertThrowsError(try JSONDecoder().decode(HoleParameters.self, from: invalid))
    }

    func testInvalidCommandInputsIdentifyTheFieldsToCorrect() throws {
        func expect(_ fields: [ModelInputError.Field], _ action: @autoclosure () throws -> some Any) {
            XCTAssertThrowsError(try action()) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, fields)
            }
        }

        let target = BodyVersion(CADID(), CADID())
        var command = ModelCommand(kind: .hole, target: target, amount: "")
        command.hole = HoleCommandDraft(frame: SketchFrame(.xy), support: .face(target, "top"), unit: .mm)
        command.hole?.diameter = "2 px"
        expect([.diameter], try command.feature(unit: .mm))
        command.hole?.diameter = "5"
        command.hole?.entrance = .counterbore
        command.hole?.entranceDiameter = "4"
        expect([.entranceDiameter], try command.feature(unit: .mm))
        command.hole?.entranceDiameter = "8"
        command.hole?.entranceDepth = "6"
        expect([.blindDepth], try command.feature(unit: .mm))
        command.hole?.depthKind = .throughAll
        XCTAssertNoThrow(try command.feature(unit: .mm))

        command.patternKind = .rectangular
        command.patternColumns = "11"
        command.patternRows = "10"
        expect([.columns, .rows], try command.feature(unit: .mm))
        command.patternRows = " 1 "
        command.rowSpacing = "ignored"
        XCTAssertNoThrow(try command.feature(unit: .mm))
        command.columnSpacing = "0"
        expect([.columnSpacing], try command.feature(unit: .mm))

        command.patternKind = .circular
        command.circularCenterY = "2000 m"
        expect([.patternCenterY], try command.feature(unit: .mm))
        command.circularCenterY = "0"
        command.circularSweep = "410 deg"
        expect([.sweep], try command.feature(unit: .mm))
    }

    @MainActor
    func testReplacingLostFacesPreservesSketchDimensionsAndKeepsHolesDrillingInward() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let (_, alternateFeature) = try await makeStock(in: history, thickness: 8)
        let alternate = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == alternateFeature.id })
        let move = Feature(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(stock.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        let top = try await Self.topFace(of: moved, at: 12, geometry: service)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(12, 4), radius: 1)
        let sketch = Feature(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(moved.version, top.key)])
        try await append(sketch, to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(10, 20), diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 8, depth: 3),
                                            pattern: .rectangular(grid))
        let hole = Feature(.hole(parameters), inputs: [.target(moved.version), .face(moved.version, top.key)])
        try await append(hole, to: history)
        let (_, laterFeature) = try await makeStock(in: history, thickness: 4, plane: .xz)
        let later = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == laterFeature.id })

        var package = history.current.package
        let moveIndex = try XCTUnwrap(package.manifest.features.firstIndex(where: { $0.id == move.id }))
        package.manifest.features[moveIndex].enabled = false
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Reference Repair.maccad")
        try await NativePackage.save(package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        XCTAssertEqual(document.part.states[sketch.id]?.title, "Blocked")
        XCTAssertEqual(document.part.states[hole.id]?.title, "Blocked")
        XCTAssertEqual(document.part.upstreamFailures[stock.version]?.map(\.id), [hole.id])
        XCTAssertNil(document.part.upstreamFailures[alternate.version])

        func finishWorking() async {
            for _ in 0..<300 where document.isWorking { try? await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(document.isWorking)
        }

        document.selectFeature(sketch.id)
        document.editSelected()
        XCTAssertEqual(document.faceRepair?.bodies.map(\.id), [stock.id, alternate.id])
        document.selectReplacementSupport(.body(later.version))
        XCTAssertEqual(document.faceRepair?.body?.version, stock.version)
        document.selectReplacementSupport(.datum(.xy))
        XCTAssertEqual(document.faceRepair?.frame, SketchFrame(.xy))
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, package.manifest)

        document.editSelected()
        let side = try await Self.planarFace(of: stock, geometry: service) { $0.normal.x > 0.99 }
        document.select(.init(kind: .face, version: stock.version, key: side.key), additive: false,
                        generation: document.viewportGeneration)
        await finishWorking()
        document.continueFaceRepair()
        var faceDraft = draft
        faceDraft.coordinateSpace = .planarFace
        XCTAssertEqual(document.sketch?.draft, faceDraft)
        XCTAssertEqual(document.sketch?.support, .face(stock.version, side.key))
        XCTAssertEqual(try XCTUnwrap(document.sketch?.frame.xDirection.y), 1, accuracy: 1e-6)
        document.finishSketch()
        await finishWorking()
        XCTAssertEqual(document.part.states[sketch.id], .valid)
        XCTAssertEqual(document.part.states[hole.id]?.title, "Blocked")
        document.undo()
        XCTAssertEqual(document.part.states[sketch.id]?.title, "Blocked")
        document.redo()
        XCTAssertEqual(document.part.states[sketch.id], .valid)

        document.selectFeature(hole.id)
        document.editSelected()
        document.selectReplacementSupport(.body(alternate.version))
        let bottom = try await Self.planarFace(of: alternate, geometry: service) { $0.normal.z < -0.99 }
        document.selectReplacementFace(bottom.key)
        await finishWorking()
        document.continueFaceRepair()
        await finishWorking()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The hole preview is unavailable.")
        document.applyPreview()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        XCTAssertEqual(document.part.active[later.id], later.version)
        let target = try XCTUnwrap(document.part.versions[BodyVersion(alternate.id, hole.id)])
        XCTAssertEqual(target.scene.properties.volume, 2400 * 8 - 2 * .pi * (32 + 36), accuracy: 0.001)
        _ = try holeRim(in: target, center: Point2(30, 20), height: 8)
        let edited = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == hole.id })
        guard case .hole(let persisted) = edited.parameters else { return XCTFail("Expected a repaired Hole.") }
        XCTAssertEqual(edited.inputs, [.target(alternate.version), .face(alternate.version, bottom.key)])
        XCTAssertEqual(edited.outputs.first?.bodyId, alternate.id)
        XCTAssertEqual(persisted.center, parameters.center)
        XCTAssertEqual(persisted.entrance, parameters.entrance)
        XCTAssertEqual(persisted.pattern, parameters.pattern)
        let saved = await document.savePart(to: file).value
        XCTAssertTrue(saved)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openPart(file).value
        XCTAssertEqual(reopened.part.states[sketch.id], .valid)
        XCTAssertEqual(reopened.part.states[hole.id], .valid)
        XCTAssertEqual(reopened.part.active[alternate.id], target.version)
    }

    @MainActor
    func testChangingHoleSupportPreservesDraftAndLetsTheUserRecoverFromTheWrongFace() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let seed = Point2(30, 20)
        let bore = try HoleParameters(frame: top.frame, center: seed, diameter: 14, depth: .throughAll)
        try await append(Feature(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let perforated = try XCTUnwrap(history.current.bodies.first)
        let perforatedTop = try await Self.topFace(of: perforated, at: 10, geometry: service)
        let (_, solidFeature) = try await makeStock(in: history, thickness: 12)
        let solid = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == solidFeature.id })
        let solidTop = try await Self.topFace(of: solid, at: 12, geometry: service)
        let solidBottom = try await Self.planarFace(of: solid, geometry: service) { $0.normal.z < -0.9 }
        let hole = Feature(.hole(try .init(frame: solidTop.frame, center: seed, diameter: 4.75, depth: .blind(4.5))),
                           inputs: [.target(solid.version), .face(solid.version, solidTop.key)])
        try await append(hole, to: history)

        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Change Hole Support.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        let base = document.part.package.manifest
        document.selectFeature(hole.id)
        document.editSelected()
        document.changeCommand { draft in
            draft.hole?.diameter = "5.750000001 mm"
            draft.hole?.depth = "5.250000001 mm"
            draft.patternKind = .rectangular
            draft.columnSpacing = "13.000000001 mm"
        }
        let original = try XCTUnwrap(document.command)

        func awaitGeometry() async throws {
            for _ in 0..<250 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(document.isWorking)
        }

        document.previewCommand()
        try await awaitGeometry()
        XCTAssertTrue(document.canApplyPreview)
        let camera = document.camera
        document.changeHoleSupport()
        XCTAssertNil(document.command)
        document.selectReplacementFace(solidBottom.key)
        try await awaitGeometry()
        let bottom = try XCTUnwrap(document.faceRepair?.faceDetails)
        let properties = try XCTUnwrap(bottom.properties)
        XCTAssertEqual(bottom.plane.normal, SIMD3(0, 0, -1))
        XCTAssertEqual(properties.area, 2_400, accuracy: 1e-8)
        XCTAssertLessThan(simd_distance(properties.centroid, SIMD3(30, 20, 0)), 1e-8)
        XCTAssertEqual(document.faceRepair?.frame?.normal, SIMD3(0, 0, 1))
        document.lookAtReplacementFace(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .bottom)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 0))

        document.selectReplacementFace(solidTop.key)
        XCTAssertNil(document.faceRepair?.faceDetails)
        try await awaitGeometry()
        XCTAssertEqual(document.faceRepair?.faceDetails?.plane.normal, SIMD3(0, 0, 1))
        document.cancelFaceRepair()
        try await awaitGeometry()
        XCTAssertEqual(document.command, original)
        XCTAssertEqual(document.camera, camera)
        XCTAssertTrue(document.canApplyPreview)

        document.changeHoleSupport()
        document.selectReplacementSupport(.body(perforated.version))
        document.selectReplacementFace(perforatedTop.key)
        try await awaitGeometry()
        document.continueFaceRepair()
        try await awaitGeometry()
        XCTAssertEqual(document.inputIssue?.fields, [.centerX, .centerY])
        XCTAssertFalse(document.canApplyPreview)
        let rejected = try XCTUnwrap(document.command)
        XCTAssertEqual(rejected.target, perforated.version)
        let rejectedCamera = document.camera
        let rejectedIssue = document.inputIssue
        document.changeHoleSupport()
        document.selectReplacementSupport(.body(solid.version))
        XCTAssertNil(document.faceRepair?.faceDetails)
        document.cancelCommand()
        XCTAssertEqual(document.command, rejected)
        XCTAssertEqual(document.camera, rejectedCamera)
        XCTAssertEqual(document.inputIssue, rejectedIssue)
        XCTAssertEqual(document.part.package.manifest, base)

        document.changeHoleSupport()
        document.selectReplacementSupport(.body(solid.version))
        document.selectReplacementFace(solidTop.key)
        try await awaitGeometry()
        document.continueFaceRepair()
        try await awaitGeometry()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The revised Hole did not preview.")
        let repaired = try XCTUnwrap(document.command)
        XCTAssertEqual(repaired.hole?.centerX, original.hole?.centerX)
        XCTAssertEqual(repaired.hole?.centerY, original.hole?.centerY)
        XCTAssertEqual(repaired.hole?.diameter, original.hole?.diameter)
        XCTAssertEqual(repaired.hole?.depth, original.hole?.depth)
        XCTAssertEqual(repaired.columnSpacing, original.columnSpacing)
        let authored = try original.feature(unit: document.unit)
        let replacement = try repaired.feature(unit: document.unit)
        XCTAssertEqual(replacement, authored)
        document.applyPreview()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, base.features)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, authored.parameters)
        document.cancelOperations()
    }

    @MainActor
    private func makeStock(in history: PartHistory, thickness: Double,
                           direction: ExtrudeParameters.Direction = .normal,
                           plane: DatumPlane = .xy) async throws -> (EvaluatedBody, Feature) {
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft)), inputs: [.datum(plane)])
        try await append(sketch, to: history)
        let extrusion = Feature(.extrude(.init(distance: thickness, direction: direction)), inputs: [.profile(sketch.id)])
        try await append(extrusion, to: history)
        return (try XCTUnwrap(history.current.bodies.first), extrusion)
    }

    @MainActor
    private func append(_ feature: Feature, to history: PartHistory) async throws {
        var package = history.current.package
        package.manifest.features.append(feature)
        try history.commit(try await history.prepare(package, editing: feature.id))
    }

    func testBlueprintHoleCalloutCountsUniqueCutsAndShowsSignedGridSpacing() throws {
        let grid = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: -18, rowSpacing: 12)
        let hole = try HoleParameters(frame: SketchFrame(.xy), center: Point2(15, 20), diameter: 4,
                                      depth: .blind(6.5), entrance: .counterbore(diameter: 8, depth: 1.5),
                                      pattern: .rectangular(grid),
                                      omittedPositions: [.rectangular(row: 1, column: 2), .rectangular(row: 1, column: 4)],
                                      drillPointAngle: 118 * .pi / 180)
        let diagnostics = CutPatternDiagnostics(positionsWithoutMaterial: [0, 2, 5, 5, 7],
                                                 coincidentPositions: [-1, 5, 6, 6, 42],
                                                 omittedPositions: [2, 3, 3, 99])
        let lines = BlueprintHoleAnnotation(hole: hole, unit: .mm, diagnostics: diagnostics).lines
        let shaft = try XCTUnwrap(lines.first)
        XCTAssertTrue(shaft.hasPrefix("2× Ø4 mm"))
        XCTAssertTrue(shaft.contains("\(Dimensions.format(6.5, unit: .mm)) mm cylindrical"))
        XCTAssertTrue(lines.contains("Grid 3×2"))
        XCTAssertTrue(lines.contains("X \(Dimensions.format(-18, unit: .mm)) mm · Y +12 mm"))
        XCTAssertTrue(lines.contains("6 planned · 2 omitted · 1 off stock · 1 coincident"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("Counterbore Ø8 mm") })
        let totalDepth = try XCTUnwrap(hole.totalBlindDepth)
        XCTAssertTrue(lines.contains("Drill point 118° · \(Dimensions.format(totalDepth, unit: .mm)) mm to tip"))

        let linear = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: -12)
        let pair = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3, depth: .throughAll,
                                      pattern: .rectangular(linear))
        let pairLines = BlueprintHoleAnnotation(hole: pair, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(pairLines.first, "2× Ø3 mm · Through All")
        XCTAssertTrue(pairLines.contains("Y \(Dimensions.format(-12, unit: .mm)) mm"))
        XCTAssertFalse(pairLines.contains { $0.hasPrefix("X ") || $0.contains("planned") })
    }

    func testBlueprintHoleCalloutShowsNominalAngularSpacingAndDisplayUnits() throws {
        let pitch = try HoleParameters.PitchCircle(diameter: 56, seedAngle: 0)
        let ring = try CircularCutPattern(count: 6, center: .zero, sweep: 2 * .pi)
        let hole = try HoleParameters(frame: SketchFrame(.xy), pitchCircle: pitch, diameter: 4.5, depth: .throughAll,
                                      entrance: .countersink(diameter: 9, angle: .pi / 2), circularPattern: ring,
                                      omittedPositions: [.circular(instance: 4), .circular(instance: 7)])
        let lines = BlueprintHoleAnnotation(hole: hole, unit: .inch, diagnostics: nil).lines
        XCTAssertEqual(lines.first, "5× Ø\(Dimensions.format(4.5, unit: .inch)) in · Through All")
        XCTAssertTrue(lines.contains("Countersink Ø\(Dimensions.format(9, unit: .inch)) in · 90°"))
        XCTAssertTrue(lines.contains("PCD Ø\(Dimensions.format(56, unit: .inch)) in · +60° step"))
        XCTAssertTrue(lines.contains("6 planned · 1 omitted"))
        XCTAssertFalse(lines.contains { $0.contains("sweep") })

        let partial = try CircularCutPattern(count: 5, center: .zero, sweep: -2 * .pi / 3)
        let limited = try HoleParameters(frame: SketchFrame(.xy), pitchCircle: pitch, diameter: 4.5,
                                         depth: .toFace, circularPattern: partial)
        let partialLines = BlueprintHoleAnnotation(hole: limited, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(partialLines.first, "5× Ø\(Dimensions.format(4.5, unit: .mm)) mm · To Face")
        XCTAssertTrue(partialLines.contains("PCD Ø56 mm · \(Dimensions.formatAngle(partial.angularStep))° step"))
        XCTAssertTrue(partialLines.contains("\(Dimensions.formatAngle(partial.sweep))° sweep"))
        XCTAssertFalse(partialLines.contains { $0.contains("deep") || $0.contains("planned") })

        let sketchCenters = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3,
                                               depth: .throughAll, sketchCenters: [CADID(), CADID(), CADID()])
        let sketchLines = BlueprintHoleAnnotation(hole: sketchCenters, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(sketchLines.first, "3× Ø3 mm · Through All")
        let single = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3, depth: .blind(5))
        XCTAssertEqual(BlueprintHoleAnnotation(hole: single, unit: .mm, diagnostics: nil).lines, ["Ø3 mm · 5 mm deep"])
    }

    func testBlueprintCalloutLayoutKeepsTheLeaderAndTextInsideItsPane() throws {
        let pane = CGRect(x: 320, y: 20, width: 340, height: 280)
        let boxSize = CGSize(width: 172, height: 74)
        func verify(_ anchor: CGPoint, boxSize: CGSize, pane: CGRect) throws {
            let placement = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: pane))
            XCTAssertTrue(pane.contains(placement.box))
            XCTAssertEqual(placement.box.size, boxSize)
            XCTAssertFalse(placement.box.contains(anchor))
            let contact = placement.contact
            XCTAssertTrue(pane.contains(contact))
            let boundary = [abs(contact.x - placement.box.minX), abs(contact.x - placement.box.maxX),
                            abs(contact.y - placement.box.minY), abs(contact.y - placement.box.maxY)]
            XCTAssertEqual(try XCTUnwrap(boundary.min()), 0, accuracy: 1e-6)
            XCTAssertTrue(placement.box.insetBy(dx: -1e-6, dy: -1e-6).contains(contact))
        }
        for x in [pane.minX + 4, pane.maxX - 4] {
            for y in [pane.minY + 4, pane.maxY - 4] {
                try verify(CGPoint(x: x, y: y), boxSize: boxSize, pane: pane)
            }
        }
        let narrow = CGRect(x: 600, y: 20, width: 154, height: 312)
        let anchor = CGPoint(x: narrow.midX, y: narrow.midY)
        try verify(anchor, boxSize: CGSize(width: 132, height: 87), pane: narrow)
        XCTAssertNil(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: narrow))

        let lines = ["5× Ø4.5 mm · Through All", "Countersink Ø9 mm · 90°"]
        XCTAssertEqual(BlueprintCalloutPlacement.wrappedLines(lines, width: 20) { CGFloat($0.count) },
                       ["5× Ø4.5 mm", "Through All", "Countersink Ø9 mm", "90°"])
        XCTAssertEqual(BlueprintCalloutPlacement.wrappedLines(lines, width: 40) { CGFloat($0.count) }, lines)
    }

    func testBlueprintCalloutLayoutKeepsPinnedLabelsAndLeadersClear() throws {
        let pane = CGRect(x: 0, y: 0, width: 320, height: 240)
        let anchor = CGPoint(x: 160, y: 120)
        let size = CGSize(width: 80, height: 40)
        let preferred = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane))

        let anotherAnchor = CGPoint(x: 90, y: 80)
        let second = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                    avoiding: [preferred.box], leavingVisible: [anotherAnchor]))
        XCTAssertFalse(second.box.intersects(preferred.box))
        XCTAssertFalse(second.box.contains(anotherAnchor))
        XCTAssertGreaterThan(second.box.minY, anchor.y)

        let midpoint = CGPoint(x: (anchor.x + preferred.contact.x) / 2, y: (anchor.y + preferred.contact.y) / 2)
        let control = CGRect(x: midpoint.x - 2, y: midpoint.y - 2, width: 4, height: 4)
        XCTAssertFalse(preferred.box.intersects(control))
        let besideControl = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                           avoiding: [control]))
        XCTAssertLessThan(besideControl.contact.x, anchor.x)
        XCTAssertFalse(besideControl.box.intersects(control))

        let leader = (anchor: CGPoint(x: 200, y: 55), contact: CGPoint(x: 200, y: 112))
        XCTAssertFalse(preferred.box.contains(leader.anchor) || preferred.box.contains(leader.contact))
        let besideLeader = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                          leavingLeadersVisible: [leader]))
        XCTAssertLessThan(besideLeader.box.maxX, leader.anchor.x)

        let narrow = CGRect(x: 0, y: 0, width: 154, height: 312)
        let narrowAnchor = CGPoint(x: narrow.midX, y: narrow.midY)
        let wideLabel = CGSize(width: 132, height: 52)
        let sideControls = [CGRect(x: 10, y: 90, width: 18, height: 25), CGRect(x: 10, y: 185, width: 18, height: 25)]
        let furtherAway = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: narrowAnchor, boxSize: wideLabel, in: narrow,
                                                                        avoiding: sideControls))
        XCTAssertLessThan(furtherAway.box.maxY, sideControls[0].minY)
        XCTAssertTrue(narrow.contains(furtherAway.box))
        XCTAssertNil(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane, avoiding: [pane]))
    }

    @MainActor
    func testBlueprintHoleLeaderFollowsAVisiblePatternRim() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let parameters = try HoleParameters(frame: support.frame, center: Point2(15, 20), diameter: 4, depth: .blind(5),
                                            entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)])
        try await append(hole, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        let frame = try XCTUnwrap(history.current.holeLayoutFrames[hole.id])
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: result.scene.mesh)
        var camera = Camera()
        camera.fit(minimum: result.scene.properties.minimum, maximum: result.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 800, height: 600)
        let wide = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        let right = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.5, size: size, displayScale: 2))

        func coveringPlate(at x: Double) async throws -> EvaluatedBody {
            let box = try await service.box(width: 12, depth: 12, height: 1)
            let above = try await service.transform(box, by: .init(translation: SIMD3(x, 14, 12)))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: above))
        }
        let seedCover = try await coveringPlate(at: 9)
        let copyCover = try await coveringPlate(at: 39)
        func verifyRim(_ anchor: CGPoint, in projection: BlueprintProjection, bodies: [EvaluatedBody], x: Double) throws {
            let hit = try XCTUnwrap(projection.pick(at: anchor, kind: .edge, in: bodies, radius: 0.05))
            XCTAssertEqual(hit.version, result.version)
            let mesh = result.scene.mesh
            let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4, accuracy: 1e-6)
            XCTAssertEqual(mesh.worldPoint(rim.center).x, x, accuracy: 1e-6)
            XCTAssertEqual(mesh.worldPoint(rim.center).z, 10, accuracy: 1e-6)
        }
        let seed = try XCTUnwrap(anchors.visiblePoint(in: wide, on: result.version, bodies: [result]))
        try verifyRim(seed, in: wide, bodies: [result], x: 15)
        let copy = try XCTUnwrap(anchors.visiblePoint(in: right, on: result.version, bodies: [result]))
        try verifyRim(copy, in: right, bodies: [result], x: 45)
        let miss = CutPatternDiagnostics(positionsWithoutMaterial: [2], coincidentPositions: [])
        let machined = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: result.scene.mesh, diagnostics: miss)
        XCTAssertNil(machined.visiblePoint(in: right, on: result.version, bodies: [result]))
        let uncovered = [result, seedCover]
        let visible = try XCTUnwrap(anchors.visiblePoint(in: wide, on: result.version, bodies: uncovered))
        try verifyRim(visible, in: wide, bodies: uncovered, x: 45)
        XCTAssertNil(anchors.visiblePoint(in: wide, on: result.version, bodies: [result, seedCover, copyCover]))

        let first = Feature(.transform(.init(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(200, 300, 400))),
                            inputs: [.target(result.version)])
        try await append(first, to: history)
        let intermediate = try XCTUnwrap(history.current.bodies.first)
        let second = Feature(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(-100, 40, 7))),
                             inputs: [.target(intermediate.version)])
        try await append(second, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let placement = try XCTUnwrap(BlueprintRigidPlacement(from: result.version, to: moved.version, in: history.current))
        let movedFrame = placement.frame(frame)
        let firstCenter = SIMD3<Double>(320, 330, -208)
        let secondCenter = SIMD3<Double>(320, 330, -238)
        XCTAssertEqual(simd_distance(movedFrame.world(parameters.center), firstCenter), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(placement.direction(frame.normal), SIMD3(0, -1, 0)), 0, accuracy: 1e-8)
        camera.fit(minimum: moved.scene.properties.minimum, maximum: moved.scene.properties.maximum)
        camera.angles = Camera.Orientation.front.angles
        let movedLens = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        let movedAnchors = BlueprintHoleAnchors(parameters: parameters, frame: movedFrame, mesh: moved.scene.mesh)
        let movedAnchor = try XCTUnwrap(movedAnchors.visiblePoint(in: movedLens, on: moved.version, bodies: [moved]))
        let movedHit = try XCTUnwrap(movedLens.pick(at: movedAnchor, kind: .edge, in: [moved], radius: 0.05))
        let movedRim = try XCTUnwrap(moved.scene.mesh.circularEdges.first { $0.key == movedHit.meshOrdinal })
        XCTAssertEqual(movedRim.radius, 4, accuracy: 1e-7)
        let rimCenter = moved.scene.mesh.worldPoint(movedRim.center)
        XCTAssertLessThan(min(simd_distance(rimCenter, firstCenter), simd_distance(rimCenter, secondCenter)), 1e-7)

        let newSupport = try await Self.planarFace(of: moved, geometry: service) {
            $0.normal.y < -0.9 && abs($0.origin.y - 330) < 1e-6
        }
        let location = SIMD3<Double>(305, 330, -200) - newSupport.frame.origin
        let center = Point2(simd_dot(location, newSupport.frame.xDirection), simd_dot(location, newSupport.frame.yDirection))
        let pocket = try HoleParameters(frame: newSupport.frame, center: center, diameter: 2, depth: .blind(2))
        try await append(Feature(.hole(pocket), inputs: [.target(moved.version), .face(moved.version, newSupport.key)]), to: history)
        let changed = try XCTUnwrap(history.current.bodies.first)
        XCTAssertNil(BlueprintRigidPlacement(from: result.version, to: changed.version, in: history.current))
    }

    @MainActor
    func testBlueprintHoleCalloutChecksTheReusedSeatOfAPatternPosition() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (blank, _) = try await makeStock(in: history, thickness: 10)
        let xy = SketchFrame(.xy)
        let frame = xy.offsetAlongNormal(by: 10)
        let oldEntry = try await Self.topFace(of: blank, at: 10, geometry: service)
        let recess = try HoleParameters(frame: frame, center: Point2(45, 20), diameter: 8, depth: .blind(1))
        try await append(Feature(.hole(recess), inputs: [.target(blank.version), .face(blank.version, oldEntry.key)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)

        let entry = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let pattern = try HoleParameters(frame: frame, center: Point2(15, 20), diameter: 4, depth: .blind(5),
                                         entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let feature = Feature(.hole(pattern), inputs: [.target(stock.version), .face(stock.version, entry.key)])
        try await append(feature, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(stock.scene.properties.volume - drilled.scene.properties.volume, 48 * .pi, accuracy: 1e-6)

        func cut(_ a: Point2, _ b: Point2, at z: Double, depth: Double,
                 direction: ExtrudeParameters.Direction) async throws -> EvaluatedBody {
            let target = try XCTUnwrap(history.current.bodies.first)
            var draft = SketchDraft()
            try draft.rectangle(a, b)
            let profile = Feature(.sketch(.init(frame: xy, draft: draft, planeOffset: z)), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            let cut = Feature(.extrude(.init(distance: depth, direction: direction, mode: .cut)),
                              inputs: [.profile(profile.id), .target(target.version)])
            try await append(cut, to: history)
            return try XCTUnwrap(history.current.bodies.first)
        }

        let remotelyCut = try await cut(Point2(5, 5), Point2(9, 9), at: 10, depth: 2, direction: .reverse)
        let remotePath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: remotelyCut, in: history.current))
        let unchanged = try await remotePath.retainsCavity(using: service)
        XCTAssertTrue(unchanged)

        // The groove intersects the inherited seat wall between its shoulder
        // and rim. The new shaft and both circular entry rims remain whole.
        let grooved = try await cut(Point2(47.5, 19.5), Point2(50, 20.5), at: 9.25, depth: 0.25, direction: .normal)
        let mesh = grooved.scene.mesh
        for center in [SIMD3<Double>(15, 20, 10), SIMD3<Double>(45, 20, 10)] {
            XCTAssertTrue(mesh.circularEdges.contains {
                abs($0.radius - 4) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
            })
        }
        let groovedPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: grooved, in: history.current))
        let unchangedAfterGroove = try await groovedPath.retainsCavity(using: service)
        XCTAssertFalse(unchangedAfterGroove)
    }

    @MainActor
    func testBlueprintHoleCalloutRequiresIntactCavitiesAfterMachining() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let xy = SketchFrame(.xy)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let parameters = try HoleParameters(frame: xy.offsetAlongNormal(by: 10), center: Point2(15, 20),
                                            diameter: 4, depth: .blind(5),
                                            entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)])
        try await append(hole, to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first)

        let mesh = drilled.scene.mesh
        let corner = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.count >= 2 && points.allSatisfy { abs($0.x) < 1e-7 && abs($0.y) < 1e-7 }
        })
        let cornerKey = try XCTUnwrap(mesh.edgeReferences[corner.key])
        let finish = Feature(.chamfer(0.8), inputs: [.target(drilled.version), .edge(drilled.version, cornerKey)])
        try await append(finish, to: history)
        let finished = try XCTUnwrap(history.current.bodies.first)
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(100, 4, 3))),
                           inputs: [.target(finished.version)])
        try await append(move, to: history)

        func machine(_ a: Point2, _ b: Point2, z: Double, depth: Double,
                     direction: ExtrudeParameters.Direction = .normal,
                     mode: ExtrudeParameters.Mode = .cut) async throws -> EvaluatedBody {
            let target = try XCTUnwrap(history.current.bodies.first)
            var draft = SketchDraft()
            try draft.rectangle(a, b)
            let profile = Feature(.sketch(.init(frame: xy, draft: draft, planeOffset: z)), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            let feature = Feature(.extrude(.init(distance: depth, direction: direction, mode: mode)),
                                  inputs: [.profile(profile.id), .target(target.version)])
            try await append(feature, to: history)
            return try XCTUnwrap(history.current.bodies.first)
        }

        let machined = try await machine(Point2(87, 27), Point2(93, 34), z: 13, depth: 2, direction: .reverse)
        let machinedPart = history.current
        let path = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: machined, in: machinedPart))
        let intact = try await path.retainsCavity(using: service)
        XCTAssertTrue(intact)

        let frame = try XCTUnwrap(machinedPart.holeLayoutFrames[hole.id])
        let movedFrame = path.placement.frame(frame)
        let seed = SIMD3<Double>(80, 19, 13)
        let copy = SIMD3<Double>(80, 49, 13)
        XCTAssertEqual(simd_distance(movedFrame.world(parameters.center), seed), 0, accuracy: 1e-7)

        func visibleEntrance(on body: EvaluatedBody) throws {
            let mesh = body.scene.mesh
            for center in [seed, copy] {
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs($0.radius - 4) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                })
            }
            var camera = Camera()
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1,
                                                                size: CGSize(width: 800, height: 600), displayScale: 2))
            let anchors = BlueprintHoleAnchors(parameters: parameters, frame: movedFrame, mesh: mesh)
            let point = try XCTUnwrap(anchors.visiblePoint(in: projection, on: body.version, bodies: [body]))
            let hit = try XCTUnwrap(projection.pick(at: point, kind: .edge, in: [body], radius: 0.05))
            let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4, accuracy: 1e-7)
        }
        try visibleEntrance(on: machined)

        // Open the floor of the second blind hole from below. The counterbore
        // entrances survive, so their continued visibility alone cannot certify the label.
        let breached = try await machine(Point2(75, 44), Point2(85, 54), z: 3, depth: 6)
        try visibleEntrance(on: breached)
        let breachedPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: breached, in: history.current))
        let unchangedAfterBreakthrough = try await breachedPath.retainsCavity(using: service)
        XCTAssertFalse(unchangedAfterBreakthrough)
        XCTAssertEqual(machined.scene.properties.volume - breached.scene.properties.volume, 600 - 4 * .pi, accuracy: 1e-5)

        history.open(machinedPart)
        let added = try await machine(Point2(66, 34), Point2(73, 40), z: 12, depth: 2, mode: .join)
        XCTAssertNil(BlueprintHolePath(from: drilled.version, to: added, in: history.current))
    }

    private static func topFace(of body: EvaluatedBody, at height: Double, geometry: GeometryService) async throws
        -> (key: String, frame: SketchFrame) {
        try await planarFace(of: body, geometry: geometry) { $0.normal.z > 0.9 && abs($0.origin.z - height) < 1e-5 }
    }

    private static func planarFace(of body: EvaluatedBody, geometry: GeometryService,
                                   matching: @Sendable (SketchFrame) -> Bool) async throws -> (key: String, frame: SketchFrame) {
        let mesh = body.scene.mesh
        for key in mesh.planarFaceKeys.sorted().compactMap({ mesh.faceReferences[$0] }) {
            let frame = try await geometry.frame(of: key, on: body.scene.solid)
            if matching(frame) { return (key, frame) }
        }
        throw SketchError.invalid("The stock has no matching planar face.")
    }

    private func holeRim(in body: EvaluatedBody, center: Point2, height: Double, radius: Double = 2) throws -> String {
        let mesh = body.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.count > 4 && points.allSatisfy {
                abs($0.z - height) < 1e-4
                    && abs(hypot($0.x - center.x, $0.y - center.y) - radius) < 1e-4
            }
        })
        return try XCTUnwrap(mesh.edgeReferences[edge.key])
    }
}
