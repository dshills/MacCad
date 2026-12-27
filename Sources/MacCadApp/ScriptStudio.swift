import SwiftUI
import MacCadCore
import MacCadSketch

@MainActor final class ScriptStudio: ObservableObject {
    typealias Object = MCPServer.Object
    let interpreters = ScriptRuntime.installations
    @Published private(set) var python: String
    @Published private(set) var version: String?
    @Published var source: String
    @Published var values: [String: Double]
    @Published var status = "Review the source, then preview to build."
    @Published var busy = false
    @Published var errorLine: Int?
    @Published var controls: [ScriptControl] = []
    @Published var log: [String] = []
    @Published var before: Data?
    @Published var after: Data?
    @Published var stoppedLine: Int?
    @Published var canApply = false
    @Published var tools: [String] = []
    @Published var title = "Script Studio"
    @Published var recording: Bool
    @Published var featureLines: [String: Int] = [:]
    @Published var automationResult = ""
    @Published var previewOnOpen: Bool
    private(set) var reviewID: UUID?
    private(set) var report: DesignComparison.Report?
    private var candidate: PartHistory.Candidate?
    private var reviewed: ScriptRuntime.Input?
    private var ticket = UUID()
    private var namespace: UUID
    private weak var owner: SceneDocument?
    private var evaluationID: UUID?
    private static let plate = """
    from maccad import *

    title("Mounting plate")
    width = parameter("width", 160, 120, 240, 5, label="Width")
    count = parameter("count", 8, 4, 12, 1, label="Bolt count")
    plate = Box(width, 100, 12, radius=8, name="Plate", material="turnedAluminum")
    plate.holes(pattern=BoltCircle(count=count, diameter=72), diameter=6.5, counterbore=(11, 5))
    show(plate)
    """
    private static let builtins = ["Mounting plate", "Fabrica"]
    private static let key = "ScriptStudio.localTools.v1"
    private var library: [String: String] { UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String] ?? [:] }

    init(document: SceneDocument) {
        python = interpreters.first ?? ""
        owner = document
        let recipe = document.part.package.manifest.scriptRecipe
        namespace = recipe?.namespace ?? UUID()
        source = recipe?.source ?? Self.plate
        values = recipe?.values ?? [:]
        recording = document.workflowRecording != nil
        previewOnOpen = recipe == nil && document.workflowRecording == nil
        tools = Self.builtins + library.keys.sorted()
        if python.isEmpty { status = ScriptRuntime.missing; previewOnOpen = false }
    }

    func selectPython(_ path: String) throws {
        guard interpreters.contains(path) else { throw MCPFailure("Select an interpreter listed in status.") }
        guard path != python else { return }
        invalidate()
        python = path
        version = nil
    }

    func load(_ name: String) throws {
        let text: String
        switch name {
        case "Fabrica": text = try String(contentsOf: ScriptRuntime.resource("384-fabrica"), encoding: .utf8)
        case "Mounting plate": text = Self.plate
        default:
            guard let saved = library[name] else { throw MCPFailure("Unknown script tool.") }
            text = saved
        }
        load(source: text, title: name)
    }

    func load(source text: String, title name: String) {
        invalidate()
        namespace = UUID()
        source = text
        title = name
        controls = []; values = [:]
        status = "Preview to add this tool as a new generator."
    }

    func install(_ name: String, replace: Bool) throws {
        var saved = library
        guard !name.isEmpty, name.count <= 64, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .controlCharacters.union(.init(charactersIn: "/:"))) == nil,
              !Self.builtins.contains(name) else { throw MCPFailure("Choose a unique tool name of 1–64 characters.") }
        guard replace || saved[name] == nil else { throw MCPFailure("A tool already has that name. Confirm replacement first.") }
        guard !source.isEmpty, source.utf8.count <= 131072, saved.count < 64 || saved[name] != nil else {
            throw MCPFailure("Save up to 64 local tools with up to 128 KiB each.")
        }
        saved[name] = source
        UserDefaults.standard.set(saved, forKey: Self.key)
        tools = Self.builtins + saved.keys.sorted()
        status = "Saved \(name) in your local tools."
    }

    func remove(_ name: String) throws {
        var saved = library
        guard saved.removeValue(forKey: name) != nil else { throw MCPFailure("Choose a user-installed tool.") }
        UserDefaults.standard.set(saved, forKey: Self.key)
        tools = Self.builtins + saved.keys.sorted()
        status = "Removed \(name) from your local tools."
    }

    func startRecording() throws {
        guard let owner else { throw MCPFailure("The document was closed.") }
        try owner.startWorkflowRecording()
        invalidate()
        recording = true
    }

    func stopRecording() throws {
        guard let owner else { throw MCPFailure("The document was closed.") }
        let steps = try owner.stopWorkflowRecording()
        recording = false
        let warning = owner.workflowRecordingIssue
        let text = try ScriptRecording.python(steps)
        invalidate()
        owner.discardWorkflowRecording()
        source = text
        controls = []; values = [:]
        status = warning ?? "Recorded \(steps.count) steps. Review before replaying."
        if let warning { log = [warning] }
    }

    func cancel() {
        invalidate()
        status = "Cancelled."
    }

    func invalidate() {
        ticket = UUID()
        busy = false; canApply = false; candidate = nil; reviewed = nil; reviewID = nil
        errorLine = nil; stoppedLine = nil; featureLines = [:]; report = nil; log = []
        before = nil; after = nil
        status = "Preview to review changes."
    }

    func apply() throws {
        guard let owner, !busy, canApply, let candidate, let reviewed, reviewed.source == source,
              reviewed.values == values, evaluationID == owner.part.evaluationID else {
            throw MCPFailure("The script or model has changed. Preview it again before applying.")
        }
        try owner.commitScript(candidate)
        invalidate()
        status = "Applied in one undoable edit."
    }

    func preview(stopLine: Int? = nil, images: Bool = true) async {
        guard let owner, !recording else { return }
        invalidate()
        let token = ticket, part = owner.part
        let input = ScriptRuntime.Input(source: source, values: values, stopLine: stopLine, namespace: namespace)
        busy = true; status = "Building preview…"
        defer { if ticket == token { busy = false } }
        do {
            func check() throws {
                try Task.checkCancellation()
                guard token == ticket, input.source == source, input.values == values,
                      part.evaluationID == owner.part.evaluationID else { throw MCPFailure("The script or model changed. Preview again.") }
            }
            let data = try await ScriptRuntime.evaluate(input, python: python)
            try check()
            let result = try JSONDecoder().decode(ScriptRuntime.Output.self, from: data)
            version = result.pythonVersion
            if result.stoppedLine == nil {
                let unknown = Set(input.values.keys).subtracting(result.controls.map(\.name))
                if let key = unknown.sorted().first { throw MCPFailure("Unknown control ‘\(key)’.") }
            }
            controls = result.controls; featureLines = result.lines; stoppedLine = result.stoppedLine
            log = result.log; title = result.title
            let staged: PartHistory.Candidate
            if result.manifest.features.isEmpty {
                let object = try JSONSerialization.jsonObject(with: data) as? Object
                let commands = try operations(object ?? [:], part)
                guard !commands.isEmpty else {
                    if let line = stoppedLine { status = "Stopped at line \(line)."; return }
                    throw MCPFailure("Add geometry or a modeling command to preview a change.")
                }
                let plan = try MacCadModelingPlan(label: "Script Studio", objects: commands)
                let api = MacCadMCP(application: NSApp.delegate as? Application ?? Application())
                let component = owner.activeComponentID ?? part.package.manifest.components.first?.id
                (staged, _) = try await owner.scriptHistory.prepareModelingPlan { history in
                    try await api.execute(plan, in: history, geometry: owner.geometry, componentID: component, progress: { _ in })
                }
            } else {
                var package = part.package
                try package.manifest.regenerate(result.manifest, namespace: namespace, source: input.source, values: input.values)
                staged = try await owner.scriptHistory.prepareParameterEdit(package)
            }
            try check()
            if let feature = staged.result.package.manifest.features.first(where: { staged.result.states[$0.id]?.message != nil }) {
                errorLine = featureLines[feature.id.description]
                throw MCPFailure("\(feature.name) — \(staged.result.states[feature.id]?.message ?? "Failed to rebuild.")")
            }
            if let problem = staged.result.rebuildIssues.first { throw MCPFailure(problem) }
            let start = staged.result.package.manifest.savedCameraViews.first.map { Camera(savedPose: $0.pose) } ?? Camera()
            let comparison = try await DesignComparison.build(part, staged.result, images, startingAt: start)
            var pictures = try await comparison.pngs()
            if images && pictures.isEmpty && !staged.result.visibleAssembledBodies.isEmpty {
                pictures = [try await ScriptBatch.picture(staged.result)]
            }
            try check()
            report = comparison.report
            before = pictures.count > 1 ? pictures.first : nil
            after = pictures.last
            if let line = stoppedLine { status = "Stopped at line \(line). Continue to apply."; return }
            candidate = staged; reviewed = input; evaluationID = part.evaluationID; reviewID = UUID()
            canApply = true
            status = "\(staged.result.active.count) bodies · \(comparison.report.changes.count) changes · Ready to apply"
        } catch {
            guard token == ticket else { return }
            errorLine = (error as? ScriptRuntime.Diagnostic)?.line ?? errorLine
            status = error.localizedDescription
        }
    }

    private func operations(_ payload: Object, _ part: PartEvaluation) throws -> [Object] {
        var commands = payload["steps"] as? [Object] ?? []
        for (index, step) in commands.enumerated() {
            guard let name = step["command"] as? String,
                  let action = MacCadModelingPlan.Command(rawValue: name.hasPrefix("maccad_") ? name : "maccad_" + name),
                  ![.insertLibraryPart, .linkedInstance, .mergeSnapshot].contains(action) else {
                throw MCPFailure("Step \(index + 1) needs a local modeling command.")
            }
            commands[index]["command"] = action.rawValue
        }
        for edit in payload["edits"] as? [Object] ?? [] {
            if let name = edit["parameter"] as? String, let value = edit["value"] as? Double {
                commands.append(MacCadMCP.planStep("edit_parameter", ["action":"set", "name":name,
                    "formula":["text":String(value), "lengthUnit":"mm"]]))
            } else if let name = edit["body"] as? String, let finish = edit["finish"] as? String {
                let matches = part.package.manifest.bodies.filter { $0.name == name && part.active[$0.id] != nil }
                guard matches.count == 1, let body = matches.first else { throw MCPFailure("Choose a unique active body named \(name).") }
                commands.append(MacCadMCP.planStep("set_body", ["body":body.id.description, "appearance":finish]))
            } else { throw MCPFailure("Unknown script edit.") }
        }
        return commands
    }

    private(set) var rows: [ScriptBatch.Row] = []
    func batch(files: [URL], destination: URL, formats: [String]) async {
        guard let owner, !busy else { return }
        let token = ticket
        busy = true; rows = []; automationResult = "Preparing exports…"
        defer { if ticket == token { busy = false } }
        do {
            let run = try ScriptBatch(files, destination, formats)
            for (index, file) in files.enumerated() {
                guard ticket == token, !Task.isCancelled else { return }
                let row = await run.process(file, index: index, using: owner.geometry)
                guard ticket == token else { return }
                rows.append(row)
                automationResult = ([run.directory.path] + rows.map { "\($0.file) · \($0.message)" }).joined(separator: "\n")
            }
        } catch { automationResult = error.localizedDescription }
    }
}
