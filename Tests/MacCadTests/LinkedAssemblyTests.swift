import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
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

extension LinkedAssemblyTests {
    @MainActor func testRepairRanksSourceLocalGeometryPreservesMappedIdentitiesAndUndo() async throws {
        let stock = makeHistory(), alternate = makeHistory(), machine = makeHistory()
        try await stock.reopen(NativePackage.open(copyExample("16 Spindle Cartridge")))
        try await apply(.insert(name: "Replacement", placement: .identity), stock, to: alternate)
        let pose = ComponentPlacement(translation: SIMD3(42, 16, 9), rotation: SIMD3(0, 0, .pi / 2))
        try await apply(.insert(name: "Cartridge", placement: pose), stock, to: machine)
        let before = machine.current, link = try XCTUnwrap(before.package.manifest.linkedAssemblies.first)
        let review = try InterfaceRepair(parent: before, featureID: link.id, source: alternate.current)
        XCTAssertEqual(review.slots.count, 2)
        XCTAssertTrue(review.preserved.isEmpty)
        var mapping = [CADID: CADID]()
        for slot in review.slots {
            let ranked = review.ranked(for: slot)
            XCTAssertLessThan(ranked[0].score, ranked[1].score)
            XCTAssertEqual(ranked[0].distance, 0, accuracy: 1e-5)
            XCTAssertEqual(ranked[0].volumeChange, 0, accuracy: 1e-8)
            mapping[slot.id] = ranked[0].id
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_REPAIR_SCREENSHOT"] {
            let panel = InterfaceRepairSheet(review: review) { _, _ in }
            let view = NSHostingView(rootView: panel)
            let window = hostView(view, size: view.fittingSize, styleMask: [.borderless], hidden: true)
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(400))
            try view.capturePNGData().write(to: URL(fileURLWithPath: path))
        }
        let duplicate = Dictionary(uniqueKeysWithValues: review.slots.map { ($0.id, review.candidates[0].id) })
        XCTAssertThrowsError(try review.validate(duplicate))
        do {
            try await apply(.replace(feature: link.id, sourceByLocal: duplicate), alternate, to: machine)
            XCTFail("Reused a source solid for two local bodies")
        } catch { XCTAssertTrue(error.localizedDescription.contains("distinct replacement")) }
        XCTAssertEqual(machine.current.package.manifest, before.package.manifest)
        try review.validate(mapping)
        try await apply(.replace(feature: link.id, sourceByLocal: mapping), alternate, to: machine)
        XCTAssertEqual(machine.current.active, before.active)
        let after = try InterfaceRepair(parent: machine.current, featureID: link.id, source: alternate.current)
        XCTAssertEqual(after.preserved, mapping)
        let swapped = [after.slots[0].id: after.slots[1].prior, after.slots[1].id: after.slots[0].prior]
        XCTAssertThrowsError(try after.validate(swapped))
        machine.undo()
        XCTAssertEqual(machine.current.package.manifest.linkedAssemblies, [link])
    }
}

extension LinkedAssemblyTests {
    @MainActor func testLostBodyNeedsMappingAndSurvivingSourceCannotBeRedirected() async throws {
        let (source, _, original) = try await makeStockHistory(thickness: 4)
        _ = try await makeStock(in: source, origin: .init(70, 0), thickness: 9)
        let parent = makeHistory()
        try await apply(.insert(name: "Bracket", placement: .identity), source, to: parent)
        let before = parent.current, link = try XCTUnwrap(before.package.manifest.linkedAssemblies.first)
        try await edit(source, deletingOrSuppressing: original.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == original.id })
            package.manifest.features[index].enabled = false
        }
        _ = try await makeStock(in: source, thickness: 4.5)
        do {
            try await apply(.refresh(feature: link.id), source, to: parent)
            XCTFail("Refresh silently reassigned a lost solid")
        } catch { XCTAssertTrue(error.localizedDescription.contains("lost a solid")) }
        let review = try InterfaceRepair(parent: before, featureID: link.id, source: source.current)
        XCTAssertEqual(review.preserved.count, 1)
        let lost = try XCTUnwrap(review.slots.first { !$0.preserved })
        let ranked = review.ranked(for: lost)
        var mapping = review.preserved
        mapping[lost.id] = ranked[0].id
        try review.validate(mapping)
        try await apply(.replace(feature: link.id, sourceByLocal: mapping), source, to: parent)
        XCTAssertEqual(parent.current.active, before.active)
        XCTAssertEqual(try XCTUnwrap(parent.current.versions[BodyVersion(lost.id, link.id)]).scene.properties.volume,
                       60 * 40 * 4.5, accuracy: 1e-5)
    }
}

extension LinkedAssemblyTests {
    @MainActor func testRepairMapsDirectHoleSupportByConfirmedReplacementFace() async throws {
        let (original, _, _) = try await makeStockHistory(thickness: 4)
        let (new, body, _) = try await makeStockHistory(thickness: 7)
        let parent = makeHistory()
        try await apply(.insert(name: "Block", placement: .identity), original, to: parent)
        let imported = try firstBody(in: parent)
        let drill = try await addHole(on: imported, at: SIMD3(12, 12, 4), diameter: 6, in: parent)
        let link = try XCTUnwrap(parent.current.package.manifest.linkedAssemblies.first)
        let review = try InterfaceRepair(parent: parent.current, featureID: link.id, source: new.current)
        let support = try XCTUnwrap(review.supports.first)
        XCTAssertEqual(support.owner, drill.id)
        let plane = try XCTUnwrap(review.planes(on: body.id).first { $0.normal.z > 0.99 })
        let proposed = try await parent.current.package.updatingAssembly(.replace(feature: link.id, sourceByLocal: [imported.id: body.id]),
                                                                       source: new.current, using: geometry)
        let source = try XCTUnwrap(review.sourceBodies[body.id])
        let repaired = try await InterfaceRepair.repairingFaces([.init(support: support, source: source, ordinal: plane.id)],
                                                              on: link.id, in: proposed, using: geometry)
        let result = try await parent.prepare(repaired)
        XCTAssertTrue(result.result.rebuildIssues.isEmpty)
        XCTAssertEqual(try firstBody(in: result.result).scene.properties.volume, (60 * 40 - .pi * 9) * 7, accuracy: 1e-3)
        do {
            _ = try await InterfaceRepair.repairingFaces([.init(support: support, source: source, ordinal: .max)],
                                                        on: link.id, in: proposed, using: geometry)
            XCTFail("Accepted nonexistent replacement face")
        } catch { XCTAssertTrue(error.localizedDescription.contains("planar support")) }
    }
}
