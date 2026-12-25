import AppKit
import Combine
import simd
import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct LinkedAssemblySheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
    @State private var repair: InterfaceRepair?
    @State private var selected: CADID?
    @State private var source = ""
    @State private var title = ""
    @State private var xyz = [0.0, 0.0, 0.0]
    @State private var angles = [0.0, 0.0, 0.0]
    @State private var gap = 0.0
    @State private var all = true
    @State private var error: String?
    @State private var writing = false

    private var manifest: PartManifest { document.part.package.manifest }
    private var links: [Feature] { manifest.linkedAssemblies }
    private var entry: Feature? { links.first { $0.id == selected } }
    private var peers: [DocumentWindow] {
        client.application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId != manifest.documentId }
    }
    private var peer: DocumentWindow? { peers.first { $0.automationID == source } }
    private func name(_ f: Feature) -> String {
        manifest.components.first { $0.id == f.componentID }?.name ?? f.name
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "square.stack.3d.up.fill").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Linked Assemblies").font(.title2.bold())
                    Text("Placed solids stay available when their source is closed.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Package Project…", systemImage: "archivebox", action: package).disabled(links.isEmpty)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading) {
                    Button("Insert Link", systemImage: "plus", action: { choose(nil) })
                        .buttonStyle(.borderless).padding(.horizontal, 14).padding(.top, 12)
                    List(links, selection: Binding(get: { selected }, set: { id in choose(links.first { $0.id == id }) })) { link in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(name(link), systemImage: "link").lineLimit(1)
                            if let saved = link.assemblySource {
                                Text("Revision \(saved.revision)  ·  \(saved.bodyIDs.count) solids")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4).tag(link.id)
                    }.listStyle(.sidebar)
                }.frame(width: 218)
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    Text(entry.map(name) ?? "New occurrence").font(.title3.bold())
                    if peers.isEmpty {
                        Label("Open a second MacCad design to insert or refresh a link.", systemImage: "doc.on.doc")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("Source", selection: $source) {
                            Text("Choose an open design").tag("")
                            ForEach(peers, id: \.automationID) { window in
                                Text(window.window?.title ?? window.automationID).tag(window.automationID)
                            }
                        }
                    }
                    if let peer {
                        let part = peer.sceneDocument.part
                        Text("Revision \(part.package.manifest.revision)  ·  \(part.active.count) solids  ·  \(part.package.manifest.linkedAssemblies.count) links")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Divider()
                    if let saved = entry?.assemblySource {
                        if let peer, let selected {
                            Button("Repair References…", systemImage: "link.badge.plus") {
                                do { repair = try InterfaceRepair(parent: document.part, featureID: selected, source: peer.sceneDocument.part) }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                        if peer?.sceneDocument.part.package.manifest.documentId == saved.documentID {
                            Button("Edit in Context", systemImage: "square.on.square.dashed") {
                                guard let entry, let peer else { return }
                                do {
                                    try client.beginAssemblyContext(parent: document, featureID: entry.id, source: peer)
                                    close()
                                    peer.window?.makeKeyAndOrderFront(nil)
                                } catch { self.error = error.localizedDescription }
                            }.help("Work on the source with its neighbors visible. Review changes in each assembly before applying.")
                            Toggle("Refresh every occurrence of this source", isOn: $all)
                            Text("Review the updated solids, drawing references and clearance before applying.").foregroundStyle(.secondary)
                        } else {
                            Text("Use Repair References to match renamed solids. Detaching keeps the accepted shape.").foregroundStyle(.secondary)
                        }
                    } else {
                        TextField("Component name", text: $title)
                        fields("Position (mm)", values: $xyz)
                        fields("Rotation (°)", values: $angles)
                    }
                    HStack {
                        Text("Check clearance (mm)")
                        TextField("Gap", value: $gap, format: .number).frame(width: 80)
                    }
                    Spacer()
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }.padding(20)
            }
            Divider()
            HStack {
                let parents = client.assemblyParents(of: manifest, changedOnly: true)
                if !parents.isEmpty {
                    Button("Preview in Open Assemblies (\(parents.count))") { preview("refreshParents") }
                        .help("Review and apply each open assembly separately. Keep this source open.")
                }
                if entry != nil { Button("Detach…") { preview("detach") } }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                let current = entry?.assemblySource?.documentID == peer?.sceneDocument.part.package.manifest.documentId
                Button(entry == nil ? "Preview Insert" : current ? "Preview Refresh" : "Preview Replacement") {
                    preview(entry == nil ? "insert" : current ? "refresh" : "replace")
                }.keyboardShortcut(.defaultAction).disabled(peer == nil || (entry == nil && title.isEmpty))
            }.padding(14)
        }.disabled(writing).frame(minWidth: 700, minHeight: 490).onAppear { choose(links.first) }
        .sheet(item: $repair) { review in
            InterfaceRepairSheet(review: review) { mapping, faces, retiring in
                repair = nil
                guard review.revision == manifest.revision, selected == review.id, let peer,
                      review.parentEvaluation == document.part.evaluationID,
                      review.sourceEvaluation == peer.sceneDocument.part.evaluationID,
                      review.sourceRevision == peer.sceneDocument.part.package.manifest.revision else {
                    error = "The source or assembly changed. Inspect references again."
                    return
                }
                preview("repair", mapping: mapping, faces: faces, retiring: retiring)
            }
        }
    }

    private func fields(_ label: String, values: Binding<[Double]>) -> some View {
        HStack {
            Text(label).frame(width: 95, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                Text(["X","Y","Z"][i]).foregroundStyle(.secondary)
                TextField(label, value: values[i], format: .number)
            }
        }
    }

    private func choose(_ f: Feature?) {
        error = nil
        selected = f?.id
        if let link = f?.assemblySource {
            let matches = peers.filter { $0.sceneDocument.part.package.manifest.documentId == link.documentID }
            source = matches.count == 1 ? matches[0].automationID : ""
        } else {
            source = peers.count == 1 ? peers[0].automationID : ""
            title = "Station \(links.count + 1)"
        }
    }

    private func preview(_ action: String, mapping: [CADID: CADID]? = nil, faces: [InterfaceRepair.Support: UInt32] = [:], retiring: Set<CADID> = []) {
        var args: MacCadMCP.Object = ["action": action, "revision": manifest.revision, "minimumMM": gap]
        if let mapping {
            args["mapping"] = mapping.map { ["localBodyID": $0.key.description, "sourceBodyID": $0.value.description] }
        }
        if !retiring.isEmpty { args["retire"] = retiring.sorted().map(\.description) }
        if !faces.isEmpty {
            args["supports"] = faces.map { ["featureID": $0.key.owner.description, "input": $0.key.input, $0.key.kind.rawValue: Int($0.value)] as MacCadMCP.Object }
        }
        if action != "refreshParents" {
            if let selected, action != "refresh" || !all { args["featureID"] = selected.description }
            if action == "insert" { args["name"] = title; args["translationMM"] = xyz; args["rotationDegrees"] = angles }
            if action != "detach", let peer {
                args["source"] = ["document": source, "revision": peer.sceneDocument.part.package.manifest.revision] as MacCadMCP.Object
            }
        }
        do { _ = try client.editAssemblyLink(.init(values: args), in: document); close() }
        catch { self.error = error.localizedDescription }
    }

    private func package() {
        guard let url = MacCadSavePanel.choose(name: "Assembly.zip", types: [.zip]) else { return }
        writing = true
        Task {
            defer { writing = false }
            do {
                let args: MacCadMCP.Object = ["path": url.path, "revision": manifest.revision, "overwrite": true]
                _ = try await client.exportAssemblyProject(.init(values: args), in: document)
                close()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct LinkedAssemblyImpact: View {
    let report: MacCadMCP.Object
    var body: some View {
        let complete = report["clearanceComplete"] as? Bool == true
        let clear = report["clearancePassed"] as? Bool == true
        let overlaps = (report["overlaps"] as? [MacCadMCP.Object])?.count ?? 0
        let gaps = (report["shortfalls"] as? [MacCadMCP.Object])?.count ?? 0
        let sheets = (report["shopSheets"] as? [String])?.count ?? 0
        let bodies = (report["reviewManufacturing"] as? [String])?.count ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Label(clear ? "Clear at this pose" : complete ? "Check clearances" : "Incomplete check",
                  systemImage: clear ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(clear ? Color.green : .orange)
            if !clear { Text("\(overlaps) overlaps · \(gaps) short gaps") }
            Text("Review machining on \(bodies) solids and \(sheets) part sheets.")
            let added = (report["addedBodies"] as? [String])?.count ?? 0
            let removed = (report["retiredBodies"] as? [String])?.count ?? 0
            if added + removed > 0 { Text("\(added) added · \(removed) retired").foregroundStyle(.orange) }
            if let count = report["checkedReferences"] as? Int, count > 0 {
                Text("\(count) linked references checked")
            }
            if report["reviewAssemblyDrawing"] as? Bool == true { Text("Review the assembly drawing.") }
        }.font(.callout)
    }
}

/// Parent geometry lives only in the source window's display layer. It cannot be
/// picked as native history, create a reverse document link or enter a solid export.
@MainActor final class AssemblyEditingContext {
    weak var parent: DocumentWindow?
    let name: String, featureID: CADID, sourceID: CADID, parentEvaluation: UUID, previousCamera: Camera
    var neighbors: [EvaluatedBody] = []
    var picking: SceneDocument.Pick.Kind?
    var picked: SceneDocument.Pick?
    var visible = true, failure: String?
    var task: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()

    init(parent: DocumentWindow, feature: Feature, source: SceneDocument) {
        self.parent = parent
        let part = parent.sceneDocument.part
        parentEvaluation = part.evaluationID
        name = part.package.manifest.components.first { $0.id == feature.componentID }?.name ?? feature.name
        featureID = feature.id
        sourceID = source.part.package.manifest.documentId
        previousCamera = source.camera
    }

    static func placement(of feature: Feature, in part: PartEvaluation) throws -> AssemblyRigidPose {
        let poses = feature.outputs.compactMap { part.active[$0.bodyId] }.map { part.placementFromComponentLocal(for: $0) }
        guard let pose = poses.first, poses.count == feature.outputs.count, poses.allSatisfy({
            simd_distance($0.translation, pose.translation) < 1e-7 &&
                abs(simd_dot($0.rotation.vector, pose.rotation.vector)) > 1 - 1e-12
        }) else { throw MCPFailure("Use an unsuppressed occurrence whose solids move together.") }
        return pose
    }

    func load(_ bodies: [EvaluatedBody], by transform: AssemblyRigidPose, in source: SceneDocument) {
        guard let parent else { return }
        let invalidated: () -> Void = { [weak source, weak self] in
            guard let self, let source, source.assemblyEditingContext === self else { return }
            task?.cancel(); task = nil; neighbors = []
            failure = "Assembly changed or closed. Reopen Edit in Context."
            source.assemblyEditingContext = self
        }
        parent.sceneDocument.$part.dropFirst().first { [parentEvaluation] in $0.evaluationID != parentEvaluation }
            .sink { _ in invalidated() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: parent.window)
            .sink { _ in invalidated() }.store(in: &subscriptions)

        let geometry = source.geometry
        task = Task { [weak self, weak source] in
            var placed: [EvaluatedBody] = []
            do {
                for body in bodies {
                    try Task.checkCancellation()
                    placed.append(try await transform.placed(body, using: geometry))
                }
            } catch { if !Task.isCancelled { self?.failure = error.localizedDescription } }
            guard !Task.isCancelled, let self, let source, source.assemblyEditingContext === self else { return }
            neighbors = placed; task = nil
            source.assemblyEditingContext = self
        }
    }
}

extension SceneDocument {
    var assemblyContextMeshes: [DisplayMesh] {
        guard let context = assemblyEditingContext, context.visible, context.failure == nil,
              context.sourceID == part.package.manifest.documentId, canDisplayAssemblyContext else { return [] }
        return context.neighbors.map(\.scene.mesh)
    }

    func beginLinkedEdit(on bodyID: CADID) -> Bool {
        guard canReviewDesign, let feature = part.package.manifest.linkedAssemblies.first(where: {
            $0.outputs.contains { $0.bodyId == bodyID }
        }), let link = feature.assemblySource, let app = NSApp.delegate as? Application else { return false }
        do {
            let sources = app.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == link.documentID }
            guard sources.count == 1, let source = sources.first else {
                throw MCPFailure("Open the source design and choose it in Linked Assemblies → Edit in Context.")
            }
            try MacCadMCP(application: app).beginAssemblyContext(parent: self, featureID: feature.id, source: source)
            source.window?.makeKeyAndOrderFront(nil)
        } catch { report(error) }
        return true
    }

    func focusAssemblyContext() {
        let bodies = visibleGeometry
        guard let first = bodies.first else { return }
        let low = bodies.reduce(first.scene.properties.minimum) { simd_min($0, $1.scene.properties.minimum) }
        let high = bodies.reduce(first.scene.properties.maximum) { simd_max($0, $1.scene.properties.maximum) }
        stopCameraTurn()
        camera.fit(minimum: low - (high - low), maximum: high + (high - low))
    }

    func finishAssemblyContext() {
        guard let context = assemblyEditingContext else { return }
        context.task?.cancel()
        stopCameraTurn()
        camera = context.previousCamera
        assemblyEditingContext = nil
    }
}

@MainActor struct AssemblyContextBar: View {
    @ObservedObject var document: SceneDocument
    let context: AssemblyEditingContext

    var body: some View {
        HStack(spacing: 12) {
            Label(context.name, systemImage: "square.on.square.dashed").font(.headline).lineLimit(1)
            if let failure = context.failure {
                Text(failure).foregroundStyle(.orange)
            } else if context.task != nil {
                ProgressView().controlSize(.small)
            } else if !document.canDisplayAssemblyContext {
                Text("Neighbors hidden outside Model").foregroundStyle(.secondary)
            } else if let kind = context.picking, document.canReviewDesign {
                Text(kind == .face ? "Pick a planar neighbor face" : "Pick a neighbor edge")
                Button("Cancel") { pick(nil) }
            } else {
                Button {
                    context.visible.toggle()
                    document.assemblyEditingContext = context
                } label: {
                    Label("\(context.neighbors.count) neighbors", systemImage: context.visible ? "eye" : "eye.slash")
                }.help("Show or hide the assembly around this source")
                Button("Focus", systemImage: "viewfinder") { document.focusAssemblyContext() }
                    .help("Frame the active source with room for its immediate neighbors")
                Menu("Reference") {
                    Button("Use Planar Face…") { pick(.face) }
                    Button("Project Edge…") { pick(.edge) }
                    AssemblyReferenceMenu(document: document, context: context)
                }.fixedSize().disabled(context.neighbors.isEmpty || !document.canReviewDesign)
            }
            Spacer()
            Button("Review in Assemblies…", action: review)
                .disabled(!document.canReviewDesign || context.failure != nil || context.task != nil)
                .help("Preview changes in every open parent. Apply each separately.")
            Button("Done") {
                document.finishAssemblyContext()
                context.parent?.window?.makeKeyAndOrderFront(nil)
            }.help("Keep source edits and leave all assemblies unchanged.").disabled(!document.canReviewDesign)
        }.controlSize(.small).padding(.vertical, 7).padding(.horizontal, 12).background(Color.accentColor.opacity(0.08))
        .sheet(isPresented: Binding(get: { context.picked != nil && context.failure == nil }, set: { if !$0 { pick(nil) } })) {
            if let selection = context.picked {
                AssemblyReferenceSheet(document: document, context: context, pick: selection) { pick(nil) }
            }
        }
    }

    private func pick(_ kind: SceneDocument.Pick.Kind?) {
        context.picked = nil; context.picking = kind
        if kind != nil { context.visible = true }
        document.assemblyEditingContext = context
    }

    private func review() {
        guard let app = NSApp.delegate as? Application else { return }
        let client = MacCadMCP(application: app), manifest = document.part.package.manifest
        do {
            guard !client.assemblyParents(of: manifest, changedOnly: true).isEmpty else {
                throw MCPFailure("No changed occurrences. Choose Done to return to the assembly.")
            }
            _ = try client.editAssemblyLink(.init(values: ["action": "refreshParents", "revision": manifest.revision]), in: document)
            document.finishAssemblyContext()
            context.parent?.window?.makeKeyAndOrderFront(nil)
        } catch { document.report(error) }
    }
}

@MainActor private struct AssemblyReferenceSheet: View {
    let document: SceneDocument, context: AssemblyEditingContext, pick: SceneDocument.Pick
    let close: () -> Void
    @State private var extrude = false
    @State private var plane = DatumPlane.xy
    @State private var profile: CADID?
    @State private var distance = 0.0
    @State private var error: String?

    private var sketches: [Feature] {
        document.part.package.manifest.features.filter { document.part.sketches[$0.id] != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let name = context.parent?.sceneDocument.part.package.manifest.bodies.first { $0.id == pick.version.bodyId }?.name
            Label(name ?? "Assembly Reference", systemImage: "square.on.square.dashed").font(.title3.bold())
            if pick.kind == .face && !sketches.isEmpty {
                Picker("Action", selection: $extrude) {
                    Text("Project Boundary").tag(false)
                    Text("Extrude to Face Plane").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if extrude {
                Picker("Source profile", selection: $profile) {
                    ForEach(sketches) { sketch in Text(sketch.name).tag(Optional(sketch.id)) }
                }
                Text("Create a new solid ending at the face’s plane, less the clearance.")
            } else {
                Picker("New sketch", selection: $plane) {
                    ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            TextField(extrude ? "Clearance (mm)" : "Plane offset (mm)", value: $distance, format: .number)
            Text("The feature keeps its accepted shape until you choose Reference → Preview Refresh and apply the new geometry.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview", action: preview).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 390).padding(20).onAppear { profile = sketches.first?.id }
    }

    private func preview() {
        guard let key = pick.meshOrdinal, let app = NSApp.delegate as? Application else { return }
        let reference: ContextReference
        if extrude, let profile {
            reference = .extrude(sketch: profile, face: key, clearance: distance)
        } else {
            reference = .project(plane: plane, face: pick.kind == .face ? key : nil, edge: pick.kind == .edge ? key : nil, offset: distance)
        }
        do {
            _ = try MacCadMCP(application: app).previewContext(reference, body: pick.version.bodyId, in: document, context: context)
            close()
        } catch { self.error = error.localizedDescription }
    }
}
