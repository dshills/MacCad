import MacCadCore
import MacCadSketch
import SwiftUI
import simd
import PDFKit
import UniformTypeIdentifiers

struct RollForm {
    var value: RolledSheet
    var formulas: [String:String]
    var prior: [FeatureExpression]

    init(_ value: RolledSheet, expressions: [FeatureExpression] = []) {
        self.value = value
        prior = expressions
        formulas = [:]
        for e in expressions {
            if case .rolled(let key) = e.field { formulas[key.rawValue] = e.formula.text }
        }
    }

    func resolve(_ manifest: PartManifest) throws -> (RolledSheet, [FeatureExpression]) {
        var sheet = value
        var links: [FeatureExpression] = []
        for key in formulas.keys.sorted() {
            guard let k = RolledSheet.Dimension(rawValue:key), let text = formulas[key] else {
                throw MCPFailure("Unknown rolled sheet dimension “\(key)”.")
            }
            let field = ModelInputError.Field.rolled(k)
            let previous = prior.first { $0.field == field && $0.formula.text == text }?.formula
            let f = try previous ?? ParameterFormula(text,unit:.mm,locale:Locale(identifier:"en_US_POSIX"))
            sheet.set(k,to:try manifest.evaluateParameterFormula(f,as:k.kind))
            links.append(FeatureExpression(field:field,formula:f))
        }
        return (sheet,links)
    }
}

extension RolledSheet.Development {
    func report(_ sheet: RolledSheet, name: String, revision: UInt64) throws -> Data {
        typealias P = DrawingPDFPainter
        let orange = CGColor(red:0.82,green:0.32,blue:0.04,alpha:1)
        let teal = CGColor(red:0.0,green:0.43,blue:0.43,alpha:1)
        let pale = CGColor(red:0.9,green:0.94,blue:0.97,alpha:1)
        func n(_ x: Double) -> String { String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),x) }
        return try P.makePDF(size:CGSize(width:842,height:595),title:name,errorMessage:"Cannot draw the roll pattern.") { c,_ in
            func text(_ v: String, _ x: Double, _ y: Double, _ w: Double, _ size: Double = 11,
                      _ color: CGColor = P.ink, _ bold: Bool = false) {
                P.drawText(v,x:x,y:y,in:c,size:size,bold:bold,color:color,maxWidth:w)
            }
            func draw(_ points: [Point2], in box: CGRect, styles: [(Range<Int>,CGColor)], closed: Bool) {
                let lo = points.reduce(points[0],simd_min), hi = points.reduce(points[0],simd_max)
                let scale = min(box.width/max(1e-8,hi.x-lo.x),box.height/max(1e-8,hi.y-lo.y))
                let pts = points.map { p -> CGPoint in
                    let q = (p - (lo+hi)*0.5)*scale
                    return CGPoint(x:box.midX+q.x,y:box.midY+q.y)
                }
                c.setLineWidth(1.3); c.setStrokeColor(P.ink); c.setFillColor(pale)
                c.beginPath(); c.addLines(between:pts)
                if closed { c.closePath(); c.drawPath(using:.fillStroke) } else { c.strokePath() }
                for (range,color) in styles {
                    c.setStrokeColor(color); c.setLineWidth(2.6)
                    c.beginPath(); c.addLines(between:Array(pts[range])); c.strokePath()
                }
            }
            try P.page(c) {
                text("MACCAD    /    ROLLED SHEET    /    MILLIMETERS",26,560,405,10,P.accent,true)
                text("REVISION \(revision)    /    DIAGRAMS · NTS",610,560,206,10,P.secondary,true)
                text(name,26,526,520,21,P.ink,true)
                text(sectorDegrees == nil ? "CYLINDER" : "CONICAL FRUSTUM",591,528,221,14,P.accent,true)
                c.setStrokeColor(P.rule); c.stroke(CGRect(x:26,y:87,width:532,height:419))
                let largeStart = sheet.startDiameter >= sheet.endDiameter
                text("FLAT PATTERN",42,482,175,10,P.secondary,true)
                text("START   \(n(startLengthMM))",195,482,160,11,teal,true)
                text("END   \(n(endLengthMM))",385,482,153,11,orange,true)
                let count = 360
                let outer = (0...count).map { point(large:true,fraction:Double($0)/Double(count)) }
                let inner = (0...count).map { point(large:false,fraction:1-Double($0)/Double(count)) }
                draw(outer+inner,in:CGRect(x:50,y:112,width:484,height:345),
                     styles:[(0..<361,largeStart ? teal : orange),(361..<722,largeStart ? orange : teal)],closed:true)
                let a = sheet.startDiameter/2, b = sheet.endDiameter/2
                text("INSIDE PROFILE",591,483,230,10,P.secondary,true)
                draw([[-a,0],[a,0],[b,heightMM],[-b,heightMM]],in:CGRect(x:602,y:369,width:196,height:96),
                     styles:[(0..<2,teal),(2..<4,orange)],closed:true)
                var dims = [("Start inside Ø",n(2*a)),("End inside Ø",n(2*b)),("Axial height",n(heightMM)),
                            ("Slant length",n(slantMM)),("Gauge / K-factor",n(sheet.thickness)+" / "+n(sheet.kFactor)),
                            ("Sweep / seam",n(sheet.sweepDegrees)+"° / "+n(sheet.seamDegrees)+"°")]
                if let sectorDegrees, let innerRadiusMM, let outerRadiusMM {
                    dims += [("Sector angle",n(sectorDegrees)+"°"),("Small radius",n(innerRadiusMM)),("Large radius",n(outerRadiusMM))]
                }
                dims += [("Blank area",n(areaMM2)+" mm²")]
                for (i,row) in dims.enumerated() {
                    let y = 339-Double(i)*26
                    text(row.0,589,y,101,10,P.secondary)
                    text(row.1,690,y,126,11,P.ink,true)
                    c.setStrokeColor(P.rule); c.setLineWidth(0.45); c.move(to:CGPoint(x:589,y:y-6))
                    c.addLine(to:CGPoint(x:816,y:y-6)); c.strokePath()
                }
                text("Start and end lengths follow the neutral layer. Edges are square to the wall. Use the DXF for full-size cutting.",26,52,790,10,P.ink,true)
                text("Confirm K-factor with the shop. No added seam overlap, trim, weld shrinkage or downstream cuts.",26,33,790,10,P.secondary)
            }
        }.0
    }
}

extension MacCadMCP {
    static let rolledSheetTool = tool("rolled_sheet", """
        Roll a cylinder or conical frustum around a 3D sketch axis. Supply revision, source and sheet to create.
        From/to are one-based stations on the inside rim planes. Dimensions in mm, angles in degrees.
        Sweep defaults to 360, seam starts at projected X (Y for X axis), K defaults to 0.5. Optional formulas
        override the matching dimensions. Include featureID and sheet to replace. Omit formulas to preserve links,
        use {} to reset. Use featureID alone to read. Add an absolute .dxf or .pdf path to export a saved roll.
        The DXF follows the neutral layer with no overlap or later machining. PDF is a dimensioned reference.
        """,["revision":integer,"featureID":string,"source":string,"name":string,"preview":boolean,
             "path":string,"overwrite":boolean,"formulas":formulaObject(RolledSheet.Dimension.allCases.map(\.rawValue)),
             "sheet":modelingObject(["from":integer,"to":integer,"startDiameter":number,"endDiameter":number,
                "thickness":number,"sweepDegrees":number,"seamDegrees":number,"kFactor":number],
                requiring:["from","to","startDiameter","endDiameter","thickness"])],requiring:["revision"])

    func rolledSheet(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args,in:doc)
        guard !doc.editing else { throw MCPFailure("Finish editing before developing a rolled sheet.") }
        let id: CADID? = try args.optional("featureID")
        let preview: Bool = try args.optional("preview") ?? false
        let manifest = doc.part.package.manifest
        let existing = manifest.features.first { $0.id == id && $0.enabled }
        var part = doc.part
        let target: CADID
        if args.has("sheet") {
            guard !args.has("path"), !args.has("overwrite") else {
                throw MCPFailure("Export the saved sheet in a separate call.")
            }
            let s = try args.sub("sheet")
            let source: CADID = try args.required("source")
            let sheet = try RolledSheet(from:s.required("from"),to:s.required("to"),
                startDiameter:s.required("startDiameter"),endDiameter:s.required("endDiameter"),
                thickness:s.required("thickness"),kFactor:s.optional("kFactor") ?? 0.5,
                sweepDegrees:s.optional("sweepDegrees") ?? 360,seamDegrees:s.optional("seamDegrees") ?? 0)
            let name: String? = try args.optional("name")
            guard name?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != true else {
                throw MCPFailure("Give the rolled sheet a name.")
            }
            var form = RollForm(sheet,expressions:existing?.expressions ?? [])
            if let links: [String:String] = try args.optional("formulas") { form.formulas = links }
            let (resolved,bindings) = try form.resolve(manifest)
            var edit = SpatialEdit(.rolled(resolved),sources:[source],editing:id,name:name)
            edit.expressions = bindings
            part = try await edit.apply(doc,revision:manifest.revision,preview:preview)
            target = edit.id
        } else {
            guard let id, !args.has("name"), !args.has("source"), !args.has("formulas"), !args.has("preview"),
                  !args.has("overwrite") || args.has("path") else {
                throw MCPFailure("Select a saved rolled sheet by featureID or give its full definition and source.")
            }
            target = id
        }
        let features = part.package.manifest.features
        guard let f = features.first(where:{ $0.id == target }), f.enabled, part.states[target] == .valid,
              case .spatial(.rolled(let sheet)) = f.parameters, let body = f.outputs.first?.bodyId,
              let source = f.inputs.first?.producer,
              case .spatial(.path(let path))? = features.first(where:{ $0.id == source })?.parameters else {
            throw MCPFailure("Choose a valid rolled sheet linked to a 3D sketch.")
        }
        let layout = try sheet.develop(on:path.solved())
        let revision = doc.part.package.manifest.revision
        var result: Object = try ["revision":revision,"featureID":target.description,"name":f.name,
            "source":source.description,"bodyID":body.description,"preview":preview,"sheet":json(sheet),
            "formulas":RollForm(sheet,expressions:f.expressions).formulas,"development":json(layout)]
        if args.has("path") {
            let url = try args.path(extensions:["dxf","pdf"])
            try await writeExport(to:url,overwrite:args.overwrite(),in:window) {
                try url.pathExtension.lowercased() == "dxf" ? layout.dxf() : layout.report(sheet,name:f.name,revision:revision)
            }
            result["path"] = url.path
        }
        return result
    }
}

extension SceneDocument {
    func startRolledSheet() {
        spatialEditor = SpatialEdit(.rolled(.init()),sources:selectedFeature.map { [$0] } ?? [])
    }
}

struct RolledSheetPanel: View {
    @ObservedObject var document: SceneDocument
    let edit: SpatialEdit
    let revision: UInt64
    let paths: [Feature]
    @State private var form: RollForm
    @State private var source: CADID?
    @State private var name: String
    @State private var showLinks: Bool
    @State private var error: String?
    @State private var working = false
    @State private var task: Task<Void,Never>?
    @State private var proposals = ProposalCache()
    @Environment(\.dismiss) private var dismiss

    init(document: SceneDocument, edit: SpatialEdit, sheet: RolledSheet) {
        self.document = document; self.edit = edit
        let manifest = document.part.package.manifest
        revision = manifest.revision
        paths = manifest.features.filter { f in
            if case .spatial(.path) = f.parameters { return document.part.states[f.id] == .valid }
            return false
        }
        _source = State(initialValue:edit.initialSource(in:paths))
        _form = State(initialValue:RollForm(sheet,expressions:edit.expressions))
        _name = State(initialValue:manifest.features.first { $0.id == edit.id }?.name ?? "Rolled Sheet")
        _showLinks = State(initialValue:!edit.expressions.isEmpty)
    }

    private struct Proposal {
        let drawing: PDFDocument
        let bytes: Data
        let operation: SpatialEdit
        let layout: RolledSheet.Development
    }

    private final class ProposalCache {
        private var key: (sheet: RolledSheet, formulas: [String:String], source: CADID?, name: String, evaluationID: UUID, revision: UInt64)?
        private var cached: Result<Proposal,Error>?

        func evaluate(_ form: RollForm, source: CADID?, name: String, evaluationID: UUID, revision: UInt64,
                      build: () throws -> Proposal) -> Result<Proposal,Error> {
            if let key, let cached, key.sheet == form.value, key.formulas == form.formulas, key.source == source,
               key.name == name, key.evaluationID == evaluationID, key.revision == revision { return cached }
            let built = Result { try build() }
            key = (form.value,form.formulas,source,name,evaluationID,revision)
            cached = built
            return built
        }
    }

    private func preview() throws -> Proposal {
        guard let source, case .spatial(.path(let path))? = paths.first(where:{ $0.id == source })?.parameters,
              document.part.package.manifest.revision == revision else {
            throw MCPFailure("Choose a valid axis sketch. Reopen the editor if the model changed.")
        }
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw MCPFailure("Enter a part name.") }
        let (sheet, links) = try form.resolve(document.part.package.manifest)
        let layout = try sheet.develop(on:path.solved())
        let bytes = try layout.report(sheet,name:name,revision:revision)
        guard let drawing = PDFDocument(data:bytes) else { throw MCPFailure("Cannot open the flat pattern.") }
        var op = SpatialEdit(.rolled(sheet),sources:[source],editing:edit.editing ? edit.id : nil,name:name)
        op.expressions = links
        return Proposal(drawing:drawing,bytes:bytes,operation:op,layout:layout)
    }

    var body: some View {
        let result = proposals.evaluate(form,source:source,name:name,evaluationID:document.part.evaluationID,
                                        revision:document.part.package.manifest.revision) { try preview() }
        let proposed = try? result.get()
        return VStack(alignment:.leading,spacing:12) {
            Label("Rolled Sheet",systemImage:"cone").font(.title2.bold())
            if paths.isEmpty {
                ContentUnavailableView("Draw the roll axis first",systemImage:"pencil.and.ruler",
                    description:Text("Create a 3D sketch with one station at each end of the axis."))
            } else {
                HStack(alignment:.top,spacing:14) {
                    if let proposed {
                        ShopDrawingPreview(document:proposed.drawing).frame(maxWidth:.infinity,maxHeight:.infinity)
                    } else if case .failure(let issue) = result {
                        Text(issue.localizedDescription).foregroundStyle(.orange).frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            TextField("Name",text:$name)
                            Picker("Axis",selection:$source) {
                                if source == nil { Text("Choose a valid axis").tag(CADID?.none) }
                                ForEach(paths) { Text($0.name).tag(Optional($0.id)) }
                            }
                            if case .spatial(.path(let p))? = paths.first(where:{ $0.id == source })?.parameters {
                                HStack {
                                    Picker("From",selection:$form.value.from) { stations(p.stations.count) }
                                    Picker("To",selection:$form.value.to) { stations(p.stations.count) }
                                }
                            }
                            Divider()
                            ForEach(RolledSheet.Dimension.allCases,id:\.self) { key in
                                LabeledContent(key.title) {
                                    TextField(key.title,value:$form.value[dynamicMember:key.key],format:.number)
                                        .labelsHidden().frame(width:95).disabled(form.formulas[key.rawValue] != nil)
                                }
                            }
                            DisclosureGroup("Driving expressions",isExpanded:$showLinks) {
                                ForEach(RolledSheet.Dimension.allCases,id:\.self) { key in
                                    LabeledContent(key.title) {
                                        TextField("Fixed",text:Binding(get:{ form.formulas[key.rawValue] ?? "" },
                                            set:{ form.formulas[key.rawValue] = $0.isEmpty ? nil : $0 })).frame(width:118)
                                    }
                                }
                            }
                            Text("Use equal diameters for a cylinder. The seam starts at projected +X (+Y for an X axis). A full turn closes the seam.")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.trailing,6)
                    }.frame(width:252)
                }.disabled(working)
            }
            if let error { Text(error).foregroundStyle(.orange).lineLimit(2).help(error) }
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview PDF…") { if let proposed { save(proposed,pdf:true) } }.disabled(working || proposed == nil)
                Button("Flat DXF…") { if let proposed { save(proposed,pdf:false) } }.disabled(working || proposed == nil)
                Spacer()
                Text("Dimensions in mm").foregroundStyle(.secondary)
                Button(edit.editing ? "Update Roll" : "Create Roll") { if let proposed { apply(proposed.operation) } }
                    .keyboardShortcut(.defaultAction).disabled(working || proposed == nil)
            }
        }.padding(18).frame(width:875,height:552)
        .onDisappear { task?.cancel() }
        .onChange(of:form.formulas) {
            if let resolved = try? form.resolve(document.part.package.manifest) { form.value = resolved.0 }
        }
    }

    private func stations(_ n: Int) -> some View {
        ForEach(0..<n,id:\.self) { i in Text("\(i+1)").tag(i+1) }
    }

    private func apply(_ operation: SpatialEdit) {
        working = true
        task = Task { @MainActor in
            defer { working = false }
            do {
                _ = try await operation.apply(document,revision:revision,preview:false)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ proposal: Proposal, pdf: Bool) {
        let type = pdf ? UTType.pdf : UTType(filenameExtension:"dxf") ?? .data
        guard let url = MacCadSavePanel.choose(name:name+(pdf ? ".pdf" : ".dxf"),types:[type],
                                              title:"Export Rolled Sheet",allowsOther:false) else { return }
        do {
            let bytes = try pdf ? proposal.bytes : proposal.layout.dxf()
            try bytes.write(to:url,options:.atomic)
        } catch { self.error = error.localizedDescription }
    }
}
