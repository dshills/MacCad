import MacCadCore
import XCTest
import simd

@testable import MacCad

/// MOD-70
final class CamDesignerTests: XCTestCase {
    func testProfilesAndLimits() throws {
        var input = CamDesigner.Request(tracks: [.init(), .init(kind: .groove, delay: 60)])
        let d = try CamDesigner.solve(input)
        XCTAssertTrue(d.valid)
        for s in d.shapes {
            let t = s.track
            XCTAssertEqual(s.report.maxVelocityMMs, 1.5 * t.liftMM * 6 * input.rpm / t.rise, accuracy: 1e-8)
            XCTAssertEqual(s.report.maxAccelerationMMs2, 6 * t.liftMM * pow(6 * input.rpm / t.rise, 2), accuracy: 1e-8)
            for p in s.samples {
                XCTAssertEqual(simd_distance(p.pitch, p.inner), t.offset, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(p.pitch, p.outer), t.offset, accuracy: 1e-8)
                XCTAssertEqual(simd_length(p.pitch), t.pitchRadiusMM + p.liftMM, accuracy: 1e-8)
            }
            XCTAssertEqual(s.samples.first!.pitch, s.samples.last!.pitch)
        }
        input.tracks[0].rise = 20
        input.tracks[0].rollerRadiusMM = 14
        let bad = try CamDesigner.solve(input)
        XCTAssertFalse(bad.valid)
        XCTAssertLessThan(bad.shapes[0].report.minOffsetFactor, 0)
        input.tracks[0].fall = 315
        XCTAssertThrowsError(try CamDesigner.solve(input))
    }
}

extension CamDesignerTests {
    @MainActor func testRollerCamsBuildUpdateAndReopen() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var input = CamDesigner.Request(tracks: [.init(), .init(kind: .groove, delay: 60)])
        let design = try CamDesigner.solve(input)
        let revision = doc.part.package.manifest.revision
        try await CamDesigner.install(design, in: doc, revision: revision, preview: true)
        XCTAssertTrue(doc.part.active.isEmpty)
        try await CamDesigner.install(design, in: doc, revision: revision, preview: false)
        let built = doc.part.package.manifest
        XCTAssertEqual(built.bodies.count, 11)
        XCTAssertEqual(CamDesigner.read(built), input)
        let (copy, _) = try await saveAndReopenDocument(doc)
        defer { copy.cancelOperations() }
        XCTAssertEqual(CamDesigner.read(copy.part.package.manifest), input)
        input.tracks[1].delay = 20
        let edited = try CamDesigner.solve(input)
        try await CamDesigner.install(edited, in: copy, revision: copy.part.package.manifest.revision, preview: false)
        let changed = copy.part.package.manifest
        XCTAssertEqual(changed.bodies, built.bodies)
        XCTAssertEqual(CamDesigner.read(changed), input)
        let motion = try XCTUnwrap(changed.compoundMotion)
        for (i, shape) in edited.shapes.enumerated() {
            let follower = motion.joints[i + 1]
            for s in shape.samples {
                XCTAssertEqual(try XCTUnwrap(follower.displacement(at: s.degrees)), s.liftMM, accuracy: 1e-7)
            }
        }
    }
}
