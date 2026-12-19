import XCTest
import MacCadCore
import MacCadSketch
import simd

final class StructuralStudyTests: XCTestCase {
    // Suppress Poisson contraction for an exact constant-strain patch test
    // even at the clamped end.
    private let material = StructuralStudy.Material(youngMPa: 100_000, poisson: 0, yieldMPa: 250)

    func testTetrahedralAxialPatchAndBondedBar() async throws {
        let g = geometry
        let soft = StructuralStudy.Material(youngMPa: 50_000, poisson: 0, yieldMPa: 100)
        // Two 50-mm sections in series. At 10 MPa the extension is
        // 50 × 10/E1 + 50 × 10/E2, and U = 1/2 × force × extension.
        for axis in 0..<3 {
            var d = StructuralStudy.Point(repeating: 10), f = StructuralStudy.Point.zero
            d[axis] = 100; f[axis] = 1000
            let body = try await g.box(width:d.x,depth:d.y,height:d.z)
            let scene = try await g.scene(for:body)
            let layer = StructuralStudy.Layer(axis:axis, fraction:0.5, material:soft)
            for type in StructuralStudy.Element.allCases {
                let r = try StructuralStudy.solve(scene,axis:axis,fixedMax:axis == 2,forceN:f,
                                                  material:material,divisions:10,element:type,layer:layer)
                XCTAssertEqual(r.elements.count, 90 * (type == .tetra4 ? 6 : 1))
                XCTAssertEqual(r.maxDisplacementMM,0.015,accuracy:1e-9)
                XCTAssertEqual(r.strainEnergyNMM,7.5,accuracy:1e-7)
                XCTAssertEqual(r.minSafetyFactor,10,accuracy:1e-7)
                XCTAssertTrue(r.stressMPa.allSatisfy { abs($0 - 10) < 1e-7 })
                XCTAssertLessThan(r.relativeResidual,1e-9)
                XCTAssertLessThan(simd_length(r.reactionN + f),1e-6)
                if type == .tetra4 {
                    for tet in r.elements {
                        let p = tet.map { r.positions[$0] }
                        XCTAssertEqual(p.count,4)
                        XCTAssertEqual(simd_dot(p[1]-p[0], simd_cross(p[2]-p[0],p[3]-p[0])), r.volumeMM3/90, accuracy:1e-8)
                    }
                }
            }
        }
    }

    func testTetrahedralThermalExpansionAndLoadSuperposition() async throws {
        let g = geometry
        let box = try await g.box(width:100,depth:10,height:10)
        let scene = try await g.scene(for:box)
        let m = StructuralStudy.Material(youngMPa:100_000,poisson:0,yieldMPa:250,expansionPPM:20)
        let pair = try StructuralStudy.solveCases(scene,axis:0,fixedMax:false,loads:[.zero,[1000,0,0]],
                                                 material:m,divisions:12,element:.tetra4,temperatureChangeC:50)
        let warm = pair[0]
        // Axial mean strain with zero Poisson coupling is alpha × delta T.
        let average = warm.loaded.reduce(0.0) { $0 + warm.displacements[$1].x } / Double(warm.loaded.count)
        XCTAssertEqual(average,0.1,accuracy:0.003)
        XCTAssertLessThan(simd_length(warm.reactionN),1e-6)
        for i in warm.loaded {
            XCTAssertEqual(pair[1].displacements[i].x - warm.displacements[i].x,0.01,accuracy:1e-8)
        }
        let bond = StructuralStudy.Layer(axis:2,fraction:0.5,material:.steel)
        let bent = try StructuralStudy.solve(scene,axis:0,fixedMax:false,forceN:.zero,material:m,
                                            divisions:12,element:.tetra4,layer:bond,temperatureChangeC:50)
        XCTAssertGreaterThan(bent.loaded.map { bent.displacements[$0].z }.min()!,0.1)
        XCTAssertThrowsError(try StructuralStudy.solve(scene,axis:0,fixedMax:false,forceN:.zero,material:m,temperatureChangeC:.nan))
        XCTAssertThrowsError(try StructuralStudy.solve(scene,axis:0,fixedMax:false,forceN:[1,0,0],
                                                       layer:.init(axis:2,fraction:0.05,material:.steel)))
    }

    func testFirstVibrationModeApproachesBeamAndTracksMass() async throws {
        let g = geometry
        let beam = try await g.box(width:100,depth:20,height:10)
        let scene = try await g.scene(for:beam)
        func mode(_ density: Double, _ n: Int, _ e: StructuralStudy.Element) throws -> StructuralStudy.Mode {
            let m = StructuralStudy.Material(youngMPa:100_000,poisson:0,yieldMPa:250,densityKgM3:density)
            let result = try StructuralStudy.solve(scene,axis:0,fixedMax:false,forceN:[0,0,-10],
                                                   material:m,divisions:n,element:e,vibration:true)
            let mode = try XCTUnwrap(result.firstMode)
            XCTAssertEqual(mode.massKg,20_000 * 1e-9 * density,accuracy:1e-10)
            XCTAssertLessThan(mode.residual,1e-6)
            XCTAssertTrue(result.fixed.allSatisfy { mode.shape[$0] == .zero })
            XCTAssertEqual(mode.shape.map { simd_length($0) }.max()!,1,accuracy:1e-8)
            XCTAssertGreaterThan(mode.shape.map { abs($0.z) }.max()!,0.9)
            return mode
        }
        // Euler–Bernoulli cantilever, f1 = 1.875104²/(2π L²) × sqrt(EI/ρA).
        let expected = pow(1.875104,2) / (2*Double.pi*0.01) * sqrt(1e11*0.0001/(12*5000))
        let coarse = try mode(5000,8,.hexa8)
        let fine = try mode(5000,28,.hexa8)
        XCTAssertLessThan(abs(fine.frequencyHz-expected),abs(coarse.frequencyHz-expected))
        XCTAssertEqual(fine.frequencyHz,expected,accuracy:expected*0.05)
        let tet = try mode(5000,16,.tetra4), heavy = try mode(20_000,16,.tetra4)
        XCTAssertEqual(tet.frequencyHz,2*heavy.frequencyHz,accuracy:0.001)
        XCTAssertThrowsError(try mode(0,16,.tetra4))
    }

    func testAxialPatchAndReactionsOnTranslatedBody() async throws {
        let g = geometry, box = try await g.box(width: 100, depth: 10, height: 10)
        let original = try await g.scene(for: box)
        let scene = try await g.translatedScene(of: original, by: [1024, 0, -120])
        for reverse in [true, false] {
            let r = try StructuralStudy.solve(scene, axis: 0, fixedMax: reverse, forceN: [1000,0,0], material: material)
            XCTAssertEqual(r.maxStressMPa, 10, accuracy: 1e-7); XCTAssertEqual(r.minSafetyFactor, 25, accuracy: 1e-7)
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
        let g = geometry, beam = try await g.box(width: 10, depth: 100, height: 10)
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
        XCTAssertThrowsError(try solve(5,100)); XCTAssertThrowsError(try solve(16,0))
        XCTAssertThrowsError(try solve(16,.nan))
    }

    func testSharedFactorizationKeepsForcesAndSolutionsIndependent() async throws {
        let g = geometry, spar = try await g.box(width: 60, depth: 16, height: 12)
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
        for (a,b) in zip(cases[0].displacements, cases[3].displacements) { XCTAssertLessThan(simd_length(a + b), 1e-10) }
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
