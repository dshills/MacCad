import MacCadCore
import MacCadSketch

/// MOD-131. The reconstruction is in assembly space. Store editable station
/// coordinates in the active component's frame so its placement is applied once.
enum PhotoWire {
    @MainActor static func create(_ points: [SIMD3<Double>], closed: Bool, in doc: SceneDocument,
                                  revision: UInt64, preview: Bool) async throws -> CADID {
        let local = doc.part.package.manifest.componentPlacement(doc.activeComponentID).rigidPose.inverse
        let sketch = SpatialSketch(points.map { .init(local.point($0)) }, smooth: false, closed: closed)
        _ = try sketch.solved()
        let edit = SpatialEdit(.path(sketch), name: "Photo landmarks")
        _ = try await edit.apply(doc, revision: revision, preview: preview)
        return edit.id
    }
}
