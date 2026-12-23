import AppKit
import MacCadCore

extension MacCadMCP {
    // The native editor is the only authority for a pin, scope changes and Accept.
    private static let requestTools: [Tool] = [
        tool("get_pointer", "Read the designer’s current marks. For area, inspect the image with includeImage and discuss the region only. Never treat candidate names as selected parts. For pointing, use only numbered targets and the returned pinID with request_from_selection. For empty, ask the designer to point.",
             ["includeImage": boolean], readOnly: true),
        tool("request_for_view", "Start a view-only lighting request from chat without a pin. Acknowledge, then propose warmth, exposureEV or lighting. Cannot change geometry.",
             ["text": string, "operationID": string], requiring: ["text","operationID"]),
        tool("request_from_selection", "Send the designer's words with the exact frozen pinID from get_pointer. An area cannot authorize edits. Retry with the same operationID.",
             ["pinID": string, "text": string, "operationID": string, "supersedes": string,
              "dimension": modelingObject(["value": number, "current": number, "unit": choice(["mm","cm","in","deg"])],
                                          requiring: ["value","unit"])], requiring: ["pinID","text","operationID"]),
        tool("list_requests", "Read the document's request queue and current authority. Pass after from the last cursor for changes. Reading does not acknowledge.",
             ["after": integer], readOnly: true),
        tool("get_request", "Inspect a request and its confirmed targets. includeImage returns the original annotated frame while retained.",
             ["requestID": string, "includeImage": boolean], requiring: ["requestID"], readOnly: true),
        tool("acknowledge_request", "Acknowledge a queued request once before answering or proposing.", ["requestID": string], requiring: ["requestID"]),
        tool("request_progress", "Update the designer on work in progress after acknowledgment. Supply up to 256 UTF-8 bytes.",
             ["requestID": string, "text": string], requiring: ["requestID","text"]),
        tool("reply_to_request", "Record an answer to an acknowledged question. Give the answer to the designer in your AI client. MacCad displays status only. Describe missing checks as unavailable.",
             ["requestID": string, "text": string, "operationID": string], requiring: ["requestID","text","operationID"]),
        tool("check_request_fit", "Measure two confirmed targets without editing. Inspect overlap, clearance and the limits of the check.",
             ["requestID": string], requiring: ["requestID"], readOnly: true)
    ]

    static let requestNames = Set(requestTools.map(\.name)).union(["maccad_propose_for_request", "maccad_run_autonomous"])

    static func sessionTools(_ groups: Set<Toolset>) -> [Tool] {
        let standard = catalog(groups)
        guard [.preview, .interactive].contains(Application.mcpMode) else { return standard }
        var result = standard + requestTools + [livePreviewTool]
        let allowed = Set(standard.map(\.name)).intersection([
            "maccad_set_body", "maccad_move_body", "maccad_scale_body",
            "maccad_set_extrusion_depth", "maccad_edit_feature", "maccad_edit_parameter"
        ])
        var properties: Object = ["requestID": string, "operationID": string,
                                  "revision": integer, "lighting": choice(ModelLighting.self),
                                  "warmth": range(-100...100), "exposureEV": range(-2...2)]
        if !allowed.isEmpty { properties["steps"] = previewPlanTool(allowed: allowed).properties["steps"] }
        if groups != [.inspect] {
            result.append(tool("propose_for_request", "Preview confirmed edits as native modeling plan steps, or preview a lighting preset or warmth (−100 cool to 100 warm) and exposureEV (−2 to 2) in Studio or Model. Only the designer may accept. Never use apply_plan for a request.",
                               properties,
                               requiring: ["requestID","operationID","revision"]))
        }
        if let steps = properties["steps"] {
            result.append(tool("run_autonomous", "Run an independent edit only within the designer's granted bodies and operations. Use the current revision. Open request targets are reserved.",
                               ["revision": integer, "steps": steps], requiring: ["revision","steps"]))
        }
        #if DEBUG
        if harnessEnabled { result.append(testControls) }
        #endif
        return result
    }

    static func queueInfo(_ session: Collaboration, document: String) -> Object {
        ["document": document, "cursor": session.cursor, "pendingRequests": session.pendingRequests,
         "pointerIDs": session.pointerID.map { [$0] } ?? [],
         "areaIDs": session.area.map { [$0.id] } ?? [],
         "permission": session.following ? "follow" : session.permission.rawValue, "paused": session.paused,
         "allowedOperations": session.allowedOperations.sorted(), "allowedBodies": session.allowedBodies.map(\.description).sorted(),
         "requests": session.requests.map { ["requestID": $0.id, "state": $0.state.rawValue, "cursor": $0.cursor] as Object }]
    }

    func withQueue(_ result: MCPServer.ToolResult, in session: Collaboration?) -> MCPServer.ToolResult {
        var payload = result.value
        if let session {
            payload["pendingRequests"] = session.pendingRequests
            payload["paused"] = session.paused
            payload["permission"] = session.following ? "follow" : session.permission.rawValue
        } else {
            payload["pendingRequests"] = application.mcpWindows.reduce(0) { $0 + ($1.sceneDocument.collaboration?.pendingRequests ?? 0) }
        }
        return .init(value: payload, pngs: result.pngs)
    }

    // No general write tool is routed to a protected document. Mixed-action
    // commands are checked by action, including while the designer is paused.
    func authorizeInspection(_ name: String, _ values: Object, readOnly: Bool, session: Collaboration?) throws {
        let action = values["action"] as? String ?? ""
        switch name {
        case "maccad_open_document", "maccad_new_document", "maccad_list_documents": return
        case "maccad_compound_motion" where ["inspect","checkGears","checkRotors"].contains(action): return
        case "maccad_factory" where ["inspect","study","compare","contacts","collision"].contains(action): return
        case "maccad_robot_cell" where ["inspect","forward","inverse","reach","plan","check","route"].contains(action): return
        case "maccad_toolroom" where ["inspect","check"].contains(action): return
        case "maccad_saved_view" where action == "list": return
        case "maccad_help" where ["read","search","context"].contains(action): return
        case "maccad_examples" where ["list","preview"].contains(action): return
        case "maccad_close_document" where session?.pins.isEmpty == true && session?.area == nil && session?.requests.isEmpty == true: return
        case "maccad_apply_plan": throw MCPFailure("Only the designer can accept a collaboration proposal.")
        default: break
        }
        guard !readOnly else { return }
        if session?.paused == true { throw MCPFailure("Paused by the designer. Inspection and replies are still available.") }
        throw MCPFailure("Direct changes are disabled here. Use a confirmed request and propose_for_request, or run_autonomous within a local grant.")
    }

    func collaborationCall(_ name: String, _ values: Object, window: DocumentWindow,
                           session: Collaboration) async throws -> MCPServer.ToolResult? {
        let args = Arguments(values: values)
        func requestID() throws -> String { try args.required("requestID") }
        func operationID() throws -> String { try args.required("operationID") }
        var data: Object
        var pngs = [Data]()
        switch name {
        case "maccad_get_pointer":
            let doc = window.sceneDocument
            let pointer = session.pointer
            let area = session.area
            data = area?.object ?? pointer?.object ?? ["targets": [Object](), "marks": [Object]()]
            if area == nil { data["state"] = pointer == nil ? "empty" : "pointing" }
            data["revision"] = doc.part.package.manifest.revision
            data["liveLight"] = doc.liveLight.object
            data["studio"] = doc.effectiveStudioSettings != nil
            if try args.optional("includeImage") == true, let frame = area?.frame ?? pointer?.frame {
                let marks = area.map { [$0.mark] } ?? pointer?.marks ?? []
                let image = try await frame.annotatedPNG(marks: marks, hits: pointer?.targets ?? area?.suggestion.map { [$0] } ?? [])
                guard session.pointer?.id == pointer?.id, session.area?.id == area?.id, session.area?.suggestedIndex == area?.suggestedIndex else {
                    throw MCPFailure("The designer moved the pointer. Read it again.")
                }
                pngs = [image]
            }
            session.markRead(pointer?.id ?? area?.id)
        case "maccad_request_for_view":
            data = try session.viewRequest(text: args.required("text"), operationID: operationID()).object
        case "maccad_request_from_selection":
            var dimension: Collaboration.Dimension?
            if let raw = values["dimension"] as? Object {
                let d = Arguments(values: raw)
                dimension = try .init(value: d.required("value"), unit: d.required("unit"), current: d.optional("current"))
            }
            data = try session.send(pinID: args.required("pinID"), text: args.required("text"), operationID: operationID(),
                                    supersedes: args.optional("supersedes"), dimension: dimension).object
        case "maccad_list_requests":
            let after: Int = try args.optional("after") ?? 0
            data = Self.queueInfo(session, document: window.automationID)
            data["requests"] = session.requests.filter { $0.cursor > after }.map(\.object)
            data["revision"] = window.sceneDocument.part.package.manifest.revision
            data["liveLight"] = window.sceneDocument.liveLight.object
            data["studio"] = window.sceneDocument.effectiveStudioSettings != nil
        case "maccad_get_request":
            let id = try requestID()
            guard let request = session.requests.first(where: { $0.id == id }) else { throw MCPFailure("Unknown request in this document.") }
            data = request.object
            if try args.optional("includeImage") == true {
                if let pin = session.pins.first(where: { $0.id == request.pinID }) {
                    pngs = [try await pin.frame.annotatedPNG(marks: pin.marks, hits: pin.targets)]
                }
                data["imageAvailable"] = !pngs.isEmpty
            }
        case "maccad_acknowledge_request":
            data = try session.acknowledge(requestID()).object
        case "maccad_request_progress":
            data = try session.reportProgress(requestID(), text: args.required("text")).object
        case "maccad_reply_to_request":
            data = try session.reply(requestID(), text: args.required("text"), operationID: operationID()).object
        case "maccad_check_request_fit":
            data = try await session.fit(requestID())
        case "maccad_propose_for_request", "maccad_run_autonomous":
            let steps = values["steps"] as? [Object] ?? []
            let revision: UInt64 = try args.required("revision")
            if name == "maccad_propose_for_request" {
                data = try await session.propose(requestID(), revision: revision, steps: steps,
                                                  lighting: args.choice("lighting", as: ModelLighting.self),
                                                  warmth: args.optional("warmth"), exposureEV: args.optional("exposureEV"),
                                                  operationID: operationID(), server: self).object
            } else {
                data = try await session.autonomous(steps: steps, revision: revision, server: self)
            }
        #if DEBUG
        case "maccad_test_collaboration" where Self.harnessEnabled:
            data = try await fixture(args, window: window, session: session)
        #endif
        default: return nil
        }
        data["document"] = window.automationID
        return .init(value: data, pngs: pngs)
    }
}

#if DEBUG
// No MCP caller can enable this fixture in a running app. The harness launches
// a disposable, invisible Debug process and opts in before initialization.
extension MacCadMCP {
    static var harnessEnabled: Bool {
        Application.backgroundTests && Application.mcpMode == .preview &&
        ProcessInfo.processInfo.environment["MACCAD_TEST_COLLABORATION"] == "1"
    }

    static let testControls = tool("test_collaboration", "Simulate local gestures in the isolated Debug harness.",
        ["action": choice(["mark","accept","dismiss","pause","resume","undo","view","grant","inspect"]),
         "kind": choice(CollaborationFrame.Kind.self), "points": array(xy, min: 1, max: 256), "confirmed": strings,
         "requestID": string, "proposalID": string, "view": string,
         "permission": choice(Collaboration.Permission.self), "bodies": strings, "operations": strings], requiring: ["action"])

    private func fixture(_ args: Arguments, window: DocumentWindow, session: Collaboration) async throws -> Object {
        let doc = window.sceneDocument
        let action: String = try args.required("action")
        switch action {
        case "mark":
            let points: [[Double]] = try args.required("points")
            let kind = try args.choice("kind", as: CollaborationFrame.Kind.self) ?? .tap
            let mark = CollaborationFrame.Mark(kind: kind, points: points.map { CGPoint(x: $0[0], y: $0[1]) })
            let frame = try CollaborationFrame(document: doc)
            var hits = try await frame.resolve(mark)
            if kind == .circle, args.values["confirmed"] == nil {
                try session.indicateArea(frame: frame, mark: mark, candidates: hits)
                return session.area?.object ?? [:]
            }
            if let ids: [String] = try args.optional("confirmed") {
                hits = hits.filter { ids.contains($0.bodyID.description) }
                for index in hits.indices { hits[index].confirmed = true }
            }
            if hits.isEmpty || hits.contains(where: { !$0.confirmed }) { return ["candidates": hits.map(\.object)] }
            return try session.pin(frame: frame, targets: hits, marks: [mark]).object
        case "accept": try session.accept(args.required("proposalID"))
        case "dismiss": try session.dismiss(args.required("requestID"))
        case "pause": session.paused = true
        case "resume": session.paused = false
        case "undo": doc.undo()
        case "grant":
            let bodies: [String] = try args.optional("bodies") ?? []
            session.allowedBodies = Set(doc.part.active.keys.filter { bodies.contains($0.description) })
            session.allowedOperations = Set(try args.optional("operations") as [String]? ?? [])
            session.permission = try args.choice("permission", as: Collaboration.Permission.self) ?? .review
        case "view":
            let name: String = try args.required("view")
            guard let target = doc.part.package.manifest.savedCameraViews.first(where: { $0.name == name }) else {
                throw MCPFailure("Choose a saved camera.")
            }
            doc.recallCameraView(target.id)
        default: break
        }
        return ["revision": doc.part.package.manifest.revision, "lighting": doc.modelLighting.rawValue,
                "canUndo": doc.canUndo, "canBecomeKey": window.agentPreview?.canBecomeKey ?? false]
    }
}
#endif
