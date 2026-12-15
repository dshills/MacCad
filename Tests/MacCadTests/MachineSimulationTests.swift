import XCTest
@testable import MacCadCore

final class MachineSimulationTests: XCTestCase {
    func testImperialFlankContactAndDetent() throws {
        let g = try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4, slotWidthMM: 8.8)
        let back = try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4, slotWidthMM: 8.8, reverse: true)
        XCTAssertEqual(g.phase(at: 0.34), "takeUp")
        XCTAssertEqual(g.angle(at: 0.5), -Double.pi / 6 + 2 * asin(0.4 / 81), accuracy: 1e-10)
        XCTAssertEqual(g.angle(at: 0.7), -Double.pi / 3, accuracy: 1e-10)
        var previous = 0.0
        for i in 0...1000 {
            let t = Double(i) / 1000, a = g.angle(at: t)
            XCTAssertEqual(a, -back.angle(at: t))
            XCTAssertLessThanOrEqual(a, previous)
            previous = a
            if (g.entry...g.exit).contains(t) {
                let theta = t * 2 * Double.pi, slot = a + g.halfPitch
                let offset = (81 + 40.5 * cos(theta)) * sin(slot) - 40.5 * sin(theta) * cos(slot)
                XCTAssertLessThanOrEqual(abs(offset), 0.4000001)
                if g.phase(at: t) == "driving" {
                    let along = (81 + 40.5 * cos(theta)) * cos(slot) + 40.5 * sin(theta) * sin(slot)
                    XCTAssertEqual(hypot(offset, min(0, along - 40.5)), 0.4, accuracy: 1e-9)
                }
            }
        }
        XCTAssertThrowsError(try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4.41, slotWidthMM: 8.8))
        XCTAssertThrowsError(try MotorDrive.IndexGeometry(slots: 6, centersMM: 10, rollerRadiusMM: 4, slotWidthMM: 8.8))
    }
}
