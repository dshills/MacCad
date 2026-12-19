import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import XCTest
@testable import MacCad

final class ContextReferenceTests: XCTestCase {
    @MainActor func testBoundaryAnchorSurvivesOfflineReopenAndKeepsSketchIdentitiesWhenOccurrenceMoves() async throws {
        let (base, body, _) = try await makeStockHistory(thickness: 5)
        let (source, _, _) = try await makeStockHistory(thickness: 8)
        let mesh = body.scene.mesh
        var top: UInt32?
        for ordinal in mesh.planarFaceKeys {
            let plane = try await geometry.plane(ofFace: XCTUnwrap(mesh.faceReferences[ordinal]), on: body.scene.solid)
            if plane.normal.z > 0.99 { top = ordinal; break }
        }
        let face = try XCTUnwrap(top), occurrence = CADID()
        let projection = ContextReference.project(plane: .xy, face: face, edge: nil, offset: 12)
        let original = try await projection.anchoredFeature(using: body, parent: base.current, occurrence: occurrence,
                                                            in: source.current, geometry: geometry, updating: nil)
        try await edit(source, editing: original.id) { $0.manifest.features.append(original) }
        let file = try temporaryFolder().appendingPathComponent("Plate.maccad")
        try await NativePackage.save(source.current.package, to: file)
        let stored = try await NativePackage.open(file)
        let offline = try await makeHistory().prepareOpen(stored)
        let saved = try XCTUnwrap(offline.package.manifest.features.first { $0.id == original.id })
        XCTAssertEqual(saved.contextAnchor, original.contextAnchor)
        XCTAssertEqual(saved.contextAnchor?.parent, base.current.package.manifest.documentId)
        XCTAssertTrue(offline.package.manifest.upstreamDocuments.isEmpty)
        let moved = EvaluatedBody(version: body.version, scene: try await geometry.translatedScene(
            of: body.scene, by: SIMD3(6, 3, 0)), rgba: body.rgba)
        let refreshed = try await projection.anchoredFeature(using: moved, parent: base.current, occurrence: occurrence,
                                                             in: offline, geometry: geometry, updating: saved)
        XCTAssertEqual(refreshed.id, saved.id)
        XCTAssertEqual(refreshed.contextAnchor?.entities, saved.contextAnchor?.entities)
        guard case .sketch(let old) = saved.parameters, case .sketch(let updated) = refreshed.parameters else {
            return XCTFail("Expected a projected sketch.")
        }
        XCTAssertEqual(old.entities.map(\.id), updated.entities.map(\.id))
        XCTAssertNotEqual(old.entities.map(\.curve), updated.entities.map(\.curve))
        XCTAssertEqual(updated.planeOffset, 12)
    }
}
