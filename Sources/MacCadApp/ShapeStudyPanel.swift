import SwiftUI
import MacCadSketch
import MacCadCore
import simd

@MainActor
struct ShapeSession {
    let document:SceneDocument
    let feature:Feature
    let design:SurfaceDesign
    let revision:UInt64
    init(_ document:SceneDocument,_ id:CADID) throws {
        guard let feature = document.part.package.manifest.features.first(where:{$0.id == id && $0.enabled}),
              case .spatial(.surface(let design)) = feature.parameters, design.cage != nil,
              document.part.states[id] == .valid else { throw MCPFailure("Select a valid NURBS surface.") }
        self.document=document
        self.feature=feature
        self.design=design
        revision=document.part.package.manifest.revision
    }
    func checked(_ settings:ShapeStudy.Options) -> ShapeStudy.Options {
        var result=settings
        for binding in feature.expressions {
            if case .stationCoordinate(let i,let axis) = binding.field, axis == result.axis {
                result.fixedPoles.append(i)
            }
        }
        return result
    }
    func run(_ settings:ShapeStudy.Options) async throws -> ShapeStudy.Report {
        let report=try await ShapeStudy.solve(design,options:checked(settings),geometry:document.geometry)
        try Task.checkCancellation()
        guard revision == document.part.package.manifest.revision else { throw MCPFailure("The model changed. Repeat the study.") }
        return report
    }
    func apply(_ settings:ShapeStudy.Options,index:Int,preview:Bool) async throws -> Double {
        let shape=try ShapeStudy.variant(design,checked(settings),index:index)
        let edit=SurfaceEdit(id:feature.id,design:shape,editing:true)
        return try await edit.run(in:document,revision:revision,preview:preview).scene.properties.volume
    }
    // Link an entire axis in component space. Recompute each coefficient
    // from the current pole, so applying a link never jumps the shape.
    func link(axis:Int,parameter:String?,center:Double,preview:Bool) async throws -> Int {
        guard let cage=design.cage, design.surfaceSources.isEmpty, (0...2).contains(axis),
              center.isFinite, abs(center)<1e6 else {throw MCPFailure("Choose an independent cage and a finite pivot.")}
        var package=document.part.package
        guard let i=package.manifest.features.firstIndex(where:{$0.id == feature.id}) else {throw MCPFailure("Missing feature.")}
        var bindings=feature.expressions.filter {
            if case .stationCoordinate(_,let a)=$0.field {return a != axis}
            return true
        }
        if let parameter {
            let v=try package.manifest.parameterResolution().value(for:parameter)
            guard v.kind == .length, v.value > 0 else {throw MCPFailure("Choose a positive length parameter.")}
            for (j,p) in cage.poles.enumerated() {
                let k=(p[axis]-center)/v.value
                let formula=try ParameterFormula("\(center) mm + \(parameter) * (\(k))",unit:.mm,locale:Locale(identifier:"en_US_POSIX"))
                bindings.append(.init(field:.stationCoordinate(j+1,axis),formula:formula))
            }
        }
        package.manifest.features[i].expressions=bindings
        _ = try await document.evaluateMCPModel(at:revision,selection:feature.id,preview:preview) { history in
            try await history.prepare(package,editing:feature.id)
        }
        return bindings.count
    }
}

extension MacCadMCP {
    static let shapeStudyTool = tool("shape_study","""
        Search 1–12 fairing and crown variations on a thick NURBS surface. Keep perimeter, fixedPoles
        (one-based, column first then row within column), and formula-driven coordinates fixed.
        Travel limits each interior pole along axis (default z). maxExtentChangeMM limits absolute changes to XYZ box sizes. Rank by fairness (17x17 sampled
        curvature variation), total area, mass or maximum material volume. Returns baseline,
        trials with reasons and rankedIndices. Use trialIndex to preview the full rebuild, and
        preview:false with trialIndex to commit an accepted choice. Repeat with the same settings.
        Alternatively pass driveParameter to link one coordinate axis about centerMM to a positive
        length parameter or detach:true to remove that axis's bindings. These actions also preview by default.
        """,["revision":integer,"featureID":string,"goal":choice(ShapeStudy.Goal.allCases.map(\.rawValue)),
             "count":integer,"travelMM":number,"densityKgM3":number,"minVolumeMM3":number,
             "maximumBendPerMM":number,"maxExtentChangeMM":number,"axis":choice(["x","y","z"]),
             "fixedPoles":["type":"array","items":integer,"maxItems":1024],
             "trialIndex":integer,"preview":boolean,"driveParameter":string,"detach":boolean,"centerMM":number],
             requiring:["revision","featureID"])
    func shapeStudy(_ args:Arguments,in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let session=try ShapeSession(doc,args.required("featureID"))
        let preview:Bool=try args.optional("preview") ?? true
        let selection:Int?=try args.optional("trialIndex")
        let axis:String=try args.optional("axis") ?? "z"
        let parameter:String?=try args.optional("driveParameter")
        let detach:Bool=try args.optional("detach") ?? false
        var opt=ShapeStudy.Options()
        opt.axis=["x","y","z"].firstIndex(of:axis) ?? 2
        if parameter != nil || detach {
            guard selection == nil, parameter == nil || !detach else {throw MCPFailure("Choose either a dimension link, detach, or a trial.")}
            let count=try await session.link(axis:opt.axis,parameter:parameter,center:args.optional("centerMM") ?? 0,preview:preview)
            return ["revision":doc.part.package.manifest.revision,"preview":preview,"bindingCount":count]
        }
        guard preview || selection != nil else {throw MCPFailure("Specify trialIndex to apply a shape.")}
        opt.count=try args.optional("count") ?? 5
        opt.travelMM=try args.optional("travelMM") ?? 4
        opt.goal=try args.optional("goal") ?? .fairness
        opt.densityKgM3=try args.optional("densityKgM3") ?? 650
        opt.minVolumeMM3=try args.optional("minVolumeMM3") ?? 0
        opt.maxExtentChangeMM=try args.optional("maxExtentChangeMM") ?? 0
        opt.maximumBendPerMM=try args.optional("maximumBendPerMM") ?? 0
        opt.fixedPoles=try args.optional("fixedPoles") ?? []
        let report=try await session.run(opt)
        var result:Object=["report":try json(report),"preview":preview]
        if let selection {
            guard report.rankedIndices.contains(selection) else { throw MCPFailure("Choose an accepted trial index.") }
            result["volumeMM3"]=try await session.apply(opt,index:selection,preview:preview)
            result["design"]=try json(ShapeStudy.variant(session.design,session.checked(opt),index:selection))
        }
        result["revision"]=doc.part.package.manifest.revision
        return result
    }
}

struct ShapeStudyPanel:View {
    @ObservedObject var document:SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var id:CADID?
    @State private var options=ShapeStudy.Options()
    @State private var result:ShapeStudy.Report?
    @State private var chosen:Int?
    @State private var session:ShapeSession?
    @State private var job:Task<Void,Never>?
    @State private var message=""
    @State private var pivot=0.0
    @State private var parameter=""
    @State private var showOriginal=true
    @State private var viewAxis=0
    @State private var fixed=""
    private var canOptimize: Bool {
        guard let design = session?.design, let net = design.cage else { return false }
        return net.rows >= 3 && net.columns >= 3 && design.depth > 0 && design.region == nil
    }
    private var walls:[Feature] {
        document.part.package.manifest.features.filter {
            guard $0.enabled, case .spatial(.surface(let p))=$0.parameters else {return false}
            return p.cage != nil && p.surfaceSources.isEmpty && document.part.states[$0.id] == .valid
        }
    }
    private var parameters:[String] {
        (document.part.package.manifest.parameters ?? []).filter{$0.kind == .length}.map(\.name)
    }
    private func reset() {
        result=nil; chosen=nil; message=""
        session=id.flatMap {try? ShapeSession(document,$0)}
    }
    private func perform(_ operation:@escaping @MainActor () async throws -> Void) {
        job=Task { @MainActor in
            defer { job=nil }
            do { try await operation() }
            catch is CancellationError { message="Study cancelled." }
            catch { message=error.localizedDescription }
        }
    }
    private var controls:some View {
        Form {
            Picker("Surface",selection:$id) {
                if id == nil { Text("Choose a surface").tag(nil as CADID?) }
                ForEach(Array(walls.enumerated()),id:\.element.id){ number, wall in
                    Text("\(wall.name) · \(number+1)").tag(Optional(wall.id))
                }
            }
            Picker("Move along",selection:$options.axis) {
                Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2)
            }.pickerStyle(.segmented)
            if canOptimize {
                Picker("Minimize",selection:$options.goal) {
                    Text("Curvature variation").tag(ShapeStudy.Goal.fairness)
                    Text("Total area").tag(ShapeStudy.Goal.area)
                    Text("Mass").tag(ShapeStudy.Goal.mass)
                    Text("Volume loss").tag(ShapeStudy.Goal.volume)
                }
                Stepper("Variants  \(options.count)",value:$options.count,in:1...12)
                TextField("Travel · mm",value:$options.travelMM,format:.number)
                TextField("Density · kg/m³",value:$options.densityKgM3,format:.number)
                TextField("Min volume · mm³",value:$options.minVolumeMM3,format:.number)
                TextField("Size change · mm",value:$options.maxExtentChangeMM,format:.number)
                TextField("Max bend · 1/mm",value:$options.maximumBendPerMM,format:.number)
                TextField("Lock poles",text:$fixed,prompt:Text("6, 7, 11"))
                Text("Rim poles stay fixed. Count poles down each column from 1. Zero disables a limit.").font(.caption).foregroundStyle(.secondary)
                Button("Find shapes",systemImage:"waveform.path.ecg") {
                    guard let session else {return}
                    let tokens=fixed.split { $0 == "," || $0.isWhitespace }
                    let numbers=tokens.compactMap {Int($0)}
                    guard tokens.count==numbers.count else { message="Enter pole numbers separated by commas."; return }
                    options.fixedPoles=numbers
                    message="Measuring the solids…"
                    perform {
                        let report=try await session.run(options)
                        result=report; chosen=report.rankedIndices.first
                        message="\(report.rankedIndices.count) accepted · material volume and mass of the wall · sampled curvature"
                    }
                }.buttonStyle(.borderedProminent)
            } else {
                Text("Use a wall with at least 3 × 3 poles and no intersection trim to compare shapes. You can still link coordinates on this surface.").font(.callout)
            }
            Divider()
            DisclosureGroup("Drive this axis from a length") {
                Picker("Scale with",selection:$parameter) {
                    Text("No parameter").tag("")
                    ForEach(parameters,id:\.self) { Text($0).tag($0) }
                }
                TextField("Pivot · mm",value:$pivot,format:.number)
                HStack {
                    Button("Link") { link(parameter) }.disabled(parameter.isEmpty)
                    Button("Detach") { link(nil) }
                }
                Text("Replaces the formulas on this axis. Change the length in Parameters to resize the cage.").font(.caption)
            }
        }.formStyle(.grouped).frame(width:325)
    }
    private func link(_ name:String?) {
        guard let session else {return}
        perform {
            _ = try await session.link(axis:options.axis,parameter:name,center:pivot,preview:false)
            dismiss()
        }
    }
    private var proposed:SurfaceDesign? {
        guard let chosen, let session else {return nil}
        return try? ShapeStudy.variant(session.design,session.checked(options),index:chosen)
    }
    private func metrics(_ m:ShapeStudy.Metrics) -> String {
        String(format:"%.1f g    %.0f mm²    %.0f mm³    Δκ %.6f",m.massGrams,m.areaMM2,m.volumeMM3,m.curvatureVariationPerMM)
    }
    @ViewBuilder private var comparison:some View {
        if let session {
            HStack {
                Toggle("Original",isOn:$showOriginal)
                Spacer()
                Picker("View",selection:$viewAxis) {
                    Text("3D").tag(0); Text("XY").tag(1); Text("XZ").tag(2); Text("YZ").tag(3)
                }.pickerStyle(.segmented).frame(width:240)
            }
            ShapeOverlay(base:session.design,variant:proposed,showOriginal:showOriginal,view:viewAxis)
                .frame(minHeight:190)
            if let result {
                Text("Original   "+metrics(result.baseline)).foregroundStyle(.secondary)
                if let chosen, let m=result.trials[chosen-1].metrics {
                    Text(String(format:"%.2f × %.2f × %.2f mm   ·   Peak bend %.5f /mm",
                                m.extentMM.x,m.extentMM.y,m.extentMM.z,m.maximumBendPerMM))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    let indices=result.rankedIndices + result.trials.filter{$0.rejection != nil}.map(\.index)
                    ForEach(indices,id:\.self) { i in
                        let t=result.trials[i-1]
                        Button {
                            chosen=i
                        } label: {
                            HStack {
                                Text("#\(i)").bold().frame(width:34)
                                Text(t.rejection ?? t.metrics.map(metrics) ?? "")
                                Spacer()
                                if chosen == i {Image(systemName:"checkmark.circle.fill")}
                            }.padding(7).background(chosen == i ? Color.accentColor.opacity(0.18) : .clear,in:RoundedRectangle(cornerRadius:7))
                        }.buttonStyle(.plain).disabled(t.rejection != nil).help(t.metrics.map(metrics) ?? "")
                    }
                }.frame(height:170)
            }
        } else {
            ContentUnavailableView("Choose a NURBS wall",systemImage:"square.3.layers.3d",description:Text("Start with Model → Surface → NURBS cage, or open Portofino."))
        }
    }
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text("Shape Study").font(.title2.bold())
                Spacer()
                if job != nil { ProgressView().controlSize(.small) }
            }.padding()
            Divider()
            HStack(spacing:0) {
                controls.disabled(walls.isEmpty)
                Divider()
                VStack(alignment:.leading) {comparison}.monospacedDigit().padding().frame(maxWidth:.infinity)
            }.disabled(job != nil)
            Divider()
            HStack {
                Text(message).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {job?.cancel(); dismiss()}.keyboardShortcut(.cancelAction)
                Button("Apply shape") {
                    guard let chosen, let session else {return}
                    perform {
                        _ = try await session.apply(options,index:chosen,preview:false)
                        dismiss()
                    }
                }.keyboardShortcut(.defaultAction).disabled(chosen == nil || job != nil)
            }.padding()
        }.frame(width:900,height:640)
        .onAppear {
            id=walls.first(where:{$0.id==document.selectedFeature})?.id ?? walls.first?.id
            reset()
        }
        .onChange(of:id){ reset() }
        .onChange(of:options){ old,new in
            var before=old; before.fixedPoles=new.fixedPoles
            if before != new {reset()}
        }
        .onChange(of:fixed){ reset() }
        .onDisappear {job?.cancel()}
    }
}

private struct ShapeOverlay:View {
    let base:SurfaceDesign
    let variant:SurfaceDesign?
    let showOriginal:Bool
    let view:Int
    private func lines(_ shape:SurfaceDesign?) -> [[CGPoint]] {
        guard let shape, let net=try? shape.lattice(intervalsU:24,intervalsV:16) else {return []}
        let curves=net + net[0].indices.map { i in net.map{$0[i]} }
        return curves.map { row in row.map { p in
            switch view {
            case 1: return CGPoint(x:p.x,y:-p.y)
            case 2: return CGPoint(x:p.x,y:-p.z)
            case 3: return CGPoint(x:p.y,y:-p.z)
            default: return CGPoint(x:0.86*p.x-0.5*p.y,y:0.25*p.x+0.43*p.y-0.866*p.z)
            }
        }}
    }
    var body:some View {
        let original=lines(base), proposal=lines(variant)
        Canvas { context,size in
            let points=(original+proposal).flatMap{$0}
            let box=points.reduce(CGRect.null) { $0.union(CGRect(origin:$1,size:.zero)) }
            guard !box.isNull else {return}
            let s=min((size.width-40)/max(0.01,box.width),(size.height-40)/max(0.01,box.height))
            func stroke(_ lines:[[CGPoint]],_ color:Color) {
                var path=Path()
                for line in lines {
                    path.addLines(line.map { CGPoint(x:($0.x-box.midX)*s+size.width/2,y:($0.y-box.midY)*s+size.height/2) })
                }
                context.stroke(path,with:.color(color),lineWidth:1.2)
            }
            if showOriginal || proposal.isEmpty {stroke(original,.white.opacity(proposal.isEmpty ? 0.72:0.36))}
            stroke(proposal,.cyan.opacity(0.84))
        }.background(Color(red:0.045,green:0.09,blue:0.14),in:RoundedRectangle(cornerRadius:12))
    }
}
