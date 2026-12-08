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
        enum Kind { case face, edge }
        let kind: Kind
        let version: BodyVersion
        let key: String
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isExporting = false
    @Published private(set) var error: String?
    @Published private(set) var exportedName: String?
    @Published var camera = Camera()
    @Published private(set) var part: PartEvaluation
    @Published private(set) var preview: PartHistory.Candidate?
    @Published private(set) var confirmation: PartHistory.Candidate?
    @Published private(set) var sketch: SketchSession?
    @Published var selectedFeature: CADID?
    @Published var selectedBody: CADID?
    @Published var picks: [Pick] = []
    @Published var command: ModelCommand?
    @Published private(set) var url: URL?
    @Published private(set) var saving = false
    @Published private(set) var savedRevision: UInt64 = 0
    @Published private(set) var viewportGeneration = UUID()

    let geometry: GeometryService
    private let history: PartHistory
    private var load: Task<Void, Never>?
    private var export: Task<Void, Never>?
    private var revision = 0
    private var solveDraft: Task<Void, Never>?
    private var sketchRevision = 0
    private var previousView: (Camera, [Pick])?
    private var saveRequest: UUID?
    private var replacementToken = UUID()
    private var viewingCompound = false

    init(geometry: GeometryService) {
        self.geometry = geometry
        history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        part = history.current
    }

    var dirty: Bool { part.package.manifest.revision != savedRevision }
    var canSave: Bool { !saving && !viewingCompound }
    var editing: Bool { sketch != nil || command != nil || isWorking || confirmation != nil }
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
        if preview == nil, let command, command.kind == .fillet,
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

    @discardableResult
    func openSTEP(_ url: URL) -> Task<Void, Never> {
        return run { document in
            let solid = try await document.geometry.readSTEP(url)
            let scene = try await document.geometry.scene(for: solid)
            let name = url.deletingPathExtension().lastPathComponent
            // Phase 1 continues to display compound STEP geometry. Editable packages
            // embed single solid imports until the Phase 3 assembly import path.
            guard scene.properties.solidCount == 1 else {
                try Task.checkCancellation()
                guard document.part.package.manifest.features.isEmpty, !document.editingModel else {
                    throw SketchError.invalid("Open this STEP file in a new window to view its compound geometry.")
                }
                document.viewingCompound = true
                document.entry = Entry(name: name, scene: scene)
                document.error = "This build can view STEP compounds. Native editing is available for individual parts."
                document.viewportGeneration = UUID()
                document.fit()
                return
            }
            let bytes = try await document.geometry.encodeBRep(solid)
            let id = CADID()
            let record = ImportedPart(bodyId: id, partKey: name, payload: CADID())
            let payload = PayloadRecord(path: record.payloadPath, bytes: bytes)
            let output = FeatureOutput(id, .create, Provenance.imported(partKey: name, instancePath: [], slot: 0))
            let feature = Feature(.importSTEP(url.lastPathComponent, [record]), inputs: [],
                                  name: "Import STEP", outputs: [output])
            var package = document.part.package
            package.manifest.features.append(feature)
            let bodyName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
            package.manifest.bodies.append(BodyRecord(id: id, name: bodyName.isEmpty ? "Imported Body" : bodyName))
            package.manifest.payloads.append(payload)
            package.geometry[record.payloadPath] = bytes
            let candidate = try await document.history.prepare(package, editing: feature.id)
            try Task.checkCancellation()
            try document.accept(candidate)
            document.viewingCompound = false
            document.selectedBody = id
            document.fit()
        }
    }

    @discardableResult
    func exportSTEP(to url: URL) -> Task<Void, Never>? {
        guard let solid = (selectedScene ?? entry?.scene)?.solid, !isWorking, !isExporting, preview == nil else { return nil }
        let geometry = geometry
        isExporting = true
        error = nil
        exportedName = nil
        let operation = Task { [weak self] in
            defer { self?.isExporting = false }
            do {
                try await STEPDestination.write(to: url) { stagedFile in
                    try await geometry.writeSTEP(solid, to: stagedFile)
                }
                self?.exportedName = url.lastPathComponent
            } catch is CancellationError {
                // The staged output has been cleaned up.
            } catch {
                self?.error = error.localizedDescription
            }
        }
        export = operation
        return operation
    }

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
        revision += 1
        load?.cancel()
        load = nil
        isWorking = false
    }

    func cancelOperations() {
        cancelEditing()
        export?.cancel()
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
    func openPart(_ url: URL) -> Task<Void, Never> {
        run { document in
            do {
                let package = try await NativePackage.open(url)
                let evaluated = try await document.history.prepareOpen(package)
                try Task.checkCancellation()
                document.closeEditor()
                document.replacementToken = UUID()
                document.viewingCompound = false
                document.history.open(evaluated)
                document.refresh()
                document.savedRevision = evaluated.package.manifest.revision
                document.url = url
                document.selectedFeature = nil
                document.selectedBody = document.part.bodies.first?.id
                document.fit()
            } catch {
                if !(error is CancellationError) { ModelDiagnostics.failure(.open, .read, .file) }
                throw error
            }
        }
    }

    @discardableResult
    func savePart(to url: URL) -> Task<Bool, Never> {
        guard canSave else { return Task { false } }
        let captured = part.package
        let replacement = replacementToken
        let request = UUID()
        saveRequest = request
        saving = true
        return Task { [weak self] in
            defer {
                if let self, self.saveRequest == request {
                    self.saving = false
                    self.saveRequest = nil
                }
            }
            do {
                try await NativePackage.save(captured, to: url)
                if let self, self.saveRequest == request, self.replacementToken == replacement {
                    self.savedRevision = captured.manifest.revision
                    self.url = url
                }
                return true
            } catch {
                ModelDiagnostics.failure(.save, .write, .file)
                if let self, self.replacementToken == replacement { self.error = error.localizedDescription }
                return false
            }
        }
    }

    func beginSketch(plane: DatumPlane = .xy, onFace: Bool = false) {
        guard !editing else { return }
        guard !viewingCompound else {
            error = "This STEP compound is view-only. Use File → New to start an editable part."
            return
        }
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

    private var editingModel: Bool { sketch != nil || command != nil || confirmation != nil }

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

    func beginCommand(_ kind: ModelCommand.Kind) {
        guard !editing else { return }
        let profiles = part.package.manifest.features.filter { part.sketches[$0.id] != nil }
        let profile = profiles.first { $0.id == selectedFeature } ?? profiles.last
        let target = part.active[selectedBody ?? part.visibleBodies.first?.id ?? CADID()]
        command = ModelCommand(kind: kind, profile: profile?.id, target: target,
                               amount: Dimensions.format(kind == .fillet ? 1 : 8, unit: unit))
        if let target {
            command?.edges = picks.filter { $0.version == target && $0.kind == .edge }.map(\.key)
        }
        error = nil
    }

    func editSelected() {
        guard let feature = selectedRecord, !editing else { return }
        switch feature.parameters {
        case .sketch(let parameters):
            guard let support = feature.inputs.first else { return }
            let solved = part.sketches[feature.id]
            showSketch(SketchSession(id: feature.id, name: feature.name, frame: solved?.frame ?? parameters.frame,
                                     support: support, draft: solved?.solution.sketch ?? parameters.draft,
                                     status: solved?.solution.status, enabled: feature.enabled))
        case .extrude(let parameters):
            guard case .profile(let profile) = feature.inputs.first else { return }
            let target = feature.inputs.dropFirst().compactMap { if case .target(let version) = $0 { return version }; return nil }.first
            command = ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled,
                                   kind: parameters.mode == .cut ? .cut : .extrude, profile: profile, target: target,
                                   amount: Dimensions.format(parameters.distance, unit: unit),
                                   storedAmount: parameters.distance, direction: parameters.direction)
        case .fillet(let radius):
            guard case .target(let target) = feature.inputs.first else { return }
            let edges = feature.inputs.compactMap { if case .edge(_, let key) = $0 { return key }; return nil }
            command = ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled,
                                   kind: .fillet, target: target, amount: Dimensions.format(radius, unit: unit),
                                   storedAmount: radius, edges: edges)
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

    func select(_ pick: Pick?, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, !isWorking, preview == nil, sketch == nil else { return }
        if let pick {
            selectedBody = pick.version.bodyId
            guard !pick.key.isEmpty else {
                error = "This subshape has no unique persistent reference. Select a different one."
                return
            }
            if command?.kind == .fillet, command?.target == pick.version, pick.kind == .edge {
                changeCommand { value in
                    if additive, let index = value.edges.firstIndex(of: pick.key) { value.edges.remove(at: index) }
                    else if additive { value.edges.append(pick.key) }
                    else { value.edges = [pick.key] }
                }
            }
        }
        if let pick, additive {
            if let index = picks.firstIndex(of: pick) { picks.remove(at: index) } else { picks.append(pick) }
        } else { picks = pick.map { [$0] } ?? [] }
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
        if part.bodies.count == 1 { selectedBody = part.bodies[0].id }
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
        viewingCompound = false
        if let body = part.bodies.first {
            let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
            entry = Entry(name: name, scene: body.scene)
        } else { entry = nil }
        if let selectedBody, part.active[selectedBody] == nil { self.selectedBody = nil }
        if selectedRecord == nil { selectedFeature = nil }
        picks = []
        viewportGeneration = UUID()
        if wasEmpty && (!part.visibleBodies.isEmpty || !part.sketches.isEmpty) { fit() }
    }

    @discardableResult
    private func run(_ action: @escaping (SceneDocument) async throws -> Void) -> Task<Void, Never> {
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
