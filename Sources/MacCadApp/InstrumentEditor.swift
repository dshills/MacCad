import SwiftUI
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers
@preconcurrency import AVFoundation

extension MacCadMCP {
    static let mechanicalScoreTool:Tool = {
        let note=modelingObject(["step":intRange(0...95),"pitch":intRange(48...96),"velocity":intRange(1...127)],requiring:["step","pitch","velocity"])
        return tool("mechanical_score","""
            Program or inspect a pinned drum, triggered hammer, comb or recirculating marble machine. Supply notes on zero-based
            eighth steps or midiBase64 (format 0 or 1, metrical, constant tempo, at most 1 MiB). Pitch is a MIDI key. Supply
            sorted pitches to reserve extra lanes. Notes land at cell centers. analyze checks reset, load and continuous same-lane ball clearance, compare tries three
            tempos; preview evaluates native solids without mutation. build creates an editable instrument in a blank document.
            update replaces the pins of an installed instrument preserving the key set, drop and voice. inspect returns the program;
            trace takes timeSeconds and reports pin contacts, events, ball centers and tuning. play uses score speed, sound defaults
            off for automation; pause or close with compound_motion. wav and midi write the installed score. export_animation
            in compound and showreel modes includes the synchronized track. Program limits 8–96 steps and 2–60 seconds.
            """,["revision":integer,"action":choice(["analyze","compare","preview","build","update","inspect","trace","play","wav","midi"]),
                "notes":array(note,min:1,max:192),"pitches":array(intRange(48...96),min:1,max:20),
                "steps":intRange(8...96),"bpm":range(36...210),"gravity":range(3000...20000),
                "dropMM":range(55...92),"restitution":range(0.16...0.72),"voice":choice(MechanicalScore.Voice.self),
                "midiBase64":string,"timeSeconds":range(0...60),"sound":boolean,"path":string,"overwrite":boolean],
                    requiring:["action","revision"])
    }()

    func mechanicalScore(_ args:Arguments,in window:DocumentWindow) async throws -> Object {
        let doc=window.sceneDocument
        let revision=doc.part.package.manifest.revision
        let action:String=try args.required("action")
        let installed=doc.part.package.manifest.compoundMotion?.mechanicalScore
        // Playback occupies the editor. Allow queries and seeking only within
        // that same score session, without relaxing the mutation guard.
        if ["inspect","trace","play"].contains(action), installed != nil, doc.compoundState != nil,
           doc.connectedStudy == nil, doc.driveStudy == nil, doc.sequenceDraft == nil {
            let expected:UInt64=try args.required("revision")
            guard expected == revision, !doc.saving else { throw MCPFailure("Read the current score revision before continuing.") }
        } else {try requireRevision(args,in:doc)}
        let basic:Set<String>=["action","revision","document"]
        let isRead=["inspect","trace","play","wav","midi"].contains(action)
        var p=installed?.program ?? InstrumentBuilder.study()
        if isRead {
            guard installed != nil else { throw MCPFailure("Build a pinned cylinder or open Bellagio first.") }
            var allowed=basic
            if action=="wav" || action=="midi" {allowed.formUnion(["path","overwrite"])}
            if action=="trace" || action=="play" {allowed.insert("timeSeconds")}
            if action=="play" {allowed.insert("sound")}
            try args.requireKeys(allowed,"Use design inputs with analyze, preview, build or update.")
        } else {
            guard !args.hasAny(["path","overwrite","timeSeconds","sound"]) else {throw MCPFailure("Check the action and score inputs.")}
            p.voice=try args.optional("voice") ?? p.voice
            if let encoded:String=try args.optional("midiBase64") {
                guard !args.hasAny(["notes","steps"]), encoded.utf8.count<=1_398_104,let data=Data(base64Encoded:encoded) else {
                    throw MCPFailure("Supply MIDI data or an explicit score separately.")
                }
                p=try BarrelMIDI.merge(data,into:p,keepingPitches:installed != nil)
            }
            if let notes:[MechanicalScore.Note]=try args.optional("notes") {
                p.notes=notes
                if installed==nil {p.pitches=Set(notes.map(\.pitch)).sorted()}
            }
            p.pitches=try args.optional("pitches") ?? p.pitches
            p.steps=try args.optional("steps") ?? p.steps
            p.bpm=try args.optional("bpm") ?? p.bpm
            p.gravity=try args.optional("gravity") ?? p.gravity
            p.dropMM=try args.optional("dropMM") ?? p.dropMM
            p.restitution=try args.optional("restitution") ?? p.restitution
        }
        var reply:Object=["program":try json(p),"revision":revision]
        if action=="compare" {
            reply["trials"]=[0.8,1.0,1.2].map { factor -> Object in
                var q=p; q.bpm*=factor
                do {return ["bpm":q.bpm,"feasible":true,"report":try json(InstrumentBuilder.report(q))]}
                catch {return ["bpm":q.bpm,"feasible":false,"reason":error.localizedDescription]}
            }
            return reply
        }
        reply["report"]=try json(InstrumentBuilder.report(p))
        let t:Double=try args.optional("timeSeconds") ?? 0
        guard (0...p.seconds).contains(t) else {throw MCPFailure("Choose a time within one revolution.")}
        switch action {
        case "inspect","analyze":break
        case "trace":
            reply["events"]=try json(InstrumentBuilder.events(p,at:t))
            reply["degrees"]=360*t/p.seconds
        case "play":
            guard doc.canOpenCompound || (doc.compoundState != nil && doc.connectedStudy==nil && doc.driveStudy==nil && doc.sequenceDraft==nil) else {
                throw MCPFailure("Close the current study before playing the instrument.")
            }
            if doc.compoundState?.playing == true {doc.showCompound(.init())}
            doc.showCompound(.init(angle:360*t/p.seconds,rpm:60/p.seconds,playing:true,audible:try args.optional("sound") ?? false))
        case "wav","midi":
            let url=try args.path(extensions:action=="wav" ? ["wav"] : ["mid","midi"])
            let score=p
            try await writeExport(to:url,overwrite:args.overwrite(),in:window) {
                try await Self.runDetached {
                    try action=="wav" ? InstrumentBuilder.audio(score,seconds:score.seconds):BarrelMIDI.write(score)
                }
            }
            reply["path"]=url.path
        case "preview","build","update":
            guard action=="preview" || (action=="update") == (installed != nil) else {throw MCPFailure("Build in a new document, or update an existing instrument.")}
            let score=try await InstrumentBuilder.install(p,in:doc,revision:revision,preview:action=="preview")
            reply["revision"]=doc.part.package.manifest.revision
            reply["committed"]=action != "preview"
            reply["cartridge"]=try json(score)
        default:throw MCPFailure("Choose a mechanical score action.")
        }
        if isRead,let installed {reply["cartridge"]=try json(installed)}
        return reply
    }
}

struct InstrumentEditor:View {
    @ObservedObject var document:SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var p=InstrumentBuilder.study()
    @State private var message=""
    @State private var busy=false
    @State private var player:AVAudioPlayer?
    @State private var synthesis:Task<Void,Never>?
    @State private var strength=94
    private var saved:MechanicalScore? {document.part.package.manifest.compoundMotion?.mechanicalScore}
    @State private var report:InstrumentBuilder.Report?
    private func label(_ pitch:Int) -> String {
        let keys=["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"]
        return keys[pitch%12]+String(pitch/12-1)
    }
    private var grid:some View {
        GeometryReader { geo in
            let w=max(12,(geo.size.width-44)/Double(p.steps))
            let h=max(15,(geo.size.height-30)/Double(p.pitches.count))
            ScrollView([.vertical,.horizontal]) {
                Canvas { c,_ in
                    for s in 0..<p.steps {
                        if s%2==0 {
                            c.draw(Text("\(s/2+1)").font(.caption2.monospacedDigit()).foregroundColor(s%8==0 ? .mint:.gray),
                                   at:CGPoint(x:43+w*(Double(s)+0.5),y:13))
                        }
                    }
                    for (row,m) in p.pitches.reversed().enumerated() {
                        let y=26+Double(row)*h
                        c.draw(Text(label(m)).font(.caption.monospaced().bold()).foregroundColor(.white),at:.init(x:20,y:y+h/2))
                        for s in 0..<p.steps {
                            let x=43+Double(s)*w
                            let box=CGRect(x:x+1,y:y+1,width:w-2,height:h-2)
                            c.fill(Path(roundedRect:box,cornerRadius:3),with:.color(.white.opacity(s%8==0 ? 0.14:0.055)))
                            if let note=p.notes.first(where:{$0.step==s && $0.pitch==m}) {
                                let r=min(w,h)*0.4
                                let center=CGPoint(x:x+w/2,y:y+h/2)
                                let pin=Path(ellipseIn:.init(x:center.x-r,y:center.y-r,width:2*r,height:2*r))
                                let colors:[Color]=note.velocity>100 ? [.white,.yellow,.orange]:[.white,.mint,.teal]
                                c.fill(pin,with:.radialGradient(Gradient(colors:colors),center:.init(x:center.x-r*0.28,y:center.y-r*0.36),startRadius:0,endRadius:r*1.35))
                            }
                        }
                    }
                }.frame(width:43+w*Double(p.steps),height:26+h*Double(p.pitches.count))
                .contentShape(Rectangle()).onTapGesture { loc in
                    let s=Int(floor((loc.x-43)/w)),row=Int(floor((loc.y-26)/h))
                    guard (0..<p.steps).contains(s),p.pitches.indices.contains(row) else {return}
                    let key=p.pitches[p.pitches.count-1-row]
                    if let i=p.notes.firstIndex(where:{$0.step==s && $0.pitch==key}) {p.notes.remove(at:i)}
                    else if p.notes.count<192 {p.notes.append(.init(step:s,pitch:key,velocity:strength))}
                }
            }
        }.padding(8).background(Color(red:0.034,green:0.078,blue:0.13),in:RoundedRectangle(cornerRadius:12))
    }
    private func load() {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[UTType(filenameExtension:"mid") ?? .data]
        guard panel.runModal() == .OK,let url=panel.url else {return}
        do {
            let score=try BarrelMIDI.merge(Data(contentsOf:url,options:.mappedIfSafe),into:p,keepingPitches:saved != nil)
            if saved != nil {try score.validate()}
            p=score
        } catch {message=error.localizedDescription}
    }
    private func export(_ wave:Bool) {
        let panel=NSSavePanel()
        panel.nameFieldStringValue=wave ? "Instrument.wav":"Instrument.mid"
        panel.allowedContentTypes=[UTType(filenameExtension:wave ? "wav":"mid") ?? .data]
        guard panel.runModal() == .OK, let url=panel.url else {return}
        render(wave) {
            try $0.write(to:url,options:.atomic)
            message="Saved "+url.lastPathComponent
        }
    }
    private func audition() {
        if player?.isPlaying == true {player?.stop();player=nil;return}
        render(true) {
            player=try AVAudioPlayer(data:$0)
            player?.play()
        }
    }
    private func render(_ wave:Bool,_ finish:@escaping @MainActor (Data) throws -> Void) {
        let score=p
        busy=true
        synthesis=Task {
            defer {busy=false}
            do {
                let data=try await MacCadMCP.runDetached {
                    try wave ? InstrumentBuilder.audio(score,seconds:score.seconds):BarrelMIDI.write(score)
                }
                try Task.checkCancellation()
                try finish(data)
            } catch {
                if !Task.isCancelled {message=error.localizedDescription}
            }
        }
    }
    private func apply(_ preview:Bool) {
        busy=true
        player?.stop()
        Task {
            defer {busy=false}
            do {
                let result=try await InstrumentBuilder.install(p,in:document,revision:document.part.package.manifest.revision,preview:preview)
                if preview { message="Checked \(result.pins.count) pins and \(result.keys.count) resonators in the solid model." }
                else {
                    dismiss()
                    document.showCompound(.init(rpm:60/p.seconds,audible:true))
                }
            } catch {message=error.localizedDescription}
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("Mechanical Score",systemImage:"music.note.list").font(.title2.bold())
                Spacer()
                Button("Import MIDI…",action:load)
                Menu("Export") {
                    Button("WAV audio…") {export(true)}
                    Button("MIDI file…") {export(false)}
                }.fixedSize().disabled(report==nil)
                Button("Done") {dismiss()}.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("",selection:$p.voice) {
                    Text("Marbles").tag(MechanicalScore.Voice.marble)
                    Text("Hammers").tag(MechanicalScore.Voice.hammer)
                    Text("Comb").tag(MechanicalScore.Voice.comb)
                }.labelsHidden().pickerStyle(.segmented).frame(width:275).disabled(saved != nil)
                Spacer()
                Stepper("\(p.steps) steps",value:$p.steps,in:8...96,step:8)
                Stepper("\(Int(p.bpm)) bpm",value:$p.bpm,in:36...210)
                Stepper("Velocity \(strength)",value:$strength,in:1...127)
            }.fixedSize(horizontal:false,vertical:true)
            grid
            HStack {
                Text("Click to place or remove a pin. Each column lasts an eighth note.").foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { p.notes=[] }
                Button("Listen / Stop",systemImage:"speaker.wave.2",action:audition).disabled(report==nil)
            }
            if p.voice == .marble {
                HStack {
                    Text("Drop \(Int(p.dropMM)) mm")
                    Slider(value:$p.dropMM,in:55...92,step:1).disabled(saved != nil)
                    Text("Gravity \(p.gravity/1000,specifier:"%.2f") m/s²")
                    Slider(value:$p.gravity,in:3000...20000,step:10)
                    Text("Rebound \(p.restitution,specifier:"%.2f")")
                    Slider(value:$p.restitution,in:0.16...0.72,step:0.01)
                }.font(.callout.monospacedDigit())
            }
            Divider()
            HStack {
                if let r=report {
                    if let margin=r.ballClearance {
                        Text(String(format:"≥ %.2f mm between balls",floor(margin.lowerBoundMM*100)/100))
                            .font(.callout.monospacedDigit()).foregroundStyle(.mint)
                    }
                    Text(String(format:"%d pins   ·   %.2f s   ·   %.2f rpm   ·   %.2f mm pin gap",r.notes,r.seconds,r.rpm,r.minPinGapMM))
                        .monospacedDigit()
                }
                Spacer()
                Button("Check solids") {apply(true)}.disabled(report==nil)
                Button(saved==nil ? "Build instrument":"Replace pins") {apply(false)}
                    .buttonStyle(.borderedProminent).disabled(report==nil)
            }
            Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }.padding(20).frame(minWidth:880,idealWidth:980,minHeight:540,idealHeight:620)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            if let saved {p=saved.program}
            refresh(p)
        }
        .onDisappear {synthesis?.cancel();player?.stop()}
        .onChange(of:p) { _,new in
            player?.stop()
            refresh(new)
        }
    }
    private func refresh(_ program:MechanicalScore.Program) {
        do {report=try InstrumentBuilder.report(program);message=""}
        catch {report=nil;message=error.localizedDescription}
    }
}
