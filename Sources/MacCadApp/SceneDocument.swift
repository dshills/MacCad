import Combine
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

@MainActor
final class SceneDocument: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let name: String
        let scene: SolidScene
    }

    struct Pick: Equatable {
        enum Kind: String, CaseIterable { case vertex = "Vertex", edge = "Edge", face = "Face" }
        let kind: Kind
        let version: BodyVersion
        let key: String
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isExporting = false
    @Published private(set) var error: String?
    @Published private(set) var exportedName: String?
    @Published private(set) var importIssues: [String] = []
    private var pendingImport: (GeometryService.STEPImport, String)?
    var validImportCount: Int { pendingImport?.0.solids.count ?? 0 }
    var selectedBodyName: String? { part.package.manifest.bodies.first { $0.id == selectedBody }?.name }
    @Published var camera = Camera()
    @Published private(set) var part: PartEvaluation
    @Published private(set) var preview: PartHistory.Candidate?
    @Published private(set) var confirmation: PartHistory.Candidate?
    @Published private(set) var sketch: SketchSession?
    @Published var selectedFeature: CADID?
    @Published var selectedBody: CADID? {
        didSet {
            measurement = nil
            measurementRequest = UUID()
            if oldValue != selectedBody { viewportGeneration = UUID() }
        }
    }
    @Published var picks: [Pick] = [] { didSet { measurement = nil; measurementRequest = UUID() } }
    @Published private(set) var measurement: String?
    private var measurementRequest = UUID()
    @Published var command: ModelCommand?
    @Published private(set) var url: URL?
    @Published private(set) var saving = false
    @Published private(set) var recoveryStatus: String?
    @Published private(set) var fileFinalizing = false
    @Published private(set) var saveConflict = false
    private(set) var saveLocationFailure: String?
    @Published private(set) var savedRevision: UInt64 = 0
    @Published private(set) var viewportGeneration = UUID()

    let geometry: GeometryService
    var qualificationPresentations: ViewportPresentations?
    weak var qualificationViewport: DrawableViewport?
    private let history: PartHistory
    private var load: Task<Void, Never>?
    private var export: Task<Void, Never>?
    private var revision = 0
    private var solveDraft: Task<Void, Never>?
    private var sketchRevision = 0
    private var previousView: (Camera, [Pick])?
    private var saveRequest: UUID?
    private var replacementToken = UUID()
    private(set) var fileGeneration: NativePackage.Generation?
    private let recovery: RecoveryStore.Session
    private var recoveryClaim: RecoveryStore.Claim?
    private var recoveryTask: Task<Void, Never>?
    private var recoveryEpoch: UInt64 = 0
    private var recoveredRevision: UInt64 = 0
    private var recoveryBlocked = false
    var recoveryTitle: String? { recoveryClaim.map { "Recovered \($0.entry.title)" } }

    init(geometry: GeometryService, recoveryRoot: URL = RecoveryStore.defaultRoot) {
        self.geometry = geometry
        history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        part = history.current
        recovery = RecoveryStore.Session(root: recoveryRoot, id: history.sessionId)
    }

    var dirty: Bool { part.package.manifest.revision != savedRevision }
    var canSave: Bool { !saving && !fileFinalizing }
    var editing: Bool { sketch != nil || command != nil || isWorking || confirmation != nil || pendingImport != nil || fileFinalizing }
    var canUndo: Bool { !editing && history.canUndo }
    var canRedo: Bool { !editing && history.canRedo }
    var unit: LengthUnit { part.package.manifest.displayLengthUnit }
    var displayPart: PartEvaluation { preview?.result ?? part }
    var selectedRecord: Feature? { part.package.manifest.features.first { $0.id == selectedFeature } }
    func report(_ failure: Error) { error = failure.localizedDescription }
    var selectedScene: SolidScene? {
        let bodies = displayPart.bodies
        return (bodies.first { $0.id == selectedBody } ?? bodies.first)?.scene
    }

    var visibleGeometry: [EvaluatedBody] {
        if preview == nil, let command, command.kind.usesEdges,
           let version = command.target, let target = part.versions[version] {
            return part.visibleBodies.filter { $0.id != target.id } + [target]
        }
        return displayPart.visibleBodies
    }

    @discardableResult
    func showBox() -> Task<Void, Never> {
        let geometry = geometry
        return replaceScene(name: "Box") {
            let solid = try await geometry.box(width: 60, depth: 40, height: 25)
            return try await geometry.scene(for: solid)
        }
    }

    enum ExchangeFormat: String { case step = "STEP", stl = "STL" }

    struct ExportScope {
        let selected: [GeometryService.ExchangeBody]
        let visible: [GeometryService.ExchangeBody]
        let problems: [String]
    }

    @discardableResult
    func openSTEP(_ url: URL) -> Task<Void, Never> {
        run { document in
            do {
                let imported = try await document.geometry.importSTEP(url)
                try Task.checkCancellation()
                if imported.skipped.isEmpty {
                    try await document.commitImport(imported, name: url.lastPathComponent)
                } else {
                    document.pendingImport = (imported, url.lastPathComponent)
                    document.importIssues = imported.skipped
                }
            } catch {
                if !(error is CancellationError) { ModelDiagnostics.failure(.stepImport, .read, .file) }
                throw error
            }
        }
    }

    func resolveImport(accept: Bool) {
        let pending = pendingImport
        pendingImport = nil
        importIssues = []
        if accept, let pending { run { try await $0.commitImport(pending.0, name: pending.1) } }
    }

    private func commitImport(_ imported: GeometryService.STEPImport, name: String) async throws {
        var records: [ImportedPart] = []
        var outputs: [FeatureOutput] = []
        var package = part.package
        for (index, item) in imported.solids.enumerated() {
            let id = CADID()
            let record = ImportedPart(bodyId: id, partKey: item.partKey, payload: CADID(),
                                      instancePath: item.instancePath, bodySlot: item.slot, sourceUnit: item.sourceUnit,
                                      millimetersPerSourceUnit: item.scale, rgba: item.rgba)
            records.append(record)
            let key = Provenance.imported(partKey: record.partKey, instancePath: record.instancePath, slot: record.bodySlot)
            outputs.append(FeatureOutput(id, .create, key))
            package.manifest.payloads.append(PayloadRecord(path: record.payloadPath, bytes: item.payload))
            package.geometry[record.payloadPath] = item.payload
            let name = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(128))
            package.manifest.bodies.append(BodyRecord(id: id, name: name.isEmpty ? "Imported Body \(index + 1)" : name))
        }
        let feature = Feature(.importSTEP(name, records), inputs: [], outputs: outputs)
        package.manifest.features.append(feature)
        let candidate = try await history.prepare(package, editing: feature.id)
        try Task.checkCancellation()
        try accept(candidate, selection: feature.id)
        fit()
    }

    func exportScope() -> ExportScope {
        let names = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.name) })
        let selected = Set(picks.map(\.version.bodyId) + [selectedBody].compactMap { $0 })
        func item(_ body: EvaluatedBody) -> GeometryService.ExchangeBody {
            .init(solid: body.scene.solid, name: names[body.id] ?? "Body", rgba: body.rgba)
        }
        let legacy: [GeometryService.ExchangeBody] = part.bodies.isEmpty && part.package.manifest.features.isEmpty
            ? entry.map { [.init(solid: $0.scene.solid, name: $0.name)] } ?? [] : []
        return ExportScope(selected: part.bodies.filter { selected.contains($0.id) }.map(item),
                           visible: part.visibleBodies.map(item) + legacy,
                           problems: part.package.manifest.features.compactMap {
                               guard let state = part.states[$0.id], state.message != nil else { return nil }
                               return "\($0.name) · \(state.title)"
                           })
    }

    @discardableResult
    func exportSTEP(to url: URL) -> Task<Void, Never>? {
        let scope = exportScope()
        return exportGeometry(scope.visible, format: .step, to: url)
    }

    @discardableResult
    func exportGeometry(_ bodies: [GeometryService.ExchangeBody], format: ExchangeFormat, to url: URL) -> Task<Void, Never>? {
        guard !bodies.isEmpty, !isExporting else { return nil }
        let geometry = geometry
        isExporting = true
        error = nil
        exportedName = nil
        let operation = Task { [weak self] in
            defer { self?.isExporting = false }
            do {
                try await STEPDestination.write(to: url) { stagedFile in
                    switch format {
                    case .step: try await geometry.writeSTEP(bodies, to: stagedFile)
                    case .stl: try await geometry.writeSTL(bodies, to: stagedFile)
                    }
                }
                self?.exportedName = url.path
            } catch is CancellationError {
                self?.exportedName = nil
            } catch {
                self?.error = error.localizedDescription
            }
        }
        export = operation
        return operation
    }

    func cancelExport() { export?.cancel() }

    func fit() {
        let bounds = visibleGeometry.map(\.scene.properties)
        if let first = bounds.first {
            let minimum = bounds.reduce(first.minimum) { simd_min($0, $1.minimum) }
            let maximum = bounds.reduce(first.maximum) { simd_max($0, $1.maximum) }
            camera.fit(minimum: minimum, maximum: maximum)
        } else if entry == nil {
            let points = part.sketches.values.flatMap { sketch in
                sketch.solution.sketch.entities.flatMap { $0.curve.points.map(sketch.frame.world) }
            }
            if let point = points.first {
                camera.fit(minimum: points.reduce(point, simd_min), maximum: points.reduce(point, simd_max))
            } else { camera.fit(minimum: nil, maximum: nil) }
        } else {
            camera.fit(minimum: entry?.scene.properties.minimum, maximum: entry?.scene.properties.maximum)
        }
    }

    func cancelLoad() {
        guard !fileFinalizing else { return }
        revision += 1
        load?.cancel()
        load = nil
        isWorking = false
    }

    func cancelOperations() {
        cancelEditing()
        export?.cancel()
        recoveryTask?.cancel()
    }

    private func replaceScene(name: String, loadScene: @escaping () async throws -> SolidScene) -> Task<Void, Never> {
        cancelLoad()
        let request = revision
        error = nil
        exportedName = nil
        isWorking = true
        let operation = Task { [weak self] in
            defer {
                if self?.revision == request { self?.isWorking = false }
            }
            do {
                let scene = try await loadScene()
                guard let self, !Task.isCancelled, self.revision == request else { return }
                self.entry = Entry(name: name, scene: scene)
                self.viewportGeneration = UUID()
                self.fit()
            } catch is CancellationError {
                // A canceled or superseded load cannot publish a scene.
            } catch {
                if self?.revision == request { self?.error = error.localizedDescription }
            }
        }
        load = operation
        return operation
    }

    @discardableResult
    func openPart(_ url: URL, replacing: Bool = false) -> Task<Void, Never> {
        run { document in
            do {
                let loaded = try await NativePackage.load(url)
                let evaluated = try await document.history.prepareOpen(loaded.package)
                try Task.checkCancellation()
                if replacing {
                    guard max(document.part.package.manifest.revision, loaded.package.manifest.revision) < UInt64.max else {
                        throw SketchError.invalid("The document revision limit has been reached.")
                    }
                    // Cleanup and publication form the final, noncancelable part of Reload.
                    document.fileFinalizing = true
                    defer { document.fileFinalizing = false }
                    try await document.clearRecovery(all: true)
                    try Task.checkCancellation()
                    try document.history.reopen(evaluated)
                } else {
                    document.history.open(evaluated)
                }
                document.closeEditor()
                document.replacementToken = UUID()
                document.fileGeneration = loaded.generation
                document.savedRevision = document.history.current.package.manifest.revision
                document.url = url
                document.saveConflict = false
                document.refresh()
                document.selectedFeature = nil
                document.selectedBody = nil
                document.fit()
            } catch {
                if !(error is CancellationError) { ModelDiagnostics.failure(.open, .read, .file) }
                throw error
            }
        }
    }

    @discardableResult
    func openCopy(_ source: PartPackage, claim: RecoveryStore.Claim? = nil) -> Task<Void, Never> {
        run { document in
            var package = source
            package.manifest.reidentify(CADID())
            package.manifest.revision = 1
            let evaluated = try await document.history.prepareOpen(package)
            try Task.checkCancellation()
            document.recoveryClaim = claim
            document.history.open(evaluated)
            document.refresh()
            document.fit()
        }
    }

    @discardableResult
    func savePart(to url: URL, asCopy: Bool = false, replacingExisting: Bool = true) -> Task<Bool, Never> {
        guard canSave else { return Task { false } }
        if asCopy, let original = self.url, original.standardizedFileURL == url.standardizedFileURL {
            error = "Choose a different location for the copy."
            return Task { false }
        }
        var captured = part.package
        let copiedID = asCopy ? CADID() : nil
        if let copiedID { captured.manifest.reidentify(copiedID) }
        let expected = self.url == url ? fileGeneration : nil
        let replacement = replacementToken
        let request = UUID()
        saveRequest = request
        saveConflict = false
        saveLocationFailure = nil
        saving = true
        error = nil
        return Task { [weak self] in
            defer {
                if let self, self.saveRequest == request {
                    self.saving = false
                    self.saveRequest = nil
                }
            }
            do {
                let expectation: NativePackage.Expectation
                if let expected { expectation = .matching(expected) }
                else if replacingExisting, let installed = try await NativePackage.observedGeneration(at: url) {
                    expectation = .matching(installed)
                } else { expectation = .absent }
                let written = try await NativePackage.save(captured, to: url, expecting: expectation)
                if let self, self.saveRequest == request, self.replacementToken == replacement {
                    let rebound = self.url != url || asCopy
                    if let copiedID {
                        self.history.reidentify(copiedID)
                        self.preview = nil
                        self.confirmation = nil
                    }
                    self.savedRevision = captured.manifest.revision
                    self.fileGeneration = written
                    self.url = url
                    if asCopy { self.refresh() }
                    do { try await self.clearRecovery(all: false) }
                    catch { self.recoveryStatus = "Saved. Recovery cleanup failed: \(error.localizedDescription)" }
                    if rebound { self.recoveredRevision = self.savedRevision }
                    self.scheduleRecovery(immediate: rebound)
                }
                return true
            } catch {
                ModelDiagnostics.failure(.save, .write, .file)
                if let self, self.replacementToken == replacement {
                    self.saveLocationFailure = Self.saveLocationMessage(for: error)
                    self.error = self.saveLocationFailure ?? error.localizedDescription
                    self.saveConflict = error is NativePackage.Conflict && !asCopy && self.url == url
                }
                return false
            }
        }
    }

    private static func saveLocationMessage(for error: Error) -> String? {
        // Foundation can wrap a POSIX failure while creating the staged package.
        var cause: NSError? = error as NSError
        for _ in 0..<8 {
            guard let failure = cause else { break }
            if failure.domain == NSCocoaErrorDomain {
                if failure.code == NSFileWriteNoPermissionError {
                    return "MacCad can’t write to this folder."
                }
                if failure.code == NSFileWriteOutOfSpaceError {
                    return "There isn’t enough space to save this document here."
                }
            } else if failure.domain == NSPOSIXErrorDomain {
                if [Int(EACCES), Int(EPERM), Int(EROFS)].contains(failure.code) { return "MacCad can’t write to this folder." }
                if failure.code == Int(ENOSPC) { return "There isn’t enough space to save this document here." }
            }
            cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    func beginCloseFinalization() -> Bool {
        guard !editing, !saving else { return false }
        fileFinalizing = true
        return true
    }

    func abortCloseFinalization() {
        fileFinalizing = false
        scheduleRecovery()
    }

    func discardRecovery() async -> Bool {
        do {
            try await clearRecovery(all: true)
            return true
        } catch {
            report(error)
            scheduleRecovery()
            return false
        }
    }

    private func clearRecovery(all: Bool) async throws {
        recoveryBlocked = true
        defer { recoveryBlocked = false }
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryEpoch += 1
        let through = all ? part.package.manifest.revision : savedRevision
        try await recovery.clear(through: through, epoch: recoveryEpoch, all: all)
        try recoveryClaim?.discard()
        recoveryClaim = nil
        recoveredRevision = max(recoveredRevision, through)
        recoveryStatus = nil
    }

    private func scheduleRecovery(immediate: Bool = false) {
        guard qualificationPresentations == nil else { return }
        guard dirty, !recoveryBlocked, recoveryTask == nil,
              part.package.manifest.revision > recoveredRevision else { return }
        let epoch = recoveryEpoch
        recoveryTask = Task { [weak self] in
            do { if !immediate { try await Task.sleep(for: .seconds(25)) } } catch { return }
            guard let self, self.recoveryEpoch == epoch else { return }
            let package = self.part.package
            do {
                try await self.recovery.snapshot(package, source: self.url, generation: self.fileGeneration, epoch: epoch)
                try Task.checkCancellation()
                guard self.recoveryEpoch == epoch else { return }
                self.recoveredRevision = package.manifest.revision
                self.recoveryStatus = "Recovery snapshot saved"
            } catch is CancellationError { return }
            catch {
                guard self.recoveryEpoch == epoch else { return }
                self.recoveryStatus = "Recovery will retry: \(error.localizedDescription)"
            }
            self.recoveryTask = nil
            self.scheduleRecovery()
        }
    }

    func beginSketch(plane: DatumPlane = .xy, onFace: Bool = false) {
        guard !editing else { return }
        if onFace, let pick = picks.last, pick.kind == .face, let support = part.versions[pick.version] {
            run { document in
                let frame = try await document.geometry.frame(of: pick.key, on: support.scene.solid)
                try Task.checkCancellation()
                document.showSketch(SketchSession(frame: frame, support: .face(pick.version, pick.key)))
            }
        } else if !onFace {
            showSketch(SketchSession(frame: SketchFrame(plane), support: .datum(plane)))
        }
    }

    func showSketch(_ session: SketchSession) {
        previousView = (camera, picks)
        sketch = session
        picks = []
        error = nil
    }

    func applySketch(_ proposed: SketchDraft, drag: SketchSolver.Drag? = nil) {
        guard let session = sketch, !isWorking else { return }
        solveDraft?.cancel()
        sketchRevision += 1
        let revision = sketchRevision
        let old = session.draft
        solveDraft = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try SketchSolver().solve(proposed, drag: drag) }
            defer { worker.cancel() }
            do {
                let solution = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard let self, self.sketchRevision == revision, !Task.isCancelled else { return }
                if solution.status.accepted {
                    self.sketch?.draft = solution.sketch
                    self.sketch?.status = solution.status
                    self.error = nil
                } else {
                    self.sketch?.draft = old
                    if drag == nil { self.error = solution.status.rawValue }
                }
            } catch {
                if self?.sketchRevision == revision && drag == nil { self?.error = error.localizedDescription }
            }
        }
    }

    func finishSketch() {
        guard let session = sketch, !isWorking else { return }
        let previous = solveDraft
        run { document in
            await previous?.value
            guard let current = document.sketch, current.id == session.id else { return }
            let feature = Feature(.sketch(SketchParameters(frame: current.frame, draft: current.draft)),
                                  inputs: [current.support], name: current.name, id: current.id, enabled: current.enabled)
            try await document.submit(feature, previewOnly: false)
        }
    }

    func canBegin(_ kind: ModelCommand.Kind) -> Bool {
        guard !editing else { return false }
        switch kind {
        case .extrude: return !part.sketches.isEmpty
        case .revolve: return part.sketches.keys.contains { !axes(in: $0).isEmpty }
        case .cut: return !part.sketches.isEmpty && !part.bodies.isEmpty
        case .boolean: return part.bodies.count >= 2
        case .chamfer, .fillet, .transform: return !part.bodies.isEmpty
        }
    }

    func axes(in profile: CADID?) -> [SketchEntity] {
        guard let profile else { return [] }
        return part.sketches[profile]?.solution.sketch.entities.filter {
            if case .line = $0.curve { return $0.construction }
            return false
        } ?? []
    }

    func beginCommand(_ kind: ModelCommand.Kind) {
        guard canBegin(kind) else { return }
        let profiles = part.package.manifest.features.filter {
            part.sketches[$0.id] != nil && (kind != .revolve || !axes(in: $0.id).isEmpty)
        }
        let profile = profiles.first { $0.id == selectedFeature } ?? profiles.last
        let target = selectedBody.flatMap { part.active[$0] } ?? part.visibleBodies.first?.version
        let tool = kind == .boolean ? part.visibleBodies.first { $0.id != target?.bodyId }?.version : nil
        let amount = kind == .revolve ? "360" : Dimensions.format(kind.usesEdges ? 1 : 8, unit: unit)
        command = ModelCommand(kind: kind, profile: profile?.id, target: target, amount: amount,
                               axis: axes(in: profile?.id).first?.id, tool: tool)
        if let target {
            command?.edges = picks.filter { $0.version == target && $0.kind == .edge }.map(\.key)
        }
        error = nil
    }

    func editSelected() {
        guard let feature = selectedRecord, !editing else { return }
        let target = feature.inputs.compactMap { if case .target(let version) = $0 { version } else { nil } }.first
        let profile = feature.inputs.compactMap { if case .profile(let id) = $0 { id } else { nil } }.first
        func editor(_ kind: ModelCommand.Kind, amount: String = "", value: Double? = nil) -> ModelCommand {
            ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: kind,
                         profile: profile, target: target, amount: amount, storedAmount: value)
        }
        switch feature.parameters {
        case .sketch(let parameters):
            guard let support = feature.inputs.first else { return }
            let solved = part.sketches[feature.id]
            showSketch(SketchSession(id: feature.id, name: feature.name, frame: solved?.frame ?? parameters.frame,
                                     support: support, draft: solved?.solution.sketch ?? parameters.draft,
                                     status: solved?.solution.status, enabled: feature.enabled))
        case .extrude(let parameters):
            command = editor(.extrude, amount: Dimensions.format(parameters.distance, unit: unit), value: parameters.distance)
            command?.mode = parameters.mode
            command?.direction = parameters.direction
        case .revolve(let parameters):
            command = editor(.revolve, amount: ModelCommand.angleText(parameters.angle), value: parameters.angle)
            command?.mode = parameters.mode
            command?.axis = parameters.axisEntityId
        case .fillet(let radius), .chamfer(let radius):
            let kind: ModelCommand.Kind = if case .fillet = feature.parameters { .fillet } else { .chamfer }
            command = editor(kind, amount: Dimensions.format(radius, unit: unit), value: radius)
            command?.edges = feature.inputs.compactMap { if case .edge(_, let key) = $0 { key } else { nil } }
        case .boolean(let operation):
            command = editor(.boolean)
            command?.operation = operation
            command?.tool = feature.inputs.compactMap { if case .tool(let version) = $0 { version } else { nil } }.first
        case .transform(let transform):
            command = editor(.transform)
            command?.storedTransform = transform
            command?.rotation = (0..<3).map { ModelCommand.angleText(transform.rotation[$0]) }
            command?.translation = (0..<3).map { Dimensions.format(transform.translation[$0], unit: unit) }
        case .importSTEP: break
        }
        viewportGeneration = UUID()
    }

    func changeCommand(_ change: (inout ModelCommand) -> Void) {
        guard var value = command, !isWorking, confirmation == nil else { return }
        change(&value)
        command = value
        preview = nil
        viewportGeneration = UUID()
    }

    func previewCommand() {
        guard let command, !isWorking else { return }
        run { document in
            try await document.submit(command.feature(unit: document.unit), previewOnly: true)
        }
    }

    func applyPreview() {
        guard let candidate = preview, !isWorking else { return }
        if !candidate.downstreamProblems.isEmpty { confirmation = candidate }
        else { commit(candidate) }
    }

    func keepChange() { if let confirmation { commit(confirmation) } }

    func cancelEditing() {
        guard !fileFinalizing else { return }
        if !editing {
            picks = []
            selectedBody = nil
            selectedFeature = nil
        }
        resolveImport(accept: false)
        cancelLoad()
        closeEditor()
        error = nil
    }

    func undo() {
        guard canUndo else { return }
        history.undo()
        refresh()
    }

    func redo() {
        guard canRedo else { return }
        history.redo()
        refresh()
    }

    func setUnits(_ unit: LengthUnit) { mutate { $0.manifest.displayLengthUnit = unit } }

    func toggleSketchVisibility(_ id: CADID) {
        let visible = part.sketchVisible(id)
        mutate { $0.manifest.sketchVisibility[id.description] = !visible }
    }

    func toggleBodyVisibility(_ id: CADID) {
        mutate { if let index = $0.manifest.bodies.firstIndex(where: { $0.id == id }) { $0.manifest.bodies[index].visible.toggle() } }
    }

    func renameSelected(_ name: String) {
        guard let feature = selectedFeature else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count) else { error = "Enter a name of 1 to 128 characters."; return }
        mutate { if let index = $0.manifest.features.firstIndex(where: { $0.id == feature }) { $0.manifest.features[index].name = trimmed } }
    }

    func toggleSuppressed() {
        guard let feature = selectedRecord else { return }
        mutate(affecting: feature.enabled ? feature.id : nil) {
            if let index = $0.manifest.features.firstIndex(where: { $0.id == feature.id }) {
                $0.manifest.features[index].enabled.toggle()
            }
        }
    }

    func deleteSelected() {
        guard let feature = selectedRecord else { return }
        let created = Set(feature.outputs.filter { $0.disposition == .create }.map(\.bodyId))
        mutate(affecting: feature.id) {
            $0.manifest.features.removeAll { $0.id == feature.id }
            $0.manifest.bodies.removeAll { created.contains($0.id) }
            $0.manifest.sketchVisibility[feature.id.description] = nil
            if case .importSTEP(_, let parts) = feature.parameters {
                let paths = Set(parts.map(\.payloadPath))
                $0.manifest.payloads.removeAll { paths.contains($0.path) }
                for path in paths { $0.geometry[path] = nil }
            }
        }
    }

    func selectBody(_ id: CADID) {
        guard part.active[id] != nil else { return }
        picks = []
        selectedBody = id
    }

    func select(_ pick: Pick?, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, !isWorking, preview == nil, sketch == nil else { return }
        if let pick {
            selectedBody = pick.version.bodyId
            guard !pick.key.isEmpty else {
                error = "This subshape has no unique persistent reference. Select a different one."
                return
            }
            if command?.kind.usesEdges == true, command?.target == pick.version, pick.kind == .edge {
                changeCommand { value in
                    if additive, let index = value.edges.firstIndex(of: pick.key) { value.edges.remove(at: index) }
                    else if additive { value.edges.append(pick.key) }
                    else { value.edges = [pick.key] }
                }
            }
        }
        if let pick, additive {
            if let index = picks.firstIndex(of: pick) { picks.remove(at: index) } else { picks.append(pick) }
        } else {
            picks = pick.map { [$0] } ?? []
            if pick == nil { selectedBody = nil; selectedFeature = nil }
        }
    }

    func measure() {
        guard !editing else { return }
        let selection = picks
        let request = UUID()
        measurementRequest = request
        let unit = unit
        let geometry = geometry
        let versions = part.versions
        let body = selectedBody.flatMap { part.active[$0] }.flatMap { versions[$0] }
        Task { [weak self] in
            do {
                let result: (Double, Int, String)
                if selection.isEmpty, let body {
                    result = (body.scene.properties.volume, 3, "Volume")
                } else if selection.count == 1, let pick = selection.first, pick.kind != .vertex,
                          let solid = versions[pick.version]?.scene.solid {
                    let edge = pick.kind == .edge
                    let (amount, _) = try await geometry.measure(solid, key: pick.key, kind: edge ? .length : .area)
                    result = (amount, edge ? 1 : 2, edge ? "Length" : "Area")
                } else if selection.count == 2, selection.allSatisfy({ $0.kind == .vertex }),
                          let first = versions[selection[0].version]?.scene.solid,
                          let last = versions[selection[1].version]?.scene.solid {
                    let (_, a) = try await geometry.measure(first, key: selection[0].key, kind: .vertex)
                    let (_, b) = try await geometry.measure(last, key: selection[1].key, kind: .vertex)
                    result = (simd_distance(a, b), 1, "Distance")
                } else {
                    throw SketchError.invalid("Select a body, one edge, one face, or two vertices.")
                }
                guard let self, self.measurementRequest == request else { return }
                let amount = result.0 / pow(unit.multiplier, Double(result.1))
                let suffix = ["", "", "²", "³"][result.1]
                self.measurement = "\(result.2) \(amount.formatted(.number.precision(.fractionLength(0...6)))) \(unit.rawValue)\(suffix)"
            } catch {
                guard self?.measurementRequest == request else { return }
                self?.measurement = error.localizedDescription
            }
        }
    }

    func renameBody(_ body: CADID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count) else {
            error = "Enter a body name between 1 and 128 characters."
            return
        }
        mutate { package in
            if let index = package.manifest.bodies.firstIndex(where: { $0.id == body }) {
                package.manifest.bodies[index].name = trimmed
            }
        }
    }

    private func mutate(affecting id: CADID? = nil, _ change: (inout PartPackage) -> Void) {
        guard !editing else { return }
        var package = part.package
        change(&package)
        run { document in
            let candidate = try await document.history.prepare(package, deletingOrSuppressing: id)
            try Task.checkCancellation()
            if candidate.downstreamProblems.isEmpty { try document.accept(candidate) }
            else { document.confirmation = candidate }
        }
    }

    private func submit(_ feature: Feature, previewOnly: Bool) async throws {
        var package = part.package
        var edited = feature
        if let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }) {
            edited.outputs = package.manifest.features[index].outputs
            package.manifest.features[index] = edited
        } else {
            package.manifest.features.append(edited)
        }
        let candidate = try await history.prepare(package, editing: feature.id)
        try Task.checkCancellation()
        if previewOnly {
            preview = candidate
            viewportGeneration = UUID()
        } else if !candidate.downstreamProblems.isEmpty { confirmation = candidate }
        else { try accept(candidate, selection: feature.id) }
    }

    private func commit(_ candidate: PartHistory.Candidate) {
        do { try accept(candidate, selection: sketch?.id ?? command?.id) }
        catch { self.error = error.localizedDescription }
    }

    private func accept(_ candidate: PartHistory.Candidate, selection: CADID? = nil) throws {
        try history.commit(candidate)
        closeEditor()
        refresh()
        if let selection { selectedFeature = selection }
    }

    private func closeEditor() {
        sketchRevision += 1
        solveDraft?.cancel()
        solveDraft = nil
        if let (savedCamera, savedPicks) = previousView {
            camera = savedCamera
            picks = savedPicks
        }
        previousView = nil
        sketch = nil
        command = nil
        preview = nil
        confirmation = nil
        viewportGeneration = UUID()
    }

    private func refresh() {
        let wasEmpty = part.visibleBodies.isEmpty && entry == nil
        part = history.current
        if let body = part.bodies.first {
            let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
            entry = Entry(name: name, scene: body.scene)
        } else { entry = nil }
        if let selectedBody, part.active[selectedBody] == nil { self.selectedBody = nil }
        if selectedRecord == nil { selectedFeature = nil }
        picks = []
        viewportGeneration = UUID()
        if wasEmpty && (!part.visibleBodies.isEmpty || !part.sketches.isEmpty) { fit() }
        scheduleRecovery()
    }

    @discardableResult
    private func run(_ action: @escaping (SceneDocument) async throws -> Void) -> Task<Void, Never> {
        guard !fileFinalizing else { return Task {} }
        cancelLoad()
        let request = revision
        error = nil
        isWorking = true
        let operation = Task { [weak self] in
            guard let self else { return }
            defer { if self.revision == request { self.isWorking = false } }
            do { try await action(self) }
            catch is CancellationError {}
            catch { if self.revision == request { self.error = error.localizedDescription } }
        }
        load = operation
        return operation
    }
}
