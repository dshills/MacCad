import XCTest
import MacCadCore
import MacCadSketch
import simd

final class StructuralStudyTests: XCTestCase {
    // Suppress Poisson contraction for an exact constant-strain patch test
    // even at the clamped end.
    private let material = StructuralStudy.Material(youngMPa: 100_000, poisson: 0, yieldMPa: 250)

    func testAxialPatchAndReactionsOnTranslatedBody() async throws {
        let g = geometry
        let box = try await g.box(width: 100, depth: 10, height: 10)
        let original = try await g.scene(for: box)
        let scene = try await g.translatedScene(of: original, by: [1024, 0, -120])
        for reverse in [true, false] {
            let r = try StructuralStudy.solve(scene, axis: 0, fixedMax: reverse, forceN: [1000,0,0], material: material)
            XCTAssertEqual(r.maxStressMPa, 10, accuracy: 1e-7)
            XCTAssertEqual(r.minSafetyFactor, 25, accuracy: 1e-7)
            XCTAssertEqual(r.maxDisplacementMM, 0.01, accuracy: 1e-8)
            XCTAssertEqual(r.volumeMM3, 10_000, accuracy: 1e-6)
            XCTAssertLessThan(simd_length(r.reactionN + r.forceN), 1e-6)
            XCTAssertTrue(r.fixed.allSatisfy { r.displacements[$0] == .zero })
            XCTAssertTrue(r.loaded.allSatisfy { abs(r.displacements[$0].x - 0.01) < 1e-8 })
            let fixedX = reverse ? scene.properties.maximum.x : scene.properties.minimum.x
            XCTAssertEqual(r.positions[try XCTUnwrap(r.fixed.first)].x, fixedX, accuracy: 1e-4)
        }
    }

    func testBendingConvergesTowardBeamSolutionAndDoublesWithLoad() async throws {
        let g = geometry
        let beam = try await g.box(width: 10, depth: 100, height: 10)
        let scene = try await g.scene(for: beam)
        func solve(_ n: Int, _ load: Double) throws -> StructuralStudy.Result {
            try StructuralStudy.solve(scene, axis: 1, fixedMax: false, forceN: [0,0,-load], material: material, divisions: n)
        }
        let coarse = try solve(6,100), fine = try solve(28,100), doubled = try solve(28,200)
        // Euler-Bernoulli PL³ / (3EI) = 0.4 mm. Full-integration bricks
        // stiffen the coarse grid in bending.
        XCTAssertLessThan(abs(fine.maxDisplacementMM - 0.4), abs(coarse.maxDisplacementMM - 0.4))
        XCTAssertEqual(fine.maxDisplacementMM, 0.4, accuracy: 0.03)
        XCTAssertEqual(fine.maxDisplacementMM * 2, doubled.maxDisplacementMM, accuracy: 1e-7)
        XCTAssertEqual(fine.maxStressMPa * 2, doubled.maxStressMPa, accuracy: 1e-7)
        XCTAssertThrowsError(try solve(5,100))
        XCTAssertThrowsError(try solve(16,0))
        XCTAssertThrowsError(try solve(16,.nan))
    }

    func testSharedFactorizationKeepsForcesAndSolutionsIndependent() async throws {
        let g = geometry
        let spar = try await g.box(width: 60, depth: 16, height: 12)
        let scene = try await g.scene(for: spar)
        let forces: [StructuralStudy.Point] = [[0,0,-500], [0,250,0], [50,25,5], [0,0,500]]
        let cases = try StructuralStudy.solveCases(scene, axis: 0, fixedMax: true, loads: forces, divisions: 12)
        XCTAssertEqual(cases.map { $0.forceN }, forces)
        for (r, force) in zip(cases, forces) {
            let single = try StructuralStudy.solve(scene, axis: 0, fixedMax: true, forceN: force, divisions: 12)
            XCTAssertEqual(r.maxStressMPa, single.maxStressMPa, accuracy: 1e-8)
            XCTAssertEqual(r.maxDisplacementMM, single.maxDisplacementMM, accuracy: 1e-10)
            XCTAssertLessThan(simd_length(r.reactionN + force), 1e-6)
        }
        for (a,b) in zip(cases[0].displacements, cases[3].displacements) {
            XCTAssertLessThan(simd_length(a + b), 1e-10)
        }
        for invalid in [[], [forces[0], .zero], forces + [forces[0]]] {
            XCTAssertThrowsError(try StructuralStudy.solveCases(scene, axis: 0, fixedMax: false, loads: invalid))
        }
    }

    func testHollowCylinderExcludesVoidAndCoarseShellIsRejected() async throws {
        let g = geometry
        func tube(_ radius: Double) async throws -> SolidScene {
            let sketch = SketchDraft(entities: [10.0,radius].map { SketchEntity(.circle(center:.zero,radius:$0)) })
            let tubes = try await g.extrude(sketch, frame: SketchFrame(.xy), distance: 40)
            return try await g.scene(for: XCTUnwrap(tubes.first).solid)
        }
        let scene = try await tube(5)
        let r = try StructuralStudy.solve(scene, axis: 2, fixedMax: true, forceN: [0,0,1000], material: material, divisions: 24)
        XCTAssertEqual(r.volumeMM3, 3000 * .pi, accuracy: 650)
        XCTAssertEqual(r.maxStressMPa, 1000 * 40 / r.volumeMM3, accuracy: 1e-6)
        let thin = try await tube(9.9)
        XCTAssertThrowsError(try StructuralStudy.solve(thin, axis: 2, fixedMax: true, forceN: [0,0,10], divisions: 8))
    }
}
