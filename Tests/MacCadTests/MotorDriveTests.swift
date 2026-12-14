import AVFoundation
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class MotorDriveTests: XCTestCase {
    @MainActor func testNativeGearsResolveAndCarryFollowersThroughSaveAndUndo() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let byName = Dictionary(uniqueKeysWithValues: doc.part.package.manifest.bodies.map { ($0.name, $0.id) })
        let input = try XCTUnwrap(byName["Input gear"]), idler = try XCTUnwrap(byName["Idler gear"])
        let output = try XCTUnwrap(byName["Output gear"]), marker = try XCTUnwrap(byName["Output timing mark"])
        let drive = MotorDrive(rpm: 15, turns: 1, stages: [
            .init(body: input, kind: .motor, axis: .z),
            .init(body: idler, kind: .gear, axis: .z, driver: input),
            .init(body: output, kind: .gear, axis: .z, driver: idler, followers: [marker])
        ])
        let motion = try drive.resolve(in: doc.part)
        XCTAssertEqual(motion.duration, 4)
        let poses = motion.pose(at: 0.25)
        XCTAssertEqual(try XCTUnwrap(poses[idler]).angle, -.pi / 3, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(poses[marker]).angle, .pi / 4, accuracy: 1e-7)
        XCTAssertEqual(poses[output], poses[marker])
        assertXY(try XCTUnwrap(poses[output]).pivot, 60, 0)
        try doc.saveMotor(drive)
        doc.undo()
        XCTAssertNil(doc.part.package.manifest.motorDrive)
        doc.redo()
        let (reopened, _) = try await saveAndReopenDocument(doc, named: "Motor.maccad")
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.motorDrive, drive)
        let rev = reopened.part.package.manifest.revision
        reopened.beginMotor()
        reopened.positionMotor(motion, at: 0.25)
        XCTAssertEqual(reopened.motorPose, poses)
        reopened.playMotor(motion)
        XCTAssertTrue(reopened.motorPlaying)
        reopened.cancelEditing()
        XCTAssertFalse(reopened.motorPlaying)
        XCTAssertTrue(reopened.motorPose.isEmpty)
        XCTAssertEqual(reopened.part.package.manifest.revision, rev)
    }

    @MainActor func testPulleyDirectionsRackTravelAndIntermediateCollision() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 4)
        let outline = try Feature.rectSketch(Point2(20, 0), Point2(30, 10))
        let extrusion = Feature.extrude(outline.id, distance: 4)
        try await append([outline, extrusion], to: history)
        let slider = try bodyFor(extrusion.id, in: history)
        let input = MotorDrive.Stage(body: stock.id, kind: .motor, axis: .z, diameterMM: 20)
        let pulley = MotorDrive.Stage(body: slider.id, kind: .belt, axis: .z, driver: stock.id, diameterMM: 40)
        var drive = MotorDrive(rpm: 30, turns: 1, stages: [input,pulley])
        let part = history.current
        XCTAssertEqual(try drive.resolve(in: part).steps.last?.ratio, 0.5)
        drive.stages[1].kind = .crossedBelt
        XCTAssertEqual(try drive.resolve(in: part).steps.last?.ratio, -0.5)
        drive.stages[1] = .init(body: slider.id, kind: .rack, axis: .x, driver: stock.id)
        let rack = try drive.resolve(in: part)
        XCTAssertEqual(try XCTUnwrap(rack.pose(at: 0.5)[slider.id]).translation.x, 10 * .pi, accuracy: 1e-7)
        drive.stages[1] = .init(body: slider.id, kind: .feed, axis: .x, driver: stock.id, feedMM: 40, reverse: true)
        let feed = try drive.resolve(in: part)
        for fraction in [0.0, 0.5, 1.0] {
            let result = try await feed.check(at: fraction, in: part, using: geometry)
            XCTAssertTrue(result.isComplete)
            XCTAssertEqual(result.overlaps.isEmpty, fraction != 0.5)
        }
        drive.stages[0].followers = [slider.id]
        XCTAssertThrowsError(try drive.resolve(in: part))
        drive.stages[0].followers = nil
        drive.stages[1].driver = slider.id
        XCTAssertThrowsError(try drive.validate())
        drive.stages = [input]
        drive.rpm = 0
        XCTAssertThrowsError(try drive.validate())
    }

    @MainActor func testNativeTurntableMovieAndCancellationKeepDestinationSafe() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let movie = try MotionMovie(document: doc, mode: .turntable, seconds: 0.5, fps: 12)
        let url = try temporaryFolder().appendingPathComponent("Orbit.mp4")
        let original = doc.camera
        try await doc.writeMovie(movie, to: url, overwrite: false, ticket: .init())
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001)
        XCTAssertEqual(doc.camera, original)
        let previous = try Data(contentsOf: url)
        let ticket = ShopDrawingExportTicket()
        ticket.stop(.canceled)
        do {
            try await doc.writeMovie(movie, to: url, overwrite: true, ticket: ticket)
            XCTFail("Expected cancellation")
        } catch ShopDrawingExportTicket.Interruption.canceled {}
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertFalse(doc.isExporting)
    }
}
