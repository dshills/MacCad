import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct StudioShots: Sendable {
    struct Entry: Codable, Sendable {
        let file: String
        let viewID: CADID
        let view: String
        let configurationID: CADID?
        let configuration: String?
    }

    let entries: [Entry]
    let snapshots: [ViewportPNG.Snapshot]

    @MainActor
    static func prepare(_ document: SceneDocument, views: [CADID], variants: [CADID]) async throws -> Self {
        let part = document.part
        let manifest = part.package.manifest
        guard document.canStartFeature, !document.isExporting, !document.saving,
              !views.isEmpty, Set(views).count == views.count, Set(variants).count == variants.count,
              variants.count <= 8, views.count * max(1, variants.count) <= 32 else {
            throw SketchError.invalid("Finish editing and choose distinct saved views and up to eight configurations for 1–32 shots.")
        }
        let cameras = try views.map { id in
            guard let view = manifest.savedCameraViews.first(where: { $0.id == id }), let saved = view.pose.studio else {
                throw SketchError.invalid("Choose a view saved in Photo Studio.")
            }
            var settings = StudioSettings(saved: saved)
            if !StudioSettings.rayTracingSupported { settings.rayTracing = false }
            return (view, settings)
        }
        var rows: [(CADID?, String?, PartEvaluation)] = [(nil, nil, part)]
        if !variants.isEmpty {
            let comparison = try await document.inspectProductConfigurations(variants)
            rows = try comparison.rows.map { row in
                guard let result = row.result else { throw SketchError.invalid(row.error ?? "Cannot build \(row.name).") }
                return (row.id, row.name, result)
            }
        }
        guard document.part.evaluationID == part.evaluationID,
              document.part.package.manifest.revision == manifest.revision else {
            throw SketchError.invalid("The model changed. Prepare the shots again.")
        }
        var entries: [Entry] = [], frames: [ViewportPNG.Snapshot] = []
        for (configurationID, name, result) in rows {
            let issues = result.rebuildIssues
            guard issues.isEmpty else {
                throw SketchError.invalid("Cannot render \(name ?? "the current model"). " + issues.joined(separator: " "))
            }
            let records = result.package.manifest
            let presets = Dictionary(uniqueKeysWithValues: records.bodies.map { ($0.id, $0.appearance) })
            let bodies = result.visibleAssembledBodies
            guard !bodies.isEmpty else { throw ViewportPNG.Failure.invalidScene }
            for (view, settings) in cameras {
                if let decal = settings.decal, let target = bodies.first(where: { $0.id == decal.body }),
                   StudioDecalPlacement(decal, mesh: target.scene.mesh) == nil {
                    throw SketchError.invalid("Replace or remove the unavailable decal in “\(view.name)” before rendering.")
                }
                let offsets = records.explodedView?.offsets ?? [:]
                let meshes = bodies.map { body in
                    ViewportPNG.Body(mesh: body.scene.mesh,
                        color: body.rgba.flatMap { $0.count < 3 ? nil : SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) },
                        preset: presets[body.id] ?? .default,
                        offset: (offsets[body.id] ?? .zero) * (settings.explodedPercent / 100), id: body.id)
                }
                frames.append(.init(bodies: meshes, camera: Camera(savedPose: view.pose),
                                    viewportSize: CGSize(width: 1920, height: 1080),
                                    light: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua,
                                    preservesViewportFraming: false, studio: settings, flexibleScene: FlexibleScene(result)))
                entries.append(.init(file: String(format: "shot-%02d.png", frames.count), viewID: view.id,
                                     view: view.name, configurationID: configurationID, configuration: name))
            }
        }
        return Self(entries: entries, snapshots: frames)
    }

    @MainActor
    func pair(_ resolution: ViewportPNG.Resolution) async throws -> (CGImage, CGImage) {
        guard snapshots.count == 2 else { throw SketchError.invalid("Choose exactly two shots to compare.") }
        return (try await ViewportPNG.image(snapshots[0], resolution: resolution),
                try await ViewportPNG.image(snapshots[1], resolution: resolution))
    }

    // Only a split export retains the two source images. Use those exact pixels
    // for the composite, so even camera noise or a new lighting seed cannot
    // introduce differences between the split and its source files.
    private actor Comparison {
        var frames: [CGImage] = []

        func retain(_ image: CGImage) { frames.append(image) }

        func images() throws -> (CGImage, CGImage) {
            guard frames.count == 2 else { throw ViewportPNG.Failure.encode }
            return (frames[0], frames[1])
        }
    }

    func write(to url: URL, resolution: ViewportPNG.Resolution, divider: Double?, overwrite: Bool,
               validate: @escaping @Sendable () throws -> Void,
               progress: @escaping @MainActor @Sendable (Int) -> Void = { _ in }) async throws {
        guard resolution != .viewport else { throw SketchError.invalid("Choose HD or 4K.") }
        if let divider {
            guard divider.isFinite, (0...1).contains(divider), snapshots.count == 2 else {
                throw SketchError.invalid("A comparison needs two shots and a divider from 0 to 1.")
            }
        }
        let comparison = divider == nil ? nil : Comparison()
        let images = entries.map(\.file) + (divider == nil ? [] : ["comparison.png"])
        try await StudioArchive.write(to: url, replacingExisting: overwrite, files: images + ["shots.json"],
                                      validate: validate) { index in
            if index == images.count { return try JSONEncoder().encode(entries) }
            await progress(index)
            let image: CGImage
            if let divider, let comparison, index == snapshots.count {
                let (a, b) = try await comparison.images()
                let bounds = CGRect(x: 0, y: 0, width: a.width, height: a.height)
                guard let ctx = CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: a.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw ViewportPNG.Failure.encode
                }
                ctx.draw(b, in: bounds)
                ctx.clip(to: CGRect(x: 0, y: 0, width: (bounds.width * divider).rounded(), height: bounds.height))
                ctx.setBlendMode(.copy)
                ctx.draw(a, in: bounds)
                guard let combined = ctx.makeImage() else { throw ViewportPNG.Failure.encode }
                image = combined
            } else {
                image = try await ViewportPNG.image(snapshots[index], resolution: resolution)
                await comparison?.retain(image)
            }
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
                throw ViewportPNG.Failure.encode
            }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { throw ViewportPNG.Failure.encode }
            return data as Data
        }
    }
}

@MainActor
final class StudioBatchJob {
    let id = UUID()
    var task: Task<Void, Never>?
    var state = "running"
    var result: MacCadMCP.Object = [:]

    var receipt: MacCadMCP.Object {
        result.merging(["jobID": id.uuidString, "state": state]) { _, value in value }
    }
}

extension MacCadMCP {
    static let shotTool = tool("studio_batch", "Render saved Studio views in order for each configuration, or the current model. Absolute ZIP with PNGs and shots.json. For exactly two shots optionally include comparison.png with the first shot on the left up to divider (0–1). Use background for a cancellable job and poll studio_batch_job.",
                               ["revision": integer, "viewIDs": strings, "configurationIDs": strings, "path": string,
                                "resolution": choice(["hd", "uhd"]), "divider": number, "overwrite": boolean, "background": boolean],
                               requiring: ["revision", "viewIDs", "path"])

    static let shotJobTool = tool("studio_batch_job", "Inspect or cancel the latest background shot list for this document. Poll until completed, canceled or failed.",
                                  ["jobID": string, "action": choice(["status", "cancel"])], requiring: ["jobID", "action"])

    func studioBatchJob(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let id: UUID = try args.required("jobID")
        guard let job = doc.studioBatchJob, job.id == id else { throw MCPFailure("No matching shot list for this document.") }
        if try args.required("action") as String == "cancel", let task = job.task {
            job.state = "canceling"
            task.cancel()
        }
        return job.receipt
    }

    func studioBatch(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        guard doc.studioBatchJob?.task == nil else { throw MCPFailure("Wait for the current shot list or cancel it first.") }
        try requireRevision(args, in: doc)
        guard try args.optional("background") == true else { return try await writeShots(args, in: window) }
        let job = StudioBatchJob()
        doc.studioBatchJob = job
        job.task = Task { @MainActor in
            defer { job.task = nil }
            do {
                try Task.checkCancellation()
                job.result = try await writeShots(args, in: window)
                job.state = "completed"
            } catch {
                job.state = Task.isCancelled ? "canceled" : "failed"
                job.result = ["message": error.localizedDescription]
            }
        }
        return job.receipt
    }

    private func writeShots(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        let url = try args.path(extensions: ["zip"])
        let resolution = try args.choice("resolution", as: ViewportPNG.Resolution.self) ?? .hd
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let divider: Double? = try args.optional("divider")
        var files: [String] = []
        try await withModelExportTicket(in: window) { ticket in
            let shots = try await StudioShots.prepare(doc, views: args.required("viewIDs"),
                                                      variants: args.optional("configurationIDs") ?? [])
            try await shots.write(to: url, resolution: resolution, divider: divider, overwrite: overwrite,
                                  validate: { try Task.checkCancellation(); try ticket.validate() })
            files = shots.entries.map(\.file)
        }
        return ["path": url.path, "shots": files, "comparison": divider != nil, "revision": revision]
    }
}

struct StudioShotSheet: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var selectedViews = Set<CADID>()
    @State private var configurations = Set<CADID>()
    @State private var resolution = ViewportPNG.Resolution.hd
    @State private var divider = 0.5
    @State private var preview: (CGImage, CGImage)?
    @State private var status = ""
    @State private var task: Task<Void, Never>?
    private var views: [SavedCameraView] { document.part.package.manifest.savedCameraViews.filter { $0.pose.studio != nil } }
    private var count: Int { selectedViews.count * max(1, configurations.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Studio Shot List", systemImage: "photo.stack").font(.title2.bold())
            Text("Render each saved camera and lighting setup across the selected configurations. Leave configurations empty for the current model.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top) {
                GroupBox("Studio views") {
                    ScrollView {
                        if views.isEmpty { Text("Save a view in Photo Studio first.").foregroundStyle(.secondary) }
                        ForEach(views) { view in item(view.name, view.id, $selectedViews) }
                    }
                }
                GroupBox("Configurations") {
                    ScrollView {
                        if document.productConfigurations.isEmpty { Text("Current model").foregroundStyle(.secondary) }
                        ForEach(document.productConfigurations) { variant in item(variant.name, variant.id, $configurations) }
                    }
                }
            }.frame(height: preview == nil ? 160 : 96).disabled(task != nil)
            if let (a, b) = preview {
                ZStack(alignment: .leading) {
                    Image(decorative: b, scale: 1).resizable()
                    Image(decorative: a, scale: 1).resizable()
                        .mask(alignment: .leading) { Rectangle().frame(width: 448 * divider) }
                    Rectangle().fill(.white).frame(width: 1).shadow(radius: 1).offset(x: 448 * divider)
                }.frame(width: 448, height: 252).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { divider = min(1, max(0, $0.location.x / 448)) })
                    .frame(maxWidth: .infinity)
                Slider(value: $divider, in: 0...1) { Text("Comparison split") }
                    .help("The divider position is included in comparison.png.")
            }
            HStack {
                Picker("Resolution", selection: $resolution) {
                    Text("HD").tag(ViewportPNG.Resolution.hd)
                    Text("4K").tag(ViewportPNG.Resolution.uhd)
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Button("Compare Two") { run(to: nil) }.disabled(count != 2 || task != nil)
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(task == nil ? "Close" : "Cancel") {
                    if let task { task.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Export \(count) Shots…") {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.zip]
                    panel.nameFieldStringValue = "Studio Shots.zip"
                    if panel.runModal() == .OK, let url = panel.url { run(to: url) }
                }.buttonStyle(.borderedProminent).disabled(task != nil || !(1...32).contains(count) || configurations.count > 8)
            }
        }.padding(20).frame(width: 600)
            .onDisappear { task?.cancel() }
            .onReceive(document.$part.dropFirst()) { _ in task?.cancel(); preview = nil }
    }

    private func item(_ label: String, _ id: CADID, _ selection: Binding<Set<CADID>>) -> some View {
        Toggle(label, isOn: Binding(get: { selection.wrappedValue.contains(id) }, set: { on in
            if on { selection.wrappedValue.insert(id) } else { selection.wrappedValue.remove(id) }
            preview = nil
            status = count > 32 || configurations.count > 8 ? "Choose up to 32 shots and eight configurations." : ""
        })).toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func run(to url: URL?) {
        let overwrite = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let split = preview == nil ? nil : divider
        status = "Preparing shots…"
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let shots = try await StudioShots.prepare(document, views: views.map(\.id).filter(selectedViews.contains),
                    variants: document.productConfigurations.map(\.id).filter(configurations.contains))
                if let url {
                    try await shots.write(to: url, resolution: resolution, divider: split, overwrite: overwrite,
                                          validate: { try Task.checkCancellation() }) { index in
                        status = index == shots.entries.count ? "Composing comparison…" : "Rendering \(shots.entries[index].view)…"
                    }
                    status = "Saved \(url.lastPathComponent)"
                } else {
                    let images = try await shots.pair(.hd)
                    try Task.checkCancellation()
                    preview = images
                    status = shots.entries.map { [$0.configuration, $0.view].compactMap { $0 }.joined(separator: " · ") }.joined(separator: "  /  ")
                }
            } catch { status = Task.isCancelled ? "Canceled" : error.localizedDescription }
        }
    }
}
