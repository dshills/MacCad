import Combine
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

struct NativeDocumentLocation {
    let url: URL
    private let device: Int32?
    private let inode: UInt64?

    init(_ url: URL) {
        self.url = Self.canonical(url)
        let attributes = try? FileManager.default.attributesOfItem(atPath: self.url.path)
        device = (attributes?[.systemNumber] as? NSNumber)?.int32Value
        inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    private static func canonical(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        // Resolve parent aliases even before a newly chosen file exists.
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(standardized.lastPathComponent).resolvingSymlinksInPath()
    }

    private func matchesPath(_ other: URL, allowingCaseAlias: Bool) -> Bool {
        if url.path == other.path { return true }
        let parent = url.deletingLastPathComponent()
        guard allowingCaseAlias, parent.path == other.deletingLastPathComponent().path,
              url.lastPathComponent.compare(other.lastPathComponent, options: .caseInsensitive) == .orderedSame else { return false }
        return (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) == false
    }

    func matches(_ other: Self) -> Bool {
        matchesPath(other.url, allowingCaseAlias: inode == nil || other.inode == nil)
            || (device != nil && inode != nil && device == other.device && inode == other.inode)
    }

    func matches(bound url: URL, generation: NativePackage.Generation?) -> Bool {
        matchesPath(Self.canonical(url), allowingCaseAlias: inode == nil)
            || (generation != nil && device == generation?.device && inode == generation?.inode)
    }
}

struct BodyDisplayNames {
    private let labels: [CADID: String]
    private let hidden: Set<CADID>

    init(_ records: [BodyRecord]) {
        let totals = records.reduce(into: [String: Int]()) { $0[$1.name, default: 0] += 1 }
        var numbers: [String: Int] = [:]
        var names = records.map { body -> String in
            let total = totals[body.name] ?? 1
            guard total > 1 else { return body.name }
            numbers[body.name, default: 0] += 1
            let number = numbers[body.name, default: 1]
            return String(localized: "\(body.name) (\(number) of \(total))")
        }
        let plain = Set(names)
        let decorated = Set(names.map(Self.hiddenLabel))
        if plain.count != names.count || decorated.count != names.count || !plain.isDisjoint(with: decorated) {
            // Check both visibility states so hiding a body never changes its display identity.
            names = records.enumerated().map { index, body in String(localized: "\(body.name) · Body \(index + 1)") }
        }
        labels = Dictionary(uniqueKeysWithValues: zip(records.map(\.id), names))
        hidden = Set(records.filter { !$0.visible }.map(\.id))
    }

    func label(for id: CADID, includingVisibility: Bool = false) -> String {
        let name = labels[id] ?? String(localized: "Body")
        return includingVisibility && hidden.contains(id) ? Self.hiddenLabel(name) : name
    }

    private static func hiddenLabel(_ name: String) -> String { String(localized: "\(name) (hidden)") }
}

@MainActor
final class SceneDocument: ObservableObject {
    enum ReviewView: String, CaseIterable {
        case current = "Current"
        case proposed = "Proposed"
    }

    struct Entry: Identifiable {
        let id = UUID()
        let name: String
        let scene: SolidScene
    }

    struct Pick: Equatable {
        enum Kind: String, CaseIterable {
            case vertex = "Vertex", edge = "Edge", face = "Face", body = "Body"
            static let subshapes: [Self] = [.vertex, .edge, .face]
        }
        let kind: Kind
        let version: BodyVersion
        let key: String
        var location: SIMD3<Double>? = nil
        var meshOrdinal: UInt32? = nil

        static func == (lhs: Pick, rhs: Pick) -> Bool {
            lhs.kind == rhs.kind && lhs.version == rhs.version && lhs.key == rhs.key
                && (!lhs.key.isEmpty || lhs.meshOrdinal == rhs.meshOrdinal)
        }
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isPreviewing = false
    @Published private(set) var importingSTEP = false
    @Published private(set) var exportProgress: ExportProgress?
    @Published var exportRequest: ExportRequest?
    @Published private(set) var error: String?
    @Published private(set) var inputIssue: ModelInputError?
    @Published private(set) var profileIssues: Set<String> = []
    @Published private(set) var sketchEditFeedback = SketchEditFeedback()
    var rejectedSketchEdit: RejectedSketchEdit? { sketchEditFeedback.summary }
    @Published private(set) var exportedName: String?
    @Published private(set) var importIssues: [String] = []
    private var pendingImport: (GeometryService.STEPImport, String)?
    var validImportCount: Int { pendingImport?.0.solids.count ?? 0 }
    var selectedBodyName: String? { part.package.manifest.bodies.first { $0.id == selectedBody }?.name }
    var bodyDisplayNames: BodyDisplayNames { BodyDisplayNames(part.package.manifest.bodies) }
    @Published var camera = Camera()
    @Published private(set) var sketchFitRequest = UUID()
    @Published var sketchDatum = DatumPlane.xy
    @Published private(set) var inspectingSolidDuringSketch = false
    @Published private(set) var part: PartEvaluation
    @Published private(set) var preview: PartHistory.Candidate?
    @Published private(set) var confirmation: PartHistory.Candidate?
    @Published private(set) var reviewView = ReviewView.proposed
    @Published private(set) var sketch: SketchSession?
    @Published private(set) var sketchSupportDatums: [ViewportDatum] = []
    @Published private(set) var faceRepair: FaceReferenceRepair?
    @Published private(set) var bodyPickRole: ModelCommand.BodyRole?
    @Published private(set) var holePatternPick: HolePatternPick?
    @Published private var holePointPlacement: Task<Void, Never>?
    var isPlacingHolePoint: Bool { holePointPlacement != nil }
    @Published private(set) var selectedFeature: CADID? {
        didSet {
            if oldValue != selectedFeature {
                viewportGeneration = UUID()
                queueMeasurement()
            }
        }
    }
    @Published private(set) var selectedBody: CADID? {
        didSet {
            if oldValue != selectedBody {
                viewportGeneration = UUID()
                queueMeasurement()
            }
        }
    }
    @Published var picks: [Pick] = [] { didSet { if oldValue != picks { queueMeasurement() } } }
    @Published private(set) var measurementMode: MeasurementMode?
    @Published private(set) var measurement: MeasurementState = .ready
    private var measurementTask: Task<Void, Never>?
    @Published var command: ModelCommand?
    @Published var commandSearch = false
    @Published private(set) var url: URL?
    @Published private(set) var saving = false
    @Published private var openingNativeFile = false
    private var waitingForInitialContents = false
    @Published private(set) var recoveryStatus: String?
    @Published private(set) var fileFinalizing = false
    @Published private(set) var saveConflict = false
    private(set) var saveLocationFailure: String?
    @Published private(set) var savedRevision: UInt64 = 0
    @Published private(set) var viewportGeneration = UUID()

    let geometry: GeometryService
    let sketchTools = SketchTools()
    var qualificationPresentations: ViewportPresentations?
    var observeExchangeRedraw: ((ExchangeProgressStatus, TimeInterval) -> Void)?
    weak var solidViewport: DrawableViewport?
    private let history: PartHistory
    private var cameraTurn: Task<Void, Never>?
    private var projectionTransition: Task<Void, Never>?
    private var load: Task<Void, Never>?
    private struct PreviewRequest {
        let feature: Feature
        let earliest: ContinuousClock.Instant
    }
    private var pendingPreview: PreviewRequest?
    private var automaticPreview = false
    private var export: Task<Void, Never>?
    private var revision = 0
    private enum SketchControlKey: Equatable {
        case point(SketchRef)
        case dimension(SketchDimensionField)
    }
    private struct SketchEdit {
        var key: SketchControlKey? = nil
        var drag: SketchSolver.Drag? = nil
        var dimensionFields: Set<SketchDimensionField> = []
        var change: (inout SketchDraft) throws -> [SketchConstraint] = { _ in [] }
    }
    private var pendingSketchEdits: [SketchEdit] = []
    private var solveDraft: Task<Void, Never>?
    private var sketchRevision = 0
    private struct ProfileRepair {
        let command: ModelCommand
        let selectedFeature: CADID?
        let selectedBody: CADID?
        let picks: [Pick]
        let error: String?
        let inputIssue: ModelInputError?
        let entities: Set<String>
        let automaticPreview: Bool
    }
    private var profileRepair: ProfileRepair?
    private var previousView: (Camera, [Pick])?
    private var reviewFitRestore: Camera?
    private var saveRequest: UUID?
    private var saveDestination: NativeDocumentLocation?
    private var replacementToken = UUID()
    private(set) var fileGeneration: NativePackage.Generation?
    private let recovery: RecoveryStore.Session
    private let recoveryDelay: Duration
    private var recoveryClaim: RecoveryStore.Claim?
    private var recoveryTask: Task<Void, Never>?
    private struct SavedRecovery: Equatable {
        let revision: UInt64
        let generation: NativePackage.Generation
    }
    private var pendingSaveRecovery: SavedRecovery?
    private var recoveryEpoch: UInt64 = 0
    private var recoveredRevision: UInt64 = 0
    private var recoveryBlocked = false
    var recoveryTitle: String? { recoveryClaim.map { "Recovered \($0.entry.title)" } }

    init(geometry: GeometryService, recoveryRoot: URL = RecoveryStore.defaultRoot,
         recoveryDelay: Duration = .seconds(25)) {
        self.geometry = geometry
        self.recoveryDelay = recoveryDelay
        history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        part = history.current
        recovery = RecoveryStore.Session(root: recoveryRoot, id: history.sessionId)
    }

    var dirty: Bool { part.package.manifest.revision != savedRevision }
    var canSave: Bool { !saving && !openingNativeFile && !fileFinalizing }
    var canDuplicate: Bool {
        !openingNativeFile && !fileFinalizing && (!waitingForInitialContents || dirty || url != nil)
    }
    var isChoosingSketchPlane: Bool { !sketchSupportDatums.isEmpty }
    var editing: Bool {
        sketch != nil || isChoosingSketchPlane || command != nil || faceRepair != nil || isWorking
            || confirmation != nil || pendingImport != nil || fileFinalizing
    }
    var canUndo: Bool { !editing && history.canUndo }
    var canRedo: Bool { !editing && history.canRedo }
    var canApplyPreview: Bool { preview != nil && !isWorking && confirmation == nil && inputIssue == nil }
    var canPickInViewport: Bool {
        confirmation == nil && (faceRepair != nil || (!isWorking && preview == nil && sketch == nil))
    }
    var unit: LengthUnit { part.package.manifest.displayLengthUnit }
    enum Workspace: String, CaseIterable { case sketch = "Sketch", solid = "Solid" }
    var workspace: Workspace { showsSketchCanvas ? .sketch : .solid }
    var canSwitchWorkspace: Bool {
        guard !commandSearch, !isWorking, !fileFinalizing, confirmation == nil else { return false }
        return sketch != nil || !editing
    }
    var showsSketchCanvas: Bool { sketch != nil && confirmation == nil && !inspectingSolidDuringSketch }
    var canChooseSketchTool: Bool {
        showsSketchCanvas && !isWorking && !fileFinalizing && sketchTools.dimensionRequest == nil
    }
    var canFindCommand: Bool { !commandSearch && (!editing || canChooseSketchTool) }

    func showCommandSearch() {
        if canFindCommand { commandSearch = true }
    }

    var showsModelInputs: Bool { preview == nil && confirmation == nil }
    var viewportHighlightedProfile: CADID? {
        guard showsModelInputs else { return nil }
        if let command { return command.kind.usesProfile ? command.profile : nil }
        return selectedFeature
    }

    var viewportSubshapePicks: [Pick] {
        guard showsModelInputs, !isChoosingSketchPlane else { return [] }
        guard let command else { return picks }
        if command.kind.usesEdges, let body = edgeTarget(for: command) {
            let mesh = body.scene.mesh
            return command.resolvedEdgeKeys(in: body).map {
                .init(kind: .edge, version: body.version, key: mesh.preferredEdgeReference($0))
            }
        }
        return displayedHoleSupport(command).map { [$0] } ?? []
    }

    private func displayedHoleSupport(_ command: ModelCommand) -> Pick? {
        guard case .face(let version, let key) = command.hole?.support,
              let mesh = part.versions[version]?.scene.mesh else { return nil }
        return .init(kind: .face, version: version, key: mesh.preferredFaceReference(key))
    }

    var showsUncommittedGeometry: Bool {
        if confirmation != nil { return reviewView == .proposed }
        return preview != nil
    }
    var displayPart: PartEvaluation {
        if let confirmation { return reviewView == .proposed ? confirmation.result : part }
        return preview?.result ?? part
    }
    var legacyViewportScene: SolidScene? {
        showsModelInputs && part.bodies.isEmpty ? entry?.scene : nil
    }
    var selectedRecord: Feature? { part.package.manifest.features.first { $0.id == selectedFeature } }
    var canSketchOnFace: Bool { planarSupport != nil }
    func report(_ failure: Error) { error = failure.localizedDescription }
    var focusedBodies: [EvaluatedBody] {
        if let selectedBody, let version = part.active[selectedBody], let body = part.versions[version] { return [body] }
        guard let feature = selectedRecord else { return [] }
        return outputBodies(of: feature, in: part).compactMap { output in
            part.active[output.id].flatMap { part.versions[$0] }
        }
    }

    var focusedBody: EvaluatedBody? {
        let bodies = focusedBodies
        return bodies.count == 1 ? bodies.first : nil
    }

    var inspectedBodies: [EvaluatedBody] {
        selectedFeature == nil && selectedBody == nil ? part.bodies : focusedBodies
    }

    var previewBodies: [EvaluatedBody] {
        guard let result = preview?.result, let id = command?.id,
              let feature = result.package.manifest.features.first(where: { $0.id == id }) else { return [] }
        return outputBodies(of: feature, in: result)
    }

    private func outputBodies(of feature: Feature, in evaluation: PartEvaluation) -> [EvaluatedBody] {
        feature.outputs.compactMap { evaluation.versions[BodyVersion($0.bodyId, feature.id)] }
    }

    var visibleGeometry: [EvaluatedBody] {
        if let faceRepair { return faceRepair.body.map { [$0] } ?? [] }
        if showsModelInputs, let command {
            // The edited result can occlude its own profile or axis.
            let available = part.bodies(before: command.id)
            let visible = Set(part.package.manifest.bodies.filter(\.visible).map(\.id))
            let exposesSupport = bodyPickRole == nil && (command.kind.usesEdges || command.hole != nil)
            return available.filter { visible.contains($0.id) || (exposesSupport && $0.version == command.target) }
        }
        let displayed = displayPart
        if confirmation == nil, preview != nil {
            let outputs = Set(previewBodies.map(\.id))
            return displayed.package.manifest.bodies.compactMap { body in
                guard body.visible || outputs.contains(body.id), let version = displayed.active[body.id] else { return nil }
                return displayed.versions[version]
            }
        }
        return displayed.visibleBodies
    }

    func changedBodyIndices(in bodies: [EvaluatedBody]) -> IndexSet {
        guard showsUncommittedGeometry else { return IndexSet() }
        return IndexSet(bodies.indices.filter { index in
            let body = bodies[index]
            guard part.active[body.id] == body.version, let original = part.versions[body.version] else { return true }
            return body.scene.solid !== original.scene.solid
        })
    }

    var previewViewportBodies: [EvaluatedBody] {
        guard preview != nil else { return [] }
        let bodies = visibleGeometry
        let outputs = Set(previewBodies.map(\.id))
        let changed = changedBodyIndices(in: bodies)
        return bodies.enumerated().compactMap { index, body in
            outputs.contains(body.id) || changed.contains(index) ? body : nil
        }
    }

    var cutPreviewRemovedVolume: Double? {
        guard canApplyPreview, let command, let target = command.target else { return nil }
        let cutsMaterial = switch command.kind {
        case .hole, .cut: true
        case .extrude, .revolve: command.mode == .cut
        case .boolean: command.operation == .cut
        default: false
        }
        let output = BodyVersion(target.bodyId, command.id)
        guard cutsMaterial, let before = part.versions[target]?.scene.properties.volume,
              let after = preview?.result.versions[output]?.scene.properties.volume else { return nil }
        return before - after
    }

    var removedBodyCount: Int {
        guard showsUncommittedGeometry else { return 0 }
        let remaining = displayPart.active
        return part.active.keys.filter { remaining[$0] == nil }.count
    }

    private var visibleSketches: [(id: CADID, sketch: EvaluatedSketch)] {
        if faceRepair != nil { return [] }
        let displayed = displayPart
        let inputCommand = showsModelInputs ? command : nil
        let earlier = displayed.package.manifest.features.prefix { $0.id != inputCommand?.id }
        return earlier.compactMap { feature in
            let id = feature.id
            guard let sketch = displayed.sketches[id], displayed.sketchVisible(id) || inputCommand?.profile == id else { return nil }
            return (id, sketch)
        }
    }

    var viewportSketches: [ViewportSketch] {
        visibleSketches.flatMap { id, sketch in
            sketch.solution.sketch.entities.compactMap { entity in
                if entity.construction {
                    guard showsModelInputs, command?.kind == .revolve, command?.profile == id,
                          case .line = entity.curve else { return nil }
                }
                let reference = ViewportSketchPath.Reference(profile: id, entity: entity.id, isAxis: entity.construction)
                return ViewportSketch(reference: reference, curve: entity.curve, frame: sketch.frame)
            }
        }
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
    enum ExportProgress { case writing, canceling }

    var isExporting: Bool { exportProgress != nil }

    struct ExportScope {
        struct Body: Identifiable {
            let id: CADID
            let visible: Bool
            let item: GeometryService.ExchangeBody
        }

        let bodies: [Body]
        let initialSelection: Set<CADID>
        let problems: [String]

        var visible: [GeometryService.ExchangeBody] { bodies.filter(\.visible).map(\.item) }

        func chosen(_ ids: Set<CADID>) -> [GeometryService.ExchangeBody] {
            bodies.filter { ids.contains($0.id) }.map(\.item)
        }
    }

    struct ExportRequest: Identifiable {
        let id = UUID()
        let format: ExchangeFormat
        let fileName: String
        let scope: ExportScope
    }

    var canChooseExport: Bool { entry != nil && !editing && !isExporting && exportRequest == nil && !commandSearch }

    @discardableResult
    func openSTEP(_ url: URL, asNewDocument: Bool = false) -> Task<Void, Never> {
        guard !fileFinalizing else { return Task {} }
        if asNewDocument { waitingForInitialContents = true }
        return run(importingSTEP: true) { document in
            do {
                let budget = try ImportedGeometryBudget(payloads: document.part.package.manifest.payloads)
                let imported = try await document.geometry.importSTEP(url, budget: budget)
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
        if accept, let pending { run(importingSTEP: true) { try await $0.commitImport(pending.0, name: pending.1) } }
    }

    private func commitImport(_ imported: GeometryService.STEPImport, name: String) async throws {
        var package = part.package
        var budget = try ImportedGeometryBudget(payloads: package.manifest.payloads)
        for item in imported.solids { try budget.include(bytes: item.payload.count) }
        var records: [ImportedPart] = []
        var outputs: [FeatureOutput] = []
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
        waitingForInitialContents = false
        fit()
    }

    func exportScope() -> ExportScope {
        let selected = Set(picks.map(\.version.bodyId) + focusedBodies.map(\.id))
        var bodies = part.package.manifest.bodies.compactMap { record -> ExportScope.Body? in
            guard let version = part.active[record.id], let body = part.versions[version] else { return nil }
            return ExportScope.Body(id: record.id, visible: record.visible,
                                    item: .init(solid: body.scene.solid, name: record.name, rgba: body.rgba))
        }
        if bodies.isEmpty, part.package.manifest.features.isEmpty, let entry {
            bodies.append(.init(id: CADID(), visible: true, item: .init(solid: entry.scene.solid, name: entry.name)))
        }
        return ExportScope(bodies: bodies, initialSelection: selected.intersection(bodies.map(\.id)),
                           problems: part.package.manifest.features.compactMap {
                               guard let state = part.states[$0.id], state.message != nil else { return nil }
                               return "\($0.name) · \(state.title)"
                           })
    }

    func chooseExport(_ format: ExchangeFormat) {
        guard canChooseExport else { return }
        let baseName = url?.deletingPathExtension().lastPathComponent ?? entry?.name ?? "Model"
        exportRequest = ExportRequest(format: format, fileName: baseName + "." + format.rawValue.lowercased(), scope: exportScope())
    }

    @discardableResult
    func exportSTEP(to url: URL) -> Task<Void, Never>? {
        let scope = exportScope()
        return exportGeometry(scope.visible, format: .step, to: url)
    }

    @discardableResult
    func exportGeometry(_ bodies: [GeometryService.ExchangeBody], format: ExchangeFormat, to url: URL,
                        afterReplacement: (@Sendable () async -> Void)? = nil) -> Task<Void, Never>? {
        guard !bodies.isEmpty, !isExporting else { return nil }
        let geometry = geometry
        exportProgress = .writing
        error = nil
        exportedName = nil
        let operation = Task { [weak self] in
            defer {
                self?.export = nil
                self?.exportProgress = nil
            }
            do {
                try await STEPDestination.write(to: url, afterReplacement: afterReplacement) { stagedFile in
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

    func cancelExport() {
        guard exportProgress == .writing else { return }
        exportProgress = .canceling
        export?.cancel()
    }

    func stopCameraTurn() {
        cameraTurn?.cancel()
        cameraTurn = nil
    }

    func orient(_ orientation: Camera.Orientation, animated: Bool = true) {
        stopCameraTurn()
        guard !showsSketchCanvas else { return }
        let start = camera.angles
        let destination = orientation.angles
        guard start != destination else { return }
        guard animated else { camera.angles = destination; return }
        let clock = ContinuousClock()
        let began = clock.now
        cameraTurn = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let progress = Float(began.duration(to: clock.now) / .milliseconds(200))
                self.camera.angles = Camera.turn(from: start, to: destination, progress: progress)
                if progress >= 1 { return }
                do { try await clock.sleep(for: .milliseconds(8)) } catch { return }
            }
        }
    }

    func setProjection(_ projection: Camera.Projection, animated: Bool = true) {
        guard !showsSketchCanvas, !animated || camera.projection != projection else { return }
        cancelProjectionTransition()
        let start = camera.perspectiveAmount
        guard animated, start != projection.perspectiveAmount else { camera.projection = projection; return }
        camera.interpolateProjection(to: projection, from: start, progress: 0)
        let clock = ContinuousClock()
        let began = clock.now
        projectionTransition = Task { [weak self] in
            while let self, !Task.isCancelled {
                let progress = Float(began.duration(to: clock.now) / .milliseconds(220))
                self.camera.interpolateProjection(to: projection, from: start, progress: progress)
                if progress >= 1 {
                    self.projectionTransition = nil
                    return
                }
                do { try await clock.sleep(for: .milliseconds(8)) } catch { return }
            }
        }
    }

    private func cancelProjectionTransition() {
        projectionTransition?.cancel()
        projectionTransition = nil
    }

    private func saveViewForEditing() {
        stopCameraTurn()
        cancelProjectionTransition()
        let projection = camera.projection
        if camera.perspectiveAmount != projection.perspectiveAmount { camera.projection = projection }
        if previousView == nil { previousView = (camera, picks) }
    }

    private struct ViewBounds {
        var minimum: SIMD3<Double>?
        var maximum: SIMD3<Double>?

        mutating func include(_ point: SIMD3<Double>) {
            minimum = minimum.map { simd_min($0, point) } ?? point
            maximum = maximum.map { simd_max($0, point) } ?? point
        }

        mutating func include(_ properties: SolidProperties) {
            include(properties.minimum)
            include(properties.maximum)
        }

        mutating func include(_ body: EvaluatedBody, in section: ViewportSection?, caps: [ViewportSectionGeometry.Slice]) {
            let properties = body.scene.properties
            guard let section else { include(properties); return }
            let axis = section.axis.rawValue
            let lower = section.retains(properties.minimum[axis])
            let upper = section.retains(properties.maximum[axis])
            if lower && upper {
                include(properties)
            } else if lower || upper {
                section.includeVisibleExtrema(of: body.scene.mesh) { include($0) }
            }
            for slice in caps {
                let mesh = slice.mesh
                for vertex in mesh.vertices { include(mesh.worldPoint(vertex.position)) }
                for point in mesh.edgePoints { include(mesh.worldPoint(point)) }
            }
        }

        mutating func include<Points: Collection>(_ points: Points, of mesh: DisplayMesh,
                                                 in section: ViewportSection?, closed: Bool = false)
            where Points.Element == SIMD3<Double> {
            if let section {
                section.includeVisibleExtrema(of: points, relativeTo: mesh.origin, closed: closed) { include($0) }
            } else {
                for point in points { include(mesh.worldPoint(point)) }
            }
        }
    }

    func fit() {
        stopCameraTurn()
        if showsSketchCanvas {
            sketchFitRequest = UUID()
            return
        }
        var bounds = ViewBounds()
        let bodies = visibleGeometry
        let section = bodies.isEmpty ? nil : solidViewport?.fittingSection
        let caps = fittingCaps
        for body in bodies { bounds.include(body, in: section, caps: caps[body.version] ?? []) }
        if let scene = legacyViewportScene {
            bounds.include(scene.properties)
        }
        for sketch in viewportSketches {
            for point in sketch.extentPoints(in: section) { bounds.include(point) }
        }
        for datum in sketchSupportDatums {
            for point in datum.corners { bounds.include(SIMD3<Double>(point)) }
        }
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
    }

    private func bodiesForFitSelection(picks: [Pick]) -> [EvaluatedBody] {
        if picks.isEmpty, confirmation == nil, preview != nil { return previewViewportBodies }
        let bodies = visibleGeometry
        if !picks.isEmpty {
            let selected = Set(picks.map(\.version))
            return bodies.filter { selected.contains($0.version) }
        }
        if confirmation != nil { return [] }
        if let faceRepair {
            return bodies.filter { $0.version == faceRepair.body?.version }
        }
        if let command {
            let target = command.needsTarget ? command.target : nil
            let tool = command.accepts(.tool) ? command.tool : nil
            return bodies.filter { $0.version == target || $0.version == tool }
        }
        let selected = Set(focusedBodies.map(\.id))
        return bodies.filter { selected.contains($0.id) }
    }

    private func sketchesForFitSelection(picks: [Pick]) -> [ViewportSketch] {
        guard picks.isEmpty, let profile = viewportHighlightedProfile else { return [] }
        return viewportSketches.filter { $0.reference.profile == profile }
    }

    private var fittingCaps: [BodyVersion: [ViewportSectionGeometry.Slice]] {
        Dictionary(grouping: solidViewport?.fittingSectionSurfaces ?? [], by: \.body)
    }

    var canFitSelection: Bool {
        guard !showsSketchCanvas, !isChoosingSketchPlane else { return false }
        let picks = viewportSubshapePicks
        if let section = solidViewport?.fittingSection {
            return selectionBounds(in: section, picks: picks).minimum != nil
        }
        return !bodiesForFitSelection(picks: picks).isEmpty || !sketchesForFitSelection(picks: picks).isEmpty
    }

    private func selectionBounds(in section: ViewportSection?, picks: [Pick]) -> ViewBounds {
        let selected = Dictionary(grouping: picks, by: \.version)
        let caps = fittingCaps
        var bounds = ViewBounds()
        for body in bodiesForFitSelection(picks: picks) {
            let picks = selected[body.version] ?? []
            if picks.isEmpty || picks.contains(where: { $0.kind == .body }) {
                bounds.include(body, in: section, caps: caps[body.version] ?? [])
                continue
            }
            let mesh = body.scene.mesh
            for pick in picks {
                func ordinal(in references: [UInt32: String]) -> UInt32? {
                    if pick.key.isEmpty { return pick.meshOrdinal }
                    if let index = pick.meshOrdinal, references[index] == pick.key { return index }
                    return references.first(where: { $0.value == pick.key })?.key
                }
                switch pick.kind {
                case .face:
                    guard let face = ordinal(in: mesh.faceReferences) else { continue }
                    for (triangle, key) in mesh.faceKeys.enumerated() where key == face {
                        let first = triangle * 3
                        let points = mesh.indices[first..<(first + 3)].lazy.map { mesh.vertices[Int($0)].position }
                        bounds.include(points, of: mesh, in: section, closed: true)
                    }
                case .edge:
                    guard let key = ordinal(in: mesh.edgeReferences),
                          let edge = mesh.edges.first(where: { $0.key == key }) else { continue }
                    bounds.include(mesh.edgePoints[edge.points], of: mesh, in: section)
                case .vertex:
                    guard let key = ordinal(in: mesh.vertexReferences), key > 0,
                          mesh.corners.indices.contains(Int(key) - 1) else { continue }
                    let point = mesh.corners[Int(key) - 1]
                    if section?.retains(point, relativeTo: mesh.origin) != false { bounds.include(mesh.worldPoint(point)) }
                case .body:
                    break
                }
            }
        }
        for sketch in sketchesForFitSelection(picks: picks) {
            for point in sketch.extentPoints(in: section) { bounds.include(point) }
        }
        return bounds
    }

    func fitSelection() {
        guard !showsSketchCanvas, !isChoosingSketchPlane else { return }
        let bounds = selectionBounds(in: solidViewport?.fittingSection, picks: viewportSubshapePicks)
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraTurn()
        camera.fit(minimum: minimum, maximum: maximum)
    }

    func cancelLoad(keepingPreview: Bool = false) {
        guard !fileFinalizing else { return }
        cancelHolePointPlacement()
        revision += 1
        load?.cancel()
        load = nil
        openingNativeFile = false
        importingSTEP = false
        pendingPreview = nil
        if isPreviewing && !keepingPreview {
            preview = nil
            viewportGeneration = UUID()
        }
        isPreviewing = false
        isWorking = false
    }

    func cancelOperations() {
        cancelEditing()
        finishMeasurement()
        stopCameraTurn()
        cancelProjectionTransition()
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
        run(openingNativeFile: true) { document in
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
                    try document.history.reopen(evaluated)
                } else {
                    document.history.open(evaluated)
                }
                document.finishMeasurement()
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
        run(openingNativeFile: true) { document in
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
        let original = self.url
        let originalGeneration = fileGeneration
        let sameLocation = original == url || original.map {
            $0.standardizedFileURL.resolvingSymlinksInPath().path == url.standardizedFileURL.resolvingSymlinksInPath().path
        } == true
        let copyLocationError = SketchError.invalid("Choose a different location for the copy.")
        if asCopy && sameLocation {
            error = copyLocationError.localizedDescription
            return Task { false }
        }
        var captured = part.package
        let copiedID = asCopy ? CADID() : nil
        if let copiedID { captured.manifest.reidentify(copiedID) }
        let expected = sameLocation ? originalGeneration : nil
        let replacement = replacementToken
        let request = UUID()
        saveRequest = request
        saveDestination = NativeDocumentLocation(url)
        saveConflict = false
        saveLocationFailure = nil
        saving = true
        error = nil
        return Task { [weak self] in
            defer {
                if let self, self.saveRequest == request {
                    self.saving = false
                    self.saveRequest = nil
                    self.saveDestination = nil
                }
            }
            var savingToSource = sameLocation
            do {
                try Task.checkCancellation()
                let expectation: NativePackage.Expectation
                if let expected { expectation = .matching(expected) }
                else if replacingExisting, let installed = try await NativePackage.observedGeneration(at: url) {
                    if !savingToSource, let original {
                        let source = try? await NativePackage.observedGeneration(at: original)
                        let matchesSource = source.map { $0.device == installed.device && $0.inode == installed.inode } ?? false
                        savingToSource = installed == originalGeneration || matchesSource
                    }
                    if asCopy && savingToSource { throw copyLocationError }
                    expectation = .matching(savingToSource ? (originalGeneration ?? installed) : installed)
                } else { expectation = .absent }
                try Task.checkCancellation()
                let written = try await NativePackage.save(captured, to: url, expecting: expectation)
                if let self, self.saveRequest == request, self.replacementToken == replacement {
                    let rebound = self.url != url || asCopy
                    let restorePreview = self.confirmation == nil && (self.isPreviewing || self.preview != nil)
                    if let copiedID {
                        if self.isPreviewing { self.cancelLoad() }
                        self.confirmation = self.history.reidentify(copiedID, preserving: self.confirmation)
                        self.preview = nil
                    }
                    self.savedRevision = captured.manifest.revision
                    self.fileGeneration = written
                    self.url = url
                    if asCopy {
                        self.refresh()
                        if restorePreview, let command = self.command, !self.isWorking {
                            self.requestPreview(command)
                        }
                    }
                    do { try await self.clearRecovery(all: false) }
                    catch {
                        self.pendingSaveRecovery = SavedRecovery(revision: captured.manifest.revision, generation: written)
                        self.recoveryStatus = "Saved. Recovery cleanup failed: \(error.localizedDescription)"
                    }
                    if rebound { self.recoveredRevision = self.savedRevision }
                    self.scheduleRecovery(immediate: self.dirty)
                }
                return true
            } catch is CancellationError {
                return false
            } catch {
                ModelDiagnostics.failure(.save, .write, .file)
                if let self, self.replacementToken == replacement {
                    self.saveLocationFailure = Self.saveLocationMessage(for: error)
                    self.error = self.saveLocationFailure ?? error.localizedDescription
                    self.saveConflict = error is NativePackage.Conflict && !asCopy && savingToSource
                }
                return false
            }
        }
    }

    func ownsNativeLocation(_ location: NativeDocumentLocation) -> Bool {
        if let saveDestination, saveDestination.matches(location) { return true }
        return url.map { location.matches(bound: $0, generation: fileGeneration) } ?? false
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

    func prepareRecoveryForQuit() async throws -> [RecoveryStore.QuitDiscard] {
        let epoch = fenceRecovery()
        let current = try await recovery.prepareQuitDiscard(epoch: epoch)
        return [current, recoveryClaim?.quitDiscard].compactMap { $0 }
    }

    func abortCloseFinalization() {
        fileFinalizing = false
        let preparedForQuit = recoveryBlocked
        recoveryBlocked = false
        scheduleRecovery(immediate: preparedForQuit)
    }

    var hasPendingSaveRecovery: Bool { pendingSaveRecovery != nil }

    func finishPendingSaveRecovery() async {
        guard hasPendingSaveRecovery else { return }
        let epoch = fenceRecovery()
        defer { recoveryBlocked = false }
        await retrySaveRecovery(epoch: epoch)
    }

    func discardRecovery() async -> Bool {
        do {
            try await clearRecovery(all: true)
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func fenceRecovery() -> UInt64 {
        recoveryBlocked = true
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryEpoch += 1
        return recoveryEpoch
    }

    private func clearRecovery(all: Bool) async throws {
        let epoch = fenceRecovery()
        defer { recoveryBlocked = false }
        let through = all ? part.package.manifest.revision : savedRevision
        let remaining: RecoveryStore.Entry?
        do {
            remaining = try await recovery.clear(through: through, epoch: epoch, all: all, claim: recoveryClaim)
        } catch {
            let retained = await recovery.currentSnapshot
            recoveredRevision = max(recoveredRevision, recoveryRevision(for: retained) ?? 0)
            recoveryBlocked = false
            if all { scheduleRecovery(immediate: true) }
            throw error
        }
        completeRecoveryCleanup(through: through, remaining: remaining)
    }

    private func completeRecoveryCleanup(through revision: UInt64, remaining: RecoveryStore.Entry?) {
        recoveryClaim = nil
        pendingSaveRecovery = nil
        let current = recoveryRevision(for: remaining)
        recoveredRevision = max(revision, current ?? 0)
        recoveryStatus = current == nil ? nil : "Recovery snapshot saved"
    }

    private func recoveryRevision(for entry: RecoveryStore.Entry?) -> UInt64? {
        guard let entry, entry.documentId == part.package.manifest.documentId,
              entry.source == url, entry.generation == fileGeneration else { return nil }
        return entry.revision
    }

    private func retrySaveRecovery(epoch: UInt64) async {
        guard let saved = pendingSaveRecovery else { return }
        guard saved.generation == fileGeneration, saved.revision == savedRevision else {
            pendingSaveRecovery = nil
            return
        }
        do {
            let remaining = try await recovery.clear(through: saved.revision, epoch: epoch, claim: recoveryClaim)
            guard recoveryEpoch == epoch, pendingSaveRecovery == saved else { return }
            completeRecoveryCleanup(through: saved.revision, remaining: remaining)
        } catch is CancellationError {
            return
        } catch {
            guard recoveryEpoch == epoch, pendingSaveRecovery == saved else { return }
            recoveryStatus = "Saved. Recovery cleanup failed: \(error.localizedDescription)"
        }
    }

    private var needsRecoverySnapshot: Bool { dirty && part.package.manifest.revision > recoveredRevision }

    private func scheduleRecovery(immediate: Bool = false) {
        guard qualificationPresentations == nil else { return }
        guard !recoveryBlocked, recoveryTask == nil, needsRecoverySnapshot || hasPendingSaveRecovery else { return }
        let epoch = recoveryEpoch
        let delay = recoveryDelay
        recoveryTask = Task { [weak self] in
            do { if !immediate { try await Task.sleep(for: delay) } } catch { return }
            guard let self, self.recoveryEpoch == epoch else { return }
            await self.retrySaveRecovery(epoch: epoch)
            guard !Task.isCancelled, self.recoveryEpoch == epoch else { return }
            if self.needsRecoverySnapshot {
                let package = self.part.package
                do {
                    try await self.recovery.snapshot(package, source: self.url, generation: self.fileGeneration, epoch: epoch)
                    try Task.checkCancellation()
                    guard self.recoveryEpoch == epoch else { return }
                    self.recoveredRevision = package.manifest.revision
                    if !self.hasPendingSaveRecovery { self.recoveryStatus = "Recovery snapshot saved" }
                } catch is CancellationError { return }
                catch {
                    guard self.recoveryEpoch == epoch else { return }
                    self.recoveryStatus = "Recovery will retry: \(error.localizedDescription)"
                }
            }
            self.recoveryTask = nil
            self.scheduleRecovery()
        }
    }

    func switchWorkspace(to workspace: Workspace) {
        guard canSwitchWorkspace, self.workspace != workspace else { return }
        if sketch != nil {
            stopCameraTurn()
            inspectingSolidDuringSketch = workspace == .solid
        } else if let selectedRecord, case .sketch = selectedRecord.parameters {
            editSelected()
        } else {
            beginSketch(plane: sketchDatum, onFace: canSketchOnFace)
        }
    }

    func chooseSketchPlane() {
        guard !editing else { return }
        finishMeasurement()
        saveViewForEditing()
        let halfWidth = max(0.001, camera.radius * camera.scale * 0.55)
        sketchSupportDatums = DatumPlane.allCases.map { ViewportDatum(plane: $0, halfWidth: halfWidth) }
        error = nil
        viewportGeneration = UUID()
    }

    func selectSketchSupport(_ selection: ViewportPick.Selection, generation: UUID) {
        guard generation == viewportGeneration, isChoosingSketchPlane, canPickInViewport else { return }
        switch selection {
        case .datum(let plane):
            guard sketchSupportDatums.contains(where: { $0.plane == plane }) else { return }
            sketchDatum = plane
            sketchSupportDatums = []
            beginSketch(plane: plane)
        case .solid(let pick):
            guard pick.kind == .face, let body = visibleGeometry.first(where: { $0.version == pick.version }),
                  body.scene.mesh.planarFaceKeys.contains(where: { body.scene.mesh.faceReferences[$0] == pick.key }) else { return }
            beginSketch(on: pick, in: body)
        case .sketch:
            break
        }
    }

    func beginSketch(plane: DatumPlane = .xy, onFace: Bool = false) {
        guard !editing else { return }
        if onFace {
            guard let pick = planarSupport, let body = part.versions[pick.version] else { return }
            beginSketch(on: pick, in: body)
        } else {
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: SketchFrame(plane), support: .datum(plane)))
        }
    }

    private func beginSketch(on pick: Pick, in body: EvaluatedBody) {
        let name = availableFeatureName("Sketch")
        run { document in
            let frame = try await document.geometry.frame(of: pick.key, on: body.scene.solid)
            try Task.checkCancellation()
            document.sketchSupportDatums = []
            document.showSketch(SketchSession(name: name, frame: frame, support: .face(pick.version, pick.key)))
        }
    }

    func showSketch(_ session: SketchSession) {
        var session = session
        if case .face(let version, let key) = session.support {
            session.draft.coordinateSpace = .planarFace
            if let mesh = part.versions[version]?.scene.mesh {
                session.supportOutline = SketchSupportOutline(mesh: mesh, face: mesh.preferredFaceReference(key),
                                                              frame: session.frame)
            }
        } else {
            session.draft.coordinateSpace = .datum
        }
        finishMeasurement()
        saveViewForEditing()
        sketchTools.reset()
        inspectingSolidDuringSketch = false
        sketch = session
        sketchEditFeedback = SketchEditFeedback()
        picks = []
        error = nil
    }

    func editSketch(_ change: @escaping (inout SketchDraft) throws -> Void) {
        enqueueSketchEdit(SketchEdit { draft in
            try change(&draft)
            return []
        })
    }

    func trimSketch(_ trim: SketchTrim, releasingConstraints: Bool) {
        enqueueSketchEdit(SketchEdit { try $0.applyTrim(trim, releasingConstraints: releasingConstraints) })
    }

    func addSketchConstraint(_ choice: SketchDraft.ConstraintChoice, amount: Double?, id: CADID) {
        editSketch { draft in
            guard let current = draft.constraintChoices(for: choice.references).first(where: { $0.kind == choice.kind }) else {
                throw SketchError.invalid("Choose a constraint that fits the current geometry and is not already applied.")
            }
            let value = current.kind.hasScalar ? amount.map(SketchConstraint.Value.scalar) : current.currentValue
            draft.constraints.append(SketchConstraint(current.kind, current.references, value, id: id))
        }
    }

    func dragSketchPoint(_ point: SketchRef, to position: Point2, cursorTolerance: Double? = nil) {
        enqueueSketchEdit(SketchEdit(key: .point(point), drag: .init(point, to: position, cursorTolerance: cursorTolerance)))
    }

    func replaceSketchConstraint(_ id: CADID, with replacement: SketchConstraint?, scrubbing: Bool) {
        let field = SketchDimensionField.scalar(id)
        let editedFields: Set<SketchDimensionField> = switch replacement?.value {
        case .scalar: [field]
        case .point: [.coordinate(id, 0), .coordinate(id, 1)]
        case nil: []
        }
        enqueueSketchEdit(SketchEdit(key: scrubbing ? .dimension(field) : nil,
                                     dimensionFields: editedFields) { draft in
            guard let index = draft.constraints.firstIndex(where: { $0.id == id }) else { return [] }
            if let replacement { draft.constraints[index] = replacement }
            else { draft.constraints.remove(at: index) }
            return []
        })
    }

    func scrubSketchCoordinate(_ id: CADID, axis: Int, to value: Double) {
        guard (0..<2).contains(axis) else { return }
        let field = SketchDimensionField.coordinate(id, axis)
        enqueueSketchEdit(SketchEdit(key: .dimension(field), dimensionFields: [field]) { draft in
            guard let index = draft.constraints.firstIndex(where: { $0.id == id }),
                  case .point(var point) = draft.constraints[index].value else { return [] }
            point[axis] = value
            draft.constraints[index].value = .point(point)
            return []
        })
    }

    private func enqueueSketchEdit(_ edit: SketchEdit) {
        guard sketch != nil, !isWorking else { return }
        if let key = edit.key, pendingSketchEdits.last?.key == key {
            pendingSketchEdits[pendingSketchEdits.count - 1] = edit
        } else {
            pendingSketchEdits.append(edit)
        }
        guard solveDraft == nil else { return }
        let revision = sketchRevision
        solveDraft = Task { [weak self] in
            while let self, !Task.isCancelled, self.sketchRevision == revision,
                  !self.pendingSketchEdits.isEmpty {
                await self.solveSketchEdit(self.pendingSketchEdits.removeFirst(), revision: revision)
            }
            if self?.sketchRevision == revision { self?.solveDraft = nil }
        }
    }

    @discardableResult
    private func solveSketchEdit(_ edit: SketchEdit, revision: Int) async -> Bool {
        guard var session = sketch else { return false }
        let old = session.draft
        var proposed = old
        let suggestedJoints: [SketchConstraint]
        do { suggestedJoints = try edit.change(&proposed) }
        catch {
            report(error)
            return false
        }

        let input = proposed
        let drag = edit.drag
        let worker = Task.detached(priority: .userInitiated) {
            let solver = SketchSolver()
            var solution = try solver.solve(input, drag: drag)
            guard solution.status.accepted else { return solution }
            // A new endpoint can already be fixed by the retained constraints.
            // Keep automatic joints only when each adds an independent relation.
            for joint in suggestedJoints {
                try Task.checkCancellation()
                var joined = solution.sketch
                joined.constraints.append(joint)
                let attempt = try solver.solve(joined)
                if attempt.status.accepted { solution = attempt }
            }
            return solution
        }
        do {
            let solution = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            guard sketchRevision == revision, !Task.isCancelled else { return false }
            if solution.status.accepted {
                session.draft = solution.sketch
                session.status = solution.status
                session.degreesOfFreedom = solution.degreesOfFreedom
                sketch = session
                if drag == nil {
                    profileIssues = []
                    var feedback = sketchEditFeedback
                    feedback.other = nil
                    if !feedback.dimensions.isEmpty {
                        let existing = Set(solution.sketch.constraints.filter { $0.value != nil }.map(\.id))
                        feedback.dimensions = feedback.dimensions.filter {
                            existing.contains($0.key.constraint) && !edit.dimensionFields.contains($0.key)
                        }
                    }
                    sketchEditFeedback = feedback
                    error = feedback.summary?.message
                }
                return true
            } else if drag == nil {
                rejectSketchEdit(edit, from: old, to: proposed, message: solution.status.rawValue)
            }
        } catch {
            guard sketchRevision == revision, !Task.isCancelled, drag == nil else { return false }
            rejectSketchEdit(edit, from: old, to: proposed, message: error.localizedDescription)
        }
        return false
    }

    private func rejectSketchEdit(_ edit: SketchEdit, from old: SketchDraft, to proposed: SketchDraft, message: String) {
        var feedback = sketchEditFeedback
        if edit.dimensionFields.isEmpty {
            feedback.other = RejectedSketchEdit(from: old, to: proposed, message: message)
        } else {
            feedback.other = nil
            for field in edit.dimensionFields {
                guard let constraint = old.constraints.first(where: { $0.id == field.constraint }) else { continue }
                feedback.dimensions[field] = RejectedSketchEdit(constraints: [constraint.id],
                                                               entities: Set(constraint.refs.compactMap(\.entityId)),
                                                               message: message)
            }
        }
        sketchEditFeedback = feedback
        error = message
    }

    func clearRejectedSketchEdit(for id: CADID, field: SketchDimensionField? = nil) {
        var feedback = sketchEditFeedback
        if let field {
            guard feedback.dimensions.removeValue(forKey: field) != nil else { return }
        } else {
            guard rejectedSketchEdit?.constraints.contains(id) == true else { return }
            if feedback.other?.constraints.contains(id) == true { feedback.other = nil }
            feedback.dimensions = feedback.dimensions.filter { $0.key.constraint != id }
        }
        sketchEditFeedback = feedback
        error = feedback.summary?.message
    }

    func applySketchDimension(_ id: CADID, edit: SketchDimensionEdit) {
        enqueueSketchEdit(sketchDimensionEdits([id: edit]))
    }

    private func sketchDimensionEdits(_ edits: [CADID: SketchDimensionEdit]) -> SketchEdit {
        let fields = Set(edits.flatMap { $0.value.fields(of: $0.key) })
        return SketchEdit(dimensionFields: fields) { draft in
            var remaining = edits
            for index in draft.constraints.indices {
                let constraint = draft.constraints[index]
                guard let edit = remaining.removeValue(forKey: constraint.id) else { continue }
                guard let value = edit.applying(to: constraint.value) else {
                    throw SketchError.invalid("A pending dimension no longer matches its constraint.")
                }
                draft.constraints[index].value = value
            }
            guard remaining.isEmpty else {
                throw SketchError.invalid("A pending dimension is no longer in this sketch.")
            }
            return []
        }
    }

    func finishSketch(applying edits: [CADID: SketchDimensionEdit] = [:]) {
        guard let session = sketch, !isWorking else { return }
        let previous = solveDraft
        run { document in
            await previous?.value
            try Task.checkCancellation()
            let edit = document.sketchDimensionEdits(edits)
            let openFeedback = document.sketchEditFeedback
            let otherDriving = document.sketch?.draft.constraints.filter {
                $0.value != nil && openFeedback.other?.constraints.contains($0.id) == true
            }.map(\.id) ?? []
            let blocked = !openFeedback.dimensions.isEmpty || !otherDriving.isEmpty
            let targetsRejection = !edit.dimensionFields.isDisjoint(with: openFeedback.dimensions.keys)
                || !Set(otherDriving).isDisjoint(with: edits.keys)
            if blocked && !targetsRejection {
                document.error = openFeedback.summary?.message
                return
            }
            if !edit.dimensionFields.isEmpty {
                guard await document.solveSketchEdit(edit, revision: document.sketchRevision) else { return }
            }
            guard document.sketchEditFeedback.dimensions.isEmpty else { return }
            guard let current = document.sketch, current.id == session.id else { return }
            let feature = Feature(.sketch(SketchParameters(frame: current.frame, draft: current.draft)),
                                  inputs: [current.support], name: current.name, id: current.id, enabled: current.enabled)
            let candidate = try await document.prepareCandidate(for: feature)
            if !candidate.downstreamProblems.isEmpty { document.review(candidate) }
            else { try document.accept(candidate, selection: feature.id) }
        }
    }

    func canBegin(_ kind: ModelCommand.Kind) -> Bool {
        guard !editing else { return false }
        switch kind {
        case .extrude, .revolve: return !part.sketches.isEmpty
        case .cut: return !part.sketches.isEmpty && !part.bodies.isEmpty
        case .hole: return planarSupport != nil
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
        finishMeasurement()
        if kind == .hole {
            beginHole()
            return
        }
        let profiles = part.package.manifest.features.filter { part.sketches[$0.id] != nil }
        let profile = profiles.first { $0.id == selectedFeature }
            ?? profiles.last { kind != .revolve || !axes(in: $0.id).isEmpty }
            ?? profiles.last
        let support: BodyVersion?
        if case .face(let version, _) = profile?.inputs.first, kind.usesProfile {
            support = part.active[version.bodyId]
        } else {
            support = nil
        }
        let focused = focusedBodies
        let target = focused.count > 1 ? nil : focused.first?.version ?? support ?? part.visibleBodies.first?.version
        let tool = kind == .boolean ? part.visibleBodies.first { $0.id != target?.bodyId }?.version : nil
        let amount = kind == .revolve ? "360" : Dimensions.format(kind.usesEdges ? 1 : 8, unit: unit)
        command = ModelCommand(kind: kind, profile: profile?.id, target: target, amount: amount,
                               axis: axes(in: profile?.id).first?.id, tool: tool)
        command?.loadPattern(nil, unit: unit)
        if let target {
            if kind == .cut && support == target { command?.direction = .reverse }
            if kind.usesEdges {
                command?.edges = picks.filter { $0.version == target && $0.kind == .edge && !$0.key.isEmpty }.map(\.key)
            }
        }
        error = nil
        viewportGeneration = UUID()
    }

    private var planarSupport: Pick? {
        guard picks.count == 1, let pick = picks.first, pick.kind == .face, part.active[pick.version.bodyId] == pick.version,
              let mesh = part.versions[pick.version]?.scene.mesh,
              mesh.planarFaceKeys.contains(where: { mesh.faceReferences[$0] == pick.key }) else { return nil }
        return pick
    }

    private func beginHole() {
        guard let pick = planarSupport, let body = part.versions[pick.version] else { return }
        run { document in
            let frame: SketchFrame
            do {
                frame = try await document.geometry.frame(of: pick.key, on: body.scene.solid)
            } catch let failure as GeometryFailure where failure.kind == .reference {
                throw SketchError.invalid("Select one planar face to place the hole.")
            }
            let location: SIMD3<Double>
            if let hit = pick.location {
                location = try await document.geometry.closestPoint(to: hit, onPlanarFace: pick.key, of: body.scene.solid)
            } else {
                let (_, centroid) = try await document.geometry.measure(body.scene.solid, key: pick.key, kind: .area)
                if try await document.geometry.contains(centroid, onPlanarFace: pick.key, of: body.scene.solid) {
                    location = centroid
                } else {
                    let sample = document.largestTriangleCenter(on: pick.key, mesh: body.scene.mesh) ?? centroid
                    location = try await document.geometry.closestPoint(to: sample, onPlanarFace: pick.key, of: body.scene.solid)
                }
            }
            try Task.checkCancellation()
            var command = ModelCommand(kind: .hole, target: pick.version, amount: "")
            command.hole = HoleCommandDraft(frame: frame, support: .face(pick.version, pick.key), unit: document.unit)
            command.hole?.place(at: location, unit: document.unit)
            command.loadPattern(nil, unit: document.unit)
            document.command = command
        }
    }

    private func largestTriangleCenter(on face: String, mesh: DisplayMesh) -> SIMD3<Double>? {
        guard let ordinal = mesh.faceReferences.first(where: { $0.value == face })?.key else { return nil }
        var bestArea = 0.0
        var center: SIMD3<Double>?
        for (index, key) in mesh.faceKeys.enumerated() where key == ordinal {
            let offset = index * 3
            let a = mesh.vertices[Int(mesh.indices[offset])].position
            let b = mesh.vertices[Int(mesh.indices[offset + 1])].position
            let c = mesh.vertices[Int(mesh.indices[offset + 2])].position
            let area = simd_length_squared(simd_cross(b - a, c - a))
            if area > bestArea {
                bestArea = area
                center = (a + b + c) / 3
            }
        }
        return center.map { mesh.origin + $0 }
    }

    func replaceSelectedFace() {
        guard let feature = selectedRecord, !editing,
              let support = feature.inputs.first(where: { if case .face = $0 { true } else { false } }),
              case .face(let previous, _) = support else { return }
        finishMeasurement()
        showFaceRepair(.feature(feature), before: feature.id, preferredBody: previous.bodyId)
    }

    var canChangeHoleSupport: Bool {
        command?.hole != nil && confirmation == nil && !fileFinalizing && (!isWorking || isPreviewing)
    }

    func changeHoleSupport() {
        guard canChangeHoleSupport, let command else { return }
        saveViewForEditing()
        let parked = FaceReferenceRepair.HoleEdit(command: command, camera: camera, patternPick: holePatternPick,
                                                  automaticPreview: automaticPreview,
                                                  resumePreview: (preview != nil || isPreviewing) && error == nil && inputIssue == nil,
                                                  error: error, inputIssue: inputIssue)
        cancelLoad()
        self.command = nil
        preview = nil
        automaticPreview = false
        holePatternPick = nil
        inputIssue = nil
        showFaceRepair(.hole(parked), before: command.id, preferredBody: command.target?.bodyId)
    }

    private func showFaceRepair(_ source: FaceReferenceRepair.Source, before feature: CADID, preferredBody: CADID?) {
        let bodies = part.bodies(before: feature).filter { body in
            let mesh = body.scene.mesh
            return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil }
        }
        var repair = FaceReferenceRepair(source: source, bodies: bodies)
        if let preferred = bodies.first(where: { $0.id == preferredBody }) ?? bodies.first {
            repair.support = .body(preferred.version)
        } else if repair.allowsDatum {
            repair.support = .datum(.xy)
            repair.frame = SketchFrame(.xy)
        }
        saveViewForEditing()
        faceRepair = repair
        picks = []
        error = nil
        viewportGeneration = UUID()
        fit()
    }

    func selectReplacementSupport(_ support: FaceReferenceRepair.Support?) {
        guard var repair = faceRepair, repair.support != support else { return }
        switch support {
        case .body(let version):
            guard repair.bodies.contains(where: { $0.version == version }) else { return }
            repair.frame = nil
        case .datum(let plane):
            guard repair.allowsDatum else { return }
            repair.frame = SketchFrame(plane)
        case nil:
            repair.frame = nil
        }
        if isWorking { cancelLoad() }
        repair.support = support
        repair.faceKey = nil
        faceRepair = repair
        picks = []
        error = nil
        viewportGeneration = UUID()
        fit()
    }

    func selectReplacementFace(_ key: String?) {
        guard var repair = faceRepair, let body = repair.body else { return }
        let mesh = body.scene.mesh
        if let key, !mesh.planarFaceKeys.contains(where: { mesh.faceReferences[$0] == key }) {
            error = "Select a planar face with a persistent reference."
            return
        }
        if isWorking { cancelLoad() }
        repair.faceKey = key
        repair.frame = nil
        faceRepair = repair
        picks = []
        error = nil
        viewportGeneration = UUID()
        guard let key = key, let original = repair.originalFrame else { return }
        run { document in
            let frame = try await document.geometry.frame(of: key, on: body.scene.solid)
            try Task.checkCancellation()
            document.faceRepair?.frame = try original.reattached(to: frame)
            document.picks = [Pick(kind: .face, version: body.version, key: key)]
            document.viewportGeneration = UUID()
        }
    }

    func continueFaceRepair() {
        guard !isWorking, let repair = faceRepair, let frame = repair.frame else { return }
        let support: FeatureInput
        switch repair.support {
        case .datum(let plane): support = .datum(plane)
        case .body(let version):
            guard let key = repair.faceKey else { return }
            support = .face(version, key)
        case nil: return
        }
        switch repair.source {
        case .feature(let feature):
            switch feature.parameters {
            case .sketch(let parameters):
                faceRepair = nil
                openSketchEditor(feature, parameters, frame: frame, support: support)
                if sketch?.status == nil { editSketch { _ in } }
            case .hole(let parameters):
                guard case .face(let version, _) = support else { return }
                faceRepair = nil
                openHoleEditor(feature, parameters, frame: frame, support: support, target: version)
                previewCommand()
            default: return
            }
        case .hole(let parked):
            guard case .face(let version, _) = support else { return }
            var draft = parked.command
            draft.target = version
            draft.hole?.reattach(to: frame, support: support)
            faceRepair = nil
            command = draft
            error = nil
            previewCommand()
        }
        viewportGeneration = UUID()
    }

    func cancelFaceRepair() {
        guard !fileFinalizing else { return }
        guard let repair = faceRepair, case .hole(let parked) = repair.source else {
            cancelEditing()
            return
        }
        cancelLoad()
        stopCameraTurn()
        cancelProjectionTransition()
        camera = parked.camera
        faceRepair = nil
        command = parked.command
        holePatternPick = parked.patternPick
        automaticPreview = parked.automaticPreview
        error = parked.error
        inputIssue = parked.inputIssue
        picks = []
        viewportGeneration = UUID()
        if parked.resumePreview { requestPreview(parked.command) }
    }

    func editSelected() {
        guard let feature = selectedRecord, !editing else { return }
        finishMeasurement()
        if case .blocked = part.states[feature.id],
           feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
            replaceSelectedFace()
            return
        }
        if let draft = modelDraft(for: feature) {
            command = draft
        } else if case .sketch(let parameters) = feature.parameters {
            guard let support = feature.inputs.first else { return }
            openSketchEditor(feature, parameters, support: support)
        } else if case .hole(let parameters) = feature.parameters,
                  case .target(let target)? = feature.inputs.first, let support = feature.inputs.dropFirst().first {
            if case .face(let version, let key) = support, let body = part.versions[version] {
                // A suppressed feature has no evaluated frame. Resolve it on the
                // current support before allowing click placement in the editor.
                run { document in
                    let layout = try await document.geometry.frame(of: key, on: body.scene.solid,
                                                                  preserving: parameters.frame)
                    try Task.checkCancellation()
                    document.openHoleEditor(feature, parameters, layoutFrame: layout, support: support, target: target)
                    document.viewportGeneration = UUID()
                }
            } else {
                replaceSelectedFace()
            }
        }
        viewportGeneration = UUID()
    }

    func modelDraft(for feature: Feature) -> ModelCommand? {
        let target = feature.inputs.compactMap { if case .target(let version) = $0 { version } else { nil } }.first
        let profile = feature.inputs.compactMap { if case .profile(let id) = $0 { id } else { nil } }.first
        func editor(_ kind: ModelCommand.Kind, amount: String = "", value: Double? = nil) -> ModelCommand {
            ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: kind,
                         profile: profile, target: target, amount: amount, storedAmount: value)
        }
        switch feature.parameters {
        case .extrude(let parameters):
            var draft = editor(.extrude, amount: Dimensions.format(parameters.distance, unit: unit), value: parameters.distance)
            draft.mode = parameters.mode
            draft.direction = parameters.direction
            draft.extent = parameters.extent
            draft.loadPattern(parameters.pattern, unit: unit)
            return draft
        case .hole(let parameters):
            guard let target, let support = feature.inputs.dropFirst().first,
                  let layout = part.holeLayoutFrames[feature.id] else { return nil }
            return holeDraft(feature, parameters, layoutFrame: layout, support: support, target: target)
        case .revolve(let parameters):
            var draft = editor(.revolve, amount: ModelCommand.angleText(parameters.angle), value: parameters.angle)
            draft.mode = parameters.mode
            draft.axis = parameters.axisEntityId
            return draft
        case .fillet(let radius), .chamfer(let radius):
            let kind: ModelCommand.Kind = if case .fillet = feature.parameters { .fillet } else { .chamfer }
            var draft = editor(kind, amount: Dimensions.format(radius, unit: unit), value: radius)
            draft.edgeSlots = feature.inputs.compactMap {
                if case .edge(let body, let key) = $0 { .init(body: body, key: key) } else { nil }
            }
            if let body = edgeTarget(for: draft) { draft.replacingEdgeIndex = draft.missingEdgeIndices(in: body).first }
            return draft
        case .boolean(let operation):
            var draft = editor(.boolean)
            draft.operation = operation
            draft.tool = feature.inputs.compactMap { if case .tool(let version) = $0 { version } else { nil } }.first
            return draft
        case .transform(let transform):
            var draft = editor(.transform)
            draft.storedTransform = transform
            draft.rotation = (0..<3).map { ModelCommand.angleText(transform.rotation[$0]) }
            draft.translation = (0..<3).map { Dimensions.format(transform.translation[$0], unit: unit) }
            return draft
        case .sketch, .importSTEP:
            return nil
        }
    }

    private func openSketchEditor(_ feature: Feature, _ parameters: SketchParameters,
                                  frame: SketchFrame? = nil, support: FeatureInput) {
        let solved = part.sketches[feature.id]
        showSketch(SketchSession(id: feature.id, name: feature.name, frame: frame ?? solved?.frame ?? parameters.frame,
                                 support: support, draft: solved?.solution.sketch ?? parameters.draft,
                                 status: solved?.solution.status, degreesOfFreedom: solved?.solution.degreesOfFreedom,
                                 enabled: feature.enabled))
    }

    private func openHoleEditor(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                                layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) {
        command = holeDraft(feature, parameters, frame: frame, layoutFrame: layoutFrame, support: support, target: target)
    }

    private func holeDraft(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                           layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) -> ModelCommand {
        var editor = ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: .hole,
                                  target: target, amount: "")
        editor.hole = HoleCommandDraft(parameters, frame: frame, layoutFrame: layoutFrame, support: support, unit: unit)
        editor.loadPattern(parameters.pattern, unit: unit)
        return editor
    }

    func changeCommand(livePreview: Bool = false, _ change: (inout ModelCommand) -> Void) {
        guard let previous = command, !isWorking || isPreviewing, confirmation == nil else { return }
        var value = previous
        change(&value)
        if let index = value.replacingEdgeIndex, !value.edgeSlots.indices.contains(index) { value.replacingEdgeIndex = nil }
        guard value != previous else { return }
        cancelHolePointPlacement()
        command = value
        if let bodyPickRole, !value.accepts(bodyPickRole) { self.bodyPickRole = nil }
        if let pick = holePatternPick, !pick.isAvailable(in: value) { holePatternPick = nil }
        if preview == nil && (!profileIssues.isEmpty || previous.needsTarget != value.needsTarget ||
                             previous.target != value.target || previous.tool != value.tool ||
                             previous.edgeSlots != value.edgeSlots || previous.profile != value.profile || previous.axis != value.axis) {
            viewportGeneration = UUID()
        }
        error = nil
        inputIssue = nil
        profileIssues = []
        if livePreview { automaticPreview = true }
        if automaticPreview { requestPreview(value, delay: livePreview ? .zero : .milliseconds(100)) }
    }

    func setCommandProfile(_ profile: CADID?) {
        guard let command, command.kind.usesProfile, command.profile != profile else { return }
        changeCommand { value in
            value.profile = profile
            if value.kind == .revolve { value.axis = axes(in: profile).first?.id }
        }
    }

    func previewCommand() {
        guard let command, !isWorking, !isPlacingHolePoint, confirmation == nil else { return }
        automaticPreview = true
        requestPreview(command)
    }

    func toggleHolePatternPick(_ pick: HolePatternPick) {
        guard let command, pick.isAvailable(in: command),
              confirmation == nil, !isWorking || isPreviewing else { return }
        cancelHolePointPlacement()
        if holePatternPick == pick {
            holePatternPick = nil
            inputIssue = nil
            error = nil
        } else {
            showCommandInputs()
            holePatternPick = pick
        }
    }

    func showCommandInputs() {
        guard command != nil, confirmation == nil, !isWorking || isPreviewing else { return }
        cancelHolePointPlacement()
        automaticPreview = false
        if isPreviewing { cancelLoad() }
        preview = nil
        if inputIssue == nil { error = nil }
        profileIssues = []
        viewportGeneration = UUID()
    }

    private func requestPreview(_ command: ModelCommand, delay: Duration = .zero) {
        let feature: Feature
        do {
            feature = try command.feature(unit: unit)
            try validateSelection(for: command, feature: feature)
        } catch {
            if isPreviewing { cancelLoad(keepingPreview: true) }
            inputIssue = error as? ModelInputError ?? ModelInputError(error.localizedDescription)
            self.error = error.localizedDescription
            return
        }
        inputIssue = nil
        holePatternPick = nil
        if bodyPickRole != nil {
            bodyPickRole = nil
            viewportGeneration = UUID()
        }
        if !isPreviewing {
            run(previewing: true) { try await $0.evaluatePendingPreviews() }
        }
        pendingPreview = PreviewRequest(feature: feature, earliest: .now.advanced(by: delay))
    }

    private func validateSelection(for command: ModelCommand, feature: Feature) throws {
        if case .extrude(let parameters) = feature.parameters, case .circular(let pattern)? = parameters.pattern,
           let profile = command.profile, let sketch = part.sketches[profile] {
            try pattern.validateCenter(in: sketch.solution.sketch.coordinateSpace)
        }
        let available = command.needsTarget ? part.bodies(before: command.id) : []
        for input in feature.inputs {
            switch input {
            case .profile(let profile) where part.sketches[profile] == nil:
                throw ModelInputError("Select an available sketch profile.", fields: .profile)
            case .target(let target) where !available.contains(where: { $0.version == target }):
                throw ModelInputError("Select an available target body.", fields: .target)
            case .tool(let tool) where !available.contains(where: { $0.version == tool }):
                throw ModelInputError("Select an available tool body.", fields: .tool)
            case .edge(let target, let edge):
                guard let mesh = part.versions[target]?.scene.mesh,
                      mesh.edgeReferences.values.contains(mesh.preferredEdgeReference(edge)) else {
                    throw ModelInputError("Replace the missing edge in the selection.", fields: .edges)
                }
            default:
                break
            }
        }
        if command.kind == .revolve, !axes(in: command.profile).contains(where: { $0.id == command.axis }) {
            throw ModelInputError("Select a construction line from this sketch.", fields: .axis)
        }
    }

    private func evaluatePendingPreviews() async throws {
        let clock = ContinuousClock()
        while let request = pendingPreview {
            try Task.checkCancellation()
            if request.earliest > clock.now {
                try await clock.sleep(until: request.earliest)
                continue
            }
            pendingPreview = nil
            do {
                let candidate = try await prepareCandidate(for: request.feature)
                // Intermediate samples may be displayed during a drag. Only the
                // settled preview of the most recent input can enable Apply.
                preview = candidate
                profileIssues = []
                viewportGeneration = UUID()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if pendingPreview != nil { continue }
                preview = nil
                viewportGeneration = UUID()
                if let failure = error as? GeometryFailure, !failure.fields.isEmpty {
                    var key: String?
                    if failure.fields.contains(.edges), let index = failure.inputIndex {
                        let selectedEdges = request.feature.inputs.compactMap { input -> String? in
                            if case .edge(_, let key) = input { return key }
                            return nil
                        }
                        if selectedEdges.indices.contains(index) { key = selectedEdges[index] }
                    }
                    inputIssue = ModelInputError(failure.message, fields: failure.fields, subshapeKey: key)
                }
                throw error
            }
        }
    }

    var canEditProblemProfile: Bool { problemProfile != nil }

    private var problemProfile: Feature? {
        guard let command, let profile = command.profile, part.sketches[profile] != nil else { return nil }
        let axisNeedsRepair = command.kind == .revolve &&
            (inputIssue?.fields.contains(.axis) == true || !axes(in: profile).contains { $0.id == command.axis })
        guard !profileIssues.isEmpty || axisNeedsRepair else { return nil }
        return part.package.manifest.features.first { $0.id == profile }
    }

    func editProblemProfile() {
        guard !isWorking, confirmation == nil, let command, let feature = problemProfile,
              case .sketch(let parameters) = feature.parameters, let support = feature.inputs.first else { return }
        let repair = ProfileRepair(command: command, selectedFeature: selectedFeature, selectedBody: selectedBody,
                                   picks: picks, error: error, inputIssue: inputIssue, entities: profileIssues,
                                   automaticPreview: automaticPreview)
        closeEditor()
        selectFeature(feature.id)
        openSketchEditor(feature, parameters, support: support)
        profileRepair = repair
        profileIssues = repair.entities
        error = repair.error
    }

    private func resumeProfileCommand(_ repair: ProfileRepair, repaired: Bool) {
        selectedFeature = repair.selectedFeature
        selectedBody = repair.selectedBody
        command = repair.command
        if !repaired {
            picks = repair.picks
            error = repair.error
            inputIssue = repair.inputIssue
            profileIssues = repair.entities
            automaticPreview = repair.automaticPreview
        }
        viewportGeneration = UUID()
    }

    func applyPreview() {
        guard canApplyPreview, let candidate = preview else { return }
        if !candidate.downstreamProblems.isEmpty { review(candidate) }
        else { commit(candidate) }
    }

    private func review(_ candidate: PartHistory.Candidate) {
        reviewView = .proposed
        confirmation = candidate
        viewportGeneration = UUID()
    }

    func setReviewView(_ view: ReviewView) {
        guard confirmation != nil, reviewView != view else { return }
        reviewView = view
        viewportGeneration = UUID()
    }

    func reviewFitView(for featureID: CADID, section: ViewportSection? = nil) -> ReviewView? {
        guard let confirmation, confirmation.downstreamProblems.contains(where: { $0.id == featureID }) else { return nil }
        func hasGeometry(in evaluation: PartEvaluation) -> Bool {
            reviewBodies(for: featureID, in: evaluation).contains {
                section?.retainsAny(of: $0.scene.properties) ?? true
            }
        }
        if hasGeometry(in: displayPart) { return reviewView }
        let other: ReviewView = reviewView == .proposed ? .current : .proposed
        return hasGeometry(in: other == .current ? part : confirmation.result) ? other : nil
    }

    func fitReviewGeometry(for featureID: CADID, section: ViewportSection? = nil) {
        guard let confirmation, let view = reviewFitView(for: featureID, section: section) else { return }
        let evaluation = view == .current ? part : confirmation.result
        let caps = view == reviewView && section == solidViewport?.fittingSection ? fittingCaps : [:]
        var bounds = ViewBounds()
        for body in reviewBodies(for: featureID, in: evaluation) {
            bounds.include(body, in: section, caps: caps[body.version] ?? [])
        }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        if reviewFitRestore == nil {
            var saved = camera
            saved.projection = camera.projection
            reviewFitRestore = saved
        }
        stopCameraTurn()
        setReviewView(view)
        camera.fit(minimum: minimum, maximum: maximum)
    }

    private func reviewBodies(for featureID: CADID, in evaluation: PartEvaluation) -> [EvaluatedBody] {
        guard let feature = evaluation.package.manifest.features.first(where: { $0.id == featureID }) else { return [] }
        let visible = evaluation.visibleBodies
        let outputs = Set(feature.outputs.map(\.bodyId))
        let resultingBodies = visible.filter { outputs.contains($0.id) }
        if !resultingBodies.isEmpty { return resultingBodies }
        let inputs = Set(feature.inputs.compactMap { input -> CADID? in
            switch input {
            case .target(let version), .tool(let version), .face(let version, _): return version.bodyId
            default: return nil
            }
        })
        return visible.filter { inputs.contains($0.id) }
    }

    func keepChange() { if let confirmation { commit(confirmation) } }

    func cancelCommand() {
        guard !fileFinalizing else { return }
        if confirmation != nil {
            cancelSketchEditing()
            return
        }
        if !commandSearch {
            if faceRepair != nil {
                cancelFaceRepair()
                return
            }
            if let pick = holePatternPick {
                toggleHolePatternPick(pick)
                return
            }
            if let bodyPickRole {
                toggleBodyPicking(for: bodyPickRole)
                return
            }
        }
        guard sketch != nil, !commandSearch else {
            cancelEditing()
            return
        }
        if isWorking {
            cancelLoad()
        } else if inspectingSolidDuringSketch {
            switchWorkspace(to: .sketch)
        } else {
            sketchTools.cancelInteraction()
        }
    }

    func cancelSketchEditing() {
        let resume = fileFinalizing || commandSearch || sketch == nil ? nil : profileRepair
        cancelEditing()
        if let resume { resumeProfileCommand(resume, repaired: false) }
    }

    func cancelEditing() {
        guard !fileFinalizing else { return }
        if commandSearch {
            commandSearch = false
            return
        }
        if !editing, measurementMode != nil {
            finishMeasurement()
            return
        }
        if !editing {
            picks = []
            selectedBody = nil
            selectedFeature = nil
        }
        resolveImport(accept: false)
        cancelLoad()
        if let reviewFitRestore {
            stopCameraTurn()
            cancelProjectionTransition()
            camera = reviewFitRestore
        }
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

    func renameSelected(_ name: String) -> String? {
        guard let feature = selectedRecord, !editing else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count) else {
            error = "Enter a name of 1 to 128 characters."
            return nil
        }
        error = nil
        if trimmed != feature.name {
            mutate { package in
                if let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }) {
                    package.manifest.features[index].name = trimmed
                }
            }
        }
        return trimmed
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
                var unused = Set(parts.map(\.payloadPath))
                for remaining in $0.manifest.features {
                    guard case .importSTEP(_, let solids) = remaining.parameters else { continue }
                    unused.subtract(solids.map(\.payloadPath))
                }
                $0.manifest.payloads.removeAll { unused.contains($0.path) }
                for path in unused { $0.geometry[path] = nil }
            }
        }
    }

    func selectBody(_ id: CADID) {
        guard part.active[id] != nil else { return }
        picks = []
        selectedFeature = nil
        selectedBody = id
    }

    func selectFeature(_ id: CADID) {
        guard part.package.manifest.features.contains(where: { $0.id == id }) else { return }
        picks = []
        selectedBody = nil
        selectedFeature = id
    }

    func canPickBody(for role: ModelCommand.BodyRole) -> Bool {
        guard let command, command.accepts(role), confirmation == nil, !isWorking || isPreviewing else { return false }
        let visible = Set(part.package.manifest.bodies.filter(\.visible).map(\.id))
        return part.bodies(before: command.id).contains {
            visible.contains($0.id) && (role != .tool || $0.id != command.target?.bodyId)
        }
    }

    func toggleBodyPicking(for role: ModelCommand.BodyRole) {
        if bodyPickRole == role {
            bodyPickRole = nil
            viewportGeneration = UUID()
        } else if canPickBody(for: role) {
            showCommandInputs()
            bodyPickRole = role
        }
    }

    func setCommandBody(_ version: BodyVersion?, for role: ModelCommand.BodyRole) {
        guard let command, command.accepts(role), confirmation == nil, !isWorking || isPreviewing else { return }
        if role == .tool, let version, version.bodyId == command.target?.bodyId {
            let issue = ModelInputError("Choose a different body as the tool.", fields: .tool)
            inputIssue = issue
            error = issue.message
            return
        }
        if version != nil && bodyPickRole != nil {
            if error == inputIssue?.message { error = nil }
            inputIssue = nil
            bodyPickRole = nil
            viewportGeneration = UUID()
        }
        // An edit retains the authored edge slots. A slot's body version
        // stays fixed until the user explicitly replaces that edge.
        let editingFinish = command.kind.usesEdges && part.package.manifest.features.contains { $0.id == command.id }
        if editingFinish, role == .target, version != command.target, preview != nil || isPreviewing {
            showCommandInputs()
        }
        changeCommand { value in
            switch role {
            case .target:
                guard value.target != version else { return }
                value.target = version
                if !editingFinish { value.edgeSlots.removeAll() }
                value.replacingEdgeIndex = edgeTarget(for: value).flatMap { value.missingEdgeIndices(in: $0).first }
                if let version, value.tool?.bodyId == version.bodyId { value.tool = nil }
            case .tool:
                value.tool = version
            }
        }
    }

    func edgeTarget(for command: ModelCommand) -> EvaluatedBody? {
        guard command.kind.usesEdges, let version = command.target else { return nil }
        return part.bodies(before: command.id).first { $0.version == version }
    }

    func replaceCommandEdge(at index: Int) {
        guard let command, let body = edgeTarget(for: command),
              command.missingEdgeIndices(in: body).contains(index), confirmation == nil else { return }
        showCommandInputs()
        self.command?.replacingEdgeIndex = index
    }

    func removeMissingCommandEdge(at index: Int) {
        guard let command, let body = edgeTarget(for: command),
              command.missingEdgeIndices(in: body).contains(index) else { return }
        changeCommand { value in
            value.edgeSlots.remove(at: index)
            if let active = value.replacingEdgeIndex {
                if active == index { value.replacingEdgeIndex = value.missingEdgeIndices(in: body).first }
                else if active > index { value.replacingEdgeIndex = active - 1 }
            }
        }
    }

    func selectCommandEdge(_ key: String, toggling: Bool) {
        guard let command, let body = edgeTarget(for: command) else { return }
        let mesh = body.scene.mesh
        guard mesh.edgeReferences.values.contains(key) else { return }
        let selected = command.edgeSlots.firstIndex { $0.body == body.version && mesh.preferredEdgeReference($0.key) == key }
        let replacement = ModelCommand.EdgeSlot(body: body.version, key: key)
        if let index = command.replacingEdgeIndex, command.missingEdgeIndices(in: body).contains(index) {
            guard selected == nil else {
                error = "This edge is already selected. Choose a different replacement."
                return
            }
            changeCommand { value in
                value.edgeSlots[index] = replacement
                value.replacingEdgeIndex = value.missingEdgeIndices(in: body).first
            }
        } else {
            changeCommand { value in
                if !toggling { value.edgeSlots = [selected.map { command.edgeSlots[$0] } ?? replacement] }
                else if let selected { value.edgeSlots.remove(at: selected) }
                else { value.edgeSlots.append(replacement) }
            }
        }
    }

    func selectSketchPath(_ reference: ViewportSketchPath.Reference, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, canPickInViewport, measurementMode == nil, faceRepair == nil,
              bodyPickRole == nil else { return }
        let id = reference.profile
        if let command {
            guard command.kind.usesProfile else { return }
            if reference.isAxis {
                guard command.kind == .revolve, command.profile == id,
                      axes(in: id).contains(where: { $0.id == reference.entity }) else { return }
                changeCommand { $0.axis = reference.entity }
            } else if profileAvailableInViewport(id, for: command) {
                setCommandProfile(id)
            }
        } else {
            guard !reference.isAxis, part.sketches[id] != nil, part.sketchVisible(id) else { return }
            if additive && selectedFeature == id {
                selectedFeature = nil
            } else {
                selectFeature(id)
            }
        }
    }

    func profileAvailableInViewport(_ id: CADID, for command: ModelCommand) -> Bool {
        guard part.sketches[id] != nil, part.sketchVisible(id) || command.profile == id else { return false }
        return part.package.manifest.features.prefix { $0.id != command.id }.contains { $0.id == id }
    }

    func select(_ pick: Pick?, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration else { return }
        if let repair = faceRepair {
            if let pick, pick.kind == .face, pick.version == repair.body?.version {
                selectReplacementFace(pick.key)
            } else if pick == nil {
                selectReplacementFace(nil)
            }
            return
        }
        guard canPickInViewport else { return }
        if let role = bodyPickRole {
            guard let pick else { setCommandBody(nil, for: role); return }
            guard pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) else { return }
            setCommandBody(pick.version, for: role)
            return
        }
        if let pick, pick.kind == .body, measurementMode == .volume,
           visibleGeometry.contains(where: { $0.version == pick.version }) {
            if additive && focusedBody?.id == pick.version.bodyId { clearMeasurementSelection() }
            else { selectBody(pick.version.bodyId) }
            return
        }
        if let kind = measurementMode?.pickKind, let pick, pick.kind != kind { return }
        guard pick?.kind != .body else { return }
        if let command, command.hole != nil {
            if let pick { placeHolePoint(from: pick, in: command, generation: generation) }
            return
        }
        if let pick {
            if command == nil { selectedFeature = nil }
            let isInspectionPick = command == nil && pick.meshOrdinal != nil && part.active[pick.version.bodyId] == pick.version
            guard !pick.key.isEmpty || isInspectionPick else {
                selectedBody = pick.version.bodyId
                let message = "This subshape has no unique persistent reference. Select a different one."
                if measurementMode != nil {
                    if !additive { picks = [] }
                    measurementTask?.cancel()
                    measurement = .failed(message)
                } else { error = message }
                return
            }
            if command?.kind.usesEdges == true, command?.target == pick.version, pick.kind == .edge {
                selectCommandEdge(pick.key, toggling: additive)
            }
        } else if let command, command.kind.usesEdges {
            guard !additive, command.replacingEdgeIndex == nil, edgeTarget(for: command) != nil else { return }
            changeCommand { $0.edgeSlots.removeAll() }
        }
        if let pick, additive {
            if let index = picks.firstIndex(of: pick) { picks.remove(at: index) } else { picks.append(pick) }
        } else {
            picks = pick.map { [$0] } ?? []
            if pick == nil { selectedFeature = nil }
        }
        selectedBody = picks.last?.version.bodyId
    }

    private func cancelHolePointPlacement() {
        guard let holePointPlacement else { return }
        holePointPlacement.cancel()
        self.holePointPlacement = nil
    }

    private func placeHolePoint(from pick: Pick, in command: ModelCommand, generation: UUID) {
        guard pick.kind == .face, let location = pick.location else { return }
        cancelHolePointPlacement()
        guard let support = displayedHoleSupport(command), support.version == pick.version, support.key == pick.key,
              let solid = part.versions[pick.version]?.scene.solid else {
            let issue = ModelInputError("Click the highlighted support face to place this point.", fields: .support)
            inputIssue = issue
            error = issue.message
            return
        }
        let patternPick = holePatternPick
        let commandID = command.id
        holePointPlacement = Task { [weak self, geometry] in
            let result: Result<SIMD3<Double>, Error>
            do {
                result = .success(try await geometry.closestPoint(to: location, onPlanarFace: pick.key, of: solid))
            } catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.holePointPlacement = nil
            guard generation == self.viewportGeneration, self.holePatternPick == patternPick,
                  var positioned = self.command, positioned.id == commandID else { return }
            do {
                let point = try result.get()
                if let patternPick {
                    try positioned.placePattern(patternPick, at: point, unit: self.unit)
                    self.holePatternPick = nil
                } else {
                    positioned.hole?.place(at: point, unit: self.unit)
                }
                self.inputIssue = nil
                self.error = nil
                self.changeCommand { $0 = positioned }
            } catch {
                self.inputIssue = error as? ModelInputError ?? ModelInputError(error.localizedDescription)
                self.error = error.localizedDescription
            }
        }
    }

    func measure() {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic }
        queueMeasurement()
    }

    func setMeasurementMode(_ mode: MeasurementMode) {
        guard measurementMode != nil, !editing else { return }
        measurementMode = mode
        if let kind = mode.pickKind { picks = picks.filter { $0.kind == kind } }
        queueMeasurement()
    }

    func clearMeasurementSelection() {
        picks = []
        selectedBody = nil
        selectedFeature = nil
        queueMeasurement()
    }

    func finishMeasurement() {
        guard measurementMode != nil else { return }
        measurementTask?.cancel()
        measurementTask = nil
        measurementMode = nil
        measurement = .ready
    }

    private func queueMeasurement() {
        measurementTask?.cancel()
        guard let mode = measurementMode else { return }
        measurement = .ready
        // Read after the selection transaction so the body and subshape list
        // describe the same click. A subsequent click cancels this request.
        measurementTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let result = try await self.measureSelection(in: mode)
                guard !Task.isCancelled else { return }
                self.measurement = result.map(MeasurementState.reading) ?? .ready
            } catch {
                guard !Task.isCancelled else { return }
                self.measurement = .failed(error.localizedDescription)
            }
        }
    }

    private func measureSelection(in mode: MeasurementMode) async throws -> MeasurementReading? {
        let selection = picks
        if selection.isEmpty {
            guard mode == .volume || mode == .automatic, let body = focusedBody else { return nil }
            return MeasurementReading(mode: .volume, magnitude: body.scene.properties.volume)
        }
        func solid(for pick: Pick) throws -> Solid {
            guard !pick.key.isEmpty || pick.meshOrdinal != nil, part.active[pick.version.bodyId] == pick.version,
                  let solid = part.versions[pick.version]?.scene.solid else {
                throw SketchError.invalid("The selection is missing or ambiguous.")
            }
            return solid
        }
        if selection.count == 1, let pick = selection.first {
            if pick.kind == .vertex, mode == .automatic || mode == .distance { return nil }
            if pick.kind == .edge, mode == .automatic || mode == .length {
                measurement = .working
                let (length, _) = try await geometry.measure(solid(for: pick), key: pick.key, kind: .length, meshOrdinal: pick.meshOrdinal)
                return MeasurementReading(mode: .length, magnitude: length)
            }
            if pick.kind == .face, mode == .automatic || mode == .area {
                measurement = .working
                let (area, _) = try await geometry.measure(solid(for: pick), key: pick.key, kind: .area, meshOrdinal: pick.meshOrdinal)
                return MeasurementReading(mode: .area, magnitude: area)
            }
        }
        if (mode == .automatic || mode == .distance), selection.count == 2, selection.allSatisfy({ $0.kind == .vertex }) {
            let first = selection[0], second = selection[1]
            let from = try solid(for: first), to = try solid(for: second)
            measurement = .working
            let (_, a) = try await geometry.measure(from, key: first.key, kind: .vertex, meshOrdinal: first.meshOrdinal)
            let (_, b) = try await geometry.measure(to, key: second.key, kind: .vertex, meshOrdinal: second.meshOrdinal)
            return MeasurementReading(mode: .distance, magnitude: simd_distance(a, b), span: .init(first: a, second: b))
        }
        throw SketchError.invalid(mode.hint)
    }

    func renameBody(_ body: CADID, to name: String) -> String? {
        guard !editing, part.active[body] != nil,
              let current = part.package.manifest.bodies.first(where: { $0.id == body }) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count) else {
            error = "Enter a body name between 1 and 128 characters."
            return nil
        }
        error = nil
        if trimmed != current.name {
            mutate { package in
                if let index = package.manifest.bodies.firstIndex(where: { $0.id == body }) {
                    package.manifest.bodies[index].name = trimmed
                }
            }
        }
        return trimmed
    }

    private func mutate(affecting id: CADID? = nil, _ change: (inout PartPackage) -> Void) {
        guard !editing else { return }
        var package = part.package
        change(&package)
        run { document in
            let candidate = try await document.history.prepare(package, deletingOrSuppressing: id)
            try Task.checkCancellation()
            if candidate.downstreamProblems.isEmpty { try document.accept(candidate) }
            else { document.review(candidate) }
        }
    }

    private func availableFeatureName(_ base: String) -> String {
        let names = Set(part.package.manifest.features.map(\.name))
        guard names.contains(base) else { return base }
        var number = 2
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    private func prepareCandidate(for feature: Feature) async throws -> PartHistory.Candidate {
        var package = part.package
        var edited = feature
        if let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }) {
            let target = feature.inputs.compactMap { if case .target(let body) = $0 { body.bodyId } else { nil } }.first
            edited.outputs = package.manifest.features[index].outputs.filter {
                $0.disposition != .update || $0.bodyId == target
            }
            package.manifest.features[index] = edited
        } else {
            edited.name = availableFeatureName(edited.name)
            package.manifest.features.append(edited)
        }
        let candidate = try await history.prepare(package, editing: feature.id)
        try Task.checkCancellation()
        return candidate
    }

    private func commit(_ candidate: PartHistory.Candidate) {
        do { try accept(candidate, selection: sketch?.id ?? command?.id) }
        catch { self.error = error.localizedDescription }
    }

    private func accept(_ candidate: PartHistory.Candidate, selection: CADID? = nil) throws {
        try history.commit(candidate)
        let resume = selection == sketch?.id ? profileRepair : nil
        closeEditor()
        refresh()
        if let resume { resumeProfileCommand(resume, repaired: true) }
        else if let selection { selectFeature(selection) }
    }

    private func closeEditor() {
        sketchRevision += 1
        solveDraft?.cancel()
        solveDraft = nil
        pendingSketchEdits.removeAll()
        if let (savedCamera, savedPicks) = previousView {
            stopCameraTurn()
            cancelProjectionTransition()
            camera = savedCamera
            picks = savedPicks
        }
        previousView = nil
        reviewFitRestore = nil
        profileRepair = nil
        if sketch != nil { sketchTools.reset() }
        sketch = nil
        sketchSupportDatums = []
        inspectingSolidDuringSketch = false
        faceRepair = nil
        bodyPickRole = nil
        holePatternPick = nil
        command = nil
        automaticPreview = false
        inputIssue = nil
        sketchEditFeedback = SketchEditFeedback()
        profileIssues = []
        preview = nil
        confirmation = nil
        viewportGeneration = UUID()
    }

    private func refresh() {
        let wasEmpty = part.visibleBodies.isEmpty && entry == nil
        let previous = part
        let priorMeasurementBody = measurementMode == nil ? nil : focusedBody?.version
        part = history.current
        if let body = part.bodies.first {
            let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
            entry = Entry(name: name, scene: body.scene)
        } else { entry = nil }
        if let selectedBody, part.active[selectedBody] == nil { self.selectedBody = nil }
        if selectedRecord == nil { selectedFeature = nil }
        // A unit change can reformat the same B-rep reading without another
        // kernel request when the selected shapes were reused.
        let versions = picks.map(\.version) + [priorMeasurementBody].compactMap { $0 }
        let retainsMeasurement = measurementMode != nil && previous.package.manifest.documentId == part.package.manifest.documentId &&
            previous.package.manifest.displayLengthUnit != unit && versions.allSatisfy { version in
                part.active[version.bodyId] == version &&
                part.versions[version]?.scene.solid === previous.versions[version]?.scene.solid
            }
        if !retainsMeasurement {
            picks = []
            queueMeasurement()
        }
        viewportGeneration = UUID()
        if wasEmpty && (!part.visibleBodies.isEmpty || !part.sketches.isEmpty) { fit() }
        scheduleRecovery()
    }

    @discardableResult
    private func run(previewing: Bool = false, openingNativeFile: Bool = false, importingSTEP: Bool = false,
                     _ action: @escaping (SceneDocument) async throws -> Void) -> Task<Void, Never> {
        guard !fileFinalizing, !openingNativeFile || !saving else { return Task {} }
        cancelLoad()
        let request = revision
        error = nil
        isPreviewing = previewing
        self.openingNativeFile = openingNativeFile
        if openingNativeFile && url == nil && !dirty { waitingForInitialContents = true }
        self.importingSTEP = importingSTEP
        isWorking = true
        let operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.revision == request {
                    self.isPreviewing = false
                    self.openingNativeFile = false
                    self.importingSTEP = false
                    self.isWorking = false
                }
            }
            do {
                try await action(self)
                if openingNativeFile, self.revision == request { self.waitingForInitialContents = false }
            }
            catch is CancellationError {}
            catch {
                if self.revision == request {
                    self.error = error.localizedDescription
                    if let failure = error as? GeometryFailure, !failure.affectedSketchEntities.isEmpty {
                        self.profileIssues = failure.affectedSketchEntities
                        self.viewportGeneration = UUID()
                    }
                }
            }
        }
        load = operation
        return operation
    }
}
