import SwiftUI
import XCTest
@testable import MacCad
import simd
import MacCadSketch
@testable import MacCadCore

final class CompoundMotionTests: XCTestCase {
    func testCalendarRolloversAndReversibleOscillation() throws {
        let bob = CADID(), hand = CADID()
        var rig = CompoundMotion(joints: [
            .init(name: "Pendulum", axis: [0,1,0], pivot: .zero, ratios: [5,0,0], linear: false, bodies: [bob], swing: 4),
            .init(name: "Date", axis: [0,1,0], pivot: .zero, ratios: .zero, linear: false, bodies: [hand], indicator: .day)
        ])
        try rig.validate(members: [bob, hand])
        let leap = CompoundMotion.Almanac([0,59,0])
        XCTAssertEqual([leap.year,leap.month,leap.day], [2000,2,29])
        XCTAssertEqual(CompoundMotion.Almanac([3110400,59,0]).month, 3)
        XCTAssertEqual(CompoundMotion.Almanac([0,-1,0]).year, 1999)
        XCTAssertEqual(CompoundMotion.Almanac([0,5.7597222223,0]).moonAgeDays, 0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(rig.pose([18,59,0])[bob]).angle, 4 * .pi / 180, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(rig.pose([-18,60.5,0])[hand]).angle, 0, accuracy: 1e-10)
        XCTAssertEqual(CompoundMotion.Almanac([0,0,1]).year, 2001)
        XCTAssertEqual(CompoundMotion.Almanac([0,59,100]).month, 3) // 2100 is a common year.
        rig.joints[0].swing = nil
        rig.joints[0].stepDegrees = 6
        XCTAssertEqual(try XCTUnwrap(rig.pose([0.59,0,0])[bob]).angle, 0, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(rig.pose([0.61,0,0])[bob]).angle, .pi / 30, accuracy: 1e-10)
        rig.joints[1].swing = 10
        XCTAssertThrowsError(try rig.validate(members: [bob, hand]))
    }

    func testRotatingMountCarriesOffsetHingeAndSlide() throws {
        let mount = CADID(), blade = CADID(), rod = CADID()
        let rig = CompoundMotion(joints: [
            .init(name: "Mount", axis: [0,0,1], pivot: [1,0,0], ratios: [0,1,0], linear: false, bodies: [mount]),
            .init(name: "Hinge", parent: 0, axis: [0,2,0], pivot: [2,0,0], ratios: [1,0,0], linear: false, bodies: [blade]),
            .init(name: "Rod", parent: 1, axis: [1,0,0], pivot: .zero, ratios: [0,0,0.5], linear: true, bodies: [rod])
        ])
        try rig.validate(members: [mount, blade, rod])
        XCTAssertEqual(try JSONDecoder().decode(CompoundMotion.self, from: JSONEncoder().encode(rig)), rig)
        let pose = rig.pose([90,90,10])
        let targets: [(CADID, SIMD3<Double>)] = [(mount,[1,2,0]), (blade,[1,1,-1]), (rod,[1,1,-6])]
        for (id, expected) in targets {
            let m = try XCTUnwrap(pose[id])
            let actual = simd_quatd(angle: m.angle, axis: m.axis).act([3,0,0]) + m.translation
            XCTAssertLessThan(simd_distance(actual, expected), 1e-10)
        }
    }

    func testRejectMalformedJointTrees() throws {
        let id = CADID()
        var rig = CompoundMotion(joints: [.init(name: "Axis", axis: [1,0,0], pivot: .zero, ratios: [1,0,0], linear: false, bodies: [id])])
        XCTAssertThrowsError(try rig.validate(members: []))
        rig.joints[0].parent = 0
        XCTAssertThrowsError(try rig.validate(members: [id]))
        rig.joints[0].parent = nil
        rig.joints[0].bodies.append(id)
        XCTAssertThrowsError(try rig.validate(members: [id]))
        rig.joints[0].bodies = [id]
        rig.joints[0].axis = .zero
        XCTAssertThrowsError(try rig.validate(members: [id]))
    }
}


extension CompoundMotionTests {
    @MainActor func testGalleryRigAndIndependentPoseControls() async throws {
        let gallery = LearningGallery.shared, model = try XCTUnwrap(gallery.example(275))
        let package = try gallery.makeCopy(model, in: temporaryFolder())
        let manifest = try JSONDecoder().decode(PartManifest.self, from: Data(contentsOf: package.appendingPathComponent("manifest.json")))
        let rig = try XCTUnwrap(manifest.compoundMotion), controls = rig.pose([0,90,-45])
        let propeller = try XCTUnwrap(manifest.bodies.first { $0.name == "Spinner" })
        let moved = try XCTUnwrap(controls[propeller.id])
        // 90° steering carries the shaft and induces 50° of spin at 20:36.
        XCTAssertEqual(moved.angle, 2 * acos(cos(Double.pi/4) * cos(Double.pi*5/36)), accuracy: 1e-8)
        XCTAssertEqual(rig.joints.filter { $0.name.hasPrefix("Trunnion") }.count, 5)
        guard let path = ProcessInfo.processInfo.environment["MACCAD_LEARNING_CAPTURE"] else { return }
        let doc = try await openDocument(at: package)
        defer { doc.cancelOperations() }
        func capture<V: View>(_ root: V, _ name: String, _ width: CGFloat, _ height: CGFloat) async throws {
            let view = NSHostingView(rootView: root.frame(width: width, height: height))
            let window = hostView(view, size: CGSize(width: width, height: height), styleMask: [.borderless])
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(220))
            try view.capturePNGData().write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        let race = try XCTUnwrap(manifest.bodies.first { $0.name == "Hub race 3" })
        try await capture(DriveEngineeringView(document: doc) {}, "drive", 1030, 710)
        try await capture(PrecisionPanel(document: doc, choice: race.id) {}, "precision", 1010, 645)
        try await capture(RightAngleDriveView(document: try makeDocument(), client: MacCadMCP(application:Application())) {}, "pair", 620, 462)
        doc.showCompound(.init(angle: 60, steering: 45, pitch: -15))
        try await capture(CompoundMotionPanel(document: doc), "controls", 780, 84)
    }
}
