import SwiftUI
import XCTest
@testable import MacCad
import simd
import MacCadSketch
@testable import MacCadCore

final class CompoundMotionTests: XCTestCase {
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
        let gallery = LearningGallery.shared
        let model = try XCTUnwrap(gallery.example(275))
        let package = try gallery.makeCopy(model, in: temporaryFolder())
        let manifest = try JSONDecoder().decode(PartManifest.self, from: Data(contentsOf: package.appendingPathComponent("manifest.json")))
        let rig = try XCTUnwrap(manifest.compoundMotion)
        let controls = rig.pose([0,90,-45])
        let propeller = try XCTUnwrap(manifest.bodies.first { $0.name == "Spinner" })
        let moved = try XCTUnwrap(controls[propeller.id])
        // 90° steering carries the shaft and induces 50° of spin at 20:36.
        XCTAssertEqual(moved.angle, 2 * acos(cos(Double.pi/4) * cos(Double.pi*5/36)), accuracy: 1e-8)
        XCTAssertEqual(rig.joints.filter { $0.name.hasPrefix("Trunnion") }.count, 5)
        guard let path = ProcessInfo.processInfo.environment["MACCAD_LEARNING_CAPTURE"] else { return }
        let doc = try await openDocument(at: package)
        defer { doc.cancelOperations() }
        func capture<V: View>(_ root: V, _ name: String, _ width: CGFloat, _ height: CGFloat) async throws {
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            let view = NSHostingView(rootView: root.frame(width: width, height: height))
            window.appearance = NSAppearance(named:.darkAqua)
            window.contentView = view
            defer { window.contentView = nil }
            try await Task.sleep(for: .milliseconds(220))
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to:URL(fileURLWithPath:path).appendingPathComponent(name+".png"))
        }
        let race = try XCTUnwrap(manifest.bodies.first { $0.name == "Hub race 3" })
        try await capture(DriveEngineeringView(document: doc) {}, "drive", 1030, 710)
        try await capture(PrecisionPanel(document: doc, choice: race.id) {}, "precision", 1010, 645)
        try await capture(RightAngleDriveView(document: try makeDocument(), client: MacCadMCP(application:Application())) {}, "pair", 620, 462)
        doc.showCompound(.init(angle: 60, steering: 45, pitch: -15))
        try await capture(CompoundMotionPanel(document: doc), "controls", 780, 84)
    }
}
