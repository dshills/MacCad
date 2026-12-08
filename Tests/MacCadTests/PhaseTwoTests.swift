import Foundation
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch
import XCTest
import simd
@testable import MacCad

final class PhaseTwoTests: XCTestCase {
    private var geometry: GeometryService {
        GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    @MainActor
    func testBracketWidthEditUndoRedoAndNativeReplay() async throws {
        let service = geometry
        let part = PartHistory(evaluator: PartEvaluator(geometry: service))
        var profile = SketchDraft()
        try profile.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let (first, opposite) = try XCTUnwrap(profile.dimensionedRectangleDiagonal)
        try profile.centeredCircle(between: first, and: opposite, radius: 5)
        let sketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: part)
        try await append(extrusion, to: part)
        let initial = try XCTUnwrap(part.current.bodies.first)
        XCTAssertEqual(initial.scene.properties.solidCount, 1)
        XCTAssertEqual(initial.scene.properties.volume, (60 * 40 - Double.pi * 25) * 8, accuracy: 0.01)
        XCTAssertFalse(initial.scene.mesh.edgeReferences.isEmpty)
        var candidate = part.current.package
        let index = try XCTUnwrap(profile.constraints.firstIndex { $0.kind == .length })
        profile.constraints[index].value = .scalar(65)
        candidate.manifest.features[0].parameters = .sketch(SketchParameters(frame: SketchFrame(.xy), draft: profile))
        try part.commit(try await part.prepare(candidate, editing: sketch.id))
        let edited = try XCTUnwrap(part.current.bodies.first)
        XCTAssertEqual(edited.id, initial.id)
        XCTAssertEqual(edited.scene.properties.maximum.x, 65, accuracy: 1e-5)
        XCTAssertEqual(edited.scene.properties.volume, (65 * 40 - Double.pi * 25) * 8, accuracy: 0.01)
        let circle = part.current.sketches[sketch.id]?.solution.sketch.entities.last?.curve
        let center = try XCTUnwrap(circle?.point(.center))
        XCTAssertEqual(center.x, 32.5, accuracy: 1e-5)
        XCTAssertEqual(center.y, 20, accuracy: 1e-5)
        let committed = part.current.package.manifest.revision
        part.undo()
        XCTAssertEqual(part.current.bodies.first?.id, initial.id)
        XCTAssertEqual(try XCTUnwrap(part.current.bodies.first).scene.properties.maximum.x, 60, accuracy: 1e-5)
        part.redo()
        XCTAssertEqual(try XCTUnwrap(part.current.bodies.first).scene.properties.maximum.x, 65, accuracy: 1e-5)
        XCTAssertGreaterThan(part.current.package.manifest.revision, committed)

        let file = try folder().appendingPathComponent("Bracket.maccad")
        try await NativePackage.save(part.current.package, to: file)
        try await NativePackage.save(part.current.package, to: file)
        let replay = SceneDocument(geometry: service)
        await replay.openPart(file).value
        XCTAssertNil(replay.error)
        XCTAssertEqual(replay.part.package.manifest, part.current.package.manifest)
        XCTAssertEqual(replay.part.bodies.first?.id, initial.id)
        XCTAssertEqual(replay.part.bodies.first?.scene.mesh.edgeReferences, edited.scene.mesh.edgeReferences)
        XCTAssertFalse(replay.canUndo)
    }

    @MainActor
    func testCutFilletBlockedReferenceCancelKeepUndoAndReplace() async throws {
        let part = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var rectangle = SketchDraft()
        try rectangle.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let base = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: rectangle)), inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(base.id)])
        try await append(base, to: part)
        try await append(extrude, to: part)
        let target = try XCTUnwrap(part.current.bodies.first?.version)
        let pocket = SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 20), radius: 6))])
        let cutSketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: pocket)), inputs: [.datum(.xy)])
        let cut = Feature(.extrude(ExtrudeParameters(distance: 6, mode: .cut)), inputs: [.profile(cutSketch.id), .target(target)])
        try await append(cutSketch, to: part)
        try await append(cut, to: part)
        let cutVersion = BodyVersion(target.bodyId, cut.id)
        let cutBody = try XCTUnwrap(part.current.versions[cutVersion])
        let circularFloor = try edge(in: cutBody) { points in
            points.count > 4 && points.allSatisfy { abs($0.z - 6) < 1e-4 }
        }
        let fillet = Feature(.fillet(0.4), inputs: [.target(cutVersion), .edge(cutVersion, circularFloor)])
        try await append(fillet, to: part)
        var isolated = SketchDraft()
        try isolated.rectangle(Point2(90, 0), Point2(110, 20), dimensioned: true)
        let freeSketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: isolated)), inputs: [.datum(.xy)])
        let free = Feature(.extrude(ExtrudeParameters(distance: 6)), inputs: [.profile(freeSketch.id)])
        try await append(freeSketch, to: part)
        try await append(free, to: part)

        func candidate(_ height: Double) async throws -> PartHistory.Candidate {
            var package = part.current.package
            package.manifest.features[1].parameters = .extrude(ExtrudeParameters(distance: height))
            return try await part.prepare(package, editing: extrude.id)
        }
        let stable = try await candidate(10)
        XCTAssertTrue(stable.downstreamProblems.isEmpty)
        try part.commit(stable)
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        let oldRevision = part.current.package.manifest.revision
        let broken = try await candidate(5)
        XCTAssertEqual(part.current.package.manifest.revision, oldRevision, "Discarding a candidate is Cancel.")
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        XCTAssertEqual(broken.downstreamProblems.count, 1)
        try part.commit(broken)
        XCTAssertEqual(part.current.states[fillet.id]?.title, "Blocked")
        XCTAssertEqual(part.current.states[free.id], .valid)
        XCTAssertEqual(part.current.active[target.bodyId], cutVersion)
        part.undo()
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        part.redo()
        XCTAssertEqual(part.current.states[fillet.id]?.title, "Blocked")

        let reduced = try XCTUnwrap(part.current.versions[cutVersion])
        let straightTop = try edge(in: reduced) { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 5) < 1e-4 && abs($0.y) < 1e-4 }
        }
        var repaired = part.current.package
        let index = try XCTUnwrap(repaired.manifest.features.firstIndex { $0.id == fillet.id })
        repaired.manifest.features[index].inputs = [.target(cutVersion), .edge(cutVersion, straightTop)]
        try part.commit(try await part.prepare(repaired, editing: fillet.id))
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        XCTAssertEqual(part.current.states[free.id], .valid)
    }

    func testConstraintStatusDragAndResiduals() throws {
        let circle = SketchEntity(.circle(center: .zero, radius: 5))
        let line = SketchEntity(.line(.zero, Point2(6, 3)), construction: true)
        let center = SketchRef(circle.id, .center)
        let start = SketchRef(line.id, .start)
        let end = SketchRef(line.id, .end)
        let circleRef = SketchRef(circle.id, .entity)
        let direction = SketchRef(line.id, .entity)
        let datum = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        var draft = SketchDraft(entities: [circle, line, datum])
        let solver = SketchSolver()
        XCTAssertEqual(try solver.solve(draft).status, .underconstrained)
        let drag = try solver.solve(draft, drag: SketchSolver.Drag(center, to: Point2(20, 17)))
        XCTAssertEqual(try XCTUnwrap(drag.sketch.point(center)).y, 17, accuracy: 1e-5)

        draft.constraints = [
            .init(.coincident, [center, .origin]), .init(.radius, [circleRef], .scalar(8)),
            .init(.coincident, [start, center]), .init(.length, [direction], .scalar(10)),
            .init(.fixPoint, [SketchRef(datum.id, .start)], .point(.zero)),
            .init(.fixPoint, [SketchRef(datum.id, .end)], .point(Point2(10, 0))),
            .init(.angle, [SketchRef(datum.id, .entity), direction], .scalar(.pi / 3))
        ]
        let solved = try solver.solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertLessThanOrEqual(solved.linearResidual, 1e-5)
        XCTAssertLessThanOrEqual(solved.angularResidual, 1e-6)
        XCTAssertEqual(try XCTUnwrap(solved.sketch.point(end)).y, 10 * sin(.pi / 3), accuracy: 1e-5)

        var redundant = solved.sketch
        redundant.constraints.append(.init(.radius, [circleRef], .scalar(8)))
        XCTAssertEqual(try solver.solve(redundant).status, .redundant)
        redundant.constraints[redundant.constraints.count - 1].value = .scalar(2)
        let rejected = try solver.solve(redundant)
        XCTAssertFalse(rejected.status.accepted)
        XCTAssertEqual(rejected.sketch.entities, solved.sketch.entities)
    }

    func testCoincidentDistanceAngularWrapAndArcEncoding() throws {
        let a = SketchEntity(.line(.zero, Point2(0, 6)))
        let b = SketchEntity(.line(.zero, Point2(8, 0)))
        let startA = SketchRef(a.id, .start), startB = SketchRef(b.id, .start)
        let distance = SketchConstraint(.distance, [startA, startB], .scalar(4))
        let shapes = [a, b]
        let initial = SketchDraft(entities: shapes, constraints: [distance])
        let solver = SketchSolver()
        let separated = try solver.solve(initial)
        XCTAssertTrue(separated.status.accepted)
        XCTAssertEqual(simd_distance(try XCTUnwrap(separated.sketch.point(startA)), try XCTUnwrap(separated.sketch.point(startB))),
                       4, accuracy: 1e-5)
        let rotated = try solver.solve(SketchDraft(entities: shapes, constraints: [
            .init(.horizontal, [SketchRef(a.id, .entity)]), .init(.vertical, [SketchRef(b.id, .entity)])
        ]))
        XCTAssertTrue(rotated.status.accepted)
        XCTAssertLessThanOrEqual(rotated.angularResidual, 1e-6)
        let arc = SketchEntity(.arc(center: .zero, radius: 8, startAngle: -1e-16, sweep: .pi))
        let decoded = try JSONDecoder().decode(SketchEntity.self, from: JSONEncoder().encode(arc))
        XCTAssertEqual(decoded.curve, .arc(center: .zero, radius: 8, startAngle: 0, sweep: .pi))
    }

    func testSmallConstrainedLineIsIndependentOfDistantGeometry() throws {
        let small = SketchEntity(.line(.zero, Point2(0.01, 0)))
        let distant = SketchEntity(.line(Point2(99_999, 0), Point2(100_000, 0)))
        let line = SketchRef(small.id, .entity), start = SketchRef(small.id, .start)
        let sketch = SketchDraft(entities: [small, distant], constraints: [
            .init(.fixPoint, [start], .point(.zero)),
            .init(.horizontal, [line]), .init(.length, [line], .scalar(0.01))
        ])
        XCTAssertEqual(try SketchSolver().solve(sketch).status, .underconstrained)
    }

    func testThreeCoincidentCentersCanSeedAnEquilateralTriangle() throws {
        let entities = (0..<3).map { _ in SketchEntity(.circle(center: .zero, radius: 1)) }
        let centers = entities.map { SketchRef($0.id, .center) }
        let constraints = centers.indices.map {
            SketchConstraint(.distance, [centers[$0], centers[($0 + 1) % centers.count]], .scalar(5))
        }
        let result = try SketchSolver().solve(SketchDraft(entities: entities, constraints: constraints))
        XCTAssertTrue(result.status.accepted)
        XCTAssertLessThanOrEqual(result.linearResidual, 1e-5)
    }

    func testPlanarFrameNormalizesANonUnitNormal() throws {
        let frame = try SketchFrame.planar(origin: SIMD3(0, 0, 1), normal: SIMD3(0, 0, 2), preserving: nil)
        XCTAssertEqual(frame.origin, SIMD3(0, 0, 1))
        XCTAssertEqual(simd_length(frame.normal), 1, accuracy: 1e-10)
    }

    func testPackageSaveDoesNotReplaceAnUnrelatedDirectory() async throws {
        let file = try folder().appendingPathComponent("Existing.maccad", isDirectory: true)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let unrelated = file.appendingPathComponent("Keep Me.txt")
        let contents = Data("User's existing contents".utf8)
        try contents.write(to: unrelated)
        let new = PartPackage(manifest: PartManifest(occt: "8.0.2"))
        do {
            try await NativePackage.save(new, to: file)
            XCTFail("Save must not replace an unrelated directory")
        } catch {
            XCTAssertEqual(try Data(contentsOf: unrelated), contents)
        }
        let packageURL = file.deletingLastPathComponent().appendingPathComponent("Actual.maccad")
        try await NativePackage.save(new, to: packageURL)
        let notes = packageURL.appendingPathComponent("Notes.txt")
        try contents.write(to: notes)
        do {
            try await NativePackage.save(new, to: packageURL)
            XCTFail("An otherwise valid destination with unrecognized user files must remain intact")
        } catch {
            XCTAssertEqual(try Data(contentsOf: notes), contents)
        }
    }

    @MainActor
    func testOpeningTheSameRevisionInvalidatesItsOldCandidate() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let base = history.current
        var changed = base.package
        changed.manifest.displayLengthUnit = .inch
        let candidate = try await history.prepare(changed)
        history.open(base)
        XCTAssertThrowsError(try history.commit(candidate))
        XCTAssertEqual(history.current.package.manifest.displayLengthUnit, .mm)
        XCTAssertFalse(history.canUndo)
    }

    func testSharedCurvePairDoesNotSilentlyChooseOneOfTwoLongitudinalEdges() async throws {
        let service = geometry
        let sketch = SketchDraft(entities: [
            SketchEntity(.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi)),
            SketchEntity(.line(Point2(-5, 0), Point2(5, 0)))
        ])
        let solids = try await service.extrude(sketch, frame: SketchFrame(.xy), distance: 8)
        let solid = try XCTUnwrap(solids.first?.solid)
        let scene = try await service.scene(for: solid)
        let longitudinal = scene.mesh.edges.filter { edge in
            let endpoints = scene.mesh.edgePoints[edge.points]
            return endpoints.contains { $0.z < 1e-5 } && endpoints.contains { $0.z > 7.99 }
        }
        XCTAssertEqual(longitudinal.count, 2)
        // The version 1 format uses the incident entity set for a generated vertex edge.
        // These two edges have the same set, so neither is offered as a persistent pick.
        XCTAssertTrue(longitudinal.allSatisfy { scene.mesh.edgeReferences[$0.key] == nil })
    }

    func testAVisibleForegroundFaceOccludesAnotherTargetBody() async throws {
        let service = geometry
        var square = SketchDraft()
        try square.rectangle(.zero, Point2(20, 20))
        func body(at z: Double) async throws -> EvaluatedBody {
            let frame = SketchFrame(origin: SIMD3(0, 0, z), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let models = try await service.extrude(square, frame: frame, distance: 5)
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()),
                                 scene: try await service.scene(for: XCTUnwrap(models.first?.solid)))
        }
        let back = try await body(at: 0)
        let front = try await body(at: 10)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: .zero, maximum: SIMD3(20, 20, 15))
        let point = SIMD2<Float>(120, 120), size = CGSize(width: 240, height: 240)
        XCTAssertNil(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front],
                                       kind: .face, target: back.version))
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front],
                                         kind: .face, target: nil)?.version, front.version)
    }

    @MainActor
    func testOpenProfileSaveAndStrictPackageRejection() async throws {
        let part = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let line = SketchDraft(entities: [SketchEntity(.line(.zero, Point2(5, 0)))])
        let feature = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: line)), inputs: [.datum(.xy)])
        try await append(feature, to: part)
        let file = try folder().appendingPathComponent("Open Sketch.maccad")
        try await NativePackage.save(part.current.package, to: file)
        let replay = try await NativePackage.open(file)
        XCTAssertEqual(replay.manifest.features, [feature])
        let manifest = file.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifest)
        let duplicateKey = Data("{\"revision\":0,".utf8) + Data(data.dropFirst())
        try duplicateKey.write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("Expected duplicate key rejection")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Duplicate")) }
    }

    @MainActor
    private func append(_ feature: Feature, to history: PartHistory) async throws {
        var package = history.current.package
        package.manifest.features.append(feature)
        let candidate = try await history.prepare(package, editing: feature.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
    }

    private func edge(in body: EvaluatedBody, matching predicate: ([SIMD3<Float>]) -> Bool) throws -> String {
        let mesh = body.scene.mesh
        for edge in mesh.edges where predicate(Array(mesh.edgePoints[edge.points])) {
            if let key = mesh.edgeReferences[edge.key] { return key }
        }
        throw SketchError.invalid("Test edge has no unique provenance.")
    }
}
