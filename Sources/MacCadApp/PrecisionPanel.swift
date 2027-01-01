import MacCadSketch
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacCadCore
import simd

struct PrecisionGraphic: View {
    enum Result {
        case inspection(PrecisionInspection.Report)
        case access(CutterAccess.Analysis)
    }
    let name: String
    let result: Result
    private let mint = Color(red:0.32,green:0.93,blue:0.82)
    private let muted = Color(red:0.65,green:0.76,blue:0.87)
    private let amber = Color(red:1,green:0.76,blue:0.33)
    private let coral = Color(red:1,green:0.41,blue:0.43)
    private let violet = Color(red:0.78,green:0.65,blue:1)

    var body: some View {
        Canvas { c, size in
            c.scaleBy(x:size.width/800,y:size.height/500)
            draw(&c)
        }.aspectRatio(1.6,contentMode:.fit)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width: 800, height: 500, error: "Couldn’t render the inspection report.")
    }

    private func draw(_ c: inout GraphicsContext) {
        func label(_ text: String, _ x: Double, _ y: Double, _ size: Double, _ color: Color = .white, _ width: Double = 275) {
            c.draw(Text(verbatim: text).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(color),
                   in: CGRect(x: x, y: y - size * 0.7, width: width, height: size * 1.4))
        }
        func line(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ color: Color, _ weight: Double = 1) {
            c.strokeLine(.init(x: x, y: y), .init(x: x + dx, y: y + dy), color: color, width: weight)
        }
        func circle(_ x: Double, _ y: Double, _ r: Double) -> Path { .circle(center: .init(x: x, y: y), radius: r) }
        func mm(_ x: Double) -> String { String(format: "%.6g", x) }
        func number(_ x: Double?) -> String { x.map(mm) ?? "—" }
        func percent(_ x: Double) -> String { String(format: "%.1f%%", x * 100) }
        let gradient = Gradient(colors:[Color(red:0.08,green:0.17,blue:0.25),Color(red:0.025,green:0.047,blue:0.086)])
        c.fill(Path(CGRect(x:0,y:0,width:800,height:500)),with:.linearGradient(gradient,startPoint:.zero,endPoint:CGPoint(x:440,y:500)))
        line(24,56,752,0,muted.opacity(0.4))
        line(24,412,752,0,muted.opacity(0.4))
        var metrics = [(String,String)]()
        switch result {
        case .inspection(let r):
            let request = r.request
            let accent = r.status == "pass" ? mint : r.status == "fail" ? coral : muted
            label(request.control.title.uppercased()+"   /   "+name,24,28,17,mint,550)
            label(r.status.uppercased(),608,28,19,accent)
            label("NOMINAL   ·   Ø"+mm(r.nominalDiameterMM)+" mm",508,98,18)
            label(r.frame.datums.isEmpty ? "RIM FRAME" : "DATUM FRAME   A   B   C",508,141,13,muted)
            let p = r.nominalMM
            for (idx,coord) in ["X   "+mm(p.x),"Y   "+mm(p.y),"Z   "+mm(p.z)].enumerated() {
                label(coord,508,170+Double(idx)*29,20)
            }
            label(request.condition.title,508,285,18)
            if let size = r.sizeOK {
                label("Ø"+number(request.measuredDiameterMM)+(size ? "  ·  within limits" : "  ·  out of size"),508,315,17,size ? mint : coral)
            }
            label(r.deviationMM == nil ? "No readings supplied" : "Entered readings   ·   mm",508,367,16,muted)
            if request.control == .position || request.control == .perpendicularity {
                let start = request.offsetMM ?? .zero, end = request.farOffsetMM ?? start
                let center = request.control == .position ? .zero : (start+end) / 2
                let radius = r.allowedMM / 2
                let scale = 135 / max(radius,simd_distance(start,center),simd_distance(end,center))
                let ring = circle(246,221,radius*scale)
                c.fill(ring,with:.color(mint.opacity(0.08)))
                c.stroke(ring,with:.color(mint),lineWidth:2)
                line(69,221,354,0,muted.opacity(0.65))
                line(246,75,0,292,muted.opacity(0.65))
                if request.offsetMM != nil {
                    for point in [start,end] {
                        let v = (point-center)*scale
                        line(246,221,v.x,-v.y,accent,2)
                        c.fill(circle(246+v.x,221-v.y,6),with:.color(accent))
                    }
                }
                label(request.control == .position ? "Position zone   ·   +X right, +Y up" : "Floating zone   ·   end centers",102,384,15,muted,390)
            } else {
                let readings = request.readingsMM, low = readings.min() ?? 0
                let scale = 225 / max(r.allowedMM,r.deviationMM ?? 0)
                let h = r.allowedMM*scale
                c.fill(Path(CGRect(x:50,y:333-h,width:398,height:h)),with:.color(mint.opacity(0.08)))
                line(50,333,398,0,mint)
                line(50,333-h,398,0,mint)
                let pts = readings.enumerated().map { CGPoint(x: 50 + Double($0.offset) * 398 / Double(readings.count - 1), y: 333 - ($0.element - low) * scale) }
                c.stroke(.polyline(pts), with: .color(accent), lineWidth: 2.5)
                label("Indicator sweep   ·   \(readings.count) samples",100,378,16,muted)
            }
            metrics = [("DEVIATION",number(r.deviationMM)),("ALLOWED",mm(r.allowedMM)),
                       ("MMC BONUS",mm(r.bonusMM)),("ZONE MARGIN",number(r.marginMM))]
        case .access(let r):
            label("CUTTER ACCESS   /   "+name,24,28,17,mint,540)
            label("\(r.contacts.count) points  ·  ≤\(mm(r.tool.maximumTiltDegrees))°",586,28,16,muted)
            func project(_ p:SIMD3<Double>) -> SIMD3<Double> {
                SIMD3((p.x-p.y)*0.7071,(p.x+p.y-2*p.z)*0.4082,p.x+p.y+p.z)
            }
            let points = r.contacts.map { (project($0.positionMM),$0.mode) }.sorted { $0.0.z < $1.0.z }
            var lo = SIMD3<Double>(repeating:.infinity), hi = -lo
            for (p,_) in points { lo = simd_min(lo,p); hi = simd_max(hi,p) }
            let center = (lo+hi)/2, extent = hi-lo
            let scale = min(432/max(extent.x,1e-10),290/max(extent.y,1e-10))
            for (point,mode) in points {
                let p = (point-center)*scale
                let color = mode == "indexed" ? mint : mode == "tilted" ? amber : mode == "uncertain" ? violet : coral
                let opacity = 0.67+0.33*(point.z-lo.z)/max(extent.z,1e-10)
                c.fill(circle(245+p.x,220+p.y,points.count > 500 ? 3.2 : 4.6),with:.color(color.opacity(opacity)))
            }
            label("● Indexed",24,388,15,mint)
            label("● Tilt required",126,388,15,amber)
            label("● Blocked",260,388,15,coral)
            label("● Uncertain",366,388,15,violet)
            label("INDEXED ORDER   /   AREA",510,95,15,muted)
            for (i,setup) in r.setups.enumerated() {
                let d = setup.direction
                let axis = d.x != 0 ? (d.x > 0 ? "+X" : "−X") : d.y != 0 ? (d.y > 0 ? "+Y" : "−Y") : (d.z > 0 ? "+Z" : "−Z")
                let y = 134+Double(i)*31
                label(axis,510,y,17)
                line(555,y,125,0,muted.opacity(0.17),7)
                line(555,y,125*setup.cumulativeCoverage,0,mint,7)
                label(percent(setup.cumulativeCoverage),692,y,16)
            }
            label("Ball Ø\(mm(r.tool.diameterMM))  ·  Reach \(mm(r.tool.stickoutMM)) mm",510,345,16)
            label("Holder Ø\(mm(r.tool.holderMM))  ·  Mesh estimate",510,373,15,muted)
            label("Surface  \(mm(r.surfaceMM2)) mm²",510,397,15,muted)
            metrics = [("INDEXED",percent(r.indexedCoverage)),("WITH TILT",percent(r.tiltedCoverage)),
                       ("BLOCKED   mm²",mm(r.blockedMM2)),("UNCERTAIN   mm²",mm(r.uncertainMM2))]
        }
        for (i,pair) in metrics.enumerated() {
            let x = 24+Double(i)*192
            label(pair.0,x,440,13,muted)
            label(pair.1,x,467,21)
        }
    }
}

extension SceneDocument {
    func openPrecisionInspection(production: Bool = false) {
        guard canStartFeature, let window = NSApp.mainWindow,
              let initial = picks.last?.version.bodyId ?? selectedBody ?? part.bodies.first?.id else { return }
        window.presentModalPanel(title: production ? "Virtual Production" : "Precision Inspection", size: production ? NSSize(width: 1100, height: 780) : NSSize(width: 1010, height: 645),
                                 minSize: NSSize(width: 825, height: 505)) { close in
            PrecisionPanel(document: self, choice: initial, close: close, production: production)
        }
    }
}

struct PrecisionPanel: View {
    @CurrentWorkspaceStyle private var style
    typealias PI = PrecisionInspection
    @ObservedObject var document: SceneDocument
    @State var choice: CADID
    let close: () -> Void
    @State private var catalog: PI.Catalog?
    @State private var faces = [UInt32:String]()
    private enum Study { case inspection, definition, access, stack }
    private var stack: Bool { study == .stack }
    @State var production = false
    @State private var chain = StackAnalysis.Study()
    @State private var stackName = ""
    @State private var stackResult: StackAnalysis.Report?
    @State private var study = Study.inspection
    private var access: Bool { study == .access }
    private var pmi: Bool { study == .definition }
    @State private var selectedID: CADID?
    @State private var annotation: PI.Annotation?
    @State private var fit: PI.Fit?
    @State private var angle = 32.0
    private var saved: [ManufacturingDefinition] { document.part.package.manifest.manufacturingDefinitions }
    @State private var tool = CutterAccess()
    @State private var settings = Settings()
    @State private var graphic: PrecisionGraphic?
    @State private var error: String?
    @State private var job = 0
    @State private var busy = false

    private struct Settings: Equatable {
        var rim: String?
        var name = "Pilot bore"
        var deviations = SIMD2(-0.01, 0.02)
        var ra = 1.6
        var mate: CADID?
        var control = PI.Control.position
        var tolerance = 0.1
        var useFrame = false
        var datums = ["","",""]
        var measured = false
        var near = SIMD2<Double>.zero, far = SIMD2<Double>.zero
        var both = false
        var readings = ""
        var condition = PI.Condition.regardless
        var limits = SIMD2<Double>.zero
        var size = 0.0
        var centers: Bool { control == .position || control == .perpendicularity }

        func request() throws -> PI.Request {
            var r = PI.Request(control:control,rim:rim,datums:useFrame ? datums : [],toleranceMM:tolerance)
            guard measured else { return r }
            if centers {
                r.offsetMM = near
                if both || control == .perpendicularity { r.farOffsetMM = far }
                if condition != .regardless {
                    r.condition = condition
                    r.limitsMM = limits
                    r.measuredDiameterMM = size
                }
            } else {
                r.readingsMM = try readings.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map {
                    guard let value = Double($0) else { throw MCPFailure("Use decimal readings separated by spaces or commas.") }
                    return value
                }
                guard !r.readingsMM.isEmpty else { throw MCPFailure("Enter your indicator readings.") }
            }
            return r
        }
    }

    private func resetSelection() {
        invalidate()
        guard let body = document.part.active[choice].flatMap(document.part.assembledBody) else {
            catalog = nil
            faces = [:]
            error = "Choose a current body."
            return
        }
        let mesh = body.scene.mesh, refs = PI.Catalog(mesh)
        catalog = refs
        faces = mesh.faceReferences
        let picks = document.picks.filter { $0.version.bodyId == choice }
        let rim = picks.last(where:{ $0.kind == .edge }).map { mesh.preferredEdgeReference($0.key) }
        settings = Settings(rim:refs.rims.first(where:{ $0.id == rim })?.id ?? refs.rims.first?.id)
        let pickedFace = picks.last(where:{ $0.kind == .face }).map { mesh.preferredFaceReference($0.key) }
        tool.face = faces.values.first(where: { $0 == pickedFace })
    }

    private func invalidate() {
        graphic = nil; annotation = nil; fit = nil; stackResult = nil
        error = nil
        if busy { busy = false; job += 1 }
    }

    private func solve() async {
        guard busy else { return }
        let ticket = job, evaluation = document.part.evaluationID
        defer { if ticket == job { busy = false } }
        do {
            guard let body = document.part.active[choice].flatMap(document.part.assembledBody) else {
                throw MCPFailure("Choose a current body.")
            }
            if stack {
                let result = try await StackAnalysis.resolve(chain, in: document)
                guard ticket == job && !Task.isCancelled else { return }
                stackResult = result
                return
            }
            if pmi {
                let d = try ManufacturingDefinition(id: selectedID ?? CADID(), bodyID: choice, name: settings.name,
                                                    rim: settings.rim ?? "", datums: settings.useFrame ? settings.datums : [],
                                                    control: settings.control, condition: settings.condition,
                                                    toleranceMM: settings.tolerance, deviationsMM: settings.deviations,
                                                    raMicrometers: settings.ra)
                let value = try await PI.annotate(d, on: body.scene, geometry: document.geometry, catalog: catalog)
                var comparison: PI.Fit?
                if let id = settings.mate {
                    guard let mate = saved.first(where: { $0.id == id && $0.id != d.id }),
                          let target = document.part.active[mate.bodyID].flatMap(document.part.assembledBody) else {
                        throw MCPFailure("Choose an available mating feature.")
                    }
                    let other = try await PI.annotate(mate, on: target.scene, geometry: document.geometry)
                    comparison = try value.fit(with: other)
                }
                guard ticket == job, !Task.isCancelled, evaluation == document.part.evaluationID else { return }
                annotation = value; fit = comparison
                return
            }
            let result: PrecisionGraphic.Result
            if access { result = .access(try await tool.analyze(scene:body.scene)) }
            else {
                result = .inspection(try await PI.evaluate(settings.request(),scene:body.scene,geometry:document.geometry))
            }
            guard ticket == job, !Task.isCancelled, evaluation == document.part.evaluationID else { return }
            graphic = PrecisionGraphic(name:document.bodyDisplayNames.label(for:choice),result:result)
        } catch { if ticket == job && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func input(_ name: String, _ value: Binding<Double>) -> some View { DecimalTextField(title: name, value: value) }

    @ViewBuilder private func inspectionControls(_ refs:PI.Catalog) -> some View {
        if refs.rims.isEmpty {
            Text("Choose a body with a full circular edge to inspect a diameter. Tool access also works on freeform parts.").foregroundStyle(.secondary)
        } else {
            Picker("Rim", selection: $settings.rim) {
                if settings.rim == nil { Text("Choose rim").tag(String?.none) }
                ForEach(refs.rims) { Text($0.label).tag(Optional($0.id)) }
            }
            CasePicker("Control", selection: $settings.control, label: \.title)
            input("Tolerance (mm)", $settings.tolerance)
            Toggle("Use datum frame", isOn: $settings.useFrame)
            if settings.useFrame {
                ForEach(0..<3, id: \.self) { i in
                    Picker(["A", "B", "C"][i], selection: $settings.datums[i]) {
                        Text("Choose reference").tag("")
                        ForEach(refs.planes) { Text($0.label).tag($0.id) }
                        if i != 1 { ForEach(refs.rims) { Text($0.label).tag($0.id) } }
                    }
                }
                Text("Pick three perpendicular planes or an axis rim, shoulder plane and off-axis rim.").font(.caption).foregroundStyle(.secondary)
            }
            if pmi {
                CasePicker("Size", selection: $settings.condition, label: \.title)
                input("Lower deviation (mm)", $settings.deviations.x)
                input("Upper deviation (mm)", $settings.deviations.y)
                input("Finish Ra (µm)", $settings.ra)
                if settings.condition != .regardless {
                    Picker("Compare fit", selection: $settings.mate) {
                        Text("None").tag(CADID?.none)
                        ForEach(saved.filter { $0.id != selectedID && $0.condition != .regardless && $0.condition != settings.condition }) {
                            Text($0.name).tag(Optional($0.id))
                        }
                    }
                }
            } else { Toggle("Compare measurements", isOn: $settings.measured) }
            if !pmi && settings.measured {
                if settings.centers {
                    input("Near ΔX (mm)", $settings.near.x); input("Near ΔY (mm)", $settings.near.y)
                    if settings.control == .position { Toggle("Include far end", isOn: $settings.both) }
                    if settings.both || settings.control == .perpendicularity {
                        input("Far ΔX (mm)", $settings.far.x); input("Far ΔY (mm)", $settings.far.y)
                    }
                    CasePicker("Size", selection: $settings.condition, label: \.title)
                    if settings.condition != .regardless {
                        input("Lower limit (mm)", $settings.limits.x); input("Upper limit (mm)", $settings.limits.y)
                        input("Actual Ø (mm)", $settings.size)
                    }
                } else {
                    TextField("Readings (mm)", text: $settings.readings, prompt: Text("0.01 0.04 -0.02"), axis: .vertical)
                    Text(settings.control == .circularRunout ? "Use signed radial readings around one circle." : "Use heights from the reference plane.").font(.caption)
                }
            }
        }
    }

    private var toolControls: some View {
        Group {
            Picker("Surface",selection:$tool.face) {
                Text("Entire body").tag(String?.none)
                ForEach(faces.keys.sorted(),id:\.self) { key in Text("Face \(key)").tag(faces[key]) }
            }
            input("Ball diameter (mm)",$tool.diameterMM)
            input("Stickout (mm)",$tool.stickoutMM)
            input("Holder Ø (mm)",$tool.holderMM)
            input("Max tilt from normal (°)",$tool.maximumTiltDegrees)
            Stepper("\(tool.samples) samples",value:$tool.samples,in:24...1200,step:24)
            Text("Drop the tool diameter and compare access. A selected face still checks against the whole body.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load(_ id: CADID?) {
        selectedID = id
        guard let entry = saved.first(where: { $0.id == id }) else { resetSelection(); return }
        if document.part.active[entry.bodyID] != nil { choice = entry.bodyID }
        resetSelection()
        settings.name = entry.name
        settings.rim = entry.rim
        settings.control = entry.control
        settings.tolerance = entry.toleranceMM
        settings.condition = entry.condition
        settings.deviations = entry.deviationsMM
        settings.ra = entry.raMicrometers
        settings.useFrame = !entry.datums.isEmpty
        if settings.useFrame {
            settings.datums = entry.datums.enumerated().map { index, key in
                if catalog?.planes.contains(where: { $0.id == key }) == true { return key }
                if index != 1 && catalog?.rims.contains(where: { $0.id == key }) == true { return key }
                return ""
            }
        }
        if entry.bodyID != choice || catalog?.rims.contains(where: { $0.id == entry.rim }) != true {
            settings.rim = nil
        }
    }

    private func save(_ value: ManufacturingDefinition?, id: CADID) {
        do {
            try document.saveManufacturingDefinition(value, id: id)
            load(value?.id)
        } catch { self.error = error.localizedDescription }
    }

    private func exportDefinitions(step: Bool) async {
        let part = document.part
        do {
            let report = try await PI.Package.resolve(part, using: document.geometry)
            guard part.evaluationID == document.part.evaluationID else { throw MCPFailure("Refresh the model before exporting.") }
            let data: Data
            if step {
                data = try await report.verifiedAP242(in: document).bytes
                guard part.evaluationID == document.part.evaluationID else { throw MCPFailure("The model changed during verification.") }
            } else { data = try report.encoded() }
            let ext = step ? "step" : "json"
            error = StudySheet.saveFile(name: "Manufacturing definition." + ext, types: [UTType(filenameExtension: ext) ?? .data]) {
                try data.write(to: $0, options: .atomic)
            }
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder private func annotationView(_ item: PI.Annotation, scene: SolidScene) -> some View {
        let view = ManufacturingGraphic(item: item, scene: scene, angle: angle)
        view.clipShape(RoundedRectangle(cornerRadius: 12))
        HStack {
            Image(systemName: "rotate.3d")
            Slider(value: $angle, in: -180...180).frame(maxWidth: 185).accessibilityLabel("View angle")
            Button("Export PNG…") {
                error = StudySheet.saveFile(name: "3D definition.png", types: [.png]) { try view.png().write(to: $0, options: .atomic) }
            }
            Button("Use for inspection") {
                settings.limits = item.limitsMM
                study = .inspection
            }
        }
        if let fit {
            Text(String(format: "Diametral clearance  %.4g … %.4g mm    ·    Virtual  %.4g mm",
                        fit.diametralClearanceMM.x, fit.diametralClearanceMM.y, fit.virtualClearanceMM))
                .monospacedDigit().foregroundStyle(fit.virtualClearanceMM < 0 ? style.count : style.linear)
            Text("Assumes coaxial placement. Check datum alignment separately.").font(.caption)
        }
    }

    @ViewBuilder private var savedStacks: some View {
        let stored = document.part.package.manifest.toleranceStudies ?? [:]
        let name = stackName.trimmingCharacters(in: .whitespacesAndNewlines)
        Section("Assembly stacks") {
            HStack {
                TextField("Study name", text: $stackName)
                Menu("Load") {
                    Button("New stack") { chain = .init(); stackName = "" }
                    ForEach(stored.keys.sorted(), id: \.self) { key in
                        Button(key) { stackName = key; chain = stored[key] ?? .init() }
                    }
                }.fixedSize()
            }
            HStack {
                Button(stored[name] == nil ? "Save stack" : "Update stack") {
                    do { try document.saveToleranceStudy(chain, named: name) }
                    catch { self.error = error.localizedDescription }
                }.disabled(name.isEmpty || stackResult == nil || stored[name] == chain)
                if stored[name] != nil {
                    Button("Remove", role: .destructive) {
                        do { try document.saveToleranceStudy(nil, named: name); stackName = "" }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            Text("Analyze the current geometry before saving. Load a stack to remeasure it after an edit.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var definitionPicker: some View {
        Picker("Definition", selection: Binding(get: { selectedID }, set: { load($0) })) {
            Text("New…").tag(CADID?.none)
            ForEach(saved) { Text($0.name).tag(Optional($0.id)) }
        }
        TextField("Name", text: $settings.name)
        if selectedID != nil && (settings.rim == nil || settings.useFrame && settings.datums.contains("")) {
            Text("Reference unavailable. Pick the missing rim or datum, or remove this definition.").foregroundStyle(style.count)
        }
    }

    var body: some View {
        if production {
            ProductionWorkspace(document: document, initial: chain, close: close) { review in
                if chain != review { stackName = "" }
                chain = review
                study = .stack
                production = false
            }.drawingWindowBackground(style)
        } else { inspectionPanel }
    }

    private var inspectionPanel: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                Form {
                    Picker("Study",selection:$study) {
                        Text("GD&T").tag(Study.inspection)
                        Text("3D PMI").tag(Study.definition)
                        Text("Stack").tag(Study.stack)
                        Text("Tool access").tag(Study.access)
                    }.labelsHidden().pickerStyle(.segmented)
                    if pmi { definitionPicker }
                    if stack { savedStacks }
                    StudyBodyPicker(document:document,selection:Binding(get: { choice }, set: {
                        choice = $0; resetSelection()
                        if pmi { selectedID = nil }
                    }))
                    if stack {
                        StackControls(document: document, bodyID: choice, planes: catalog?.planes ?? [],
                                      picked: tool.face, study: $chain)
                    } else if access { toolControls }
                    else if let catalog { inspectionControls(catalog) }
                }.formStyle(.grouped).frame(width:346)
                Divider()
                VStack(spacing:16) {
                    Spacer()
                    if let stackResult {
                        StackResultView(report: stackResult)
                    } else if stack && !busy {
                        Image(systemName: "ruler").font(.system(size: 45)).foregroundStyle(.secondary)
                        Text("Find axial clearance").font(.title2)
                        Text("Add a housing space, then subtract the lengths that fill it. Choose parallel faces on each body and enter signed deviations.")
                            .multilineTextAlignment(.center).frame(maxWidth: 380)
                    } else if let annotation, let scene = document.part.active[choice].flatMap(document.part.assembledBody)?.scene {
                        annotationView(annotation, scene: scene)
                    } else if let graphic {
                        graphic.clipShape(RoundedRectangle(cornerRadius:12))
                        if case .access(let r) = graphic.result {
                            Text(r.recommendation).font(.headline)
                        }
                        Button("Export PNG…") { export(graphic) }
                    } else if busy {
                        ProgressView(access ? "Checking tool approaches…" : "Resolving geometry…")
                    } else {
                        Image(systemName:access ? "move.3d" : "scope").font(.system(size:45)).foregroundStyle(.secondary)
                        Text(access ? "Find reachable surfaces" : pmi ? "Define a machined feature" : "Inspect a circular feature").font(.title2)
                        Text(access ? "Rank six indexed approaches and probe tilted alternatives for difficult regions." :
                                pmi ? "Select a rim, add a datum frame and set deviations from the current diameter. Preview before saving." :
                                "Check the nominal center first. Supply readings to test the tolerance zone.")
                            .multilineTextAlignment(.center).frame(maxWidth:380)
                    }
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    Spacer()
                    Text(stack ? "Positive is endplay. Negative is compression. Group dimensions to model shared variation." :
                        access ? "Single-body mesh estimate. Verify fixtures, stock, adjacent parts and toolpaths separately." :
                        pmi ? "Design intent only. Export all definitions as JSON or verified STEP with the annotated bodies." :
                        "Study only. Measurements are entered manually and do not change the drawing.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding().frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack {
                Button("Done",action:close).keyboardShortcut(.cancelAction)
                Spacer()
                if pmi {
                    if let selectedID { Button("Remove", role: .destructive) { save(nil, id: selectedID) } }
                    Menu("Export PMI") {
                        Button("STEP AP242…") { Task { await exportDefinitions(step: true) } }
                        Button("JSON…") { Task { await exportDefinitions(step: false) } }
                    }.fixedSize().disabled(saved.isEmpty || busy)
                    Button(selectedID == nil ? "Save Definition" : "Update Definition") {
                        if let d = annotation?.definition { save(d, id: d.id) }
                    }.disabled(annotation == nil)
                }
                if stack {
                    Button("Virtual Production…") { production = true }
                        .disabled(busy || chain.terms.count < 2)
                }
                Button(stack ? "Analyze stack" : access ? "Check access" : pmi ? "Preview" : settings.measured ? "Compare" : "Check nominal") {
                    invalidate()
                    busy = true
                    job += 1
                }.keyboardShortcut(.defaultAction).disabled(busy || (stack ? chain.terms.count < 2 : !access && settings.rim == nil))
            }.padding()
        }
        .onAppear {
            resetSelection()
            if !stack && ((tool.face != nil && document.picks.last?.kind == .face) || settings.rim == nil) { study = .access }
        }
        .onChange(of:document.part.evaluationID) { load(pmi ? selectedID : nil) }
        .onChange(of:settings.condition) { settings.mate = nil }
        .onChange(of:chain) { invalidate() }
        .onChange(of:settings) { invalidate() }
        .onChange(of:tool) { invalidate() }
        .onChange(of:study) {
            invalidate()
            if pmi { settings.measured = false; selectedID = nil }
        }
        .drawingWindowBackground(style)
        .task(id: job) { await solve() }
    }

    private func export(_ graphic: PrecisionGraphic) {
        error = StudySheet.saveFile(name: access ? "Cutter access.png" : "Inspection.png", types: [.png]) {
            try graphic.png().write(to: $0, options: .atomic)
        }
    }
}

/// Orthographic inspection view of the assembled body and its exact annotation.
/// Keep the labels in screen space as the user rotates the geometry.
struct ManufacturingGraphic: View {
    let item: PrecisionInspection.Annotation
    let scene: SolidScene
    let angle: Double
    private let mint = Color(red: 0.27, green: 0.96, blue: 0.81)
    private let blue = Color(red: 0.51, green: 0.76, blue: 0.98)
    private let gold = Color(red: 1, green: 0.79, blue: 0.38)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 800, y: size.height / 500)
            draw(&context)
        }.aspectRatio(1.6, contentMode: .fit)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width: 800, height: 500, error: "Couldn’t render the 3D definition.")
    }

    private func draw(_ c: inout GraphicsContext) {
        typealias P = PrecisionInspection.Point
        let mesh = scene.mesh, box = scene.properties, d = item.definition
        let phi = angle * .pi / 180, right = P(cos(phi), sin(phi), 0)
        let down = P(0.5 * sin(phi), -0.5 * cos(phi), -sqrt(0.75))
        let center = (box.minimum + box.maximum) / 2, extent = box.maximum - box.minimum
        let scale = min(408 / max(simd_dot(abs(right), extent), 1e-6), 305 / max(simd_dot(abs(down), extent), 1e-6))
        func project(_ world: P) -> CGPoint {
            CGPoint(x: 235 + scale * simd_dot(world - center, right), y: 229 + scale * simd_dot(world - center, down))
        }
        func label(_ text: String, _ x: Double, _ y: Double, _ size: Double, _ color: Color = .white, _ width: Double = 280) {
            let t = Text(verbatim: text).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
            c.draw(t.foregroundColor(color), in: CGRect(x: x, y: y - size * 0.7, width: width, height: size * 1.4))
        }
        func mm(_ x: Double) -> String { String(format: "%.7g", abs(x) < 1e-9 ? 0 : x) }
        let colors = [Color(red: 0.08, green: 0.17, blue: 0.25), Color(red: 0.025, green: 0.047, blue: 0.086)]
        c.fill(Path(CGRect(x: 0, y: 0, width: 800, height: 500)),
               with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: 470, y: 500)))
        for y in [58.0, 407.0] { c.strokeLine(.init(x: 24, y: y), .init(x: 776, y: y), color: blue.opacity(0.45)) }
        label("3D PMI    /    " + d.name, 24, 29, 19, mint, 580)
        label("Ø    E\(item.target.ordinal)     ·     mm", 625, 29, 16, blue, 150)
        let tint = [gold, blue, Color(red: 0.84, green: 0.65, blue: 1)]
        for (index, datum) in item.datums.enumerated() where datum.diameterMM == nil {
            var region = Path()
            for (triangle, key) in mesh.faceKeys.enumerated() where key == datum.ordinal {
                let start = triangle * 3
                func point(_ i: Int) -> CGPoint { project(mesh.worldPoint(mesh.vertices[Int(mesh.indices[start + i])].position)) }
                region.move(to: point(0)); region.addLine(to: point(1)); region.addLine(to: point(2)); region.closeSubpath()
            }
            c.fill(region, with: .color(tint[index].opacity(0.16)))
        }
        var rim = Path()
        for edge in mesh.edges {
            var path = Path()
            mesh.forEachDisplaySegment(of: edge) { a, b in
                if path.isEmpty { path.move(to: project(mesh.worldPoint(a))) }
                path.addLine(to: project(mesh.worldPoint(b)))
            }
            if edge.key == item.target.ordinal { rim = path }
            else if let i = item.datums.firstIndex(where: { $0.diameterMM != nil && $0.ordinal == edge.key }) {
                c.stroke(path, with: .color(tint[i]), lineWidth: 2.4)
            } else { c.stroke(path, with: .color(blue.opacity(0.52)), lineWidth: 1.1) }
        }
        let anchor = project(item.target.centerMM), elbow = CGPoint(x: 452, y: 106)
        c.strokeLine(anchor, elbow, color: mint); c.strokeLine(elbow, .init(x: 482, y: elbow.y), color: mint)
        c.stroke(rim, with: .color(mint), lineWidth: 3)
        c.fill(.circle(center: anchor, radius: 3), with: .color(mint))
        label("Ø " + mm(item.nominalDiameterMM), 494, 103, 32)
        label(mm(item.limitsMM.x) + "   –   " + mm(item.limitsMM.y) + " mm", 494, 145, 19, blue)
        let control: String = switch d.control {
        case .position: "⌖"
        case .perpendicularity: "⊥"
        case .circularRunout: "↗"
        case .parallelism: "∥"
        }
        label(d.control.title.uppercased(), 494, 193, 13, gold)
        let zone = (d.control == .position || d.control == .perpendicularity ? "Ø " : "") + mm(d.toleranceMM)
        let cells: [(String, Double)] = [(control, 42), (zone + (d.condition == .regardless ? "" : " Ⓜ"), 130)]
            + Array(["A", "B", "C"].prefix(item.datums.count)).map { ($0, 36.0) }
        var x = 494.0
        for (text, width) in cells {
            c.stroke(Path(CGRect(x: x, y: 211, width: width, height: 40)), with: .color(gold), lineWidth: 1)
            c.draw(Text(text).font(.system(size: 19, weight: .medium)).foregroundColor(.white),
                   at: .init(x: x + width * 0.5, y: 231))
            x += width
        }
        label(d.condition.title, 494, 279, 17, blue)
        if let vc = item.virtualConditionDiameterMM { label("Virtual Ø " + mm(vc), 494, 310, 18) }
        label("Ra   " + mm(d.raMicrometers) + " µm", 494, 362, 23, mint)
        if item.datums.isEmpty { label("RIM FRAME", 24, 457, 18, blue) }
        for (index, datum) in item.datums.enumerated() {
            let key = (datum.diameterMM == nil ? "F" : "E") + String(datum.ordinal)
            label(["A", "B", "C"][index] + "   " + key, 24 + Double(index) * 144, 457, 18, tint[index], 138)
        }
        let p = item.nominalMM
        label("FRAME COORDINATES", 494, 438, 13, blue)
        label("X " + mm(p.x) + "    Y " + mm(p.y) + "    Z " + mm(p.z), 494, 468, 16)
    }
}
