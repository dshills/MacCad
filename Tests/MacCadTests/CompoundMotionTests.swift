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

extension CompoundMotionTests {
    @MainActor func testSpurMeshChecksAllChannelsAndFlagsSeparatedTeeth() async throws {
        typealias Wheel = CompoundGearCheck.Wheel
        func wheel(_ n: Int, _ position: SIMD3<Double>, _ rates: SIMD3<Double>, phase: Double = 0,
                   flipped: Bool = false, offset: Double = 0) throws -> Wheel {
            let id = CADID(), z = SIMD3<Double>(0,0,1)
            let placement = AssemblyRigidPose(rotation:simd_quatd(angle: flipped ? .pi : 0, axis:[1,0,0]),
                                              translation:position)
            return Wheel(id:id,name:"Gear \(n)",gear:try .init(teeth:n,module:1,faceWidth:4,phase:phase),
                         placement:placement,joint:.init(name:"Shaft",axis:z,pivot:position+[offset,0,0],
                                                        ratios:rates,linear:false,bodies:[id]))
        }
        let a = try wheel(40,.zero,[1,2,0])
        let b = try wheel(20,[30,0,4],[-2,-4,0],phase:.pi/20,flipped:true)
        let mesh = try XCTUnwrap(CompoundGearCheck([a,b]).pairs.first)
        XCTAssertEqual(mesh.issues,[])
        XCTAssertEqual(mesh.actualRatio,-2)
        XCTAssertEqual(mesh.faceOverlapMM,4)
        let wrong = try wheel(20,[30.1,0,5],[-2,4,0],offset:1)
        let automatic = try CompoundGearCheck([a,wrong])
        XCTAssertTrue(automatic.pairs.isEmpty)
        XCTAssertEqual(automatic.unpaired.count,2)
        let row = try XCTUnwrap(CompoundGearCheck([a,wrong],pair:[a.id,wrong.id]).pairs.first)
        XCTAssertEqual(row.nominalCenterMM,30)
        XCTAssertEqual(row.faceOverlapMM,0)
        XCTAssertEqual(abs(try XCTUnwrap(row.phaseErrorDegrees)),9,accuracy:1e-8)
        for word in ["Steer","bore","spacing","overlap","phase"] {
            XCTAssertTrue(row.issues.contains { $0.contains(word) },word)
        }
        XCTAssertThrowsError(try CompoundGearCheck([a,b],pair:[a.id,a.id]))
        if let path = ProcessInfo.processInfo.environment["MACCAD_GEAR_CHECK_CAPTURE"] {
            let clock = try XCTUnwrap(LearningGallery.shared.example(295))
            let copy = try LearningGallery.shared.makeCopy(clock, in: temporaryFolder())
            let document = try await openDocument(at:copy)
            defer { document.cancelOperations() }
            let wheels = CompoundGearCheck.wheels(in:document.part)
            let report = try CompoundGearCheck(wheels)
            XCTAssertEqual(report.pairs.count,7)
            XCTAssertTrue(report.pairs.allSatisfy { $0.issues.isEmpty })
            try await captureHiddenPanel(GearCheckPanel(wheels:wheels).background(Color(nsColor:.windowBackgroundColor)),toPath:path)
        }
    }
}
