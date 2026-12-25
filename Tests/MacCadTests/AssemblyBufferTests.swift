import XCTest
import MacCadSketch
import simd
@testable import MacCad
@testable import MacCadCore

final class AssemblyBufferTests: XCTestCase {
    func testRotatedPatternsReuseTrianglesAndMovePickingAndReferencesWithExactSolid() async throws {
        let service = geometry
        let solids = try await service.extrude(.circleDraft(Point2(27, -13), radius: 4), frame: SketchFrame(.xy), distance: 19)
        let scene = try await service.scene(for: XCTUnwrap(solids.first).solid), source = scene.mesh
        let axis = simd_normalize(SIMD3<Double>(3, -2, 1)), pivot = SIMD3<Double>(47, 24, -6)
        let spin = simd_quatd(angle: 1.2, axis: axis), offset = SIMD3<Double>(-82, 25, 41)
        typealias Placement = BodyPatternParameters.Placement
        let placements: [Placement] = [
            .init(provenanceKey: "cardinal", label: "Cardinal",
                  motion: .rigid(.init(rotation: SIMD3(0, .pi / 2, 0), translation: offset))),
            .init(provenanceKey: "tilted", label: "Tilted",
                  motion: .rotate(origin: pivot, normal: axis, angle: 1.2)),
            .init(provenanceKey: "path", label: "Path", motion: .oriented(rotation: spin, translation: offset))
        ]
        let instances = try await service.patternScenes(of: scene, placements: placements)
        XCTAssertEqual(instances.count, 3)
        for (index, item) in instances.enumerated() {
            let mesh = item.scene.mesh, fresh = try await service.scene(for: item.scene.solid)
            XCTAssertNotEqual(mesh.bufferID, source.bufferID)
            XCTAssertEqual(mesh.faceReferences, fresh.mesh.faceReferences)
            XCTAssertEqual(mesh.edgeReferences, fresh.mesh.edgeReferences)
            XCTAssertEqual(mesh.vertexReferences, fresh.mesh.vertexReferences)
            XCTAssertEqual(item.scene.properties.minimum, fresh.properties.minimum)
            XCTAssertEqual(item.scene.properties.maximum, fresh.properties.maximum)
            source.indices.withUnsafeBufferPointer { original in
                mesh.indices.withUnsafeBufferPointer { copy in XCTAssertEqual(copy.baseAddress, original.baseAddress) }
            }
            let rotation = index == 0 ? simd_quatd(angle: .pi / 2, axis: SIMD3(0, 1, 0)) : spin
            let translation = index == 1 ? pivot - rotation.act(pivot) : offset
            for (before, after) in zip(source.vertices, mesh.vertices) {
                let expected = rotation.act(source.worldPoint(before.position)) + translation
                XCTAssertLessThan(simd_distance(mesh.worldPoint(after.position), expected), 1e-9)
                XCTAssertLessThan(simd_distance(SIMD3<Double>(after.normal), rotation.act(SIMD3<Double>(before.normal))), 1e-6)
            }
            for (point, placed) in zip(source.edgePoints, mesh.edgePoints) {
                XCTAssertLessThan(simd_distance(placed, rotation.act(point)), 1e-9)
            }
            XCTAssertFalse(mesh.circularEdges.isEmpty)
            for circle in mesh.circularEdges {
                let reference = try XCTUnwrap(fresh.mesh.circularEdges.first { $0.key == circle.key })
                XCTAssertEqual(circle.radius, reference.radius, accuracy: 1e-9)
                XCTAssertLessThan(simd_distance(mesh.worldPoint(circle.center), fresh.mesh.worldPoint(reference.center)), 1e-9)
                XCTAssertLessThan(simd_distance(circle.normal, reference.normal), 1e-9)
            }
            for (point, expected) in zip(mesh.corners, fresh.mesh.corners) {
                XCTAssertLessThan(simd_distance(mesh.worldPoint(point), fresh.mesh.worldPoint(expected)), 1e-9)
            }
            let top = try XCTUnwrap(mesh.vertices.max { $0.position.x < $1.position.x })
            let plane = SIMD4<Double>(1, 0, 0, -top.position.x + 1e-8)
            XCTAssertTrue(mesh.pickIndex.bounds.intersects([plane]))
        }
    }

    @MainActor func testPickingBuildsTheIndexOnlyForBodiesUnderTheCursor() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(20, 20), thickness: 6)
        let other = try await makeStockHistory(size: Point2(20, 20), origin: Point2(200, 0), thickness: 6).stock
        let near = seed.scene.mesh, far = other.scene.mesh
        XCTAssertEqual(history.current.bodies.count, 1)
        XCTAssertFalse(near.hasPickIndex); XCTAssertFalse(far.hasPickIndex)
        let size = CGSize(width: 640, height: 480)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: seed.scene.properties.minimum, maximum: seed.scene.properties.maximum)
        guard case .solid(let hit)? = ViewportPick.findSelection(point: SIMD2(320, 240), size: size, camera: camera,
                                                                 bodies: [seed, other], kind: .face) else {
            return XCTFail("Expected the centered body.")
        }
        XCTAssertEqual(hit.version.bodyId, seed.id)
        XCTAssertTrue(near.hasPickIndex); XCTAssertFalse(far.hasPickIndex)
        for axis in 0..<3 {
            let points = far.vertices.map { $0.position[axis] }
            let low = try XCTUnwrap(points.min()), high = try XCTUnwrap(points.max())
            for (sign, limit) in [(1.0, high), (-1.0, -low)] {
                var plane = SIMD4<Double>(0, 0, 0, -limit + 1e-6)
                plane[axis] = sign
                XCTAssertTrue(far.pickBounds.intersects([plane]))
                plane.w = -limit - 1e-3
                XCTAssertFalse(far.pickBounds.intersects([plane]))
            }
        }
        XCTAssertFalse(far.hasPickIndex)
    }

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
            document.navigatorBodies(filter: NavigatorFilter(query), activeComponentOnly: false, byAssembly: false).matches
        }
        let steel = matches("STEEL turned")
        XCTAssertEqual(steel, [ids[0], ids[1]]); XCTAssertEqual(matches("steel hidden"), [ids[0]])
        XCTAssertEqual(document.isolationCandidates(in: steel).ids, [ids[1]])
        XCTAssertFalse(document.canIsolateBodies(matches("steel hidden")))
        document.isolateBodies(steel)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [ids[1]]); XCTAssertFalse(document.canIsolateBodies(steel))
        document.isolateBodies(matches("brass"))
        XCTAssertEqual(document.visibleGeometry.map(\.id), [ids[2]])
        document.exitBodyIsolation()
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), Set(ids.dropFirst()))
        XCTAssertEqual(document.part.package.manifest.revision, revision)

        // Cached searches must follow metadata-only changes and undo.
        XCTAssertEqual(matches("STEEL turned"),steel)
        document.setBodyAppearance(.turnedBrass, for: ids[1])
        XCTAssertEqual(matches("STEEL turned"),[ids[0]])
        document.undo()
        XCTAssertEqual(matches("STEEL turned"),steel)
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
        XCTAssertEqual(budget.triangles, 0); XCTAssertEqual(budget.bytes, linked.scene.mesh.referenceStorageBytes)
        XCTAssertGreaterThan(budget.bytes, 0)

        let bodies = history.current.bodies, meshes = bodies.map(\.scene.mesh)
        XCTAssertEqual(Set(meshes.map(\.id)).count, 5); XCTAssertEqual(Set(meshes.map(\.bufferID)).count, 1)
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
        let parts = meshes.map { ViewportRenderer.PresentationBody(mesh: $0, offset: .zero, color: .one) }
        let frame = try await renderer.capturePresentation(parts, view: view), exporter = try ViewportRenderer()
        let exported = try await exporter.capturePresentation(parts, view: view)
        XCTAssertEqual(exporter.meshBuildCount, 0); XCTAssertEqual(frame.visibleAnchors, exported.visibleAnchors)
        XCTAssertTrue(try XCTUnwrap(frame.image.dataProvider?.data) as Data == XCTUnwrap(exported.image.dataProvider?.data) as Data)
        // Once both owners drop their caches, no global reference should pin the upload.
        try renderer.setMeshes([])
        try exporter.setMeshes([])
        try exporter.setMeshes(meshes)
        XCTAssertEqual(exporter.meshBuildCount, 1); XCTAssertEqual(renderer.meshBuildCount, 1)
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
        let start = renderer.meshBuildCount, isolated = [try XCTUnwrap(meshes.first)]
        try renderer.setMeshes(isolated, isolationBudget: ViewportRenderer.isolationBufferBudget)
        try renderer.setMeshes(meshes)
        XCTAssertEqual(renderer.meshBuildCount, start)
        try renderer.setMeshes(isolated, isolationBudget: 1)
        try renderer.setMeshes(meshes)
        XCTAssertEqual(renderer.meshBuildCount - start, ids.count - 1)
    }
}
