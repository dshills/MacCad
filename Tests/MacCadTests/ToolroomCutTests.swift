import XCTest
import simd
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class ToolroomCutTests: XCTestCase {
    private func job() -> ToolroomTurning {
        ToolroomTurning(stock:CADID(), tools:[CADID()], obstacles:[CADID()], origin:[-32,0,0],
                        tip:[185,-22,0], radius:20, length:252, feed:0.25, pitch:1.5, threadLength:45,
                        steps:[.init(end:115,radius:17), .init(end:65,radius:14)])
    }

    // MOD-95. Cross-check the helical mesh independently against the analytical section.
    func testPassesLeaveShouldersAndAPhaseLockedThread() throws {
        let p = job()
        let first = try ToolroomCut.reading(p, fraction:1.0/3)
        XCTAssertEqual(first.removedMM3, Double.pi * (400-289)*115, accuracy:0.00001)
        XCTAssertEqual(first.spindleTurns, 460, accuracy:1e-9)
        let second = try ToolroomCut.reading(p, fraction:2.0/3)
        XCTAssertEqual(second.spindleTurns, 720, accuracy:1e-9)
        XCTAssertEqual(second.diameterMM, 28)
        let entry = try ToolroomCut.reading(p, fraction:2.2/3)
        XCTAssertEqual(entry.threadLengthMM, 0)
        XCTAssertEqual(entry.removedMM3, second.removedMM3)
        let final = try ToolroomCut.frame(p, fraction:1)
        XCTAssertEqual(final.reading.threadLengthMM, 45)
        XCTAssertEqual(final.reading.spindleTurns, 750, accuracy:1e-9)
        XCTAssertGreaterThan(final.reading.removedMM3, second.removedMM3)
        XCTAssertEqual(final.reading.crossMM, 0)
        let partial = try ToolroomCut.frame(p, fraction:0.831, startTurns:0.25)
        let r = partial.reading
        XCTAssertTrue(r.threaded)
        XCTAssertEqual(r.carriageMM, r.threadLengthMM - 35, accuracy:1e-8)
        let spindle = simd_quatd(angle:(r.spindleTurns + 0.25)*2 * .pi, axis:[1,0,0])
        let mesh = partial.mesh
        let contact = mesh.vertices.map { simd_distance(spindle.act(mesh.worldPoint($0.position)), r.tipMM) }
        XCTAssertLessThan(try XCTUnwrap(contact.min()), 1e-6)
        var volume = 0.0
        for i in stride(from:0, to:mesh.indices.count, by:3) {
            let a = mesh.vertices[Int(mesh.indices[i])]
            let b = mesh.vertices[Int(mesh.indices[i+1])]
            let c = mesh.vertices[Int(mesh.indices[i+2])]
            let face = simd_cross(b.position-a.position,c.position-a.position)
            guard simd_dot(face, SIMD3<Double>(a.normal)) > 0 else { return XCTFail("Reversed or collapsed face at \(i/3)") }
            volume += simd_dot(a.position, face)/6
        }
        let target = Double.pi * 20 * 20 * 252 - r.removedMM3
        XCTAssertEqual(volume, target, accuracy:0.001*target)
        let rewind = try ToolroomCut.frame(p, fraction:0)
        XCTAssertEqual(rewind.reading.removedMM3, 0)
        XCTAssertEqual(rewind.reading.tipMM, p.tip)
        XCTAssertLessThan(rewind.mesh.indices.count, mesh.indices.count)
    }

    func testTurningRejectsImpossibleProfilesAndSamplesEachMove() throws {
        var p = job()
        let ids = Set([p.stock] + p.tools + p.obstacles)
        try p.validate(members:ids)
        let points = try p.sampleFractions(through:0.42, samples:1)
        XCTAssertEqual(points.last,0.42)
        XCTAssertTrue(points.contains(0.9/3))
        XCTAssertThrowsError(try p.sampleFractions(through:-0.01, samples:1))
        XCTAssertThrowsError(try p.sampleFractions(through:1, samples:129))
        XCTAssertThrowsError(try p.reading(at:.nan))
        p.threadLength = 66
        XCTAssertThrowsError(try p.validate(members:ids))
        p.threadLength = 0
        XCTAssertEqual(try p.reading(at:1).spindleTurns,720)
        p.steps[1].radius = 18
        XCTAssertThrowsError(try p.validate(members:ids))
        p = job()
        p.tools = p.obstacles
        XCTAssertThrowsError(try p.validate(members:ids))
    }

    // MOD-96. Overlapping tool parts are intentional. Only the moving fixture
    // produces a shortfall and then positive volume as its offset decreases.
    func testToolFixtureClearanceUsesTransformedSolids() async throws {
        let g = GeometryService(resources:Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
        var p = job()
        p.tools.append(CADID())
        let box = try await g.box(width:4, depth:4, height:4)
        let scene = try await g.scene(for:box)
        let parts = (p.tools + p.obstacles).map { EvaluatedBody(version:.init($0,CADID()), scene:scene) }
        func check(_ x:Double) async throws -> AssemblyInterference.Report {
            let move = MotorDrive.Motion(pivot:.zero, axis:[1,0,0], angle:0, translation:[x,0,0], carrierPivot:nil)
            return try await p.interference(bodies:parts, poses:[p.obstacles[0]:move], clearanceMM:1, using:g)
        }
        let clear = try await check(6)
        XCTAssertTrue(clear.isComplete && !clear.hasViolation)
        let gap = try await check(4.5)
        XCTAssertTrue(gap.isComplete && gap.overlaps.isEmpty)
        XCTAssertEqual(gap.shortfalls.count,2)
        XCTAssertEqual(try XCTUnwrap(gap.shortfalls.first?.distance),0.5,accuracy:1e-7)
        let overlap = try await check(3)
        XCTAssertTrue(overlap.isComplete)
        XCTAssertEqual(overlap.overlaps.count,2)
        XCTAssertEqual(try XCTUnwrap(overlap.overlaps.first?.volume),16,accuracy:1e-7)
    }
}
