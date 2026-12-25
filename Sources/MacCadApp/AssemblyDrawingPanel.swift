import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct AssemblyDrawingPanel: View {
    typealias Layout = AssemblyDrawingSettings
    @ObservedObject var document: SceneDocument
    @State private var layout: Layout
    @State private var cached: (Source, AssemblyDrawing)?
    @State private var preview: (Request, PDFDocument, ShopDrawingPDF)?
    @State private var selectedID = "A"
    @State private var targetSheet: Int?
    @State private var failure: (Request, String)?
    @State private var feedback: String?
    @State private var ticket: ShopDrawingExportTicket?
    @State private var exportingWindow: ObjectIdentifier?
    @State private var dimension = Layout.Dimension.width

    private struct Source: Equatable {
        let evaluation: UUID, revision: UInt64, visible: [CADID]
        let planes: [AssemblyDrawing.Plane], auxiliary: Layout.Auxiliary?
        let quality: Layout.Quality
        let dimensions: [Layout.FacePair]
    }
    private struct Request: Equatable { let source: Source; let layout: Layout; let title: String }

    init(document: SceneDocument) {
        self.document = document
        _layout = State(initialValue: document.part.package.manifest.assemblyDrawing ?? Layout())
    }

    private var saved: Layout? { document.part.package.manifest.assemblyDrawing }
    private func request(for part: PartEvaluation) -> Request {
        let source = Source(evaluation: part.evaluationID, revision: part.package.manifest.revision,
                            visible: part.visibleBodies.map(\.id), planes: layout.sections.map(AssemblyDrawing.Plane.init),
                            auxiliary: layout.auxiliary, quality: layout.quality ?? .sampled, dimensions: layout.faceDimensions ?? [])
        let title = document.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        return Request(source: source, layout: layout, title: title)
    }
    private var request: Request { request(for: document.part) }
    private var ready: Bool { preview?.0 == request && preview?.2.issues.isEmpty == true && document.canShowAssemblyDrawing && ticket == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Assembly Drawing", systemImage: "square.stack.3d.up").font(.headline)
                LearningHelpButton("assembly-drawing")
                Text("A3  ·  \(document.part.package.manifest.displayLengthUnit.rawValue)").foregroundStyle(.secondary)
                Spacer()
                Button("Revert") { layout = saved ?? Layout() }.disabled(layout == (saved ?? Layout()))
                Button("Save Layout") {
                    feedback = document.saveAssemblyDrawing(layout) ? "Layout applied. Save the model to keep it on disk." : document.error
                }.disabled(!ready || layout == saved || document.saving)
                Button("Export PDF…", action: exportPDF).buttonStyle(.borderedProminent).disabled(!ready)
            }.padding(13)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        arrangementControls
                        Divider()
                        sectionControls
                        Divider()
                        auxiliaryControls
                        Divider()
                        spacingControls
                        Divider()
                        dimensionControls
                        Divider()
                        titleControls
                    }.padding(16)
                }.frame(width: 306).disabled(ticket != nil)
                Divider()
                ZStack {
                    if let preview {
                        ShopDrawingPreview(document: preview.1, targetSheet: preview.0 == request ? $targetSheet : .constant(nil))
                            .opacity(preview.0 == request ? 1 : 0.16)
                            .allowsHitTesting(preview.0 == request)
                    }
                    if let failure, failure.0 == request {
                        ContentUnavailableView("Drawing unavailable", systemImage: "doc.text.magnifyingglass", description: Text(failure.1))
                            .background(.regularMaterial)
                    } else if preview?.0 != request {
                        ProgressView("Building sheets…")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if let issue = preview?.2.issues.first, preview?.0 == request {
                    Label(issue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text(feedback ?? (document.canShowAssemblyDrawing ? "Visible components in their assembled positions   ·   Dimensions follow model edits." : "Finish editing the model to save or export."))
                        .lineLimit(2)
                }
                Spacer()
                if ticket != nil { ProgressView().controlSize(.small) }
                if preview?.0 == request { Text("\(preview?.1.pageCount ?? 0) sheets").monospacedDigit() }
            }.font(.callout).foregroundStyle(.secondary).padding(10)
        }
        .task(id: request) { await generate(request) }
        .onChange(of: saved) { old, new in
            if layout == (old ?? Layout()) { layout = new ?? Layout() }
        }
        .onChange(of: layout) { _, _ in
            if !layout.sections.contains(where: { $0.id == selectedID }) { selectSection("A") }
            feedback = nil
            ticket?.stop(.drawingChanged)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let window = notification.object as? NSWindow, ObjectIdentifier(window) == exportingWindow { ticket?.stop(.closed) }
        }
        .onChange(of: document.url) { _, _ in ticket?.stop(.drawingChanged) }
        .onReceive(document.$part) { part in
            if let ticket, preview?.0 != request(for: part) { ticket.stop(.drawingChanged) }
        }
        .onDisappear { ticket?.stop(.closed) }
    }

    private var arrangementControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("General arrangement", systemImage: "square.grid.2x2").font(.headline)
            Picker("Visibility", selection: Binding(get: { layout.quality ?? .sampled }, set: { quality in
                layout.quality = quality
                if quality == .sampled { layout.hiddenEdges = nil }
                targetSheet = 1
            })) {
                Text("Sampled").tag(Layout.Quality.sampled)
                Text("Exact").tag(Layout.Quality.exact)
            }.pickerStyle(.segmented).labelsHidden()
            if layout.quality == .exact {
                Toggle("Show hidden edges", isOn: Binding(get: { layout.hiddenEdges ?? false }, set: { layout.hiddenEdges = $0 }))
            }
            Text(layout.quality == .exact
                 ? "Resolve occlusion on the assembled solids. Dense models may require Sampled."
                 : "Fast outlines for large assemblies. Choose Exact for solid visibility and hidden edges.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Projection", selection: Binding(get: { layout.projection ?? .thirdAngle }, set: {
                layout.projection = $0
                targetSheet = 1
            })) {
                Text("Third angle").tag(Layout.Projection.thirdAngle)
                Text("First angle").tag(Layout.Projection.firstAngle)
            }
        }
    }

    private var selectedIndex: Int { layout.sections.firstIndex { $0.id == selectedID } ?? 0 }

    private var section: Binding<Layout.Section> {
        let id = selectedID
        return Binding(get: { layout.sections.first { $0.id == id } ?? layout.sections[0] }, set: { value in
            if id == "A" {
                layout.axis = value.axis; layout.fraction = value.fraction; layout.stationMM = value.stationMM; layout.jog = value.jog
                layout.alignment = value.alignment
                layout.breakRange = value.breakRange; layout.revolved = value.revolved
                layout.detailBodyID = value.detailBodyID; layout.offsets = value.offsets
            } else if let i = layout.additionalSections?.firstIndex(where: { $0.id == id }) {
                layout.additionalSections?[i] = value
            }
        })
    }

    private var sectionSheet: Int {
        layout.sections.prefix(selectedIndex).reduce(2) { $0 + ($1.detailBodyID == nil ? 1 : 2) }
    }

    private func selectSection(_ id: String) {
        selectedID = id
        targetSheet = sectionSheet
    }

    private var sectionControls: some View {
        let current = section.wrappedValue
        let available = Layout.Section.ids.first { id in !layout.sections.contains { $0.id == id } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sections", systemImage: "square.split.diagonal.2x2").font(.headline)
                Spacer()
                Button("Add section", systemImage: "plus") {
                    guard let available else { return }
                    let axis = ShopDrawingSettings.SectionAxis.allCases.first { candidate in
                        !layout.sections.contains { $0.axis == candidate }
                    } ?? current.axis
                    layout.additionalSections = (layout.additionalSections ?? []) + [.init(id: available, axis: axis)]
                    selectSection(available)
                }.labelStyle(.iconOnly).disabled(available == nil).help("Add a section and optional detail")
                Button("Remove section", systemImage: "minus") {
                    let remaining = layout.additionalSections?.filter { $0.id != current.id } ?? []
                    layout.additionalSections = remaining.isEmpty ? nil : remaining
                    selectSection(remaining.last?.id ?? "A")
                }.labelStyle(.iconOnly).disabled(current.id == "A").help("Remove this section and its detail")
            }
            Picker("Section", selection: Binding(get: { current.id }, set: { selectSection($0) })) {
                ForEach(layout.sections) { Text("Section \($0.label)   ·   \($0.axis.planeLabel)").tag($0.id) }
            }.labelsHidden()
            CasePicker("Cut plane", selection: section.axis, label: \.planeLabel).pickerStyle(.segmented).labelsHidden()
            HStack {
                Toggle("Fixed", isOn: Binding(get: { current.stationMM != nil }, set: { fixed in
                    var changed = current
                    if let cached, cached.0 == request.source {
                        let cut = cached.1.cuts[selectedIndex]
                        changed.fraction = max(0, min(1, cut.plane.resolvedFraction(origin: cached.1.origin, size: cached.1.size)))
                        changed.stationMM = fixed ? cut.position : nil
                    } else { changed.stationMM = fixed ? 0 : nil }
                    section.wrappedValue = changed
                })).help("Keep the cut at a world coordinate when assembly bounds change")
                if let station = Binding(section.stationMM) {
                    TextField("Station", value: station, format: .number.precision(.fractionLength(0...6)))
                        .monospacedDigit().multilineTextAlignment(.trailing)
                    Text("mm")
                    Button("Zero") { section.stationMM.wrappedValue = 0 }
                } else {
                    Slider(value: section.fraction, in: 0...1) { Text("Position") }.labelsHidden()
                    TextField("Cut", value: section.fraction, format: .percent.precision(.fractionLength(0...4)))
                        .monospacedDigit().frame(width: 64).multilineTextAlignment(.trailing)
                    Button("Center") { section.fraction.wrappedValue = 0.5 }
                }
            }
            if let cached, cached.0 == request.source {
                let cut = cached.1.cuts[selectedIndex], unit = cached.1.unit
                let position = (cut.position / unit.multiplier).formatted(.number.precision(.fractionLength(0...5)))
                Text("\(current.axis.rawValue.uppercased()) = \(position) \(unit.rawValue)   ·   \(cut.cutBodyIDs.count) cut")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Offset section", isOn: Binding(get: { current.jog != nil }, set: { enabled in
                guard enabled else { section.jog.wrappedValue = nil; return }
                let anchor = cached?.1.origin ?? .zero, size = cached?.1.size ?? SIMD3(repeating: 1)
                let i = current.axis.index
                let first = current.stationMM ?? anchor[i] + (current.fraction - 0.5) * size[i]
                let next = anchor[i] + (first > anchor[i] ? -0.2 : 0.2) * size[i]
                section.jog.wrappedValue = .init(splitMM: anchor[current.axis == .y ? 0 : 1], stationMM: next)
                targetSheet = sectionSheet
            }))
            .disabled(current.breakRange != nil || current.revolved == true || current.alignment != nil)
            if let bend = Binding(section.jog) {
                let split = current.axis == .y ? "X" : "Y"
                TextField("Split \(split) (mm)", value: bend.splitMM, format: .number.precision(.fractionLength(0...6)))
                TextField("Second \(current.axis.rawValue.uppercased()) (mm)", value: bend.stationMM,
                          format: .number.precision(.fractionLength(0...6)))
                Text("Above the split coordinate, cut at the second station. Both fields use world coordinates.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            sectionViews(current)
            Picker("Detail \(current.detailID)", selection: section.detailBodyID) {
                Text("None").tag(CADID?.none)
                if let id = current.detailBodyID, !document.part.visibleBodies.contains(where: { $0.id == id }) {
                    Text("Unavailable component").tag(Optional(id))
                }
                ForEach(document.part.visibleBodies, id: \.id) { Text(document.bodyDisplayNames.label(for: $0.id)).tag(Optional($0.id)) }
            }
            .disabled(current.breakRange != nil || current.alignment != nil)
            HStack {
                Button("Section · \(sectionSheet)") { targetSheet = sectionSheet }
                if current.detailBodyID != nil { Button("Detail · \(sectionSheet + 1)") { targetSheet = sectionSheet + 1 } }
            }.controlSize(.small)
            Text("Enlarge a smaller component cut by \(current.label). The highlighted envelope follows that part.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionViews(_ current: Layout.Section) -> some View {
        let i = current.axis == .x ? 1 : 0
        let reserved = layout.sections.contains {
            $0.id != current.id && $0.revolved == true && ($0.axis == .z) == (current.axis == .z)
        }
        return VStack(alignment: .leading, spacing: 8) {
            if current.axis == .y || current.alignment != nil {
                Toggle("Aligned section", isOn: Binding(get: { current.alignment != nil }, set: { enabled in
                    section.alignment.wrappedValue = enabled ? .init(pivotXMM: cached?.1.origin.x ?? 0, angleDegrees: 45) : nil
                    targetSheet = sectionSheet
                }))
                .disabled(current.jog != nil || current.detailBodyID != nil || current.breakRange != nil || current.revolved == true)
                if let turn = Binding(section.alignment) {
                    TextField("Pivot X (mm)", value: turn.pivotXMM, format: .number.precision(.fractionLength(0...6)))
                    TextField("Angle (°)", value: turn.angleDegrees, format: .number.precision(.fractionLength(0...6)))
                    Text("Pivot about Z at the Y station. Turn from +X toward +Y by 1° to 135° or use a negative angle.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle("Revolve onto sheet 1", isOn: Binding(get: { current.revolved == true }, set: { enabled in
                section.revolved.wrappedValue = enabled ? true : nil
                targetSheet = 1
            }))
            .disabled(current.alignment != nil || current.jog != nil || (reserved && current.revolved != true))
            .help("Turn the cut through 90° onto the locator. One revolved section per top or right view.")
            Toggle("Break section", isOn: Binding(get: { current.breakRange != nil }, set: { enabled in
                guard enabled else { section.breakRange.wrappedValue = nil; return }
                let middle = cached?.1.origin[i] ?? 0
                let delta = (cached?.1.size[i] ?? 10) / 5
                section.breakRange.wrappedValue = .init(lowerMM: middle - delta, upperMM: middle + delta)
                targetSheet = sectionSheet
            }))
            .disabled(current.alignment != nil || current.jog != nil || current.detailBodyID != nil)
            .help("Clear the detail and offset to remove a long middle span.")
            if let gap = Binding(section.breakRange) {
                let axis = i == 0 ? "X" : "Y"
                TextField("From \(axis) (mm)", value: gap.lowerMM, format: .number.precision(.fractionLength(0...6)))
                TextField("To \(axis) (mm)", value: gap.upperMM, format: .number.precision(.fractionLength(0...6)))
                Text("Omit this world interval on the section sheet. Leave cut material on each side.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var auxiliarySheet: Int {
        2 + layout.sections.count + layout.sections.compactMap(\.detailBodyID).count
    }

    private var pickedPlane: Layout.Auxiliary? {
        guard document.picks.count == 1, let pick = document.picks.first, pick.kind == .face,
              let body = document.part.visibleBodies.first(where: { $0.version == pick.version }) else { return nil }
        return AssemblyDrawing.authoredPlane(.init(bodyID: body.id, face: pick.key), in: document.part)
    }

    private func setAuxiliary(_ value: Layout.Auxiliary?) {
        layout.auxiliary = value
        targetSheet = value == nil ? 1 : auxiliarySheet
    }

    @State private var fromPlane: Layout.Auxiliary?
    @State private var toPlane: Layout.Auxiliary?

    private var spacingControls: some View {
        let pairs = layout.faceDimensions ?? []
        let firstSheet = auxiliarySheet + (layout.auxiliary == nil ? 0 : 1)
        return VStack(alignment: .leading, spacing: 9) {
            Label("Face spacing", systemImage: "arrow.left.and.right").font(.headline)
            Text("Measure between parallel planes on two components. Each pair gets its own sheet.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !pairs.isEmpty {
                ForEach(Array(pairs.enumerated()), id: \.offset) { index, pair in
                    HStack {
                        Button("D\(index+1) · \(document.bodyDisplayNames.label(for: pair.first.bodyID)) → \(document.bodyDisplayNames.label(for: pair.second.bodyID))") {
                            targetSheet = firstSheet + index
                        }.lineLimit(1)
                        Spacer()
                        Button("Remove dimension", systemImage: "minus") {
                            var updated = pairs
                            updated.remove(at: index)
                            layout.faceDimensions = updated.isEmpty ? nil : updated
                            targetSheet = 1
                        }.labelStyle(.iconOnly)
                    }
                }
            }
            if pairs.count < 12 {
                DisclosureGroup("Add dimension") {
                    faceControls("From", selected: fromPlane) { fromPlane = $0 }
                    faceControls("To", selected: toPlane) { toPlane = $0 }
                    Button("Add dimension sheet") {
                        guard let fromPlane, let toPlane else { return }
                        layout.faceDimensions = pairs + [.init(first: fromPlane, second: toPlane)]
                        targetSheet = firstSheet + pairs.count
                    }.disabled(fromPlane == nil || toPlane == nil || fromPlane?.bodyID == toPlane?.bodyID)
                }
            }
        }
    }

    private func faceControls(_ label: String, selected: Layout.Auxiliary?, setPlane: @escaping (Layout.Auxiliary?) -> Void) -> some View {
        let bodies = document.part.visibleBodies.filter { $0.scene.mesh.hasPersistentPlanarFace }
        let body = bodies.first { $0.id == selected?.bodyID }
        return VStack(alignment: .leading, spacing: 9) {
            if let pickedPlane { Button("Use selected face") { setPlane(pickedPlane) } }
            Picker(label, selection: Binding(get: { selected?.bodyID }, set: { id in
                guard let id, let mesh = bodies.first(where: { $0.id == id })?.scene.mesh,
                      let first = mesh.persistentPlanarFaceOrdinals.min(), let key = mesh.faceReferences[first] else {
                    setPlane(nil); return
                }
                setPlane(.init(bodyID: id, face: key))
            })) {
                Text("None").tag(CADID?.none)
                if let selected, body == nil { Text("Unavailable component").tag(Optional(selected.bodyID)) }
                ForEach(bodies, id: \.id) { Text(document.bodyDisplayNames.label(for: $0.id)).tag(Optional($0.id)) }
            }
            if let body, let selected {
                let mesh = body.scene.mesh
                Picker("Planar face", selection: Binding(get: { selected.face }, set: { setPlane(.init(bodyID: body.id, face: $0)) })) {
                    if !mesh.hasPersistentPlanarFace(for: selected.face) { Text("Unavailable face").tag(selected.face) }
                    ForEach(mesh.persistentPlanarFaceOrdinals.sorted(), id: \.self) { ordinal in
                        if let key = mesh.faceReferences[ordinal] { Text("Face \(ordinal)").tag(key) }
                    }
                }
            }
        }
    }

    private var auxiliaryControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Auxiliary view", systemImage: "viewfinder").font(.headline)
            faceControls("Component", selected: layout.auxiliary, setPlane: setAuxiliary)
            if layout.auxiliary != nil {
                Button("Auxiliary · \(auxiliarySheet)") { targetSheet = auxiliarySheet }.controlSize(.small)
            }
            Text("Look squarely at a planar face to see its true shape. Pick a face in the model first or choose one here.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dimensionControls: some View {
        let offsets = dimension.isOverall ? $layout.offsets : section.offsets
        let offset = Binding<Double>(get: { offsets.wrappedValue[dimension.rawValue] ?? 0 },
                                    set: { offsets.wrappedValue[dimension.rawValue] = $0 == 0 ? nil : $0 })
        return VStack(alignment: .leading, spacing: 9) {
            Label("Dimension placement", systemImage: "ruler").font(.headline)
            Picker("Dimension", selection: $dimension) {
                Text("Front · width").tag(Layout.Dimension.width)
                Text("Front · height").tag(Layout.Dimension.height)
                Text("Right · depth").tag(Layout.Dimension.depth)
                Group {
                    Text("Section · horizontal position").tag(Layout.Dimension.positionX)
                    Text("Section · vertical position").tag(Layout.Dimension.positionY)
                    Text("Detail · width").tag(Layout.Dimension.detailWidth)
                    Text("Detail · height").tag(Layout.Dimension.detailHeight)
                }.disabled(section.wrappedValue.detailBodyID == nil)
            }.labelsHidden()
            .onChange(of: section.wrappedValue.detailBodyID) { _, id in
                if id == nil { dimension = .width }
            }
            HStack {
                Slider(value: offset, in: -6...6, step: 0.5)
                Text("\(offset.wrappedValue, specifier: "%.1f") mm").monospacedDigit().frame(width: 64)
                Button("Auto") { offset.wrappedValue = 0 }
            }
            Text("Paper offset from the automatic position.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var titleControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Title block", systemImage: "rectangle.bottomthird.inset.filled").font(.headline)
            HStack {
                Button("Save template…") { saveTemplate() }
                Button("Load template…") { loadTemplate() }
            }.controlSize(.small)
            Text("Reuse the team names, projection, visibility and dimension offsets on another assembly.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Model title", text: $layout.title).help("Drawing title. Leave blank to use the model name.")
            TextField("Organization", text: $layout.organization).help("Organization")
            TextField("Drawing number", text: $layout.number).help("Drawing number")
            HStack {
                TextField("Drawn by", text: $layout.drawnBy).help("Drawn by")
                TextField("Checked by", text: $layout.checkedBy).help("Checked by")
            }
            Divider()
            Label("Revision clouds", systemImage: "cloud").font(.headline)
            HStack {
                Button(layout.cloudBaseline == nil ? "Set baseline" : "Reset baseline") {
                    layout.cloudBaseline = AssemblyDrawing.snapshot(document.part)
                    targetSheet = 1
                }
                if layout.cloudBaseline != nil {
                    Button("Clear") { layout.cloudBaseline = nil; targetSheet = 1 }
                }
            }
            if let baseline = layout.cloudBaseline, let cached, cached.0 == request.source {
                let delta = cached.1.changes(from: baseline)
                Text("Since model \(baseline.revision) · \(delta.changed.count) changed or new · \(delta.removed.count) hidden or removed")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Mark changes to visible component bounds, volume or sampled edges on sheet 1. Save Layout to retain this comparison.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Label("Revision history", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Button("Add revision", systemImage: "plus") {
                    var row = Layout.Revision()
                    row.date = Date.now.formatted(.iso8601.year().month().day())
                    row.author = layout.drawnBy
                    layout.revisions.append(row)
                }.labelStyle(.iconOnly).disabled(layout.revisions.count >= 100)
            }
            ForEach(Array(layout.revisions.indices.reversed()), id: \.self) { index in
                if let row = $layout.revisions.safeItem(index) {
                    VStack(spacing: 5) {
                        HStack {
                            TextField("Rev", text: row.code).frame(width: 55)
                            TextField("Date", text: row.date)
                            Button("Remove", systemImage: "minus.circle") {
                                if layout.revisions.indices.contains(index) { layout.revisions.remove(at: index) }
                            }.labelStyle(.iconOnly)
                        }
                        TextField("Author", text: row.author)
                        TextField("Change description", text: row.change, axis: .vertical)
                            .lineLimit(1...4)
                    }
                }
            }
        }
    }

    private func saveTemplate() {
        guard let url = MacCadSavePanel.choose(name: "Assembly Template.json", types: [.json]) else { return }
        do {
            let style = AssemblyDrawing.Template(layout)
            _ = try style.applied(to: Layout())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(style).write(to: url, options: .atomic)
            feedback = "Drawing template saved."
        } catch { feedback = error.localizedDescription }
    }

    private func loadTemplate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 16_384 else {
                feedback = "Choose an assembly drawing template under 16 KB."
                return
            }
            let style = try JSONDecoder().decode(AssemblyDrawing.Template.self, from: Data(contentsOf: url))
            layout = try style.applied(to: layout)
            targetSheet = 1
        } catch { feedback = error.localizedDescription }
    }

    private func generate(_ key: Request) async {
        guard key != preview?.0 else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            guard key == request else { return }
            let drawing: AssemblyDrawing
            if let cached, cached.0 == key.source {
                drawing = cached.1
            } else {
                drawing = try await AssemblyDrawing.prepare(for: document.part, geometry: document.geometry,
                                                             settings: key.layout, reusing: cached?.1)
                try Task.checkCancellation()
                guard key == request else { return }
                cached = (key.source, drawing)
            }
            let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(key.layout, title: key.title, preview: true) }
            try Task.checkCancellation()
            guard key == request, let page = PDFDocument(data: pdf.data), page.pageCount > 0 else {
                throw ShopDrawingError.message("Unable to open the drawing sheets.")
            }
            failure = nil
            preview = (key, page, pdf)
        } catch is CancellationError {
            return
        } catch {
            if key == request { failure = (key, error.localizedDescription) }
        }
    }

    private func exportPDF() {
        guard ready, let snapshot = preview else { return }
        let window = NSApp.keyWindow
        guard let url = MacCadSavePanel.choose(name: snapshot.0.title + " Assembly.pdf", types: [.pdf]) else { return }
        guard window?.isVisible != false, ready, snapshot.0 == request else {
            feedback = "The drawing changed. Export the refreshed sheets."
            return
        }
        let guardTicket = ShopDrawingExportTicket()
        ticket = guardTicket
        exportingWindow = window.map(ObjectIdentifier.init)
        let data = snapshot.2.data
        Task {
            defer { ticket = nil; exportingWindow = nil }
            do {
                try await STEPDestination.write(to: url, beforeReplacement: { try guardTicket.validate() }) { staged in
                    try data.write(to: staged)
                }
                feedback = "Exported \(url.lastPathComponent)"
            } catch is ShopDrawingExportTicket.Interruption {
                feedback = "Export stopped because the drawing changed."
            } catch { feedback = error.localizedDescription }
        }
    }
}
