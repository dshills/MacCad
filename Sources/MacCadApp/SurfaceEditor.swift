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
        let patches: Object = ["type":"array","minItems":1,"maxItems":8,"items":patch]
        let design = modelingObject(["origin":vector(3),"axisU":vector(3),"axisV":vector(3),"width":number,"height":number,
                                     "depth":number,"patches":patches,"continuity":choice(["G0","G1","G2"]),
                                     "trimU":vector(2),"trimV":vector(2)], requiring:["patches"])
        return tool("surface", """
            Stitch editable bicubic patches into a solid. Supply design for a new panel, also featureID to replace it,             or featureID alone to analyze. Heights in mm are four U columns of four V values each. Fill blends the             four borders. Patches share equal fractions of width along U. G0/G1/G2 drive 1/2/3 columns at each join.             Trim bounds are normalized, extend beyond [0,1]. Perpendicular unit axes default to X,Y. Depth is along             negative U cross V. Returns resolved heights, section curvature comb and one-sided seam measurements at             normalized atV (default trimmed midpoint). Preview evaluates without applying.
            """, ["revision":integer, "design":design, "featureID":string, "preview":boolean,
                  "atV":number,"steps":integer], requiring:["revision"])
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
        let v = try args.optional("atV") ?? (edit.design.trimV.x+edit.design.trimV.y)/2
        let section = try edit.design.section(atV:v, steps:args.optional("steps") ?? 32)
        let preview = try args.optional("preview") ?? false
        let body: EvaluatedBody
        if design == nil {
            guard let existing = doc.part.versions.first(where: { $0.key.featureId == edit.id })?.value else {
                throw MCPFailure("The Surface is unavailable.")
            }
            body = existing
        } else {
            body = try await edit.run(in:doc, revision:revision, preview:preview)
        }
        return ["revision":doc.part.package.manifest.revision,"preview":preview, "featureID":edit.id.description,
                "bodyID":body.version.bodyId.description,"volumeMM3":body.scene.properties.volume,
                "design":try json(edit.design),"resolvedHeights":edit.design.controlHeights(),"section":try json(section)]
    }
}

struct SurfaceEditor: View {
    @ObservedObject var document: SceneDocument
    @State private var item: SurfaceEdit
    @State private var revision: UInt64
    @State private var patch = 0
    @State private var station = 0.5
    @State private var preview: DisplayMesh?
    @State private var message = ""
    @State private var task: Task<Void,Never>?
    @Environment(\.dismiss) var dismiss

    init(document: SceneDocument, item: SurfaceEdit) {
        self.document = document
        _item = State(initialValue:item)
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
                        SurfaceNet(item:$item, patch:patch, atV:atV)
                    }
                    HStack {
                        Text("Curvature comb").bold()
                        Spacer()
                        Text("V \(atV.formatted(.number.precision(.fractionLength(3))))").monospacedDigit()
                        Slider(value:$station).frame(width:145).accessibilityLabel("Section across V")
                    }
                    comb.frame(height:125)
                    Text(inspection).font(.caption.monospacedDigit()).lineLimit(2).frame(minHeight:30,alignment:.top)
                }.frame(width:462)
                inspector.frame(width:326)
            }.disabled(task != nil).frame(height:480)
            HStack {
                Text(message.isEmpty ? "Drag a gold pole vertically or enter its height. Blue poles follow the boundary." : message)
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

    private var atV: Double {
        let t = item.design.trimV
        return (1-station)*t.x + station*t.y
    }
    private var section: SurfaceDesign.Section? { try? item.design.section(atV:atV) }
    private var inspection: String {
        guard let section else { return "Check the surface dimensions and U/V limits." }
        let maxK = section.spans.joined().map { abs($0.curvaturePerMM) }.max() ?? 0
        var text = String(format:"Peak |κ| %.5f /mm", maxK)
        if !section.seams.isEmpty {
            let edge = section.seams[max(0, min(patch-1,section.seams.count-1))]
            text += String(format:"    Join %d   Δθ %.3f°   Δκ %.5f /mm",edge.afterPatch,edge.turnDegrees,edge.curvatureJumpPerMM)
        }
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
                HStack {
                    Picker("Patch", selection:$patch) {
                        ForEach(item.design.patches.indices,id:\.self) { Text("\($0+1)").tag($0) }
                    }
                    Button("Add") {
                        item.design.patches.append(item.design.patches[patch])
                        patch = item.design.patches.count-1
                    }.disabled(item.design.patches.count >= 8)
                    Button("Remove") {
                        let old = patch
                        patch = max(0,patch-1)
                        item.design.patches.remove(at:old)
                    }.disabled(item.design.patches.count == 1)
                }
                Picker("Seam",selection:$item.design.continuity) {
                    Text("G0  Position").tag(SurfaceDesign.Continuity.G0)
                    Text("G1  Tangent").tag(SurfaceDesign.Continuity.G1)
                    Text("G2  Curvature").tag(SurfaceDesign.Continuity.G2)
                }.pickerStyle(.segmented).labelsHidden().disabled(item.design.patches.count < 2)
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
    let atV: Double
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
            let x = p.width*(Double(patch)+Double(i)/3)/Double(p.patches.count)
            let y = p.height*Double(j)/3
            return Knot(point:Self.uv(x,y,poles[index]),movable:!p.isDriven(patch:patch,column:i,row:j))
        }
        func section(_ v:Double) -> [SIMD2<Double>] {
            guard let section = try? p.section(atV:v,steps:14) else { return [] }
            return section.spans.joined().map { Self.uv($0.alongMM, v*p.height, $0.liftMM) }
        }
        let rows = (0...14).map { section(p.trimV.x + Double($0)/14*(p.trimV.y-p.trimV.x)) }
        let columnCount = rows.first?.count ?? 0
        let slices = (0..<columnCount).map { i in rows.map { $0[i] } }
        let cut = section(atV)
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
            ctx.stroke(path(cut),with:.color(.mint),lineWidth:2.4)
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
