import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct MakerToolsSheet: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var id: CADID?
    @State private var settings: MakerTools
    @State private var issue: String?
    @State private var exporting = false
    private let onPreview: () -> Void
    private let clearance, hole, sliding, snap: Double

    init(document: SceneDocument, widthMM: Double = 180, depthMM: Double = 180, heightMM: Double = 180,
         marginMM: Double = 5, clearanceMM: Double = 0.25, holeAllowanceMM: Double? = nil,
         slidingMM: Double? = nil, snapMM: Double? = nil, bodyID: CADID? = nil,
         onPreview: @escaping () -> Void = {}) {
        self.document = document
        self.clearance = clearanceMM
        self.hole = holeAllowanceMM.map { $0 / 2 } ?? clearanceMM
        self.sliding = slidingMM ?? clearanceMM
        self.snap = snapMM ?? clearanceMM
        self.onPreview = onPreview
        _settings = State(initialValue: MakerTools(bed: .init(widthMM,depthMM,heightMM),margin:marginMM,clearance:slidingMM ?? clearanceMM))
        _id = State(initialValue:bodyID ?? document.part.visibleBodies.first?.id ?? document.part.bodies.first?.id)
    }

    private var selected: EvaluatedBody? { document.part.bodies.first { $0.id == id } }
    private var proposal: Result<MakerTools.Proposal,Error> {
        Result {
            guard let solid = selected else { throw MCPFailure("Choose a solid to modify.") }
            let bounds = solid.scene.properties
            return try settings.propose(minimum:bounds.minimum, maximum:bounds.maximum, target:solid.id)
        }
    }

    var body: some View {
        let current = proposal
        VStack(alignment:.leading, spacing:14) {
            Label("Maker Tools", systemImage:"hammer.fill").font(.title2.bold())
            HStack {
                Picker("Solid", selection:$id) {
                    ForEach(document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                Picker("Tool", selection:$settings.kind) {
                    ForEach(MakerTools.Kind.allCases, id:\.self) { Text($0.title).tag($0) }
                }.onChange(of:settings.kind) { _, kind in
                    (settings.size, settings.length) = kind.defaults
                    switch kind {
                    case .insert: settings.clearance = 0
                    case .keeper: settings.clearance = snap
                    case .magnet, .teardrop: settings.clearance = hole
                    case .hinge, .bearing: settings.clearance = clearance
                    default: settings.clearance = sliding
                    }
                    settings.axis = .auto
                    settings.u = 0; settings.v = 0; issue = nil
                }
            }
            Picker("Axis", selection:$settings.axis) {
                Text("Automatic").tag(MakerTools.Axis.auto)
                Text("+X · YZ").tag(MakerTools.Axis.x)
                Text("−Y · XZ").tag(MakerTools.Axis.y)
                if settings.kind != .teardrop { Text("+Z · XY").tag(MakerTools.Axis.z) }
            }.pickerStyle(.segmented)
            if settings.kind == .split {
                HStack {
                    Picker("Connector", selection:$settings.joint) {
                        Text("Rectangular key").tag(MakerTools.Joint.key)
                        Text("Round pin").tag(MakerTools.Joint.round)
                        Text("Plain seam").tag(MakerTools.Joint.plain)
                    }
                    Picker("Pieces", selection:$settings.pieces) {
                        Text("Automatic").tag(0)
                        ForEach(2...4, id:\.self) { Text(String($0)).tag($0) }
                    }
                }
                Text("Bed \(settings.bed.x.formatted()) × \(settings.bed.y.formatted()) × \(settings.bed.z.formatted()) mm   ·   \(settings.margin.formatted()) mm margin")
                    .foregroundStyle(.secondary).font(.callout)
            }
            fields
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    switch current {
                    case .failure(let error): Text(error.localizedDescription).foregroundStyle(.orange)
                    case .success(let plan):
                        Text(plan.summary).font(.headline).foregroundStyle(Color.accentColor)
                        if settings.kind == .split && plan.partCount > 1 {
                            HStack(spacing:5) {
                                ForEach(1...plan.partCount, id:\.self) { piece in
                                    Text("Part \(piece)").font(.callout.weight(.medium)).frame(maxWidth:.infinity)
                                        .padding(.vertical,8).background(Color.accentColor.opacity(0.12),in:.rect(cornerRadius:6))
                                    if piece < plan.partCount { Image(systemName:"arrow.right").foregroundStyle(.secondary) }
                                }
                            }
                            ForEach(plan.instructions,id:\.self) { Text($0) }
                        }
                        Text(hint).foregroundStyle(.secondary)
                    }
                    if let issue { Text(issue).foregroundStyle(.orange) }
                }.frame(maxWidth:.infinity, alignment:.leading).font(.callout).textSelection(.enabled)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if (try? current.get().assemblySVG) != nil {
                    Button("Save Guide…") { exporting = true }
                }
                Spacer()
                Text("Review before applying.").foregroundStyle(.secondary)
                Button("Preview in Model") {
                    do {
                        guard let solid = selected, let app = NSApp.delegate as? Application else {
                            throw MCPFailure("Open a part in MacCad to start a preview.")
                        }
                        try current.get().preview(solid,using:MacCadMCP(application:app),document:document,settings:settings)
                        dismiss()
                        onPreview()
                    } catch { issue = error.localizedDescription }
                }.disabled((try? current.get().recipe.steps.isEmpty) != false || document.isWorking)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:590,height:550)
        .fileExporter(isPresented:$exporting, document:(try? current.get().assemblySVG).map(AssemblySVG.init),
                      contentType:.svg,defaultFilename:"Make It Fit.svg") { result in
            if case .failure(let error) = result { issue = error.localizedDescription }
        }
    }

    private func field(_ title:String,_ value: Binding<Double>) -> some View {
        HStack { Text(title); Spacer(); DecimalTextField(title:title,value:value,decimals:4,width:80).labelsHidden() }
    }

    private var fields: some View {
        let split = settings.kind == .split
        return HStack(alignment:.top,spacing:24) {
            VStack {
                if split { field("Seam shift · mm",$settings.shift) }
                if !split || settings.joint != .plain {
                    field("Size · mm",$settings.size)
                    if settings.kind != .teardrop { field("Length · mm",$settings.length) }
                }
            }
            if !split || settings.joint != .plain {
                VStack {
                    field("U offset · mm",$settings.u)
                    if !settings.kind.edge { field("V offset · mm",$settings.v) }
                    if settings.kind == .vent {
                        Stepper("\(settings.slots) slots",value:$settings.slots,in:1...12)
                    } else if ![.dovetail,.pin,.snap].contains(settings.kind) {
                        field("Clearance per side · mm",$settings.clearance)
                    }
                }
            }
        }
    }

    private var hint: String {
        let base = "U and V follow the selected plane’s axes from the center of the part. "
        switch settings.kind {
        case .split: return "Check the proposed seams in the model. Shift them along the signed axis. " + (settings.joint == .plain ? "" : base + "Keys are 1.5× as wide as their size.")
        case .magnet, .nut: return base + "Enter hardware diameter or nut width across flats and the hardware thickness. Allow clearance at the floor and sides."
        case .insert: return base + "Use the supplier’s pilot diameter and depth. The straight pocket starts at the end of the selected axis."
        case .snap: return "Use U to center the hook on the upper edge. Size sets beam thickness. Check bending and layer orientation before use."
        case .keeper: return base + "Match size to beam thickness. Set length to the beam span across the edge. Check hook deflection before printing."
        case .teardrop: return base + "Size sets the nominal bore diameter. Print with +Z up."
        case .dovetail,.groove: return "Use matching neck width and length for both parts. The tongue extends from the high V edge. Its socket opens on the low V edge."
        case .vent: return base + "Size controls width. Length is the distance between slot cap centers."
        case .hinge: return "U positions the hinge on the upper edge. Size sets pin diameter. Length runs from pivot to leaf tip. Keep both parts together for printing."
        case .bearing: return base + "Size sets spindle diameter and length sets sleeve height. Print assembled and keep supports out of the gaps."
        case .pin: return base + "Size is the outside diameter."
        }
    }
}


private struct AssemblySVG: FileDocument {
    static var readableContentTypes: [UTType] { [.svg] }
    let data: Data
    init(_ xml: String) { data = Data(xml.utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw MCPFailure("Choose an SVG file.") }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}
