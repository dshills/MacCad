import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import XCTest
@testable import MacCad

final class LinkedAssemblyTests: XCTestCase {
    @MainActor
    private func apply(_ edit: AssemblyLinkEdit, _ source: PartHistory?, to history: PartHistory) async throws {
        let changed = try await history.current.package.updatingAssembly(edit, source: source?.current, using: geometry)
        let candidate = try await history.prepare(changed)
        XCTAssertTrue(candidate.result.rebuildIssues.isEmpty)
        try history.commit(candidate)
    }

    @MainActor func testContextReturnsRotatedOccurrenceToSourceFrameAndKeepsNeighborsSeparate() async throws {
        let (stock, _, _) = try await makeStockHistory(thickness: 8)
        let history = makeHistory()
        let p = SIMD3<Double>(42, 16, 5)
        try await apply(.insert(name: "Head", placement: .init(translation: p, rotation: SIMD3(0, 0, .pi / 2))), stock, to: history)
        try await apply(.insert(name: "Cover", placement: .init(translation: p + SIMD3(0, 80, 10))), stock, to: history)
        let part = history.current, link = try XCTUnwrap(part.package.manifest.linkedAssemblies.first)
        let inverse = try AssemblyEditingContext.placement(of: link, in: part).inverse
        let local = try await inverse.placed(part.assembledBodies[0], using: geometry)
        let neighbor = try await inverse.placed(part.assembledBodies[1], using: geometry)
        XCTAssertEqual(local.scene.properties.minimum.x, stock.current.bodies[0].scene.properties.minimum.x, accuracy: 1e-6)
        XCTAssertEqual(local.scene.properties.minimum.y, stock.current.bodies[0].scene.properties.minimum.y, accuracy: 1e-6)
        XCTAssertEqual(neighbor.scene.properties.minimum.z - local.scene.properties.minimum.z, 10, accuracy: 1e-6)
        XCTAssertEqual(inverse.point(p + SIMD3(0, 80, 10)).x, 80, accuracy: 1e-6)
        XCTAssertEqual(stock.current.bodies.count, 1)
    }

    @MainActor func testContextProjectsBoundaryAndEdgeThenExtrudesInReverseToTheNeighborWithClearance() async throws {
        let (source, _, _) = try await makeStockHistory(thickness: 4)
        let (_, plate, _) = try await makeStockHistory(origin: Point2(72, 0), thickness: 12)
        let mesh = plate.scene.mesh
        var top: UInt32?
        for ordinal in mesh.planarFaceKeys {
            let key = try XCTUnwrap(mesh.faceReferences[ordinal])
            let plane = try await geometry.plane(ofFace: key, on: plate.scene.solid)
            if abs(plane.normal.z) > 0.999, abs(plane.origin.z - 12) < 0.0001 { top = ordinal; break }
        }
        let face = try XCTUnwrap(top)
        let boundary = ContextReference.project(plane: .xy, face: face, edge: nil, offset: 21)
        let sketch = try await boundary.feature(using: plate, in: source.current, geometry: geometry)
        guard case .sketch(let parameters) = sketch.parameters else { return XCTFail("Expected projected sketch.") }
        XCTAssertEqual(parameters.draft.entities.count, 4)
        XCTAssertEqual(sketch.inputs, [.datum(.xy)])
        let keys = try await geometry.projectionBoundaryEdges(ofFace: XCTUnwrap(mesh.faceReferences[face]), on: plate.scene.solid)
        let edge = ContextReference.project(plane: .xy, face: nil, edge: try XCTUnwrap(keys.first), offset: 21)
        let single = try await edge.feature(using: plate, in: source.current, geometry: geometry)
        guard case .sketch(let one) = single.parameters else { return XCTFail("Expected edge projection.") }
        XCTAssertEqual(one.draft.entities.count, 1)
        try await edit(source, editing: sketch.id) { $0.manifest.features.append(sketch) }
        let extent = ContextReference.extrude(sketch: sketch.id, face: face, clearance: 0.25)
        let extrude = try await extent.feature(using: plate, in: source.current, geometry: geometry)
        try await edit(source, editing: extrude.id) { $0.manifest.features.append(extrude) }
        let created = try bodyFor(extrude.id, in: source.current)
        XCTAssertEqual(created.scene.properties.minimum.z, 12.25, accuracy: 1e-5)
        XCTAssertEqual(created.scene.properties.maximum.z, 21, accuracy: 1e-5)
        XCTAssertEqual(created.scene.properties.volume, 60 * 40 * 8.75, accuracy: 1e-5)
        for invalid in [ContextReference.project(plane: .xz, face: face, edge: nil, offset: 0),
                        .extrude(sketch: sketch.id, face: face, clearance: 9)] {
            do {
                _ = try await invalid.feature(using: plate, in: source.current, geometry: geometry)
                XCTFail("Expected a plane or distance error.")
            } catch is MCPFailure {}
        }
    }

    @MainActor func testTwoOccurrencesSurviveRefreshSaveOfflineReopenAndDetach() async throws {
        let (stock, _, extrusion) = try await makeStockHistory(thickness: 8)
        let history = makeHistory()
        for i in 0..<2 {
            try await apply(.insert(name: "Station \(i+1)", placement: .init(translation: SIMD3(Double(i)*100,0,0))), stock, to: history)
        }
        let old = history.current, links = old.package.manifest.linkedAssemblies
        XCTAssertEqual(links.count, 2); XCTAssertEqual(old.package.manifest.payloads.count, 1)
        XCTAssertTrue(old.bodies[0].scene.solid === old.bodies[1].scene.solid)
        XCTAssertEqual(old.assembledBodies[1].scene.properties.minimum.x - old.assembledBodies[0].scene.properties.minimum.x, 100, accuracy: 1e-6)
        try await edit(stock, editing: extrusion.id) { package in
            let sketch = package.manifest.features[0]
            package.manifest.features[1].parameters = Feature.extrude(sketch.id, distance: 12).parameters
        }
        try await apply(.refresh(feature: nil), stock, to: history)
        XCTAssertEqual(history.current.active, old.active)
        XCTAssertFalse(history.current.bodies[0].scene.solid === old.bodies[0].scene.solid)
        XCTAssertTrue(history.current.bodies[0].scene.solid === history.current.bodies[1].scene.solid)
        XCTAssertEqual(history.current.assembledBodies.map(\.scene.properties.volume).reduce(0,+), 2*60*40*12, accuracy: 0.001)
        XCTAssertEqual(history.current.package.manifest.payloads.count, 1)
        let file = try temporaryFolder().appendingPathComponent("Index.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let package = try await NativePackage.open(file), reopened = try await makeHistory().prepareOpen(package)
        XCTAssertEqual(reopened.package.manifest.linkedAssemblies, history.current.package.manifest.linkedAssemblies)
        XCTAssertTrue(reopened.bodies[0].scene.solid === reopened.bodies[1].scene.solid)
        try await apply(.detach(feature: links[0].id), nil, to: history)
        XCTAssertEqual(history.current.package.manifest.linkedAssemblies.count, 1)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.linkedAssemblies.count, 2)
        history.undo()
        XCTAssertEqual(history.current.bodies.first?.scene.properties.volume ?? 0, 60*40*8, accuracy: 0.001)
    }

    @MainActor func testNestedCycleRejectedAndExplicitReplacementKeepsIdentity() async throws {
        let (a,_,_) = try await makeStockHistory(thickness: 4)
        let (b,_,_) = try await makeStockHistory(thickness: 6)
        let module = makeHistory(), machine = makeHistory()
        try await apply(.insert(name: "Holder", placement: .identity), a, to: module)
        try await apply(.insert(name: "Carriage", placement: .identity), module, to: machine)
        XCTAssertEqual(Set(machine.current.package.manifest.upstreamDocuments), [a.current.package.manifest.documentId, module.current.package.manifest.documentId])
        let link = try XCTUnwrap(module.current.package.manifest.linkedAssemblies.first), ids = module.current.active
        do {
            try await apply(.insert(name: "Recursive", placement: .identity), machine, to: a)
            XCTFail("Accepted a transitive cycle")
        } catch { XCTAssertTrue(error.localizedDescription.contains("cycle")) }
        do {
            try await apply(.refresh(feature: link.id), b, to: module)
            XCTFail("Changed source on refresh")
        } catch { XCTAssertTrue(error.localizedDescription.contains("original source")) }
        try await apply(.replace(feature: link.id), b, to: module)
        XCTAssertEqual(module.current.active, ids)
        XCTAssertEqual(module.current.bodies[0].scene.properties.volume, 60*40*6, accuracy: 0.001)
    }
}
