import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import XCTest

final class LinkedAssemblyTests: XCTestCase {
    @MainActor
    private func apply(_ edit: AssemblyLinkEdit, _ source: PartHistory?, to history: PartHistory) async throws {
        let changed = try await history.current.package.updatingAssembly(edit, source: source?.current, using: geometry)
        let candidate = try await history.prepare(changed)
        XCTAssertTrue(candidate.result.rebuildIssues.isEmpty)
        try history.commit(candidate)
    }

    @MainActor func testTwoOccurrencesSurviveRefreshSaveOfflineReopenAndDetach() async throws {
        let (stock, _, extrusion) = try await makeStockHistory(thickness: 8)
        let history = makeHistory()
        for i in 0..<2 {
            try await apply(.insert(name: "Station \(i+1)", placement: .init(translation: SIMD3(Double(i)*100,0,0))), stock, to: history)
        }
        let old = history.current
        let links = old.package.manifest.linkedAssemblies
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(old.package.manifest.payloads.count, 1)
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
        let package = try await NativePackage.open(file)
        let reopened = try await makeHistory().prepareOpen(package)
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
        let link = try XCTUnwrap(module.current.package.manifest.linkedAssemblies.first)
        let ids = module.current.active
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
