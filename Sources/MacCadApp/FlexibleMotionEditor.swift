import SwiftUI
import MacCadCore
import MacCadSketch

/// MOD-85. Native solids represent the neutral position. Station IDs remain
/// stable on a dimension edit so additional hardware can ride with a wheel.
extension FlexibleMotion {
    private struct Section {
        var edges: [Curve]
        var base, depth: Double
        var finish: BodyAppearancePreset
    }

    private func section(_ s: Station, index: Int) -> Section {
        func strip(_ width: Double, _ level: Double, _ height: Double, _ appearance: BodyAppearancePreset, gap: Double = 0) -> Section {
            let u = P(cos(s.angle),sin(s.angle))
            let v = P(-u.y,u.x)
            let a = s.center-u*((s.size-gap)/2), b = s.center+u*((s.size-gap)/2)
            let d = v*(width/2)
            let points = [a-d,b-d,b+d,a+d]
            let edges: [Curve] = points.indices.map { .line(points[$0],points[($0+1)%4]) }
            return .init(edges:edges,base:level,depth:height,finish:appearance)
        }
        switch s.shape {
        case .sheave:
            var rim = [Curve]()
            if kind == .chain {
                // Pitch polygon with roller clearance. The teeth are illustrative,
                // not a sprocket standard. Pins pass between alternating plates.
                let tooth = 2 * Double.pi / Double(teeth)
                var points = [P]()
                for k in 0..<teeth {
                    let a = Double(k)*tooth - .pi/2
                    for (offset,h) in [(-0.25,-0.23),(0.25,-0.23),(0.35,0.04),(0.65,0.04)] {
                        let angle = a + offset*tooth
                        points.append(s.center+P(cos(angle),sin(angle))*(s.size+h*pitchMM))
                    }
                }
                rim = points.indices.map { .line(points[$0],points[($0+1)%points.count]) }
            } else {
                rim = [.circle(center:s.center,radius:s.size-1.6)]
            }
            let arbor = min(3.2,s.size*0.26)
            rim.append(.circle(center:s.center,radius:arbor))
            rim.append(.circle(center:s.center+P(s.size*0.57,0),radius:s.size*0.075))
            return .init(edges:rim,base:0,depth:7,finish:index == 0 ? .turnedBrass : .satinSteel)
        case .belt: return strip(2,0,7,index % 12 == 4 ? .turnedBrass : .rubber,gap:0.35)
        case .link:
            let u = P(cos(s.angle),sin(s.angle))
            let a = s.center-u*(s.size/2), b = s.center+u*(s.size/2)
            let r = pitchMM*0.24, d = P(-u.y,u.x)*r
            let edges: [Curve] = [
                .line(a-d,b-d),.arc(center:b,radius:r,startAngle:s.angle - .pi/2,sweep:.pi),
                .line(b+d,a+d),.arc(center:a,radius:r,startAngle:s.angle + .pi/2,sweep:.pi),
                .circle(center:a,radius:pitchMM*0.18),.circle(center:b,radius:pitchMM*0.18)
            ]
            return .init(edges:edges,base:index%4 == 0 ? 7.1 : 8.5,depth:1.3,
                         finish:index%4 == 0 ? .turnedBrass : .turnedSteel)
        case .pin: return .init(edges:[.circle(center:s.center,radius:s.size)],base:0.2,depth:10.1,finish:.polishedSteel)
        case .fold: return strip(1.2,index%2 == 0 ? -3 : -1.7,1.2,.turnedBrass)
        case .blade: return strip(1.5,0,7,.satinSteel,gap:0.035)
        case .anchor: return .init(edges:[.circle(center:s.center,radius:7)],base:-5,depth:2,finish:.satinSteel)
        case .carriage:
            let top = s.center.y+s.size
            let points = [P(-6,s.center.y-6),P(6,s.center.y-6),P(6,top),P(-6,top)]
            return .init(edges:points.indices.map { .line(points[$0],points[($0+1)%4]) },
                         base:-5,depth:2,finish:.midnightGlaze)
        }
    }

    @MainActor func build(in doc: SceneDocument, revision: UInt64, preview: Bool) async throws -> [CADID] {
        let home = try frame(0)
        var package = doc.part.package
        let prior = package.manifest.compoundMotion
        let fresh = package.manifest.features.isEmpty
        guard doc.canStartFeature, package.manifest.revision == revision,
              fresh ? prior == nil : prior?.flexibleMotion?.kind == kind && prior?.joints.count == home.stations.count else {
            throw MCPFailure("Use a blank part or update the same mechanism and link count.")
        }
        var joints = [CompoundMotion.Joint]()
        var finishes = [BodyAppearancePreset]()
        for (i,s) in home.stations.enumerated() {
            let piece = section(s,index:i)
            let name = "\(s.shape.rawValue.capitalized) \(i+1)"
            let slot = 2*i
            var entities = [SketchEntity]()
            if fresh {
                joints.append(.init(name:name,axis:[0,0,1],pivot:[s.center.x,s.center.y,0],ratios:.zero,linear:false,bodies:[]))
            } else {
                let fs = package.manifest.features
                guard let original = prior?.joints[i],
                      fs.indices.contains(slot+1), fs[slot].enabled, fs[slot+1].enabled,
                      fs[slot+1].name == name, fs[slot+1].inputs == [.profile(fs[slot].id)],
                      fs[slot+1].outputs.first?.bodyId == original.bodies.first,
                      case .extrude = fs[slot+1].parameters, case .sketch(let sketch) = fs[slot].parameters,
                      sketch.constraints.isEmpty, sketch.entities.count == piece.edges.count,
                      fs[slot].expressions.isEmpty, fs[slot+1].expressions.isEmpty else {
                    throw MCPFailure("Restore the generated solids and their motion assignments before rebuilding.")
                }
                entities = sketch.entities
                joints.append(original)
                joints[i].pivot = [s.center.x,s.center.y,0]
            }
            let edges = piece.edges.enumerated().map { k,e in SketchEntity(e,id:fresh ? CADID() : entities[k].id) }
            let sketch = SketchParameters(frame:SketchFrame(.xy),draft:.init(entities:edges),planeOffset:piece.base)
            let solid = ExtrudeParameters(distance:piece.depth,direction:.normal,mode:.newBody)
            if fresh {
                finishes.append(piece.finish)
                let f = Feature(.sketch(sketch),inputs:[.datum(.xy)],name:name+" profile")
                package.manifest.features += [f,Feature(.extrude(solid),inputs:[.profile(f.id)],name:name)]
            } else {
                package.manifest.features[slot].parameters = .sketch(sketch)
                package.manifest.features[slot+1].parameters = .extrude(solid)
            }
        }
        if fresh {
            package = try await PartEvaluator(geometry:doc.geometry).evaluate(package).package
            let bodies = Dictionary(uniqueKeysWithValues:package.manifest.bodies.enumerated().map { ($0.element.id,$0.offset) })
            for i in joints.indices {
                guard let id = package.manifest.features[2*i+1].outputs.first?.bodyId, let slot = bodies[id] else {
                    throw MCPFailure("Cannot generate "+joints[i].name)
                }
                joints[i].bodies = [id]
                package.manifest.bodies[slot] = BodyRecord(id:id,name:joints[i].name,appearance:finishes[i])
            }
        }
        var rig = CompoundMotion(joints:joints)
        rig.flexibleMotion = self
        package.manifest.compoundMotion = rig
        let result = try await doc.evaluateMCPModel(at:revision,preview:preview) { history in
            let candidate = try await history.prepare(package)
            guard package.manifest.features.prefix(2*joints.count).allSatisfy({candidate.result.states[$0.id] == .valid}) else {
                throw MCPFailure("A station failed to form. Check the flexible motion dimensions.")
            }
            return candidate
        }
        if fresh && !preview { doc.fit() }
        return result.package.manifest.compoundMotion?.joints.compactMap { $0.bodies.first } ?? []
    }
}

extension MacCadMCP {
    static let flexibleMotionTool = tool("flexible_motion","""
        Build an editable XY belt with spring return, roller chain, folded spring or cantilever tine.
        Analyze the specified angle in degrees or inspect the installed drive. Detail returns ordered station positions in mm
        and angles in radians. For a new design specify kind (default belt). Belt driverMM, drivenMM and idlerMM are pitch
        radii. travelMM is sinusoidal amplitude. springRate is N/mm. Chain uses equal even teeth and spanLinks per straight.
        Preview checks solid geometry. Build in a blank part. Update keeps the kind and number of stations. Omitted fields
        inherit the installed design. Play via compound_motion show or play. Forces assume static spring balance.
        """,["revision":integer,"action":choice(["inspect","analyze","preview","build","update"]),
             "kind":choice(FlexibleMotion.Kind.self),"degrees":range(-36000...36000),"detail":boolean,
             "spacingMM":range(100...200),"driverMM":range(15...42),"drivenMM":range(15...42),
             "idlerMM":range(12...28),"liftMM":range(45...95),"travelMM":range(0...40),
             "springRate":range(0.01...20),"teeth":intRange(10...36),"spanLinks":intRange(8...36),
             "pitchMM":range(4...20),"lengthMM":range(40...200)],requiring:["action","revision"])

    func flexibleMotion(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let action: String = try args.required("action")
        let manifest = doc.part.package.manifest
        let prior = manifest.compoundMotion?.flexibleMotion
        var p = prior ?? FlexibleMotion()
        let degrees: Double = try args.optional("degrees") ?? 0
        let detail: Bool = try args.optional("detail") ?? false
        var keys: Set<String> = ["document","action","revision","detail","degrees"]
        if action == "inspect" {
            guard prior != nil else { throw MCPFailure("Open a saved flexible mechanism.") }
        } else {
            p.kind = try args.optional("kind") ?? p.kind
            keys.insert("kind")
            switch p.kind {
            case .belt: keys.formUnion(["spacingMM","driverMM","drivenMM","idlerMM","liftMM","travelMM","springRate"])
            case .chain: keys.formUnion(["teeth","spanLinks","pitchMM"])
            case .spring: keys.formUnion(["travelMM","springRate"])
            case .tine: keys.formUnion(["travelMM","lengthMM"])
            }
        }
        try args.requireKeys(keys,"Use only the fields supported by this mechanism and action.")
        guard abs(degrees) <= 36000 else { throw MCPFailure("Use ±36,000° of drive travel.") }
        p.spacingMM = try args.optional("spacingMM") ?? p.spacingMM
        p.driverMM = try args.optional("driverMM") ?? p.driverMM
        p.drivenMM = try args.optional("drivenMM") ?? p.drivenMM
        p.idlerMM = try args.optional("idlerMM") ?? p.idlerMM
        p.liftMM = try args.optional("liftMM") ?? p.liftMM
        p.travelMM = try args.optional("travelMM") ?? p.travelMM
        p.springRate = try args.optional("springRate") ?? p.springRate
        p.teeth = try args.optional("teeth") ?? p.teeth
        p.spanLinks = try args.optional("spanLinks") ?? p.spanLinks
        p.pitchMM = try args.optional("pitchMM") ?? p.pitchMM
        p.lengthMM = try args.optional("lengthMM") ?? p.lengthMM
        let frame = try p.frame(degrees)
        var metricsFrame = frame
        if !detail { metricsFrame.stations = [] }
        guard var metrics = try json(metricsFrame) as? Object else { throw MCPFailure("Could not read motion data.") }
        if !detail { metrics.removeValue(forKey:"stations") }
        var ids = manifest.compoundMotion?.joints.compactMap { $0.bodies.first } ?? []
        if action != "inspect" && action != "analyze" {
            guard action == "preview" || (action == "update" && prior != nil) ||
                    (action == "build" && manifest.features.isEmpty) else {
                throw MCPFailure("Use build for a blank part and update for a saved mechanism.")
            }
            ids = try await p.build(in:doc,revision:manifest.revision,preview:action == "preview")
        } else if action == "analyze" && p != prior { ids = [] }
        return ["revision":doc.part.package.manifest.revision,"design":try json(p),
                "degrees":degrees,"pose":metrics,"count":frame.stations.count,
                "bodyIDs":ids.map(\.description),"committed":action == "build" || action == "update"]
    }
}

struct FlexibleMotionEditor: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var design = FlexibleMotion()
    @State private var angle = 0.0
    @State private var busy = false
    @State private var message = ""
    private var installed: FlexibleMotion? { document.part.package.manifest.compoundMotion?.flexibleMotion }

    private func field(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField(name,value:value,format:.number.grouping(.never)).frame(width:70)
        }
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:11) {
            Picker("Mechanism",selection:$design.kind) {
                ForEach(FlexibleMotion.Kind.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }.disabled(installed != nil)
            Divider()
            if design.kind == .belt {
                field("Shaft spacing",$design.spacingMM)
                field("Driver radius",$design.driverMM)
                field("Driven radius",$design.drivenMM)
                field("Idler radius",$design.idlerMM)
                field("Idler lift",$design.liftMM)
            }
            if design.kind == .chain {
                Group {
                    Stepper("\(design.teeth) teeth per wheel",value:$design.teeth,in:10...36,step:2)
                    Stepper("\(design.spanLinks) links per span",value:$design.spanLinks,in:8...36)
                }.disabled(installed != nil)
                field("Chain pitch",$design.pitchMM)
            } else {
                if design.kind == .tine { field("Tine length",$design.lengthMM) }
                field("Stroke amplitude",$design.travelMM)
                if design.kind != .tine { field("Rate (N/mm)",$design.springRate) }
            }
            Text(hint).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            Spacer()
        }.textFieldStyle(.roundedBorder).frame(width:227)
    }

    private var hint: String {
        switch design.kind {
        case .belt: "The driven axle slides. The spring lifts the idler to keep the belt taut. Tension assumes equal loads on both spans."
        case .chain: "Two equal pitch circles turn together. Change the pitch to resize the assembly."
        case .spring: "Each fold keeps its length. Force uses a 30 mm free length."
        case .tine: "The cantilever follows an imposed tip movement. Segments keep their length."
        }
    }

    private func draw(_ f: FlexibleMotion.Frame) -> some View {
        Canvas { context, size in
            let x = design.kind == .tine ? design.lengthMM/2 : 0.0
            let y: Double = design.kind == .belt ? (design.liftMM+design.idlerMM+50-design.driverMM)/2 : (design.kind == .spring ? 25 : 0)
            let w,h: Double
            switch design.kind {
            case .belt:
                w = design.spacingMM/2 + max(design.driverMM,design.drivenMM+design.travelMM)+2
                h = max(design.driverMM,design.drivenMM)+y+7
            case .chain:
                h = f.stations[0].size+design.pitchMM/3
                w = abs(f.stations[0].center.x)+h
            case .spring:
                w = 10
                h = 32+design.travelMM
            case .tine:
                w = x
                h = design.travelMM+2
            }
            let scale = min(size.width/(2.25*w),size.height/(2.25*h))
            context.translateBy(x:size.width/2-x*scale,y:size.height/2+y*scale)
            context.scaleBy(x:scale,y:-scale)
            for (i,s) in f.stations.enumerated() {
                var g = context
                g.translateBy(x:s.center.x,y:s.center.y)
                g.rotate(by:.radians(s.angle))
                let r = s.size
                let gold = Color(red:0.96,green:0.72,blue:0.32)
                switch s.shape {
                case .sheave,.anchor,.pin:
                    let path = Path(ellipseIn:.init(x:-r,y:-r,width:r*2,height:r*2))
                    g.fill(path,with:.color(.teal.opacity(0.48)))
                    g.stroke(path,with:.color(gold),lineWidth:1)
                    if s.shape == .sheave {
                        g.fill(Path(CGRect(x:0,y:-0.7,width:r,height:1.4)),with:.color(.white))
                    }
                default:
                    let h: Double = s.shape == .link ? 3 : s.shape == .fold ? 1.3 : 2
                    let path = Path(CGRect(x:-r/2,y:-h/2,width:r,height:h))
                    let mark = s.shape == .belt && i%12 == 4
                    g.fill(path,with:.color(mark ? gold : .white))
                }
            }
        }.background(Color(red:0.045,green:0.08,blue:0.14),in:RoundedRectangle(cornerRadius:12))
    }

    private func labels(_ f: FlexibleMotion.Frame) -> String {
        if let length = f.beltLengthMM, let lift = f.idlerHeightMM, let force = f.tensionN {
            return String(format:"Belt %.2f mm   ·   Idler %.2f mm   ·   Tension %.2f N",length,lift,force)
        }
        if let length = f.chainLengthMM { return String(format:"Chain %.2f mm   ·   %d links",length,(f.stations.count-2)/2) }
        if let tip = f.tipTravelMM { return String(format:"Tip travel %+.2f mm",tip) }
        return String(format:"Spring %.2f mm   ·   Force %.2f N",f.springLengthMM ?? 0,f.springForceN ?? 0)
    }

    private func apply(_ preview: Bool) {
        let p = design, revision = document.part.package.manifest.revision
        busy = true
        Task {
            defer { busy = false }
            do {
                let ids = try await p.build(in:document,revision:revision,preview:preview)
                if preview { message = "\(ids.count) solids checked" }
                else { dismiss() }
            } catch { message = error.localizedDescription }
        }
    }

    var body: some View {
        let frame = Result { try design.frame(angle) }
        VStack(spacing:14) {
            HStack {
                Label("Flexible Motion",systemImage:"link").font(.title2.bold())
                Spacer()
                Text("Dimensions in mm").foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(spacing:18) {
                controls
                VStack {
                    switch frame {
                    case .failure(let error):
                        Text(error.localizedDescription).foregroundStyle(.orange).frame(maxWidth:.infinity,maxHeight:.infinity)
                    case .success(let f):
                        draw(f)
                        Text(labels(f)).font(.callout.monospacedDigit())
                    }
                    HStack {
                        Slider(value:$angle,in:-360...360)
                        Text(String(format:"%.1f°",angle)).monospacedDigit().frame(width:68)
                    }
                }
            }
            Divider()
            HStack {
                Text(message).lineLimit(2).textSelection(.enabled)
                Spacer()
                Button("Check solids") { apply(true) }
                Button(installed == nil ? "Build":"Update") { apply(false) }.buttonStyle(.borderedProminent)
            }.disabled((try? frame.get()) == nil)
        }.padding(18).frame(minWidth:760,idealWidth:820,minHeight:490,idealHeight:535)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { if let installed { design = installed } }
        .onChange(of:design) { _,_ in message = "" }
    }
}
