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

    var body: some View {
        Canvas { c, size in
            c.scaleBy(x:size.width/800,y:size.height/500)
            draw(&c)
        }.aspectRatio(1.6,contentMode:.fit)
    }

    @MainActor func png() throws -> Data {
        let renderer = ImageRenderer(content:self.frame(width:800,height:500))
        renderer.scale = 2
        guard let cg = renderer.cgImage, let data = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:]) else {
            throw MCPFailure("Couldn’t render the inspection report.")
        }
        return data
    }

    private func draw(_ c: inout GraphicsContext) {
        func label(_ text:String,_ x:Double,_ y:Double,_ size:Double,_ color:Color = .white,_ width:Double = 275) {
            let t = Text(verbatim:text).font(.system(size:size,weight:.semibold,design:.rounded).monospacedDigit()).foregroundColor(color)
            c.draw(t,in:CGRect(x:x,y:y-size*0.7,width:width,height:size*1.4))
        }
        func line(_ x:Double,_ y:Double,_ dx:Double,_ dy:Double,_ color:Color,_ weight:Double = 1) {
            var path = Path()
            path.move(to:CGPoint(x:x,y:y))
            path.addLine(to:CGPoint(x:x+dx,y:y+dy))
            c.stroke(path,with:.color(color),lineWidth:weight)
        }
        func circle(_ x:Double,_ y:Double,_ r:Double) -> Path {
            Path(ellipseIn:CGRect(x:x-r,y:y-r,width:2*r,height:2*r))
        }
        func mm(_ x:Double) -> String { String(format:"%.6g",x) }
        func number(_ x:Double?) -> String { x.map(mm) ?? "—" }
        func percent(_ x:Double) -> String { String(format:"%.1f%%",x*100) }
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
                var path = Path()
                for (i,reading) in readings.enumerated() {
                    let p = CGPoint(x:50+Double(i)*398/Double(readings.count-1),y:333-(reading-low)*scale)
                    if i == 0 { path.move(to:p) } else { path.addLine(to:p) }
                }
                c.stroke(path,with:.color(accent),lineWidth:2.5)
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
                let color = mode == "indexed" ? mint : mode == "tilted" ? amber : coral
                let opacity = 0.67+0.33*(point.z-lo.z)/max(extent.z,1e-10)
                c.fill(circle(245+p.x,220+p.y,points.count > 500 ? 3.2 : 4.6),with:.color(color.opacity(opacity)))
            }
            label("●  Indexed",54,388,16,mint)
            label("●  Tilt required",180,388,16,amber)
            label("●  Blocked",351,388,16,coral)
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
            metrics = [("INDEXED",percent(r.indexedCoverage)),("WITH TILT",percent(r.tiltedCoverage)),
                       ("BLOCKED   mm²",mm(r.blockedMM2)),("SURFACE   mm²",mm(r.surfaceMM2))]
        }
        for (i,pair) in metrics.enumerated() {
            let x = 24+Double(i)*192
            label(pair.0,x,440,13,muted)
            label(pair.1,x,467,21)
        }
    }
}

extension SceneDocument {
    func openPrecisionInspection() {
        guard canStartFeature, let window = NSApp.mainWindow, window.attachedSheet == nil,
              let initial = picks.last?.version.bodyId ?? selectedBody ?? part.bodies.first?.id else { return }
        let panel = NSPanel(contentRect:.zero,styleMask:[.titled,.resizable],backing:.buffered,defer:false)
        panel.title = "Precision Inspection"
        panel.contentView = NSHostingView(rootView:PrecisionPanel(document:self,choice:initial) { [weak panel] in
            guard let panel else { return }
            panel.sheetParent?.endSheet(panel)
        })
        panel.setContentSize(NSSize(width:1010,height:645))
        panel.contentMinSize = NSSize(width:825,height:505)
        window.beginSheet(panel) { _ in panel.contentView = nil }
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
    @State private var access = false
    @State private var tool = CutterAccess()
    @State private var settings = Settings()
    @State private var graphic: PrecisionGraphic?
    @State private var error: String?
    @State private var job = 0
    @State private var busy = false

    private struct Settings: Equatable {
        var rim: String?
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
        graphic = nil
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
            let result: PrecisionGraphic.Result
            if access { result = .access(try await tool.analyze(scene:body.scene)) }
            else {
                result = .inspection(try await PI.evaluate(settings.request(),scene:body.scene,geometry:document.geometry))
            }
            guard ticket == job, !Task.isCancelled, evaluation == document.part.evaluationID else { return }
            graphic = PrecisionGraphic(name:document.bodyDisplayNames.label(for:choice),result:result)
        } catch { if ticket == job && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func input(_ name:String,_ value:Binding<Double>) -> some View {
        TextField(name,value:value,format:.number.precision(.fractionLength(0...6))).multilineTextAlignment(.trailing)
    }

    @ViewBuilder private func inspectionControls(_ refs:PI.Catalog) -> some View {
        if refs.rims.isEmpty {
            Text("Choose a body with a full circular edge to inspect a diameter. Tool access also works on freeform parts.").foregroundStyle(.secondary)
        } else {
            Picker("Rim",selection:$settings.rim) {
                ForEach(refs.rims) { Text($0.label).tag(Optional($0.id)) }
            }
            Picker("Control",selection:$settings.control) {
                ForEach(PI.Control.allCases,id:\.self) { Text($0.title).tag($0) }
            }
            input("Tolerance (mm)",$settings.tolerance)
            Toggle("Use datum frame",isOn:$settings.useFrame)
            if settings.useFrame {
                ForEach(0..<3,id:\.self) { i in
                    Picker(["A","B","C"][i],selection:$settings.datums[i]) {
                        Text("Choose reference").tag("")
                        ForEach(refs.planes) { Text($0.label).tag($0.id) }
                        if i != 1 { ForEach(refs.rims) { Text($0.label).tag($0.id) } }
                    }
                }
                Text("Pick three perpendicular planes or an axis rim, shoulder plane and off-axis rim.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Compare measurements",isOn:$settings.measured)
            if settings.measured {
                if settings.centers {
                    input("Near ΔX (mm)",$settings.near.x)
                    input("Near ΔY (mm)",$settings.near.y)
                    if settings.control == .position { Toggle("Include far end",isOn:$settings.both) }
                    if settings.both || settings.control == .perpendicularity {
                        input("Far ΔX (mm)",$settings.far.x)
                        input("Far ΔY (mm)",$settings.far.y)
                    }
                    Picker("Size",selection:$settings.condition) {
                        ForEach(PI.Condition.allCases,id:\.self) { Text($0.title).tag($0) }
                    }
                    if settings.condition != .regardless {
                        input("Lower limit (mm)",$settings.limits.x)
                        input("Upper limit (mm)",$settings.limits.y)
                        input("Actual Ø (mm)",$settings.size)
                    }
                } else {
                    TextField("Readings (mm)",text:$settings.readings,prompt:Text("0.01 0.04 -0.02"),axis:.vertical)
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

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                Form {
                    Picker("Study",selection:$access) {
                        Text("GD&T").tag(false)
                        Text("Tool access").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    StudyBodyPicker(document:document,selection:$choice)
                    if access { toolControls }
                    else if let catalog { inspectionControls(catalog) }
                }.formStyle(.grouped).frame(width:346)
                Divider()
                VStack(spacing:16) {
                    Spacer()
                    if let graphic {
                        graphic.clipShape(RoundedRectangle(cornerRadius:12))
                        if case .access(let r) = graphic.result {
                            Text(r.recommendation).font(.headline)
                        }
                        Button("Export PNG…") { export(graphic) }
                    } else if busy {
                        ProgressView(access ? "Checking tool approaches…" : "Resolving geometry…")
                    } else {
                        Image(systemName:access ? "move.3d" : "scope").font(.system(size:45)).foregroundStyle(.secondary)
                        Text(access ? "Find reachable surfaces" : "Inspect a circular feature").font(.title2)
                        Text(access ? "Rank six indexed approaches and probe tilted alternatives for difficult regions." :
                                "Check the nominal center first. Supply readings to test the tolerance zone.")
                            .multilineTextAlignment(.center).frame(maxWidth:380)
                    }
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    Spacer()
                    Text(access ? "Single-body mesh estimate. Verify fixtures, stock, adjacent parts and toolpaths separately." :
                        "Study only. Measurements are entered manually and do not change the drawing.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.padding().frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack {
                Button("Done",action:close).keyboardShortcut(.cancelAction)
                Spacer()
                Button(access ? "Check access" : settings.measured ? "Compare" : "Check nominal") {
                    invalidate()
                    busy = true
                    job += 1
                }.keyboardShortcut(.defaultAction).disabled(busy || (!access && settings.rim == nil))
            }.padding()
        }
        .onAppear {
            resetSelection()
            access = tool.face != nil && document.picks.last?.kind == .face || settings.rim == nil
        }
        .onChange(of:choice) { resetSelection() }
        .onChange(of:document.part.evaluationID) { resetSelection() }
        .onChange(of:settings) { invalidate() }
        .onChange(of:tool) { invalidate() }
        .onChange(of:access) { invalidate() }
        .background(style.window).tint(style.controlTint)
        .task(id:job) { await solve() }
    }

    private func export(_ graphic:PrecisionGraphic) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = access ? "Cutter access.png" : "Inspection.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try graphic.png().write(to:url,options:.atomic) }
        catch { self.error = error.localizedDescription }
    }
}
