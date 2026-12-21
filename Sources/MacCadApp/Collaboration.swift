import Combine
import Foundation
import MacCadCore
import MacCadSketch

/// One session per participating document. Only local UI changes authority.
/// An MCP request can refer to an existing pin but cannot choose its targets.
@MainActor final class Collaboration: ObservableObject {
    typealias Object = MCPServer.Object
    enum Permission: String, CaseIterable { case observe, review, autonomous }
    enum State: String {
        case queued, seen, replied, proposed, accepted, dismissed, superseded, stale
        var isOpen: Bool { self == .queued || self == .seen || self == .proposed }
    }
    struct Dimension: Equatable {
        let value: Double, unit: String, current: Double?
        init(value: Double, unit: String, current: Double? = nil) {
            self.value = value; self.unit = unit; self.current = current
        }
        var object: Object {
            var data: Object = ["value": value, "unit": unit]
            data["current"] = current
            return data
        }
    }
    // An area is visual context only. It never enters the pin store or grants authority.
    struct Area {
        let id = UUID().uuidString
        let frame: CollaborationFrame
        let mark: CollaborationFrame.Mark
        let candidates: [CollaborationFrame.Hit]
        var suggestedIndex: Int?
        var suggestion: CollaborationFrame.Hit? { suggestedIndex.map { candidates[$0] } }
        @MainActor var object: Object {
            var data: Object = ["state": "area", "areaID": id, "frame": frame.object, "marks": [mark.object],
             "targets": [Object](), "candidateNames": candidates.map(\.name),
             "guidance": "Approximate area only. Discuss the region. Candidate names are hints, not selections. Ask the designer to pin specific parts before editing."]
            if let suggestedIndex { data["suggestedCandidate"] = suggestedIndex + 1 }
            return data
        }
    }
    struct Pin: Identifiable {
        let id: String, frame: CollaborationFrame
        let targets: [CollaborationFrame.Hit], marks: [CollaborationFrame.Mark]
        @MainActor var object: Object {
            let numbered = targets.enumerated().map { index, hit in
                var target = hit.object
                target["number"] = index + 1
                if let size = frame.dimensions(of: hit) { target["bodySizeMM"] = [size.x, size.y, size.z] }
                target["appearance"] = frame.part.package.manifest.bodies.first { $0.id == hit.bodyID }?.appearance.rawValue
                return target
            }
            return ["id": id, "pinID": id, "frame": frame.object, "targets": numbered, "marks": marks.map(\.object)]
        }
    }
    struct Request: Identifiable {
        let id, pinID, text: String
        let revision: UInt64, dimension: Dimension?, supersedes: String?
        let targetIDs: Set<CADID>, evidence: Object
        fileprivate(set) var state: State = .queued
        fileprivate(set) var cursor = 0
        fileprivate(set) var reply, proposalID, summary: String?
        fileprivate(set) var proposedRevision: UInt64?
        fileprivate(set) var checks: [Object] = []
        var object: Object {
            var data = evidence
            data["id"] = id; data["requestID"] = id; data["state"] = state.rawValue
            data["cursor"] = cursor; data["text"] = text; data["revision"] = revision
            data["dimension"] = dimension?.object; data["supersedes"] = supersedes
            data["reply"] = reply; data["proposalID"] = proposalID
            data["summary"] = summary; data["proposedRevision"] = proposedRevision
            data["checks"] = checks
            return data
        }
    }

    // Only a local control can switch between normal automation and protected review.
    @Published private(set) var following: Bool
    @Published private(set) var readMarkID: String?
    var markID: String? { pointer?.id ?? area?.id }
    func markRead(_ id: String?) {
        if let id, id == markID, readMarkID != id { readMarkID = id }
    }
    func beginReview() {
        guard following else { return }
        permission = .review
        following = false
        onChange?()
    }
    func resumeFollowing() throws {
        guard connected, !paused, activeRequestID == nil, !requests.contains(where: { $0.state.isOpen }),
              pointerID == nil, area == nil else { throw MCPFailure("Clear marks and finish the current review first.") }
        permission = .review
        allowedBodies = []
        allowedOperations = []
        following = true
        onChange?()
    }

    @Published private(set) var pins: [Pin] = []
    // The pointer is ephemeral. A request keeps its own immutable evidence.
    // Never fall back to pins.last, the editor selection or an earlier mark.
    @Published private(set) var pointerID: String?
    @Published private var markedArea: Area?
    var area: Area? {
        guard connected, let markedArea, let part = document?.part,
              markedArea.frame.evaluation == part.evaluationID,
              markedArea.frame.revision == part.package.manifest.revision else { return nil }
        return markedArea
    }

    func indicateArea(frame: CollaborationFrame, mark: CollaborationFrame.Mark,
                      candidates: [CollaborationFrame.Hit]) throws {
        let doc = try live()
        guard mark.kind == .circle, mark.points.count >= 3,
              frame.evaluation == doc.part.evaluationID, frame.revision == doc.part.package.manifest.revision
        else { throw MCPFailure("Draw a loop on the current model.") }
        retireMark()
        markedArea = Area(frame: frame, mark: mark, candidates: candidates)
        onChange?()
    }
    var pointer: Pin? {
        guard connected, let pointerID, let doc = document,
              let pin = pins.first(where: { $0.id == pointerID }), valid(pin, in: doc.part) else { return nil }
        return pin
    }

    // A question mark is a visual suggestion, never a pin or an edit scope.
    func suggest(in id: String, candidate: Int) throws {
        guard let area, area.id == id, readMarkID == id, !paused,
              candidate > 0, candidate <= area.candidates.count,
              !area.candidates[candidate - 1].confirmed else {
            throw MCPFailure("Read the current area and choose one candidate number, starting at 1.")
        }
        markedArea?.suggestedIndex = candidate - 1
        onChange?()
    }

    func dismissSuggestion() {
        markedArea?.suggestedIndex = nil
        onChange?()
    }

    private func retireMark() {
        if let id = pointerID, !requests.contains(where: { $0.pinID == id && $0.state.isOpen }) {
            pins.removeAll { $0.id == id }
        }
        markedArea = nil
        pointerID = nil
        readMarkID = nil
    }

    func clearPointer() {
        guard pointerID != nil || markedArea != nil else { return }
        retireMark()
        onChange?()
    }

    @Published private(set) var requests: [Request] = []
    @Published private(set) var connected = true
    @Published var permission: Permission = .review { didSet { if oldValue != permission { revoke() } } }
    @Published var paused = false { didSet { if paused != oldValue { revoke() } } }
    @Published var allowedBodies = Set<CADID>() { didSet { if oldValue != allowedBodies { revoke() } } }
    @Published var allowedOperations = Set<String>() { didSet { if oldValue != allowedOperations { revoke() } } }
    @Published private(set) var activeRequestID: String?
    @Published private(set) var lightingPreview: ModelLighting?
    private(set) var cursor = 0
    var pendingRequests: Int { requests.filter { $0.state == .queued }.count }
    var onChange: (() -> Void)?
    private weak var document: SceneDocument?
    private let namespace = UUID().uuidString.prefix(8)
    private var pinSequence = 0
    private var subscriptions = Set<AnyCancellable>()
    private var planID: UUID?
    private var originalLighting: ModelLighting?
    private var originalLight: LiveLight?
    private var proposedLight: LiveLight?
    @Published private(set) var showingLight = false
    var comparingLight: Bool { lightingPreview != nil || proposedLight != nil }
    private var previewRevision: UInt64?
    private var previewEvaluation: UUID?
    private var permittedApply: UUID?
    private var epoch = 0
    private var operations: [String: (Data, Request)] = [:]

    init(document: SceneDocument, following: Bool = false) {
        self.following = following
        self.document = document
        // @Published emits on willSet. Read the committed value on the next turn.
        document.$part.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.refreshRequests() }
        }.store(in: &subscriptions)
        document.$modelingPlan.dropFirst().sink { [weak self] status in
            guard status?.isActive != true else { return }
            Task { @MainActor in self?.refreshRequests() }
        }.store(in: &subscriptions)
    }

    private func live() throws -> SceneDocument {
        guard connected, let document else { throw MCPFailure("This collaboration session has ended.") }
        return document
    }

    @discardableResult
    func pin(frame: CollaborationFrame, targets: [CollaborationFrame.Hit], marks: [CollaborationFrame.Mark] = []) throws -> Pin {
        let doc = try live()
        guard frame.part.package.manifest.documentId == doc.part.package.manifest.documentId,
              frame.evaluation == doc.part.evaluationID, frame.revision == doc.part.package.manifest.revision,
              (1...16).contains(targets.count), targets.allSatisfy({ $0.confirmed && frame.contains($0.pick.version) })
        else { throw MCPFailure("Confirm 1–16 visible targets on a current frame.") }
        pinSequence += 1
        let pin = Pin(id: "P\(pinSequence)-\(namespace)", frame: frame, targets: targets, marks: marks)
        retireMark()
        guard pins.count < 16 else { throw MCPFailure("Finish a pending request before capturing another frame.") }
        pins.append(pin)
        markedArea = nil
        pointerID = pin.id
        onChange?()
        return pin
    }

    private func replay(_ operationID: String, _ arguments: Object) throws -> (Data, Request?) {
        guard (1...128).contains(operationID.utf8.count), !operationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPFailure("Supply a nonempty operation ID of at most 128 bytes.")
        }
        let key = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        guard let previous = operations[operationID] else { return (key, nil) }
        guard key == previous.0 else { throw MCPFailure("This operation ID was already used for a different action.") }
        return (key, previous.1)
    }

    private func index(_ id: String) throws -> Int {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Unknown request in this document.") }
        return i
    }

    @discardableResult
    private func publish(_ updated: Request) -> Request {
        var item = updated
        cursor += 1; item.cursor = cursor
        if let i = requests.firstIndex(where: { $0.id == item.id }) { requests[i] = item }
        else { requests.append(item) }
        if pointerID == item.pinID { retireMark() }
        if !item.state.isOpen && !requests.contains(where: { $0.state.isOpen && $0.pinID == item.pinID }) {
            pins.removeAll { $0.id == item.pinID }
        }
        onChange?()
        return item
    }

    @discardableResult
    func send(pinID: String, text: String, operationID: String, supersedes: String? = nil, dimension: Dimension? = nil) throws -> Request {
        let doc = try live()
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...4096).contains(note.utf8.count) else { throw MCPFailure("Send 1–4096 UTF-8 bytes of text.") }
        if let dimension {
            guard dimension.value.isFinite, dimension.current?.isFinite != false,
                  ["mm", "cm", "in", "deg"].contains(dimension.unit) else {
                throw MCPFailure("Specify a finite dimension with units mm, cm, in or deg.")
            }
        }
        var arguments: Object = ["send": note, "pinID": pinID]
        arguments["dimension"] = dimension?.object; arguments["supersedes"] = supersedes
        let (key, prior) = try replay(operationID, arguments)
        if let prior { return prior }
        guard area == nil else {
            throw MCPFailure("The circle marks an area only. Ask the designer to confirm specific parts first.")
        }
        // Retry was handled above. Only an existing request can reuse its own
        // captured evidence after the designer clears or replaces a mark.
        let revising = supersedes.map { id in requests.contains { $0.id == id && $0.pinID == pinID && $0.state.isOpen } } ?? false
        guard (pointerID == pinID || revising), let pin = pins.first(where: { $0.id == pinID }), valid(pin, in: doc.part) else {
            throw MCPFailure("This pin is missing, expired or stale. Ask the designer for a new pin.")
        }
        guard requests.count < 512 else { throw MCPFailure("Reconnect to start a fresh request history.") }
        let previous = try supersedes.map { try index($0) }
        if let previous, !requests[previous].state.isOpen { throw MCPFailure("Only an open request can be superseded.") }
        let item = Request(id: "R\(requests.count + 1)-\(namespace)", pinID: pinID, text: note, revision: pin.frame.revision,
                           dimension: dimension, supersedes: supersedes, targetIDs: Set(pin.targets.map(\.bodyID)), evidence: pin.object)
        let sent = publish(item)
        if let previous { close(previous, as: .superseded) }
        operations[operationID] = (key, sent)
        return sent
    }

    // A client can request a change of light without inventing a body selection.
    // This scope carries zero geometry authority, including for nested plan steps.
    func viewRequest(text: String, operationID: String) throws -> Request {
        let doc = try live()
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (key, prior) = try replay(operationID, ["view": note])
        if let prior { return prior }
        guard (1...4096).contains(note.utf8.count), requests.count < 512 else {
            throw MCPFailure("Supply a short instruction in a live session.")
        }
        let item = Request(id: "R\(requests.count + 1)-\(namespace)", pinID: "View", text: note,
                           revision: doc.part.package.manifest.revision, dimension: nil, supersedes: nil,
                           targetIDs: [], evidence: ["scope": "view", "targets": [Object](), "marks": [Object](),
                                                   "evaluationID": doc.part.evaluationID.uuidString])
        let sent = publish(item)
        operations[operationID] = (key, sent)
        return sent
    }

    @discardableResult
    func acknowledge(_ id: String) throws -> Request {
        _ = try live()
        var request = requests[try index(id)]
        guard request.state == .queued else { return request }
        request.state = .seen
        return publish(request)
    }

    // Progress belongs to the current turn. Only a final answer closes the request.
    func reportProgress(_ id: String, text: String) throws -> Request {
        _ = try live()
        var item = requests[try index(id)]
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard item.state == .seen, (1...256).contains(note.utf8.count) else {
            throw MCPFailure("Acknowledge the open request and provide a short progress message.")
        }
        if item.summary == note { return item }
        item.summary = note
        return publish(item)
    }

    @discardableResult
    func reply(_ id: String, text: String, operationID: String) throws -> Request {
        _ = try live()
        let (key, prior) = try replay(operationID, ["reply": text, "request": id])
        if let prior { return prior }
        var request = requests[try index(id)]
        guard request.state == .seen, activeRequestID != id,
              (1...8192).contains(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count) else {
            throw MCPFailure("Acknowledge an open request before replying with 1–8192 UTF-8 bytes.")
        }
        request.state = .replied; request.summary = nil; request.reply = text
        let result = publish(request)
        operations[operationID] = (key, result)
        return result
    }

    private func close(_ index: Int, as state: State, reason: String? = nil) {
        var item = requests[index]
        if activeRequestID == item.id { clearPreview() }
        item.state = state; item.proposalID = nil
        if let reason { item.summary = reason }
        publish(item)
    }

    func dismiss(_ id: String) throws {
        let i = try index(id)
        guard requests[i].state.isOpen else { throw MCPFailure("The request is already closed.") }
        close(i, as: .dismissed)
    }

    func disconnect() {
        guard connected else { return }
        connected = false
        clearPreview()
        for i in requests.indices where requests[i].state.isOpen { close(i, as: .dismissed) }
        pointerID = nil; markedArea = nil; pins.removeAll(); subscriptions.removeAll(); onChange = nil
    }

    // HIST-04. A mesh point is never a substitute for a producer reference.
    // Metadata-only changes and incremental rebuilds retain untouched solids.
    // When exact identity is lost, fail closed and ask for a fresh pin.
    private func valid(_ pin: Pin, in part: PartEvaluation) -> Bool {
        let source = pin.frame.part
        guard source.package.manifest.documentId == part.package.manifest.documentId else { return false }
        return pin.targets.allSatisfy { hit in
            let id = hit.bodyID, version = hit.pick.version
            guard hit.confirmed, part.active[id] == version,
                  let before = source.assembledBody(version), let after = part.assembledBody(version),
                  before.scene.solid === after.scene.solid,
                  source.package.manifest.bodies.first(where: { $0.id == id }) == part.package.manifest.bodies.first(where: { $0.id == id })
            else { return false }
            return true
        }
    }

    func refreshRequests() {
        guard connected, let doc = document else { return }
        if (pointerID != nil && pointer == nil) || (markedArea != nil && area == nil) { clearPointer() }
        for i in requests.indices where requests[i].state.isOpen {
            let item = requests[i]
            let unchanged = item.targetIDs.isEmpty
                ? (item.evidence["evaluationID"] as? String) == doc.part.evaluationID.uuidString && item.revision == doc.part.package.manifest.revision
                : pins.first(where: { $0.id == item.pinID }).map { valid($0, in: doc.part) } == true
            guard unchanged else {
                close(i, as: .stale, reason: "The pinned target changed. Pin the current geometry again.")
                continue
            }
            if item.id == activeRequestID && (!current(in: doc) || (planID != nil && doc.modelingPlan?.isActive != true)) {
                invalidate("Preview invalidated. Prepare a fresh comparison and checks.")
            }
        }
    }

    private func current(in doc: SceneDocument) -> Bool {
        previewRevision == doc.part.package.manifest.revision && previewEvaluation == doc.part.evaluationID
    }

    private func revoke() {
        invalidate(paused ? "Paused by the designer. Prepare a new preview after resuming." : "Permission changed. Prepare a new preview.")
        onChange?()
    }

    private func invalidate(_ reason: String) {
        let id = activeRequestID
        clearPreview()
        guard let id, let i = requests.firstIndex(where: { $0.id == id && $0.state.isOpen }) else { return }
        var item = requests[i]
        item.state = .seen; item.proposalID = nil; item.proposedRevision = nil
        item.summary = reason; item.checks = []
        publish(item)
    }

    private func clearPreview() {
        epoch += 1
        let previous = planID
        planID = nil; activeRequestID = nil; permittedApply = nil
        previewRevision = nil; previewEvaluation = nil
        if let previous { try? document?.cancelModelingPlan(id: previous) }
        if let originalLighting, document?.modelLighting == lightingPreview { document?.modelLighting = originalLighting }
        if let originalLight, document?.liveLight == proposedLight { document?.liveLight = originalLight }
        originalLight = nil; proposedLight = nil; showingLight = false
        lightingPreview = nil; originalLighting = nil
    }

    func showLighting(_ proposed: Bool) {
        guard comparingLight else { return }
        if let value = proposed ? lightingPreview : originalLighting { document?.modelLighting = value }
        if let value = proposed ? proposedLight : originalLight { document?.liveLight = value }
        showingLight = proposed
    }

    private func ensureAuthority() throws {
        guard connected, !paused, permission != .observe else {
            throw MCPFailure(paused ? "Paused by the designer." : "A local designer must enable editing.")
        }
    }

    /// Shared by the document toolbar and MCP. A prepared plan cannot be
    /// applied by guessing the ID or taking a different path to the button.
    func checkApply(_ id: UUID) throws {
        if following && connected && !paused { return }
        try ensureAuthority()
        guard id == planID, permittedApply == id, let document, current(in: document) else {
            throw MCPFailure("Wait for the designer to accept this exact proposal.")
        }
    }

    private func start(_ doc: SceneDocument, requestID: String?, revision: UInt64) throws -> Int {
        try Task.checkCancellation()
        try ensureAuthority()
        guard activeRequestID == nil, planID == nil, doc.modelingPlan?.isActive != true else {
            throw MCPFailure("Finish the current proposal before starting another.")
        }
        guard doc.part.package.manifest.revision == revision else { throw MCPFailure("Read the current revision and propose again.") }
        epoch += 1; activeRequestID = requestID
        previewRevision = revision; previewEvaluation = doc.part.evaluationID
        return epoch
    }

    private func prepared(_ doc: SceneDocument, token: Int) throws {
        try Task.checkCancellation()
        try ensureAuthority()
        guard token == epoch, current(in: doc), let planID, doc.modelingPlan?.id == planID,
              doc.modelingPlan?.phase == .ready else { throw MCPFailure("This preview is no longer current.") }
    }

    private func plan(_ objects: [Object], allowed: Set<CADID>, in doc: SceneDocument,
                      independent: Bool) throws -> MacCadModelingPlan {
        let steps = objects.map { step in
            var value = step
            if let name = step["command"] as? String, !name.hasPrefix("maccad_") { value["command"] = "maccad_" + name }
            return value
        }
        let plan = try MacCadModelingPlan(label: activeRequestID ?? "Autonomous edit", objects: steps)
        let manifest = doc.part.package.manifest
        var usage: [String: ParameterUsage]?
        for step in plan.steps {
            let short = String(step.command.rawValue.dropFirst("maccad_".count))
            guard !independent || allowedOperations.contains(short) else { throw MCPFailure("Operation outside the autonomous scope.") }
            guard step.beforeFeatureID == nil else { throw MCPFailure("Historical insertion requires the full editor.") }
            let args = MacCadMCP.Arguments(values: step.arguments)
            var ids = Set<CADID>()
            switch step.command {
            case .setBody, .scaleBody, .moveBody:
                let body: CADID = try args.required("body")
                ids.insert(body)
                let extras: [CADID] = try args.optional("additionalBodies") ?? []
                ids.formUnion(extras)
            case .setExtrusionDepth, .editFeature:
                let id: CADID = try args.required("featureID")
                guard let feature = manifest.features.first(where: { $0.id == id }),
                      !feature.outputs.isEmpty, step.command != .editFeature || step.arguments["action"] as? String == "replace" else {
                    throw MCPFailure("Replace a feature of the permitted bodies.")
                }
                ids.formUnion(feature.outputs.map(\.bodyId))
            case .editParameter:
                guard step.arguments["action"] as? String == "set" else { throw MCPFailure("Set an existing parameter value.") }
                let parameter: CADID? = try args.optional("parameterID")
                let name = parameter.flatMap { manifest.parameterName(for: $0) } ?? (step.arguments["name"] as? String)
                if usage == nil { usage = try manifest.parameterUsage() }
                guard let name, let dependencies = usage?[name] else { throw MCPFailure("Choose a parameter driving the selected part.") }
                let features = Set(dependencies.features.map(\.id))
                for feature in manifest.features where features.contains(feature.id) {
                    ids.formUnion(feature.outputs.map(\.bodyId))
                }
                guard !ids.isEmpty else { throw MCPFailure("This parameter has no confirmed body.") }
                ids.formUnion(dependencies.drawings.map(\.id))
            default:
                throw MCPFailure("Collaborate supports set_body, move_body, scale_body, set_extrusion_depth, edit_feature and edit_parameter.")
            }
            guard ids.isSubset(of: allowed) else { throw MCPFailure("Confirm all affected bodies before changing them.") }
        }
        return plan
    }

    /// Validate the realized geometry as well as the declared inputs. In
    /// particular a shared driver can change a completely different body.
    private func prepare(_ steps: [Object], allowed: Set<CADID>, revision: UInt64, in doc: SceneDocument,
                         token: Int, server: MacCadMCP) async throws -> [DesignComparison.Change] {
        let before = doc.part
        let plan = try plan(steps, allowed: allowed, in: doc, independent: activeRequestID == nil)
        try server.beginPlan(plan, in: doc, revision: revision)
        planID = doc.modelingPlan?.id
        while token == epoch && doc.modelingPlan?.phase == .preparing {
            try await Task.sleep(for: .milliseconds(15))
        }
        if token == epoch, let issue = doc.modelingPlan?.issue { throw MCPFailure(issue) }
        try prepared(doc, token: token)
        guard let candidate = doc.confirmation?.result else { throw MCPFailure("No geometry preview available.") }
        let review = try await DesignComparison.build(before, candidate, false)
        try prepared(doc, token: token)
        let extra = try MacCadMCP.unexpected(review, allowed: Array(allowed), before: before, after: candidate)
        let outsideBefore = before.package.manifest.bodies.filter { !allowed.contains($0.id) }
        let outsideAfter = candidate.package.manifest.bodies.filter { !allowed.contains($0.id) }
        guard extra.isEmpty, outsideBefore == outsideAfter else {
            let names = extra.prefix(4).map(\.name).joined(separator: ", ")
            throw MCPFailure("Confirm additional affected bodies before editing. \(names)")
        }
        guard !review.report.changes.isEmpty, review.report.diagnostics.isEmpty else {
            throw MCPFailure(review.report.diagnostics.first ?? "The plan has no visible effect on the confirmed targets.")
        }
        return review.report.changes
    }

    @discardableResult
    func propose(_ id: String, revision: UInt64, steps: [Object], lighting: ModelLighting? = nil,
                 warmth: Double? = nil, exposureEV: Double? = nil,
                 operationID: String, server: MacCadMCP) async throws -> Request {
        let doc = try live()
        var payload: Object = ["propose": id, "revision": revision, "steps": steps]
        payload["lighting"] = lighting?.rawValue
        payload["warmth"] = warmth; payload["exposureEV"] = exposureEV
        let (key, prior) = try replay(operationID, payload)
        if let prior { return prior }
        refreshRequests()
        let item = requests[try index(id)]
        guard item.state == .seen else { throw MCPFailure("Propose only for an acknowledged, current request.") }
        if item.targetIDs.isEmpty && (!steps.isEmpty || (lighting == nil && warmth == nil && exposureEV == nil)) {
            throw MCPFailure("A view request can only preview lighting. Point to geometry before editing a part.")
        }
        let token = try start(doc, requestID: id, revision: revision)
        do {
            var result = item
            if lighting != nil || warmth != nil || exposureEV != nil {
                guard steps.isEmpty, doc.canLightModel || doc.effectiveStudioSettings != nil else {
                    throw MCPFailure("Preview lighting separately on the solid model or in Photo Studio.")
                }
                if warmth != nil || exposureEV != nil {
                    guard lighting == nil, doc.canAdjustLiveLight, (-100...100).contains(warmth ?? 0),
                          (-2...2).contains(exposureEV ?? 0) else {
                        throw MCPFailure("Use warmth from −100 to 100 and exposureEV from −2 to 2 without a preset.")
                    }
                    originalLight = doc.liveLight
                    let grade = LiveLight(warmth: warmth ?? doc.liveLight.warmth, exposureEV: exposureEV ?? doc.liveLight.exposureEV)
                    proposedLight = grade
                    result.summary = String(format: "Warmth %+.0f · Exposure %+.2f EV", grade.warmth, grade.exposureEV)
                } else if let lighting {
                    originalLight = doc.liveLight
                    if doc.effectiveStudioSettings != nil {
                        guard lighting != .classic else { throw MCPFailure("Classic requires model lighting.") }
                        proposedLight = LiveLight(warmth: lighting == .midnight ? -65 : lighting == .amber ? 65 : 0,
                                                  exposureEV: lighting == .daylight ? 0.35 : 0)
                        result.summary = "Studio tint · \(lighting.title)"
                    } else {
                        originalLighting = doc.modelLighting; lightingPreview = lighting
                        proposedLight = LiveLight()
                        result.summary = "Model lighting · \(lighting.title)"
                    }
                }
                showLighting(true)
                result.checks = [["name": "Lighting available", "status": "pass"]]
            } else {
                let changes = try await prepare(steps, allowed: item.targetIDs, revision: revision, in: doc, token: token, server: server)
                let finalBodies = doc.confirmation?.result.package.manifest.bodies ?? []
                result.summary = changes.map { change in
                    let reasons = change.reasons.map { reason in
                        guard reason == "Finish", let finish = finalBodies.first(where: { $0.id == change.id })?.appearance else {
                            return reason
                        }
                        return finish.displayName
                    }
                    return "\(change.name) · \(reasons.joined(separator: ", "))"
                }.joined(separator: " / ")
                result.checks = [["name": "Rebuild", "status": "pass"], ["name": "Target scope", "status": "pass",
                    "bodyIDs": changes.map { $0.id.description }]]
                if item.targetIDs.count == 2, let pin = pins.first(where: { $0.id == item.pinID }),
                   let candidate = doc.confirmation?.result {
                    let measurements = try? await measure(pin, in: candidate, document: doc)
                    try prepared(doc, token: token)
                    var check: Object = measurements ?? ["status": "unavailable", "note": "No solid measurement available."]
                    check["name"] = "Proposed fit"
                    result.checks.append(check)
                }
            }
            result.state = .proposed; result.proposedRevision = revision
            result.proposalID = planID?.uuidString ?? UUID().uuidString
            let response = publish(result)
            operations[operationID] = (key, response)
            return response
        } catch {
            if epoch == token { clearPreview() }
            throw error
        }
    }

    private func commit(_ doc: SceneDocument, id: UUID) throws {
        permittedApply = id
        defer { permittedApply = nil }
        try doc.applyModelingPlan(id: id)
    }

    private var acceptedChange: (id: String, revision: UInt64, light: LiveLight?, lighting: ModelLighting?)?

    func canUndoAccepted(_ id: String) -> Bool {
        guard let change = acceptedChange, let document, id == change.id,
              change.revision == document.part.package.manifest.revision, activeRequestID == nil else { return false }
        return change.light != nil || document.canUndo
    }

    func undoAccepted(_ id: String) throws {
        let doc = try live()
        guard canUndoAccepted(id), let change = acceptedChange else {
            throw MCPFailure("The document changed after this review.")
        }
        if let light = change.light {
            if let lighting = change.lighting { doc.modelLighting = lighting }
            doc.liveLight = light
        } else {
            doc.undo()
        }
        acceptedChange = nil
    }

    func accept(_ proposalID: String) throws {
        let doc = try live()
        try ensureAuthority(); refreshRequests()
        guard let id = activeRequestID, current(in: doc) else { throw MCPFailure("Prepare a fresh proposal before accepting.") }
        let i = try index(id)
        guard requests[i].state == .proposed, requests[i].proposalID == proposalID else {
            throw MCPFailure("Only the proposal currently displayed can be accepted.")
        }
        let light = originalLight, lighting = originalLighting
        if let planID {
            try prepared(doc, token: epoch)
            try commit(doc, id: planID)
        } else if comparingLight, lightingPreview != nil ? doc.canLightModel : doc.canAdjustLiveLight {
            showLighting(true)
            originalLighting = nil; originalLight = nil
        } else { throw MCPFailure("This lighting proposal is no longer available.") }
        acceptedChange = (id, doc.part.package.manifest.revision, light, lighting)
        close(i, as: .accepted)
    }

    private var permittedIndependentBodies: Set<CADID> {
        allowedBodies.subtracting(requests.filter { $0.state.isOpen }.flatMap(\.targetIDs))
    }

    func autonomous(steps: [Object], revision: UInt64, server: MacCadMCP) async throws -> Object {
        let doc = try live()
        refreshRequests()
        let scope = permittedIndependentBodies
        guard permission == .autonomous, !scope.isEmpty else { throw MCPFailure("No unreserved autonomous targets.") }
        let token = try start(doc, requestID: nil, revision: revision)
        defer { if epoch == token { clearPreview() } }
        let changes = try await prepare(steps, allowed: scope, revision: revision, in: doc, token: token, server: server)
        guard let planID, permission == .autonomous, scope.isSubset(of: permittedIndependentBodies) else {
            throw MCPFailure("The autonomous scope changed while preparing this edit.")
        }
        try commit(doc, id: planID)
        return ["revision": doc.part.package.manifest.revision, "bodyIDs": changes.map { $0.id.description }]
    }

    func fit(_ id: String) async throws -> Object {
        let doc = try live()
        refreshRequests()
        let item = requests[try index(id)]
        guard item.state.isOpen, let pin = pins.first(where: { $0.id == item.pinID }), item.targetIDs.count == 2 else {
            throw MCPFailure("Pin two distinct bodies for a clearance check.")
        }
        let measurement = try await measure(pin, in: pin.frame.part, document: doc)
        refreshRequests()
        guard requests[try index(id)].state.isOpen else { throw MCPFailure("The request closed during measurement.") }
        return measurement
    }

    private func measure(_ pin: Pin, in part: PartEvaluation, document doc: SceneDocument) async throws -> Object {
        func positioned(_ target: CADID) async throws -> Solid {
            guard let version = part.active[target], let body = part.assembledBody(version) else {
                throw MCPFailure("No solid at this pin.")
            }
            if let pose = pin.frame.transforms[target] { return try await doc.geometry.transform(body.scene.solid, by: pose) }
            return body.scene.solid
        }
        guard let first = pin.targets.first?.bodyID, let second = pin.targets.first(where: { $0.bodyID != first })?.bodyID else {
            throw MCPFailure("Pin two distinct bodies for a clearance check.")
        }
        let a = try await positioned(first)
        let b = try await positioned(second)
        let result = try await doc.geometry.clearance(between: a, and: b, includeOverlapMesh: false)
        return ["status": result.overlapVolume > 0 ? "fail" : "unavailable",
                "distanceMM": result.distance, "overlapMM3": result.overlapVolume,
                "bodyIDs": [first.description, second.description],
                "note": "Nominal solids at the pinned pose. No tolerance limits supplied. Clearance alone cannot establish fit."]
    }
}
