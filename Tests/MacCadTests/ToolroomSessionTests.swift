import SwiftUI
import XCTest
@testable import MacCad
import MacCadSketch
import MacCadCore

final class ToolroomSessionTests: XCTestCase {
    /// MOD-91 through MOD-96. Exercise the same picked solids and presentation
    /// transition used by the viewport on the shipped, editable machine.
    @MainActor func testTorricelliControlsCutAndRestore() async throws {
        let example = try XCTUnwrap(LearningGallery.shared.example(339))
        let copy = try LearningGallery.shared.makeCopy(example, in: temporaryFolder())
        let doc = try await openDocument(at: copy)
        defer { doc.closeCompound(); doc.cancelOperations() }
        let rig = try XCTUnwrap(doc.part.package.manifest.compoundMotion)
        let drive = try XCTUnwrap(rig.toolroom)
        let original = Set(doc.visibleGeometry.map(\.id))
        let revision = doc.part.package.manifest.revision
        func pick(_ channel: ToolroomDrive.Channel) throws -> CADID {
            let binding = try XCTUnwrap(drive.bindings.first { $0.channel == channel })
            return try XCTUnwrap(rig.joints[binding.joint].bodies.first)
        }
        doc.showMachineControls()
        XCTAssertEqual(original, Set(doc.visibleGeometry.map(\.id)))
        let selector = try pick(.gear), nut = try pick(.halfNut), wheel = try pick(.carriageWheel)
        XCTAssertTrue(original.isSuperset(of: [selector,nut,wheel]))
        doc.updateToolroom { state, rig in
            try state.touch(selector, turns:nil, rig:rig)
            try state.touch(nut, turns:nil, rig:rig)
            try state.operate(.init(turns:1), drive:drive)
        }
        let direct = try XCTUnwrap(doc.toolroomSession)
        XCTAssertEqual(direct.manual.spindleTurns, 1)
        XCTAssertEqual(direct.manual.position(.carriage), 1.5, accuracy: 1e-8)
        XCTAssertEqual(rig.readout?.map { $0.value(direct.displayed) }, [44,183.5])
        XCTAssertNotEqual(original, Set(doc.visibleGeometry.map(\.id)))
        doc.updateToolroom { try $0.touch(wheel, turns:1, rig:$1) }
        XCTAssertNotNil(doc.toolroomSession?.message)
        XCTAssertEqual(doc.toolroomSession?.manual, direct.manual)
        doc.updateToolroom { state, rig in
            try state.touch(nut, turns:nil, rig:rig)
            try state.touch(wheel, turns:0.25, rig:rig)
            state.cutaway = true
        }
        let manual = try XCTUnwrap(doc.toolroomSession?.manual)
        XCTAssertEqual(manual.position(.carriage), 2.5, accuracy:1e-8)
        XCTAssertTrue(Set(doc.visibleGeometry.map(\.id)).isDisjoint(with: try XCTUnwrap(drive.covers)))
        if let path = ProcessInfo.processInfo.environment["MACCAD_TOOLROOM_CAPTURE"] {
            try await captureHiddenPanel(CompoundMotionPanel(document:doc),
                                         size:CGSize(width:1120,height:110),delay:.milliseconds(300),toPath:path)
        }
        doc.updateToolroom { next, _ in next.position = 1 }
        let frame = try XCTUnwrap(doc.toolroomSession?.frame)
        XCTAssertEqual(frame.reading.threadLengthMM, 45, accuracy:1e-8)
        XCTAssertGreaterThan(frame.reading.removedMM3, 0)
        doc.updateToolroom { next, _ in next.position = nil }
        XCTAssertEqual(doc.toolroomSession?.displayed, manual)
        XCTAssertNil(doc.toolroomSession?.frame)
        doc.closeCompound()
        XCTAssertTrue(doc.compoundPose.isEmpty)
        XCTAssertEqual(original, Set(doc.visibleGeometry.map(\.id)))
        XCTAssertEqual(revision, doc.part.package.manifest.revision)

        // Setup edits use the same preflight as MCP, including the start of
        // the cut where the carriage must reach the free end of the billet.
        if let path = ProcessInfo.processInfo.environment["MACCAD_TOOLROOM_CAPTURE"] {
            let setup = ToolroomSetup(document:doc, original:rig, revision:revision, drive:drive, profile:rig.turning)
            try await captureHiddenPanel(setup.background(Color(nsColor:.windowBackgroundColor)), toPath:path + ".setup.png")
        }
        var changed = rig
        changed.turning?.steps[1].radius = 13
        changed.turning?.threadLength = 0
        var unreachable = changed
        let index = try XCTUnwrap(drive.axes.firstIndex { $0.axis == .carriage })
        unreachable.toolroom?.axes[index].minimum = -20
        do {
            try await doc.saveToolroom(unreachable, at:revision)
            XCTFail("Expected a rejected approach")
        } catch { XCTAssertTrue(error.localizedDescription.contains("travel")) }
        try await doc.saveToolroom(changed, at:revision, preview:true)
        XCTAssertEqual(doc.part.package.manifest.compoundMotion,rig)
        try await doc.saveToolroom(changed, at:revision)
        doc.updateToolroom { next, _ in next.position = 1 }
        let edited = try XCTUnwrap(doc.toolroomSession?.frame?.reading)
        XCTAssertEqual(edited.threadLengthMM,0)
        XCTAssertEqual(edited.diameterMM,26)
        doc.closeCompound()
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.compoundMotion,rig)
    }
}
