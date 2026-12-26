import AppKit
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ExperiencePanelTests: XCTestCase {
    // MOD-150, MOD-155. Exercise editing and switching comparisons on the
    // compact Corsa fixture. Opt into full Cardano captures only when requested.
    @MainActor func testRetargetAndCompareWithoutChangingTheSavedRig() async throws {
        let shots = ProcessInfo.processInfo.environment["MACCAD_CARDANO_SHOTS"]
        let name = shots == nil ? "369 Corsa Impact Bench.maccad" : "376 Cardano.maccad"
        let copy = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at:repoRoot.appendingPathComponent("Examples/" + name), to:copy)
        let doc = try await openDocument(at:copy)
        defer { doc.cancelOperations() }
        let first = try XCTUnwrap(doc.part.package.manifest.savedCameraViews.first)
        doc.recallCameraView(first.id)
        let original = doc.camera
        let revision = doc.part.package.manifest.revision
        let saved = try XCTUnwrap(doc.part.package.manifest.compoundMotion?.experience)
        var program = saved
        if shots == nil {
            var axis = Experience.Axis(joint:saved.axes[0].joint,lower:-80,upper:80,inertia:0.5)
            axis.motor = .init()
            axis.travel = 1
            axis.control = .init(target:10)
            axis.control?.targets = [.init(time:0.8,target:20)]
            program = .init(seconds:1,axes:[axis])
            program.cameraJoint = axis.joint
        }
        let fraction = 0.4
        try doc.presentExperience(program,fraction:fraction)
        let windowController = shots.map { _ in makeDocumentWindow(doc,attachWorkspace:true) }
        defer { windowController?.window?.orderOut(nil); windowController?.close() }
        if let window = windowController?.window {
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.appearance = NSAppearance(named:.darkAqua)
            window.setContentSize(.init(width:1540,height:960))
            window.orderBack(nil)
        }
        @MainActor func capture(_ file:String) async throws {
            guard let shots else { return }
            let folder = URL(fileURLWithPath:shots,isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let host = try XCTUnwrap(windowController?.window?.contentView)
            try await Task.sleep(for:.milliseconds(600))
            let data = try await captureLiveViewportHost(host,document:doc)
            try data.write(to:folder.appendingPathComponent(file + ".png"))
        }
        try await capture("Cardano")
        try doc.presentExperience(program,fraction:fraction,mounted:true)
        let stabilized = doc.camera
        let on = try XCTUnwrap(doc.experienceSession)
        try await capture("Lens-on")
        try doc.compareExperience(true)
        let off = try XCTUnwrap(doc.experienceSession)
        XCTAssertTrue(off.uncontrolled)
        XCTAssertEqual(off.program,program)
        XCTAssertEqual(off.fraction,fraction)
        XCTAssertNotEqual(off.run.at(fraction),on.run.at(fraction))
        XCTAssertNotEqual(doc.camera,stabilized)
        XCTAssertThrowsError(try doc.targetExperience(axis:0,target:5))
        try await capture("Lens-off")
        try doc.compareExperience(false)
        XCTAssertEqual(doc.camera,stabilized)
        if let window = windowController?.window {
            window.setContentSize(.init(width:851,height:500))
            try await capture("Compact")
        }
        XCTAssertThrowsError(try doc.commandExperience(axis:0,volts:3))
        try doc.targetExperience(axis:0,target:5)
        doc.pauseExperience()
        let changed = try XCTUnwrap(doc.experienceSession)
        XCTAssertEqual(changed.program.axes[0].control?.targets?.last,.init(time:on.run.at(fraction).time,target:5))
        XCTAssertEqual(changed.run.at(1).states[0].feedback?.target,5)
        XCTAssertNil(changed.baseline)
        doc.closeCompound()
        XCTAssertEqual(doc.camera,original)
        XCTAssertEqual(doc.part.package.manifest.compoundMotion?.experience,saved)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
    }
}
