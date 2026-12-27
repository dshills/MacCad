import AppKit
import MacCadCore
import MacCadPersistence

/// SCR-05. Each job uses an isolated evaluation and writes to a new subfolder.
@MainActor struct ScriptBatch {
    struct Row: Encodable {
        let file, message: String
        let success: Bool
        let outputs: [String]
    }
    static let formats = ["step", "stl", "pdf", "png", "report"]
    let directory: URL
    let requested: [String]

    init(_ files: [URL], _ destination: URL, _ formats: [String]) throws {
        guard (1...32).contains(files.count), files.allSatisfy({ $0.pathExtension.lowercased() == "maccad" }),
              !formats.isEmpty, Set(formats).isSubset(of: Self.formats), Set(formats).count == formats.count else {
            throw MCPFailure("Choose 1–32 MacCad packages and unique output formats.")
        }
        let parent = destination.resolvingSymlinksInPath().standardizedFileURL
        guard !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix(".maccad") }) else {
            throw MCPFailure("Choose an output folder outside a MacCad package.")
        }
        requested = formats
        directory = parent.appendingPathComponent("MacCad Batch \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    static func picture(_ part: PartEvaluation) async throws -> Data {
        let bodies = part.visibleAssembledBodies
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let pose = part.package.manifest.savedCameraViews.first?.pose
        let start = pose.map { Camera(savedPose: $0) } ?? Camera()
        guard let camera = start.framedForHD(bodies, offsets: [:], section: nil, fill: 0.92) else {
            throw MCPFailure("Show a solid for the image.")
        }
        let frame = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: camera)
        let image = try await ViewportPNG.image(frame, resolution: .viewport)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ViewportPNG.Failure.encode
        }
        return data
    }

    func process(_ file: URL, index: Int, using geometry: GeometryService) async -> Row {
        let title = file.deletingPathExtension().lastPathComponent
        var outputs: [String] = []
        do {
            let package = try await NativePackage.open(file)
            let part = try await PartHistory(evaluator: PartEvaluator(geometry: geometry)).prepareOpen(package)
            if let issue = part.rebuildIssues.first { throw MCPFailure(issue) }
            let visible = part.visibleAssembledBodies
            guard !visible.isEmpty else { throw MCPFailure("No visible solids.") }
            let records = Dictionary(uniqueKeysWithValues: package.manifest.bodies.map { ($0.id, $0) })
            let bodies = visible.map { GeometryService.ExchangeBody(solid: $0.scene.solid, name: records[$0.id]?.name ?? title, rgba: $0.rgba) }
            let folder = directory.appendingPathComponent("\(index + 1) \(title)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            var result = "\(bodies.count) visible bodies"
            for format in requested {
                try Task.checkCancellation()
                let url = folder.appendingPathComponent(title).appendingPathExtension(format == "report" ? "json" : format)
                switch format {
                case "step": try await geometry.writeVerifiedSTEPExchange(bodies, to: url)
                case "stl": try await geometry.writeSTL(bodies, to: url, quality: .standard)
                case "pdf":
                    let settings = package.manifest.assemblyDrawing ?? AssemblyDrawingSettings()
                    let drawing = try await AssemblyDrawing.prepare(for: part, geometry: geometry, settings: settings)
                    let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(settings, title: title) }
                    try pdf.data.write(to: url, options: .withoutOverwriting)
                case "png": try await Self.picture(part).write(to: url, options: .withoutOverwriting)
                default:
                    var report: [String: Any] = ["visibleBodies": bodies.count, "activeBodies": part.active.count,
                        "visibleVolumeMM3": visible.reduce(0.0) { $0 + $1.scene.properties.volume }]
                    var clearance = "Single body"
                    if part.active.count > 1 {
                        let survey = try await AssemblyInterference.survey(in: part, involving: Set(part.active.keys), using: geometry)
                        report["complete"] = survey.report.isComplete
                        report["overlaps"] = survey.report.overlaps.count
                        report["probes"] = survey.probes
                        clearance = !survey.report.isComplete ? "Incomplete check" : (survey.report.hasViolation ? "Interference" : "Clear")
                    }
                    report["assembly"] = clearance
                    result += " · " + clearance
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .withoutOverwriting)
                }
                outputs.append(url.path)
            }
            return Row(file: file.path, message: result, success: true, outputs: outputs)
        } catch { return Row(file: file.path, message: error.localizedDescription, success: false, outputs: outputs) }
    }
}
