import Foundation
import MacCadCore
import MacCadSketch
import simd

/// A cartridge is a prefix of ordinary editable spatial sketches and lofts.
/// Reprogramming rewrites that prefix only, preserving casework and body IDs.
enum InstrumentBuilder {
    typealias Program = MechanicalScore.Program
    typealias Note = MechanicalScore.Note
    typealias V = SIMD3<Double>

    static func study(_ voice: MechanicalScore.Voice = .marble) -> Program {
        let scale=[60,62,64,65,67,69,71,72]
        let phrase=[0,2,4,7,5,4,2,1,0,3,5,7,6,4,2,0]
        return Program(voice:voice,steps:32,bpm:120,gravity:9810,restitution:0.4,dropMM:68,
            notes:phrase.enumerated().map {Note(step:$0.offset*2,pitch:scale[$0.element],velocity:$0.offset%4==0 ? 114:83)},pitches:scale)
    }

    struct Resonator: Encodable {
        let pitch:Int
        let hz, lengthMM, thicknessMM:Double
        let kind:MechanicalAcoustics.Kind
        let material:MechanicalAcoustics.Material
        init(_ pitch:Int, _ voice:MechanicalScore.Voice) {
            self.pitch=pitch
            kind=voice == .hammer ? .bell : (voice == .comb ? .tine : .bar)
            material=kind == .bell ? .bronze : (kind == .bar ? .maple : .steel)
            thicknessMM=voice == .hammer ? 0.95 : (voice == .comb ? 1.4:0.58)
            let frequency=440*pow(2,Double(pitch-69)/12)
            lengthMM=MechanicalAcoustics.lengthMM(hz:frequency,thicknessMM:thicknessMM,kind:kind,material:material)
            hz=MechanicalAcoustics.frequencyHz(lengthMM:lengthMM,thicknessMM:thicknessMM,kind:kind,material:material)
        }
    }
    static func audio(_ p:Program, seconds: Double, turns:Double = 1) throws -> Data {
        guard turns.isFinite, turns != 0, abs(turns)<=20 else {throw MCPFailure("Choose a nonzero number of turns up to 20.")}
        var strikes=[MechanicalAcoustics.Strike]()
        let weight=p.voice == .marble ? min(1,p.impactSpeed/1200) : 0.94
        for n in p.notes {
            let r=Resonator(n.pitch,p.voice)
            let phase=p.strike(n)/p.seconds
            var t=turns>0 ? phase : 1-phase
            while t < abs(turns) {
                let onset=t*seconds/abs(turns)
                strikes.append(.init(seconds:onset,hz:r.hz,strength:weight*Double(n.velocity)/127,kind:r.kind,material:r.material))
                t+=1
            }
        }
        return try MechanicalAcoustics.wav(strikes:strikes.sorted{$0.seconds<$1.seconds},duration:seconds)
    }

    struct Event:Encodable {
        let step,pitch,velocity:Int
        let contactSeconds,strikeSeconds,impactMMPerSecond,frequencyHz,pinDegrees:Double
        let centerMM:V?
    }
    static func events(_ p:Program,at t:Double) -> [Event] {
        p.notes.map { n in
            Event(step:n.step,pitch:n.pitch,velocity:n.velocity,contactSeconds:p.contact(n),strikeSeconds:p.strike(n),
                  impactMMPerSecond:p.impactSpeed,frequencyHz:Resonator(n.pitch,p.voice).hz,
                  pinDegrees:p.pinAngle(n)*180/Double.pi,centerMM:p.voice == .marble ? p.ball(n,time:t):nil)
        }
    }

    struct Report: Encodable {
        let notes,voices:Int
        let seconds, rpm, transitSeconds, minPinGapMM, peakImpactMMPerSecond:Double
        let averageLiftNM, spinUpSeconds, energyJ:Double
        let ballClearance: Program.Clearance?
        let resonators:[Resonator]
    }

    static func report(_ p:Program) throws -> Report {
        let clearance = try p.validate()
        let lanes=Dictionary(grouping:p.notes,by:\.pitch)
        var gap=Double.pi
        for lane in lanes.values where lane.count>1 {
            let times=lane.map(p.beat).sorted()
            for (a,b) in zip(times,times.dropFirst()+[times[0]+p.seconds]) {gap=min(gap,(b-a)*p.omega)}
        }
        // 8 mm steel balls. Estimate mean hoisting torque at one turn/cycle.
        let ballKG=4*Double.pi*pow(0.004,3)*7850/3
        let work=p.voice == .marble ? Double(p.notes.count)*ballKG*p.gravity/1000*(p.axisZ+54-31)/1000:0
        let load=work/(2 * .pi)
        let spin=DynamicDrive.step(startRadS:0,seconds:1,inertiaKgM2:0.002,torqueNM:0.25,frictionNM:0.01+load)
        guard spin.speedRadS>0 else {throw MCPFailure("Reduce the number of marbles or the lift height.")}
        return Report(notes:p.notes.count,voices:p.pitches.count,seconds:p.seconds,rpm:60/p.seconds,transitSeconds:p.flight,
                      minPinGapMM:2*Program.barrelRadius*sin(gap/2)-2.2,peakImpactMMPerSecond:p.impactSpeed,
                      averageLiftNM:load,spinUpSeconds:p.omega/spin.speedRadS,energyJ:work,
                      ballClearance:clearance,resonators:p.pitches.map{Resonator($0,p.voice)})
    }

    @MainActor static func install(_ p:Program, in doc:SceneDocument, revision:UInt64, preview:Bool) async throws -> MechanicalScore {
        try p.validate()
        var package=doc.part.package
        let old=package.manifest.compoundMotion?.mechanicalScore
        let fresh=package.manifest.features.isEmpty
        guard doc.canStartFeature, revision == package.manifest.revision,
              fresh ? package.manifest.compoundMotion==nil : old != nil else {
            throw MCPFailure("Start in a blank part or open an existing pinned cylinder. Close playback before editing.")
        }
        if let old {
            guard old.program.voice==p.voice, old.program.pitches==p.pitches, old.program.dropMM==p.dropMM else {
                throw MCPFailure("Keep the installed voice, key set and frame height, or build a new instrument.")
            }
        }
        let z=p.axisZ, half=Double(p.pitches.count)*9+5
        var paths=[Feature](), records=[BodyRecord]()
        var keys=[CADID](), gates=[CADID](), pins=[CADID](), balls=[CADID]()
        let oldCount=old.map {2*(2+$0.keys.count*2+$0.pins.count+$0.balls.count)} ?? 0
        let original=Array(package.manifest.features.prefix(oldCount))
        guard original.count==oldCount else {throw MCPFailure("The cartridge has been shortened. Restore the original instrument features.")}
        // Check the entire prefix, including pins that are about to disappear.
        // An inserted or reordered feature must never be silently discarded.
        var slots=[CADID:Int]()
        for k in stride(from:1,to:original.count,by:2) {
            let path=original[k-1], solid=original[k]
            guard case .spatial(.path)=path.parameters, case .spatial(.loft)=solid.parameters,
                  solid.enabled, path.enabled, solid.expressions.isEmpty, path.expressions.isEmpty,
                  solid.inputs == [.featureSource(path.id)], solid.outputs.count==1,
                  slots.updateValue(k,forKey:solid.outputs[0].bodyId)==nil else {
                throw MCPFailure("Restore the original cartridge features before replacing pins.")
            }
        }
        if let old {
            let driven=Set(old.gates+old.keys+old.pins+old.balls)
            guard let rig=package.manifest.compoundMotion, rig.joints.count>=3,
                  let drum=original[1].outputs.first, let wheel=original[3].outputs.first,
                  rig.joints[0].bodies.contains(drum.bodyId), rig.joints[1].bodies.contains(wheel.bodyId),
                  Set(slots.keys)==driven.union([drum.bodyId,wheel.bodyId]) else {
                throw MCPFailure("Restore the original cylinder, lift shaft and cartridge before editing.")
            }
        }
        let priorRecords=Dictionary(uniqueKeysWithValues:package.manifest.bodies.map{($0.id,$0)})
        func rod(_ title:String,_ a:V,_ b:V,_ shape:SpatialLoft,_ finish:BodyAppearancePreset, retain:CADID? = nil) throws -> CADID {
            let path=SpatialSketch([.init(a),.init(b)],smooth:false)
            let body=retain ?? CADID()
            let slot=slots[body]
            let pathID=slot.map{original[$0-1].id} ?? CADID()
            let solidID=slot.map{original[$0].id} ?? CADID()
            paths.append(Feature(.spatial(.path(path)),inputs:[],name:title+" axis",id:pathID))
            paths.append(Feature(.spatial(.loft(shape)),inputs:[.featureSource(pathID)],name:title,id:solidID,
                                 outputs:[.init(body,.create,"spatial/\(solidID)")]))
            records.append(priorRecords[body] ?? BodyRecord(id:body,name:title,appearance:finish))
            return body
        }
        let oldDrum=original.indices.contains(1) ? original[1].outputs.first?.bodyId:nil
        let oldWheel=original.indices.contains(3) ? original[3].outputs.first?.bodyId:nil
        let drum=try rod("Pinned barrel",[-half,0,z],[half,0,z],.init(width:54,wall:2),.turnedBrass,retain:oldDrum)
        let wheel=try rod("Lift shaft",[-half-12,70,45],[half+12,70,45],.init(width:10),.turnedSteel,retain:oldWheel)
        for (i,midi) in p.pitches.enumerated() {
            let x=p.x(midi), r=Resonator(midi,p.voice), l=r.lengthMM
            let name="Pitch \(midi)"
            let gate:CADID, key:CADID
            switch p.voice {
            case .hammer:
                gate=try rod("Hammer \(midi)",[x,-32,111],[x,-78,111],.init(width:8),.pianoWalnut,retain:old?.gates[i])
                let outer=l+r.thicknessMM
                key=try rod(name,[x-6,-66,76-outer/2],[x+6,-66,76-outer/2],.init(width:outer,wall:r.thicknessMM),.satinBronze,retain:old?.keys[i])
            case .comb,.marble:
                gate=try rod("Feeler \(midi)",[x,p.voice == .marble ? -37 : -42,z],[x,-32,z],.init(width:3.8),.polishedSteel,retain:old?.gates[i])
                let comb=p.voice == .comb, end=comb ? -42 : -85+l
                let level=(comb ? z:76)-r.thicknessMM/2
                key=try rod(name,[x,end-l,level],[x,end,level],
                            .init(profile:.rectangle,width:comb ? 8:14,height:r.thicknessMM,up:[1,0,0]),
                            comb ? .hairlineSilver:.oak,retain:old?.keys[i])
            }
            gates.append(gate); keys.append(key)
        }
        let curves=(1..<10).map { i -> SpatialLoft.Control in
            let a=Double(i)*Double.pi/10
            return .init(fraction:(1-cos(a))/2,scale:12*sin(a))
        }
        var priorNotes=[SIMD2<Int>:Int]()
        for (i,n) in (old?.program.notes ?? []).enumerated() { priorNotes[SIMD2(n.step,n.pitch)]=i }
        for (i,n) in p.notes.enumerated() {
            let prev=priorNotes[SIMD2(n.step,n.pitch)]
            let pin=try rod("Pin \(n.step+1) • \(n.pitch)",p.pinPoint(n,radius:27),p.pinPoint(n,radius:30),
                            .init(width:2.2),.satinSteel,retain:prev.flatMap{old?.pins[$0]})
            pins.append(pin)
            if p.voice == .marble {
                let at=p.ball(n,time:0), r=V(0,0,4)
                balls.append(try rod("Marble \(i+1)",at-r,at+r,.init(width:8.0/12,controls:curves),
                                     [.polishedChrome,.garnetMetallic,.polishedGold,.cobaltMetallic][i%4],retain:prev.flatMap{old?.balls[$0]}))
            }
        }
        let headIDs=Set(slots.keys)
        package.manifest.features.replaceSubrange(0..<oldCount,with:paths)
        package.manifest.bodies.removeAll{headIDs.contains($0.id)}
        package.manifest.bodies.insert(contentsOf:records,at:0)
        var rig=package.manifest.compoundMotion ?? CompoundMotion(joints:[
            .init(name:"Cylinder",axis:[1,0,0],pivot:[0,0,z],ratios:[1,0,0],linear:false,bodies:[]),
            .init(name:"Elevator",axis:[1,0,0],pivot:[0,70,45],ratios:[1,0,0],linear:false,bodies:[]),
            .init(name:"Contact",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[])
        ])
        guard rig.joints.count>=3 else {throw MCPFailure("Restore the barrel, elevator and follower groups.")}
        for i in rig.joints.indices {rig.joints[i].bodies.removeAll{headIDs.contains($0)}}
        rig.joints[0].bodies += [drum]+pins
        rig.joints[1].bodies += [wheel]
        rig.joints[2].bodies += keys+gates+balls
        let score=MechanicalScore(program:p,pins:pins,balls:balls,gates:gates,keys:keys)
        rig.mechanicalScore=score
        try rig.validate(members:Set(package.manifest.bodies.map(\.id)))
        package.manifest.compoundMotion=rig
        let required=Set(paths.map(\.id))
        let protected=Set(doc.part.package.manifest.features.dropFirst(oldCount).filter{doc.part.states[$0.id] == .valid}.map(\.id))
        _=try await doc.evaluateMCPModel(at:revision,preview:preview) { history in
            let candidate=try await history.prepare(package)
            let part=candidate.result
            guard required.union(protected).allSatisfy({part.states[$0] == .valid}) else {
                throw MCPFailure("A pin, resonator or dependent feature cannot rebuild. Check the spacing or restore the original attachments.")
            }
            return candidate
        }
        if fresh && !preview {doc.fit()}
        return score
    }
}
