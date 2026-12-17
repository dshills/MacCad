import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SurfaceDesignTests: XCTestCase {
    private let crest = SurfaceDesign.Patch(heights: [0,4,4,0, 5,22,22,5, 9,35,35,9, 10,38,38,10])
    private let end = SurfaceDesign.Patch(heights: [10,38,38,10, 8,23,23,8, 4,16,16,4, 0,3,3,0])

    func testCoonsFillAndStitchedSolidWithTrimExtensionAndRotation() async throws {
        var patch = crest
        patch.fill = true
        let p = SurfaceDesign(origin: [20,-8,4], axisU: [0,1,0], axisV: [0,0,1],
                              patches: [patch,end], continuity: .G1, trimU: [0.125,1.125], trimV: [-0.1,0.8])
        let z = p.controlHeights()
        XCTAssertEqual(z[0][5], 17.0, accuracy: 1e-8)
        let service = geometry
        let solid = try await service.surfaceDesign(p, id: CADID())
        let props = try await service.properties(of: solid)
        let v = 120.0 * 80 * 4 * 0.9
        assertSolid(props, volume: v, volumeAccuracy: 1e-4)
        XCTAssertEqual(props.minimum.y, 7, accuracy: 1e-4)
        XCTAssertEqual(props.maximum.z, 68, accuracy: 1e-4)
        let mesh = try await service.mesh(for: solid)
        XCTAssertEqual(mesh.faceReferences.count, 10)
        let stl = try await service.verifiedSTL(for: solid)
        XCTAssertEqual(stl.volume, v, accuracy: 0.01*v)
    }

    func testOneSidedDerivativesAtEveryJoinAndPersistence() throws {
        for continuity in SurfaceDesign.Continuity.allCases {
            let p = SurfaceDesign(patches:[crest,end], continuity:continuity, trimU:[0.12,1.14])
            let feature = Feature(.spatial(.surface(p)), inputs:[])
            let data = try JSONEncoder().encode(feature)
            XCTAssertEqual(try JSONDecoder().decode(Feature.self, from:data), feature)
            for v in [0, 0.27, 0.5, 0.92, 1] {
                let seam = try XCTUnwrap(p.section(atV:v).seams.first)
                XCTAssertEqual(seam.gapMM, 0, accuracy:1e-10)
                XCTAssertEqual(seam.turnDegrees < 1e-8, continuity != .G0)
                XCTAssertEqual(seam.curvatureJumpPerMM < 1e-9, continuity == .G2)
            }
        }
        let plane = SurfaceDesign(patches:[.init(heights: Array(repeating: 0, count:16))])
        XCTAssertThrowsError(try plane.section(atV:1.001))
        XCTAssertTrue(try plane.section(atV:0).spans[0].allSatisfy { $0.curvaturePerMM == 0 })
    }

    func testRejectInvalidPolesDegenerateFramesAndTrim() throws {
        var p = SurfaceDesign(patches:[crest])
        p.trimU = [1,1]
        XCTAssertThrowsError(try p.validate())
        p.trimU = [0,1]; p.axisU = p.axisV
        XCTAssertThrowsError(try p.validate())
        p.axisU = [1,0,0]; p.patches[0].heights[0] = .nan
        XCTAssertThrowsError(try p.validate())
        p.patches[0].heights = []
        XCTAssertThrowsError(try JSONDecoder().decode(SurfaceDesign.self, from: JSONEncoder().encode(p)))
    }
}
