import SwiftUI
import XCTest
@testable import MacCad
import MacCadCore
import MacCadSketch

final class RobotPlaybackTests: XCTestCase {
    /// MOD-99. A service loop changes shape, never cut length, during a cycle.
    @MainActor func testAutomaticLineAndRendererFollowTerminal() async throws {
        let example = try XCTUnwrap(LearningGallery.shared.example(343))
        let copy = try LearningGallery.shared.makeCopy(example, in: temporaryFolder())
        let doc = try await openDocument(at:copy)
        defer { doc.closeRobot(); doc.cancelOperations() }
        doc.openRobot()
        let start = try XCTUnwrap(doc.robotPlayback)
        let before = try XCTUnwrap(start.services.first)
        doc.changeRobot { try $0.seek(1.8) }
        let end = try XCTUnwrap(doc.robotPlayback)
        let after = try XCTUnwrap(end.services.first)
        XCTAssertEqual(before.lengthMM,after.lengthMM,accuracy:0.01)
        XCTAssertNotEqual(before.points,after.points)
        let scene = try XCTUnwrap(FlexibleScene(doc.part, robot:end))
        XCTAssertEqual(scene.services.first?.points,after.points)
        var surface = FlexibleSurface()
        surface.append(path:after.points,size:2)
        XCTAssertFalse(surface.indices.isEmpty)
        XCTAssertTrue(surface.vertices.allSatisfy { $0.position.x.isFinite && $0.normal.x.isFinite })
        doc.closeRobot()
        XCTAssertTrue(doc.viewportMotion.isEmpty)
    }

    @MainActor func testLeavingAPlannedPathRestoresTheCycleTrail() async throws {
        let example = try XCTUnwrap(LearningGallery.shared.example(343))
        let copy = try LearningGallery.shared.makeCopy(example, in: temporaryFolder())
        let doc = try await openDocument(at:copy)
        defer { doc.closeRobot(); doc.cancelOperations() }
        doc.openRobot()
        let start = try XCTUnwrap(doc.robotPlayback)
        var state = start
        state.trail = []
        state.path = try JSONDecoder().decode(RobotKinematics.Path.self,
                                              from:Data(#"{"waypoints":[],"poses":[],"detour":false}"#.utf8))
        try state.seek(start.frame.seconds)
        XCTAssertNil(state.path)
        XCTAssertEqual(state.trail.map(\.tip),start.trail.map(\.tip))
        XCTAssertEqual(state.services.map(\.lengthMM),start.services.map(\.lengthMM))
    }

    @MainActor func testRemovedRowBindingNeitherTrapsNorWrites() throws {
        final class Rows: @unchecked Sendable { var values = [1.0, 2.0] }
        let rows = Rows()
        let list = Binding<[Double]>(get: { rows.values }, set: { rows.values = $0 })
        let last = try XCTUnwrap(list.safeItem(1))
        last.wrappedValue = 3
        XCTAssertEqual(rows.values, [1, 3])
        rows.values.removeFirst()
        XCTAssertEqual(last.wrappedValue, 2)
        last.wrappedValue = 9
        XCTAssertEqual(rows.values, [3])
        XCTAssertNil(list.safeItem(1))
    }

    /// MOD-97/98/100…102. Read the bundled program, scrub it both ways and
    /// ensure the visible solid receives the same transform as the reported load.
    @MainActor func testVoltaPreviewRestoresTheModelAndSupportsReverseSeeking() async throws {
        let example = try XCTUnwrap(LearningGallery.shared.example(346))
        let copy = try LearningGallery.shared.makeCopy(example, in:temporaryFolder())
        let doc = try await openDocument(at:copy)
        defer { doc.closeRobot(); doc.cancelOperations() }
        let revision = doc.part.package.manifest.revision
        doc.openRobot()
        let start = try XCTUnwrap(doc.robotPlayback)
        let load = try XCTUnwrap(start.cell.loads.first)
        let id = try XCTUnwrap(load.bodies.first)
        XCTAssertEqual(start.cell.steps.count,32)
        XCTAssertFalse(doc.canStartFeature)
        doc.changeRobot { try $0.seek(20.3) }
        let final = try XCTUnwrap(doc.robotPlayback)
        XCTAssertEqual(final.frame.centers[0].y,-570,accuracy:0.001)
        XCTAssertEqual(try XCTUnwrap(doc.viewportMotion[id]).translation.y,-570,accuracy:0.001)
        XCTAssertEqual(final.gaps.count,6)
        doc.changeRobot { try $0.seek(4.2) }
        XCTAssertEqual(doc.robotPlayback?.frame.carriers,[5])
        if let path = ProcessInfo.processInfo.environment["MACCAD_ROBOT_CAPTURE"] {
            try await captureHiddenPanel(RobotPanel(document:doc).background(Color(nsColor:.windowBackgroundColor)),
                                         size:CGSize(width:1050,height:122),toPath:path)
        }
        doc.closeRobot()
        XCTAssertTrue(doc.viewportMotion.isEmpty)
        XCTAssertTrue(doc.canStartFeature)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
    }
}
