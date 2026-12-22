import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import MacCadSketch
import MacCadCore
import MacCadPersistence

private typealias SoundModel = MechanicalAcoustics

extension MechanicalAcoustics.Resonator {
    /// Read authored geometry, independent of a transient assembly pose. A
    /// bounding-box estimate is meaningful only for suitable stock.
    static func measured(_ body: EvaluatedBody, kind: MechanicalAcoustics.Kind,
                         material: MechanicalAcoustics.Material, clampMM: Double) throws -> Self {
        let p = body.scene.properties, d = p.maximum - p.minimum
        let sizes = [d.x,d.y,d.z].sorted()
        guard p.solidCount == 1, sizes[0] > 0, clampMM >= 0, kind == .tine || clampMM == 0 else {
            throw SoundModel.Invalid("Choose one solid. Only clamped tines use a clamp length.")
        }
        let span: Double, thickness: Double
        if kind == .bell {
            guard abs(sizes[2]-sizes[1]) < 0.001, body.scene.mesh.cylindricalFaceKeys.count >= 2 else {
                throw SoundModel.Invalid("Use an axis-aligned circular ring or enter its dimensions.")
            }
            let outer = sizes[2]/2
            let innerSquared = outer*outer - p.volume / (.pi * sizes[0])
            guard innerSquared > 0 else { throw SoundModel.Invalid("Enter the mean rim diameter and radial wall thickness.") }
            span = outer + sqrt(innerSquared)
            thickness = outer - sqrt(innerSquared)
        } else {
            guard p.volume/(d.x*d.y*d.z) >= 0.98 else {
                throw SoundModel.Invalid("Use an axis-aligned rectangular beam or enter its dimensions.")
            }
            span = sizes[2]-clampMM
            thickness = sizes[0]
        }
        let r = Self(kind:kind,material:material,lengthMM:span,thicknessMM:thickness)
        try r.validate()
        return r
    }

    var note: String {
        let midi = 69 + 12 * log2(hz / 440)
        let key = Int(midi.rounded())
        let letters = ["C","C♯","D","D♯","E","F","F♯","G","G♯","A","A♯","B"]
        let octave = Int(floor(Double(key)/12)) - 1
        let cents = Int(((midi-Double(key))*100).rounded())
        return "\(letters[(key%12+12)%12])\(octave)   \(cents >= 0 ? "+" : "")\(cents) cents"
    }
}

extension MacCadMCP {
    static let acousticsTool: Tool = {
        let geometry: Object = ["kind":choice(SoundModel.Kind.self), "material":choice(SoundModel.Material.self),
                                "body":string, "lengthMM":range(0.1...10000), "thicknessMM":range(0.01...100),
                                "clampMM":range(0...10000), "strength":range(0...1)]
        var hit = geometry
        hit["seconds"] = range(0...60)
        var properties = geometry
        properties["notes"] = array(modelingObject(hit,requiring:["seconds"]),min:1,max:2048)
        properties["action"] = choice(["analyze","tune","export"])
        properties["targetHz"] = range(20...16000)
        properties["duration"] = range(0.01...60)
        properties["path"] = string
        properties["overwrite"] = boolean
        properties["revision"] = integer
        return tool("acoustics","""
            Estimate bending-mode pitch for a free bar, clamped tine or thin bell rim. Give body (authored axis-aligned beam
            or annulus) or lengthMM and thicknessMM. Tine length is free span, or use clampMM with a body. Bell length is
            mean diameter, thickness radial. Defaults to bar and steel independent of finish. Analyze estimates frequencies.
            Tune also needs targetHz and returns required dimensions without changing geometry. Export creates a 48 kHz .wav
            file for one strike or an array of notes, each with its own geometry and seconds. Duration defaults to 3 seconds
            after the last strike. Strength defaults to 0.8. No speaker playback. Idealized uniform sections, not measured sound.
            """,properties,requiring:["action","revision"])
    }()

    func acoustics(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args,in:doc)
        let revision = doc.part.package.manifest.revision
        let action: String = try args.required("action")
        func resonator(_ a: Arguments) throws -> SoundModel.Resonator {
            let kind: SoundModel.Kind = try a.optional("kind") ?? .bar
            let material: SoundModel.Material = try a.optional("material") ?? .steel
            if let id: CADID = try a.optional("body") {
                guard !a.hasAny(["lengthMM","thicknessMM"]) else { throw MCPFailure("Supply a body or dimensions separately.") }
                return try .measured(activeBody(id,in:doc.part,authored:true),kind:kind,material:material,
                                     clampMM:a.optional("clampMM") ?? 0)
            }
            guard !a.has("clampMM") else { throw MCPFailure("For a manual tine enter the free length directly.") }
            let r = try SoundModel.Resonator(kind:kind,material:material,lengthMM:a.required("lengthMM"),
                                             thicknessMM:a.required("thicknessMM"))
            try r.validate()
            return r
        }
        func info(_ r: SoundModel.Resonator) -> Object {
            ["kind":r.kind.rawValue,"material":r.material.rawValue,"frequencyHz":r.hz,"note":r.note,
             "lengthMM":r.lengthMM,"thicknessMM":r.thicknessMM,"modesHz":r.modes,
             "model":"Ideal uniform section","revision":revision]
        }
        if action == "analyze" || action == "tune" {
            guard !args.hasAny(["duration","path","overwrite","notes","strength"]),
                  action == "tune" || !args.has("targetHz") else { throw MCPFailure("Supply only geometry, material and a tuning target for tune.") }
            let r = try resonator(args)
            var result = info(r)
            if action == "tune" {
                let tuned = try r.tuned(to:args.required("targetHz"))
                result["tunedLengthMM"] = tuned.lengthMM
                result["changeMM"] = tuned.lengthMM - r.lengthMM
                result["tunedHz"] = tuned.hz
            }
            return result
        }
        guard action == "export", !args.has("targetHz") else { throw MCPFailure("Choose analyze, tune or export. Use targetHz only with tune.") }
        let url = try args.path(extensions:["wav"])
        var events = [SoundModel.Strike]()
        func strike(_ a: Arguments, at seconds: Double) throws {
            let r = try resonator(a)
            events.append(try .init(seconds:seconds,hz:r.hz,strength:a.optional("strength") ?? 0.8,
                                    kind:r.kind,material:r.material))
        }
        if args.has("notes") {
            guard !args.hasAny(["body","kind","material","lengthMM","thicknessMM","clampMM","strength"]),
                  let rows = args.values["notes"] as? [Object], (1...2048).contains(rows.count) else {
                throw MCPFailure("Give the geometry and strength inside each note, up to 2,048 notes.")
            }
            for item in rows {
                let a = Arguments(values:item)
                try a.requireKeys(["body","kind","material","lengthMM","thicknessMM","clampMM","strength","seconds"],
                                  "Check note fields and supply a strike time.")
                try strike(a,at:a.required("seconds"))
            }
        } else { try strike(args,at:0) }
        let timeline = events
        let duration: Double = try args.optional("duration") ?? min(60,(timeline.map(\.seconds).max() ?? 0)+3)
        try await writeExport(to:url,overwrite:args.overwrite(),in:window) {
            try await Self.runDetached { try SoundModel.wav(strikes:timeline,duration:duration) }
        }
        return ["path":url.path,"revision":revision,"sampleRate":SoundModel.sampleRate,
                "duration":duration,"frequencyHz":timeline.map(\.hz),"count":timeline.count]
    }
}

struct AcousticEditor: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var kind = SoundModel.Kind.tine
    @State private var material = SoundModel.Material.steel
    @State private var span = 40.0
    @State private var thickness = 1.0
    @State private var clamp = 0.0
    @State private var strength = 0.7
    @State private var target = 440.0
    @State private var source: CADID?
    @State private var player: AVAudioPlayer?
    @State private var message = ""

    private typealias Resonator = SoundModel.Resonator
    private func read() throws -> Resonator {
        guard let source else {
            let r = Resonator(kind:kind,material:material,lengthMM:span,thicknessMM:thickness)
            try r.validate()
            return r
        }
        guard let selected = document.part.bodies.first(where:{$0.id == source}) else {
            throw SoundModel.Invalid("Select an active body.")
        }
        return try .measured(selected,kind:kind,material:material,clampMM:kind == .tine ? clamp : 0)
    }

    private func clip(_ r: Resonator) throws -> Data {
        try SoundModel.wav(strikes:[.init(seconds:0,hz:r.hz,strength:strength,kind:r.kind,material:r.material)],duration:4)
    }

    private func preview(_ r: Resonator) {
        player?.stop()
        do {
            let audio = try AVAudioPlayer(data:clip(r))
            guard audio.play() else { throw SoundModel.Invalid("The audio output is unavailable.") }
            player = audio
            message = ""
        } catch { message = error.localizedDescription }
    }

    private func export(_ r: Resonator) {
        let save = NSSavePanel()
        save.nameFieldStringValue = "Strike.wav"
        save.allowedContentTypes = [.wav]
        guard save.runModal() == .OK, let url = save.url else { return }
        Task {
            do {
                let data = try clip(r)
                try await STEPDestination.write(to:url) { staged in try data.write(to:staged) }
                message = "Saved \(url.lastPathComponent)"
            } catch { message = error.localizedDescription }
        }
    }

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label,value:value,format:.number.grouping(.never).precision(.fractionLength(0...4)))
                .multilineTextAlignment(.trailing).frame(width:94)
        }
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("Resonator").font(.headline)
            Picker("Mounting",selection:$kind) {
                ForEach(SoundModel.Kind.allCases,id:\.self) { Text($0.label).tag($0) }
            }
            Picker("Material",selection:$material) {
                ForEach(SoundModel.Material.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Divider()
            Text("Dimensions in mm").font(.headline)
            Picker("Source",selection:$source) {
                Text("Manual").tag(nil as CADID?)
                ForEach(document.part.package.manifest.bodies,id:\.id) { Text($0.name).tag(Optional($0.id)) }
            }
            if source == nil {
                field(kind == .bell ? "Mean diameter" : "Free length",$span)
                field(kind == .bell ? "Rim wall" : "Thickness",$thickness)
            } else if kind == .tine { field("Held by clamp",$clamp) }
            Text(kind == .bell ? "For a uniform circular rim, use its mean diameter and radial thickness." :
                 "For rectangular stock, use the longest span and thinnest section. Align the body to its original axes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            field("Target (Hz)",$target)
            Slider(value:$strength,in:0...1) { Text("Strike") }
            Text("Material sets the pitch and decay here. It leaves the body finish unchanged.").font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Spacer()
        }
    }

    private func display(_ r: Resonator) -> some View {
        let modes = r.modes
        let gold = Color(red:1,green:0.79,blue:0.45)
        return VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.firstTextBaseline) {
                Text(r.hz,format:.number.precision(.fractionLength(2))).font(.system(size:38,weight:.medium,design:.rounded))
                Text("Hz").font(.title2)
                Spacer()
                Text(r.note).font(.headline).foregroundStyle(gold)
            }
            Text(String(format:"%.3f mm × %.3f mm    ·    %@",r.lengthMM,r.thicknessMM,r.kind.label))
            Divider()
            Text("Bending modes").font(.headline)
            ForEach(modes.indices,id:\.self) { i in
                HStack {
                    Text("f\(i+1)").font(.callout).foregroundStyle(.secondary)
                    GeometryReader { geo in
                        Capsule().fill(i == 0 ? gold : Color.mint)
                            .frame(width:max(7,geo.size.width*modes[i]/modes.last!))
                    }.frame(height:7)
                    Text(String(format:"%.1f Hz",modes[i])).frame(width:126,alignment:.trailing)
                }
            }
            Spacer(minLength:4)
            if let tuned = try? r.tuned(to:target) {
                Text(String(format:"%@   %.3f mm   (%+.3f mm)",kind == .bell ? "Mean diameter" : "Free length",
                            tuned.lengthMM,tuned.lengthMM-r.lengthMM))
                    .font(.headline).foregroundStyle(gold)
                HStack {
                    Button("Hear target") { preview(tuned) }
                    Button("Try dimensions") {
                        source=nil
                        span=tuned.lengthMM
                        thickness=tuned.thicknessMM
                        message="Manual estimate only. The model is unchanged."
                    }
                }
            } else { Text("Try a target within 20–16,000 Hz and at least ten thicknesses of span.").foregroundStyle(gold) }
            Divider()
            Text("Ideal sections with nominal properties. Higher modes above 20 kHz are omitted from audio.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.monospacedDigit().padding(22).foregroundStyle(.white).environment(\.colorScheme,.dark)
            .background(LinearGradient(colors:[Color(red:0.09,green:0.18,blue:0.22),Color(red:0.03,green:0.055,blue:0.12)],
                                       startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:15))
    }

    var body: some View {
        let result = Result { try read() }
        VStack(spacing:16) {
            HStack {
                Label("Mechanical Acoustics",systemImage:"waveform").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(alignment:.top,spacing:24) {
                ScrollView { controls }.frame(width:284)
                switch result {
                case .success(let r): display(r)
                case .failure(let error):
                    ContentUnavailableView("Check geometry",systemImage:"ruler",description:Text(error.localizedDescription))
                }
            }
            HStack {
                Text(message).font(.caption)
                Spacer()
                Button("Stop") { player?.stop() }.disabled(player == nil)
                if case .success(let r) = result {
                    if SoundModel.pitchRange.contains(r.hz) {
                        Button("Save WAV…") { export(r) }
                        Button("Strike") { preview(r) }.buttonStyle(.borderedProminent)
                    } else { Text("Audio range is 20–16,000 Hz.") }
                }
            }
        }.padding(20).frame(minWidth:805,idealWidth:820,minHeight:575,idealHeight:590)
            .onAppear { source=document.selectedBody }
            .onDisappear { player?.stop() }
    }
}
