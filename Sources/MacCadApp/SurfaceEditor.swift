import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct SurfaceEdit: Identifiable {
    var id = CADID()
    var design: SurfaceDesign
    var editing = false

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .spatial(.surface(let design)) = feature.parameters else { return nil }
        return Self(id: id, design: design, editing: true)
    }
}

extension SurfaceEdit {
    static var starter: SurfaceEdit {
        let left = SurfaceDesign.Patch(heights: [0,12,12,0, 4,26,26,4, 8,34,34,8, 10,36,36,10])
        let right = SurfaceDesign.Patch(heights: [10,36,36,10, 8,24,24,8, 5,19,19,5, 0,8,8,0])
        return SurfaceEdit(design: .init(patches: [left,right]))
    }

    @MainActor
    func run(in document: SceneDocument, revision: UInt64, preview: Bool) async throws -> EvaluatedBody {
        guard document.canStartFeature, !document.isExporting else { throw MCPFailure("Finish the current operation first.") }
        try design.validate()
        var package = document.part.package
        let parameters = Feature.Parameters.spatial(.surface(design))
        if editing {
            guard Self.existing(id, in: document.part) != nil,
                  let i = package.manifest.features.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Choose an enabled Surface feature.")
            }
            package.manifest.features[i].parameters = parameters
        } else {
            let owner = document.activeComponentID ?? package.manifest.components.first?.id
            package.manifest.features.append(Feature(parameters, inputs:[], id:id, componentID:owner))
        }
        let result = try await document.evaluateMCPModel(at: revision, selection:id, preview:preview) { history in
            let candidate = try await history.prepare(package, editing:id)
            guard candidate.result.versions.keys.contains(where: { $0.featureId == id }) else {
                throw MCPFailure("The surface did not form a solid. Check the span boundaries and depth.")
            }
            return candidate
        }
        guard let body = result.versions.first(where: { $0.key.featureId == id })?.value else {
            throw MCPFailure("Could not retrieve the stitched solid.")
        }
        return body
    }
}

extension MacCadMCP {
    static let surfaceTool: Tool = {
        @MainActor func vector(_ count: Int) -> Object {
            ["type":"array", "items": number, "minItems":count, "maxItems":count]
        }
        let patch = modelingObject(["heights":vector(16), "fill":boolean], requiring:["heights"])
        let patches: Object = ["type":"array","minItems":1,"maxItems":64,"items":patch]
        let seams: Object = ["type":"array", "maxItems":7, "items":choice(["G0","G1","G2"])]
        let design = modelingObject(["origin":vector(3),"axisU":vector(3),"axisV":vector(3),"width":number,"height":number,
                                     "depth":number,"patches":patches,"continuity":choice(["G0","G1","G2"]),
                                     "trimU":vector(2),"trimV":vector(2),"endDepths":vector(3),
                                     "rows":integer,"seamsU":seams,"seamsV":seams], requiring:["patches"])
        return tool("surface", """
            Stitch a rectangular grid of bicubic patches into one solid. Supply design to create,
            featureID and design to replace, or featureID alone to inspect. Use subdivide (U or V)
            to split each span exactly before building, including on an existing feature. Preview first.
            Supply up to 8 rows (default 1) and 8 columns of patches, U increasing first. Heights are
            four U columns of four V heights in mm. Fill blends four borders. continuity defaults to G2.
            seamsU and seamsV override each internal join along its axis. G0/G1/G2 drive 1/2/3 controls.
            Trim in normalized U and V or extend beyond [0,1]. Perpendicular unit axes default to X,Y.
            Depth follows negative U cross V. Optional endDepths [10,01,11] specify the three other
            corners (depth at 00). Returns resolved heights, U section at atV, V crossSection at atU
            and exact position, normal and curvature probe at that point (trimmed midpoint by default).
            """, ["revision":integer, "design":design, "featureID":string, "preview":boolean,
                  "atV":number,"atU":number,"steps":integer,"subdivide":choice(["U","V"])], requiring:["revision"])
    }()

    func surface(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in:doc)
        let revision = doc.part.package.manifest.revision
        let design: SurfaceDesign? = try args.optional("design")
        var edit: SurfaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard let existing = SurfaceEdit.existing(id, in:doc.part) else { throw MCPFailure("Choose an enabled Surface feature ID.") }
            edit = existing
            if let design { edit.design = design }
        } else if let design {
            edit = SurfaceEdit(design:design)
        } else { throw MCPFailure("Supply design or featureID.") }
        let subdivide: String? = try args.optional("subdivide")
        if let subdivide {
            guard ["U","V"].contains(subdivide) else { throw MCPFailure("Choose U or V for subdivision.") }
            edit.design = try edit.design.subdividing(alongU:subdivide == "U")
        }
        let u = try args.optional("atU") ?? (edit.design.trimU.x+edit.design.trimU.y)/2
        let v = try args.optional("atV") ?? (edit.design.trimV.x+edit.design.trimV.y)/2
        let steps = try args.optional("steps") ?? 32
        let section = try edit.design.section(atV:v,steps:steps)
        let crossSection = try edit.design.section(atU:u,steps:steps)
        let probe = try edit.design.probe(atU:u,atV:v)
        let preview = try args.optional("preview") ?? false
        let body: EvaluatedBody
        if design == nil && subdivide == nil {
            guard let existing = doc.part.versions.first(where: { $0.key.featureId == edit.id })?.value else {
                throw MCPFailure("The Surface is unavailable.")
            }
            body = existing
        } else {
            body = try await edit.run(in:doc, revision:revision, preview:preview)
        }
        return ["revision":doc.part.package.manifest.revision,"preview":preview, "featureID":edit.id.description,
                "bodyID":body.version.bodyId.description,"volumeMM3":body.scene.properties.volume,
                "design":try json(edit.design),"resolvedHeights":edit.design.controlHeights(),"section":try json(section),
                "crossSection":try json(crossSection),"probe":try json(probe)]
    }
}

struct SurfaceEditor: View {
    @ObservedObject var document: SceneDocument
    @State private var item: SurfaceEdit
    @State private var revision: UInt64
    @State private var patch = 0
    @State private var uStation = 0.5
    @State private var vStation = 0.5
    @State private var alongU = true
    @State private var preview: DisplayMesh?
    @State private var message = ""
    @State private var task: Task<Void,Never>?
    @Environment(\.dismiss) var dismiss

    init(document: SceneDocument, item: SurfaceEdit) {
        self.document = document
        _item = State(initialValue:item)
        _alongU = State(initialValue:item.design.columns > 1 || item.design.rows == 1)
        _revision = State(initialValue:document.part.package.manifest.revision)
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            HStack {
                Label("Surface", systemImage:"point.3.filled.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                Text("Bicubic Bézier   ·   mm").foregroundStyle(.secondary)
            }
            HStack(spacing:18) {
                VStack(alignment:.leading,spacing:9) {
                    if let preview {
                        ReferencePlot(lines:InspectionLine.outline(preview),overlay:[])
                            .overlay(alignment:.topLeading) {
                                Button("Back to poles") { self.preview = nil }.padding(8)
                            }
                    } else {
                        SurfaceNet(item:$item, patch:patch, atU:atU, atV:atV, alongU:alongU)
                    }
                    HStack {
                        Picker("Comb", selection:$alongU) {
                            Text("U").tag(true)
                            Text("V").tag(false)
                        }.pickerStyle(.segmented).frame(width:135)
                        station("U", $uStation, atU)
                        station("V", $vStation, atV)
                    }
                    comb.frame(height:110)
                    Text(inspection).font(.caption.monospacedDigit()).lineLimit(3).frame(minHeight:46,alignment:.top)
                }.frame(width:462)
                inspector.frame(width:326)
            }.disabled(task != nil).frame(height:510)
            HStack {
                Text(message.isEmpty ? "Drag an orange pole. Cyan poles follow the fill or a seam." : message)
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview") { run(true) }.disabled(task != nil)
                Button("Apply") { run(false) }.keyboardShortcut(.defaultAction).disabled(task != nil || preview == nil)
            }
        }
        .padding(20)
        .onChange(of:item.design) { _,_ in preview = nil; message = "" }
        .onDisappear { task?.cancel() }
    }

    private func station(_ axis: String, _ fraction: Binding<Double>, _ value: Double) -> some View {
        HStack(spacing:4) {
            Text(axis+" "+value.formatted(.number.precision(.fractionLength(3))))
                .font(.caption.monospacedDigit())
            Slider(value:fraction).accessibilityLabel("Probe "+axis)
                .accessibilityValue(value.formatted())
        }
    }
    private var atU: Double {
        let t = item.design.trimU
        return (1-uStation)*t.x + uStation*t.y
    }
    private var atV: Double {
        let t = item.design.trimV
        return (1-vStation)*t.x + vStation*t.y
    }
    private var section: SurfaceDesign.Section? {
        if alongU { return try? item.design.section(atV:atV) }
        return try? item.design.section(atU:atU)
    }
    private var selectedSpan: Int {
        alongU ? patch % item.design.columns : patch / item.design.columns
    }
    private var inspection: String {
        guard let section, let probe = try? item.design.probe(atU:atU,atV:atV) else {
            return "Check the surface dimensions and U/V limits."
        }
        let maxK = section.spans.joined().map { abs($0.curvaturePerMM) }.max() ?? 0
        var text = String(format:"Peak |κ| %.5f /mm", maxK)
        if !section.seams.isEmpty {
            let edge = section.seams[max(0, min(selectedSpan-1,section.seams.count-1))]
            text += String(format:"   Join %d   Δθ %.2f°   ΔN %.2f°   Δκ %.5f /mm",
                           edge.afterPatch,edge.turnDegrees,edge.normalTurnDegrees,edge.curvatureJumpPerMM)
        }
        let n = probe.normal
        text += String(format:"\nNormal (%.3f, %.3f, %.3f)    Depth %.3f mm",n.x,n.y,n.z,probe.depthMM)
        text += String(format:"\nκ₁ %.5f    κ₂ %.5f /mm    Gaussian %.6g /mm²",
                       probe.minimumCurvaturePerMM,probe.maximumCurvaturePerMM,probe.gaussianPerMM2)
        return text
    }

    private var comb: some View {
        let spans = section?.spans ?? []
        return Canvas { ctx, size in
            let samples = spans.flatMap { $0 }
            guard let first = samples.first, let last = samples.last else { return }
            let mid = ((samples.map(\.liftMM).min() ?? 0) + (samples.map(\.liftMM).max() ?? 0))/2
            let sy = samples.map { abs($0.liftMM-mid) }.max() ?? 0
            let scale = min((size.width-84)/(last.alongMM-first.alongMM), 23/max(sy,0.01))
            let k = 31/max(1e-7,samples.map { abs($0.curvaturePerMM) }.max() ?? 0)
            for span in spans {
                var teeth = Path(), trace = Path(), tips = Path()
                for (j,p) in span.enumerated() {
                    let x = size.width/2 + (p.alongMM-(first.alongMM+last.alongMM)/2)*scale
                    let y = size.height/2 - (p.liftMM-mid)*scale
                    let h = k*p.curvaturePerMM/hypot(1,p.slope)
                    let foot = CGPoint(x:x,y:y), tip = CGPoint(x:x-h*p.slope,y:y-h)
                    teeth.move(to:foot); teeth.addLine(to:tip)
                    if j == 0 { trace.move(to:foot); tips.move(to:tip) }
                    else { trace.addLine(to:foot); tips.addLine(to:tip) }
                }
                ctx.stroke(teeth,with:.color(.cyan.opacity(0.53)),lineWidth:0.8)
                ctx.stroke(tips,with:.color(.cyan),lineWidth:1.4)
                ctx.stroke(trace,with:.color(.orange),lineWidth:1.9)
            }
        }.background(Color.black.opacity(0.84),in:RoundedRectangle(cornerRadius:10))
    }

    private func field(_ label: String, _ binding: Binding<Double>) -> some View {
        TextField(label,value:binding,format:.number.precision(.fractionLength(0...7)))
            .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label)
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:9) {
                Text("Width  /  height  /  depth").bold()
                HStack {
                    field("Width",$item.design.width)
                    field("Height",$item.design.height)
                    field("Depth",$item.design.depth)
                }
                depthFields
                Divider()
                axisControls(true)
                axisControls(false)
                Picker("Patch", selection:$patch) {
                    ForEach(item.design.patches.indices,id:\.self) { i in
                        Text("U \(i % item.design.columns+1)  ·  V \(i / item.design.columns+1)").tag(i)
                    }
                }
                seamControls(true)
                seamControls(false)
                Toggle("Fill from four boundary curves", isOn:$item.design.patches[patch].fill)
                controls
                Divider()
                Text("Trim or extend").bold()
                HStack {
                    Text("U")
                    field("U start",$item.design.trimU.x)
                    field("U end",$item.design.trimU.y)
                    Text("V")
                    field("V start",$item.design.trimV.x)
                    field("V end",$item.design.trimV.y)
                }
                Text("0 to 1 keeps the whole span. Move either limit outwards to extend. Depth follows the negative frame normal.").foregroundStyle(.secondary).font(.caption)
                DisclosureGroup("Working frame") {
                    frameFields("Origin", $item.design.origin)
                    frameFields("Axis U", $item.design.axisU)
                    frameFields("Axis V", $item.design.axisV)
                }
            }.padding(.trailing,6)
        }
    }

    @ViewBuilder private var depthFields: some View {
        Toggle("Vary corner depths",isOn:Binding(get:{item.design.endDepths != nil},set:{ enabled in
            item.design.endDepths = enabled ? SIMD3(repeating:item.design.depth) : nil
        }))
        if item.design.endDepths != nil {
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    let name = ["U end","V end","U + V end"][i]
                    VStack(alignment:.leading,spacing:2) {
                        Text(name).font(.caption)
                        field(name,Binding(get:{ item.design.endDepths?[i] ?? item.design.depth },
                                           set:{ item.design.endDepths?[i] = $0 }))
                    }
                }
            }
        }
    }

    private func axisControls(_ axis: Bool) -> some View {
        let size = axis ? item.design.columns : item.design.rows
        let label = axis ? "U columns" : "V rows"
        return HStack {
            Text(label+"   "+String(size)).monospacedDigit()
            Spacer()
            Button("Split all") {
                do {
                    let u = patch % item.design.columns, v = patch / item.design.columns
                    item.design = try item.design.subdividing(alongU:axis)
                    patch = axis ? v*item.design.columns+2*u : 2*v*item.design.columns+u
                    alongU = axis
                } catch { message = error.localizedDescription }
            }.disabled(size > 4).help("Bisect every span without moving the surface. Fill becomes explicit heights.")
            Button { resize(axis,adding:false) } label:{ Image(systemName:"minus") }
                .disabled(size == 1).help("Remove the last strip")
            Button { resize(axis,adding:true) } label:{ Image(systemName:"plus") }
                .disabled(size == 8).help("Append a copy of the last strip")
        }
    }

    private func resize(_ axis: Bool, adding: Bool) {
        var u = patch % item.design.columns, v = patch / item.design.columns
        item.design.resize(alongU:axis,adding:adding)
        if axis { u = item.design.columns-1 } else { v = item.design.rows-1 }
        patch = v*item.design.columns+u
        alongU = axis
    }

    @ViewBuilder private func seamControls(_ axis: Bool) -> some View {
        let count = axis ? item.design.columns : item.design.rows
        if count > 1 {
            let span = axis ? patch % item.design.columns : patch / item.design.columns
            let join = max(0,span-1)
            Picker((axis ? "U" : "V")+" join "+String(join+1),selection:Binding(
                get:{ item.design.seam(alongU:axis,after:join) },
                set:{ item.design.setSeam($0,alongU:axis,after:join); alongU = axis }
            )) {
                Text("G0").tag(SurfaceDesign.Continuity.G0)
                Text("G1").tag(SurfaceDesign.Continuity.G1)
                Text("G2").tag(SurfaceDesign.Continuity.G2)
            }.pickerStyle(.segmented).help("Position, tangent or curvature across the whole join.")
        }
    }

    private func frameFields(_ key: String, _ value: Binding<SIMD3<Double>>) -> some View {
        HStack {
            Text(key)
            field(key+" X",value.x); field(key+" Y",value.y); field(key+" Z",value.z)
        }
    }

    private var controls: some View {
        let resolved = item.design.controlHeights()[patch]
        return Grid(horizontalSpacing:4,verticalSpacing:3) {
            ForEach(0..<4,id:\.self) { reversed in
                GridRow {
                    ForEach(0..<4,id:\.self) { i in
                        let j = 3-reversed, index = 4*i+j
                        let locked = item.design.isDriven(patch:patch,column:i,row:j)
                        if locked {
                            Text(resolved[index].formatted(.number.precision(.fractionLength(0...3))))
                                .foregroundStyle(.secondary).lineLimit(1).frame(maxWidth:.infinity)
                        } else {
                            field("U \(i+1) V \(j+1)",$item.design.patches[patch].heights[index])
                        }
                    }
                }
            }
        }.id(patch)
    }

    private func run(_ checking: Bool) {
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let body = try await item.run(in: document, revision:revision, preview:checking)
                if !checking { dismiss(); return }
                preview = body.scene.mesh
                message = "Stitched solid · \(body.scene.properties.volume.formatted(.number.precision(.fractionLength(0...3)))) mm³"
            } catch { preview = nil; message = error.localizedDescription }
        }
    }
}

/// Local U/V preview. Keep projection scale fixed while dragging so raising
/// the highest pole cannot make the control point run away from the cursor.
private struct SurfaceNet: View {
    @Binding var item: SurfaceEdit
    let patch: Int
    let atU, atV: Double
    let alongU: Bool
    @State private var drag: (index:Int,height:Double,projection:Projection)?

    private struct Projection {
        let size: CGSize
        let mid: SIMD2<Double>
        let scale: Double
        func point(_ p: SIMD2<Double>) -> CGPoint {
            let a = (p-mid)*scale
            return CGPoint(x:size.width/2+a.x,y:size.height/2-a.y)
        }
    }
    private struct Knot {
        let point: SIMD2<Double>
        let movable: Bool
    }
    private static func uv(_ u:Double, _ v:Double, _ z:Double) -> SIMD2<Double> {
        [u+0.52*v,z+0.40*v-0.19*u]
    }
    private func net(size:CGSize) -> some View {
        let p = item.design
        guard (try? p.validate()) != nil else { return AnyView(Text("Check patch dimensions, trim and frame").foregroundStyle(.secondary)) }
        let poles = p.controlHeights()[patch]
        let knots = (0..<16).map { index -> Knot in
            let i = index/4, j = index%4
            let x = p.width*(Double(patch % p.columns)+Double(i)/3)/Double(p.columns)
            let y = p.height*(Double(patch / p.columns)+Double(j)/3)/Double(p.rows)
            return Knot(point:Self.uv(x,y,poles[index]),movable:!p.isDriven(patch:patch,column:i,row:j))
        }
        func section(_ v:Double) -> [SIMD2<Double>] {
            guard let section = try? p.section(atV:v,steps:10) else { return [] }
            return section.spans.joined().map { Self.uv($0.alongMM, v*p.height, $0.liftMM) }
        }
        func transverse(_ u:Double) -> [SIMD2<Double>] {
            guard let section = try? p.section(atU:u,steps:10) else { return [] }
            return section.spans.joined().map { Self.uv(u*p.width, $0.alongMM, $0.liftMM) }
        }
        var rows = [[SIMD2<Double>]]()
        for r in 0..<p.rows {
            let a = r == 0 ? p.trimV.x : Double(r)/Double(p.rows)
            let b = r == p.rows-1 ? p.trimV.y : Double(r+1)/Double(p.rows)
            for j in 0..<8 { rows.append(section(a+(b-a)*Double(j)/8)) }
        }
        rows.append(section(p.trimV.y))
        let columnCount = rows.map(\.count).min() ?? 0
        let slices = (0..<columnCount).map { i in rows.map { $0[i] } }
        let cut = section(atV), cross = transverse(atU)
        let probe = try? p.probe(atU:atU,atV:atV)
        let all = rows.flatMap { $0 } + knots.map(\.point)
        let low = all.reduce(knots[0].point, simd_min)
        let high = all.reduce(knots[0].point, simd_max)
        let factor = min((size.width-40)/max(0.01, high.x-low.x), (size.height-48)/max(0.01, high.y-low.y))
        let projection = drag?.projection ?? Projection(size:size,mid:(high+low)/2,scale:max(0.00001,factor))
        let coords = knots.map { projection.point($0.point) }
        let scene = Canvas { ctx,_ in
            func path(_ points:[SIMD2<Double>]) -> Path {
                var line = Path()
                line.addLines(points.map(projection.point))
                return line
            }
            for (i,line) in rows.enumerated().reversed() where i>0 {
                ctx.fill(path(line + rows[i-1].reversed()),with:.color(.blue.opacity(0.23+0.27*Double(i)/14)))
            }
            for line in rows + slices { ctx.stroke(path(line),with:.color(.cyan.opacity(0.58)),lineWidth:0.9) }
            for i in 1..<p.rows { ctx.stroke(path(rows[i*8]),with:.color(.white),lineWidth:1.3) }
            for i in 1..<p.columns where i*11 < slices.count {
                ctx.stroke(path(slices[i*11]),with:.color(.white),lineWidth:1.3)
            }
            ctx.stroke(path(cut),with:.color(alongU ? .mint : .yellow),lineWidth:alongU ? 2.6 : 1.4)
            ctx.stroke(path(cross),with:.color(alongU ? .yellow : .mint),lineWidth:alongU ? 1.4 : 2.6)
            if let probe {
                let local = probe.positionMM-p.origin
                let a = Self.uv(atU*p.width,atV*p.height,simd_dot(local,simd_cross(p.axisU,p.axisV)))
                let n = probe.normal
                let direction = Self.uv(simd_dot(n,p.axisU),simd_dot(n,p.axisV),simd_dot(n,simd_cross(p.axisU,p.axisV)))
                let b = a+direction*(32/projection.scale)
                ctx.stroke(path([a,b]),with:.color(.pink),lineWidth:2)
                let q = projection.point(a)
                ctx.fill(Path(ellipseIn:CGRect(x:q.x-4,y:q.y-4,width:8,height:8)),with:.color(.white))
            }
            for i in 0..<4 {
                for indices in [(0..<4).map { i*4+$0 },(0..<4).map { $0*4+i }] {
                    var wire = Path()
                    wire.addLines(indices.map { coords[$0] })
                    ctx.stroke(wire,with:.color(.white.opacity(0.42)),style:StrokeStyle(lineWidth:1,dash:[3,3]))
                }
            }
            for (i,knot) in knots.enumerated() {
                let r:Double = knot.movable ? 5 : 3
                let point = coords[i]
                let dot = Path(ellipseIn:CGRect(x:point.x-r,y:point.y-r,width:r*2,height:r*2))
                ctx.fill(dot,with:.color(knot.movable ? .orange : .cyan))
                ctx.stroke(dot,with:.color(.black.opacity(0.6)),lineWidth:1)
            }
        }
        .background(Color(red:0.045,green:0.08,blue:0.14))
        .clipShape(RoundedRectangle(cornerRadius:10))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:1).onChanged { value in
            if drag == nil {
                func distance(_ i:Int) -> Double {
                    hypot(value.startLocation.x-coords[i].x,value.startLocation.y-coords[i].y)
                }
                guard let i = knots.indices.filter({ knots[$0].movable }).min(by:{ distance($0)<distance($1) }),
                      distance(i) < 12 else { return }
                drag = (i,poles[i],projection)
            }
            if let drag {
                let z = drag.height - value.translation.height/drag.projection.scale
                item.design.patches[patch].heights[drag.index] = min(10000,max(-10000,z))
            }
        }.onEnded { _ in drag = nil })
        return AnyView(scene)
    }

    var body: some View { GeometryReader { net(size:$0.size) } }
}
