import Foundation
import MacCadCore

extension MacCadMCP {
    static var scriptStudioTool: Tool {
        tool("script_studio", """
        Python Script Studio. Use status to read installed Python paths, controls and tools. Use interpreter with a listed python path to switch, document for saved source, load with name for a new generator, or preview with source or numeric values [{name,value}] and optional stopLine. Preview evaluates a bounded Python subset with no file access. Inspect status, errorLine, log, source lines, report and optional before/after images. Apply only the current completed reviewID. Cancel discards the preview. Install/remove named local tools explicitly. Use record then stop around supported committed edits to obtain editable Python. Study a driver at several samples without committing. Batch checks and exports saved packages to a fresh folder inside an absolute destination.
        """, ["revision": integer, "action": choice(["status","list","interpreter","document","load","preview","apply","cancel","install","remove","record","stop","study","batch"]),
              "source": string, "python": string, "name": string, "reviewID": string, "replace": boolean, "includeImage": boolean,
              "stopLine": intMin(1), "driver": string, "samples": array(number, min: 1, max: 12, unique: true),
              "values": array(modelingObject(["name":string, "value":number], requiring:["name","value"]), max:128),
              "files": array(string, min:1, max:32), "destination":string,
              "formats": array(choice(ScriptBatch.formats), min:1, unique:true)], requiring:["revision","action"])
    }

    func scriptStudio(_ args: Arguments, in doc: SceneDocument) async throws -> (Object,[Data]) {
        try requireRevision(args, in: doc)
        let action: String = try args.required("action")
        let fields: [String:[String]] = [
            "preview":["source","values","stopLine","includeImage"], "study":["source","values","driver","samples"],
            "interpreter":["python"], "apply":["reviewID"], "load":["name"], "install":["name","source","replace"],
            "remove":["name"], "batch":["files","destination","formats"]]
        try args.requireKeys(Set(["document","revision","action"] + (fields[action] ?? [])), "Unexpected argument for \(action).")
        let studio = action == "document" ? ScriptStudio(document: doc) : doc.mcpScriptStudio ?? ScriptStudio(document: doc)
        doc.mcpScriptStudio = studio
        guard !studio.busy || action == "cancel" else { throw MCPFailure("Wait for the script to finish.") }
        if let source: String = try args.optional("source") {
            guard source.utf8.count <= 131072 else { throw MCPFailure("Use at most 128 KiB of source.") }
            studio.invalidate(); studio.source = source; studio.values = [:]; studio.controls = []
        }
        if args.has("values") {
            var values: [String: Double] = [:]
            for item in try args.array("values") {
                guard let row = item as? Object, let key = row["name"] as? String, let value = row["value"] as? Double,
                      values.updateValue(value, forKey: key) == nil else { throw MCPFailure("Supply each control once.") }
            }
            studio.invalidate(); studio.values = values
        }
        var output: Object = [:], pictures: [Data] = []
        switch action {
        case "status", "document", "list": break
        case "interpreter": try studio.selectPython(args.required("python"))
        case "load": try studio.load(args.required("name"))
        case "install": try studio.install(args.required("name"), replace: args.optional("replace") ?? false)
        case "remove": try studio.remove(args.required("name"))
        case "preview":
            await studio.preview(stopLine: try args.optional("stopLine"), images: try args.optional("includeImage") ?? false)
            pictures = [studio.before, studio.after].compactMap { $0 }
            output["lines"] = studio.featureLines
            if let report = studio.report { output["report"] = try json(report) }
        case "apply":
            guard let id = studio.reviewID, id == (try args.required("reviewID") as UUID) else {
                throw MCPFailure("Preview the script and use its current reviewID.")
            }
            try studio.apply()
        case "record": try studio.startRecording()
        case "stop": try studio.stopRecording()
        case "cancel": studio.cancel()
        case "study":
            let driver: String = try args.required("driver"), samples: [Double] = try args.required("samples")
            let original = studio.values
            var rows: [Object] = []
            for value in samples {
                try Task.checkCancellation()
                try requireRevision(args, in: doc)
                studio.values[driver] = value
                await studio.preview(images: false)
                var row: Object = ["value": value, "status":studio.status, "valid":false]
                if let summary = studio.report?.current, studio.controls.contains(where: { $0.name == driver && $0.value == value }) {
                    row["valid"] = true; row["summary"] = try json(summary)
                }
                rows.append(row)
            }
            studio.invalidate(); studio.values = original; studio.controls = []
            output["samples"] = rows
        case "batch":
            func path(_ text: String) throws -> URL {
                guard text.hasPrefix("/"), !text.contains("\0") else { throw MCPFailure("Use absolute local paths.") }
                return URL(fileURLWithPath: text)
            }
            let files: [String] = try args.required("files")
            await studio.batch(files: try files.map(path), destination: try path(args.required("destination")), formats: try args.required("formats"))
            guard !studio.rows.isEmpty else { throw MCPFailure(studio.automationResult) }
            output["results"] = try json(studio.rows)
        default: throw MCPFailure("Unknown Script Studio action.")
        }
        if ["document","load","stop"].contains(action) { output["source"] = studio.source }
        output["revision"] = doc.part.package.manifest.revision
        output["status"] = studio.status
        output["python"] = studio.python
        output["pythonVersion"] = studio.version
        output["interpreters"] = studio.interpreters
        output["tools"] = studio.tools
        output["title"] = studio.title
        output["values"] = studio.values
        output["controls"] = try json(studio.controls)
        output["recording"] = studio.recording
        output["log"] = studio.log
        output["canApply"] = studio.canApply
        output["reviewID"] = studio.reviewID?.uuidString
        output["errorLine"] = studio.errorLine
        output["stoppedLine"] = studio.stoppedLine
        return (output, pictures)
    }
}
