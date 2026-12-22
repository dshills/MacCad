import Foundation
import MacCadSketch
import simd

/// MOD-86/88. One turn of a punched barrel. Units are mm, s and radians.
/// A pin sweeps through a circular follower's contact envelope. The release
/// precedes the beat by the time of flight, even across the seam of the drum.
public struct MechanicalScore: Codable, Equatable, Sendable {
    public enum Voice: String, Codable, CaseIterable, Sendable { case marble, hammer, comb }
    public struct Note: Codable, Equatable, Sendable {
        public var step, pitch, velocity: Int
        public init(step: Int, pitch: Int, velocity: Int = 88) {
            self.step=step; self.pitch=pitch; self.velocity=velocity
        }
    }
    public struct Program: Codable, Equatable, Sendable {
        public var voice: Voice
        public var steps: Int
        public var bpm, gravity, restitution, dropMM: Double
        public var notes: [Note]
        public var pitches: [Int]
        public init(voice: Voice, steps: Int, bpm: Double, gravity: Double, restitution: Double,
                    dropMM: Double, notes: [Note], pitches: [Int]) {
            self.voice=voice; self.steps=steps; self.bpm=bpm; self.gravity=gravity
            self.restitution=restitution; self.dropMM=dropMM; self.notes=notes; self.pitches=pitches
        }
        public var seconds: Double { 30 * Double(steps) / bpm } // eighth-note grid
        public var omega: Double { 2 * .pi / seconds }
        public var axisZ: Double { 80 + dropMM }
        public static let barrelRadius=27.0, pinTip=30.0, follower=32.0
        public var halfContact: Double {
            // Cosine rule for the 1.1 mm pin nose against a 1.9 mm follower.
            let r=Self.pinTip, d=Self.follower
            return acos((r*r+d*d-9)/(2*r*d))
        }
        public var flight: Double {
            switch voice {
            case .marble: sqrt(2 * dropMM / gravity)
            case .hammer: hammerAngle / hammerSpeed
            case .comb: 0
            }
        }
        public var rebound: Double { voice == .marble ? 2 * restitution * flight : 0 }
        public var impactSpeed: Double {
            switch voice {
            case .marble: gravity * flight
            case .hammer: 46 * hammerSpeed * cos(hammerAngle)
            case .comb: Self.pinTip * omega
            }
        }
        public var hammerSpeed: Double { 7.2 }
        private var hammerReturn: Double { 0.15 }
        public var hammerAngle: Double { asin(31.0/46) }
        public func x(_ pitch: Int) -> Double { (Double(pitches.firstIndex(of:pitch) ?? 0) - Double(pitches.count-1)/2)*18 }
        public func beat(_ n: Note) -> Double { (Double(n.step)+0.5)*seconds/Double(steps) }
        public func pinAngle(_ n: Note) -> Double {
            (voice == .comb ? halfContact : -halfContact) - (beat(n)-flight)*omega
        }
        public func pinPoint(_ n: Note, radius: Double, time: Double = 0) -> SIMD3<Double> {
            let a=pinAngle(n)+time*omega
            return [x(n.pitch),-radius*cos(a),axisZ-radius*sin(a)]
        }
        public func wrap(_ t: Double) -> Double {
            let r=t.truncatingRemainder(dividingBy:seconds)
            return r < 0 ? r+seconds : r
        }
        public func contact(_ n: Note) -> Double {
            wrap(((voice == .comb ? halfContact : -halfContact)-pinAngle(n))/omega)
        }
        public func strike(_ n: Note) -> Double { wrap(contact(n)+flight) }
        @discardableResult public func validate() throws -> Clearance? {
            guard (8...96).contains(steps), (36...210).contains(bpm), (2...60).contains(seconds),
                  (3000...20000).contains(gravity), (0.16...0.72).contains(restitution),
                  (55...92).contains(dropMM), (1...20).contains(pitches.count), pitches == pitches.sorted(),
                  pitches.allSatisfy({ (48...96).contains($0) }), Set(pitches).count == pitches.count,
                  (1...192).contains(notes.count) else {
                throw ModelInputError("Choose 8–96 steps, 36–210 bpm, 2–60 seconds, 1–20 distinct sorted MIDI pitches (48–96) and 1–192 pins. Check gravity, drop and rebound.")
            }
            for note in notes {
                guard (0..<steps).contains(note.step), pitches.contains(note.pitch), (1...127).contains(note.velocity) else {
                    throw ModelInputError("Check step \(note.step), velocity and pitch \(note.pitch) against the cylinder.")
                }
            }
            for (pitch,row) in Dictionary(grouping:notes,by:\.pitch) {
                let times=row.map(beat).sorted()
                let gaps=zip(times,times.dropFirst()+[times[0]+seconds])
                let minimum=max(2*halfContact/omega, flight + (voice == .hammer ? hammerReturn : rebound+0.035))
                for (a,b) in gaps where b-a < minimum {
                    throw ModelInputError("Pitch \(pitch) repeats before its follower resets. Leave \(Int(ceil(minimum*Double(steps)/seconds))) steps between pins or slow the cylinder.")
                }
            }
            let margin = clearance()
            if let risk=margin, risk.lowerBoundMM <= 0 {
                throw ModelInputError("Marbles may collide on pitch \(risk.pitch) at steps \(risk.firstStep+1) and \(risk.secondStep+1). Spread the pins or use a shorter loop.")
            }
            return margin
        }

        /// Ballistic drop, Newtonian rebound, then positive collection into a
        /// pocket on the return conveyor. Each pin has its own circulating ball.
        public func ball(_ note: Note, time: Double) -> SIMD3<Double> {
            trajectory.position(lane:x(note.pitch), elapsed:wrap(time-contact(note)))
        }

        // Construct once per pose or sweep, shared by all lanes and time samples.
        fileprivate var trajectory: Trajectory { Trajectory(self) }
        fileprivate struct Trajectory {
            let rail: [SIMD2<Double>], lengths: [Double]
            let z, gravity, flight, rebound, velocity, returnTime, length: Double
            init(_ p: Program) {
                z=p.axisZ; gravity=p.gravity; flight=p.flight; rebound=p.rebound
                velocity=p.impactSpeed*p.restitution
                returnTime=p.seconds-flight-rebound
                let top=z+54
                rail = [[-90,80],[-100,64],[-100,41],[-86,31],[68,31],[82,45],
                        [82,top-12],[70,top],[-30,top],[-42,top-12],[-42,z]]
                lengths=zip(rail,rail.dropFirst()).map { simd_distance($0,$1) }
                length=lengths.reduce(0,+)
            }

            func position(lane:Double, elapsed t:Double) -> SIMD3<Double> {
                if t < flight { return [lane,-42-20*t/flight,z-gravity*t*t/2] }
                let b=t-flight
                if b < rebound { return [lane,-62-28*b/rebound,80+velocity*b-gravity*b*b/2] }
                var d=(b-rebound)/returnTime*length
                for i in lengths.indices {
                    if d <= lengths[i] {
                        let p=rail[i]+(rail[i+1]-rail[i])*(d/lengths[i])
                        return [lane,p.x,p.y]
                    }
                    d-=lengths[i]
                }
                return [lane,-42,z]
            }
        }
        /// Lower bound for the worst same-lane surface gap over a full revolution.
        /// All lanes share one path. Only distinct cyclic offsets need a sweep.
        public struct Clearance: Encodable, Sendable {
            public let pitch, firstStep, secondStep: Int
            public let lowerBoundMM: Double
        }
        public func clearance() -> Clearance? {
            guard voice == .marble else {return nil}
            let path=trajectory
            let scale=path.returnTime/path.length
            var times=[0.0,flight,flight+rebound]
            for length in path.lengths.dropLast() {times.append(times.last!+length*scale)}
            var seen=Set<Int>(), result:Clearance?
            var best=Double.infinity
            func sweep(_ delay: Double) -> Double {
                // Split at every change of acceleration or guide direction for either ball.
                let cuts=(times+times.map {wrap($0-delay)}+[seconds]).sorted()
                func relative(_ t:Double) -> SIMD3<Double> {
                    path.position(lane:0,elapsed:wrap(t))-path.position(lane:0,elapsed:wrap(t+delay))
                }
                var minimum=best+8
                func check(_ u:SIMD3<Double>,_ v:SIMD3<Double>,_ sag:Double) {
                    let d=v-u
                    let fraction=min(1,max(0,-simd_dot(d,u)/max(1e-24,simd_length_squared(d))))
                    let chord=simd_length(u+fraction*d)
                    // Constant relative acceleration within each interval. The
                    // midpoint deviation from the chord quarters on subdivision.
                    let error=abs(sag)
                    guard chord-error < minimum else {return}
                    if error > 0.0005 {
                        var mid=(u+v)/2
                        mid.z+=sag
                        check(u,mid,sag/4)
                        check(mid,v,sag/4)
                    } else {minimum=chord-error}
                }
                var u=relative(0)
                let end=flight+rebound
                for (a,b) in zip(cuts,cuts.dropFirst()) where b>a {
                    let v=relative(b), t=(a+b)/2
                    let diff=(t<end ? gravity:0)-(wrap(t+delay)<end ? gravity:0)
                    check(u,v,diff*(b-a)*(b-a)/8)
                    u=v
                }
                return minimum-8
            }
            for (i,a) in notes.enumerated() {
                for b in notes.dropFirst(i+1) where a.pitch == b.pitch {
                    let gap=abs(b.step-a.step)
                    let delta=min(gap,steps-gap)
                    guard seen.insert(delta).inserted else {continue}
                    let margin=sweep(Double(delta)*seconds/Double(steps))
                    if margin<best {
                        best=margin
                        result=Clearance(pitch:a.pitch,firstStep:a.step,secondStep:b.step,lowerBoundMM:margin)
                    }
                }
            }
            return result
        }

        public func hammer(_ time: Double) -> Double {
            if time <= flight {return time*hammerSpeed}
            let t=min(1,(time-flight)/hammerReturn)
            return hammerAngle*(1-t*t*(3-2*t))
        }
        public func deflection(_ note: Note, time: Double) -> Double {
            let angle=pinAngle(note)+time*omega
            let gap=hypot(Self.follower-Self.pinTip*cos(angle),Self.pinTip*sin(angle))
            return max(0,3-gap)
        }
    }

    public let program: Program
    public let pins, balls, gates, keys: [CADID]
    public init(program: Program, pins: [CADID], balls: [CADID], gates: [CADID], keys: [CADID]) {
        self.program=program; self.pins=pins; self.balls=balls; self.gates=gates; self.keys=keys
    }
    public func validate(_ rig: CompoundMotion) throws {
        try program.validate()
        let all=pins+balls+gates+keys
        guard rig.joints.count >= 2, Set(all).count == all.count, !rig.joints[0].linear,
              rig.joints[0].axis == [1,0,0], rig.joints[0].pivot == [0,0,program.axisZ],
              rig.joints[0].ratios == [1,0,0], Set(pins).isSubset(of:rig.joints[0].bodies),
              Set(balls+gates+keys).isSubset(of:rig.joints.dropFirst().flatMap(\.bodies)),
              pins.count==program.notes.count, balls.count==(program.voice == .marble ? pins.count:0),
              gates.count==program.pitches.count, keys.count==gates.count
        else {throw ModelInputError("Restore the score's barrel, pin, gate and resonator groups.")}
    }
    public func apply(_ degrees: Double, poses: inout [CADID:MotorDrive.Motion]) {
        let p=program, time=p.wrap(degrees/360*p.seconds)
        func rotate(_ pivot:SIMD3<Double>,_ angle:Double) -> MotorDrive.Motion {
            let axis=SIMD3<Double>(1,0,0)
            return .init(pivot:.zero,axis:axis,angle:angle,translation:pivot-simd_quatd(angle:angle,axis:axis).act(pivot),carrierPivot:nil)
        }
        var lift=[Double](repeating:0,count:gates.count), ring=lift
        let path = balls.isEmpty ? nil : p.trajectory
        for (i,n) in p.notes.enumerated() {
            guard let k=p.pitches.firstIndex(of:n.pitch), lift.indices.contains(k) else { continue }
            let contact=p.contact(n), age=p.wrap(time-contact), after=p.wrap(time-p.beat(n))
            if let path, balls.indices.contains(i) {
                let move=path.position(lane:0,elapsed:age)-path.position(lane:0,elapsed:p.wrap(-contact))
                poses[balls[i]] = .init(pivot:.zero,axis:[1,0,0],angle:0,translation:move,carrierPivot:nil)
            }
            let d=p.voice == .hammer ? p.hammer(age) : p.deflection(n,time:time)*0.45
            lift[k]=max(lift[k],d)
            if after < 0.32 { ring[k]+=Double(n.velocity)/127*exp(-15*after)*sin(66*after) }
        }
        for (k,id) in gates.enumerated() where keys.indices.contains(k) {
            let pivot:SIMD3<Double> = p.voice == .hammer ? [0,-32,111] : [0,p.voice == .marble ? -34.5 : -37,p.axisZ]
            poses[id]=rotate(pivot,p.voice == .hammer ? lift[k]:-lift[k])
            let keyPivot:SIMD3<Double> = p.voice == .comb ? [0,-97,p.axisZ] : [0,-62,76]
            poses[keys[k]]=rotate(keyPivot,ring[k]*0.026 - (p.voice == .comb ? lift[k]*0.045 : 0))
        }
    }
}
