import SwiftUI
import UniformTypeIdentifiers
import MacCadCore
import MacCadSketch

struct FactoryPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style

    var body: some View {
        if let state = document.factorySession {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:9) {
                    Label("Digital Factory",systemImage:"gearshape.2.fill").font(.headline).fixedSize()
                    Button {
                        document.changeFactory { if !state.playing { try $0.play() } }
                    } label: {
                        Label(state.playing ? "Pause" : "Run",systemImage:state.playing ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent)
                    Button { document.changeFactory { try $0.seek(0) } } label: {
                        Image(systemName:"backward.end.fill")
                    }.help("Return to the uncut blank")
                    Menu {
                        ForEach([0.25,0.5,1,2,4],id:\.self) { speed in
                            Button(String(format:"%g×",speed)) {
                                document.changeFactory { $0.speed = speed; $0.playing = state.playing }
                            }
                        }
                    } label: { Text(String(format:"%g×",state.speed)) }.fixedSize()
                    Button { study(state) } label: { Label("Study",systemImage:"checkmark.seal") }
                    Menu {
                        Button("Sweep all moving solids") { check(state) }
                        Button("Check remaining stock here") { stockCheck(state) }
                        Button("Check current pose") { check(state,pose:true) }
                        Button("Review contacts and allowances…") { edit(.contacts) }
                        Divider()
                        Button("Export stock STL…") { export(state) }
                        Button("Reset inputs") { document.changeFactory { $0.signals = []; try $0.seek(0) } }
                    } label: { Label("Check",systemImage:"viewfinder") }.fixedSize()
                    Spacer(minLength:0)
                    Button("Setup…") { edit(.program) }
                    Button("Done") { document.closeFactory() }
                }.controlSize(.small)
                timeline(state)
                facts(state)
            }.padding(.horizontal,14).padding(.vertical,8)
            Divider()
        } else if document.part.package.manifest.factory != nil && document.canOpenFactory {
            HStack {
                Button { document.openFactory() } label: {
                    Label("Digital Factory",systemImage:"play.circle.fill")
                }.buttonStyle(.borderedProminent).controlSize(.small)
                Text("Run the machining cycle, inspect the stock or check the setup.").font(.callout)
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }.padding(.horizontal,14).padding(.vertical,6)
            Divider()
        }
    }

    private func edit(_ page: FactoryEditor.Page) {
        document.factoryEditorPage = page
        document.factoryEditorTime = document.factorySession?.seconds ?? 0
        document.closeFactory()
        document.factoryEditorOpen = true
    }

    private func timeline(_ s: FactorySession) -> some View {
        let title = s.active.map { s.program.operations[$0].name }.joined(separator:" + ")
        return HStack(spacing:10) {
            Menu(title.isEmpty ? "Complete" : title) {
                ForEach(s.schedule.slots.indices,id:\.self) { i in
                    let slot = s.schedule.slots[i]
                    Button("\(i+1)  \(slot.name) · \(slot.end.formatted()) s") {
                        document.changeFactory { try $0.seek(slot.end) }
                    }
                }
            }.frame(width:155).controlSize(.small)
            VStack(spacing:0) {
                FactoryTrack(program:s.program,schedule:s.schedule,seconds:s.seconds).frame(height:12)
                Slider(value:Binding(get:{s.seconds},set:{ t in document.changeFactory { try $0.seek(t) } }),
                       in:0...s.schedule.seconds).controlSize(.small).accessibilityLabel("Machine time")
            }
            Text(String(format:"%.2f / %.2f s",s.seconds,s.schedule.seconds)).font(.caption.monospacedDigit())
        }
    }

    @ViewBuilder private func facts(_ s: FactorySession) -> some View {
        let stock = s.stock
        HStack(spacing:12) {
            Text(String(format:"Stock %.2f cm³",stock.volumeMM3/1000)).foregroundStyle(style.valid)
            Text(String(format:"Removed %.2f cm³",stock.removedMM3/1000))
            if let grip = s.schedule.grip { Text(String(format:"Jaw stroke %.2f mm",grip.travelMM)) }
            if let tool = s.active.compactMap({ s.program.operations[$0].tool }).first { Text(tool.name) }
            if let waiting = s.waiting {
                Button("Send \(waiting)") { document.changeFactory { $0.signals.insert(waiting); try $0.play() } }
            }
        }.font(.caption.monospacedDigit()).lineLimit(1)
        if let message = s.message {
            Text(message).font(.caption).textSelection(.enabled).lineLimit(3).foregroundStyle(.secondary)
        }
        if let study = s.study {
            HStack {
                Text(study.acceptable ? "Process checks passed" : "\(study.issues.count) issues · \(study.readings.filter { !$0.passed }.count) missed checks")
                    .foregroundStyle(study.acceptable ? style.valid : style.invalid)
                Text(String(format:"Parallel time saved %.2f s",study.savedSeconds))
                Button("Review") { edit(.study) }
            }.font(.caption).controlSize(.small)
        }
        if let report = s.comparison {
            HStack {
                Text("Uncut solids · \(report.status.rawValue)").foregroundStyle(report.status == .clear ? style.valid : style.invalid)
                if let hit = report.hit {
                    Text("\(name(hit.first)) ↔ \(name(hit.second))").lineLimit(1)
                    Button("Show contact") { document.changeFactory { try $0.seek(hit.seconds) } }
                }
                if let reason = report.reason { Text(reason).lineLimit(2) }
            }.controlSize(.small).font(.caption)
        }
    }

    private func name(_ id: CADID) -> String {
        document.part.package.manifest.bodies.first { $0.id == id }?.name ?? id.description
    }

    private func stockCheck(_ s: FactorySession) {
        document.changeFactory { $0.playing = false; $0.comparison = nil; $0.message = "Rebuilding remaining stock…" }
        let token = document.factorySession?.token
        let bodies = document.part.assembledBodies, geometry = document.geometry
        Task {
            do {
                let result = try await Task.detached {
                    try await s.program.stockContacts(s.schedule,bodies:bodies,selected:[],from:s.seconds,
                        to:s.seconds,samples:1,clearance:0,using:geometry)
                }.value
                guard document.factorySession?.token == token else { return }
                let names = result.hits.sorted { $0.overlapMM3 > $1.overlapMM3 }.prefix(4)
                    .map { name($0.body) }.joined(separator:", ")
                let collisions = result.hits.filter { $0.overlapMM3 > 1e-7 }.count
                let suffix = result.threadedEnvelope ? " · Threads at crest diameter" : ""
                let summary = "Remaining stock · \(result.hits.count) contacts including \(collisions) overlaps\(suffix)"
                document.changeFactory { $0.message = names.isEmpty ? summary : summary + " · " + names }
            } catch {
                if document.factorySession?.token == token { document.changeFactory { $0.message = error.localizedDescription } }
            }
        }
    }

    private func study(_ s: FactorySession) {
        document.changeFactory { $0.message = "Checking tooling, dimensions and probe readings…" }
        let token = document.factorySession?.token
        Task {
            do {
                let bodies = document.part.assembledBodies, geometry = document.geometry
                let report = try await Task.detached {
                    try await s.program.measuredStudy(s.schedule,bodies:bodies,using:geometry,resolution:s.resolution)
                }.value
                guard document.factorySession?.token == token else { return }
                document.changeFactory { $0.study = report }
            } catch { if document.factorySession?.token == token { document.changeFactory { $0.message = error.localizedDescription } } }
        }
    }
    private func check(_ s: FactorySession, pose: Bool = false) {
        document.changeFactory { $0.comparison = nil; $0.message = "Checking moving solids against the original blank…" }
        let token = document.factorySession?.token
        Task {
            do {
                let report = try await FactoryCollision.check(in:document.part,cell:s.schedule.machine,
                    allowed:s.program.contacts ?? [],from:pose ? s.seconds : 0,to:pose ? s.seconds : nil,using:document.geometry)
                guard document.factorySession?.token == token else { return }
                document.changeFactory { $0.comparison = report }
            } catch { if document.factorySession?.token == token { document.changeFactory { $0.message = error.localizedDescription } } }
        }
    }
    private func export(_ s: FactorySession) {
        document.changeFactory { _ in }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Machined stock.stl"
        panel.allowedContentTypes = [UTType(filenameExtension:"stl") ?? .data]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let data = try await Task.detached { try s.stock.binarySTL() }.value
                    try data.write(to:url,options:.atomic)
                } catch { document.report(error) }
            }
        }
    }
}

struct FactoryTrack: View {
    let program: FactoryProgram
    let schedule: FactoryProgram.Schedule
    let seconds: Double
    var body: some View {
        Canvas { context, size in
            let scale = size.width / max(schedule.seconds,0.01)
            for slot in schedule.slots {
                let op = program.operations[slot.index]
                let tint: Color = op.probe != nil ? .mint : op.cut != nil ? .orange : op.parallel == true ? .blue : .teal
                let rect = CGRect(x:slot.start*scale,y:op.parallel == true ? size.height*0.58 : 0,
                                  width:max(1,(slot.end-slot.start)*scale-1),height:size.height*0.42)
                context.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(tint.opacity(slot.end > seconds ? 0.6 : 1)))
            }
            context.fill(Path(CGRect(x:seconds*scale-1,y:0,width:2,height:size.height)),with:.foreground)
        }.accessibilityHidden(true)
    }
}
