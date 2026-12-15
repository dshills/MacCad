import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct LinkedAssemblySheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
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
                        if peer?.sceneDocument.part.package.manifest.documentId == saved.documentID {
                            Toggle("Refresh every occurrence of this source", isOn: $all)
                            Text("Review the updated solids, drawing references and clearance before applying.").foregroundStyle(.secondary)
                        } else {
                            Text("A replacement must have one solid or matching solid names. Detaching keeps the accepted shape.").foregroundStyle(.secondary)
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
                    Button("Preview in Open Assemblies (\(parents.count))") {
                        do {
                            let args: MacCadMCP.Object = ["action": "refreshParents", "revision": manifest.revision, "minimumMM": gap]
                            _ = try client.editAssemblyLink(.init(values: args), in: document)
                            close()
                        } catch { self.error = error.localizedDescription }
                    }.help("Review and apply each open assembly separately. Keep this source open.")
                }
                if entry != nil { Button("Detach…") { preview("detach") } }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                let current = entry?.assemblySource?.documentID == peer?.sceneDocument.part.package.manifest.documentId
                Button(entry == nil ? "Preview Insert" : current ? "Preview Refresh" : "Preview Replacement") {
                    preview(entry == nil ? "insert" : current ? "refresh" : "replace")
                }.keyboardShortcut(.defaultAction).disabled(peer == nil || (entry == nil && title.isEmpty))
            }.padding(14)
        }.disabled(writing).frame(minWidth: 700, minHeight: 455).onAppear { choose(links.first) }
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

    private func preview(_ action: String) {
        var args: MacCadMCP.Object = ["action": action, "revision": manifest.revision, "minimumMM": gap]
        if let selected, action != "refresh" || !all { args["featureID"] = selected.description }
        if action == "insert" { args["name"] = title; args["translationMM"] = xyz; args["rotationDegrees"] = angles }
        if action != "detach", let peer {
            args["source"] = ["document": source, "revision": peer.sceneDocument.part.package.manifest.revision] as MacCadMCP.Object
        }
        do {
            _ = try client.editAssemblyLink(.init(values: args), in: document)
            close()
        } catch { self.error = error.localizedDescription }
    }

    private func package() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Assembly.zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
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
            if report["reviewAssemblyDrawing"] as? Bool == true { Text("Review the assembly drawing.") }
        }.font(.callout)
    }
}
