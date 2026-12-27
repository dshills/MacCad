import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI

/// HIST-27. Keep summaries, never a second copy of the geometry. Scope provenance to
/// the operation so human edits in another window during an await stay human.
struct RevisionJournal {
    @TaskLocal static var mcpTool: String?
    let sessionID = CADID()
    struct Detail: Encodable {
        let kind: String, id: CADID?, name: String
        let before, after: String?
    }
    struct Entry: Identifiable, Encodable {
        let previousRevision, revision: UInt64
        let origin, action: String
        let tool: String?
        let sections: [String], details: [Detail], truncated: Bool
        var id: UInt64 { revision }
    }
    struct Target: Hashable, Encodable {
        var body: CADID?, feature: CADID?, parameterID: CADID?
        func title(in m: PartManifest) -> String? {
            if let body { return m.bodies.first { $0.id == body }?.name }
            if let feature { return m.features.first { $0.id == feature }?.name }
            if let parameterID { return m.parameterName(for: parameterID) }
            return "Entire design"
        }
    }
    struct Note: Identifiable, Encodable {
        let id: CADID, target: Target, originalTitle: String, text: String, origin: String, revision: UInt64
    }
    private(set) var entries = [Entry]()
    private(set) var notes = [Note]()
    private static var origin: String { mcpTool == nil ? "human" : "mcp" }

    mutating func add(_ text: String, target: Target, in m: PartManifest) throws -> CADID {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard notes.count < 32, !trimmed.isEmpty, trimmed.count <= 300 else {
            throw MCPFailure("Use up to 32 notes, each with 1–300 characters.")
        }
        guard [target.body, target.feature, target.parameterID].compactMap({ $0 }).count <= 1,
              let title = target.title(in: m) else { throw MCPFailure("Choose one current body, feature or parameter.") }
        let id = CADID()
        notes.append(Note(id: id, target: target, originalTitle: title, text: trimmed, origin: Self.origin, revision: m.revision))
        return id
    }

    mutating func remove(_ id: CADID) throws {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Unknown preservation note.") }
        guard Self.mcpTool == nil || notes[index].origin == "mcp" else {
            throw MCPFailure("Only a person in Design History can remove a human note.")
        }
        notes.remove(at: index)
    }

    mutating func record(_ a: PartManifest, _ b: PartManifest, action: String) {
        var details = [Detail](), truncated = false
        func collect<T: Equatable>(_ kind: String, _ old: [T], _ new: [T],
                                   key: (T, PartManifest) -> CADID?, name: (T) -> String,
                                   summary: (T, PartManifest) -> String) {
            guard old != new || kind == "parameter" else { return }
            func identity(_ value: T, _ m: PartManifest) -> String { key(value, m)?.description ?? "name:" + name(value) }
            var prior = Dictionary(old.map { (identity($0, a), $0) }, uniquingKeysWith: { first, _ in first })
            func append(_ item: T, _ manifest: PartManifest, _ before: String?, _ after: String?) {
                details.append(Detail(kind: kind, id: key(item, manifest), name: name(item), before: before, after: after))
            }
            for value in new {
                let before = prior.removeValue(forKey: identity(value, b))
                if before == value, kind != "parameter" || a.isParameterLocked(name(value)) == b.isParameterLocked(name(value)) { continue }
                guard details.count < 40 else { truncated = true; return }
                let left = before.map { summary($0, a) }, right = summary(value, b)
                append(value, b, left, left == right ? right + " · edited" : right)
            }
            for item in old where prior[identity(item, a)] != nil {
                guard details.count < 40 else { truncated = true; return }
                append(item, a, summary(item, a), nil)
            }
        }
        collect("parameter", a.parameters ?? [], b.parameters ?? [],
                key: { $1.parameterIdentity(named: $0.name) }, name: { $0.name }) { parameter, manifest in
            let unit = parameter.kind == .length ? parameter.formula.lengthUnit.rawValue : parameter.kind.rawValue
            return "\(parameter.name) = \(parameter.formula.text) [\(unit)]" +
                (manifest.isParameterLocked(parameter.name) ? " · locked" : "")
        }
        collect("body", a.bodies, b.bodies, key: { item, _ in item.id }, name: { $0.name }) { item, _ in
            "\(item.name) · \(item.appearance.displayName)" + (item.visible ? "" : " · hidden")
        }
        collect("feature", a.features, b.features, key: { item, _ in item.id }, name: { $0.name }) { item, _ in
            item.name + (item.enabled ? "" : " · suppressed")
        }
        let sections = DesignComparison.sections(a, b)
        entries.append(Entry(previousRevision: a.revision, revision: b.revision, origin: Self.origin, action: action,
                             tool: Self.mcpTool, sections: sections.isEmpty ? ["Document settings"] : sections,
                             details: details, truncated: truncated))
        if entries.count > 128 { entries.removeFirst() }
    }

    func changes(since: UInt64?, current: UInt64) throws -> (rows: [Entry], gap: Bool) {
        guard let since else { return (entries, false) }
        guard since <= current else { throw MCPFailure("The cursor is newer than this document. Read its session again.") }
        let rows = entries.filter { $0.revision > since }
        return (rows, (rows.first?.previousRevision ?? current) != since)
    }
}

// HIST-28. Revision numbers are meaningful within one open session only.
// Named snapshots may share revision numbers across forks and always use IDs.
private enum RevisionSource: Hashable {
    case session(UInt64)
    case snapshot(CADID)

    @MainActor func evaluate(_ doc: SceneDocument, store: DesignHistoryStore) async throws -> PartEvaluation {
        switch self {
        case .session(let revision): return try doc.retainedRevision(revision)
        case .snapshot(let id):
            let package = try await store.load(id, in: doc.part.package.manifest.documentId)
            try Task.checkCancellation()
            return try await PartHistory(evaluator: PartEvaluator(geometry: doc.geometry)).prepareOpen(package)
        }
    }
}

extension MacCadMCP {
    static let revisionTools: [Tool] = [
        tool("changes", "Read the current selection, advisory session preservation notes and recent human/MCP changes including undo and redo. Send the previous sessionID and sinceRevision for incremental updates. On gap, reread the model. Notes and selection are always current.",
             ["sinceRevision": integer, "sessionID": string], readOnly: true),
        tool("preserve_intent", "Add an advisory note for this open session. Specify one body/feature ID, parameter name, or omit all for the design. Remove only MCP notes by noteID. Does not lock geometry.",
             ["revision": integer, "action": choice(["add", "remove"]), "note": string, "noteID": string,
              "body": string, "feature": string, "parameter": string], requiring: ["revision", "action"]),
        tool("compare_revisions", "Compare any two retained revisions or named snapshots. Specify exactly one from source. The to source defaults to current. Optional PNGs share framing, from then to.",
             ["revision": integer, "fromRevision": integer, "toRevision": integer, "fromSnapshotID": string,
              "toSnapshotID": string, "includeImages": boolean], requiring: ["revision"], readOnly: true),
        tool("save_revision", "Save a retained session revision as a named local snapshot. Optional parentID records branch lineage. Use restore_snapshot_copy to open the independent copy.",
             ["revision": integer, "sourceRevision": integer, "name": string, "parentID": string, "rationale": string],
             requiring: ["revision", "sourceRevision", "name"])
    ]

    func revisionCall(_ name: String, _ args: Arguments, in window: DocumentWindow, pngs: inout [Data]) async throws -> Object {
        let doc = window.sceneDocument, store = application.designHistory
        let m = doc.part.package.manifest, journal = doc.revisionJournal
        var result: Object = ["documentID": m.documentId.description, "revision": m.revision, "sessionID": journal.sessionID.description]
        if name == "maccad_changes" {
            if let id: CADID = try args.optional("sessionID"), id != journal.sessionID {
                throw MCPFailure("The session changed. Read changes without a cursor and refresh the design.")
            }
            let delta = try journal.changes(since: args.optional("sinceRevision"), current: m.revision)
            result["changes"] = try json(delta.rows)
            result["gap"] = delta.gap
            result["earliestCursor"] = journal.entries.first?.previousRevision ?? m.revision
            result["availableRevisions"] = doc.availableRevisions
            var selection: Object = [:]
            selection["body"] = doc.selectedBody?.description
            selection["feature"] = doc.selectedFeature?.description
            selection["picks"] = try doc.picks.map { pick -> Object in
                var row: Object = ["kind": pick.kind.rawValue, "body": pick.version.bodyId.description, "key": pick.key]
                if let point = pick.location { row["locationMM"] = try json(point) }
                row["meshOrdinal"] = pick.meshOrdinal
                return row
            }
            result["selection"] = selection
            result["preservationNotes"] = try journal.notes.map { note -> Object in
                let title = note.target.title(in: m)
                return ["noteID": note.id.description, "text": note.text, "revision": note.revision, "origin": note.origin,
                        "target": try json(note.target), "title": title ?? note.originalTitle, "missingTarget": title == nil]
            }
            return result
        }
        func check() throws {
            try Task.checkCancellation()
            try requireRevision(args, in: doc)
            guard doc.canReviewDesign, doc.revisionJournal.sessionID == journal.sessionID,
                  application.mcpWindows.contains(where: { $0 === window }), window.window?.attachedSheet == nil else {
                throw MCPFailure("Finish editing and read the current design again.")
            }
        }
        try check()
        switch name {
        case "maccad_preserve_intent":
            let action: String = try args.required("action")
            if action == "remove" {
                guard !args.hasAny(["note","body","feature","parameter"]) else { throw MCPFailure("Supply only noteID for removal.") }
                let id: CADID = try args.required("noteID")
                try doc.forgetIntent(id)
                result["noteID"] = id.description
            } else {
                guard action == "add", !args.hasAny(["noteID"]) else { throw MCPFailure("Choose add or remove.") }
                var target = try RevisionJournal.Target(body: args.optional("body"), feature: args.optional("feature"))
                if let parameter: String = try args.optional("parameter") {
                    guard let id = m.parameterIdentity(named: parameter) else { throw MCPFailure("Choose a current parameter with a stable ID.") }
                    target.parameterID = id
                }
                result["noteID"] = try doc.preserveIntent(args.required("note"), target: target).description
            }
        case "maccad_save_revision":
            let part = try doc.retainedRevision(args.required("sourceRevision"))
            let saved = try await store.capture(part.package, name: args.required("name"), parent: args.optional("parentID"),
                                                rationale: args.optional("rationale"))
            result["snapshotID"] = saved.id.description
            result["sourceRevision"] = saved.revision
        case "maccad_compare_revisions":
            func source(_ prefix: String) throws -> RevisionSource {
                let number: UInt64? = try args.optional(prefix + "Revision")
                let id: CADID? = try args.optional(prefix + "SnapshotID")
                switch (number, id) {
                case (.some(let n), nil): return .session(n)
                case (nil, .some(let s)): return .snapshot(s)
                case (nil, nil) where prefix == "to": return .session(m.revision)
                default: throw MCPFailure("Choose exactly one \(prefix) revision or snapshot ID.")
                }
            }
            let first = try source("from"), last = try source("to")
            let left = try await first.evaluate(doc, store: store)
            try check()
            let right = try await last.evaluate(doc, store: store)
            try check()
            let review = try await DesignComparison.build(left, right, args.optional("includeImages") ?? false)
            let images = try await review.pngs()
            try check()
            result["comparison"] = try json(review.report)
            result["imageOrder"] = images.isEmpty ? [] : ["from", "to"]
            pngs.append(contentsOf: images)
        default: throw MCPFailure("Unknown revision operation.")
        }
        return result
    }
}

struct RevisionTimeline: View {
    @ObservedObject var document: SceneDocument
    let store: DesignHistoryStore, entries: [DesignHistoryStore.Entry]
    @Binding var busy: Bool
    let close: (PartPackage?) -> Void
    let saved: (CADID) async -> Void
    @State private var from: RevisionSource?; @State private var to: RevisionSource?
    @State private var showNotes = false; @State private var showSave = false; @State private var wipe = true
    @State private var title = ""; @State private var parent: CADID?; @State private var split = 0.5
    @State private var report: DesignComparison.Report?; @State private var images = [CGImage]()
    @State private var error: String?
    private var current: UInt64 { document.part.package.manifest.revision }
    private var first: RevisionSource {
        if let from { return from }
        if let n = document.availableRevisions.dropFirst().first { return .session(n) }
        if let saved = entries.first { return .snapshot(saved.id) }
        return .session(current)
    }
    private var last: RevisionSource { to ?? .session(current) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                timeline.frame(width: 225)
                Divider()
                VStack(spacing: 10) {
                    HStack {
                        sourceMenu("From", source: first) { from = $0 }
                        Button { let swap = first; from = last; to = swap } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }.help("Swap revisions").accessibilityLabel("Swap revisions")
                        sourceMenu("To", source: last) { to = $0 }
                    }
                    if let report {
                        if images.count == 2 {
                            MatchedImages(images: images, wipe: wipe, split: $split, sliderLabel: "From on the left, To on the right")
                        } else {
                            Text("A comparison image needs visible solids in both revisions.").foregroundStyle(.secondary)
                        }
                        DesignHistorySheet.details(report)
                    } else if first == last {
                        ContentUnavailableView("Choose two revisions", systemImage: "rectangle.split.2x1",
                            description: Text("Edit the model or choose a saved snapshot to compare."))
                    } else if error == nil {
                        Spacer()
                        ProgressView("Comparing revisions…").controlSize(.small)
                        Spacer()
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled)
                    }
                }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Button("Keep Intent · \(document.revisionJournal.notes.count)", systemImage: "pin") { showNotes = true }
                    .popover(isPresented: $showNotes) { PreservationEditor(document: document) }
                Spacer()
                if images.count == 2 {
                    Picker("Compare", selection: $wipe) {
                        Text("Side by Side").tag(false); Text("Split").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 154)
                }
                Spacer()
                Button("Save From…") { showSave = true }.popover(isPresented: $showSave) { savePanel }
                Button("Restore From as Copy") { act(restore: true) }.buttonStyle(.borderedProminent)
            }.padding(14)
        }
        .disabled(busy || !document.canReviewDesign)
        .task(id: [first, last]) { await compare(first, last) }
    }

    private var timeline: some View {
        let log = document.revisionJournal.entries, available = Set(document.availableRevisions)
        return VStack(alignment: .leading, spacing: 6) {
            Label("This session", systemImage: "clock").font(.headline).padding([.top, .horizontal], 12)
            Text("Choose a revision for From.").foregroundStyle(.secondary).font(.caption).padding(.horizontal, 12)
            List {
                ForEach(log.reversed()) { item in
                    let retained = available.contains(item.revision)
                    Button { from = .session(item.revision) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: item.origin == "human" ? "person" : "terminal")
                                Text("Rev \(item.revision) · \(item.action.capitalized)").fontWeight(.medium)
                                Spacer()
                                if first == .session(item.revision) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                            }
                            Text(item.tool ?? "Manual").font(.caption).foregroundStyle(.secondary)
                            Text(item.sections.joined(separator: " · ")).font(.callout).lineLimit(2)
                            if let detail = item.details.first {
                                let summary = (detail.before ?? "Added") + " → " + (detail.after ?? "Removed")
                                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(summary)
                            }
                            if !retained { Text("Summary only").font(.caption).foregroundStyle(.secondary) }
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!retained)
                }
                if let n = available.min(), !log.contains(where: { $0.revision == n }) {
                    Button("Rev \(n) · Earliest retained") { from = .session(n) }.buttonStyle(.plain)
                }
            }.listStyle(.sidebar)
        }
    }

    private func sourceMenu(_ label: String, source: RevisionSource, select: @escaping @MainActor @Sendable (RevisionSource) -> Void) -> some View {
        Picker(label, selection: Binding(get: { source }, set: select)) {
            Section("This session") {
                ForEach(document.availableRevisions, id: \.self) { revision in
                    Text(revision == current ? "Current · \(revision)" : "Rev \(revision)").tag(RevisionSource.session(revision))
                }
            }
            if !entries.isEmpty {
                Section("Snapshots") {
                    ForEach(entries) { entry in Text(entry.name).tag(RevisionSource.snapshot(entry.id)) }
                }
            }
        }
    }

    private var savePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save the From revision").font(.headline)
            TextField("Snapshot name", text: $title).textFieldStyle(.roundedBorder)
            Picker("Parent", selection: $parent) {
                Text("No parent").tag(CADID?.none)
                ForEach(entries) { entry in Text(entry.name).tag(Optional(entry.id)) }
            }
            Button(parent == nil ? "Save Snapshot" : "Save Branch") { showSave = false; act(restore: false) }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding().frame(width: 300)
    }

    private func act(restore: Bool) {
        let source = first
        busy = true
        Task {
            defer { busy = false }
            do {
                let package: PartPackage
                switch source {
                case .session(let n): package = try document.retainedRevision(n).package
                case .snapshot(let id): package = try await store.load(id, in: document.part.package.manifest.documentId)
                }
                if restore { close(package) }
                else {
                    let entry = try await store.capture(package, name: title, parent: parent)
                    await saved(entry.id)
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func compare(_ left: RevisionSource, _ right: RevisionSource) async {
        images = []; report = nil; error = nil
        guard left != right else { return }
        do {
            let a = try await left.evaluate(document, store: store)
            try Task.checkCancellation()
            let b = try await right.evaluate(document, store: store)
            try Task.checkCancellation()
            let review = try await DesignComparison.build(a, b, true)
            try Task.checkCancellation()
            let pair = try await review.images()
            try Task.checkCancellation()
            report = review.report; images = pair
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct PreservationEditor: View {
    @ObservedObject var document: SceneDocument
    @State private var target = RevisionJournal.Target()
    @State private var text = ""; @State private var error: String?
    private var manifest: PartManifest { document.part.package.manifest }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Keep intent", systemImage: "pin").font(.headline)
            Text("Agents can read these notes while this design is open. Use parameter locks for enforced limits.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("For", selection: $target) {
                Text("Entire design").tag(RevisionJournal.Target())
                if let id = document.selectedBody ?? document.picks.last?.version.bodyId {
                    Text("Body · \(document.selectedBodyName ?? "Selection")").tag(RevisionJournal.Target(body: id))
                }
                if let id = document.selectedFeature {
                    Text("Feature · \(manifest.features.first { $0.id == id }?.name ?? "Selection")").tag(RevisionJournal.Target(feature: id))
                }
                ForEach(manifest.parameterIDsByName.keys.sorted(), id: \.self) { name in
                    Text("Parameter · \(name)").tag(RevisionJournal.Target(parameterID: manifest.parameterIDsByName[name]))
                }
            }
            TextField("What should stay unchanged?", text: $text, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder)
            Button("Add Note") {
                do { try document.preserveIntent(text, target: target); text = ""; error = nil }
                catch { self.error = error.localizedDescription }
            }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let error { Text(error).foregroundStyle(.orange) }
            if !document.revisionJournal.notes.isEmpty {
                ScrollView {
                    ForEach(document.revisionJournal.notes) { note in
                        Divider()
                        HStack {
                            let name = note.target.title(in: manifest) ?? "\(note.originalTitle) · missing"
                            Text("\(name) · \(note.origin == "mcp" ? "MCP" : "Manual")").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Remove") {
                                do { try document.forgetIntent(note.id); error = nil }
                                catch { self.error = error.localizedDescription }
                            }.buttonStyle(.link)
                        }
                        Text(note.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }.frame(maxHeight: 185)
            }
        }.padding(16).frame(width: 340)
    }
}
