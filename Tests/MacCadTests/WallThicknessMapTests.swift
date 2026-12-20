import Foundation
@testable import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class WallThicknessMapTests: XCTestCase {
    @MainActor func testBlindPocketFloorTrimAndUnwrappedBore() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(32, 20), thickness: 10, geometry: service)
        let top = try await stock.topFace(at: 10, geometry: service)
        let frame = SketchFrame(origin: SIMD3(0, 0, 10), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let cut = try HoleParameters(frame: frame, center: Point2(10, 10), diameter: 8, depth: .blind(7))
        try await add(.hole(cut), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let body = try firstBody(in: history)
        let bottom = try await body.planarFace(containing: SIMD3(10, 10, 0), geometry: service)
        let grid = try await service.wallGrid(of: body.scene.solid, faceKey: bottom.key, resolution: 32)
        XCTAssertEqual(grid.cells.count, 640)
        XCTAssertEqual(grid.cells.filter { ($0.thickness ?? 10) < 4 }.count, 52)
        for cell in grid.cells {
            let p = cell.point
            let expected = hypot(p.x - 10, p.y - 10) < 4 ? 3.0 : 10.0
            XCTAssertEqual(try XCTUnwrap(cell.thickness), expected, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(cell.exit).z, expected, accuracy: 1e-6)
        }
        let rim = try await body.topFace(at: 10, geometry: service)
        let trimmed = try await service.wallGrid(of: body.scene.solid, faceKey: rim.key, resolution: 32)
        XCTAssertEqual(trimmed.cells.filter(\.outside).count, 52)
        XCTAssertTrue(trimmed.cells.filter(\.outside).allSatisfy { $0.thickness == nil && $0.exit == nil })
        let map = try WallMap(trimmed, limit: 10)
        XCTAssertEqual(map.measured, 588)
        XCTAssertEqual(map.outside, 52)
        XCTAssertEqual(map.thin + map.unresolved, 0)
        XCTAssertThrowsError(try WallMap(trimmed, limit: .nan))
        let ordinal = try XCTUnwrap(body.scene.mesh.cylindricalFaceKeys.first)
        let bore = try await service.wallGrid(of: body.scene.solid, faceKey: "", meshOrdinal: ordinal, resolution: 24)
        XCTAssertTrue(bore.cylindrical)
        XCTAssertEqual(bore.width, 8 * .pi, accuracy: 1e-6)
        XCTAssertEqual(bore.height, 7, accuracy: 1e-6)
        for i in stride(from: 0, to: bore.cells.count, by: 11) {
            let sample = bore.cells[i]
            let pick = try await service.wallThickness(of: body.scene.solid, faceKey: "", meshOrdinal: ordinal, at: sample.point)
            XCTAssertEqual(try XCTUnwrap(sample.thickness), pick.distance, accuracy: 1e-6)
        }
    }
}
