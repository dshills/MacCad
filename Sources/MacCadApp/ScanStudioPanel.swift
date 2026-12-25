import SwiftUI
import UniformTypeIdentifiers
import MacCadCore
import MacCadSketch

struct ScanStudioPanel: View {
    @ObservedObject var document: SceneDocument
    let close: () -> NSWindow?
    private enum Stage: String, CaseIterable {
        case scan = "Scan", shape = "Rebuild", design = "Design", links = "Links", fit = "Fit", trial = "Prototype"
    }
    @State private var stage = Stage.scan
    @State private var options = ScanStudio()
    @State private var result = ScanStudio.Output()
    @State private var lastRevision: UInt64?
    @State private var problem = ""
    @State private var job: Task<Void,Never>?
    @State private var yaw = 0.47
    @State private var pitch = 0.86
    @State private var zoom = 1.0
    @GestureState private var drag = CGSize.zero
    @State private var from = ""
    @State private var to = ""
    @State private var crop = false
    @State private var low = SIMD3<Double>.zero
    @State private var high = SIMD3<Double>.zero
    @State private var operation = ScanStudio.Action.sleeve
    @State private var search = ""
    @State private var selection: ScanRecognition.Report?
    @State private var tolerance = 0.2
    @State private var uncertainty = 0.05
    private var manifest: PartManifest { document.part.package.manifest }
    private var study: ScanStudy { manifest.scanStudy ?? ScanStudy() }
    private var scan: ScanObservation? { study.scan }

    var body: some View {
        VStack(spacing:14) {
            HStack {
                Label("Scan Studio",systemImage:"viewfinder").font(.title2.weight(.semibold))
                Spacer()
                Picker("Stage",selection:$stage) {
                    ForEach(Stage.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(job != nil)
            }
            HStack(spacing:18) {
                viewport
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        switch stage {
                        case .scan: importControls
                        case .links: linkControls
                        case .fit: fitControls
                        case .shape, .design, .trial:
                            if stage == .trial { trialControls }
                            recognitionControls
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(5)
                }.frame(width:332).disabled(job != nil)
            }
            Divider()
            HStack {
                if job != nil {
                    ProgressView().controlSize(.small)
                    Text("Evaluating geometry…")
                    Button("Cancel") { job?.cancel() }
                } else if !problem.isEmpty { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
                else if !result.message.isEmpty {
                    Text((result.preview ? "Preview · " : "") + result.message).textSelection(.enabled)
                } else { Text("Dimensions in millimeters").foregroundStyle(.secondary) }
                Spacer()
                Button("Done") { _ = close() }.keyboardShortcut(.cancelAction).disabled(job != nil)
            }.frame(minHeight:26)
        }.padding(20).background(Color(nsColor:.windowBackgroundColor))
        .onDisappear { job?.cancel() }
        .onChange(of:stage) { _,_ in clear() }
        .onChange(of:options.axis) { _,_ in invalidate() }
        .onChange(of:options.toleranceMM) { _,_ in invalidate() }
        .onChange(of:crop) { _,_ in invalidate() }
        .onChange(of:low) { _,_ in invalidate() }
        .onChange(of:high) { _,_ in invalidate() }
        .onChange(of:manifest.revision) { _,r in if job == nil && lastRevision != r { invalidate() } }
        .onChange(of:options) { old,new in
            if job == nil && old.candidate == new.candidate && (result.preview || result.fit != nil) { clear() }
        }
        .onChange(of:operation) { _,_ in clear() }
    }

    private var viewport: some View {
        ZStack {
            if let scan {
                Canvas { context,size in
                    context.withCGContext { c in
                        c.translateBy(x:0,y:size.height); c.scaleBy(x:1,y:-1)
                        ScanStudioPlot.draw(c,size:size,scan:scan,fit:result.fit,tolerance:tolerance,uncertainty:uncertainty,
                            yaw:yaw + drag.width/160,pitch:pitch + drag.height/160,zoom:zoom,overlay:result.overlay)
                    }
                }
                .gesture(DragGesture().updating($drag) { v,state,_ in state = v.translation }
                    .onEnded { v in yaw += v.translation.width/160; pitch += v.translation.height/160 })
                .accessibilityLabel("Scan of \(scan.name), \(scan.points.count) points")
                VStack(alignment:.leading) {
                    Text(scan.name).font(.headline).lineLimit(1)
                    Text("\(scan.points.count) points   ·   \(scan.triangles.count) faces").font(.caption)
                    Spacer()
                    if result.overlay != nil { Text("▱ CAD overlay").font(.caption.bold()).foregroundStyle(.orange) }
                    if result.fit != nil {
                        HStack(spacing:12) {
                            Text("● Contact").foregroundStyle(.mint)
                            Text("● Clear").foregroundStyle(.cyan)
                            Text("● Uncertain").foregroundStyle(.yellow)
                            Text("● Inside").foregroundStyle(.orange)
                        }.font(.caption.bold())
                    }
                    let size = scan.maximum - scan.minimum
                    Text(String(format:"%.3f × %.3f × %.3f mm",size.x,size.y,size.z)).monospacedDigit()
                    HStack {
                        Button("Home") { yaw = 0.47; pitch = 0.86; zoom = 1 }
                        Button("Top") { yaw = 0; pitch = .pi/2 }
                        Button("Front") { yaw = 0; pitch = 0 }
                        Button("Side") { yaw = -.pi/2; pitch = 0 }
                        Spacer()
                        Slider(value:$zoom,in:0.2...5).accessibilityLabel("Zoom").frame(maxWidth:130)
                    }.controlSize(.small)
                }.padding(16).environment(\.colorScheme,.dark).foregroundStyle(.white)
            } else {
                Color(red:0.042,green:0.071,blue:0.105)
                VStack(spacing:16) {
                    Image(systemName:"cube.transparent").font(.system(size:60,weight:.light)).foregroundStyle(.cyan)
                    Text("Design around a real part").font(.title2.weight(.medium))
                    Text("Start with a point cloud or a mesh.\nKeep the measurements with your design.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Choose Scan…") { choose(.load) }.buttonStyle(.borderedProminent)
                }.environment(\.colorScheme,.dark)
            }
        }.clipShape(RoundedRectangle(cornerRadius:14))
    }

    private func number(_ title: String, _ field: Binding<Double>) -> some View {
        HStack {
            Text(title); Spacer()
            TextField(title,value:field,format:.number.precision(.fractionLength(0...6)))
                .monospacedDigit().multilineTextAlignment(.trailing).frame(width:96)
        }
    }

    private func vector(_ field: Binding<SIMD3<Double>>) -> some View {
        HStack {
            ForEach(0..<3,id:\.self) { i in
                Text(["X","Y","Z"][i]).foregroundStyle(.secondary)
                TextField("mm",value:Binding(get:{ field.wrappedValue[i] },set:{ field.wrappedValue[i] = $0 }),
                          format:.number.precision(.fractionLength(0...5)))
            }
        }
    }

    private var direction: some View {
        Picker("Axis",selection:$options.axis) {
            ForEach(ScanModeling.Axis.allCases,id:\.self) { Text($0.rawValue.uppercased()).tag($0) }
        }.pickerStyle(.segmented)
    }

    private func landmarksEditor(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).font(.callout.weight(.medium))
            TextEditor(text:text)
                .accessibilityLabel(label + " landmarks")
                .font(.body.monospaced()).scrollContentBackground(.hidden)
                .padding(6).frame(height:88)
                .background(.quaternary,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).stroke(.secondary.opacity(0.3)))
                .overlay(alignment:.topLeading) {
                    if text.wrappedValue.isEmpty {
                        Text("x   y   z").font(.body.monospaced()).foregroundStyle(.secondary)
                            .padding(10).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
    }

    @ViewBuilder private var importControls: some View {
        Text("Reference geometry").font(.headline)
        Text("STL, OBJ, PLY or XYZ · 32 MB maximum").foregroundStyle(.secondary)
        number("mm per file unit",$options.scale)
        number("Voxel size",$options.voxelMM)
        number("Noise radius",$options.noiseRadiusMM)
        if options.noiseRadiusMM > 0 {
            Stepper("Minimum neighbors   \(options.minNeighbors)",value:$options.minNeighbors,in:1...128)
        }
        Text("Zero leaves a filter off. Scale and filters apply to incoming points or to the current scan when you choose Process.").font(.callout).foregroundStyle(.secondary)
        HStack {
            Button(scan == nil ? "Choose Scan…" : "Replace…") { choose(.load) }.buttonStyle(.borderedProminent)
            if scan != nil {
                Button("Process") { run(.clean) }
                Button("Remove") { run(.remove) }
            }
        }
        if let scan {
            Divider()
            HStack {
                Text("Bounds · X, Y, Z").font(.headline)
                Spacer()
                Button("Find Shapes →") { stage = .shape; run(.recognize) }.buttonStyle(.borderedProminent)
            }
            Text([scan.minimum,scan.maximum].map { p in String(format:"%.3f   %.3f   %.3f",p.x,p.y,p.z) }.joined(separator:"\n"))
                .font(.callout.monospacedDigit()).textSelection(.enabled)
            Divider()
            HStack {
                Text("Align another scan").font(.headline)
                Spacer()
                Button("Align and Merge…") { choose(.merge) }
            }
            Text("Match at least three noncollinear points after scaling. Enter one x y z per line, in mm.").foregroundStyle(.secondary)
            HStack {
                landmarksEditor("Incoming",$from)
                landmarksEditor("Fixed",$to)
            }
        }
    }

    @ViewBuilder private var recognitionControls: some View {
        Text("Measure geometry").font(.headline)
        direction
        number("Fit tolerance",$options.toleranceMM)
        Toggle("Limit to region",isOn:$crop).onChange(of:crop) { _,enabled in
            if enabled, let scan { low = scan.minimum; high = scan.maximum }
        }
        if crop {
            Text("Minimum"); vector($low)
            Text("Maximum"); vector($high)
        }
        Button("Analyze Scan") { run(.recognize) }.disabled(scan == nil)
        if let report = selection {
            ForEach(report.candidates,id:\.index) { fit in
                Button {
                    options.candidate = fit.index
                    clear()
                } label: {
                    HStack {
                        Image(systemName:fit.index == options.candidate ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(fit.canCreate ? Color.accentColor : Color.secondary)
                        VStack(alignment:.leading,spacing:4) {
                            Text(fit.summary)
                            Text(String(format:"%d points   ·   %.4f mm RMS   ·   %.4f peak",fit.support,fit.rmsMM,fit.peakMM))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!fit.canCreate)
            }
            ForEach(report.warnings,id:\.self) { Text($0).foregroundStyle(.secondary).font(.callout) }
            if let fit = report.candidates.first(where: { $0.index == options.candidate && $0.canCreate }) {
                Divider()
                if stage == .shape {
                    number("Extrusion or wall",$options.depthMM)
                    apply(.reconstruct, "Create Solid")
                } else {
                    if fit.surface == nil {
                        if stage == .design {
                            Picker("Part",selection:$operation) {
                                Text("Sleeve").tag(ScanStudio.Action.sleeve)
                                Text("Pocket").tag(ScanStudio.Action.pocket)
                            }.pickerStyle(.segmented)
                            if operation == .pocket { number("Floor",$options.floorMM) }
                        }
                        number("Full depth",$options.depthMM)
                    } else {
                        Text("Conforming cover · Gap measured along the selected positive axis.").foregroundStyle(.secondary)
                    }
                    number("Clearance per side",$options.clearanceMM)
                    number("Wall",$options.wallMM)
                    if study.trials.last != nil { Toggle("Apply latest gap correction",isOn:$options.useCorrection) }
                    if stage == .trial { number("Coupon fraction",$options.couponFraction) }
                    apply(stage == .trial ? .coupon : fit.surface == nil ? operation : .cover,
                          stage == .trial ? "Make Coupon" : "Create Part")
                }
            }
        }
    }

    @ViewBuilder private var linkControls: some View {
        Text("Drive a length").font(.headline)
        Text("Name a new parameter or replace an existing length formula. Use it in sketch dimensions or feature expressions.").foregroundStyle(.secondary)
        TextField("Parameter name",text:$options.parameter)
        Picker("Source",selection:$options.measurementID) {
            Text("Scan extent").tag(CADID?.none)
            ForEach(manifest.photoMeasurements) { r in Text(r.name + " · " + r.source.rawValue).tag(Optional(r.id)) }
        }
        if options.measurementID == nil { direction }
        number("Add offset",$options.offsetMM)
        apply(.link,"Link Length")
        Divider()
        Text("Saved links").font(.headline)
        if study.links.isEmpty { Text("Add readings in File → Photo References or load a scan.").foregroundStyle(.secondary) }
        ForEach(study.links,id:\.parameterID) { link in
            HStack {
                VStack(alignment:.leading) {
                    let name = manifest.parameterName(for:link.parameterID)
                    Text(name ?? "Missing parameter")
                    let current = name.flatMap { try? manifest.parameterValues()[$0]?.value }
                    let proposed = try? study.reading(link,in:manifest)
                    Text(value(current) + " → " + value(proposed)).font(.caption).monospacedDigit()
                }
                Spacer()
                Button("Unlink") { run(.unlink,id:link.parameterID) }
            }
        }
        if !study.links.isEmpty {
            Text("Refresh all links after recalibrating. Review the rebuilt bodies before applying.").font(.callout)
            apply(.refresh,"Update All")
        }
        ForEach(result.features,id:\.id) { f in Text(f.name).foregroundStyle(.secondary) }
    }

    private func value(_ x: Double?) -> String { x.map { String(format:"%.4f mm",$0) } ?? "Unavailable" }

    private var bodies: [BodyRecord] {
        let ids = Set(document.photoBodies.map(\.id))
        return manifest.bodies.filter { ids.contains($0.id) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    @ViewBuilder private var fitControls: some View {
        Text("Deviation from a body").font(.headline)
        TextField("Filter visible bodies",text:$search).onChange(of:search) { _,_ in options.bodyID = nil }
        Picker("Body",selection:$options.bodyID) {
            Text("Choose…").tag(CADID?.none)
            ForEach(bodies) { b in Text(b.name).tag(Optional(b.id)) }
        }
        number("Contact tolerance",$options.toleranceMM)
        number("Uncertainty ±",$options.uncertaintyMM)
        Text("Body start offset → current position").font(.callout)
        vector($options.insertionMM)
        Stepper("Insertion steps   \(options.steps)",value:$options.steps,in:1...128)
        HStack { Text("Sample limit"); Spacer(); TextField("Sample limit",value:$options.sampleLimit,format:.number).frame(width:96) }
        Button("Check Fit") { run(.fit) }.buttonStyle(.borderedProminent).disabled(options.bodyID == nil || scan == nil)
        if let f = result.fit {
            Divider()
            Text("\(f.samples.count) samples   ·   \(f.patches.count) contact patches").font(.headline)
            Text("\(f.contactCount) contact   ·   \(f.intrusionCount) inside   ·   \(f.uncertainCount) uncertain")
            Text("Range   \(value(f.minimumMM)) to \(value(f.maximumMM))")
            Text("Worst   \(value(f.worstMM)) at \(Int((100*f.worstFraction).rounded()))% travel")
            if !f.signed { Text("Open or inconsistent mesh. Distance only, no inside test.").foregroundStyle(.orange) }
            ForEach(Array(f.patches.prefix(10).enumerated()),id:\.offset) { i,p in
                Text(String(format:"%d   ·   %.2f, %.2f, %.2f mm   ·   %d points",i+1,p.center.x,p.center.y,p.center.z,p.count))
                    .font(.caption).monospacedDigit()
            }
        }
        Text("Only measured points and sampled positions are checked. Missing surfaces and intervening motion can hide interference.").foregroundStyle(.secondary)
    }

    @ViewBuilder private var trialControls: some View {
        Text("Test a small section").font(.headline)
        Text("Create a coupon, export its body as STL and print at actual size. Measure the gap on one side.").foregroundStyle(.secondary)
        number("Target gap",$options.targetMM)
        number("Measured gap",$options.measuredMM)
        HStack {
            Button("Record Trial") { run(.record) }
            if !study.trials.isEmpty { Button("Clear Trials") { run(.resetTrials) } }
        }
        ForEach(Array(study.trials.suffix(4).enumerated()),id:\.offset) { _,t in
            Text(String(format:"%.3f requested   ·   %.3f measured   ·   %+.3f mm",t.targetMM,t.measuredMM,t.correctionMM)).font(.caption)
        }
        Divider()
    }

    private func apply(_ action: ScanStudio.Action,_ title: String) -> some View {
        HStack {
            Button("Preview") { run(action,preview:true) }
            Button(title) { run(action) }.buttonStyle(.borderedProminent)
        }
    }

    private func clear() { result = .init(); problem = "" }
    private func invalidate() { selection = nil; clear() }

    private func choose(_ action: ScanStudio.Action) {
        guard job == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = ["obj","ply","xyz","stl"].compactMap { UTType(filenameExtension:$0) }
        picker.begin { response in
            if response == .OK, let url = picker.url { run(action,path:url) }
        }
    }

    private func landmarks(_ text: String) throws -> [SIMD3<Double>] {
        try text.split(whereSeparator:\.isNewline).map { line in
            let fields = line.split { $0 == "," || $0.isWhitespace }
            guard fields.count == 3, let x = Double(fields[0]), let y = Double(fields[1]), let z = Double(fields[2]) else {
                throw MCPFailure("Use one x y z landmark per line.")
            }
            return [x,y,z]
        }
    }

    private func run(_ action: ScanStudio.Action, preview: Bool = false, path: URL? = nil, id: CADID? = nil) {
        guard job == nil else { return }
        var command = options
        command.action = action; command.preview = preview; command.path = path
        command.parameterID = id
        if action == .refresh { command.parameter = "" }
        if crop { command.regionMinMM = low; command.regionMaxMM = high }
        clear()
        job = Task { @MainActor in
            defer { job = nil }
            do {
                if action == .merge { command.source = try landmarks(from); command.target = try landmarks(to) }
                let output = try await command.run(document)
                if [.load,.clean,.merge,.remove].contains(action) {
                    selection = nil; crop = false; options.scale = 1
                    options.voxelMM = 0; options.noiseRadiusMM = 0
                }
                lastRevision = manifest.revision
                if action == .resetTrials { options.useCorrection = false }
                if let report = output.recognition {
                    selection = report
                    if action == .recognize, let best = report.candidates.first(where:\.canCreate) {
                        options.candidate = best.index
                        if let depth = best.depthMM { options.depthMM = depth }
                    }
                }
                tolerance = command.toleranceMM; uncertainty = command.uncertaintyMM
                result = output
            } catch { problem = error.localizedDescription }
        }
    }
}
