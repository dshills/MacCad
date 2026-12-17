import simd
import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class WrapTests: XCTestCase {
    @MainActor func testRadialVolumeAndCountersAcrossSeam() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([disk, .extrude(disk.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        let outline: [[Point2]] = [[[-5,-4],[5,-4],[5,4],[-5,4]], [[-2,-1],[2,-1],[2,1],[-2,1]]]
        for d in [1.0, -1.0] {
            let params = try LocalFaceParameters(operation: .wrap, relief: .init(loops: outline, angle: 0, rotation: 8, depth: d))
            let wrap = Feature(.localFace(params), inputs: [.target(stock.version), .face(stock.version, key)])
            try await append([wrap], to: history)
            let volume = try firstBody(in: history).scene.properties.volume
            XCTAssertEqual(volume - stock.scene.properties.volume, d * 72 * (1 + d / 40), accuracy: 0.001)
            history.undo()
        }
    }
}
