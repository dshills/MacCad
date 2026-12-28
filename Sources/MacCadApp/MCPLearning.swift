import AppKit
import ImageIO

extension MacCadMCP {
    static let helpTool = Tool("maccad_help", """
        Search offline Help using query, read an article by article ID, or get context for a document. Set image:true for a PNG.
        Add document to search to inspect matching native commands, menu paths, prerequisites and suggested next steps. No command is executed.
        Use show with page welcome, help, gallery or tours to open the native window, close to dismiss it, preferences to read or set showOnLaunch.
        """, ["action": choice(["search", "read", "context", "show", "close", "preferences"]), "query": string, "article": string,
              "document": string, "image": boolean, "page": choice(["welcome", "help", "gallery", "tours"]), "showOnLaunch": boolean], requiring: ["action"])

    static let examplesTool = Tool("maccad_examples", """
        List bundled examples with optional query, tag, difficulty, collection ID and zero-based offset (default 20 per page).
        Read one by numeric example ID with optional image:true, show its gallery page, open an untitled copy, teach its exercise,
        or copy the whole project to a new subfolder in an absolute directory. open and teach return model.id and status.
        """, ["action": choice(["list", "read", "show", "open", "teach", "copy"]), "example": integer, "query": string,
              "difficulty": choice(LearningGallery.difficulties), "tag": string, "collection": string, "offset": integer,
              "limit": intRange(1...100), "directory": string, "image": boolean], requiring: ["action"])

    static let tourTool = Tool("maccad_tour", """
        List guided tours, read steps, start a new practice copy or resume by tour ID. For a live document use status, back, next,
        skip, jump (provide a one-based step), follow (take the suggested detour, back returns to returnStep), pause, resume, restart or exit. Only perform runs the offered operation.
        It requires document and current revision. Poll status after each operation. Use the indicated MCP tools for studies and file exports.
        Exit hides guidance and keeps edits. Step numbers start at 1.
        """, ["action": choice(["list", "read", "start", "resume", "status", "back", "next", "skip", "jump", "follow", "pause", "exit", "restart", "perform"]),
              "tour": choice(LearningTour.self), "document": string, "revision": integer, "step": integer], requiring: ["action"])

    // An inspection-only session can read lessons without changing preferences, starting commands, creating documents or writing files.
    static func inspectionLearningTool(_ tool: Tool) -> Tool? {
        let actions: [String]
        switch tool.name {
        case "maccad_help": actions = ["search", "read", "context"]
        case "maccad_examples": actions = ["list", "read"]
        case "maccad_tour": actions = ["list", "read", "status"]
        default: return nil
        }
        var fields = tool.properties; fields["action"] = choice(actions)
        for key in ["directory", "revision", "step", "page", "showOnLaunch"] { fields[key] = nil }
        return Tool(tool.name, "Inspect offline learning resources. Available actions include " + actions.joined(separator: ", ") + ".", fields, requiring: ["action"], readOnly: true)
    }

    private func learningWindow(_ args: Arguments) throws -> DocumentWindow {
        try openWindow(for: args.required("document"), message: "Unknown practice window. List open documents again.")
    }

    private func learningImage(_ url: URL?) throws -> Data {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MCPFailure("This illustration is unavailable.")
        }
        return png
    }

    private func learningObject(_ item: some Encodable) throws -> Object {
        guard let value = try json(item) as? Object else { throw MCPFailure("Unable to read this entry.") }
        return value
    }

    func helpCall(_ args: Arguments, pngs: inout [Data]) throws -> Object {
        let center = application.learning, action: String = try args.required("action"), query: String = try args.optional("query") ?? ""
        let article: LearningHelpArticle
        var suggestion: String?
        switch action {
        case "search":
            let rows: [Object] = LearningHelp.search(query).map { ["id": $0.id, "title": $0.title, "category": $0.category, "summary": $0.summary] }
            var result: Object = ["articles": rows, "total": rows.count]
            if args.has("document") {
                let doc = try learningWindow(args).sceneDocument
                let matches = CommandSearch.Command.search(query, in: doc)
                result["suggested"] = doc.workspaceSuggestions.map(\.title)
                result["commandCount"] = matches.rows.count
                result["commands"] = matches.rows.prefix(20).map { row -> Object in
                    let tool = row.command
                    var entry: Object = ["title": tool.title, "area": tool.area.title, "available": row.prerequisite == nil]
                    if let menu = tool.menuPath { entry["menu"] = menu }
                    if let reason = row.prerequisite { entry["prerequisite"] = reason }
                    return entry
                }
            }
            return result
        case "context":
            let window = try learningWindow(args); article = window.currentHelpArticle
            if let msg = window.sceneDocument.error ?? window.sceneDocument.inputIssue?.message { suggestion = LearningHelp.suggestion(article, for: msg) }
        case "read":
            guard let item = LearningHelp.article(try args.required("article")) else { throw MCPFailure("Unknown Help article.") }
            article = item
        case "preferences":
            if let value: Bool = try args.optional("showOnLaunch") { LearningCenter.preferences.set(value, forKey: LearningCenter.launchKey) }
            return ["showOnLaunch": LearningCenter.shouldWelcome(), "visible": center.window != nil]
        case "show":
            guard Application.mcpMode == .interactive else { throw MCPFailure("Help windows need interactive mode. Use read or search.") }
            let page: String = try args.optional("page") ?? "help", pages: [String: LearningCenter.Page] = ["welcome": .welcome, "tours": .tours, "gallery": .gallery, "help": .help]
            guard let section = pages[page] else { throw MCPFailure("Choose welcome, tours, gallery or help.") }
            let id: String? = try args.optional("article")
            if let id, LearningHelp.article(id) == nil { throw MCPFailure("Unknown Help article.") }
            center.show(section, query: id == nil ? query : "", article: id)
            return ["page": page, "visible": true]
        case "close": center.close(); return ["visible": false]
        default: throw MCPFailure("Unknown Help action.")
        }
        if try args.optional("image") == true {
            pngs.append(try learningImage(Bundle.main.url(forResource: article.illustration, withExtension: nil, subdirectory: "HelpMedia")))
        }
        return Self.compact(["article": try learningObject(article), "suggestion": suggestion])
    }

    func examplesCall(_ args: Arguments, pngs: inout [Data]) async throws -> Object {
        let action: String = try args.required("action"), gallery = LearningGallery.shared
        if action == "list" {
            let collection: String? = try args.optional("collection")
            if let collection, !gallery.collections.contains(where: { $0.id == collection }) {
                throw MCPFailure("Unknown collection. Use list without a collection to see the available IDs.")
            }
            let hits = try gallery.search(args.optional("query") ?? "", difficulty: args.optional("difficulty"), tag: args.optional("tag"), collection: collection)
            let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 20
            guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and limit 1–100.") }
            return ["examples": hits.dropFirst(offset).prefix(limit).map { ["id": $0.id, "title": $0.title, "difficulty": $0.difficulty, "tags": $0.tags, "collection": $0.collection, "bodyCount": $0.bodyCount] as Object },
                    "collections": gallery.collections.map { ["id": $0.id, "title": $0.title] },
                    "total": hits.count, "tags": gallery.tags, "offset": offset, "featured": gallery.featured.filter { id in hits.contains { $0.id == id } }]
        }
        guard let item = gallery.example(try args.required("example")) else { throw MCPFailure("Unknown example number.") }
        switch action {
        case "read":
            if try args.optional("image") == true { pngs.append(try learningImage(gallery.thumbnailURL(item))) }
            return ["example": try learningObject(item)]
        case "copy":
            let path: String = try args.required("directory"); var folder: ObjCBool = false
            guard path.hasPrefix("/"), !path.contains("\0"), FileManager.default.fileExists(atPath: path, isDirectory: &folder), folder.boolValue else {
                throw MCPFailure("Choose an existing absolute folder for the project.")
            }
            let dir = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            return ["path": try await Task.detached { try gallery.makeCopy(item, in: dir) }.value.path]
        case "show":
            guard Application.mcpMode == .interactive else { throw MCPFailure("The gallery window needs interactive mode. Use list or preview.") }
            application.learning.show(.gallery, example: item.id); return ["example": item.id, "visible": true]
        case "open", "teach": return learningReceipt(try await application.openLearning(example: item, teach: action == "teach"))
        default: throw MCPFailure("Unknown gallery action.")
        }
    }

    private func learningReceipt(_ window: DocumentWindow) -> Object {
        var status = LearningTours.shared.status(in: window.sceneDocument)
        if case .tour(let session) = LearningTours.shared.content(in: window.sceneDocument) {
            status["tools"] = session.step.relatedTools
            if session.step.requiresToolInputs { status["actionTitle"] = nil; status["useToolsDirectly"] = true }
        }
        return ["model": compactSummary(window), "status": status]
    }

    func tourCall(_ args: Arguments) async throws -> Object {
        let action: String = try args.required("action"), tours = LearningTours.shared
        func overview(_ tour: LearningTour) -> Object {
            Self.compact(["id": tour.rawValue, "title": tour.title, "minutes": tour.minutes, "total": tour.steps.count,
                          "example": tour.exampleNumber, "savedStep": tours.savedStep(for: tour).map { $0 + 1 }])
        }
        if action == "list" { return ["tours": LearningTour.allCases.map(overview)] }
        if action == "read" || action == "start" || (action == "resume" && !args.has("document")) {
            guard let tour = LearningTour(rawValue: try args.required("tour")) else { throw MCPFailure("Unknown tour.") }
            if action == "read" {
                return ["tour": overview(tour), "steps": tour.steps.enumerated().map {
                    Self.compact(["step": $0 + 1, "title": $1.title, "instruction": $1.instruction, "target": $1.target, "tools": $1.relatedTools, "prompt": $1.prompt])
                }]
            }
            return learningReceipt(try await application.openLearning(tour: tour, resume: action == "resume"))
        }
        let window = try learningWindow(args), doc = window.sceneDocument, hadMotor = doc.motorEditorID != nil
        if action == "perform" {
            guard try (args.required("revision") as UInt64) == doc.part.package.manifest.revision, !doc.saving else {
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
        switch action { case .drawing, .render, .study, .editLinkage, .parameters, .motor, .editBlade: true; default: false }
    }

    var relatedTools: [String] {
        let names: [String] = switch action {
        case .plate(.extrude): ["extrude"]
        case .plate(.blueprint), .plate(.section), .section: ["set_view"]
        case .plate: ["create_sketch_geometry", "get_sketch"]
        case .view: ["saved_view"]
        case .body, .feature: ["get_model", "select"]
        case .parameters: ["list_parameters", "edit_parameter", "review_changes", "apply_plan"]
        case .editBlade: ["surface"]
        case .cycle, .bump: ["suspension"]
        case .runLinkage, .pauseLinkage, .closeLinkage, .editLinkage: ["linkage"]
        case .play, .pose, .motor: ["motor"]
        case .studio, .metallic, .cinema: ["studio"]
        case .render: ["export_image"]
        case .drawing: ["shop_drawing"]
        case .study: ["structural"]
        }
        return names.map { "maccad_" + $0 }
    }
}
