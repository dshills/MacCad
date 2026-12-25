import XCTest
import MacCadCore
import MacCadSketch
@testable import MacCad

/// MOD-71 · Cue timing, nested motion, protected rigs and sampled envelopes.
final class MotionSequenceTests: XCTestCase {
    func testPhasedLiftInheritsRotationAndSurvivesRoundTrip() throws {
        let a = CADID(), b = CADID()
        let rig = CompoundMotion(joints:[
            .init(name:"Drum",axis:[0,0,1],pivot:.zero,ratios:[1,0,0],linear:false,bodies:[a]),
            .init(name:"Rabbit",parent:0,axis:[0,0,1],pivot:.zero,ratios:[2,0,0],linear:true,bodies:[b],swing:3)
        ])
        let c = MotionSequence.Cue(joint:1,start:0,rise:90,hold:90,fall:90,travel:15)
        let draft = try MotionSequence.applying([c],to:rig,members:[a,b])
        XCTAssertEqual(rig.joints[1].swing,3)
        XCTAssertEqual(MotionSequence.Cue.read(draft.joints[1],index:1),c)
        XCTAssertEqual(try JSONDecoder().decode(CompoundMotion.self,from:JSONEncoder().encode(draft)),draft)
        let study = try MotionSequence.study(draft,joint:1,body:b,low:[19,-1,-1],high:[21,1,1],point:nil,rpm:10,steps:120)
        XCTAssertEqual(study.samples[30].point.y,20,accuracy:1e-9)
        XCTAssertEqual(study.samples[30].point.z,15,accuracy:1e-9)
        XCTAssertEqual(study.samples[60].point.z,15,accuracy:1e-9)
        XCTAssertEqual(study.samples.last!.point.z,0,accuracy:1e-9)
        XCTAssertGreaterThanOrEqual(study.maximum.z,16)
        let fast = try MotionSequence.study(draft,joint:1,body:b,low:[19,-1,-1],high:[21,1,1],point:nil,rpm:20,steps:120)
        XCTAssertEqual(fast.peakSpeedMMs,2*study.peakSpeedMMs,accuracy:1e-8)
        XCTAssertEqual(fast.peakAccelerationMMs2,4*study.peakAccelerationMMs2,accuracy:1e-8)
    }

    @MainActor func testFollowerRetimingRecutsRecognizableCamSet() async throws {
        let (doc, _) = try await openExampleDocument("317 Doppio Camshaft")
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        let rig = try XCTUnwrap(before.compoundMotion)
        let cue = MotionSequence.Cue(joint:2,start:20,rise:100,hold:60,fall:120,travel:12)
        let draft = try MotionSequence.applying([cue],to:rig,members:Set(doc.part.assembledBodies.map(\.id)))
        try await MotionSequence.save(draft,in:doc,at:before.revision,preview:true)
        XCTAssertEqual(doc.part.package.manifest.revision,before.revision)
        XCTAssertEqual(CamDesigner.read(doc.part.package.manifest)?.tracks[1].delay,60)
        try await MotionSequence.save(draft,in:doc,at:before.revision,preview:false)
        XCTAssertEqual(CamDesigner.read(doc.part.package.manifest)?.tracks[1].delay,20)
        XCTAssertEqual(doc.part.package.manifest.compoundMotion, draft)
    }

    @MainActor func testFailedSaveReopensTheStagedTiming() async throws {
        let (doc, _) = try await openExampleDocument("317 Doppio Camshaft")
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        doc.openMotionSequence()
        let rig = try XCTUnwrap(doc.sequenceDraft)
        // A generated cam cannot push its follower inward.
        let cue = MotionSequence.Cue(joint:2,travel:-12)
        let staged = try MotionSequence.applying([cue],to:rig,members:Set(doc.part.assembledBodies.map(\.id)))
        doc.sequenceDraft = staged
        do {
            try await doc.saveMotionSequence(staged,at:before.revision)
            XCTFail("Expected the cam to reject a negative lift.")
        } catch {}
        XCTAssertEqual(doc.sequenceDraft,staged)
        XCTAssertNotNil(doc.compoundState)
        XCTAssertEqual(doc.part.package.manifest,before)
        doc.closeCompound()
    }

    func testRejectsOverrunDuplicateEditsAndIndexedParents() throws {
        let id = CADID()
        var r = CompoundMotion(joints:[.init(name:"Wheel",axis:[0,1,0],pivot:.zero,ratios:[1,0,0],linear:false,bodies:[id])])
        let c = MotionSequence.Cue(joint:0,start:0,rise:180,hold:0,fall:180,travel:-35)
        XCTAssertEqual(try c.keys().count,3)
        XCTAssertThrowsError(try MotionSequence.applying([c,c],to:r,members:[id]))
        XCTAssertThrowsError(try MotionSequence.Cue(joint:0,start:260).keys())
        XCTAssertThrowsError(try MotionSequence.Cue(joint:0,travel:.nan).keys())
        r.joints[0].stepDegrees = 90
        XCTAssertThrowsError(try MotionSequence.applying([c],to:r,members:[id]))
    }
}
