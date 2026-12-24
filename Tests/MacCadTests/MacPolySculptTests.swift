import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class MacPolySculptTests: XCTestCase {
    private let grip = SurfaceDesign(origin: [-66,-43,7], axisU: [1,0,0], axisV: [0,0,1],
                                     width: 27, height: 55, depth: 2,
                                     patches: [.init(heights: [0,0,0,0, 0,8,9,0, 0,10,11,0, 0,0,0,0])])

    private func coordinates(_ mesh: DisplayMesh) -> [Double] {
        mesh.vertices.flatMap { vertex in
            let p = mesh.worldPoint(vertex.position)
            return [p.x, p.y, p.z]
        }
    }

    /// MOD-130, MOD-131. Argento II's front is -Y. An asymmetrical edit
    /// exercises all four interior controls instead of just the center lift.
    @MainActor func testSculptRebuildsPanelAndKeepsExactRimAndThickness() async throws {
        let history = makeHistory()
        let (body, feature) = try await addBody(.spatial(.surface(grip)), inputs: [], to: history)
        let mesh = body.scene.mesh
        let base = coordinates(mesh)
        let mask = try MacPolySculpt.mask(body: body.id, in: history.current, positions: base)
        XCTAssertEqual(mask.axis, [0,-1,0])
        XCTAssertTrue(mask.weights.contains { $0 > 0.95 })
        var target = grip
        for (i, lift) in [(5, 1.1), (6, 2.3), (9, 3.5), (10, 4.2)] {
            target.patches[0].heights[i] += lift
        }
        let controls = [1.1, 3.5, 2.3, 4.2].map { $0 * 9.0 / 16.0 }
        XCTAssertEqual(mask.basis.count, 4 * mask.weights.count)
        for i in mask.weights.indices {
            let row = mask.basis[i*4..<(i*4+4)]
            XCTAssertEqual(row.reduce(0,+), mask.weights[i], accuracy: 1e-12)
        }
        var edited = base
        for i in mask.weights.indices where mask.weights[i] > 0 {
            let u = (base[3*i] - grip.origin.x) / grip.width
            let v = (base[3*i+2] - grip.origin.z) / grip.height
            XCTAssertEqual(mask.weights[i], 16*u*(1-u)*v*(1-v), accuracy: 1e-8)
            for j in 0..<4 { edited[3*i+1] -= mask.basis[i*4+j] * controls[j] }
            XCTAssertEqual(edited[3*i+1], try target.probe(atU:u, atV:v).positionMM.y, accuracy:1e-8)
        }
        let fit = try MacPolySculpt.fit(body: body.id, in: history.current, positions: base,
                                       indices: mesh.indices.map(Int.init), changed: edited, toleranceMM: 0.001)
        XCTAssertEqual(fit.report.samples, mask.weights.filter { $0 > 0 }.count)
        XCTAssertLessThan(fit.report.maxMM, 0.001)
        XCTAssertLessThanOrEqual(fit.report.rmsMM, fit.report.maxMM)
        XCTAssertEqual(fit.featureID, feature.id)
        for i in 0..<16 {
            XCTAssertEqual(fit.design.patches[0].heights[i], target.patches[0].heights[i],
                           accuracy: [5,6,9,10].contains(i) ? 0.001 : 0)
        }
        XCTAssertEqual(fit.design.depth, grip.depth)
        var package = history.current.package
        package.manifest.features[0].parameters = .spatial(.surface(fit.design))
        try history.commit(try await history.prepare(package, editing: feature.id))
        let solid = try XCTUnwrap(history.current.assembledBodies.first)
        XCTAssertEqual(solid.id, body.id)
        XCTAssertEqual(solid.scene.properties.volume, 2970, accuracy: 1e-5)
        XCTAssertNotEqual(coordinates(solid.scene.mesh), base)
        history.undo()
        XCTAssertEqual(coordinates(try XCTUnwrap(history.current.assembledBodies.first).scene.mesh), base)
    }

    /// MOD-130, MOD-131. Relaxing the allowed fit residual cannot unlock a
    /// protected vertex or substitute a different source mesh.
    @MainActor func testReturnRejectsStaleTopologyProtectedSamplesAndPoorFit() async throws {
        let history = makeHistory()
        let (body, _) = try await addBody(.spatial(.surface(grip)), inputs: [], to: history)
        let mesh = body.scene.mesh, indices = mesh.indices.map(Int.init)
        let part = history.current, base = coordinates(mesh)
        let mask = try MacPolySculpt.mask(body: body.id, in: part, positions: base)
        var sculpt = base
        for i in mask.weights.indices { sculpt[3*i+1] -= 1.5 * mask.weights[i] }
        func check(_ changed: [Double], tolerance: Double = 1) throws -> MacPolySculpt.Report {
            try MacPolySculpt.fit(body: body.id, in: part, positions: base,
                                  indices: indices, changed: changed, toleranceMM: tolerance).report
        }
        XCTAssertEqual(try check(sculpt).peakLiftMM, 1.5 * (mask.weights.max() ?? 0), accuracy: 1e-8)
        let center = try XCTUnwrap(mask.weights.indices.max { mask.weights[$0] < mask.weights[$1] })
        let rim = try XCTUnwrap(mask.weights.firstIndex(of: 0))
        let back = try XCTUnwrap(mask.weights.indices.first {
            mask.weights[$0] == 0 && abs(base[3*$0] + 52.5) < 5 && abs(base[3*$0+2] - 34.5) < 10
        })
        for (index, amount) in [(rim*3+1, 0.2), (back*3+1, 0.2), (center*3, 0.2),
                                (center*3+1, Double.nan), (center*3+1, 10)] {
            var invalid = sculpt
            invalid[index] += amount
            XCTAssertThrowsError(try check(invalid))
        }
        XCTAssertThrowsError(try MacPolySculpt.mask(body: body.id, in: part, positions: sculpt))
        XCTAssertThrowsError(try MacPolySculpt.fit(body: body.id, in: part, positions: base,
                                                  indices: indices.reversed(), changed: sculpt))
        XCTAssertThrowsError(try check(Array(sculpt.dropLast())))
        XCTAssertThrowsError(try check(sculpt, tolerance: .infinity))
        sculpt[3*center+1] += 0.15
        let report = try check(sculpt)
        XCTAssertGreaterThan(report.maxMM, report.rmsMM)
        XCTAssertGreaterThan(report.rmsMM, 0)
        XCTAssertThrowsError(try check(sculpt, tolerance: 0.01))
        var trimmed = grip
        trimmed.trimU = [0.05,0.95]
        let f = try await add(.spatial(.surface(trimmed)), inputs: [], to: history)
        let second = try XCTUnwrap(history.current.active.first { $0.value.featureId == f.id }?.key)
        XCTAssertFalse(MacPolySculpt.supports(body: second, in: history.current))
    }
}
