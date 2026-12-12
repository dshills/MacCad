import MacCadSketch
import XCTest
@testable import MacCadCore

final class ProfileCutOverlapTests: XCTestCase {
    func testCombinedCutterVolumesDoNotDoubleCountAndFaceContactDoesNotQualify() async throws {
        let service = geometry
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let seed = try await service.box(width: 6, depth: 4, height: 4)
        let first = try await service.transform(seed, by: .init(translation: SIMD3(1, 2, 3)))
        let second = try await service.transform(seed, by: .init(translation: SIMD3(3, 2, 3)))
        let touching = try await service.transform(stock, by: .init(translation: SIMD3(9, 0, 0)))
        let intersecting = try await service.transform(stock, by: .init(translation: SIMD3(4, 0, 0)))
        let separate = try await service.transform(stock, by: .init(translation: SIMD3(14, 0, 0)))
        let cutters = [first, second, first]

        let volume = try await service.profileCutOverlapVolume(of: stock, with: cutters)
        XCTAssertEqual(volume, 8 * 4 * 4, accuracy: 1e-8)
        let touchingVolume = try await service.profileCutOverlapVolume(of: touching, with: cutters)
        XCTAssertEqual(touchingVolume, 0)
        let proved = try await service.intersectedProfileCutTargetIndices([touching, intersecting, stock, separate],
                                                                        tools: cutters, pattern: nil, frame: SketchFrame(.xy))
        XCTAssertEqual(proved, [1, 2])
        let before = try await service.properties(of: stock)
        XCTAssertEqual(before.volume, 1_000, accuracy: 1e-8)
    }

    func testThroughAllProofAllowsTransientCutterOutsideFinishedModelEnvelope() async throws {
        let service = geometry
        let stock = try await service.box(width: 12, depth: 12, height: 10)
        let farStock = try await service.transform(stock, by: .init(translation: SIMD3(0, 0, -99_500)))
        let frame = SketchFrame(.xy)
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: Point2(6, 6), radius: 2))])
        let cutters = try await service.extrude(profile, frame: frame, start: -160_000, distance: 320_000,
                                                mode: .cut, extent: .throughAll).map(\.solid)
        let proved = try await service.intersectedProfileCutTargetIndices([stock, farStock], tools: cutters, pattern: nil, frame: frame)
        XCTAssertEqual(proved, [0, 1])
        let volume = try await service.profileCutOverlapVolume(of: farStock, with: cutters)
        XCTAssertEqual(volume, 40 * .pi, accuracy: 1e-6)
    }

    func testProofUsesRectangularAndCircularCutPlacements() async throws {
        let service = geometry
        let frame = SketchFrame(.xy)
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let block = try await service.box(width: 6, depth: 4, height: 4)
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 3, rowSpacing: 0))
        let tiled = try await service.profileCutOverlapVolume(of: stock, with: [block], pattern: grid, frame: frame)
        XCTAssertEqual(tiled, 9 * 4 * 4, accuracy: 1e-8)

        let plate = try await service.transform(stock, by: .init(translation: SIMD3(-5, -5, 0)))
        let bore = SketchDraft(entities: [SketchEntity(.circle(center: Point2(3, 0), radius: 1))])
        let tool = try await service.extrude(bore, frame: frame, start: 0, distance: 4, mode: .cut, extent: .distance).map(\.solid)
        let sweep = try CutPattern.circular(.init(count: 2, center: .zero, sweep: .pi))
        let opposed = try await service.profileCutOverlapVolume(of: plate, with: tool, pattern: sweep, frame: frame)
        XCTAssertEqual(opposed, 8 * .pi, accuracy: 1e-7)

        let central = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 2))])
        let centralTool = try await service.extrude(central, frame: frame, start: 0, distance: 4,
                                                    mode: .cut, extent: .distance).map(\.solid)
        let fullTurn = try CutPattern.circular(.init(count: 8, center: .zero, sweep: 2 * .pi))
        let coincident = try await service.profileCutOverlapVolume(of: plate, with: centralTool, pattern: fullTurn, frame: frame)
        XCTAssertEqual(coincident, 16 * .pi, accuracy: 1e-7)
    }
}
