import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

extension MacCadMCP {
    static let gussetTool = tool("gusset", """
        Read saved gussets, optionally by featureID or skeleton source. Give featureID and an absolute .dxf path
        to export a saved flat profile. To create or replace one plate supply source and plate, optionally
        featureID to edit, name and preview. Use three one-based stations on the same 3D sketch.
        Leg lengths run from the intersection of the inset lines. Insets shift each arm toward the other.
        Offset moves the plate center along A cross B. Relief cuts the root back on both legs. Tip clip trims
        each tip on its adjacent edges. Hole diameter places a circle at the full triangle incenter.
        All lengths in mm. Optional dimensions default to zero. Verify physical contact separately.
        """,["revision":integer,"source":string,"featureID":string,"name":string,"preview":boolean,
             "path":string,"overwrite":boolean,"plate":modelingObject([
                "corner":integer,"armA":integer,"armB":integer,"legA":number,"legB":number,"thickness":number,
                "insetA":number,"insetB":number,"offset":number,"relief":number,"tipClip":number,"holeDiameter":number
             ],requiring:["corner","armA","armB","legA","legB","thickness"])],requiring:["revision"])

    func gusset(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args,in:doc)
        guard !doc.editing else { throw MCPFailure("Finish editing before working with gussets.") }
        let source: CADID? = try args.optional("source")
        var id: CADID? = try args.optional("featureID")
        let preview: Bool = try args.optional("preview") ?? false
        let revision = doc.part.package.manifest.revision
        if let source {
            guard case .spatial(.path)? = doc.part.package.manifest.features.first(where:{ $0.id == source })?.parameters,
                  doc.part.states[source] == .valid else { throw MCPFailure("Choose a valid 3D sketch.") }
        }
        var part = doc.part
        if args.has("plate") {
            guard let source, !args.has("path"), !args.has("overwrite") else {
                throw MCPFailure("Supply a skeleton source. Export a saved gusset in a separate call.")
            }
            let p = try args.sub("plate")
            let g = try FrameGusset(corner:p.required("corner"),armA:p.required("armA"),armB:p.required("armB"),
                legA:p.required("legA"),legB:p.required("legB"),thickness:p.required("thickness"),
                insetA:p.optional("insetA") ?? 0,insetB:p.optional("insetB") ?? 0,offset:p.optional("offset") ?? 0,
                relief:p.optional("relief") ?? 0,tipClip:p.optional("tipClip") ?? 0,holeDiameter:p.optional("holeDiameter") ?? 0)
            let name: String? = try args.optional("name")
            guard name?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != true else {
                throw MCPFailure("Use a nonempty plate name.")
            }
            let edit = SpatialEdit(.gusset(g),sources:[source],editing:id,name:name)
            part = try await edit.apply(doc,revision:revision,preview:preview)
            id = edit.id
        } else if args.has("name") || args.has("preview") || (args.has("overwrite") && !args.has("path")) {
            throw MCPFailure("Use name and preview with a plate, and overwrite only with an export path.")
        }

        var rows: [Object] = []
        var saved: FrameGusset.Layout?
        var paths: [CADID:SpatialSketch] = [:]
        var stations: [CADID:[SIMD3<Double>]] = [:]
        for f in part.package.manifest.features where f.enabled {
            if case .spatial(.path(let sketch)) = f.parameters { paths[f.id] = sketch }
            guard case .spatial(.gusset(let g)) = f.parameters, id == nil || id == f.id,
                  let master = f.inputs.first?.producer, source == nil || source == master else { continue }
            guard part.states[f.id] == .valid, let body = f.outputs.first?.bodyId, let sketch = paths[master] else {
                throw MCPFailure("Resolve “\(f.name)” and its skeleton before reading the plate.")
            }
            let points = try stations[master] ?? sketch.solved()
            stations[master] = points
            let layout = try g.layout(on:points)
            saved = layout
            rows.append(try ["featureID":f.id.description,"name":f.name,"source":master.description,"bodyID":body.description,
                             "plate":json(g),"layout":json(layout)])
        }
        guard id == nil || !rows.isEmpty else { throw MCPFailure("Select a matching enabled gusset plate.") }
        var result: Object = ["revision":doc.part.package.manifest.revision,"preview":preview,"gussets":rows]
        if args.has("path") {
            guard let saved, id != nil else { throw MCPFailure("Give a saved gusset featureID to export.") }
            let url = try args.path(extensions:["dxf"])
            try await writeExport(to:url,overwrite:args.overwrite(),in:window) { try saved.dxf() }
            result["path"] = url.path
        }
        return result
    }
}

extension SceneDocument {
    func startGussetPlate() {
        spatialEditor = SpatialEdit(.gusset(.init()),sources:selectedFeature.map { [$0] } ?? [])
    }
}

struct FrameGussetPanel: View {
    @ObservedObject var document: SceneDocument
    let edit: SpatialEdit
    let revision: UInt64
    let paths: [Feature]
    @State private var source: CADID?
    @State private var g: FrameGusset
    @State private var name: String
    @State private var error: String?
    @State private var working = false
    @State private var task: Task<Void,Never>?
    @Environment(\.dismiss) private var dismiss

    init(document: SceneDocument, edit: SpatialEdit, plate: FrameGusset) {
        self.document = document; self.edit = edit
        let manifest = document.part.package.manifest
        revision = manifest.revision
        paths = manifest.features.filter { f in
            if case .spatial(.path(let path)) = f.parameters {
                return path.stations.count >= 3 && document.part.states[f.id] == .valid
            }
            return false
        }
        _source = State(initialValue:edit.initialSource(in:paths))
        _g = State(initialValue:plate)
        _name = State(initialValue:manifest.features.first { $0.id == edit.id }?.name ?? "Gusset Plate")
    }

    var body: some View {
        let selected = paths.first { $0.id == source }
        let points: [SIMD3<Double>] = {
            if case .spatial(.path(let sketch))? = selected?.parameters { return (try? sketch.solved()) ?? [] }
            return []
        }()
        let layout = Result { try g.layout(on:points) }
        let valid = (try? layout.get()) != nil && document.part.package.manifest.revision == revision
        return VStack(alignment:.leading,spacing:12) {
            Label("Gusset Plate",systemImage:"triangle").font(.title2.bold())
            if paths.isEmpty {
                ContentUnavailableView("Start with a 3D sketch",systemImage:"pencil.and.ruler",
                    description:Text("Place a corner and one station along each support."))
            } else {
                HStack(alignment:.top,spacing:18) {
                    VStack(alignment:.leading,spacing:10) {
                        Picker("Skeleton",selection:$source) {
                            if source == nil { Text("Choose a valid 3D sketch").tag(CADID?.none) }
                            ForEach(paths) { Text($0.name).tag(Optional($0.id)) }
                        }
                        let members = (try? FramePiece.list(document.part,source:source)) ?? []
                        FrameDiagram(points:points,existing:members.map(\.cut),proposed:[],focus:g.references,plate:try? layout.get())
                        switch layout {
                        case .failure(let issue):
                            Text(issue.localizedDescription).foregroundStyle(.orange)
                        case .success(let plate):
                            Text("\(plate.angleDegrees,specifier:"%.2f")°    •    \(plate.areaMM2,specifier:"%.2f") mm²    •    \(plate.volumeMM3,specifier:"%.2f") mm³")
                                .font(.callout.monospacedDigit().bold())
                            if let edge = plate.edgeClearanceMM {
                                Text("Opening to nearest edge   \(edge,specifier:"%.3f") mm").font(.callout.monospacedDigit())
                            }
                        }
                    }
                    VStack(alignment:.leading,spacing:10) {
                        TextField("Name",text:$name)
                        station("Corner",$g.corner,points.count)
                        station("Along A",$g.armA,points.count)
                        station("Along B",$g.armB,points.count)
                        Divider()
                        field("Leg A",$g.legA); field("Leg B",$g.legB)
                        field("Inset from A",$g.insetA); field("Inset from B",$g.insetB)
                        field("Thickness",$g.thickness); field("Center offset",$g.offset)
                        field("Root relief",$g.relief); field("Clip tips",$g.tipClip)
                        field("Opening Ø",$g.holeDiameter)
                    }.frame(width:248)
                }.disabled(working)
                Text("Insets follow the inside faces. Offset follows A × B. Verify contact with the actual supports after applying.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.orange).lineLimit(2).help(error) }
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export Preview DXF…") { export(layout) }.disabled(working || !valid)
                Spacer()
                Text("Dimensions in mm").foregroundStyle(.secondary)
                Button(edit.editing ? "Update Plate" : "Create Plate") { apply() }
                    .keyboardShortcut(.defaultAction).disabled(working || !valid || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(18).frame(width:770,height:568)
        .onDisappear { task?.cancel() }
        .onChange(of:document.part.package.manifest.revision) { if !working { error = "Model changed. Reopen the plate." } }
    }

    private func station(_ title: String, _ selection: Binding<Int>, _ count: Int) -> some View {
        Picker(title,selection:selection) {
            ForEach(0..<count,id:\.self) { i in Text("\(i+1)").tag(i+1) }
        }
    }

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        LabeledContent(label) { TextField(label,value:value,format:.number).frame(width:96) }
    }

    private func apply() {
        guard let source else { return }
        let operation = SpatialEdit(.gusset(g),sources:[source],editing:edit.editing ? edit.id : nil,name:name)
        working = true
        task = Task { @MainActor in
            defer { working = false }
            do {
                _ = try await operation.apply(document,revision:revision,preview:false)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export(_ proposal: Result<FrameGusset.Layout,Error>) {
        guard let url = MacCadSavePanel.choose(name:name+".dxf",types:[UTType(filenameExtension:"dxf") ?? .data],
                                               title:"Export Gusset Preview",allowsOther:false) else { return }
        do { try proposal.get().dxf().write(to:url,options:.atomic) }
        catch { self.error = error.localizedDescription }
    }
}
