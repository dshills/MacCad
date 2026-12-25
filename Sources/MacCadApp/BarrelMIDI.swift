import Foundation
import MacCadCore

/// MOD-88. Standard MIDI files type 0/1 with metrical divisions. A pinned
/// cylinder has a single speed, an eighth-note grid and no sustain channel.
enum BarrelMIDI {
    typealias Note = MechanicalScore.Note
    struct Reader {
        let data:[UInt8]
        var p=0
        var remaining:Int { data.count-p }
        mutating func number(_ count:Int) throws -> Int {
            guard remaining>=count else {throw MCPFailure("Truncated MIDI event.")}
            var n=0
            for _ in 0..<count {n=n*256+Int(data[p]);p+=1}
            return n
        }
        mutating func variable() throws -> Int {
            var n=0
            for _ in 0..<4 {
                let b=try number(1)
                n=n*128+(b&127)
                if b<128 {return n}
            }
            throw MCPFailure("Invalid MIDI length.")
        }
        mutating func chunk(_ label:String) throws -> Reader {
            let start=p
            let _=try number(4)
            let size=try number(4)
            guard data[start...start+3].elementsEqual(label.utf8),remaining>=size else {
                throw MCPFailure("Expected a complete \(label) MIDI chunk.")
            }
            defer {p+=size}
            return Reader(data:Array(data[p..<p+size]))
        }
    }

    static func read(_ data:Data,voice:MechanicalScore.Voice) throws -> MechanicalScore.Program {
        guard data.count<=1_048_576 else {throw MCPFailure("Limit MIDI to one megabyte.")}
        var file=Reader(data:Array(data)),h=try file.chunk("MThd")
        let format=try h.number(2), tracks=try h.number(2), ppq=try h.number(2)
        guard (format==0 && tracks==1 || format==1 && (1...64).contains(tracks)), (1...32767).contains(ppq) else {
            throw MCPFailure("Use MIDI format 0 or 1 with metrical timing.")
        }
        var notes=[Note](), tempo:Int?, last=0
        for _ in 0..<tracks {
            var track=try file.chunk("MTrk"), tick=0, status=0
            while track.remaining>0 {
                tick += try track.variable()
                let b=try track.number(1)
                if b==255 || b==240 || b==247 {
                    status=0
                    let type=b==255 ? try track.number(1) : -1
                    let n=try track.variable()
                    guard n<=track.remaining else {throw MCPFailure("Incomplete MIDI metadata.")}
                    if type==81 {
                        guard n==3 else {throw MCPFailure("Invalid tempo.")}
                        let t=try track.number(3)
                        guard t>0,tempo==nil || tempo==t else {throw MCPFailure("Use one constant tempo on the barrel.")}
                        tempo=t
                    } else {track.p+=n}
                    if type==47 {break}
                    continue
                }
                if b>=128 {status=b} else {track.p-=1}
                guard (128...239).contains(status) else {throw MCPFailure("Unsupported MIDI status.")}
                let event=status>>4
                let key=try track.number(1)
                let force=(event==12 || event==13) ? 0 : try track.number(1)
                guard key<128,force<128 else {throw MCPFailure("Invalid MIDI data byte.")}
                if event==9 && force>0 {
                    guard notes.count<192 else {throw MCPFailure("Choose at most 192 notes.")}
                    notes.append(Note(step:(tick*2+ppq/2)/ppq,pitch:key,velocity:force))
                }
            }
            last=max(last,(tick*2+ppq-1)/ppq)
        }
        let high=(notes.map(\.step).max() ?? 0)+1
        let steps=max(8,((max(last,high)+7)/8)*8)
        // Integer microseconds can place both valid tempo endpoints just outside the range.
        let bpm: Double = switch tempo {
        case 1_666_667: 36
        case 285_714: 210
        default: 60_000_000/Double(tempo ?? 500_000)
        }
        let program=MechanicalScore.Program(voice:voice,steps:steps,bpm:bpm,gravity:9810,restitution:0.4,
              dropMM:68,notes:notes.sorted{($0.step,$0.pitch)<($1.step,$1.pitch)},pitches:Set(notes.map(\.pitch)).sorted())
        try program.validate()
        return program
    }

    static func merge(_ data:Data,into p:MechanicalScore.Program,keepingPitches:Bool) throws -> MechanicalScore.Program {
        let file=try read(data,voice:p.voice)
        var score=p
        score.steps=file.steps; score.bpm=file.bpm; score.notes=file.notes
        if !keepingPitches {score.pitches=file.pitches}
        return score
    }

    static func write(_ p:MechanicalScore.Program) throws -> Data {
        try p.validate()
        func bytes(_ n:Int,_ count:Int) -> [UInt8] {
            (0..<count).reversed().map {UInt8(truncatingIfNeeded:n>>($0*8))}
        }
        func delta(_ n:Int) -> [UInt8] {
            var a=[UInt8(n&127)], k=n>>7
            while k>0 {a.append(UInt8(k&127)|128); k>>=7}
            return a.reversed()
        }
        var events:[UInt8]=[0,0xff,81,3]+bytes(Int((60_000_000/p.bpm).rounded()),3)
        var time=0
        for step in 0..<p.steps {
            let chord=p.notes.filter{$0.step==step}
            for duration in [0,100] {
                for note in chord {
                    let stamp=step*240+duration
                    events+=delta(stamp-time)
                    events += [duration==0 ? 0x90:0x80,UInt8(note.pitch),duration==0 ? UInt8(note.velocity):0]
                    time=stamp
                }
            }
        }
        events+=delta(p.steps*240-time)+[255,47,0]
        var file=Array("MThd".utf8)+[0,0,0,6,0,0,0,1,1,224]
        file+=Array("MTrk".utf8)+bytes(events.count,4)
        return Data(file+events)
    }
}
