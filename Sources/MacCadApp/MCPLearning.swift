import AppKit
import ImageIO

extension MacCadMCP {
    static let helpTool = Tool("maccad_help", """
        Search offline Help using query, read an article by article ID, or get context for a document. Set image:true for a PNG.
        Use show with page welcome, help, gallery or tours to open the native window, close to dismiss it, preferences to read or set showOnLaunch.
        """, ["action": choice(["search", "read", "context", "show", "close", "preferences"]),
              "query": string, "article": string, "document": string, "image": boolean,
              "page": choice(["welcome", "help", "gallery", "tours"]), "showOnLaunch": boolean], requiring: ["action"])

    static let examplesTool = Tool("maccad_examples", """
        List bundled examples with optional query, tag, difficulty and zero-based offset (default 20 per page).
        Read one by numeric example ID with optional image:true, show its gallery page, open an untitled copy, teach its exercise,
        or copy the whole project to a new subfolder in an absolute directory. open and teach return model.id and status.
        """, ["action": choice(["list", "read", "show", "open", "teach", "copy"]), "example": integer,
              "query": string, "difficulty": choice(LearningGallery.difficulties), "tag": string, "offset": integer,
              "limit": ["type": "integer", "minimum": 1, "maximum": 100] as Object,
              "directory": string, "image": boolean], requiring: ["action"])

    static let tourTool = Tool("maccad_tour", """
        List guided tours, read steps, start a new practice copy or resume by tour ID. For a live document use status, back, next,
        skip, jump (provide a one-based step), follow (take the suggested detour, back returns to returnStep), pause, resume, restart or exit. Only perform runs the offered operation.
        It requires document and current revision. Poll status after each operation. Use the indicated MCP tools for studies and file exports.
        Exit hides guidance and keeps edits. Step numbers start at 1.
        """, ["action": choice(["list", "read", "start", "resume", "status", "back", "next", "skip", "jump", "follow",
                               "pause", "exit", "restart", "perform"]),
              "tour": choice(LearningTour.allCases.map(\.rawValue)), "document": string, "revision": integer, "step": integer],
              requiring: ["action"])

    // An inspection-only session can read lessons without changing preferences,
    // starting commands, creating documents or writing files.
    static func inspectionLearningTool(_ tool: Tool) -> Tool? {
        let actions: [String]
        switch tool.name {
        case "maccad_help": actions = ["search", "read", "context"]
        case "maccad_examples": actions = ["list", "read"]
        case "maccad_tour": actions = ["list", "read", "status"]
        default: return nil
        }
        var fields = tool.properties
        fields["action"] = choice(actions)
        fields["directory"] = nil
        fields["revision"] = nil
        fields["step"] = nil
        fields["page"] = nil
        fields["showOnLaunch"] = nil
        return Tool(tool.name, "Inspect offline learning resources. Available actions include " + actions.joined(separator: ", ") + ".",
                    fields, requiring: ["action"], readOnly: true)
    }

    private func learningWindow(_ args: Arguments) throws -> DocumentWindow {
        let handle: String = try args.required("document")
        guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else {
            throw MCPFailure("Unknown practice window. List open documents again.")
        }
        return window
    }

    private func learningImage(_ url: URL?) throws -> Data {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
              ] as CFDictionary),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MCPFailure("This illustration is unavailable.")
        }
        return png
    }

    private func learningObject(_ item: some Encodable) throws -> Object {
        guard let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? Object else {
            throw MCPFailure("Unable to read this entry.")
        }
        return value
    }

    func helpCall(_ args: Arguments, pngs: inout [Data]) throws -> Object {
        let center = application.learning
        let action: String = try args.required("action")
        let query: String = try args.optional("query") ?? ""
        let article: LearningHelpArticle
        var suggestion: String?
        switch action {
        case "search":
            let rows: [Object] = LearningHelp.search(query).map {
                ["id": $0.id, "title": $0.title, "category": $0.category, "summary": $0.summary]
            }
            return ["articles": rows, "total": rows.count]
        case "context":
            let window = try learningWindow(args)
            article = window.currentHelpArticle
            if let message = window.sceneDocument.error ?? window.sceneDocument.inputIssue?.message {
                suggestion = LearningHelp.suggestion(article, for: message)
            }
        case "read":
            guard let item = LearningHelp.article(try args.required("article")) else { throw MCPFailure("Unknown Help article.") }
            article = item
        case "preferences":
            if let value: Bool = try args.optional("showOnLaunch") {
                LearningCenter.preferences.set(value, forKey: LearningCenter.launchKey)
            }
            return ["showOnLaunch": LearningCenter.shouldWelcome(), "visible": center.window != nil]
        case "show":
            let page: String = try args.optional("page") ?? "help"
            let pages: [String: LearningCenter.Page] = ["welcome": .welcome, "tours": .tours, "gallery": .gallery, "help": .help]
            guard let section = pages[page] else { throw MCPFailure("Choose welcome, tours, gallery or help.") }
            let id: String? = try args.optional("article")
            if let id, LearningHelp.article(id) == nil { throw MCPFailure("Unknown Help article.") }
            center.show(section, query: id == nil ? query : "", article: id)
            return ["page": page, "visible": true]
        case "close":
            center.close()
            return ["visible": false]
        default: throw MCPFailure("Unknown Help action.")
        }
        if try args.optional("image") == true {
            pngs.append(try learningImage(Bundle.main.url(forResource: article.illustration, withExtension: nil, subdirectory: "HelpMedia")))
        }
        var result: Object = ["article": try learningObject(article)]
        result["suggestion"] = suggestion
        return result
    }

    func examplesCall(_ args: Arguments, pngs: inout [Data]) async throws -> Object {
        let action: String = try args.required("action")
        let gallery = LearningGallery.shared
        if action == "list" {
            let hits = try gallery.search(args.optional("query") ?? "", difficulty: args.optional("difficulty"), tag: args.optional("tag"))
            let offset: Int = try args.optional("offset") ?? 0
            let limit: Int = try args.optional("limit") ?? 20
            guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and limit 1–100.") }
            let rows: [Object] = hits.dropFirst(offset).prefix(limit).map {
                ["id": $0.id, "title": $0.title, "difficulty": $0.difficulty, "tags": $0.tags, "bodyCount": $0.bodyCount]
            }
            return ["examples": rows, "total": hits.count, "tags": gallery.tags, "offset": offset,
                    "featured": LearningGallery.featured.filter { id in hits.contains { $0.id == id } }]
        }
        guard let item = gallery.example(try args.required("example")) else { throw MCPFailure("Unknown example number.") }
        switch action {
        case "read":
            if try args.optional("image") == true { pngs.append(try learningImage(gallery.thumbnailURL(item))) }
            return ["example": try learningObject(item)]
        case "copy":
            let path: String = try args.required("directory")
            var folder: ObjCBool = false
            guard path.hasPrefix("/"), !path.contains("\0"), FileManager.default.fileExists(atPath: path, isDirectory: &folder),
                  folder.boolValue else { throw MCPFailure("Choose an existing absolute folder for the project.") }
            let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            let saved = try await Task.detached { try gallery.makeCopy(item, in: directory) }.value
            return ["path": saved.path]
        case "show":
            application.learning.show(.gallery, example: item.id)
            return ["example": item.id, "visible": true]
        case "open", "teach":
            let window = try await application.openLearning(example: item, teach: action == "teach")
            return learningReceipt(window)
        default: throw MCPFailure("Unknown gallery action.")
        }
    }

    private func learningReceipt(_ window: DocumentWindow) -> Object {
        var status = LearningTours.shared.status(in: window.sceneDocument)
        if case .tour(let session) = LearningTours.shared.content(in: window.sceneDocument) {
            status["tools"] = session.step.relatedTools
            if session.step.requiresToolInputs {
                status["actionTitle"] = nil
                status["useToolsDirectly"] = true
            }
        }
        return ["model": compactSummary(window), "status": status]
    }

    func tourCall(_ args: Arguments) async throws -> Object {
        let action: String = try args.required("action")
        let tours = LearningTours.shared
        func overview(_ tour: LearningTour) -> Object {
            var row: Object = ["id": tour.rawValue, "title": tour.title, "minutes": tour.minutes, "total": tour.steps.count]
            row["example"] = tour.exampleNumber
            row["savedStep"] = tours.savedStep(for: tour).map { $0 + 1 }
            return row
        }
        if action == "list" { return ["tours": LearningTour.allCases.map(overview)] }
        if action == "read" || action == "start" || (action == "resume" && args.values["document"] == nil) {
            guard let tour = LearningTour(rawValue: try args.required("tour")) else { throw MCPFailure("Unknown tour.") }
            if action == "read" {
                let steps: [Object] = tour.steps.enumerated().map { index, step in
                    var row: Object = ["step": index + 1, "title": step.title, "instruction": step.instruction,
                                       "target": step.target, "tools": step.relatedTools]
                    row["prompt"] = step.prompt
                    return row
                }
                return ["tour": overview(tour), "steps": steps]
            }
            let window = try await application.openLearning(tour: tour, resume: action == "resume")
            return learningReceipt(window)
        }
        let window = try learningWindow(args)
        let doc = window.sceneDocument
        let hadMotor = doc.motorEditorID != nil
        if action == "perform" {
            let revision: UInt64 = try args.required("revision")
            guard revision == doc.part.package.manifest.revision, !doc.saving else {
                throw MCPFailure("Read the current practice revision before performing a step.")
            }
            if case .tour(let session) = tours.content(in: doc), session.step.requiresToolInputs {
                throw MCPFailure("Use \(session.step.relatedTools.joined(separator: ", ")) with explicit inputs for this step.")
            }
        }
        if action != "status" { try tours.control(action, in: doc, step: args.optional("step")) }
        if action == "perform", !hadMotor, doc.playbackDrive != nil { doc.automatedMotor = true }
        return learningReceipt(window)
    }
}

private extension LearningTourStep {
    // A remote client needs explicit inputs to complete these steps without a dialog.
    var requiresToolInputs: Bool {
        switch action {
        case .drawing, .render, .study, .editLinkage, .parameters, .motor, .editBlade: true
        default: false
        }
    }

    var relatedTools: [String] {
        let names: [String]
        switch action {
        case .plate(.extrude): names = ["extrude"]
        case .plate(.blueprint), .plate(.section), .section: names = ["set_view"]
        case .plate: names = ["create_sketch_geometry", "get_sketch"]
        case .view: names = ["saved_view"]
        case .body, .feature: names = ["get_model", "select"]
        case .parameters: names = ["list_parameters", "edit_parameter", "review_changes", "apply_plan"]
        case .editBlade: names = ["surface"]
        case .cycle, .bump: names = ["suspension"]
        case .runLinkage, .pauseLinkage, .closeLinkage, .editLinkage: names = ["linkage"]
        case .play, .pose, .motor: names = ["motor"]
        case .studio, .metallic, .cinema: names = ["studio"]
        case .render: names = ["export_image"]
        case .drawing: names = ["shop_drawing"]
        case .study: names = ["structural"]
        }
        return names.map { "maccad_" + $0 }
    }
}
