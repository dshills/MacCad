import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// MOD-79. Every contour is a closed chain in the underlying sketch, including
/// the exact polygon sampled by a rose-engine follower. The bore stays circular.
struct OrnamentPlan {
    typealias P = SIMD2<Double>
    let recipe: OrnamentRecipe
    let loops: [[P]]
    let areaMM2: Double
    var outerRadius: Double { recipe.radiusMM + (recipe.kind == .rosette ? recipe.amplitudeMM : 0) }
    var raised: Bool { [.knurl,.relief].contains(recipe.kind) }
    var count: Int { loops.reduce(0) { $0 + $1.count } }

    init(_ r: OrnamentRecipe) throws {
        try r.validate()
        recipe = r
        let n = r.lobes, phase = r.phaseDegrees * .pi / 180
        let turn = 2 * Double.pi, pitch = turn / Double(n)
        let gap = r.radiusMM - r.innerMM, fill = r.fillPercent / 100
        var contours = [[P]]()
        func point(_ angle: Double, _ radius: Double) -> P { P(cos(angle),sin(angle)) * radius }
        func wave(_ mean: Double, _ samples: Int) -> [P] {
            (0..<samples).map { i in
                let angle = Double(i) * turn / Double(samples)
                return point(angle, mean + r.amplitudeMM * cos(Double(n) * angle + phase))
            }
        }
        switch r.kind {
        case .rosette:
            guard gap - r.amplitudeMM >= 0.1 else {
                throw MCPFailure("Reduce amplitude or bore radius to leave stock under every lobe.")
            }
            contours.append(wave(r.radiusMM, max(48, n * 12)))
        case .guilloche, .relief:
            let step = (gap - 2 * r.amplitudeMM) / Double(r.rows)
            let samples = max(48, 8*n)
            guard step >= 0.2, samples * 2 * r.rows <= 2048 else {
                throw MCPFailure("Reduce rows, amplitude or lobes. Leave 0.2 mm per row and use at most 2,048 edges.")
            }
            for j in 0..<r.rows {
                let mean = r.innerMM + r.amplitudeMM + step * (Double(j) + 0.5)
                contours.append(wave(mean + step * fill / 2, samples))
                contours.append(wave(mean - step * fill / 2, samples))
            }
        case .lace, .knurl:
            let step = gap / Double(r.rows)
            let lace = r.kind == .lace
            guard n * r.rows <= (lace ? 120 : 192), step >= 0.2 else {
                throw MCPFailure("Use up to 120 petals or 192 raised diamonds and leave 0.2 mm per row.")
            }
            for j in 0..<r.rows {
                let radius = r.innerMM + (Double(j) + 0.5) * step
                let h = 0.47 * step
                for i in 0..<n {
                    let angle = pitch * (Double(i) + (j.isMultiple(of: 2) ? 0 : 0.5)) - phase / Double(n)
                    let width = pitch * 0.5 * fill
                    if lace {
                        // A tapered petal bounded by a single angular sector and radial band.
                        let sides = 14
                        let petal: [P] = (0..<sides).map { k in
                            let t = Double(k) * turn / Double(sides)
                            return point(angle + width * sin(t) * (1 - 0.25 * cos(t)) / 1.04, radius + h * cos(t))
                        }
                        contours.append(petal)
                    } else {
                        contours.append([point(angle,radius+h), point(angle+width,radius),
                                         point(angle,radius-h), point(angle-width,radius)])
                    }
                }
            }
        }
        var total = 0.0
        for (index, loop) in contours.enumerated() {
            var area = 0.0
            for i in loop.indices {
                let a = loop[i], b = loop[(i+1) % loop.count]
                area += a.x * b.y - b.x * a.y
            }
            let inner = [.relief,.guilloche].contains(r.kind) && !index.isMultiple(of: 2)
            total += abs(area) * (inner ? -0.5 : 0.5)
        }
        if r.kind == .rosette { total -= .pi * r.innerMM * r.innerMM }
        guard total > 0.001 else { throw MCPFailure("Increase the ornament size.") }
        loops = contours
        areaMM2 = total
    }

    func edges(_ center: P) -> [Curve] {
        var curves = [Curve]()
        for loop in loops {
            for i in loop.indices { curves.append(.line(center + loop[i], center + loop[(i+1) % loop.count])) }
        }
        if recipe.kind == .rosette && recipe.innerMM > 0 {
            curves.append(.circle(center: center, radius: recipe.innerMM))
        }
        return curves
    }
}

extension OrnamentRecipe.Kind {
    var title: String {
        switch self {
        case .rosette: "Rosette"
        case .guilloche: "Guilloché"
        case .relief: "Relief"
        case .lace: "Lace"
        case .knurl: "Knurl"
        }
    }
}

extension OrnamentPlan {
    struct Entry: Encodable {
        let ornamentID: CADID
        let bodyID: CADID?
        let recipe: OrnamentRecipe
        let onFace: Bool
        let name: String
    }

    static func entries(_ features: [Feature]) -> [Entry] {
        features.indices.compactMap { i in
            guard i+1 < features.count, case .sketch(let sketch) = features[i].parameters,
                  let saved = sketch.ornament, case .extrude = features[i+1].parameters,
                  features[i+1].inputs.first == .profile(features[i].id) else { return nil }
            let onFace: Bool
            if case .face = features[i].inputs.first { onFace = true } else { onFace = false }
            let form = features[i+1]
            return Entry(ornamentID: form.id, bodyID: form.outputs.first?.bodyId,
                         recipe: saved, onFace: onFace, name: form.name)
        }
    }

    struct Result: Encodable {
        let ornamentID, bodyID: CADID
        let volumeMM3: Double
    }

    @MainActor
    func apply(_ document: SceneDocument, revision: UInt64, preview: Bool,
               replace: CADID?, support: FeatureInput?) async throws -> Result {
        let part = document.part
        var package = part.package
        guard document.canStartFeature, !document.isExporting, package.manifest.revision == revision else {
            throw MCPFailure("Finish the current edit and refresh the document.")
        }
        let old = package.manifest.features
        let r = recipe
        var input = support ?? .datum(r.plane)
        var existing: Int?
        if let replace {
            guard support == nil, let i = old.firstIndex(where: { $0.id == replace }), i > 0,
                  case .sketch(let saved) = old[i-1].parameters, saved.ornament?.kind == r.kind,
                  let ref = old[i-1].inputs.first else {
                throw MCPFailure("Select an existing ornament of this type to edit.")
            }
            if case .face = ref { input = ref }
            existing = i-1
        }
        var target: BodyVersion?
        var origin = P(r.xMM, r.yMM)
        var frame = SketchFrame(r.plane)
        var shift = r.offsetMM
        var volume = areaMM2
        var base = 0.0
        var distance = r.thicknessMM
        var mode = ExtrudeParameters.Mode.newBody
        var direction = ExtrudeParameters.Direction.normal
        var owner: CADID?
        var profile = [Curve]()
        func disk() -> Curve { .circle(center: origin, radius: r.radiusMM) }
        // Resolve the output key of a single new profile without replaying the entire document.
        func output(_ sketch: SketchParameters, bodyID: CADID) async throws -> FeatureOutput {
            let solids = try await document.geometry.extrude(sketch.draft, frame: frame,
                                                             start: shift, distance: r.thicknessMM)
            guard solids.count == 1, let key = solids.first?.profileKey else {
                throw MCPFailure("The new profile must produce one ornament.")
            }
            return FeatureOutput(bodyID,.create,key)
        }
        func parameters(_ curves: [Curve], at index: Int?, offset: Double) throws -> SketchParameters {
            var previous = [SketchEntity]()
            if let i = index {
                guard i >= 0, old[i].enabled, old[i+1].enabled, old[i].expressions.isEmpty, old[i+1].expressions.isEmpty,
                      case .sketch(let prior) = old[i].parameters, prior.constraints.isEmpty,
                      prior.rectangularPatterns.isEmpty, prior.circularPatterns.isEmpty,
                      prior.mirrorLinks.isEmpty, prior.outlineOffsets.isEmpty, prior.planeAngle == nil else {
                    throw MCPFailure("Restore the original ornament features before regenerating.")
                }
                previous = prior.entities
            }
            let entities = curves.enumerated().map { i, curve in
                SketchEntity(curve, id: previous.count == curves.count ? previous[i].id : CADID())
            }
            return SketchParameters(frame: frame, draft: SketchDraft(entities: entities), planeOffset: offset)
        }
        if case .face(let version, let key) = input {
            guard r.kind != .rosette, let body = part.versions[version],
                  existing != nil || part.active[version.bodyId] == version else {
                throw MCPFailure("Choose a current flat face for a pattern or create the rosette on a datum.")
            }
            frame = try await document.geometry.frame(of: key, on: body.scene.solid)
            let c = try await document.geometry.planarFaceCentroid(of: key, on: body.scene.solid).centroid - frame.origin
            origin += P(simd_dot(c, frame.xDirection), simd_dot(c, frame.yDirection))
            owner = old.first(where: { $0.id == version.featureId })?.componentID
            shift = 0
            base = body.scene.properties.volume
            target = version
        } else if r.kind == .lace {
            profile.append(disk())
            volume = .pi * r.radiusMM * r.radiusMM - areaMM2
        } else if r.kind != .rosette {
            guard raised || r.depthMM < r.thicknessMM else { throw MCPFailure("Make grooves shallower than the blank.") }
            let blank = try parameters([disk()], at: existing.map { $0 - 2 }, offset: shift)
            let form = ExtrudeParameters(distance: r.thicknessMM, mode: .newBody)
            if let i = existing {
                guard i >= 2, old[i-1].inputs == [.profile(old[i-2].id)],
                      case .extrude(let e) = old[i-1].parameters, e.mode == .newBody,
                      let id = old[i-1].outputs.first?.bodyId,
                      old[i+1].inputs.last == .target(BodyVersion(id, old[i-1].id)) else {
                    throw MCPFailure("Restore the paired disk and pattern.")
                }
                package.manifest.features[i-1].parameters = .extrude(form)
                package.manifest.features[i-2].parameters = .sketch(blank)
                package.manifest.features[i-2].inputs = [input]
                target = BodyVersion(id,old[i-1].id)
            } else {
                let f = Feature(.sketch(blank), inputs: [input], name: "Disk profile")
                var g = Feature(.extrude(form), inputs: [.profile(f.id)], name: "Ornament blank")
                let id = CADID()
                g.outputs = [try await output(blank, bodyID: id)]
                package.manifest.features += [f,g]
                package.manifest.bodies.append(BodyRecord(id: id, name: g.name))
                target = BodyVersion(id,g.id)
            }
            shift += r.thicknessMM
            base = .pi * r.radiusMM * r.radiusMM * r.thicknessMM
        }
        if target != nil {
            distance = r.depthMM
            direction = raised ? .normal : .reverse
            mode = raised ? .join : .cut
        }
        let expected = base + (mode == .cut ? -1 : 1) * volume * distance
        if raised {
            // Joins require positive overlap with the stock. Offset the sketch into
            // the face and extend by the same amount to keep the finished height.
            let overlap = min(0.01, r.thicknessMM * 0.05)
            shift -= overlap
            distance += overlap
        }
        var sketch = try parameters(profile + edges(origin), at: existing, offset: shift)
        sketch.ornament = r
        let form = ExtrudeParameters(distance: distance, direction: direction, mode: mode)
        let id = replace ?? CADID()
        if let i = existing {
            guard case .extrude(let e) = old[i+1].parameters, e.mode == mode, e.direction == direction,
                  e.extent == .distance, e.pattern == nil else { throw MCPFailure("Restore the ornament extrusion.") }
            package.manifest.features[i].parameters = .sketch(sketch)
            package.manifest.features[i].inputs = [input]
            package.manifest.features[i+1].parameters = .extrude(form)
            // A new lobe count replaces profile edges and changes the sweep key.
            // Resolve its single output before redirecting the original body ID.
            if mode == .newBody, case .sketch(let prior) = old[i].parameters,
               prior.entities.count != sketch.entities.count {
                guard old[i+1].outputs.count == 1, let body = old[i+1].outputs.first?.bodyId else {
                    throw MCPFailure("Restore the original single ornament body.")
                }
                package.manifest.features[i+1].outputs = [try await output(sketch, bodyID: body)]
            }
        } else {
            let f = Feature(.sketch(sketch), inputs: [input], name: r.kind.title + " profile", componentID: owner)
            var inputs: [FeatureInput] = [.profile(f.id)]
            if let target { inputs.append(.target(target)) }
            package.manifest.features += [f, Feature(.extrude(form), inputs: inputs, name: r.kind.title, id: id, componentID: owner)]
        }
        let evaluation = try await document.evaluateMCPModel(at: revision, selection: id, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: id)
            guard let body = candidate.result.package.manifest.features.first(where: { $0.id == id })?.outputs.first?.bodyId,
                  let p = candidate.result.versions[BodyVersion(body,id)]?.scene.properties,
                  p.solidCount == 1, abs(p.volume-expected) < max(1e-6,volume*distance*1e-5) else {
                throw MCPFailure("The full pattern must fit on one solid. Reduce its size, row count or depth.")
            }
            return candidate
        }
        guard let body = evaluation.package.manifest.features.first(where: { $0.id == id })?.outputs.first?.bodyId,
              let properties = evaluation.versions[BodyVersion(body,id)]?.scene.properties else { throw MCPFailure("Missing ornament.") }
        if old.isEmpty && !preview { document.fit() }
        return Result(ornamentID: id, bodyID: body, volumeMM3: properties.volume)
    }
}

extension MacCadMCP {
    static let ornamentalGeometryTool = tool("ornamental_geometry", """
        Make editable rosette cams, pierced lace disks, raised relief, guilloché grooves or diamond face knurls.
        list reads saved recipes. analyze returns curves without editing. preview evaluates the solid.
        build appends. update regenerates by ornamentID. Give ornamentID on analyze/preview to start with a saved recipe.
        Default XY blank. Optional planar support instead for any pattern except rosette. Center xMM/yMM is relative
        to face centroid or datum. innerMM is bore radius for rosette or inside pattern radius. radiusMM is mean
        cam radius or blank radius. Only amplitudeMM, lobes and phaseDegrees shape the cam. fillPercent sets band
        width or petal/diamond spread. depthMM sets groove/relief height or lace depth on a face. All sizes in mm.
        """, ["revision": integer, "action": choice(["list","analyze","preview","build","update"]),
              "kind": choice(OrnamentRecipe.Kind.allCases.map(\.rawValue)), "ornamentID": string,
              "plane": choice(["XY","XZ","YZ"]), "support": faceSelector, "offsetMM": number,
              "xMM": number, "yMM": number, "innerMM": range(0...500), "radiusMM": range(1...500),
              "amplitudeMM": range(0...500), "lobes": intRange(3...48), "rows": intRange(1...10),
              "phaseDegrees": range(-360...360), "fillPercent": range(10...90),
              "thicknessMM": range(0.01...1000), "depthMM": range(0.001...1000)],
        requiring: ["action","revision"])

    func ornamentalGeometry(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let manifest = doc.part.package.manifest
        let list = OrnamentPlan.entries(manifest.features)
        let action: String = try args.required("action")
        if action == "list" { return ["revision": manifest.revision, "ornaments": try json(list)] }
        let id: CADID? = try args.optional("ornamentID")
        let item = list.first { $0.ornamentID == id }
        guard ["analyze","preview","build","update"].contains(action), id == nil || item != nil,
              action != "update" || id != nil, action != "build" || id == nil else {
            throw MCPFailure("Use update with an ornamentID from list or build a new pattern without an ID.")
        }
        var r = item?.recipe ?? OrnamentRecipe()
        r.kind = try args.optional("kind") ?? r.kind
        r.radiusMM = try args.optional("radiusMM") ?? r.radiusMM
        r.innerMM = try args.optional("innerMM") ?? r.innerMM
        r.amplitudeMM = try args.optional("amplitudeMM") ?? r.amplitudeMM
        r.fillPercent = try args.optional("fillPercent") ?? r.fillPercent
        r.lobes = try args.optional("lobes") ?? r.lobes
        r.rows = try args.optional("rows") ?? r.rows
        r.phaseDegrees = try args.optional("phaseDegrees") ?? r.phaseDegrees
        r.depthMM = try args.optional("depthMM") ?? r.depthMM
        r.thicknessMM = try args.optional("thicknessMM") ?? r.thicknessMM
        r.xMM = try args.optional("xMM") ?? r.xMM
        r.yMM = try args.optional("yMM") ?? r.yMM
        r.plane = try args.optional("plane") ?? r.plane
        r.offsetMM = try args.optional("offsetMM") ?? r.offsetMM
        var support: FeatureInput?
        if args.has("support") {
            guard id == nil else { throw MCPFailure("Keep the original support when updating.") }
            let f = try planarFace(args.sub("support"), in: doc.part)
            support = .face(f.body.version, f.key)
        }
        guard item == nil || item?.recipe.kind == r.kind else { throw MCPFailure("Keep the saved ornament type.") }
        if support != nil || item?.onFace == true {
            guard r.kind != .rosette, !args.hasAny(["plane","offsetMM","thicknessMM"]) else {
                throw MCPFailure("Face ornaments use the selected plane and stock. Use a datum for a rosette.")
            }
        }
        let plan = try OrnamentPlan(r)
        var result: Object = ["recipe": try json(r), "edges": plan.count, "loops": plan.loops.count,
                              "patternAreaMM2": plan.areaMM2, "outerRadiusMM": plan.outerRadius]
        if action == "analyze" {
            result["localContoursMM"] = try json(plan.loops)
        } else {
            let build = try await plan.apply(doc, revision: manifest.revision, preview: action == "preview",
                                             replace: id, support: support)
            result["ornamentID"] = build.ornamentID.description
            result["bodyID"] = build.bodyID.description
            result["volumeMM3"] = build.volumeMM3
        }
        result["revision"] = doc.part.package.manifest.revision
        result["committed"] = ["build","update"].contains(action)
        return result
    }
}

struct OrnamentalGeometryEditor: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var recipe = OrnamentRecipe()
    @State private var selected: CADID?
    @State private var face = false
    @State private var status = ""
    @State private var busy = false
    @State private var revision: UInt64 = 0

    private var entries: [OrnamentPlan.Entry] {
        OrnamentPlan.entries(document.part.package.manifest.features)
    }
    private var wave: Bool { [.guilloche,.relief,.rosette].contains(recipe.kind) }
    private var cam: Bool { recipe.kind == .rosette }
    private var plan: OrnamentPlan? { try? OrnamentPlan(recipe) }

    private func diagram(_ p: OrnamentPlan) -> some View {
        Canvas { context, size in
            context.translateBy(x: size.width/2, y: size.height/2)
            let scale = min(size.width, size.height) * 0.44 / p.outerRadius
            context.scaleBy(x:scale,y:-scale)
            var outline = Path()
            let n = p.outerRadius
            let dark = Color(red:0.04,green:0.09,blue:0.15)
            if !cam {
                let edge = Path(ellipseIn:CGRect(x:-n,y:-n,width:2*n,height:2*n))
                context.fill(edge,with:.color(p.raised ? .teal.opacity(0.6) : .orange.opacity(0.9)))
                context.stroke(edge,with:.color(.yellow),lineWidth:1/scale)
            }
            for loop in p.loops {
                outline.addLines(loop.map { CGPoint(x:$0.x,y:$0.y) })
                outline.closeSubpath()
            }
            if cam && recipe.innerMM > 0 {
                let b = recipe.innerMM
                outline.addEllipse(in:CGRect(x:-b,y:-b,width:2*b,height:2*b))
            }
            let gradient = Gradient(colors:[.orange,Color(red:1,green:0.91,blue:0.56),.orange])
            let ink = GraphicsContext.Shading.linearGradient(gradient,startPoint:CGPoint(x:-n,y:n),endPoint:CGPoint(x:n,y:-n))
            context.fill(outline,with:p.raised || cam ? ink : .color(dark),style:FillStyle(eoFill:true))
            context.stroke(outline,with:.color(.yellow.opacity(0.6)),lineWidth:0.55/scale)
        }.background(Color(red:0.04,green:0.09,blue:0.15),in:RoundedRectangle(cornerRadius:12))
    }

    private func choose(_ id: CADID?) {
        if let item = entries.first(where: { $0.ornamentID == id }) {
            recipe = item.recipe
            face = item.onFace
        } else {
            face = document.planarSupport != nil
            recipe = OrnamentRecipe(kind: face ? .guilloche : .rosette)
        }
    }

    private func submit(_ plan: OrnamentPlan, preview: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                var support: FeatureInput?
                if selected == nil && face {
                    guard let pick = document.planarSupport else { throw MCPFailure("Select a planar face first.") }
                    support = .face(pick.version,pick.key)
                }
                let result = try await plan.apply(document,revision:revision,preview:preview,replace:selected,support:support)
                if preview { status = "Solid verified · \(result.volumeMM3.formatted(.number.precision(.fractionLength(2)))) mm³" }
                else { dismiss() }
            } catch { status = error.localizedDescription }
        }
    }

    private func field(_ title: String, _ binding: Binding<Double>) -> some View {
        TextField(title,value:binding,format:.number.grouping(.never)).frame(maxWidth:125)
    }

    private var controls: some View {
        Form {
            Picker("Design",selection:$selected) {
                Text("New").tag(CADID?.none)
                ForEach(Array(entries.enumerated()),id:\.element.ornamentID) { i, entry in
                    Text("\(i+1) · \(entry.name)").tag(Optional(entry.ornamentID))
                }
            }
            Picker("Pattern",selection:$recipe.kind) {
                ForEach(OrnamentRecipe.Kind.allCases,id:\.self) { k in Text(k.title).tag(k) }
            }.disabled(selected != nil)
            if document.planarSupport != nil && selected == nil && !cam {
                Toggle("Use selected face",isOn:$face)
            }
            Stepper("Lobes · \(recipe.lobes)",value:$recipe.lobes,in:3...48)
            if !cam { Stepper("Rows · \(recipe.rows)",value:$recipe.rows,in:1...10) }
            field(cam ? "Mean radius" : "Outer radius", $recipe.radiusMM)
            field(cam ? "Bore radius" : "Inner radius", $recipe.innerMM)
            if wave { field("Amplitude",$recipe.amplitudeMM) }
            if !cam { field("Fill (%)",$recipe.fillPercent) }
            field("Phase (°)",$recipe.phaseDegrees)
            if face || (!cam && recipe.kind != .lace) { field("Depth or height",$recipe.depthMM) }
            if !face {
                field("Thickness",$recipe.thicknessMM)
                Picker("Plane",selection:$recipe.plane) {
                    ForEach(DatumPlane.allCases,id:\.self) { p in Text(p.rawValue).tag(p) }
                }
                field("Plane offset",$recipe.offsetMM)
            }
            field("Center X",$recipe.xMM)
            field("Center Y",$recipe.yMM)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("Ornamental Geometry",systemImage:"seal").font(.title2.bold())
                Spacer()
                Text("Dimensions in mm").foregroundStyle(.secondary)
            }
            HStack(spacing:18) {
                ScrollView { controls.padding(4) }.frame(width:315)
                if let plan { diagram(plan) }
                else {
                    Text(errorText).foregroundStyle(.orange).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(status.isEmpty ? "\(plan?.count ?? 0) profile segments · \(face ? "Face center" : "Datum")" : status)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Check solid") { if let plan { submit(plan,preview:true) } }.disabled(plan == nil)
                Button(selected == nil ? "Build" : "Update") { if let plan { submit(plan,preview:false) } }
                    .keyboardShortcut(.defaultAction).disabled(plan == nil)
            }
        }
        .padding(20).frame(minWidth:840,minHeight:575)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            revision = document.part.package.manifest.revision
            selected = entries.first { $0.ornamentID == document.selectedFeature }?.ornamentID
            choose(selected)
        }
        .onChange(of:selected) { _,id in choose(id) }
        .onChange(of:recipe) { _,new in if new.kind == .rosette { face = false }; status = "" }
        .onChange(of:face) { _,_ in status = "" }
    }

    private var errorText: String {
        do { _ = try OrnamentPlan(recipe); return "" }
        catch { return error.localizedDescription }
    }
}
