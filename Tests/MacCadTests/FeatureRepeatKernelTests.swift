import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class FeatureRepeatKernelTests: XCTestCase {
    func testGroupedCutMapsNewPositionsToTheStockEachActuallyCuts() async throws {
        let (left, right, seed) = try await lateralStock()
        let result = try await geometry.repeatFeature(stocks: [left, right], seed: seed,
            placements: [move(), move(x: 5), move(x: 19)], mode: .cut, id: CADID())
        XCTAssertEqual(result.positions, [[1], [2]])
        let first = try await geometry.properties(of: result.solids[0])
        let second = try await geometry.properties(of: result.solids[1])
        XCTAssertEqual(first.solidCount, 1)
        XCTAssertEqual(second.solidCount, 1)
        XCTAssertEqual(first.volume, 576 - 32 * .pi, accuracy: 1e-8)
        XCTAssertEqual(second.volume, 576 - 16 * .pi, accuracy: 1e-8)
    }

    func testCutRejectsSeedOverlapCopyOverlapAndTangentStockJunction() async throws {
        let (left, _, seed) = try await lateralStock()
        let invalid: [([ResolvedFaceMove], GeometryFailure.Kind, ModelInputError.Field, Int)] = [
            ([move(), move(x: 2)], .noMaterialEffect, .profile, 1),
            ([move(), move(x: 7), move(x: 9)], .noMaterialEffect, .profile, 2),
            ([move(), move(x: 4)], .invalidShape, .target, 0),
            ([move(), move(x: 5), move(x: 29)], .noMaterialEffect, .profile, 2)
        ]
        for (placements, kind, field, index) in invalid {
            do {
                _ = try await geometry.repeatFeature(stocks: [left], seed: seed, placements: placements, mode: .cut, id: CADID())
                XCTFail("This Repeat must reject the entire candidate.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, kind)
                XCTAssertEqual(failure.fields, [field])
                XCTAssertEqual(failure.inputIndex, index)
            }
        }
        let unchanged = try await geometry.properties(of: left)
        XCTAssertEqual(unchanged.volume, 576 - 16 * .pi, accuracy: 1e-8)
    }

    func testSignedRotationOnYZCutsTheAuthoredClockwisePosition() async throws {
        let box = try await geometry.box(width: 6, depth: 20, height: 20)
        let stock = try await geometry.transform(box, by: .init(translation: SIMD3(0, -10, -10)))
        let origin = SIMD3<Double>(6, 6, 0)
        let frame = SketchFrame(origin: origin, xDirection: SIMD3(0, 1, 0), yDirection: SIMD3(0, 0, 1))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 2, depth: .throughAll)
        let seed = try await geometry.holeTool(hole, frame: frame, length: 6.01, id: CADID())
        let source = try await geometry.cut(stock, with: [seed])
        let rotate = simd_quatd(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
        let pivot = SIMD3<Double>(6, 0, 0)
        let placements = [move(), ResolvedFaceMove(rotation: rotate, translation: pivot - rotate.act(pivot))]
        let result = try await geometry.repeatFeature(stocks: [source], seed: seed, placements: placements, mode: .cut, id: CADID())
        XCTAssertEqual(result.positions, [[1]])
        let body = try await geometry.scene(for: result.solids[0])
        XCTAssertEqual(body.properties.volume, 2_400 - 12 * .pi, accuracy: 1e-8)
        XCTAssertTrue(body.mesh.circularEdges.contains {
            simd_distance(body.mesh.worldPoint($0.center), SIMD3(6, 0, -6)) < 1e-8 && abs($0.radius - 1) < 1e-8
        })
    }

    func testJoinCopiesConnectInOrderAndRejectADisconnectedLaterCopy() async throws {
        let stock = try await geometry.box(width: 4, depth: 4, height: 4)
        let tool = try await geometry.box(width: 3, depth: 2, height: 2)
        let seed = try await geometry.transform(tool, by: .init(translation: SIMD3(3, 1, 1)))
        let source = try await geometry.cut(stock, with: [seed], joining: true)
        let result = try await geometry.repeatFeature(stocks: [source], seed: seed,
            placements: [move(), move(x: 3), move(x: 6)], mode: .join, id: CADID())
        XCTAssertEqual(result.positions, [[1, 2]])
        let joined = try await geometry.properties(of: result.solids[0])
        XCTAssertEqual(joined.solidCount, 1)
        XCTAssertEqual(joined.volume, 96, accuracy: 1e-8)
        XCTAssertEqual(joined.maximum.x, 12, accuracy: 1e-8)

        do {
            _ = try await geometry.repeatFeature(stocks: [source], seed: seed,
                placements: [move(), move(x: 3), move(x: 15)], mode: .join, id: CADID())
            XCTFail("A later disconnected copy must reject the whole Repeat.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertEqual(failure.inputIndex, 2)
        }
        let unchanged = try await geometry.properties(of: source)
        XCTAssertEqual(unchanged.volume, 72, accuracy: 1e-8)
    }

    @MainActor func testCancellationAtGeometryWorkerPublishesNoPartialRepeatResults() async throws {
        let (left, right, seed) = try await lateralStock()
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(8))
        let placements = [move(), move(x: 5), move(x: 19)]
        gate.arm()
        let task = Task {
            try await gate.geometry.repeatFeature(stocks: [left, right], seed: seed, placements: placements, mode: .cut, id: CADID())
        }
        defer { task.cancel(); gate.signal() }
        _ = try await waitForObservation("Repeat reached the geometry worker", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        task.cancel()
        gate.signal()
        do {
            _ = try await task.value
            XCTFail("Canceled Repeat must not return partial geometry.")
        } catch is CancellationError {
            let unchanged = try await geometry.properties(of: right)
            XCTAssertEqual(unchanged.volume, 576, accuracy: 1e-8)
        }
    }

    private func lateralStock(isolation: isolated (any Actor)? = #isolation) async throws -> (left: Solid, right: Solid, seed: Solid) {
        let box = try await geometry.box(width: 12, depth: 12, height: 4)
        let right = try await geometry.transform(box, by: .init(translation: SIMD3(16, 0, 0)))
        let frame = SketchFrame(origin: SIMD3(3, 6, 4), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll)
        let seed = try await geometry.holeTool(hole, frame: frame, length: 4.01, id: CADID())
        return (try await geometry.cut(box, with: [seed]), right, seed)
    }

    private func move(x: Double = 0) -> ResolvedFaceMove {
        ResolvedFaceMove(rotation: simd_quatd(real: 1, imag: .zero), translation: SIMD3(x, 0, 0))
    }
}
