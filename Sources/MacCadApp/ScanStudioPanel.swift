import SwiftUI
import UniformTypeIdentifiers
import MacCadCore
import MacCadSketch

struct ScanStudioPanel: View {
    @ObservedObject var document: SceneDocument
    let close: () -> NSWindow?
    enum Stage: String, CaseIterable {
        case scan = "Scan", shape = "Rebuild", design = "Design", links = "Links", fit = "Fit", trial = "Prototype", rim = "Field Fit"
    }
    @State var stage = Stage.scan
    @State private var picking = false
    @State private var captureProgress: Double?
    @State var options = ScanStudio()
    @State private var runID = UUID()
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
    private struct ScriptReview: Identifiable {
        let id = UUID()
        let studio: ScriptStudio
    }
    @State private var scriptReview: ScriptReview?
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
                        case .rim: fieldControls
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
                    if let fraction = captureProgress {
                        Text("Matching photos · \(Int((fraction*100).rounded()))%")
                    } else { Text("Evaluating geometry…") }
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
        .sheet(item:$scriptReview) { review in
            ScriptStudioSheet(document:document,close:{ scriptReview = nil },studio:review.studio)
        }
        .onChange(of:stage) { _,_ in
            clear(); picking = false; options.useCorrection = false
        }
        .task(id:liveFit) { await recheckFit() }
        .onChange(of:options.axis) { _,_ in invalidate() }
        .onChange(of:options.toleranceMM) { _,_ in invalidate() }
        .onChange(of:crop) { _,_ in invalidate() }
        .onChange(of:low) { _,_ in invalidate() }
        .onChange(of:high) { _,_ in invalidate() }
        .onChange(of:manifest.revision) { _,r in if job == nil && lastRevision != r { invalidate(); options.field.picks = [] } }
        .onChange(of:options) { old,new in
            if job == nil && old.candidate == new.candidate && (result.preview || result.fit != nil || result.plan != nil) { clear() }
        }
        .onChange(of:operation) { _,_ in clear() }
    }

    private var viewport: some View {
        ZStack {
            if let scan {
                VStack(alignment:.leading,spacing:0) {
                    VStack(alignment:.leading,spacing:3) {
                        Text(scan.name).font(.headline).lineLimit(1)
                        Text("\(scan.points.count) points   ·   \(scan.triangles.count) faces").font(.caption)
                    }.padding(.horizontal,16).padding(.vertical,10)
                    scanCanvas(scan)
                    scanLegend(scan)
                }
                .background(Color(red:0.042,green:0.071,blue:0.105))
                .environment(\.colorScheme,.dark).foregroundStyle(.white)
            } else {
                Color(red:0.042,green:0.071,blue:0.105)
                VStack(spacing:16) {
                    Image(systemName:"cube.transparent").font(.system(size:60,weight:.light)).foregroundStyle(.cyan)
                    Text("Design around a real part").font(.title2.weight(.medium))
                    Text("Start with overlapping photos, a point cloud or a mesh.\nKeep the measurements with your design.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Choose Scan…") { choose(.load) }.buttonStyle(.borderedProminent)
                }.environment(\.colorScheme,.dark)
            }
        }.clipShape(RoundedRectangle(cornerRadius:14))
    }

    private func scanCanvas(_ scan: ScanObservation) -> some View {
        GeometryReader { area in
            Canvas { context,size in
                context.withCGContext { c in
                    c.translateBy(x:0,y:size.height); c.scaleBy(x:1,y:-1)
                    ScanStudioPlot.draw(c,size:size,scan:scan,fit:result.fit,tolerance:tolerance,uncertainty:uncertainty,
                        yaw:yaw + drag.width/160,pitch:pitch + drag.height/160,zoom:zoom,overlay:result.overlay,rim:result.plan)
                }
                if stage == .scan {
                    let project = ScanStudioPlot.projection(size,scan,yaw+drag.width/160,pitch+drag.height/160,zoom)
                    var line = Path()
                    for (n,i) in options.field.picks.enumerated() where scan.points.indices.contains(i) {
                        let q = project(scan.points[i]), here = CGPoint(x:q.x,y:size.height-q.y)
                        if n == 0 { line.move(to:here) } else { line.addLine(to:here) }
                        context.fill(Path(ellipseIn:CGRect(x:here.x-6,y:here.y-6,width:12,height:12)),with:.color(.orange))
                        context.draw(Text(["A","B","C"][n]).bold().foregroundColor(.white),at:CGPoint(x:here.x,y:here.y-18))
                    }
                    context.stroke(line,with:.color(.orange),lineWidth:2)
                }
            }
            .onTapGesture { point in
                guard picking, job == nil, options.field.picks.count < 3,
                      let i = ScanStudioPlot.nearest(point,size:area.size,scan:scan,yaw:yaw,pitch:pitch,zoom:zoom),
                      !options.field.picks.contains(i) else { return }
                options.field.picks.append(i)
                if options.field.picks.count == 3 { picking = false }
            }
            .gesture(DragGesture().updating($drag) { v,state,_ in state = v.translation }
                .onEnded { v in yaw += v.translation.width/160; pitch += v.translation.height/160 })
            .accessibilityLabel("Scan of \(scan.name), \(scan.points.count) points")
        }.clipped()
    }

    private func scanLegend(_ scan: ScanObservation) -> some View {
        VStack(alignment:.leading) {
            if stage == .rim {
                if let plan = result.plan {
                    let check = plan.clearance
                    let span = check.sampledDepthMM < 1e-9 ? "Top plane only" :
                        String(format:"Depth sampled %.2f of %.2f mm",check.sampledDepthMM,check.depthMM)
                    Label("\(span)   ·   \(check.samples) of \(plan.samples) points",
                          systemImage:check.sampledDepthMM < 1e-9 ? "exclamationmark.triangle" : "scope")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(check.sampledDepthMM < 1e-9 ? Color.orange : Color.mint)
                        .lineLimit(2)
                } else {
                    Text("No sampled result").font(.callout).foregroundStyle(.secondary)
                }
                Label("Dashed opening   ·   Ring marks the closest sample",systemImage:"scope")
                    .font(.caption.weight(.medium))
                    .opacity(result.plan == nil ? 0 : 1)
            }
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
            if study.needsScale { Label("Scale unverified · Calibrate in Scan",systemImage:"ruler").foregroundStyle(.orange) }
            else { Text(String(format:"%.3f × %.3f × %.3f mm",size.x,size.y,size.z)).monospacedDigit() }
            HStack {
                Button("Home") { yaw = 0.47; pitch = 0.86; zoom = 1 }
                Button("Top") { yaw = 0; pitch = .pi/2 }
                Button("Front") { yaw = 0; pitch = 0 }
                Button("Side") { yaw = -.pi/2; pitch = 0 }
                Spacer()
                Slider(value:$zoom,in:0.2...5).accessibilityLabel("Zoom").frame(maxWidth:130)
            }.controlSize(.small)
        }.padding(.horizontal,16).padding(.vertical,10)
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
        Label("Reconstruct from photos",systemImage:"camera.aperture").font(.headline)
        Text("Walk around one stationary object. Keep adjacent views overlapping. Use a folder of 6–200 photos.").font(.callout).foregroundStyle(.secondary)
        Toggle("Separate object from background",isOn:$options.field.masking)
        Button(scan == nil ? "Choose Photo Folder…" : "Replace from Photos…") { choose(.photos) }
            .disabled(!PhotoCaptureCloud.supported)
        if let capture = study.capture {
            Text("\(capture.photos) photos · \(capture.skipped) skipped · \(capture.originalCount) reconstructed points").font(.caption)
        }
        if scan != nil {
            Divider()
            Label("Set scale",systemImage:"ruler").font(.headline)
            Text("Tap A and B on the cloud. Add C on the same plane to set +Y, with A → B along +X. Orbit to check your picks.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Toggle("Pick points",isOn:$picking).toggleStyle(.button).disabled(options.field.picks.count == 3)
                Button("Reset") { options.field.picks = []; picking = false }
                Text("\(options.field.picks.count) picked").font(.caption)
            }
            if options.field.picks.isEmpty { direction }
            number(options.field.picks.isEmpty ? "Known full axis span" : "Known A–B length",$options.field.spanMM)
            HStack {
                Button("Calibrate") { run(.calibrate) }.disabled(options.field.spanMM <= 0 || options.field.picks.count == 1)
                Button("Field Fit →") { stage = .rim }.disabled(study.needsScale)
            }
        }
        Divider()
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

    private func pair(_ title: String, _ field: Binding<SIMD2<Double>>) -> some View {
        HStack {
            Text(title)
            Spacer()
            ForEach(0...1,id:\.self) { i in
                TextField(i == 0 ? "Width" : "Height",value:Binding(get:{ field.wrappedValue[i] },set:{ field.wrappedValue[i] = $0 }),
                          format:.number.precision(.fractionLength(0...4))).frame(width:72).monospacedDigit()
            }
        }
    }
    private struct LiveFit: Equatable {
        var request: ScanStudio
        let revision: UInt64
    }

    private var liveFit: LiveFit? {
        guard stage == .rim, scan != nil, !study.needsScale else { return nil }
        var request = options
        request.action = .measureRim
        if crop { request.regionMinMM = low; request.regionMaxMM = high }
        return LiveFit(request:request, revision:manifest.revision)
    }

    // Editing stays enabled. An explicit preview or create always wins,
    // even if it finishes before this background analysis does.
    @MainActor private func recheckFit() async {
        guard let key = liveFit else { return }
        let id = runID
        func current() -> Bool {
            !Task.isCancelled && job == nil && runID == id && liveFit == key
        }
        do {
            try await Task.sleep(for:.milliseconds(100))
            guard current(), result.plan == nil else { return }
            let output = try await key.request.run(document)
            guard current() else { return }
            lastRevision = key.revision
            result = output
            if let point = output.plan?.clearance.pointMM {
                result.message = String(format:"Closest sample   ·   X %.3f    Y %.3f    Z %.3f mm",point.x,point.y,point.z)
            }
            problem = ""
        } catch {
            if current() { problem = error.localizedDescription }
        }
    }

    // Local XY section, independent of the perspective of the main plot.
    // Show the exact analytic opening, not a tessellated approximation.
    private func fitDetail(_ plan: ScanStudio.FitPlan, color: Color) -> some View {
        let check = plan.clearance
        return Canvas { context, size in
            let middle = (check.wallPointMM + check.pointMM) / 2
            let scale = size.width / max(1.5,abs(check.minimumMM)*3)
            func xy(_ p: SIMD3<Double>) -> CGPoint {
                CGPoint(x:size.width/2 + (p.x-middle.x)*scale,y:size.height/2 - (p.y-middle.y)*scale)
            }
            let center = xy(plan.centerMM)
            let w = plan.openingMM.x * scale, h = plan.openingMM.y * scale
            let frame = CGRect(x:center.x-w/2,y:center.y-h/2,width:w,height:h)
            let pocket = Path(roundedRect:frame,cornerRadius:check.radiusMM*scale,style:.circular)
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(color.opacity(0.18)))
            context.fill(pocket,with:.color(Color(red:0.04,green:0.08,blue:0.12)))
            context.stroke(pocket,with:.color(color),lineWidth:2)
            let wall = xy(check.wallPointMM), sample = xy(check.pointMM)
            var line = Path()
            line.move(to:wall); line.addLine(to:sample)
            context.stroke(line,with:.color(.white),style:StrokeStyle(lineWidth:1.5,dash:[3,2]))
            context.fill(Path(ellipseIn:CGRect(x:wall.x-3,y:wall.y-3,width:6,height:6)),with:.color(.white))
            let dot = Path(ellipseIn:CGRect(x:sample.x-5,y:sample.y-5,width:10,height:10))
            context.fill(dot,with:.color(.cyan))
            context.stroke(dot,with:.color(.white),lineWidth:1)
        }.frame(width:76,height:76).background(Color(red:0.04,green:0.08,blue:0.12))
            .clipShape(RoundedRectangle(cornerRadius:9))
            .accessibilityLabel("Top view of the closest scan point and the inside wall")
    }

    private func clearanceCard(_ plan: ScanStudio.FitPlan) -> some View {
        let check = plan.clearance
        let singlePlane = check.sampledDepthMM < 1e-9
        let clear = check.condition == "clear" && !singlePlane
        let color: Color = clear ? .mint : check.condition == "interference" ? .red : .orange
        let title = ["interference":"Overlap","tight":"Tight fit","uncertain":"Uncertain"][check.condition] ?? "Minimum gap"
        return VStack(alignment:.leading,spacing:7) {
            HStack {
                Label(title,systemImage:clear ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                Spacer()
                Text(String(format:"%.3f mm",check.condition == "interference" ? -check.minimumMM : check.minimumMM)).monospacedDigit()
            }.font(.headline).foregroundStyle(color)
            Text("Proposed opening   " + pairText(plan.openingMM)).font(.callout.weight(.medium))
            HStack(spacing:10) {
                fitDetail(plan,color:color)
                VStack(alignment:.leading,spacing:5) {
                    Text(check.advice).font(.callout).fixedSize(horizontal:false,vertical:true)
                    if let radius = check.maxRadiusForGapMM, radius < check.radiusMM,
                       check.minimumMM + 1e-9 < options.clearanceMM {
                        Button(String(format:"Use %.3f mm radius",radius)) { options.field.cornerMM = radius }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            if singlePlane {
                Text("Only the top plane was sampled. Check farther down the seat.").font(.callout.weight(.medium))
            }
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(color.opacity(0.1),in:RoundedRectangle(cornerRadius:10))
    }

    private func kitControls(_ kit: ScanStudio.FieldKit) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(String(format:"Kit recipe   ·   %.3f mm gap   ·   %.2f mm seat",
                        kit[.gap],kit[.seat])).font(.callout.weight(.medium))
            HStack {
                Button("Use kit values") {
                    kit.load(into:&options)
                }.help("Copy both readings, gap, radius, seat and opening corrections into this proposal")
                Button("Review in Script Studio") {
                    guard let plan = result.plan else { return }
                    do {
                        let values = try kit.proposed(options,plan:plan)
                        let studio = ScriptStudio(document:document)
                        studio.values = values
                        studio.previewOnOpen = false
                        if !studio.python.isEmpty {
                            studio.status = "Field Fit proposal · Preview to compare. Apply updates both parts."
                        }
                        scriptReview = ScriptReview(studio:studio)
                    } catch { problem = error.localizedDescription }
                }.disabled(result.plan == nil || !document.canReviewDesign || document.workflowRecording != nil)
            }.controlSize(.small)
            if options.field.kitCorrectionMM != .zero && !options.useCorrection {
                HStack {
                    Text("Kit correction   " + pairText(options.field.kitCorrectionMM)).font(.caption)
                    Button("Clear") { options.field.kitCorrectionMM = .zero }.controlSize(.small)
                }
            }
        }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.accentColor.opacity(0.1),in:RoundedRectangle(cornerRadius:10))
    }

    @ViewBuilder private var fieldControls: some View {
        Label("Opening proposal · Solids unchanged",systemImage:"rectangle.dashed").font(.headline)
        if scan == nil || study.needsScale {
            Text("Load and calibrate a scan first.").foregroundStyle(.secondary)
            Button("Go to Scan") { stage = .scan }
        } else {
            if let kit = ScanStudio.FieldKit(manifest.scriptRecipe) { kitControls(kit) }
            Text("Seat from +Z. Use zero for the scanned width or height.").font(.callout).foregroundStyle(.secondary)
            Toggle("Limit to region",isOn:$crop).onChange(of:crop) { _,enabled in
                if enabled, let scan { low = scan.minimum; high = scan.maximum }
            }
            if crop { Text("Minimum"); vector($low); Text("Maximum"); vector($high) }
            number("Outside width · X",$options.field.widthMM)
            number("Outside height · Y",$options.field.heightMM)
            number("Gap per side",$options.clearanceMM)
            number("Inside corner radius",$options.field.cornerMM)
            number("Seating depth",$options.depthMM)
            if let plan = result.plan {
                clearanceCard(plan)
                VStack(alignment:.leading,spacing:6) {
                    ForEach(plan.readings,id:\.axis) { r in
                        Text(r.axis + " · " + value(r.observedMM) + " observed").font(.caption.bold())
                        Text(r.question).font(.callout)
                    }
                    if let gap = plan.measuredGapMM {
                        Divider()
                        Text("Last print · " + plan.verdict).font(.headline)
                        Text("Last gap   " + pairText(gap))
                        Text("Correction   " + pairText(plan.correctionMM))
                    }
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.cyan.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
            }
            Divider()
            Text("Gauge and cap").font(.headline)
            number("Wall",$options.wallMM)
            number("Closed end",$options.floorMM)
            number("Gauge fraction",$options.couponFraction)
            apply(.fieldGauge,"Create Gauge")
            apply(.fieldCap,"Create Cap")
            Text("Export the gauge alone. Undo it before creating a cap in the same place.").font(.callout).foregroundStyle(.secondary)
            Divider()
            Text("Check the printed opening").font(.headline)
            TextField("Part · printer · material · orientation",text:$options.field.profile)
            if let saved = study.coupons, !saved.isEmpty {
                Menu("Saved processes") {
                    ForEach(Set(saved.map(\.profile)).sorted(),id:\.self) { name in
                        Button(name) { options.field.profile = name; options.useCorrection = false }
                    }
                }
            }
            if let plan = result.plan {
                Button("Use proposed opening for CAD") { options.field.designedMM = plan.openingMM }
            }
            pair("CAD · X / Y",$options.field.designedMM)
            pair("Actual · X / Y",$options.field.actualMM)
            number("Gap tolerance ±",$options.toleranceMM)
            number("Uncertainty ±",$options.uncertaintyMM)
            HStack {
                Button("Record") { run(.recordRim) }
                Button("Clear Process") { run(.clearRim) }
            }
            Toggle("Apply median correction",isOn:$options.useCorrection)
            Text("Use one process per interface. Verify the corrected dimensions with a fresh gauge.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func pairText(_ v: SIMD2<Double>) -> String { String(format:"%.3f × %.3f mm",v.x,v.y) }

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
        if action == .photos {
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.prompt = "Reconstruct"
        } else { picker.allowedContentTypes = ["obj","ply","xyz","stl"].compactMap { UTType(filenameExtension:$0) } }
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
        runID = UUID()
        var command = options
        command.action = action; command.preview = preview; command.path = path
        command.parameterID = id
        if action == .refresh { command.parameter = "" }
        if crop { command.regionMinMM = low; command.regionMaxMM = high }
        clear()
        job = Task { @MainActor in
            defer { job = nil; captureProgress = nil }
            do {
                if action == .merge { command.source = try landmarks(from); command.target = try landmarks(to) }
                if action == .photos { captureProgress = 0 }
                let output = try await command.run(document) { fraction in
                    Task { @MainActor in if captureProgress != nil { captureProgress = fraction } }
                }
                if [.photos,.calibrate,.load,.clean,.merge,.remove].contains(action) {
                    selection = nil; crop = false; options.scale = 1; picking = false
                    options.field = ScanStudio.Field(); options.useCorrection = false
                    options.voxelMM = 0; options.noiseRadiusMM = 0
                }
                lastRevision = manifest.revision
                if action == .resetTrials || action == .clearRim { options.useCorrection = false }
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
