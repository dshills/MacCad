import SwiftUI
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

@MainActor struct MacPolySheet: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var link: MacPolySession
    let close: () -> Void
    @State private var target: CADID?
    @State private var motion = false
    @State private var tolerance = 0.25
    @State private var working = false
    @State private var problem: String?
    @State private var proposed = true
    @State private var options: [SceneDocument.ExportScope.Body] = []

    private var connected: Bool { link.settings != nil }
    private var active: Bool { link.busy || working }
    private var preview: PartEvaluation { proposed ? (link.previewPart ?? document.part) : document.part }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "link").font(.title2).foregroundStyle(.tint)
                Text("MacPoly Live Link").font(.title2.weight(.semibold))
                Spacer()
                if active { ProgressView().controlSize(.small) }
                Circle().fill(link.issue != nil ? Color.orange : connected ? .mint : .secondary).frame(width:8,height:8)
                Text(active ? "Working…" : link.issue != nil ? "Needs attention" : connected ? "Connected" : "Offline")
                    .foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Assembly").font(.headline)
                        Spacer()
                        if link.previewPart != nil {
                            Picker("Preview", selection: $proposed) {
                                Text("Current").tag(false)
                                Text("Proposed").tag(true)
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        }
                    }
                    StockTurntable(part: preview, productView: true)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Label("\(document.part.visibleAssembledBodies.count) visible", systemImage: "cube")
                        Spacer()
                        if let snapshot = link.published?.snapshot, !snapshot.frames.isEmpty {
                            Label("\(snapshot.frames.count) frames", systemImage: "film")
                        }
                    }.foregroundStyle(.secondary)
                }.padding(20).frame(maxWidth:.infinity)
                Divider()
                ScrollView {
                    VStack(alignment:.leading, spacing: 16) {
                        if let settings = link.settings { connectedPanel(settings) } else { setup }
                        if let message = problem ?? link.issue {
                            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                        }
                    }.frame(maxWidth:.infinity, alignment:.leading).padding(20)
                }.frame(width: 336)
            }
            Divider()
            HStack {
                if connected {
                    Button("Disconnect") { link.stop(); problem = nil }
                    Text("Closing this panel keeps the link active.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
                if let review = link.review {
                    Button("Apply Changes") { run { try await link.apply(review.token, document: document) } }
                        .keyboardShortcut(.defaultAction)
                } else if !connected {
                    Button("Resume Link…", action: resume)
                    Button("Create Link…", action: connect).keyboardShortcut(.defaultAction)
                }
            }.padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(active)
        .task(id: document.part.evaluationID) {
            options = document.exportScope().visibleBodies.filter { MacPolySculpt.supports(body: $0.id, in: document.part) }
            if let target, !options.contains(where: { $0.id == target }) { self.target = nil }
        }
    }

    private var setup: some View {
        Group {
            Label("Share with MacPoly", systemImage:"arrow.up.right.square").font(.headline)
            Text("Create a local link, then open it in MacPoly. Each committed change updates the file while this document stays open.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            Divider()
            Label("Sculpt access", systemImage:"lock.shield").font(.headline)
            Picker("Sculpt access", selection:$target) {
                Text("Protect all geometry").tag(CADID?.none)
                ForEach(options) { item in Text(item.label).tag(Optional(item.id)) }
            }.labelsHidden()
            Text(target == nil ? "Only finishes can return. Choose a supported curved panel to allow sculpting." :
                 "Shape the panel up to 5 mm. Its rim stays fixed. The back follows the front to preserve depth.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            Toggle("Include saved motion", isOn:$motion)
                .disabled(document.part.package.manifest.compoundMotion == nil && document.part.package.manifest.motorDrive == nil)
            Text("Sample the saved motor or compound drive at 24 fps.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func connectedPanel(_ settings: MacPolySession.Settings) -> some View {
        Label(settings.url.lastPathComponent, systemImage:"link").font(.headline).lineLimit(2).help(settings.url.path)
        Text("In MacPoly, choose File → MacCad Live Link and select this file. Enable Watch for new revisions.")
            .font(.callout).foregroundStyle(.secondary)
        HStack {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([settings.url]) }
            Button("Refresh") { run { try await link.publish(document) } }
        }
        if let target = settings.target {
            Label(document.bodyDisplayNames.label(for:target), systemImage:"hand.draw")
        } else { Label("All geometry protected", systemImage:"lock") }
        Divider()
        if let review = link.review {
            Label("Review changes", systemImage:"arrow.left.arrow.right").font(.headline)
            Text(review.names.prefix(4).joined(separator:", ") + (review.names.count > 4 ? "…" : ""))
            if !review.appearances.isEmpty {
                Text(review.appearances.count == 1 ? "1 finish" : "\(review.appearances.count) finishes")
                    .foregroundStyle(.secondary)
            }
            if let fit = review.fit {
                let report = fit.report
                Text("Sculpt · \(report.samples) samples").font(.headline)
                metric("Peak lift", report.peakLiftMM)
                metric("Maximum error", report.maxMM)
                metric("RMS error", report.rmsMM)
            }
            Button("Discard Review") { link.discardReview() }
        } else {
            Label("Bring changes back", systemImage:"arrow.down.left.square").font(.headline)
            Text("Send a return from MacPoly. Preview its finishes and surface fit before applying them here.").foregroundStyle(.secondary)
            if settings.target != nil {
                TextField("Fit tolerance (mm)", value:$tolerance, format:.number).textFieldStyle(.roundedBorder)
            }
            Button("Review Return…", action: inspect)
        }
    }

    private func metric(_ label: String, _ value: Double) -> some View {
        HStack {
            Text(label); Spacer()
            if value > 0 && value < 0.0001 {
                Text("< 0.0001 mm").monospacedDigit()
            } else {
                Text("\(value, format:.number.precision(.fractionLength(0...4))) mm").monospacedDigit()
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true; problem = nil
        Task {
            defer { working = false }
            do { try await action() } catch { problem = error.localizedDescription }
        }
    }

    private func connect() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"cadlink") ?? .json]
        panel.nameFieldStringValue = (document.url?.deletingPathExtension().lastPathComponent ?? "Assembly") + ".cadlink"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let replace = FileManager.default.fileExists(atPath:url.path)
        run { try await link.start(.init(url:url, target:target, motion:motion), document:document, overwrite:replace) }
    }

    private func resume() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"cadlink") ?? .json]
        panel.prompt = "Resume"
        panel.message = "Replace a snapshot of this document with the current assembly and selected access."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try await link.start(.init(url:url, target:target, motion:motion), document:document, resume:true) }
    }

    private func inspect() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"cadreturn") ?? .json]
        panel.directoryURL = link.settings?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            _ = try await link.inspect(url, document:document, tolerance:tolerance)
            proposed = true
        }
    }
}
