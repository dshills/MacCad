import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import simd

struct DesignComparison: Sendable {
    struct Summary: Encodable, Sendable { let revision: UInt64; let bodyCount, featureCount: Int; let volumeMM3: Double }
    struct Change: Encodable, Identifiable, Sendable {
        let id: CADID; let name, kind: String; let reasons: [String]
        let volumeChangeMM3: Double; let translationMM: SIMD3<Double>?
    }
    struct Report: Encodable, Sendable {
        let snapshot, current: Summary; let changes: [Change]; let sections, diagnostics: [String]
    }
    let report: Report; let frames: [ViewportPNG.Snapshot]

    @MainActor static func compare(_ package: PartPackage, with part: PartEvaluation, using geometry: GeometryService,
                                   includeImages: Bool) async throws -> Self {
        guard package.manifest.documentId == part.package.manifest.documentId else {
            throw SketchError.invalid("Choose a snapshot of this design.")
        }
        let previous = try await PartHistory(evaluator: PartEvaluator(geometry: geometry)).prepareOpen(package)
        try Task.checkCancellation()
        return try await build(previous, part, includeImages)
    }

    // Rebuilding creates new mesh handles even for identical features. Compare
    // the assembled points so joint edits count even when volume is unchanged.
    private enum Difference { case unchanged, translated(SIMD3<Double>), geometry }

    private static func difference(_ a: EvaluatedBody, _ b: EvaluatedBody) throws -> Difference {
        let x = a.scene.mesh, y = b.scene.mesh
        if x.id == y.id { return .unchanged }
        let p = a.scene.properties, q = b.scene.properties
        guard p.solidCount == q.solidCount, abs(p.volume - q.volume) <= max(1e-9, abs(p.volume) * 1e-10),
              x.vertices.count == y.vertices.count, x.indices == y.indices else { return .geometry }
        let offset = q.minimum - p.minimum
        for i in x.vertices.indices {
            if i.isMultiple(of: 2048) { try Task.checkCancellation() }
            let from = x.worldPoint(x.vertices[i].position)
            let to = y.worldPoint(y.vertices[i].position)
            if simd_distance_squared(from + offset, to) > 1e-14 { return .geometry }
        }
        return simd_length_squared(offset) > 1e-14 ? .translated(offset) : .unchanged
    }

    static func sections(_ a: PartManifest, _ b: PartManifest) -> [String] {
        var sections = [String]()
        if a.features != b.features { sections.append("Features") }
        if a.parameters != b.parameters || a.parameterIDsByName != b.parameterIDsByName ||
            a.parameterIDsByName.keys.contains(where: { a.isParameterLocked($0) != b.isParameterLocked($0) }) { sections.append("Parameters") }
        if a.assemblyJoints != b.assemblyJoints || a.screwDrives != b.screwDrives || a.components != b.components ||
            a.motorDrive != b.motorDrive { sections.append("Assembly") }
        if a.manufacturingDefinitions != b.manufacturingDefinitions { sections.append("3D PMI") }
        if a.workshop != b.workshop { sections.append("Workshop brief") }
        if a.designRequirements != b.designRequirements { sections.append("Design checks") }
        if a.shopDrawings != b.shopDrawings || a.assemblyDrawing != b.assemblyDrawing { sections.append("Drawings") }
        if a.savedCameraViews != b.savedCameraViews || a.explodedView != b.explodedView { sections.append("Views") }
        if a.scanStudy != b.scanStudy { sections.append("Scan Studio") }
        if a.photoReferences != b.photoReferences || a.photoMeasurements != b.photoMeasurements { sections.append("Reference photos") }
        if a.configurations != b.configurations || a.configurationRules != b.configurationRules { sections.append("Configurations") }
        if a.displayLengthUnit != b.displayLengthUnit { sections.append("Units") }
        if a.sketchVisibility != b.sketchVisibility { sections.append("Sketch visibility") }
        if a.bodies != b.bodies { sections.append("Body settings") }
        return sections
    }

    static func build(_ before: PartEvaluation, _ after: PartEvaluation, _ images: Bool, startingAt start: Camera = Camera()) async throws -> Self {
        let a = before.package.manifest, b = after.package.manifest
        let left = before.assembledBodies, right = after.assembledBodies
        let old = Dictionary(uniqueKeysWithValues: left.map { ($0.id, $0) })
        let new = Dictionary(uniqueKeysWithValues: right.map { ($0.id, $0) })
        let original = Dictionary(uniqueKeysWithValues: a.bodies.map { ($0.id, $0) })
        let current = Dictionary(uniqueKeysWithValues: b.bodies.map { ($0.id, $0) })
        var changes: [Change] = []
        for id in right.map(\.id) + left.map(\.id).filter({ new[$0] == nil }) {
            try Task.checkCancellation()
            var reasons = [String]()
            let kind: String
            var translation: SIMD3<Double>?
            if let l = old[id], let r = new[id] {
                switch try difference(l, r) {
                case .unchanged: break
                case .translated(let offset): translation = offset; reasons.append("Moved")
                case .geometry: reasons.append("Shape or orientation")
                }
                if original[id]?.appearance != current[id]?.appearance || original[id]?.faceFinishes != current[id]?.faceFinishes || l.rgba != r.rgba { reasons.append("Finish") }
                if original[id]?.name != current[id]?.name { reasons.append("Name") }
                if original[id]?.visible != current[id]?.visible { reasons.append("Visibility") }
                if original[id]?.densityKgM3 != current[id]?.densityKgM3 { reasons.append("Density") }
                guard !reasons.isEmpty else { continue }
                kind = "changed"
            } else { kind = old[id] == nil ? "added" : "removed" }
            let delta = (new[id]?.scene.properties.volume ?? 0) - (old[id]?.scene.properties.volume ?? 0)
            changes.append(.init(id: id, name: current[id]?.name ?? original[id]?.name ?? "Body",
                                 kind: kind, reasons: reasons, volumeChangeMM3: delta, translationMM: translation))
        }
        let sections = Self.sections(a, b)
        func summary(_ m: PartManifest, _ bodies: [EvaluatedBody]) -> Summary {
            .init(revision: m.revision, bodyCount: bodies.count, featureCount: m.features.count,
                  volumeMM3: bodies.reduce(0) { $0 + $1.scene.properties.volume })
        }
        func issues(_ part: PartEvaluation, _ label: String) -> [String] {
            let assembly = part.assembly
            let messages = [part.featureRebuildIssue].compactMap { $0 } + Array(assembly.diagnostics.values)
                + Array(assembly.screwDriveDiagnostics.values) + Array(assembly.fittedDiagnostics.values)
            return messages.sorted().map { "\(label) — \($0)" }
        }
        let report = Report(snapshot: summary(a, left), current: summary(b, right), changes: changes, sections: sections,
                            diagnostics: issues(before, "Snapshot") + issues(after, "Current"))
        let first = before.visibleAssembledBodies, last = after.visibleAssembledBodies
        guard images, !first.isEmpty, !last.isEmpty,
              let camera = start.framedForHD(first + last, offsets: [:], section: nil, fill: 0.86) else {
            return Self(report: report, frames: [])
        }
        return Self(report: report, frames: [
            ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(first, original), camera: camera),
            ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(last, current), camera: camera)
        ])
    }

    @MainActor func pngs() async throws -> [Data] {
        try await images().map { image in
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw ViewportPNG.Failure.encode
            }
            return data
        }
    }

    @MainActor func images() async throws -> [CGImage] {
        var result = [CGImage]()
        for frame in frames { result.append(try await ViewportPNG.image(frame, resolution: .viewport)) }
        return result
    }
}

extension SceneDocument {
    var canReviewDesign: Bool { canDuplicate && !editing && !saving }
}

/// A formula can only cross branches if its driver and every referenced
/// symbol keep the same identity. Never bind a retired name to a new driver.
struct BranchDimension: Identifiable {
    let id: CADID
    let name: String
    let current, saved: ParameterFormula

    var step: MCPServer.Object {
        let formula = ["text":saved.text, "lengthUnit":saved.lengthUnit.rawValue]
        let fields: MCPServer.Object = ["action":"set", "parameterID":id.description, "formula":formula]
        return ["command":"maccad_edit_parameter", "arguments":fields]
    }

    static func changes(from snapshot: PartManifest, into live: PartManifest) -> [Self] {
        guard snapshot.documentId == live.documentId else { return [] }
        let parameters = Dictionary(uniqueKeysWithValues: (live.parameters ?? []).map { ($0.name, $0) })
        return (snapshot.parameters ?? []).compactMap { saved in
            guard let id = snapshot.parameterIdentity(named:saved.name),
                  let name = live.parameterName(for:id), let now = parameters[name],
                  now.kind == saved.kind, !live.isParameterLocked(name), live.dimensionLink(for:id) == nil,
                  now.formula.text != saved.formula.text || now.formula.lengthUnit != saved.formula.lengthUnit,
                  let refs = try? saved.formula.references(), refs.allSatisfy({ symbol in
                      guard let source = snapshot.parameterIdentity(named:symbol),
                            live.parameterIdentity(named:symbol) == source else { return false }
                      if let map = saved.formula.parameterBindings { return map[symbol] == source }
                      return true
                  }) else { return nil }
            return Self(id:id, name:name, current:now.formula, saved:saved.formula)
        }
    }
}

extension MacCadMCP {
    func designHistory(_ command: String, _ args: Arguments, in window: DocumentWindow) async throws -> MCPServer.ToolResult {
        let store = application.designHistory
        let doc = window.sceneDocument, part = doc.part
        let id = part.package.manifest.documentId, revision = part.package.manifest.revision
        func entry(_ v: DesignHistoryStore.Entry) -> Object {
            var row: Object = ["snapshotID": v.id.description, "name": v.name, "revision": v.revision,
                               "created": v.date.ISO8601Format(), "hasReplay": v.hasReplay]
            row["parentID"] = v.parent?.description; row["rationale"] = v.rationale
            return row
        }
        if command == "maccad_list_snapshots" {
            let entries = try await store.list(id)
            let requested: [CADID]? = try args.optional("snapshotIDs")
            let selected = entries.filter { requested?.contains($0.id) ?? true }
            if let requested, requested.isEmpty || selected.count != requested.count {
                throw MCPFailure("Choose distinct snapshot IDs in the current design.")
            }
            var rows = selected.map(entry)
            var response: Object = ["documentID": id.description, "revision": revision]
            if try args.optional("regression") == true {
                try check()
                let checks = try Self.requirements(.init(values: ["requirements": "saved"]), in: part.package.manifest)
                response["requirements"] = checks.names
                response["current"] = try await Self.regression(checks, on: part, geometry: doc.geometry)
                for (index, saved) in selected.enumerated() {
                    try Task.checkCancellation()
                    try check()
                    do {
                        let model = try await store.load(saved.id, in: id)
                        let previous = try await PartHistory(evaluator: PartEvaluator(geometry: doc.geometry)).prepareOpen(model)
                        rows[index]["regression"] = try await Self.regression(checks, on: previous, geometry: doc.geometry)
                    } catch is CancellationError { throw CancellationError() }
                    catch { rows[index]["regression"] = ["passed": false, "error": error.localizedDescription] as Object }
                }
                try check()
            }
            response["snapshots"] = rows
            return .init(value: response, pngs: [])
        }
        func check() throws {
            try requireRevision(args, in: doc)
            guard doc.canReviewDesign, doc.part.evaluationID == part.evaluationID,
                  application.mcpWindows.contains(where: { $0 === window }), window.window?.attachedSheet == nil else {
                throw MCPFailure("Finish editing and read the current design again.")
            }
        }
        if command == "maccad_capture_snapshot" {
            let package: PartPackage
            var replay: Data?
            let recording = try args.optional("saveReplay") ?? false
            if let plan: UUID = try args.optional("planId") {
                let requested: UInt64 = try args.required("revision")
                guard requested == revision else { throw MCPFailure("Read the current revision before branching.") }
                let candidate = try inspectedPlan(plan, in:doc)
                try candidate.validate()
                package = candidate.part.package
                if recording {
                    guard let parent: CADID = try args.optional("parentID"), let steps = doc.modelingPlan?.originalSteps,
                          doc.modelingPlan?.commands.contains(.mergeSnapshot) == false else {
                        throw MCPFailure("Record a regular MCP plan with the starting snapshot as parent.")
                    }
                    let start = try await store.load(parent, in: id)
                    try candidate.validate()
                    guard start.manifest == part.package.manifest && start.geometry == part.package.geometry else {
                        throw MCPFailure("The parent is not this plan’s starting revision. Capture a new baseline.")
                    }
                    replay = steps
                }
            } else {
                guard !recording else { throw MCPFailure("Provide a ready planId to record the session.") }
                try check()
                package = part.package
            }
            let saved = try await store.capture(package, name: args.required("name"),
                                                parent: args.optional("parentID"), rationale: args.optional("rationale"), replay: replay)
            return .init(value: entry(saved), pngs: [])
        }
        try check()
        let snapshot: CADID = try args.required("snapshotID")
        if command == "maccad_delete_snapshot" {
            guard try args.required("confirm") == true else { throw MCPFailure("Confirm deletion of the snapshot.") }
            try await store.remove(snapshot, in: id)
            return .init(value: ["deleted": snapshot.description, "revision": revision], pngs: [])
        }
        let package = try await store.load(snapshot, in: id)
        try check()
        if command == "maccad_restore_snapshot_copy" {
            let copy = try application.mcpNewWindow()
            await copy.sceneDocument.openCopy(package).value
            if let error = copy.sceneDocument.error {
                copy.window?.close()
                throw MCPFailure(error)
            }
            return .init(value: summary(copy), pngs: [])
        }
        let review = try await DesignComparison.compare(package, with: part, using: doc.geometry,
                                                         includeImages: args.optional("includeImages") ?? false)
        let pngs = try await review.pngs()
        try check()
        let changes: [Object] = BranchDimension.changes(from:package.manifest, into:part.package.manifest).map {
            ["name":$0.name, "current":$0.current.text, "snapshot":$0.saved.text, "step":$0.step]
        }
        var response: Object = ["snapshotID": snapshot.description, "revision": revision, "parameterChanges": changes,
                                "comparison": try json(review.report), "imageFrames": pngs.isEmpty ? [] : ["snapshot", "current"]]
        if try args.optional("includeReplay") == true {
            let data = try await store.replay(snapshot, in: id)
            let entries = try await store.list(id)
            try check()
            guard let parent = entries.first(where: { $0.id == snapshot })?.parent, entries.contains(where: { $0.id == parent })
            else { throw MCPFailure("Restore the missing parent snapshot before replaying this plan.") }
            response["replay"] = ["parentID": parent.description, "steps": try JSONSerialization.jsonObject(with: data)] as Object
        }
        return .init(value: response, pngs: pngs)
    }
}

struct MatchedImages: View {
    let images: [CGImage]
    let wipe: Bool
    @Binding var split: Double
    let sliderLabel: String

    var body: some View {
        if images.count == 2 && !wipe {
            HStack(spacing: 8) {
                ForEach(0..<2) { index in
                    Image(decorative: images[index], scale: 1).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        } else if images.count == 2 {
            GeometryReader { proxy in
                let x = proxy.size.width * split
                ZStack(alignment: .leading) {
                    Image(decorative: images[1], scale: 1).resizable()
                    Image(decorative: images[0], scale: 1).resizable()
                        .mask(alignment: .leading) { Rectangle().frame(width: x) }
                    Rectangle().fill(.white).frame(width: 1).offset(x: x)
                    Image(systemName: "arrow.left.and.right").font(.caption.bold())
                        .foregroundStyle(.black).frame(width: 26, height: 26).background(.white, in: Circle())
                        .shadow(radius: 3).offset(x: x - 13)
                }.clipShape(RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                        split = min(1, max(0, $0.location.x / max(1, proxy.size.width)))
                    })
            }.aspectRatio(16.0 / 9, contentMode: .fit).layoutPriority(1)
            Slider(value: $split, in: 0...1) { Text(sliderLabel) }
                .labelsHidden().controlSize(.small)
        }
    }
}

struct DesignHistorySheet: View {
    typealias Entry = DesignHistoryStore.Entry
    @ObservedObject var document: SceneDocument
    let store: DesignHistoryStore; let close: (PartPackage?) -> Void
    @State private var changes: Bool
    init(document: SceneDocument, store: DesignHistoryStore, changes: Bool = false, close: @escaping (PartPackage?) -> Void) {
        self.document = document; self.store = store; self.close = close
        _changes = State(initialValue: changes)
    }
    @State private var entries = [Entry](); @State private var selection: CADID?
    @State private var title = ""; @State private var note = ""; @State private var branch = false
    @State private var dimensions: [BranchDimension] = []; @State private var picked = Set<CADID>()
    @State private var evaluated: UUID?; @State private var busy = false; @State private var deleting = false
    @State private var error: String?; @State private var report: DesignComparison.Report?
    @State private var images = [CGImage](); @State private var split = 0.5; @State private var wipe = false
    @State private var loading = false; @State private var verdict: String?; @State private var passed = false

    private struct ReviewKey: Equatable { let snapshot: CADID?; let evaluation: UUID; let revision: UInt64 }

    private var selected: Entry? { entries.first { $0.id == selection } }
    private var documentID: CADID { document.part.package.manifest.documentId }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Design History").font(.title2.bold())
                    Text(changes ? "Session changes include unsaved edits." : "Snapshots on this Mac include unsaved edits.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("History", selection: $changes) {
                    Text("Snapshots").tag(false)
                    Text("Changes").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 186).disabled(busy)
                Button("Done") { close(nil) }.keyboardShortcut(.cancelAction).disabled(busy)
            }.padding(16)
            Divider()
            if changes {
                RevisionTimeline(document: document, store: store, entries: entries, busy: $busy,
                                 close: close, saved: { id in await refresh(select: id); changes = false })
            } else {
                snapshots
            }
        }
        .frame(minWidth: 680, minHeight: 480).background(Color(nsColor: .windowBackgroundColor))
        .task(id: documentID) { await refresh() }
        .task(id: ReviewKey(snapshot: changes ? nil : selection, evaluation: document.part.evaluationID,
                            revision: document.part.package.manifest.revision)) { if !changes { await compare() } }
    }

    @ViewBuilder private var snapshots: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 235)
            Divider()
            VStack(spacing: 12) {
                if let selected {
                    comparison(selected)
                } else {
                    ContentUnavailableView("Capture a design", systemImage: "square.stack.3d.up",
                        description: Text("Name this version before your next edit. Return to compare it or open an independent copy."))
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout).textSelection(.enabled)
                }
            }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        Divider()
        HStack {
            if let selected {
                Button("Delete…", systemImage: "trash") { deleting = true }
                    .confirmationDialog("Permanently delete “\(selected.name)”?", isPresented: $deleting, titleVisibility: .visible) {
                        Button("Delete Snapshot", role: .destructive) { remove(selected) }
                    }
            }
            Spacer()
            Text("Opens a new untitled design.").foregroundStyle(.secondary).font(.callout)
            Button("Restore as Copy", systemImage: "square.on.square") {
                if let selected { restore(selected) }
            }.buttonStyle(.borderedProminent).disabled(selected == nil || !document.canReviewDesign)
        }.padding(14).disabled(busy)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Snapshot name", text: $title).textFieldStyle(.roundedBorder).onSubmit(capture)
                TextField("Design decision", text: $note).textFieldStyle(.roundedBorder)
                Toggle("Branch from selection", isOn: $branch).disabled(selected == nil)
                Button(action: capture) {
                    Label(branch && selected != nil ? "Save Branch" : "Save Snapshot", systemImage: "plus").frame(maxWidth: .infinity)
                }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !document.canReviewDesign)
            }.padding(.horizontal, 12)
            Divider()
            List(entries, selection: $selection) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.headline).lineLimit(1).help(item.name)
                    Text("Rev \(item.revision)  ·  \(item.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 5).tag(item.id)
            }.listStyle(.sidebar)
        }.padding(.top, 16).background(.quaternary.opacity(0.35)).disabled(busy)
    }

    @ViewBuilder private func comparison(_ item: Entry) -> some View {
        HStack {
            Label(item.name, systemImage: "clock").lineLimit(1)
            Spacer()
            if images.count == 2 {
                Picker("Comparison", selection: $wipe) {
                    Text("Side by Side").tag(false)
                    Text("Split").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 154)
            }
            Spacer()
            Text("Current · Rev \(document.part.package.manifest.revision)")
        }.font(.headline)
        if let report {
            if images.count == 2 {
                MatchedImages(images: images, wipe: wipe, split: $split, sliderLabel: "Snapshot on the left, current on the right")
            } else if !loading {
                Text("A visual comparison needs visible solids in both designs.").foregroundStyle(.secondary)
            }
            if let parent = item.parent {
                HStack {
                    Label("From " + (entries.first { $0.id == parent }?.name ?? "removed snapshot"), systemImage: "arrow.triangle.branch")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Preview Branch Merge") { merge(item.id) }
                        .disabled(busy || loading || !entries.contains { $0.id == parent })
                        .help("Rebuild the combined feature history and check it against current requirements.")
                }
            }
            if let verdict {
                Label(verdict, systemImage: passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(passed ? Color.green : Color.orange)
                    .lineLimit(2).help(verdict)
            }
            if let note = item.rationale { Text(note).font(.callout).lineLimit(2).help(note) }
            if !dimensions.isEmpty {
                HStack {
                    Menu("Recover dimensions · \(picked.count)") {
                        ForEach(dimensions) { row in
                            Button {
                                if !picked.insert(row.id).inserted { picked.remove(row.id) }
                            } label: {
                                Label("\(row.name)  \(row.current.text) → \(row.saved.text)",systemImage:picked.contains(row.id) ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    }
                    Button("Preview Merge") { merge() }.disabled(picked.isEmpty || picked.count > MacCadModelingPlan.maximumModeledEdits || busy)
                }
            }
            Self.details(report)
        }
        if loading { ProgressView("Comparing designs…").controlSize(.small) }
        if report == nil { Spacer() }
    }

    static func details(_ report: DesignComparison.Report) -> some View {
        let difference = report.current.volumeMM3 - report.snapshot.volumeMM3
        let delta = abs(difference) < 0.0005 ? 0.0 : difference
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bodies  \(report.snapshot.bodyCount) → \(report.current.bodyCount)")
                Spacer()
                Text("Body changes  \(report.changes.count)").foregroundStyle(.secondary)
                Spacer()
                Text("Volume Δ  \(delta.formatted(.number.precision(.fractionLength(0...3)))) mm³")
                    .help("Total change across all active solids, including hidden bodies")
            }.font(.callout.weight(.medium)).monospacedDigit()
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(report.diagnostics.enumerated()), id: \.offset) { _, reason in
                        Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if !report.sections.isEmpty {
                        Text(report.sections.joined(separator: " · ")).foregroundStyle(.secondary)
                    }
                    if report.changes.isEmpty { Text("No body changes detected.").foregroundStyle(.secondary) }
                    ForEach(report.changes) { change in
                        HStack {
                            Image(systemName: change.kind == "added" ? "plus.circle" : change.kind == "removed" ? "minus.circle" : "cube")
                                .foregroundStyle(.tint)
                            Text(change.name).lineLimit(1)
                            Spacer()
                            Text(change.reasons.isEmpty ? change.kind.capitalized : change.reasons.joined(separator: ", "))
                                .foregroundStyle(.secondary)
                            if let delta = change.translationMM {
                                Text("\(simd_length(delta), format: .number.precision(.fractionLength(0...3))) mm")
                                    .monospacedDigit().foregroundStyle(.tint)
                            } else if abs(change.volumeChangeMM3) >= 0.0005 {
                                Text("\(change.volumeChangeMM3, format: .number.precision(.fractionLength(0...3)).sign(strategy: .always())) mm³")
                                    .monospacedDigit()
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 52)
        }
    }

    private func refresh(select id: CADID? = nil) async {
        do {
            let rows = try await store.list(documentID)
            try Task.checkCancellation()
            entries = rows; selection = id ?? rows.first?.id
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func merge(_ branchID: CADID? = nil) {
        guard evaluated == document.part.evaluationID, let app = NSApp.delegate as? Application else { return }
        do {
            let steps: [MacCadMCP.Object] = branchID.map { [["command": "maccad_merge_snapshot", "arguments": ["snapshotID": $0.description]]] }
                ?? dimensions.filter { picked.contains($0.id) }.map(\.step)
            let plan = try MacCadModelingPlan(label: branchID == nil ? "Merge dimensions" : "Merge design branch", objects: steps)
            try MacCadMCP(application: app).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
            close(nil)
        } catch { self.error = error.localizedDescription }
    }

    private func compare() async {
        dimensions = []; verdict = nil; picked = []; evaluated = nil
        report = nil; images = []; split = 0.5; error = nil
        guard let selection else { loading = false; return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let part = document.part
            let package = try await store.load(selection, in: documentID)
            try Task.checkCancellation()
            let snapshot = try await PartHistory(evaluator: PartEvaluator(geometry: document.geometry)).prepareOpen(package)
            let review = try await DesignComparison.build(snapshot, part, true)
            try Task.checkCancellation()
            report = review.report
            dimensions = BranchDimension.changes(from: package.manifest, into: part.package.manifest)
            evaluated = part.evaluationID
            let pair = try await review.images()
            try Task.checkCancellation()
            images = pair
            if part.package.manifest.designRequirements != nil {
                let checks = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: part.package.manifest)
                let outcome = try await MacCadMCP.regression(checks, on: snapshot, geometry: document.geometry)
                try Task.checkCancellation()
                passed = outcome["passed"] as? Bool == true
                let failed = (outcome["failed"] as? [String] ?? []) + snapshot.rebuildIssues
                verdict = passed ? "Snapshot passes all current requirements" : "Review snapshot · " + failed.joined(separator: ", ")
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func runBusy(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }

    private func capture() {
        guard !busy, document.canReviewDesign, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let package = document.part.package, name = title
        runBusy {
            let saved = try await store.capture(package, name: name, parent: branch ? selection : nil, rationale: note)
            title = ""; note = ""; branch = false
            await refresh(select: saved.id)
        }
    }

    private func remove(_ item: Entry) { runBusy { try await store.remove(item.id, in: documentID); await refresh() } }
    private func restore(_ item: Entry) { runBusy { close(try await store.load(item.id, in: documentID)) } }
}

extension MacCadMCP {
    struct InspectionSource {
        let part: PartEvaluation
        let details: Object
        let validate: @MainActor () throws -> Void

        var inspectionLabel: String? {
            let labels = ["configurationName", "variationLabel"].compactMap { details[$0] as? String }
            return labels.isEmpty ? nil : labels.joined(separator: "   /   ")
        }
    }

    func inspectedPlan(_ id: UUID, in doc: SceneDocument) throws -> InspectionSource {
        let live = doc.part.evaluationID
        let revision = doc.part.package.manifest.revision
        guard let plan = doc.modelingPlan, plan.phase == .ready, plan.id == id, plan.revision == revision,
              !doc.saving, let candidate = doc.confirmation?.result else {
            throw MCPFailure("The matching plan must be ready for inspection.")
        }
        let expected = candidate.evaluationID
        return InspectionSource(part: candidate, details: ["revision": revision, "planId": id.uuidString.lowercased()]) {
            try Task.checkCancellation()
            guard doc.part.evaluationID == live, doc.part.package.manifest.revision == revision,
                  doc.modelingPlan?.id == id, doc.modelingPlan?.phase == .ready,
                  !doc.saving, doc.confirmation?.result.evaluationID == expected else {
                throw MCPFailure("The plan changed during inspection. Check plan_status again.")
            }
        }
    }

    func inspectionSource(_ args: Arguments, in doc: SceneDocument) async throws -> InspectionSource {
        let plan: UUID? = try args.optional("planId")
        let study: UUID? = try args.optional("studyID")
        let index: Int? = try args.optional("index")
        let corner: Int? = try args.optional("cornerIndex")
        let revision: UInt64 = try args.required("revision")
        let live = doc.part.evaluationID
        guard doc.part.package.manifest.revision == revision else { throw MCPFailure("Read the latest document revision.") }
        guard (study == nil) == (index == nil), study == nil || plan == nil, corner == nil || study != nil else {
            throw MCPFailure("Choose a planId or a studyID with a row index.")
        }
        if let plan { return try inspectedPlan(plan, in: doc) }
        try requireRevision(args, in: doc)
        var part = doc.part
        var details: Object = ["revision": revision]
        if let study, let index {
            guard let job = doc.designStudy, job.id == study else { throw MCPFailure("Unknown study.") }
            part = try await job.inspectedPart(index, corner: corner, in: doc)
            details["studyID"] = study.uuidString; details["index"] = index; details["cornerIndex"] = corner
        }
        let source = InspectionSource(part: part, details: details) {
            try Task.checkCancellation()
            guard doc.part.evaluationID == live, doc.part.package.manifest.revision == revision,
                  !doc.editing, !doc.saving,
                  study == nil || study == doc.designStudy?.id else {
                throw MCPFailure("The model or study changed during inspection. Refresh and retry.")
            }
        }
        try source.validate()
        return source
    }

    static func unexpected(_ review: DesignComparison, allowed: [CADID], before: PartEvaluation,
                            after: PartEvaluation) throws -> [DesignComparison.Change] {
        let permitted = Set(allowed)
        let known = Set(before.active.keys).union(after.active.keys)
        guard permitted.count == allowed.count, permitted.isSubset(of: known) else {
            throw MCPFailure("Use distinct body IDs from the live or proposed design.")
        }
        return review.report.changes.filter { !permitted.contains($0.id) }
    }

    /// Compare a repair to the same saved size. A measured study row
    /// already contains the trial geometry. Reapplying the original
    /// configuration there would silently erase the trial.
    func comparisonPair(_ args: Arguments, in doc: SceneDocument) async throws -> (PartEvaluation, InspectionSource) {
        let source = try await inspectionSource(args, in: doc)
        let before = doc.part
        let study = args.values["studyID"] == nil ? nil : doc.designStudy?.configuration
        let inferred = study?.id ?? (args.values["planId"] == nil ? nil : doc.modelingPlan?.repairConfigurationID)
        let requested: CADID? = try args.optional("configurationID")
        if let inferred, let requested, requested != inferred {
            throw MCPFailure("Compare this repair with its original configuration.")
        }
        guard let id = inferred ?? requested else { return (before, source) }
        guard let size = source.part.package.manifest.configurations.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose a configuration present before and after the edit.")
        }
        let original = try await PartHistory.evaluateConfiguration(id, from: before, geometry: doc.geometry)
        try source.validate()
        if study != nil {
            var details = source.details
            details["configurationID"] = id.description; details["configurationName"] = size.name
            return (original, InspectionSource(part: source.part, details: details, validate: source.validate))
        }
        let proposed = try await Self.inspecting(size, from: source, geometry: doc.geometry)
        return (original, proposed)
    }

    static func verifyPlanScope(_ args: Arguments, before: PartEvaluation, source: InspectionSource,
                                geometry: GeometryService) async throws {
        if let allowed: [CADID] = try args.optional("allowedBodyIDs") {
            let review = try await DesignComparison.build(before, source.part, false)
            try source.validate()
            let extra = try unexpected(review, allowed: allowed, before: before, after: source.part)
            guard extra.isEmpty else {
                let names = extra.prefix(3).map { String($0.name.prefix(64)) }.joined(separator: ", ")
                let count = extra.count == 1 ? "one body" : "\(extra.count) bodies"
                throw MCPFailure("This plan would change \(count) outside allowedBodyIDs (\(names)). Check review_changes before applying.")
            }
        }
        if let limits = try MaterialLimits(args) {
            _ = try await limits.verify(from: before, to: source, geometry: geometry, requirePass: true)
            try source.validate()
        }
    }

    func reviewChanges(_ args: Arguments, in doc: SceneDocument) async throws -> MCPServer.ToolResult {
        guard args.values["planId"] != nil || args.values["studyID"] != nil else {
            throw MCPFailure("Choose a planId or a studyID with a row index to compare.")
        }
        let (before, source) = try await comparisonPair(args, in: doc)
        let review = try await DesignComparison.build(before, source.part, args.optional("includeImages") ?? false)
        try source.validate()
        let report = review.report
        var info = source.details
        info["before"] = try json(report.snapshot); info["proposed"] = try json(report.current)
        info["changes"] = try json(report.changes); info["sections"] = report.sections; info["diagnostics"] = report.diagnostics
        if let allowed: [CADID] = try args.optional("allowedBodyIDs") {
            let extra = try Self.unexpected(review, allowed: allowed, before: before, after: source.part)
            info["unexpectedBodyIDs"] = extra.map { $0.id.description }; info["withinBodyScope"] = extra.isEmpty
        }
        if let limits = try MaterialLimits(args) {
            let material = try await limits.verify(from: before, to: source, geometry: doc.geometry, requirePass: false)
            info["materialChecks"] = material.rows; info["withinMaterialLimits"] = material.problems.isEmpty
        }
        let pngs = try await review.pngs()
        try source.validate()
        info["imageFrames"] = pngs.isEmpty ? [] : ["before", "proposed"]
        return .init(value: info, pngs: pngs)
    }
}
