import XCTest
@testable import MacCad
@testable import MacCadCore

final class AssemblyBufferTests: XCTestCase {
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
