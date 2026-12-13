import XCTest
import MacCadSketch
import simd
@testable import MacCad
@testable import MacCadCore

final class AssemblyBufferTests: XCTestCase {
    @MainActor func testNavigatorIsolatesVisibleFinishMatchesAndRestoresOriginalFraming() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(80, 20), thickness: 6, geometry: geometry)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 100, rowSpacing: 40)
        _ = try await add(.bodyPattern(.init(plane: .xy, pattern: .rectangular(grid))),
                          inputs: [.target(seed.version)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let ids = document.part.bodies.map(\.id)
        XCTAssertEqual(ids.count, 4)
        document.setBodyAppearance(.turnedSteel, for: [ids[0], ids[1]])
        document.setBodyAppearance(.turnedBrass, for: ids[2])
        document.setBodyVisibility(false, for: [ids[0]])
        let camera = document.camera, revision = document.part.package.manifest.revision
        func matches(_ query: String) -> Set<CADID> {
            NavigatorBodyResults(document, filter: NavigatorFilter(query), activeComponentOnly: false, byAssembly: false).matches
        }
        let steel = matches("STEEL turned")
        XCTAssertEqual(steel, [ids[0], ids[1]])
        XCTAssertEqual(matches("steel hidden"), [ids[0]])
        XCTAssertEqual(document.isolationCandidates(in: steel).ids, [ids[1]])
        XCTAssertFalse(document.canIsolateBodies(matches("steel hidden")))
        document.isolateBodies(steel)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [ids[1]])
        XCTAssertFalse(document.canIsolateBodies(steel))
        document.isolateBodies(matches("brass"))
        XCTAssertEqual(document.visibleGeometry.map(\.id), [ids[2]])
        document.exitBodyIsolation()
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), Set(ids.dropFirst()))
        XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    @MainActor func testTranslatedPatternAndLinkShareBuffersButKeepTheirTopologyAndPresentationPositions() async throws {
        let service = geometry
        let (history, seed, _) = try await makeStockHistory(size: Point2(80, 20), thickness: 6, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 100, rowSpacing: 40)
        _ = try await add(.bodyPattern(.init(plane: .xy, pattern: .rectangular(grid))),
                          inputs: [.target(seed.version)], to: history)
        var budget = ConfigurationMeshBudget(live: history.current)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(200, 10, 0))), inputs: [.target(seed.version)], to: history)
        let linked = try bodyFor(link.id, in: history)
        try budget.retain(history.current)
        XCTAssertEqual(budget.triangles, 0)
        XCTAssertEqual(budget.bytes, linked.scene.mesh.referenceStorageBytes)
        XCTAssertGreaterThan(budget.bytes, 0)

        let bodies = history.current.bodies
        let meshes = bodies.map(\.scene.mesh)
        XCTAssertEqual(Set(meshes.map(\.id)).count, 5)
        XCTAssertEqual(Set(meshes.map(\.bufferID)).count, 1)
        for body in bodies where body.id != seed.id {
            let instance = body.scene.mesh
            XCTAssertFalse(seed.scene.solid === body.scene.solid)
            let fresh = try await service.scene(for: body.scene.solid)
            XCTAssertEqual(instance.origin, fresh.mesh.origin)
            XCTAssertEqual(instance.faceReferences, fresh.mesh.faceReferences)
            XCTAssertEqual(instance.edgeReferences, fresh.mesh.edgeReferences)
            XCTAssertEqual(instance.vertexReferences, fresh.mesh.vertexReferences)
            XCTAssertEqual(body.scene.properties.minimum, fresh.properties.minimum)
            XCTAssertEqual(body.scene.properties.maximum, fresh.properties.maximum)
            instance.vertices.withUnsafeBufferPointer { copy in
                seed.scene.mesh.vertices.withUnsafeBufferPointer { original in
                    XCTAssertEqual(copy.baseAddress, original.baseAddress)
                }
            }
        }
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([linked.scene.mesh])
        try renderer.setMeshes(meshes)
        let view = ViewportRenderer.PresentationView(origin: .zero, right: SIMD3(1, 0, 0), towardViewer: SIMD3(0, 0, 1),
                                                     bounds: CGRect(x: -100, y: -60, width: 440, height: 180),
                                                     depth: -10...10, width: 880, height: 360)
        let frame = try await renderer.capturePresentation(meshes.map { .init(mesh: $0, offset: .zero, color: .one) }, view: view)
        XCTAssertEqual(renderer.meshBuildCount, 1)
        for (body, anchor) in zip(bodies, frame.visibleAnchors) {
            let p = try XCTUnwrap(anchor), bounds = body.scene.properties
            XCTAssertTrue((bounds.minimum.x...bounds.maximum.x).contains(p.x))
            XCTAssertTrue((bounds.minimum.y...bounds.maximum.y).contains(p.y))
        }
        let rotated = try await add(.bodyInstance(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(400, 0, 0))),
                                    inputs: [.target(seed.version)], to: history)
        let turned = try bodyFor(rotated.id, in: history)
        XCTAssertNotEqual(turned.scene.mesh.bufferID, seed.scene.mesh.bufferID)
    }

    @MainActor func testIsolateAndRestoreReusesAssemblyBuffersWithinBudget() async throws {
        let source = fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/09 100-Body STEP Assembly.maccad")
        let document = try await openDocument(at: source, geometry: geometry)
        defer { document.cancelOperations() }
        let meshes = document.visibleGeometry.map(\.scene.mesh)
        XCTAssertEqual(meshes.count, 100)
        let ids = Set(meshes.map(\.id))
        XCTAssertGreaterThan(ids.count, 1)
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(meshes)
        let start = renderer.meshBuildCount
        let isolated = [try XCTUnwrap(meshes.first)]
        try renderer.setMeshes(isolated, isolationBudget: ViewportRenderer.isolationBufferBudget)
        try renderer.setMeshes(meshes)
        XCTAssertEqual(renderer.meshBuildCount, start)
        try renderer.setMeshes(isolated, isolationBudget: 1)
        try renderer.setMeshes(meshes)
        XCTAssertEqual(renderer.meshBuildCount - start, ids.count - 1)
    }
}
