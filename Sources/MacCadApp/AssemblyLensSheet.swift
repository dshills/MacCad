import SwiftUI
import MacCadCore
import MacCadSketch

@MainActor
struct AssemblyLensSheet: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @State var mode = AssemblyLens.Mode.xray
    @State private var fixed = [CADID]()
    @State private var ids = [CADID]()
    @State private var parameter = ""
    @State private var angle = -55.0
    @State private var threshold = "1"
    @State private var load = 1000.0
    @State private var torque = 0.0
    @State private var position = 0.5
    @State private var report: AssemblyLens?
    @State private var picture: AssemblyLens.Picture?
    @State private var image: NSImage?
    @State private var issue: String?
    @State private var search = ""
    @State private var editingService = false
    @State private var playing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bodies: [BodyRecord] {
        document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }
    }
    private var parameters: [String] { document.part.package.manifest.parameters?.map(\.name) ?? [] }

    struct Request: Equatable {
        let evaluation: UUID
        let mode: AssemblyLens.Mode
        let ids, fixed: [CADID]
        let parameter, threshold: String
        let angle, load, torque, position: Double
    }
    private var request: Request {
        Request(evaluation:document.part.evaluationID,mode:mode,ids:ids,fixed:fixed,parameter:parameter,threshold:threshold,angle:angle,load:load,torque:torque,position:position)
    }

    private func load(_ input: Request) async {
        image = nil; picture = nil; report = nil; issue = nil
        do {
            try await Task.sleep(for:.milliseconds(140))
            let part = document.part
            let gap = mode == .clearance ? StudySheet.parseDecimal(input.threshold) ?? -1 : 1
            let lens = try await AssemblyLens.analyze(part, mode: input.mode, bodyIDs: input.ids, fixed: input.mode == .assembly ? input.fixed : [],
                                                      parameter: input.parameter, threshold: gap, loadN: input.load, torqueNm: input.torque,
                                                      loadFraction: input.position, using: document.geometry)
            try Task.checkCancellation()
            let snapshot = try await MacCadMCP.runDetached { try lens.draw(part.assembledBodies, azimuth: input.angle, phase: 0) }
            try Task.checkCancellation()
            guard input == request else { return }
            report = lens; picture = snapshot; image = NSImage(data: snapshot.png)
        } catch {
            if !Task.isCancelled && input == request { issue = error.localizedDescription }
        }
    }

    private var needsBodies: Bool { mode == .xray || mode == .clearance || mode == .assembly || mode == .stress }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Label("Assembly Lens",systemImage:"cube.transparent").font(.title2.bold())
                Spacer()
                CasePicker("View", selection: $mode, label: \.title)
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 690)
            }.padding(16)
            Divider()
            HStack(spacing:0) {
                ZStack {
                    Color(red:0.017,green:0.046,blue:0.09)
                    if let image {
                        Image(nsImage:image).resizable().scaledToFit().overlay {
                            if mode == .power && playing && !reduceMotion, let picture {
                                flow(picture.links).aspectRatio(1,contentMode:.fit)
                            }
                        }
                    } else if let issue {
                        Text(issue).foregroundStyle(.white).padding(28).multilineTextAlignment(.center)
                    } else { ProgressView().controlSize(.large).colorScheme(.dark) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                Divider()
                VStack(alignment:.leading,spacing:12) {
                    controls
                    if let report {
                        if let map = report.stress {
                            LinearGradient(colors: ShaftStress.palette.map { Color(red:$0.x,green:$0.y,blue:$0.z) },
                                           startPoint:.leading,endPoint:.trailing).frame(height:8).clipShape(Capsule())
                            HStack {
                                Text("0")
                                Spacer()
                                Text("\(map.peak.equivalentMPa, format: .number.precision(.significantDigits(1...4))) MPa")
                            }.font(.caption.monospacedDigit())
                        }
                        Text(report.caption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        Divider()
                        ScrollView {
                            LazyVStack(alignment:.leading,spacing:10) {
                                ForEach(report.rows,id:\.id) { row in
                                    HStack(alignment:.top,spacing:10) {
                                        let rgb = row.color.rgb
                                        Circle().fill(Color(red:rgb.x,green:rgb.y,blue:rgb.z)).frame(width:10,height:10).padding(.top,4)
                                        VStack(alignment:.leading,spacing:2) {
                                            Text(row.name).fontWeight(.medium)
                                            Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Spacer(minLength:0)
                }.padding(16).frame(width:285)
            }
            Divider()
            HStack {
                Button { angle -= 30 } label: { Image(systemName:"rotate.left") }.help("Rotate left 30°")
                Button { angle += 30 } label: { Image(systemName:"rotate.right") }.help("Rotate right 30°")
                Button("Reset view") { angle = -55 }
                Spacer()
                if mode == .assembly {
                    Button("Service Route…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                        editingService = true
                    }.help("Check a custom path with intermediate moves, groups and installation order.")
                }
                if let report, !report.installation.isEmpty {
                    Button("Export Installation…", systemImage: "film") {
                        document.chooseMovie(installation: report.installation)
                    }.disabled(!document.canExportMovie)
                }
                Button("Copy Image") {
                    if let picture {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setData(picture.png,forType:.png)
                    }
                }.disabled(image == nil)
                Button("Done",action:close).keyboardShortcut(.defaultAction)
            }.padding(14)
        }.background(Color(nsColor:.windowBackgroundColor))
        .onAppear {
            ids = [document.selectedBody ?? bodies.first?.id].compactMap { $0 }
            parameter = parameters.first ?? ""
        }
        .onChange(of:mode) {
            if mode != .xray { ids = Array(ids.prefix(1)) }
            fixed = []
            search = ""
        }
        .task(id:request) { await load(request) }
        .sheet(isPresented: $editingService) {
            ServiceRouteSheet(document: document, initial: ids, suggested: report?.installation ?? [])
        }
    }

    @ViewBuilder private var controls: some View {
        if needsBodies {
            TextField("Find body",text:$search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    ForEach(bodies.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { body in
                        let selected = ids.contains(body.id)
                        Button {
                            if mode == .xray {
                                if selected { ids.removeAll { $0 == body.id } } else { ids.append(body.id) }
                            } else {
                                ids = [body.id]
                                fixed.removeAll { $0 == body.id }
                            }
                        } label: {
                            HStack {
                                Image(systemName:selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
                                Text(body.name).lineLimit(1)
                                Spacer()
                                if mode == .assembly && !selected {
                                    Image(systemName:fixed.contains(body.id) ? "lock.fill" : "lock.open").foregroundStyle(.secondary)
                                }
                            }.padding(5).contentShape(Rectangle())
                                .background(Color.accentColor.opacity(selected ? 0.17 : 0),in:RoundedRectangle(cornerRadius:6))
                        }.buttonStyle(.plain)
                        .contextMenu {
                            if mode == .assembly && !selected {
                                Button(fixed.contains(body.id) ? "Allow removal" : "Keep fixed") {
                                    if fixed.contains(body.id) { fixed.removeAll { $0 == body.id } } else { fixed.append(body.id) }
                                }
                            }
                        }
                    }
                }
            }.frame(height:145)
            if mode == .xray {
                HStack {
                    Button("Clear") { ids = [] }
                    Text("\(ids.count) selected").foregroundStyle(.secondary)
                }
            }
            if mode == .assembly {
                Text("Right-click a body to keep it fixed. \(fixed.count) fixed.").font(.caption)
            }
            if mode == .stress {
                Grid(alignment: .leading) {
                    GridRow { Text("Load (N)"); TextField("Force", value:$load, format:.number) }
                    GridRow { Text("Torque (N·m)"); TextField("Torque", value:$torque, format:.number) }
                }.textFieldStyle(.roundedBorder)
                Text("Load position · \(position, format:.percent.precision(.fractionLength(0)))")
                Slider(value:$position,in:0.01...0.99,step:0.01).accessibilityLabel("Load position")
            }
            if mode == .clearance {
                HStack {
                    Text("Range (mm)")
                    TextField("Range",text:$threshold)
                }
            }
        } else if mode == .dependencies && !parameters.isEmpty {
            Picker("Parameter", selection:$parameter) {
                ForEach(parameters,id:\.self) { Text($0).tag($0) }
            }
        } else if mode == .power && !reduceMotion {
            Toggle("Animate flow",isOn:$playing)
        }
    }

    private func flow(_ links: [AssemblyLens.Link]) -> some View {
        TimelineView(.animation(minimumInterval:1/30)) { clock in
            Canvas { context, size in
                let phase = (clock.date.timeIntervalSinceReferenceDate * 0.67).truncatingRemainder(dividingBy:1)
                for link in links {
                    let pt = CGPoint(x: size.width * (link.from.x + (link.to.x - link.from.x) * phase),
                                     y: size.height * (link.from.y + (link.to.y - link.from.y) * phase))
                    context.fill(.circle(center: pt, radius: 8), with: .color(.yellow.opacity(0.42)))
                    context.fill(.circle(center: pt, radius: 4), with: .color(.white))
                }
            }
        }
    }
}
