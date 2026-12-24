import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class MacPolyMotionTests: XCTestCase {
    /// MOD-133, MOD-71: a selected display follows the moving hinge even if the carriage
    /// stays in MacCad. Read the wire matrix directly as a column-major transform.
    func testLinkedChildInheritsUnlinkedParentAndReturnsHome() throws {
        let carriage = CADID(), display = CADID(), fixed = CADID()
        let track = [CompoundMotion.Key(phase: 0, value: 0), .init(phase: 145, value: 90),
                     .init(phase: 215, value: 90), .init(phase: 360, value: 0)]
        let rig = CompoundMotion(joints: [
            .init(name: "Carriage", axis: [0,0,1], pivot: .zero, ratios: [1,0,0], linear: true,
                  bodies: [carriage], swing: 5),
            .init(name: "Display", parent: 0, axis: [1,0,0], pivot: [0,27,64], ratios: [1,0,0],
                  linear: false, bodies: [display], track: track)
        ])
        try rig.validate(members: [carriage, display, fixed])
        let frames = try MacPolyMotion.sample(bodies: [fixed, display], seconds: 4, fps: 24) {
            rig.pose([360 * $0, 0, 0])
        }
        XCTAssertEqual(frames.count, 97)
        XCTAssertEqual(frames.map(\.time), (0...96).map { Double($0) / 24 })
        let point = SIMD3<Double>(4,27,54)
        let id = try XCTUnwrap(UUID(uuidString: display.description))
        for (i, frame) in frames.enumerated() {
            XCTAssertEqual(frame.poses.map(\.id), [id])
            let phase = Double(i) * 360 / 96
            let angle = try XCTUnwrap(rig.joints[1].displacement(at: phase)) * .pi / 180
            let expected = SIMD3<Double>(4, 27 + 10 * sin(angle), 64 - 10 * cos(angle) + 5 * sin(phase * .pi / 180))
            let result = try transformed(point, by: frame)
            XCTAssertLessThan(simd_distance(result, expected), 1e-9)
        }
        XCTAssertThrowsError(try MacPolyMotion.sample(bodies: [fixed], seconds: 1, fps: 24) { _ in rig.pose(.zero) })
        XCTAssertThrowsError(try MacPolyMotion.sample(bodies: [display], seconds: 1, fps: 24) { _ in rig.pose(.zero) })
    }

    func testExcessiveTrackCountStopsBeforeSolvingAnimation() throws {
        let members = (0..<112).map { _ in CADID() }
        let rig = CompoundMotion(joints: [.init(name: "Shaft", axis: [0,0,1], pivot: .zero,
                                               ratios: [1,0,0], linear: false, bodies: members)])
        var solves = 0
        XCTAssertThrowsError(try MacPolyMotion.sample(bodies: Set(members), seconds: 60, fps: 30) {
            solves += 1
            return rig.pose([360 * $0, 0, 0])
        })
        XCTAssertEqual(solves, 1)
    }

    @MainActor func testSavedMotorOffsetAndDurationWithoutChangingDocument() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let body = try XCTUnwrap(doc.part.assembledBodies.first)
        let pivot = SIMD3<Double>(41,12,3)
        XCTAssertThrowsError(try MacPolyMotion.frames(in: doc, bodies: [body.id]))
        try doc.saveMotor(.init(rpm: -30, turns: 1, stages: [
            .init(body: body.id, kind: .motor, axis: .z, pivot: pivot)
        ]))
        let before = doc.part.evaluationID
        let frames = try MacPolyMotion.frames(in: doc, bodies: [body.id])
        XCTAssertEqual(frames.count, 49)
        XCTAssertEqual(frames.last?.time, 2)
        let result = try transformed(pivot + [1,0,0], by: frames[12])
        XCTAssertLessThan(simd_distance(result, pivot + [0,-1,0]), 1e-9)
        XCTAssertThrowsError(try MacPolyMotion.frames(in: doc, bodies: [body.id], seconds: .nan))
        XCTAssertThrowsError(try MacPolyMotion.frames(in: doc, bodies: [body.id], turns: 2))
        XCTAssertEqual(doc.part.evaluationID, before)
    }

    private func transformed(_ p: SIMD3<Double>, by frame: MacPolyLink.Frame) throws -> SIMD3<Double> {
        let m = try XCTUnwrap(frame.poses.first).matrix
        XCTAssertEqual(m.count, 16)
        XCTAssertEqual([m[3],m[7],m[11],m[15]], [0,0,0,1])
        var point = SIMD3<Double>.zero
        for i in 0..<3 {
            point[i] = p.x * m[i] + p.y * m[i+4] + p.z * m[i+8] + m[i+12]
        }
        return point
    }
}
