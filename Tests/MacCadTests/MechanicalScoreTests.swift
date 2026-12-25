import XCTest
import MacCadCore
import MacCadSketch
import simd
@testable import MacCad

final class MechanicalScoreTests: XCTestCase {
    // MOD-86. Check pin contact on the rim independently of beat scheduling.
    func testContactAndFreeFall() throws {
        for voice in MechanicalScore.Voice.allCases {
            var p=InstrumentBuilder.study(voice)
            p.bpm=135
            try p.validate()
            for n in p.notes {
                let t=p.contact(n)
                let d=simd_distance(p.pinPoint(n,radius:30,time:t),[p.x(n.pitch),-32,p.axisZ])
                XCTAssertEqual(d,3,accuracy:1e-8)
                XCTAssertEqual(p.strike(n),p.beat(n),accuracy:1e-8)
                if voice == .marble {
                    XCTAssertEqual(p.ball(n,time:p.beat(n)).z,80,accuracy:1e-6)
                    let apex=p.ball(n,time:p.beat(n)+p.rebound/2)
                    XCTAssertEqual(apex.z-80,p.restitution*p.restitution*p.dropMM,accuracy:1e-6)
                    XCTAssertLessThan(simd_distance(p.ball(n,time:0),p.ball(n,time:p.seconds)),1e-7)
                }
            }
        }
    }

    // MOD-88. Running status, malformed data and cyclic reset.
    func testMidiAndPinSpacing() throws {
        var p=InstrumentBuilder.study(.marble)
        let file=try BarrelMIDI.write(p)
        let back=try BarrelMIDI.read(file,voice:.marble)
        XCTAssertEqual(back.notes,p.notes)
        XCTAssertEqual(back.steps,p.steps)
        for bpm in [36.0,210.0] {
            var limit=p
            limit.bpm=bpm
            XCTAssertEqual(try BarrelMIDI.read(BarrelMIDI.write(limit),voice:.marble).bpm,bpm)
        }
        var physical=p
        physical.gravity=9000; physical.restitution=0.5; physical.dropMM=70
        physical.steps=8; physical.bpm=100; physical.notes=[p.notes[0]]; physical.pitches.append(74)
        let merged=try BarrelMIDI.merge(file,into:physical,keepingPitches:true)
        XCTAssertEqual([merged.gravity,merged.restitution,merged.dropMM],[9000,0.5,70])
        XCTAssertEqual(merged.pitches,physical.pitches)
        XCTAssertEqual(merged.notes,p.notes); XCTAssertEqual(merged.steps,p.steps); XCTAssertEqual(merged.bpm,p.bpm)
        XCTAssertEqual(try BarrelMIDI.merge(file,into:physical,keepingPitches:false).pitches,back.pitches)
        XCTAssertThrowsError(try BarrelMIDI.read(file.dropLast(),voice:.comb))
        let bytes:[UInt8]=[77,84,104,100,0,0,0,6,0,0,0,1,0,96,77,84,114,107,0,0,0,11,0,144,60,100,48,64,100,0,255,47,0]
        XCTAssertEqual(try BarrelMIDI.read(Data(bytes),voice:.comb).notes.map(\.pitch),[60,64])
        p.notes.removeLast() // isolate the gap across the cylinder seam
        p.notes.append(.init(step:31,pitch:60))
        XCTAssertNoThrow(try p.validate()) // 250 ms, just over the reset time
        p.bpm=140
        XCTAssertThrowsError(try p.validate())
        p.notes.removeLast()
        p.notes.append(p.notes[0])
        XCTAssertThrowsError(try p.validate())
    }

    func testHammerMustReturnAcrossLoopBoundary() throws {
        var p=InstrumentBuilder.study(.hammer)
        p.notes=[.init(step:0,pitch:60),.init(step:31,pitch:60)]
        // 250 ms clears the pin, but the hammer takes 253 ms to return.
        XCTAssertThrowsError(try p.validate())
        p.bpm=115
        try p.validate()
    }

    // MOD-86. A pin gap can pass the follower test while its balls
    // collide on a slower return rail. Include the wraparound pair.
    func testContinuousReturnClearance() throws {
        var p=InstrumentBuilder.study(.marble)
        p.steps=64
        p.notes=[.init(step:0,pitch:60),.init(step:62,pitch:60)]
        try p.validate()
        let margin=try XCTUnwrap(p.clearance())
        XCTAssertGreaterThan(margin.lowerBoundMM,0)
        var sampled=Double.infinity
        for i in 0..<8000 {
            let t=p.seconds*Double(i)/8000
            sampled=min(sampled,simd_distance(p.ball(p.notes[0],time:t),p.ball(p.notes[1],time:t))-8)
        }
        XCTAssertLessThanOrEqual(margin.lowerBoundMM,sampled+1e-7)
        XCTAssertEqual(margin.lowerBoundMM,sampled,accuracy:0.03)
        p.steps=96
        p.bpm=100
        p.notes[1].step=94
        XCTAssertLessThan(try XCTUnwrap(p.clearance()).lowerBoundMM,margin.lowerBoundMM)
        p.notes[1].pitch=64
        XCTAssertNil(p.clearance())
    }

    // MOD-89. The discrete events and PCM samples share a timebase.
    func testWaveMatchesRenderedBeats() throws {
        var p=InstrumentBuilder.study(.hammer)
        p.notes=[p.notes[4]]
        let wav=try InstrumentBuilder.audio(p,seconds:4)
        let at=Int(p.beat(p.notes[0])/p.seconds*4*48000)*2+44
        XCTAssertTrue(wav[44..<at].allSatisfy{$0==0})
        XCTAssertTrue(wav[at..<at+500].contains{$0 != 0})
    }

    @MainActor func testCartridgeEdit() async throws {
        let doc=try makeDocument()
        defer {doc.cancelOperations()}
        var p=InstrumentBuilder.study()
        p.notes=Array(p.notes.prefix(4));p.pitches=[60,64,67,72]
        let rev=doc.part.package.manifest.revision
        let a=try await InstrumentBuilder.install(p,in:doc,revision:rev,preview:false)
        let rig=try XCTUnwrap(doc.part.package.manifest.compoundMotion)
        XCTAssertEqual(doc.part.visibleBodies.count,18)
        let t=p.strike(p.notes[0])
        let pos=try XCTUnwrap(rig.pose([t*360/p.seconds,0,0])[a.balls[0]])
        XCTAssertEqual(pos.translation.z+p.ball(p.notes[0],time:0).z,80,accuracy:1e-6)
        var connected=try doc.connectedSession(.init(declared:true))
        connected.move(t*360/p.seconds)
        let follower=try XCTUnwrap(connected.pose(rig)[a.balls[0]])
        XCTAssertEqual(follower.translation.z,pos.translation.z,accuracy:1e-6)
        p.notes.removeLast()
        let b=try await InstrumentBuilder.install(p,in:doc,revision:doc.part.package.manifest.revision,preview:false)
        XCTAssertEqual(b.keys,a.keys)
        XCTAssertEqual(b.pins,Array(a.pins.dropLast()))
        XCTAssertEqual(doc.part.visibleBodies.count,16)
        XCTAssertEqual(try JSONDecoder().decode(CompoundMotion.self,from:JSONEncoder().encode(rig)),rig)

        // An extra user feature in the last (soon-to-be removed) pair must survive.
        var edited=doc.part.package
        let extra=Feature(edited.manifest.features[0].parameters,inputs:[],name:"Custom path")
        edited.manifest.features.insert(extra,at:edited.manifest.features.count-2)
        let custom=try await openDocument(copyOf:edited)
        defer {custom.cancelOperations()}
        let revision=custom.part.package.manifest.revision
        p.notes.removeLast()
        do {
            _=try await InstrumentBuilder.install(p,in:custom,revision:revision,preview:false)
            XCTFail("A modified cartridge was overwritten")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("cartridge"))
        }
        XCTAssertEqual(custom.part.package.manifest.revision,revision)
        XCTAssertTrue(custom.part.package.manifest.features.contains{$0.id==extra.id})
    }
}
