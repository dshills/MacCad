import Foundation
import MacCadPersistence
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class SavedCameraViewsTests: XCTestCase {
    func testSavedSurfaceInspectionPreservesLightingAndDefaultsToOffForOlderViews() throws {
        let view = try SavedCameraView.Studio(lightRig: .rim, finish: .metallic, backdrop: .midnight,
                                              lightRotation: 75, exposure: 0.5, reflections: 90, showsModelEdges: true,
                                              showsGroundShadow: true, showsAmbientOcclusion: true, transparentPNG: false,
                                              rayTracing: true, zebraStripes: true, zebraAngle: -45, zebraCount: 24)
        let data = try JSONEncoder().encode(view)
        XCTAssertEqual(try JSONDecoder().decode(SavedCameraView.Studio.self, from: data), view)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func decode(_ json: [String: Any]) throws -> SavedCameraView.Studio {
            try JSONDecoder().decode(SavedCameraView.Studio.self, from: JSONSerialization.data(withJSONObject: json))
        }
        for (key, value) in [("zebraCount", 3), ("zebraCount", 65), ("zebraAngle", -181), ("zebraAngle", 181),
                             ("draftAngle", 0), ("draftAngle", 31)] {
            var invalid = fields
            invalid[key] = value
            XCTAssertThrowsError(try decode(invalid))
        }
        fields["draftAnalysis"] = true
        XCTAssertThrowsError(try decode(fields))
        fields["zebraStripes"] = false
        fields["draftDirection"] = "-Y"
        fields["draftAngle"] = 0.75
        let draft = try decode(fields)
        XCTAssertTrue(draft.draftAnalysis)
        XCTAssertEqual(draft.draftDirection.vector, SIMD3(0, -1, 0))
        XCTAssertEqual(draft.draftAngle, 0.75)
        fields["draftDirection"] = "Y"
        XCTAssertThrowsError(try decode(fields))
        for key in ["zebraStripes", "zebraAngle", "zebraCount", "draftAnalysis", "draftDirection", "draftAngle"] {
            fields.removeValue(forKey: key)
        }
        let legacy = try decode(fields)
        XCTAssertFalse(legacy.zebraStripes)
        XCTAssertEqual(legacy.zebraAngle, 0)
        XCTAssertEqual(legacy.zebraCount, 16)
        XCTAssertFalse(legacy.draftAnalysis)
        XCTAssertEqual(legacy.draftDirection, .positiveZ)
        XCTAssertEqual(legacy.draftAngle, 3)
        XCTAssertTrue(legacy.rayTracing)
        XCTAssertEqual(legacy.lightRotation, 75)
    }

    @MainActor func testMetadataEditsRetainExactNativeGeometryAndUseOneUndoEach() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let initial = history.current
        let firstPose = try pose(.orthographic)
        let secondPose = try pose(.perspective)
        let added = try history.addSavedCameraView(name: "  Working face ", pose: firstPose)
        XCTAssertEqual(added.name, "Working face")
        XCTAssertEqual(history.current.package.manifest.savedCameraViews, [added])
        XCTAssertEqual(history.current.package.manifest.revision, initial.package.manifest.revision + 1)
        XCTAssertThrowsError(try history.addSavedCameraView(name: "working FACE", pose: secondPose))
        XCTAssertEqual(history.current.package.manifest.revision, initial.package.manifest.revision + 1)
        XCTAssertTrue(try history.renameSavedCameraView(added.id, name: "Detail"))
        XCTAssertFalse(try history.renameSavedCameraView(added.id, name: "Detail"))
        XCTAssertTrue(try history.updateSavedCameraView(added.id, pose: secondPose))
        XCTAssertFalse(try history.updateSavedCameraView(added.id, pose: secondPose))
        let updated = try XCTUnwrap(history.current.package.manifest.savedCameraViews.first)
        XCTAssertEqual(updated.id, added.id)
        XCTAssertEqual(updated.name, "Detail")
        XCTAssertEqual(updated.pose, secondPose)
        XCTAssertTrue(try history.removeSavedCameraView(added.id))
        XCTAssertFalse(try history.removeSavedCameraView(added.id))
        XCTAssertTrue(history.current.package.manifest.savedCameraViews.isEmpty)
        XCTAssertEqual(history.current.package.manifest.revision, initial.package.manifest.revision + 4)

        history.undo()
        XCTAssertEqual(history.current.package.manifest.savedCameraViews, [updated])
        history.undo()
        XCTAssertEqual(history.current.package.manifest.savedCameraViews.first?.pose, firstPose)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.savedCameraViews, [added])
        history.undo()
        XCTAssertTrue(history.current.package.manifest.savedCameraViews.isEmpty)
        history.redo()
        history.redo()
        history.redo()
        XCTAssertEqual(history.current.package.manifest.savedCameraViews, [updated])
        history.redo()
        XCTAssertTrue(history.current.package.manifest.savedCameraViews.isEmpty)

        let final = history.current
        let unchanged = try firstBody(in: final)
        XCTAssertEqual(final.evaluationID, initial.evaluationID)
        XCTAssertEqual(final.active, initial.active)
        XCTAssertEqual(final.states, initial.states)
        XCTAssertEqual(final.package.manifest.features, initial.package.manifest.features)
        XCTAssertEqual(unchanged.version, stock.version)
        XCTAssertEqual(unchanged.scene.mesh.id, stock.scene.mesh.id)
        XCTAssertTrue(unchanged.scene.solid === stock.scene.solid)
    }

    @MainActor func testNativeOpenRestoresProjectViewsAndBodyCopiesKeepTheirOwnViews() async throws {
        let service = geometry
        let (source, stock, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 3, geometry: service)
        let orthographic = try source.addSavedCameraView(name: "Top", pose: pose(.orthographic))
        let perspective = try source.addSavedCameraView(name: "Inspection", pose: pose(.perspective))
        let reopened = try await roundTrip(source)
        XCTAssertEqual(reopened.package.manifest.savedCameraViews, [orthographic, perspective])
        XCTAssertEqual(reopened.package.manifest.documentId, source.current.package.manifest.documentId)
        XCTAssertEqual(reopened.active[stock.id], stock.version)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, stock.scene.properties.volume, accuracy: 1e-8)

        let copied = makeHistory(geometry: service)
        copied.open(reopened)
        let copyID = CADID()
        _ = copied.reidentify(copyID, preserving: nil)
        XCTAssertEqual(copied.current.package.manifest.documentId, copyID)
        XCTAssertEqual(copied.current.package.manifest.savedCameraViews, [orthographic, perspective])

        let destination = makeHistory(geometry: service)
        let existing = try destination.addSavedCameraView(name: "Receiving View", pose: pose(.perspective))
        try destination.commit(await destination.prepareNativeInsertion(reopened, selection: .all))
        XCTAssertEqual(destination.current.package.manifest.savedCameraViews, [existing])
        let captured = try await source.captureLibraryPart(bodyID: stock.id)
        XCTAssertTrue(captured.package.manifest.savedCameraViews.isEmpty)
        XCTAssertEqual(captured.bodies.count, 1)
    }

    func testManifestWireAcceptsLegacyAndRejectsInvalidSavedViews() throws {
        let write = JSONEncoder()
        let read = JSONDecoder()
        let manifest = PartManifest(occt: "7.9.0")
        let legacy = try write.encode(manifest)
        let base = try dictionary(legacy)
        XCTAssertNil(base["savedCameraViews"])
        XCTAssertEqual(try read.decode(PartManifest.self, from: legacy), manifest)

        let view = try SavedCameraView(name: "Inspection", pose: pose(.perspective))
        let entry = try dictionary(write.encode(view))
        var document = base
        document["savedCameraViews"] = [entry]
        XCTAssertEqual(try read.decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: document)).savedCameraViews, [view])
        let another = try dictionary(write.encode(SavedCameraView(name: "inspection", pose: view.pose)))
        var reusedID = entry
        reusedID["name"] = "Unique name"
        var documentID = entry
        documentID["id"] = base["documentId"]
        var unknownKey = entry
        unknownKey["style"] = "studio"
        var invalidPose = try XCTUnwrap(entry["pose"] as? [String: Any])
        invalidPose["center"] = [0, 1]
        var invalidCenter = entry
        invalidCenter["pose"] = invalidPose
        invalidPose["center"] = [0, 0, 0]
        invalidPose["projection"] = "dimetric"
        var unknownProjection = entry
        unknownProjection["pose"] = invalidPose
        let overflow = try (0...SavedCameraView.maximumCount).map { index in
            try dictionary(write.encode(SavedCameraView(name: "View \(index)", pose: view.pose)))
        }
        for invalid: Any in [NSNull(), [entry, another], [entry, reusedID], [documentID], [unknownKey],
                             [invalidCenter], [unknownProjection], overflow] {
            document["savedCameraViews"] = invalid
            XCTAssertThrowsError(try read.decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: document)))
        }
        XCTAssertThrowsError(try SavedCameraView(name: String(repeating: "X", count: 81), pose: view.pose))
        XCTAssertThrowsError(try SavedCameraView(name: " \t\n", pose: view.pose))
        XCTAssertThrowsError(try SavedCameraView.Pose(yaw: .nan, pitch: 0, center: .zero, radius: 1, scale: 1, projection: .orthographic))
        XCTAssertThrowsError(try SavedCameraView.Pose(yaw: 0, pitch: 2, center: .zero, radius: 1, scale: 1, projection: .orthographic))
        XCTAssertThrowsError(try SavedCameraView.Pose(yaw: 0, pitch: 0, center: SIMD3(2e9, 0, 0), radius: 1, scale: 1, projection: .orthographic))
        XCTAssertThrowsError(try SavedCameraView.Pose(yaw: 0, pitch: 0, center: .zero, radius: 0, scale: 1, projection: .orthographic))
        XCTAssertThrowsError(try SavedCameraView.Pose(yaw: 0, pitch: 0, center: .zero, radius: 1, scale: .infinity, projection: .orthographic))
    }

    private func pose(_ projection: SavedCameraView.Pose.Projection) throws -> SavedCameraView.Pose {
        try .init(yaw: projection == .orthographic ? -.pi / 2 : 2.423,
                  pitch: projection == .orthographic ? .pi / 2 : -0.628,
                  center: SIMD3(900_000_123.125, -21.5, 37.75), radius: 28.5, scale: 3.75, projection: projection)
    }

    private func dictionary(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
