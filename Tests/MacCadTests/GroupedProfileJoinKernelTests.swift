import MacCadSketch
import XCTest
@testable import MacCadCore

final class GroupedProfileJoinKernelTests: XCTestCase {
    func testSignedProfileBridgesTwoStocksAndPreservesTheirDistinctFaceKeys() async throws {
        let frame = SketchFrame(.xy)
        let first = try await prism(x: 0...4, y: 0...4, start: 0, depth: 4)
        let second = try await prism(x: 8...12, y: 0...4, start: 0, depth: 4)
        let bridge = try await prism(x: 3...9, y: 1...3, start: 3, depth: -2)
        let joined = try await geometry.joinProfile(stocks: [first.solid, second.solid], tools: [bridge.solid])
        let properties = try await geometry.properties(of: joined.solid)
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(properties.volume, 144, accuracy: 1e-8)
        XCTAssertEqual(joined.addedVolume, 16, accuracy: 1e-8)

        let reversed = try await geometry.joinProfile(stocks: [second.solid, first.solid], tools: [bridge.solid])
        let reversedProperties = try await geometry.properties(of: reversed.solid)
        XCTAssertEqual(reversedProperties.volume, 144, accuracy: 1e-8)
        for (source, z) in [(first, 4.0), (second, 4.0), (bridge, 1.0)] {
            let key = try XCTUnwrap(source.sweepCaps?.end)
            let face = try await geometry.planarFaceCentroid(of: key, on: joined.solid)
            XCTAssertEqual(face.centroid.z, z, accuracy: 1e-8)
        }

        let touching = try await prism(x: 4...8, y: 1...3, start: 1, depth: 2)
        let capture = try await geometry.intersectedProfileCutTargetIndices([first.solid, second.solid], tools: [touching.solid],
                                                                            pattern: nil, frame: frame)
        XCTAssertTrue(capture.isEmpty)
        let faceJoined = try await geometry.joinProfile(stocks: [first.solid, second.solid], tools: [touching.solid])
        XCTAssertEqual(faceJoined.addedVolume, 16, accuracy: 1e-8)
    }

    func testOverlappingStockBaselineAndAtomicNativeFailures() async throws {
        let first = try await prism(x: 0...4, y: 0...4, start: 0, depth: 4)
        let overlapping = try await prism(x: 2...6, y: 0...4, start: 0, depth: 4)
        let contained = try await prism(x: 3...4, y: 1...3, start: 1, depth: 2)
        do {
            _ = try await geometry.joinProfile(stocks: [first.solid, overlapping.solid], tools: [contained.solid])
            XCTFail("A tool contained in the stock union cannot add material.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
        }
        let extensionTool = try await prism(x: 5...7, y: 1...3, start: 1, depth: 2)
        let extensionJoin = try await geometry.joinProfile(stocks: [first.solid, overlapping.solid], tools: [extensionTool.solid])
        let extensionVolume = try await geometry.properties(of: extensionJoin.solid).volume
        XCTAssertEqual(extensionJoin.addedVolume, 4, accuracy: 1e-8)
        XCTAssertEqual(extensionVolume, 100, accuracy: 1e-8)

        let separate = try await prism(x: 8...12, y: 0...4, start: 0, depth: 4)
        let short = try await prism(x: 3...6, y: 1...3, start: 1, depth: 2)
        do {
            _ = try await geometry.joinProfile(stocks: [first.solid, separate.solid], tools: [short.solid])
            XCTFail("A disconnected stock prevents the entire Join.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
        }
        let unchanged = try await geometry.properties(of: first.solid)
        XCTAssertEqual(unchanged.volume, 64, accuracy: 1e-8)
    }

    func testPlacedSweepCopiesAndIndirectStockEngagement() async throws {
        let frame = SketchFrame(.xy)
        let first = try await prism(x: 0...4, y: 0...4, start: 0, depth: 4)
        let second = try await prism(x: 8...12, y: 0...4, start: 0, depth: 4)
        let seed = try await prism(x: 3...7, y: 1...3, start: 1, depth: 2)
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 2, rowSpacing: 0))
        let rectangular = try await geometry.joinProfile(stocks: [first.solid, second.solid], tools: [seed.solid],
                                                          pattern: grid, frame: frame)
        XCTAssertEqual(rectangular.addedVolume, 16, accuracy: 1e-8)

        let touching = try await prism(x: 4...8, y: 0...4, start: 0, depth: 4)
        let external = try await prism(x: 6...9, y: 1...3, start: 1, depth: 2)
        let indirect = try await geometry.joinProfile(stocks: [first.solid, touching.solid], tools: [external.solid])
        XCTAssertEqual(indirect.addedVolume, 4, accuracy: 1e-8)
        let circle = try CutPattern.circular(.init(count: 2, center: Point2(4, 2), sweep: .pi))
        let circular = try await geometry.joinProfile(stocks: [first.solid, touching.solid], tools: [external.solid],
                                                       pattern: circle, frame: frame)
        XCTAssertEqual(circular.addedVolume, 8, accuracy: 1e-8)
    }

    func testDuplicatedSourceFaceKeysDoNotSelectAnArbitraryStock() async throws {
        let first = try await prism(x: 0...4, y: 0...4, start: 0, depth: 4)
        let duplicate = try await geometry.transform(first.solid, by: .init(translation: SIMD3(8, 0, 0)))
        let bridge = try await prism(x: 3...9, y: 1...3, start: 1, depth: 2)
        let joined = try await geometry.joinProfile(stocks: [first.solid, duplicate], tools: [bridge.solid])
        let duplicateKey = try XCTUnwrap(first.sweepCaps?.end)
        do {
            _ = try await geometry.planarFaceCentroid(of: duplicateKey, on: joined.solid)
            XCTFail("A source face name shared by both stocks cannot select an arbitrary face.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
        }
    }

    private func prism(x: ClosedRange<Double>, y: ClosedRange<Double>, start: Double,
                       depth: Double) async throws -> GeometryService.ExtrudedBody {
        let corners = [Point2(x.lowerBound, y.lowerBound), Point2(x.upperBound, y.lowerBound),
                       Point2(x.upperBound, y.upperBound), Point2(x.lowerBound, y.upperBound)]
        let profile = SketchDraft(entities: zip(corners, Array(corners.dropFirst()) + [corners[0]]).map {
            SketchEntity(.line($0.0, $0.1))
        })
        let tools = try await geometry.extrude(profile, frame: SketchFrame(.xy), start: start, distance: depth,
                                               mode: .join, extent: .distance)
        return try XCTUnwrap(tools.first)
    }
}
