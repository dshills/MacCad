import AppKit
import SwiftUI
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers
import simd

/// The input canvas always uses the oriented source image. All tools share
/// this transform, including calibration on an unrectified perspective photo.
private struct ReferenceCanvas: View {
    let image: CGImage
    let pins: [Point2]
    let paths: [(points: [Point2], selected: Bool)]
    let crop: Bool
    let zoom: Double
    let pick: (Point2) -> Void

    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / Double(image.width), geo.size.height / Double(image.height)) * zoom
            let size = CGSize(width: Double(image.width)*scale, height: Double(image.height)*scale)
            ScrollView([.horizontal,.vertical]) {
                Image(decorative: image, scale: 1)
                    .resizable().frame(width: size.width, height: size.height)
                    .overlay { marks(scale) }
                    .contentShape(Rectangle())
                    .onTapGesture { p in pick(Point2(p.x/scale, p.y/scale)) }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
        }

    }

    private func marks(_ scale: Double) -> some View {
        Canvas { ctx, _ in
            func screen(_ p: Point2) -> CGPoint { CGPoint(x:p.x*scale, y:p.y*scale) }
            for item in paths {
                var path = Path()
                path.addLines(item.points.map(screen))
                path.closeSubpath()
                ctx.stroke(path, with: .color(.black.opacity(0.55)), lineWidth: 3.5)
                ctx.stroke(path, with: .color(item.selected ? .cyan : .gray), lineWidth: 2)
            }
            var chain = Path()
            if crop, pins.count == 2 {
                let a = screen(pins[0]), b = screen(pins[1])
                chain.addRect(CGRect(x:a.x,y:a.y,width:b.x-a.x,height:b.y-a.y).standardized)
            } else if pins.count > 1 {
                chain.addLines(pins.map(screen))
                if pins.count == 4 { chain.closeSubpath() }
            }
            ctx.stroke(chain, with: .color(.black.opacity(0.6)), lineWidth: 3)
            ctx.stroke(chain, with: .color(.cyan), style: StrokeStyle(lineWidth: 1.8, dash: [6,3]))
            for (i,pin) in pins.enumerated() {
                let p = screen(pin)
                let dot = Path(ellipseIn:CGRect(x:p.x-5,y:p.y-5,width:10,height:10))
                ctx.fill(dot,with:.color(.cyan))
                ctx.stroke(dot,with:.color(.black),lineWidth:1)
                let label = CGPoint(x:p.x + (pin.x < Double(image.width)/2 ? 16 : -16),
                                    y:p.y + (pin.y < Double(image.height)/2 ? 16 : -16))
                ctx.fill(Path(ellipseIn:CGRect(x:label.x-9,y:label.y-9,width:18,height:18)),with:.color(.black.opacity(0.8)))
                ctx.draw(Text("\(i+1)").font(.caption.bold()).foregroundColor(.white), at:label)
            }
        }.allowsHitTesting(false)
    }
}

struct PhotoReferencePanel: View {
    @ObservedObject var document: SceneDocument
    let close: () -> NSWindow?
    private enum Stage: String, CaseIterable { case scale = "Calibrate", trace = "Trace", measure = "Measure", register = "3D points", verify = "Verify" }
    @State private var zoom = 1.0
    @State private var stage = Stage.scale
    @State private var draft: PhotoReference?
    @State private var image: CGImage?
    @State private var busy = false
    @State private var message = ""
    @State private var problem = ""
    @State private var picking = [Point2]()
    @State private var crop = [Point2]()
    @State private var options = PhotoTrace.Options()
    @State private var design = PhotoTrace.Design()
    @State private var traceResult: PhotoAnalysis.Trace?
    private var loops: [PhotoTrace.Loop] { traceResult?.loops ?? [] }
    @State private var chosen = Set<Int>()
    @State private var dimension = ""
    @State private var source = PhotoMeasurement.Source.photo
    @State private var value = 10.0
    @State private var uncertainty = 0.2
    @State private var picks = [CADID:Point2]()
    @State private var stations = [PhotoLandmark]()
    @State private var datum = SIMD3<Double>.zero
    @State private var closed = false
    @State private var maximum = 0.5
    @State private var bodyID: CADID?
    @State private var tolerance = 0.3
    @State private var comparison: PhotoVerification?
    @State private var overlay: CGImage?
    @State private var removing = false

    private var refs: [PhotoReference] { document.part.package.manifest.photoReferences }
    private var readings: [PhotoMeasurement] { document.part.package.manifest.photoMeasurements }
    private var revision: UInt64 { document.part.package.manifest.revision }
    private var stored: PhotoReference? { refs.first { $0.id == draft?.id } }
    private var dirty: Bool { draft != stored }
    private var selected: [PhotoTrace.Loop] { loops.filter { chosen.contains($0.index) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button(action: importPhoto) { Label("Add Photo…", systemImage: "photo.badge.plus") }.disabled(dirty || !stations.isEmpty)
                if !refs.isEmpty {
                    Picker("Reference", selection: Binding(get: { stored?.id }, set: { id in
                        load(refs.first { $0.id == id })
                    })) {
                        if stored == nil { Text("New reference").tag(CADID?.none) }
                        ForEach(refs) { r in Text(r.name + "  ·  " + r.plane.rawValue).tag(Optional(r.id)) }
                    }.labelsHidden().disabled(dirty).frame(maxWidth: 235)
                }
                Spacer()
                Picker("Step",selection:$stage) {
                    ForEach(Stage.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(draft == nil || dirty)
            }.padding(14)
            Divider()
            if let binding = Binding($draft), let image {
                HStack(spacing: 0) {
                    workspace(binding.wrappedValue, image)
                    Divider()
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            switch stage {
                            case .scale: setup(binding)
                            case .trace: trace
                            case .measure: measure(binding.wrappedValue)
                            case .register: register(binding.wrappedValue)
                            case .verify: verification
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
                    }.frame(width:310)
                }
            } else {
                VStack(spacing:16) {
                    Image(systemName:"camera.viewfinder").font(.system(size:52,weight:.thin)).foregroundStyle(Color.accentColor)
                    Text("Start with a known distance").font(.title2.bold())
                    Text("Photograph a flat part beside a ruler. Use a contrasting background\nand keep the ruler in the same plane as the outline.").multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Choose a Photo…",action:importPhoto).buttonStyle(.borderedProminent)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange).textSelection(.enabled) }
                else { Text(message).foregroundStyle(.secondary) }
                Spacer()
                Button(dirty ? "Discard and Close" : "Done") { _ = close() }.keyboardShortcut(.cancelAction)
            }.lineLimit(3).padding(12)
        }.disabled(busy)
        .onAppear { if draft == nil { load(refs.first) } }
        .onChange(of:stage) { _,_ in clearFeedback(); picking = [] }
        .onChange(of:options) { _,_ in resetTrace() }
        .onChange(of:refs) { previous, _ in
            if !stations.isEmpty {
                stations = []; picks = [:]
                problem = "The references changed. Mark the 3D path again."
            }
            if let draft, previous.contains(draft), draft != stored { load(stored ?? refs.first) }
        }
        .onChange(of:revision) { _,_ in
            invalidateComparison()
            if let traceResult, traceResult.source != stored { resetTrace() }
        }
        .onChange(of:stage == .verify ? document.photoBodies.map(\.id) : []) { _,visible in
            guard stage == .verify else { return }
            if let bodyID, !visible.contains(bodyID) { self.bodyID = nil }
            invalidateComparison()
        }
        .confirmationDialog("Remove this reference?", isPresented:$removing) {
            Button("Remove Reference",role:.destructive) {
                perform {
                    let next = refs.filter { $0.id != draft?.id }
                    try document.savePhotos(next,readings)
                    picks = [:]; stations = []; load(next.first)
                }
            }
        }
    }

    private func workspace(_ ref: PhotoReference,_ original: CGImage) -> some View {
        let preview = stage == .verify ? overlay : nil
        return VStack(spacing:12) {
            HStack {
                Text(ref.name).bold().lineLimit(1)
                Spacer()
                Text("\(ref.image.width) × \(ref.image.height) px  ·  \(ref.plane.rawValue)").monospacedDigit().fixedSize()
                Divider().frame(height:16)
                HStack(spacing: 8) {
                    Button { zoom = max(1,zoom/2) } label: { Image(systemName: "minus.magnifyingglass") }.disabled(zoom <= 1)
                    Button(zoom == 1 ? "Fit" : "\(Int(zoom))×") { zoom = 1 }.frame(width: 28)
                    Button { zoom = min(16,zoom*2) } label: { Image(systemName: "plus.magnifyingglass") }.disabled(zoom >= 16)
                }.buttonStyle(.plain)
            }.foregroundStyle(.white.opacity(0.78))
            ReferenceCanvas(image:preview ?? original, pins:pins(ref), paths:paths(ref),
                            crop:stage == .trace, zoom:zoom) { pick($0,ref) }.id(ref.id)
            HStack {
                Image(systemName:"scope").foregroundStyle(.cyan)
                Text(hint).foregroundStyle(.white.opacity(0.86))
                Spacer()
            }.font(.callout)
        }.padding(18).background(LinearGradient(colors:[Color(red:0.12,green:0.16,blue:0.21),Color(red:0.05,green:0.06,blue:0.09)],startPoint:.top,endPoint:.bottom))
    }

    private var hint: String {
        switch stage {
        case .scale: return draft?.calibration.heightMM == nil ? "Pick two points along the positive horizontal axis of the part." : "Pick the four corners clockwise, starting at the upper left."
        case .trace: return loops.isEmpty ? "Click two opposite corners to limit the search, or trace the entire photo." : "Click a contour to include or exclude it. Cyan contours are selected."
        case .measure: return source == .photo ? "Click both ends of the distance to measure." : "Use the same name to compare readings from different sources."
        case .register: return "Pick a landmark, switch photos and mark the same point on another plane."
        case .verify: return overlay == nil ? "Select a body to compare with the traced contours." : "Cyan shows the trace. Green is within tolerance. Orange exceeds it."
        }
    }

    private func pins(_ r:PhotoReference) -> [Point2] {
        switch stage {
        case .scale: r.calibration.points
        case .measure: source == .photo ? picking : []
        case .trace: crop
        case .register: picks[r.id].map { [$0] } ?? []
        case .verify: []
        }
    }

    private func paths(_ r:PhotoReference) -> [(points:[Point2],selected:Bool)] {
        guard let map = try? r.mapping() else { return [] }
        if stage == .register {
            return stations.map { station in
                let v = map.pixel(r.plane.local(station.point)), d = Point2(5,0)
                return ([v-d,v+d], true)
            }.filter { $0.0.allSatisfy { abs($0.x)<1e8 && abs($0.y)<1e8 } }
        }
        guard stage == .trace || (stage == .verify && overlay == nil) else { return [] }
        return loops.map { ($0.points.map(map.pixel),chosen.contains($0.index)) }
    }

    private func pick(_ p:Point2,_ ref:PhotoReference) {
        guard ref.image.contains(p) else { return }
        clearFeedback()
        func next(_ list:[Point2],_ n:Int = 2) -> [Point2] { list.count >= n ? [p] : list+[p] }
        switch stage {
        case .scale:
            draft?.calibration.points = next(ref.calibration.points,ref.calibration.heightMM == nil ? 2 : 4)
        case .measure: picking = next(picking)
        case .register: picks[ref.id] = p
        case .trace:
            guard !loops.isEmpty, let map = try? ref.mapping() else { crop = next(crop); return }
            guard let world = try? map.checkedWorld(p) else {
                problem = "Choose a point on the calibrated plane within the workspace."
                return
            }
            let target = ref.plane.local(world)
            func distance(_ l:PhotoTrace.Loop) -> Double {
                var best = Double.infinity, last = l.points.last ?? .zero
                for v in l.points {
                    let d = v-last
                    let t = min(1,max(0,simd_dot(target-last,d)/max(1e-12,simd_length_squared(d))))
                    best = min(best,simd_distance_squared(target,last+t*d))
                    last = v
                }
                return best
            }
            guard let hit = loops.map({ ($0.index, distance($0)) }).min(by:{ $0.1 < $1.1 }) else { return }
            let mmPerPixel = simd_distance(target,map.millimeters(p+Point2(1,0)))
            let reach = max(mmPerPixel * Double(ref.image.width) * 0.025 / zoom, 0.05)
            if hit.1 <= reach*reach { select(hit.0,!chosen.contains(hit.0)) }
            else { message = "Click near an edge, or use the contour list." }
        case .verify: break
        }
    }

    private func clearFeedback() { problem = ""; message = "" }
    private func invalidateComparison() { comparison = nil; overlay = nil }
    private func resetTrace() { traceResult = nil; chosen = []; invalidateComparison() }
    private func load(_ ref:PhotoReference?) {
        clearFeedback()
        do {
            image = try ref?.image.cgImage()
            draft = ref; picking = []; crop = []; zoom = 1; resetTrace()
            if ref == nil { stage = .scale }
        } catch { problem = error.localizedDescription }
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; clearFeedback()
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { problem = error.localizedDescription }
        }
    }

    private func importPhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.heic]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            perform {
                let img = try await Task.detached { try PhotoImage(contentsOf:url) }.value
                let ref = PhotoReference(name:url.deletingPathExtension().lastPathComponent,image:img,
                                         calibration:.init(points:[],widthMM:0))
                stage = .scale
                load(ref)
            }
        }
    }

    private func number(_ title:String,_ field:Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title,value:field,format:.number.precision(.fractionLength(0...5)))
                .multilineTextAlignment(.trailing).monospacedDigit().frame(width:95)
        }
    }

    private func coordinates(_ xyz: Binding<SIMD3<Double>>) -> some View {
        HStack {
            ForEach(0..<3, id:\.self) { i in
                Text(["X","Y","Z"][i]).foregroundStyle(.secondary)
                TextField("mm", value:Binding(get:{ xyz.wrappedValue[i] },set:{ xyz.wrappedValue[i] = $0 }),
                          format:.number.precision(.fractionLength(0...5))).monospacedDigit()
            }
        }
    }

    private func setup(_ r:Binding<PhotoReference>) -> some View {
        let four = Binding(get:{ r.wrappedValue.calibration.heightMM != nil },set:{ on in
            r.wrappedValue.calibration.heightMM = on ? 0 : nil
            r.wrappedValue.calibration.points = []
        })
        let calibration = r.calibration
        return Group {
            Text("Reference plane").font(.headline)
            TextField("Photo name", text:r.name)
            Picker("Plane",selection:r.plane) {
                ForEach(PhotoPlane.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Divider()
            Text("Scale").font(.headline)
            Picker("Scale",selection:four) {
                Text("Two pins").tag(false)
                Text("Four corners").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            Text(four.wrappedValue ? "Mark a known rectangle on the part’s plane to correct perspective." : "Pin a measured span. The first pin sets the origin and the second sets the horizontal direction.").font(.callout).foregroundStyle(.secondary)
            number(four.wrappedValue ? "Width (mm)" : "Length (mm)",calibration.widthMM)
            if let h = Binding(calibration.heightMM) { number("Height (mm)",h) }
            HStack {
                Text("\(calibration.wrappedValue.points.count) of \(four.wrappedValue ? 4 : 2) pins").foregroundStyle(.secondary)
                Spacer()
                Button("Full Image") {
                    let w = Double(r.wrappedValue.image.width), h = Double(r.wrappedValue.image.height)
                    calibration.wrappedValue.points = four.wrappedValue ? [[0,0],[w,0],[w,h],[0,h]] : [[0,0],[w,0]]
                }
            }
            Text("First pin in world coordinates (mm)").font(.callout.bold())
            coordinates(calibration.origin)
            Divider()
            Toggle("Show behind matching sketches",isOn:r.visible)
            Slider(value:r.opacity,in:0...1) { Text("Opacity") }
            if !stations.isEmpty {
                Text("Finish or clear the 3D path before changing calibration.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Save Reference") {
                    let value = r.wrappedValue
                    perform {
                        let list = stored == nil ? refs + [value] : refs.map { $0.id == value.id ? value : $0 }
                        try document.savePhotos(list,readings)
                        stations = []; picks = [:]; resetTrace()
                        message = "Reference saved. Trace a profile or measure a distance."
                    }
                }.buttonStyle(.borderedProminent).disabled(!dirty || !stations.isEmpty)
                if dirty { Button("Discard") { load(stored ?? refs.first) } }
                else { Button("Remove…",role:.destructive) { removing = true }.disabled(!stations.isEmpty) }
            }
        }
    }

    private func select(_ index:Int,_ on:Bool) {
        if on { chosen.insert(index) } else { chosen.remove(index) }
        invalidateComparison()
    }

    private func detect() {
        guard let ref = stored else { return }
        var input = options
        if crop.count == 2 {
            input.minimumPixel = simd_min(crop[0],crop[1])
            input.maximumPixel = simd_max(crop[0],crop[1])
        }
        let snapshot = input
        resetTrace()
        perform {
            let results = try await document.photoAnalysis.trace(ref, options:snapshot)
            guard stored == ref else { throw SketchError.invalid("The reference changed. Trace it again.") }
            traceResult = results; chosen = Set(results.loops.map(\.index))
            message = loops.isEmpty ? "No closed contours. Try reversing the contrast or widening the crop." : "Found \(loops.count) closed contours. Review the inferred dimensions before making geometry."
        }
    }

    @ViewBuilder private var trace: some View {
        Text("Find profiles").font(.headline)
        Picker("Foreground",selection:$options.dark) {
            Text("Dark part").tag(true); Text("Light part").tag(false)
        }.pickerStyle(.segmented).labelsHidden()
        Toggle("Automatic threshold",isOn:Binding(get:{ options.threshold == nil },set:{ options.threshold = $0 ? nil : 0.5 }))
        if let threshold = Binding($options.threshold) { Slider(value:threshold,in:0...1) }
        number("Minimum area (mm²)",$options.minimumAreaMM2)
        number("Fit tolerance (mm)",$options.toleranceMM)
        Toggle("Fit smooth curves",isOn:$options.smooth)
        HStack {
            Button("Find Contours",action:detect).disabled(crop.count == 1)
            Button("Reset Crop") { crop = []; resetTrace() }.disabled(crop.isEmpty && loops.isEmpty)
        }
        if !loops.isEmpty {
            Divider()
            designControls
            Divider()
            HStack {
                Text("\(chosen.count) of \(loops.count) selected").bold()
                Spacer()
                Button("All") { chosen = Set(loops.map(\.index)); invalidateComparison() }
                Button("None") { chosen = []; invalidateComparison() }
            }
            LazyVStack(alignment:.leading,spacing:7) {
                ForEach(loops,id:\.index) { c in
                    Toggle(isOn:Binding(get:{ chosen.contains(c.index) },set:{ select(c.index,$0) })) {
                        VStack(alignment:.leading,spacing:2) {
                            Text("\(c.index+1)  \(c.kind == "roundedRectangle" ? "Rounded rectangle" : c.kind.capitalized)\(c.hole ? " · opening" : "")")
                            Text(dimensions(c)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func dimensions(_ c:PhotoTrace.Loop) -> String {
        if c.kind == "circle" { return String(format:"Ø %.2f mm    ·    error %.3f",c.sizeMM.x,c.errorMM) }
        return String(format:"%.2f × %.2f mm    ·    error %.3f",c.sizeMM.x,c.sizeMM.y,c.errorMM)
    }

    @ViewBuilder private var designControls: some View {
        Picker("Create",selection:$design.mode) {
            ForEach(PhotoTrace.Mode.allCases,id:\.self) { m in
                Text(m == .caseShell ? "Fitted case" : m.rawValue.capitalized).tag(m)
            }
        }
        if design.mode != .sketch {
            let single = [.ring,.caseShell,.pocket].contains(design.mode)
            Text(single ? "Select a single contour for the opening." : "Select one outer profile and its openings.").font(.callout).foregroundStyle(.secondary)
            number("Clearance (mm)",$design.clearanceMM)
            if design.mode != .plate { number("Wall (mm)",$design.wallMM) }
            number("Depth (mm)",$design.depthMM)
            if design.mode == .caseShell || design.mode == .pocket { number("Floor (mm)",$design.floorMM) }
        }
        HStack {
            Button("Check") { make(true) }
            Button("Create") { make(false) }.buttonStyle(.borderedProminent)
        }.disabled(chosen.isEmpty)
    }

    private func make(_ preview:Bool) {
        guard let ref = stored else { return }
        perform {
            let features = try await PhotoTrace.create(selected,reference:ref,design:design,in:document,revision:revision,preview:preview)
            message = (preview ? "Checked without saving · " : "Created · ") + features.map(\.name).joined(separator:" · ")
            if !preview { invalidateComparison() }
        }
    }

    @ViewBuilder private func measure(_ ref:PhotoReference) -> some View {
        Text("Compare dimensions").font(.headline)
        TextField("Dimension name, e.g. bolt pitch",text:$dimension)
        Picker("Source",selection:$source) {
            ForEach(PhotoMeasurement.Source.allCases,id:\.self) { s in Text(s.rawValue.capitalized).tag(s) }
        }.pickerStyle(.segmented).labelsHidden()
        if source != .photo { number("Distance (mm)",$value) }
        else if picking.count == 2, let map = try? ref.mapping() {
            if let a = try? map.checkedWorld(picking[0]), let b = try? map.checkedWorld(picking[1]) {
                Text(String(format:"≈ %.3f mm",simd_distance(a,b))).font(.title2.monospacedDigit())
            } else {
                Text("Pick both points on the calibrated plane within the workspace.").foregroundStyle(.orange)
            }
        }
        number("Uncertainty ± (mm)",$uncertainty)
        Button("Record Reading") {
            perform {
                let usePins = source == .photo
                let m = PhotoMeasurement(name:dimension.trimmingCharacters(in:.whitespacesAndNewlines),source:source,
                    valueMM:usePins ? nil : value,uncertaintyMM:uncertainty,referenceID:usePins ? ref.id : nil,
                    points:usePins ? picking : [])
                try document.savePhotos(refs,readings + [m])
                picking = []
            }
        }.disabled(dimension.isEmpty || source == .photo && picking.count != 2)
        Text("Compare readings by name. Orange indicates conflicting ranges. Recheck those dimensions before modeling.").font(.callout).foregroundStyle(.secondary)
        Divider()
        ForEach((try? PhotoMeasurement.resolve(readings,references:refs)) ?? []) { row in
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    Text(row.name).bold()
                    Text(String(format:"%@%.3f ± %.3f mm",row.estimated ? "≈ " : "",row.valueMM,row.uncertaintyMM)).monospacedDigit()
                    Text(row.source.rawValue.capitalized + (row.conflict ? " · Conflict" : row.preferred ? " · Preferred" : ""))
                        .font(.caption).foregroundStyle(row.conflict ? Color.orange : Color.secondary)
                }
                Spacer()
                Button { perform { try document.savePhotos(refs,readings.filter { $0.id != row.id }) } }
                label: { Image(systemName:"trash") }.help("Remove reading")
            }
        }
    }

    private var landmark: PhotoLandmark? {
        let samples = refs.compactMap { r in picks[r.id].map { (reference:r,pixel:$0) } }
        return try? PhotoLandmark.fit(samples)
    }

    @ViewBuilder private func register(_ r:PhotoReference) -> some View {
        Text("Match views").font(.headline)
        Text("Mark a point shared by two or more calibrated views on different planes. Use the photo menu to switch.").foregroundStyle(.secondary)
        ForEach(refs) { ref in
            HStack {
                Image(systemName:picks[ref.id] == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(picks[ref.id] == nil ? Color.secondary : Color.accentColor)
                Button(ref.name + " · " + ref.plane.rawValue) { load(ref) }.buttonStyle(.plain).lineLimit(1)
                Spacer()
                if picks[ref.id] != nil {
                    Button { picks[ref.id] = nil } label:{ Image(systemName:"xmark") }.buttonStyle(.plain)
                }
            }
        }
        DisclosureGroup("Align current pin to world (mm)") {
            coordinates($datum)
            Button("Move Reference") {
                guard let pixel = picks[r.id] else { return }
                perform {
                    var aligned = r
                    try aligned.align(pixel:pixel,to:datum)
                    try document.savePhotos(refs.map { $0.id == r.id ? aligned : $0 },readings)
                    load(aligned); stations = []
                    message = "Reference aligned. Check any points marked in other views."
                }
            }.disabled(picks[r.id] == nil || !stations.isEmpty)
        }
        Divider()
        number("Allowed error (mm)",$maximum)
        if let fit = landmark {
            Text(String(format:"XYZ   %.2f   %.2f   %.2f mm",fit.point.x,fit.point.y,fit.point.z)).monospacedDigit()
            Text(String(format:"Largest residual %.3f mm",fit.maxErrorMM))
                .foregroundStyle(fit.maxErrorMM > maximum ? Color.orange : Color.secondary)
            Button("Add 3D Point") { stations.append(fit); picks = [:] }
                .disabled(!maximum.isFinite || fit.maxErrorMM > maximum || stations.count >= 256)
        }
        if picks.count >= 2 && landmark == nil {
            Text("Use one marked point on each of two or three perpendicular views. Check the calibration of each mark.").foregroundStyle(.orange)
        }
        Text("\(stations.count) points in path").bold()
        ForEach(stations.indices,id:\.self) { i in
            let p = stations[i].point
            Text(String(format:"%d    %.2f    %.2f    %.2f",i+1,p.x,p.y,p.z)).monospacedDigit()
        }
        if !stations.isEmpty {
            let invalid = (try? PhotoLandmark.validate(stations,maximumErrorMM:maximum)) == nil
            if invalid {
                Text("A saved point exceeds the allowed error. Check the limit or remove the point.").foregroundStyle(.orange)
            }
            Button("Remove Last Point") { stations.removeLast() }
            Toggle("Close path",isOn:$closed)
            HStack {
                Button("Check") { wire(true) }
                Button("Create 3D Sketch") { wire(false) }.buttonStyle(.borderedProminent)
            }.disabled(invalid || stations.count < (closed ? 3 : 2))
        }
    }

    private func wire(_ preview:Bool) {
        perform {
            try PhotoLandmark.validate(stations,maximumErrorMM:maximum)
            _ = try await PhotoWire.create(stations.map(\.point),closed:closed,in:document,revision:revision,preview:preview)
            message = preview ? "Path checked. The document is unchanged." : "Created an editable 3D sketch."
            if !preview { stations = []; picks = [:] }
        }
    }

    @ViewBuilder private var verification: some View {
        Text("Check the silhouette").font(.headline)
        Picker("Model",selection:$bodyID) {
            Text("All visible bodies").tag(CADID?.none)
            ForEach(document.photoBodies,id:\.id) { b in
                Text(document.bodyDisplayNames.label(for:b.id)).tag(Optional(b.id))
            }
        }.onChange(of:bodyID) { _,_ in invalidateComparison() }
        number("Edge tolerance (mm)",$tolerance).onChange(of:tolerance) { _,_ in invalidateComparison() }
        if chosen.isEmpty {
            Text("Find and select profiles in Trace before comparing.").foregroundStyle(.secondary)
            Button("Go to Trace") { stage = .trace }
        } else {
            Text("\(chosen.count) selected contours").foregroundStyle(.secondary)
            Button("Compare",action:compare).buttonStyle(.borderedProminent)
        }
        if let comparison {
            let s = comparison.summary
            Divider()
            Text(String(format:"%.2f%% overlap",100*s.overlapFraction)).font(.title2.monospacedDigit())
            Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:7) {
                metric("Maximum error",s.maximumEdgeErrorMM,"mm")
                metric("RMS error",s.rmsEdgeErrorMM,"mm")
                metric("Extra material",s.extraMM2,"mm²")
                metric("Missing material",s.missingMM2,"mm²")
                metric("Grid spacing",s.stepMM,"mm")
            }.monospacedDigit()
            HStack(spacing:14) {
                Label("Extra",systemImage:"square.fill").foregroundStyle(.pink)
                Label("Missing",systemImage:"square.fill").foregroundStyle(.blue)
            }.font(.callout.bold())
            Text("Projection estimates can miss differences in depth. Check the print scale against the 50 mm bar.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Overlay…") { export(false) }
                Button("1:1 PDF…") { export(true) }
            }
        }
    }

    private func metric(_ title:String,_ n:Double,_ unit:String) -> some View {
        GridRow { Text(title).foregroundStyle(.secondary); Text(String(format:"%.3f %@",n,unit)) }
    }

    private func compare() {
        guard let ref = stored, let traceResult, traceResult.source == ref else { return }
        invalidateComparison()
        perform {
            let selection = bodyID.map { [$0] }
            let meshes = try PhotoVerification.meshes(document,selection:selection)
            let input = selected, edge = tolerance, analysis = document.photoAnalysis
            let result = try await analysis.compare(traceResult, indices:chosen, meshes:meshes, resolution:1200)
            let bitmap = try await Task.detached(priority:.userInitiated) {
                try result.overlay(ref,loops:input,tolerance:edge)
            }.value
            guard analysis === document.photoAnalysis, self.traceResult?.id == traceResult.id,
                  try PhotoVerification.meshes(document,selection:selection).map(\.id) == meshes.map(\.id) else {
                throw SketchError.invalid("The model or visible bodies changed. Compare again.")
            }
            comparison = result; overlay = bitmap
        }
    }

    private func export(_ pdf:Bool) {
        guard let comparison, let overlay else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [pdf ? .pdf : .png]
        panel.nameFieldStringValue = pdf ? "Template.pdf" : "Overlay.png"
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            perform {
                let data = try await Task.detached {
                    try pdf ? comparison.template() : PhotoVerification.png(overlay)
                }.value
                guard self.overlay === overlay else { throw SketchError.invalid("The comparison changed. Compare again.") }
                try await Task.detached { try data.write(to:url,options:.atomic) }.value
                message = "Saved " + url.lastPathComponent
            }
        }
    }
}
