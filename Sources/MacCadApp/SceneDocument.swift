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

    struct EdgeInspection {
        enum Reading {
            case working
            case measured(length: Double, centroid: SIMD3<Double>)
            case failed(String)
        }

        let pick: Pick
        let ordinal: UInt32
        var reading = Reading.working
    }

    struct CircularAlignmentGuide {
        let role: ModelCommand.AlignmentRole
        let center: SIMD3<Double>
        let normal: SIMD3<Double>
        let radius: Double
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isPreviewing = false
    @Published private(set) var importingSTEP = false
    @Published private(set) var exportProgress: ExportProgress?
    @Published var exportRequest: ExportRequest?
    @Published private(set) var error: String?
    @Published private(set) var inputIssue: ModelInputError?
    @Published private(set) var edgeInspection: EdgeInspection?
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
    private struct BodyIsolation {
        let ids: Set<CADID>
        let previousCamera: Camera
    }
    @Published private var bodyIsolation: BodyIsolation?
    enum SketchFitRequest: Equatable {
        case all(UUID)
        case selection(Paper.Bounds, UUID)
    }
    @Published private(set) var sketchFitRequest = SketchFitRequest.all(UUID())
    @Published var sketchDatum = DatumPlane.xy
    @Published private(set) var inspectingSolidDuringSketch = false
    @Published private(set) var sketchEdgeProjection: SketchEdgeProjectionDraft?
    @Published private(set) var sketchMirror: SketchMirrorDraft?
    @Published private(set) var sketchMove: SketchMoveDraft?
    @Published private(set) var sketchPattern: SketchPatternDraft?
    @Published private(set) var sketchPaste: SketchPasteDraft?
    @Published private(set) var sketchOutline: SketchOutlineDraft?
    @Published private(set) var sketchFillet: SketchFilletDraft?
    @Published private(set) var part: PartEvaluation
    @Published private var settledPreview: PartHistory.Candidate?
    @Published private var transientPreview: PartHistory.Candidate?
    var preview: PartHistory.Candidate? {
        let pickingHoleEnd = isPickingModelPlaneFace && command?.kind == .hole
        return isPickingProfileContour || isPickingHoleOmissions || pickingHoleEnd || isPickingBooleanTools
            ? nil : (transientPreview ?? settledPreview)
    }
    @Published private(set) var confirmation: PartHistory.Candidate?
    @Published private(set) var reviewView = ReviewView.proposed
    @Published private(set) var isEditingParameters = false
    @Published private(set) var featureMove: FeatureMoveDraft?
    @Published private(set) var featureInsertion: FeatureInsertionDraft?
    @Published private(set) var sketch: SketchSession?
    @Published private(set) var sketchDraftRestore = UUID()
    @Published private(set) var sketchSupportDatums: [ViewportDatum] = []
    @Published private(set) var pathPlane: PathPlaneDraft?
    @Published private(set) var midplane: MidplaneDraft?
    @Published private(set) var angledPlane: AngledPlaneDraft?
    @Published private(set) var vertexPlane: VertexPlaneDraft?
    @Published private(set) var faceRepair: FaceReferenceRepair?
    @Published private(set) var bodyPickRole: ModelCommand.BodyRole?
    @Published private var booleanToolPickSnapshot: [BodyVersion]?
    var isPickingBooleanTools: Bool { booleanToolPickSnapshot != nil }
    @Published private(set) var holePatternPick: HolePatternPick?
    @Published private var holeOmissionSnapshot: Set<HolePatternPosition>?
    var isPickingHoleOmissions: Bool { holeOmissionSnapshot != nil }
    @Published private(set) var isPickingPatternCenter = false
    @Published private(set) var isPickingModelPlaneFace = false
    @Published private(set) var isPickingRevolveAxisEdge = false
    @Published private var profileContourPickSnapshot: [CADID]?
    var isPickingProfileContour: Bool { profileContourPickSnapshot != nil }
    private(set) var alignmentReferencePick: ModelCommand.AlignmentRole?
    @Published private var draftWallPickSnapshot: [String]?
    var isPickingDraftWalls: Bool { draftWallPickSnapshot != nil }
    private var resumesPreviewAfterPlacement = false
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
    @Published private(set) var navigatorSearchRequest = UUID()
    @Published var picks: [Pick] = [] {
        didSet {
            let movedThicknessPoint = measurementMode == .wallThickness && oldValue.first?.location != picks.first?.location
            if oldValue != picks || movedThicknessPoint { queueMeasurement() }
        }
    }
    @Published private(set) var measurementMode: MeasurementMode?
    @Published private(set) var diameterSource: GeometryService.DiameterSource = .edge
    @Published private(set) var distanceSource = DistanceMeasurementSource.vertices
    @Published private(set) var angleSource = AngleMeasurementSource.faces
    @Published private(set) var measurement: MeasurementState = .ready
    @Published private(set) var clearanceBodies = ClearanceBodyPair()
    @Published var massDensityText = ""
    private var measurementTask: Task<Void, Never>?
    @Published var command: ModelCommand? {
        didSet {
            if oldValue?.usesChamferReferenceFace == true || command?.usesChamferReferenceFace == true {
                if oldValue?.id != command?.id || oldValue?.target != command?.target
                    || oldValue?.edgeSlots != command?.edgeSlots
                    || oldValue?.usesChamferReferenceFace != command?.usesChamferReferenceFace {
                    resolveChamferReferenceFaces()
                }
            }
            if oldValue?.variableFillet == true || command?.variableFillet == true {
                if oldValue?.id != command?.id || oldValue?.target != command?.target
                    || oldValue?.edgeSlots != command?.edgeSlots || oldValue?.variableFillet != command?.variableFillet {
                    resolveVariableFilletEndpoints()
                }
            }
            if oldValue?.kind == .shell || command?.kind == .shell {
                if oldValue?.id != command?.id || oldValue?.target != command?.target {
                    resolveShellOpenings()
                }
            }
        }
    }
    @Published private(set) var isCheckingShellOpenings = false
    @Published private(set) var shellOpeningIssue: String?
    @Published private var resolvedShellOpenings: [UUID: [ShellOpeningChoice]] = [:]
    private var shellOpeningTask: Task<Void, Never>?
    @Published private var chamferReferenceFaceOrdinals: [UInt32] = []
    @Published private(set) var isCheckingChamferReferenceFaces = false
    @Published private(set) var chamferReferenceIssue: String?
    private var chamferReferenceTask: Task<Void, Never>?
    @Published private(set) var variableFilletContour: (start: VariableFilletEndpoint, end: VariableFilletEndpoint, edgeCount: Int)?
    @Published private(set) var isCheckingVariableFilletEndpoints = false
    @Published private(set) var variableFilletEndpointIssue: String?
    private var variableFilletEndpointTask: Task<Void, Never>?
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
    @Published private(set) var showsTangentEdges = false

    let geometry: GeometryService
    let sketchTools = SketchTools()
    var qualificationPresentations: ViewportPresentations?
    var observeExchangeRedraw: ((ExchangeProgressStatus, TimeInterval) -> Void)?
    weak var solidViewport: DrawableViewport?
    private let history: PartHistory
    private let sketchSolver: SketchSolver
    private var cameraTurn: Task<Void, Never>?
    private var projectionTransition: Task<Void, Never>?
    private var load: Task<Void, Never>?
    private enum PreviewInput {
        case feature(Feature)
        case parameters(PartManifest)
    }
    private struct PreviewRequest {
        let input: PreviewInput
        let earliest: ContinuousClock.Instant
        let allowsTransientResult: Bool
    }
    private var pendingPreview: PreviewRequest?
    private var parameterPreviewManifest: PartManifest?
    private var edgeInspectionTask: Task<Void, Never>?
    private var previewMatchesInputs = false
    private var automaticPreview = false
    private var export: Task<Void, Never>?
    private var revision = 0
    private enum SketchControlKey: Equatable {
        case point(SketchRef)
        case dimension(SketchDimensionField)
        case planeOffset
    }
    private struct SketchEdit {
        var key: SketchControlKey? = nil
        var gesture: UUID? = nil
        var drag: SketchSolver.Drag? = nil
        var dimensionFields: Set<SketchDimensionField> = []
        var planeOffset: SketchDimensionInput? = nil
        var unlinkProjection: CADID? = nil
        var selectAddedProfile = false
        var change: (inout SketchDraft, inout [SketchDimensionField: ParameterFormula]) throws -> [SketchConstraint] = { _, _ in [] }
    }
    private var pendingSketchEdits: [SketchEdit] = []
    @Published private var solveDraft: Task<Void, Never>?
    private var sketchHistory = SketchDraftHistory()
    private var sketchRevision = 0
    private var solvingSketchGesture: UUID?
    private var canceledSketchGestures: Set<UUID> = []
    private struct ProfileRepair {
        let command: ModelCommand
        let selectedFeature: CADID?
        let selectedBody: CADID?
        let picks: [Pick]
        let error: String?
        let inputIssue: ModelInputError?
        let entities: Set<String>
        let automaticPreview: Bool
        let resumesPreview: Bool
    }
    private var profileRepair: ProfileRepair?
    private struct EditingView {
        let camera: Camera
        let picks: [Pick]
        let selectedFeature: CADID?
        let selectedBody: CADID?
    }
    private var previousView: EditingView?
    private var reviewCamera: Camera?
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
         recoveryDelay: Duration = .seconds(25), sketchSolver: SketchSolver = SketchSolver()) {
        self.geometry = geometry
        self.recoveryDelay = recoveryDelay
        self.sketchSolver = sketchSolver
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
    var isSolvingSketchDraft: Bool { solveDraft != nil }
    var isRebuildingSketch: Bool { sketch != nil && (isWorking || isSolvingSketchDraft) }
    var authoringPart: PartEvaluation { featureInsertion?.prefix ?? part }
    var hasNavigatorEntries: Bool { !authoringPart.package.manifest.features.isEmpty || !authoringPart.active.isEmpty }
    var canStartFeature: Bool {
        sketch == nil && !isChoosingSketchPlane && pathPlane == nil && midplane == nil && angledPlane == nil && vertexPlane == nil
            && command == nil && faceRepair == nil && !isWorking
            && !isEditingParameters && featureMove == nil && confirmation == nil && pendingImport == nil && !fileFinalizing
    }
    var editing: Bool { featureInsertion != nil || !canStartFeature }
    private var canTraverseSketchHistory: Bool {
        showsSketchCanvas && !isWorking && !fileFinalizing && !commandSearch && solveDraft == nil && !hasSketchPreviewCommand
    }
    var canUndo: Bool { sketch == nil ? !editing && history.canUndo : canTraverseSketchHistory && sketchHistory.canUndo }
    var canRedo: Bool { sketch == nil ? !editing && history.canRedo : canTraverseSketchHistory && sketchHistory.canRedo }
    var canApplyPreview: Bool {
        preview != nil && previewMatchesInputs && !isWorking && confirmation == nil && inputIssue == nil
    }
    var canPreviewCommand: Bool {
        command != nil && !isWorking && !isPlacingHolePoint && !hasActiveModelPlacement
            && bodyPickRole == nil && confirmation == nil && !isCheckingVariableFilletEndpoints
            && (command?.kind != .shell || !isCheckingShellOpenings)
            && (command?.kind != .draft || (command?.draftNeutral != nil && command?.draftWalls.isEmpty == false))
    }
    private var hasActiveModelPlacement: Bool {
        isPickingPatternCenter || isPickingModelPlaneFace || isPickingDraftWalls || isPickingProfileContour
            || isPickingHoleOmissions || holePatternPick != nil || isPickingBooleanTools || isPickingRevolveAxisEdge
    }
    var canPickInViewport: Bool {
        !isEditingParameters && featureMove == nil && confirmation == nil && (faceRepair != nil || (!isWorking && preview == nil
            && (sketch == nil || sketchEdgeProjection != nil)))
    }
    var unit: LengthUnit { part.package.manifest.displayLengthUnit }
    var documentParameters: [DocumentParameter] { part.package.manifest.parameters ?? [] }
    var parameterValues: [String: ParameterValue] { (try? part.package.manifest.parameterValues()) ?? [:] }
    var canEditParameters: Bool { !editing && !commandSearch }

    func beginParameterEditing() {
        guard canEditParameters else { return }
        finishMeasurement()
        error = nil
        reviewView = .proposed
        isEditingParameters = true
        viewportGeneration = UUID()
    }

    func previewParameterChanges(_ manifest: PartManifest) {
        guard isEditingParameters, confirmation == nil, !isWorking, !fileFinalizing else { return }
        automaticPreview = true
        reviewView = .proposed
        requestParameterPreview(manifest)
    }

    func parameterDraftChanged(_ manifest: PartManifest?) {
        guard isEditingParameters, automaticPreview, confirmation == nil, !fileFinalizing else { return }
        updateParameterPreview(manifest, liveUpdate: false)
    }

    func previewParameterScrub(_ manifest: PartManifest?) {
        guard isEditingParameters, confirmation == nil, !fileFinalizing, !isWorking || isPreviewing else { return }
        automaticPreview = true
        reviewView = .proposed
        updateParameterPreview(manifest, liveUpdate: true)
    }

    private func updateParameterPreview(_ manifest: PartManifest?, liveUpdate: Bool) {
        if let manifest, manifest != part.package.manifest {
            if manifest != parameterPreviewManifest || !canApplyPreview {
                requestParameterPreview(manifest, delay: liveUpdate ? .zero : .milliseconds(180), liveUpdate: liveUpdate)
            }
        } else {
            cancelLoad(keepingPreview: true)
            previewMatchesInputs = false
            error = nil
            if manifest != nil { settledPreview = nil }
            viewportGeneration = UUID()
        }
    }

    func canApplyParameterPreview(_ manifest: PartManifest) -> Bool {
        isEditingParameters && canApplyPreview && manifest == parameterPreviewManifest
    }

    func applyParameterPreview(_ manifest: PartManifest) {
        guard canApplyParameterPreview(manifest) else { return }
        applyPreview()
    }

    private func requestParameterPreview(_ manifest: PartManifest, delay: Duration = .zero, liveUpdate: Bool = false) {
        previewMatchesInputs = false
        error = nil
        queuePreview(.parameters(manifest), delay: delay, allowsTransientResult: liveUpdate)
    }

    func applyParameters(_ values: [DocumentParameter], onReady: @escaping () -> Void,
                         onError: @escaping (String) -> Void) {
        var manifest = part.package.manifest
        manifest.setParameters(values)
        applyParameterChanges(manifest, onReady: onReady, onError: onError)
    }

    func applyParameterChanges(_ manifest: PartManifest, onReady: @escaping () -> Void,
                               onError: @escaping (String) -> Void) {
        guard !editing else { return }
        guard manifest != part.package.manifest else { onReady(); return }
        run { document in
            do {
                let candidate = try await document.prepareParameterCandidate(manifest)
                if candidate.downstreamProblems.isEmpty { try document.accept(candidate) }
                else { document.review(candidate) }
                onReady()
            } catch is CancellationError {
            } catch { onError(error.localizedDescription) }
        }
    }

    private func prepareParameterCandidate(_ manifest: PartManifest) async throws -> PartHistory.Candidate {
        var package = part.package
        guard manifest.documentId == package.manifest.documentId, manifest.revision == package.manifest.revision else {
            throw ModelInputError("The document changed while the parameter editor was open. Reopen the editor to load the current values.")
        }
        package.manifest = manifest
        let candidate = try await history.prepareParameterEdit(package)
        try Task.checkCancellation()
        return candidate
    }
    enum Workspace: String, CaseIterable { case sketch = "Sketch", solid = "Solid" }
    var workspace: Workspace { showsSketchCanvas ? .sketch : .solid }
    var canSwitchWorkspace: Bool {
        guard !commandSearch, !isWorking, !fileFinalizing, confirmation == nil,
              sketchEdgeProjection == nil, !hasSketchPreviewCommand else { return false }
        return sketch != nil || canStartFeature
    }
    var showsSketchCanvas: Bool { sketch != nil && confirmation == nil && !inspectingSolidDuringSketch }
    var canChooseSketchTool: Bool {
        showsSketchCanvas && !isWorking && !fileFinalizing && sketchTools.dimensionRequest == nil && !hasSketchPreviewCommand
    }
    var canSelectAllSketchCurves: Bool {
        canChooseSketchTool && !commandSearch && !isSolvingSketchDraft && sketchTools.tool == .select
            && sketch?.draft.entities.isEmpty == false
    }

    func selectAllSketchCurves() {
        guard canSelectAllSketchCurves, let sketch else { return }
        sketchTools.cancelGesture()
        sketchTools.replaceSelection(sketch.draft.entities.map { SketchRef($0.id, .entity) })
    }

    var canDeleteSketchCurves: Bool {
        canBeginSketchPreviewCommand && !commandSearch && sketchTools.marquee == nil
    }

    var canDeleteSketchSelection: Bool {
        canDeleteSketchCurves && sketchTools.tool == .select && sketchSelectionDeletion != nil
    }

    private var selectedSketchCurveIDs: Set<CADID> {
        Set(sketchTools.selection.compactMap { $0.role == .entity ? $0.entityId : nil })
    }

    var sketchSelectionDeletion: SketchDeletion? { sketchDeletion(for: selectedSketchCurveIDs) }

    func sketchDeletion(for ids: Set<CADID>) -> SketchDeletion? {
        guard !ids.isEmpty, let sketch else { return nil }
        let deletion = sketch.draft.deletion(for: ids)
        return deletion.entityIDs.isEmpty ? nil : deletion
    }

    func deleteSelectedSketchCurves() {
        guard canDeleteSketchSelection else { return }
        deleteSketchCurves(selectedSketchCurveIDs)
    }

    func deleteSketchCurves(_ ids: Set<CADID>) {
        guard canDeleteSketchCurves, sketchDeletion(for: ids) != nil else { return }
        editSketch { draft in draft.delete(ids) }
    }

    var canPasteSketchCurves: Bool { canDeleteSketchCurves && sketchTools.tool == .select }
    var canCopySketchCurves: Bool { canPasteSketchCurves && !selectedSketchCurveIDs.isEmpty }

    func copySketchCurves() throws -> SketchClipboardPayload {
        guard canCopySketchCurves, let sketch else { throw SketchError.invalid("Select whole sketch curves to copy.") }
        let selected = selectedSketchCurveIDs
        let projectionAnchors = Set(sketch.draft.constraints.filter { $0.anchorsProjectedCurve(in: sketch.projectedEntities) }.map(\.id))
        let geometry = try sketch.draft.clipboardGeometry(for: selected, excludingConstraints: projectionAnchors)
        let constraints = Set(geometry.constraints.map(\.id))
        let outlines = Set(geometry.outlineOffsets.map(\.id))
        let omitted = sketch.visibleConstraints.filter { constraint in
            !constraints.contains(constraint.id) && constraint.refs.contains { $0.entityId.map(selected.contains) == true }
        }
        let detached = sketch.draft.outlineOffsets.filter {
            !outlines.contains($0.id) && !selected.isDisjoint(with: $0.outputIDs)
        }
        let formulas = sketch.dimensionFormulas.filter { field, _ in
            if case .outlineOffset(let id) = field { return outlines.contains(id) }
            return constraints.contains(field.constraint)
        }
        return SketchClipboardPayload(formatVersion: SketchClipboardPayload.currentVersion,
                                      sourceDocument: part.package.manifest.documentId, geometry: geometry,
                                      dimensionFormulas: formulas, omittedConstraints: omitted.count,
                                      detachedOffsets: detached.count,
                                      detachedProjections: selected.intersection(sketch.projectedEntities).count,
                                      detachedPatterns: sketch.draft.rectangularPatterns.filter {
                                          !selected.isDisjoint(with: $0.outputIDs)
                                      }.count + sketch.draft.circularPatterns.filter {
                                          !selected.isDisjoint(with: $0.outputIDs)
                                      }.count,
                                      detachedMirrors: sketch.draft.mirrorLinks.filter {
                                          !selected.isDisjoint(with: $0.outputIDs)
                                      }.count)
    }

    var canFindCommand: Bool { !commandSearch && (canStartFeature || canChooseSketchTool) }
    var canFindInNavigator: Bool { hasNavigatorEntries && canStartFeature && !commandSearch && exportRequest == nil }

    func findInNavigator() {
        if canFindInNavigator { navigatorSearchRequest = UUID() }
    }

    func showCommandSearch() {
        if canFindCommand { commandSearch = true }
    }

    var showsModelInputs: Bool { preview == nil && confirmation == nil }
    var viewportShowsTangentEdges: Bool {
        showsTangentEdges || measurementPickKind == .edge || angledPlane?.picking == .edge
            || sketchEdgeProjection != nil || isPickingRevolveAxisEdge || (showsModelInputs && command?.kind.usesEdges == true)
    }

    func toggleTangentEdges() {
        showsTangentEdges.toggle()
        viewportGeneration = UUID()
    }

    var viewportHighlightedProfile: CADID? {
        guard showsModelInputs, !isEditingParameters else { return nil }
        if let command {
            if command.acceptsSelectedContours, command.profileCurveIDs != nil { return nil }
            return command.kind.usesProfile ? command.editingProfile : nil
        }
        if let pathPlane { return pathPlane.path }
        if inspectingSolidDuringSketch { return sketch?.id }
        return selectedFeature
    }

    var viewportSweepPath: Set<ViewportSketchPath.Reference> {
        guard showsModelInputs, let command, command.kind == .sweep, let path = command.sweep.pathSketch else { return [] }
        return Set(command.sweep.pathEntities.map { .init(profile: path, entity: $0, isAxis: false) })
    }

    var viewportSelectedProfileContours: Set<ViewportSketchPath.Reference> {
        guard showsModelInputs, let command, command.acceptsSelectedContours,
              let profile = command.profile, let ids = command.profileCurveIDs else { return [] }
        return Set(ids.map { .init(profile: profile, entity: $0, isAxis: false) })
    }

    var viewportPickableProfileContours: Set<ViewportSketchPath.Reference> {
        guard isPickingProfileContour, let profile = command?.profile else { return [] }
        return Set(profileContourOptions.flatMap(\.entities).map { .init(profile: profile, entity: $0, isAxis: false) })
    }

    var viewportPathPlaneSegment: ViewportSketchPath.Reference? {
        guard let path = pathPlane?.path, let segment = pathPlane?.segment else { return nil }
        return .init(profile: path, entity: segment, isAxis: false)
    }

    var viewportSubshapePicks: [Pick] {
        guard showsModelInputs, !isChoosingSketchPlane, !isEditingParameters else { return [] }
        if let projection = sketchEdgeProjection { return [projection.source].compactMap { $0 } }
        if let draft = angledPlane, let version = draft.body, let mesh = part.versions[version]?.scene.mesh {
            let face = draft.face.map { Pick(kind: .face, version: version, key: mesh.preferredFaceReference($0)) }
            let edge = draft.edge.map { Pick(kind: .edge, version: version, key: mesh.preferredEdgeReference($0)) }
            return [face, edge].compactMap { $0 }
        }
        if let midplane {
            return MidplaneDraft.Slot.allCases.compactMap { displayedSupport(midplane[$0].support) }
        }
        if let vertexPlane {
            return vertexPlane.supports.compactMap { support in
                guard case .vertex(let version, let key) = support else { return nil }
                return Pick(kind: .vertex, version: version, key: key)
            }
        }
        guard let command else { return picks }
        if command.kind.usesEdges, let body = edgeTarget(for: command) {
            let mesh = body.scene.mesh
            var highlight: [Pick] = command.resolvedEdgeKeys(in: body).map {
                .init(kind: .edge, version: body.version, key: mesh.preferredEdgeReference($0))
            }
            if command.usesChamferReferenceFace, let key = command.chamferReferenceFace,
               let reference = displayedSupport(.face(body.version, key)) {
                highlight.append(reference)
            }
            return highlight
        }
        if command.kind == .transform && command.alignsReferences {
            return ModelCommand.AlignmentRole.allCases.compactMap { role in
                let reference = command.alignmentReference(for: role)
                if command.transformMode == .faces { return displayedSupport(reference) }
                guard let selection = command.alignmentSelection(reference),
                      let mesh = part.versions[selection.body]?.scene.mesh else { return nil }
                return .init(kind: .edge, version: selection.body, key: mesh.preferredEdgeReference(selection.key))
            }
        }
        if let hole = command.hole, command.isToFace {
            return [hole.support, command.endFace].compactMap(displayedSupport)
        }
        if command.kind == .revolve, command.revolveAxisSource == .referenceEdge,
           let edge = command.revolveAxisEdge, let mesh = authoringPart.versions[edge.body]?.scene.mesh {
            return [.init(kind: .edge, version: edge.body, key: mesh.preferredEdgeReference(edge.key))]
        }
        let support = [displayedSupport(command.modelFaceSupport)].compactMap { $0 }
        guard command.kind == .draft, let target = command.target else { return support }
        return support + command.draftWalls.compactMap { displayedSupport(.face(target, $0)) }
    }

    private func displayedSupport(_ support: FeatureInput?) -> Pick? {
        guard case .face(let version, let key) = support,
              let mesh = part.versions[version]?.scene.mesh else { return nil }
        return .init(kind: .face, version: version, key: mesh.preferredFaceReference(key))
    }

    var showsUncommittedGeometry: Bool {
        if confirmation != nil || isEditingParameters {
            return reviewView == .proposed && (confirmation != nil || preview != nil)
        }
        return preview != nil
    }
    var displayPart: PartEvaluation {
        if let confirmation { return reviewView == .proposed ? confirmation.result : part }
        return showsUncommittedGeometry ? preview?.result ?? authoringPart : authoringPart
    }
    var legacyViewportScene: SolidScene? {
        featureInsertion == nil && showsModelInputs && part.bodies.isEmpty ? entry?.scene : nil
    }
    var selectedRecord: Feature? { authoringPart.package.manifest.features.first { $0.id == selectedFeature } }
    var canSketchOnFace: Bool { planarSupport != nil }
    func report(_ failure: Error) { error = failure.localizedDescription }
    var focusedBodies: [EvaluatedBody] {
        let evaluation = authoringPart
        if let selectedBody, let version = evaluation.active[selectedBody], let body = evaluation.versions[version] { return [body] }
        guard let feature = selectedRecord else { return [] }
        return outputBodies(of: feature, in: evaluation).compactMap { output in
            evaluation.active[output.id].flatMap { evaluation.versions[$0] }
        }
    }

    var focusedBody: EvaluatedBody? {
        let bodies = focusedBodies
        return bodies.count == 1 ? bodies.first : nil
    }

    var inspectedBodies: [EvaluatedBody] {
        guard selectedFeature == nil && selectedBody == nil else { return focusedBodies }
        return showsBodyIsolation ? visibleGeometry : authoringPart.bodies
    }

    var blueprintDimensionBodies: [EvaluatedBody] {
        let visible = visibleGeometry
        if let selectedBody { return visible.filter { $0.id == selectedBody } }
        if let feature = selectedRecord, !feature.outputs.isEmpty {
            let outputs = Set(feature.outputs.map(\.bodyId))
            return visible.filter { outputs.contains($0.id) }
        }
        return visible
    }

    var previewBodies: [EvaluatedBody] {
        guard let result = preview?.result, let id = command?.id,
              let feature = result.package.manifest.features.first(where: { $0.id == id }) else { return [] }
        return outputBodies(of: feature, in: result)
    }

    private func outputBodies(of feature: Feature, in evaluation: PartEvaluation) -> [EvaluatedBody] {
        feature.outputs.compactMap { evaluation.versions[BodyVersion($0.bodyId, feature.id)] }
    }

    var showsBodyIsolation: Bool {
        bodyIsolation != nil && command == nil && sketch == nil && !isChoosingSketchPlane
            && midplane == nil && angledPlane == nil && vertexPlane == nil
            && faceRepair == nil && confirmation == nil && !isEditingParameters
    }

    private var bodySelectionForIsolation: Set<CADID> {
        Set(picks.isEmpty ? focusedBodies.map(\.id) : picks.map(\.version.bodyId))
    }

    private func bodiesToIsolate(_ ids: Set<CADID>) -> [EvaluatedBody] {
        guard !editing, !commandSearch else { return [] }
        guard !ids.isEmpty else { return [] }
        return part.visibleBodies.filter { ids.contains($0.id) }
    }

    var canIsolateSelection: Bool { canIsolateBodies(bodySelectionForIsolation) }

    func canIsolateBodies(_ bodyIDs: Set<CADID>) -> Bool {
        let ids = Set(bodiesToIsolate(bodyIDs).map(\.id))
        return !ids.isEmpty && ids != bodyIsolation?.ids
    }

    func isolateSelection() {
        isolateBodies(bodySelectionForIsolation)
    }

    func isolateBodies(_ bodyIDs: Set<CADID>) {
        let bodies = bodiesToIsolate(bodyIDs)
        let ids = Set(bodies.map(\.id))
        guard !ids.isEmpty, bodyIsolation?.ids != ids else { return }
        stopCameraTurn()
        cancelProjectionTransition()
        let projection = camera.projection
        if camera.perspectiveAmount != projection.perspectiveAmount { camera.projection = projection }
        bodyIsolation = BodyIsolation(ids: ids, previousCamera: bodyIsolation?.previousCamera ?? camera)
        let retained = picks.filter { ids.contains($0.version.bodyId) }
        if retained != picks {
            picks = retained
            selectedBody = retained.last?.version.bodyId
        }
        let focused = focusedBodies
        if retained.isEmpty && (focused.isEmpty || focused.contains(where: { !ids.contains($0.id) })) {
            selectedFeature = nil
            selectedBody = bodies.count == 1 ? bodies.first?.id : nil
        }
        var bounds = ViewBounds()
        for body in bodies { bounds.include(body.scene.properties) }
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        viewportGeneration = UUID()
    }

    func exitBodyIsolation() {
        guard let isolation = bodyIsolation else { return }
        stopCameraTurn()
        cancelProjectionTransition()
        bodyIsolation = nil
        camera = isolation.previousCamera
        viewportGeneration = UUID()
    }

    func isWithinBodyIsolation(_ id: CADID) -> Bool {
        !showsBodyIsolation || bodyIsolation?.ids.contains(id) == true
    }

    var visibleGeometry: [EvaluatedBody] {
        if let faceRepair { return faceRepair.body.map { [$0] } ?? [] }
        if let projection = sketchEdgeProjection, let sketch {
            let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
            return authoringPart.bodies(before: sketch.id).filter { visible.contains($0.id) || projection.body == $0.version }
        }
        if let angledPlane {
            let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
            return angledPlaneBodies(before: angledPlane.sketchToReplace).filter {
                visible.contains($0.id) || $0.version == angledPlane.body
            }
        }
        if let midplane {
            let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
            let selected = [midplane.first.body, midplane.second.body].compactMap { $0 }
            return midplaneBodies(before: midplane.sketchToReplace).filter {
                visible.contains($0.id) || selected.contains($0.version)
            }
        }
        if let vertexPlane {
            let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
            let selected = vertexPlane.bodies
            return vertexPlaneBodies(before: vertexPlane.sketchToReplace).filter {
                visible.contains($0.id) || selected.contains($0.version)
            }
        }
        if showsModelInputs, let command {
            // The edited result can occlude its own profile or axis.
            let available = authoringPart.bodies(before: command.id)
            let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
            if command.kind == .transform && command.alignsReferences && bodyPickRole == nil {
                let picked = viewportSubshapePicks.map(\.version)
                return available.filter { visible.contains($0.id) || picked.contains($0.version) }
            }
            let selectedSupport: BodyVersion? = if command.kind == .shell || command.kind == .draft {
                command.target
            } else if command.picksModelFace && !isPickingModelPlaneFace {
                displayedSupport(command.modelFaceSupport)?.version
            } else if command.kind == .revolve, command.revolveAxisSource == .referenceEdge, !isPickingRevolveAxisEdge {
                command.revolveAxisEdge?.body
            } else if command.kind.usesEdges || command.hole != nil { command.target } else { nil }
            return available.filter {
                visible.contains($0.id) || (bodyPickRole == nil
                    && ($0.version == selectedSupport || (command.hole != nil && $0.version == command.target)))
            }
        }
        let displayed = displayPart
        if confirmation == nil, let command, preview != nil {
            let outputs = Set(previewBodies.map(\.id))
            // Use the displayed feature so an invalid operand edit keeps the settled preview isolated.
            let feature = displayed.package.manifest.features.first { $0.id == command.id }
            let coveredTools = Set(feature?.booleanTools.map(\.bodyId) ?? [])
            return displayed.package.manifest.bodies.compactMap { body in
                guard !coveredTools.contains(body.id), body.visible || outputs.contains(body.id),
                      let version = displayed.active[body.id] else { return nil }
                return displayed.versions[version]
            }
        }
        let bodies = displayed.visibleBodies
        guard showsBodyIsolation, let ids = bodyIsolation?.ids else { return bodies }
        return bodies.filter { ids.contains($0.id) }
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

    var previewRemovedVolume: Double? {
        guard let command else { return nil }
        let cutsMaterial = switch command.kind {
        case .hole, .cut, .shell: true
        case .extrude, .revolve, .sweep: command.mode == .cut
        case .boolean: command.operation == .cut || command.operation == .intersect
        default: false
        }
        guard cutsMaterial, let change = previewTargetVolumeChange(for: command) else { return nil }
        return -change
    }

    var previewAddedVolume: Double? {
        guard let command, (command.supportsProfilePattern && command.mode == .join && command.patternKind != .none)
            || (command.kind == .sweep && command.mode == .join)
            || (command.kind == .boolean && command.operation == .union) || command.joinsCopySource else { return nil }
        return previewTargetVolumeChange(for: command)
    }

    var previewJoinsCopySource: Bool {
        guard let command, command.kind.createsCopies,
              let feature = preview?.result.package.manifest.features.first(where: { $0.id == command.id }) else { return false }
        return switch feature.parameters {
        case .bodyPattern(let parameters): parameters.result == .joinSource
        case .bodyMirror(let parameters): parameters.result == .joinSource
        default: false
        }
    }

    private func previewTargetVolumeChange(for command: ModelCommand) -> Double? {
        guard canApplyPreview, let target = command.target,
              let before = part.versions[target]?.scene.properties.volume else { return nil }
        let output = BodyVersion(target.bodyId, command.id)
        guard let after = preview?.result.versions[output]?.scene.properties.volume else { return nil }
        return after - before
    }

    var removedBodyCount: Int {
        guard showsUncommittedGeometry else { return 0 }
        let remaining = displayPart.active
        return part.active.keys.filter { remaining[$0] == nil }.count
    }

    private var visibleSketches: [(id: CADID, sketch: EvaluatedSketch)] {
        if faceRepair != nil || showsBodyIsolation { return [] }
        let displayed = displayPart
        let inputCommand = showsModelInputs ? command : nil
        let earlier = displayed.package.manifest.features.prefix { $0.id != inputCommand?.id }
        return earlier.compactMap { feature in
            let id = feature.id
            guard let sketch = displayed.sketches[id],
                  displayed.sketchVisible(id) || inputCommand?.editingProfile == id ||
                  pathPlane?.path == id || inputCommand?.profile == id || inputCommand?.sweep.pathSketch == id ||
                  inputCommand?.loftProfiles.contains(Optional(id)) == true else { return nil }
            return (id, sketch)
        }
    }

    var viewportSketches: [ViewportSketch] {
        let draft = inspectingSolidDuringSketch && confirmation == nil ? sketch : nil
        var geometry: [ViewportSketch] = visibleSketches.filter { $0.id != draft?.id }.flatMap { id, sketch in
            sketch.solution.sketch.entities.compactMap { entity in
                if entity.construction {
                    guard showsModelInputs, command?.kind == .revolve, command?.profile == id,
                          case .line = entity.curve else { return nil }
                }
                let reference = ViewportSketchPath.Reference(profile: id, entity: entity.id, isAxis: entity.construction)
                return ViewportSketch(reference: reference, curve: entity.curve, frame: sketch.frame)
            }
        }
        let projections = viewportSketchProjections
        if let draft, let frame = draft.placedFrame {
            let proposed = sketchEdgeProjection?.solution?.sketch ?? draft.draft
            let previewEntities = Set(projections.map(\.reference.entity))
            geometry += proposed.entities.filter { !$0.construction && !previewEntities.contains($0.id) }.map { entity in
                ViewportSketch(reference: .init(profile: draft.id, entity: entity.id, isAxis: false),
                               curve: entity.curve, frame: frame)
            }
        }
        if showsModelInputs, let command, command.kind == .revolve, command.revolveAxisSource != .constructionLine,
           let profile = command.profile, let sketch = authoringPart.sketches[profile],
           let guide = revolveAxisGuide(for: command, sketch: sketch) {
            geometry.append(.init(reference: .init(profile: profile, entity: guide.id, isAxis: true),
                                  curve: guide.curve, frame: sketch.frame))
        }
        return geometry + projections
    }

    var viewportSketchProjections: [ViewportSketch] {
        guard let sketch, let frame = sketch.placedFrame, let projection = sketchEdgeProjection,
              let proposed = projection.solution?.sketch else { return [] }
        let ids = Set(projection.projectedEntities)
        return proposed.entities.filter { ids.contains($0.id) }.map { entity in
            ViewportSketch(reference: .init(profile: sketch.id, entity: entity.id, isAxis: true),
                           curve: entity.curve, frame: frame)
        }
    }

    var viewportExtrusionStartGuide: [ViewportSketch] {
        guard showsModelInputs, let command, command.acceptsSweepExtent, command.usesStartOffset,
              let profile = command.profile, let sketch = authoringPart.sketches[profile],
              let frame = extrusionStartFrame(for: command, from: sketch.frame), frame != sketch.frame else { return [] }
        return commandProfileCurves(from: sketch.solution.sketch, command: command).map { entity in
            ViewportSketch(reference: .init(profile: profile, entity: entity.id, isAxis: false),
                           curve: entity.curve, frame: frame)
        }
    }

    private func extrusionStartFrame(for command: ModelCommand, from frame: SketchFrame) -> SketchFrame? {
        try? ExtrudeParameters.startFrame(from: frame, offset: command.extrusionStartOffset(unit: unit))
    }

    var viewportSketchPatternLayout: SketchPatternLayout? {
        guard showsModelInputs, let command, command.supportsProfilePattern, let profile = command.profile,
              let sketch = authoringPart.sketches[profile], let frame = profilePatternFrame(for: command, from: sketch.frame),
              let pattern = try? command.repetitionPattern(unit: unit) else { return nil }
        let draft = sketch.solution.sketch
        if case .circular(let circle) = pattern, (try? circle.validateCenter(in: draft.coordinateSpace)) == nil { return nil }
        var entities = commandProfileCurves(from: draft, command: command)
        if command.kind == .revolve, let axis = revolveAxisGuide(for: command, sketch: sketch) {
            entities.append(axis)
        }
        return SketchPatternLayout(profile: profile, frame: frame, entities: entities,
                                   pattern: pattern, snapPoints: isPickingPatternCenter ? sketchPatternSnapPoints(in: draft) : [])
    }

    private func profilePatternFrame(for command: ModelCommand, from frame: SketchFrame) -> SketchFrame? {
        command.acceptsSweepExtent ? extrusionStartFrame(for: command, from: frame) : frame
    }

    private func commandProfileCurves(from draft: SketchDraft, command: ModelCommand) -> [SketchEntity] {
        let chosen = command.usesThinWall ? nil : command.profileCurveIDs.map(Set.init)
        return draft.entities.filter { !$0.construction && (chosen?.contains($0.id) ?? true) }
    }

    var viewportBodyPatternGuide: BodyPatternGuide? {
        guard confirmation == nil, !isPickingModelPlaneFace, let command, command.kind == .bodyPattern,
              let frame = command.bodyPatternFrame,
              command.patternKind == .circular || command.patternFace != nil else { return nil }
        let center: Point2?
        let limit = command.bodyPatternCoordinateSpace.coordinateLimit
        let range = -limit...limit
        if command.patternKind == .circular, let x = try? command.dimensionValue(.patternCenterX, unit: unit), range.contains(x),
           let y = try? command.dimensionValue(.patternCenterY, unit: unit), range.contains(y) {
            center = Point2(x, y)
        } else {
            center = nil
        }
        return BodyPatternGuide(frame: frame, center: center,
                                showsOrigin: isPickingPatternCenter || command.patternFace != nil,
                                showsAxes: command.patternFace != nil)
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
            let label: String
            let assemblyPath: [String]
            let visible: Bool
            let item: GeometryService.ExchangeBody
            let properties: SolidProperties
        }

        let bodies: [Body]
        let initialSelection: Set<CADID>
        let isolatedBodyIDs: Set<CADID>
        let problems: [String]

        var visibleBodies: [Body] { bodies.filter(\.visible) }
        var visible: [GeometryService.ExchangeBody] { visibleBodies.map(\.item) }
        var isolatedBodies: [Body] { bodies.filter { $0.visible && isolatedBodyIDs.contains($0.id) } }

        func selectedBodies(_ ids: Set<CADID>) -> [Body] {
            bodies.filter { ids.contains($0.id) }
        }

        func chosen(_ ids: Set<CADID>) -> [GeometryService.ExchangeBody] {
            selectedBodies(ids).map(\.item)
        }
    }

    struct ExportRequest: Identifiable {
        let id = UUID()
        let format: ExchangeFormat
        let fileName: String
        let displayUnit: LengthUnit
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
                                      instancePath: item.instancePath, instanceNames: item.instanceNames,
                                      bodySlot: item.slot, sourceUnit: item.sourceUnit,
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
        let names = bodyDisplayNames
        let manifest = part.package.manifest
        let assemblyPaths = AssemblyNavigator(features: manifest.features,
                                              activeBodies: Set(part.active.keys)).breadcrumbsByBody
        let isolated = showsBodyIsolation ? (bodyIsolation?.ids ?? []) : []
        var bodies = manifest.bodies.compactMap { record -> ExportScope.Body? in
            guard let version = part.active[record.id], let body = part.versions[version] else { return nil }
            return ExportScope.Body(id: record.id, label: names.label(for: record.id),
                                    assemblyPath: assemblyPaths[record.id] ?? [], visible: record.visible,
                                    item: .init(solid: body.scene.solid, name: record.name, rgba: body.rgba),
                                    properties: body.scene.properties)
        }
        if bodies.isEmpty, manifest.features.isEmpty, let entry {
            bodies.append(.init(id: CADID(), label: entry.name, assemblyPath: [], visible: true,
                                item: .init(solid: entry.scene.solid, name: entry.name), properties: entry.scene.properties))
        }
        return ExportScope(bodies: bodies, initialSelection: selected.intersection(bodies.map(\.id)),
                           isolatedBodyIDs: isolated, problems: manifest.features.compactMap {
                               guard let state = part.states[$0.id], state.message != nil else { return nil }
                               return "\($0.name) · \(state.title)"
                           })
    }

    func chooseExport(_ format: ExchangeFormat) {
        guard canChooseExport else { return }
        let baseName = url?.deletingPathExtension().lastPathComponent ?? entry?.name ?? "Model"
        exportRequest = ExportRequest(format: format, fileName: baseName + "." + format.rawValue.lowercased(),
                                      displayUnit: unit, scope: exportScope())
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
        orient(to: orientation.angles, animated: animated)
    }

    func lookAtSection(_ plane: ViewportSection, animated: Bool = true) {
        orient(to: Camera.angles(facing: plane.cutSide), animated: animated)
    }

    func lookAtPatternPlane(animated: Bool = true) {
        guard let command, command.kind == .bodyPattern, confirmation == nil, let frame = command.bodyPatternFrame else { return }
        if case .face(let version, _)? = command.patternFace, let body = part.versions[version] {
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        }
        orient(to: Camera.angles(facing: frame.normal), animated: animated)
    }

    private func orient(to destination: SIMD2<Float>, animated: Bool) {
        stopCameraTurn()
        guard !showsSketchCanvas else { return }
        let start = camera.angles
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
        if previousView == nil {
            previousView = EditingView(camera: camera, picks: picks, selectedFeature: selectedFeature, selectedBody: selectedBody)
        }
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
            let extent = section.extent(of: properties)
            let lower = section.retains(extent.lowerBound)
            let upper = section.retains(extent.upperBound)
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
            sketchFitRequest = .all(UUID())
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
        for sketch in viewportSketches + viewportExtrusionStartGuide {
            for point in sketch.extentPoints(in: section) { bounds.include(point) }
        }
        for datum in sketchSupportDatums {
            for point in datum.corners { bounds.include(SIMD3<Double>(point)) }
        }
        if let guide = viewportPathPlane ?? viewportMidplane ?? viewportAngledPlane ?? viewportVertexPlane {
            for offset in guide.cornerOffsets { bounds.include(guide.frame.origin + offset) }
        }
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
    }

    func fitSectionCut(_ slice: ViewportSectionGeometry.Slice, plane: ViewportSection, viewport: CGSize, region: CGRect) {
        let mesh = slice.mesh
        var bounds = ViewBounds()
        for vertex in mesh.vertices { bounds.include(mesh.worldPoint(vertex.position)) }
        for point in mesh.edgePoints { bounds.include(mesh.worldPoint(point)) }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        lookAtSection(plane, animated: false)
        camera.fit(minimum: minimum, maximum: maximum, viewport: viewport, region: region)
    }

    func fitBlueprintDimensions(_ dimensions: BlueprintDimensions, viewport: CGSize, region: CGRect) {
        stopCameraTurn()
        camera.fit(minimum: dimensions.minimum, maximum: dimensions.maximum, viewport: viewport, region: region)
    }

    var sectionAlignmentPick: Pick? {
        guard !editing, picks.count == 1, let pick = picks.first, pick.kind == .face,
              let body = visibleGeometry.first(where: { $0.version == pick.version }) else { return nil }
        let mesh = body.scene.mesh
        if !pick.key.isEmpty {
            guard mesh.planarFaceKeys.contains(where: { mesh.faceReferences[$0] == pick.key }) else { return nil }
        } else {
            guard let ordinal = pick.meshOrdinal, mesh.planarFaceKeys.contains(ordinal) else { return nil }
        }
        return pick
    }

    func sectionAligned(to pick: Pick) async throws -> ViewportSection? {
        guard sectionAlignmentPick == pick, let body = part.versions[pick.version] else { return nil }
        let plane = try await geometry.plane(ofFace: pick.key, on: body.scene.solid, meshOrdinal: pick.meshOrdinal)
        try Task.checkCancellation()
        guard sectionAlignmentPick == pick else { return nil }
        let inward = -plane.normal
        let bounds = body.scene.properties
        let center = (bounds.minimum + bounds.maximum) * 0.5
        let faceOrigin = center + simd_dot(plane.origin - center, inward) * inward
        return ViewportSection(plane: .face(origin: faceOrigin, inward: inward), offset: 0)
    }

    private func bodiesForFitSelection(picks: [Pick]) -> [EvaluatedBody] {
        if measurementMode == .clearance {
            return visibleGeometry.filter { $0.id == clearanceBodies.first || $0.id == clearanceBodies.second }
        }
        if picks.isEmpty, confirmation == nil, preview != nil {
            let copies = previewViewportBodies
            if let command, command.kind.createsCopies, !previewJoinsCopySource,
               let source = visibleGeometry.first(where: { $0.version == command.target }) {
                return [source] + copies
            }
            return copies
        }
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
            let tools = Set(command.booleanTools)
            return bodies.filter { $0.version == target || tools.contains($0.version) }
        }
        let selected = Set(focusedBodies.map(\.id))
        return bodies.filter { selected.contains($0.id) }
    }

    private func sketchesForFitSelection(picks: [Pick]) -> [ViewportSketch] {
        guard picks.isEmpty else { return [] }
        let contours = viewportSelectedProfileContours
        if !contours.isEmpty { return viewportSketches.filter { contours.contains($0.reference) } }
        guard let profile = viewportHighlightedProfile else { return [] }
        return viewportSketches.filter { $0.reference.profile == profile }
    }

    private var fittingCaps: [BodyVersion: [ViewportSectionGeometry.Slice]] {
        Dictionary(grouping: solidViewport?.fittingSectionSurfaces ?? [], by: \.body)
    }

    var canFitSelection: Bool {
        if showsSketchCanvas { return sketchSelectionBounds != nil }
        guard !isChoosingSketchPlane else { return false }
        let picks = viewportSubshapePicks
        if let section = solidViewport?.fittingSection {
            return selectionBounds(in: section, picks: picks).minimum != nil
        }
        return !bodiesForFitSelection(picks: picks).isEmpty || !sketchesForFitSelection(picks: picks).isEmpty
    }

    private var sketchSelectionBounds: Paper.Bounds? {
        guard let sketch, !sketchTools.selection.isEmpty else { return nil }
        return Paper.Bounds(draft: sketch.draft, selection: sketchTools.selection)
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
        if showsSketchCanvas {
            if let bounds = sketchSelectionBounds { sketchFitRequest = .selection(bounds, UUID()) }
            return
        }
        guard !isChoosingSketchPlane else { return }
        fitSelection(viewportSubshapePicks)
    }

    private func fitSelection(_ picks: [Pick]) {
        let bounds = selectionBounds(in: solidViewport?.fittingSection, picks: picks)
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
        if isPreviewing {
            transientPreview = nil
            if !keepingPreview { settledPreview = nil }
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
                document.bodyIsolation = nil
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
            document.bodyIsolation = nil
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
                        self.parameterPreviewManifest?.reidentify(copiedID)
                        self.settledPreview = nil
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
            viewportGeneration = UUID()
        } else if featureInsertion == nil, let selectedRecord, case .sketch = selectedRecord.parameters {
            editSelected()
        } else {
            beginSketch(plane: sketchDatum, onFace: canSketchOnFace)
        }
    }

    func chooseSketchPlane() {
        guard canStartFeature else { return }
        finishMeasurement()
        saveViewForEditing()
        let halfWidth = max(0.001, camera.radius * camera.scale * 0.55)
        sketchSupportDatums = DatumPlane.allCases.map { ViewportDatum(plane: $0, halfWidth: halfWidth) }
        error = nil
        viewportGeneration = UUID()
    }

    var canChoosePathPlane: Bool {
        (canStartFeature || (isChoosingSketchPlane && !isWorking)) && !pathPlaneOptions(before: nil).isEmpty
    }

    func pathPlaneOptions(before sketch: CADID?) -> [Feature] {
        authoringPart.package.manifest.features.prefix { $0.id != sketch }.filter { !sweepPathSegments(in: $0.id).isEmpty }
    }

    func choosePathPlane() {
        guard canChoosePathPlane else { return }
        finishMeasurement()
        saveViewForEditing()
        let options = pathPlaneOptions(before: nil)
        let path = options.first { $0.id == selectedFeature }?.id ?? (options.count == 1 ? options.first?.id : nil)
        let segments = sweepPathSegments(in: path)
        sketchSupportDatums = []
        pathPlane = PathPlaneDraft(path: path, segment: segments.count == 1 ? segments.first?.id : nil)
        error = nil
        viewportGeneration = UUID()
    }

    func replaceSketchPathPlane() {
        guard !editing, let feature = selectedRecord, case .sketch(let parameters) = feature.parameters,
              case .pathNormal(let path, let segment, let endpoint)? = feature.inputs.first else { return }
        finishMeasurement()
        saveViewForEditing()
        var draft = PathPlaneDraft(sketchToReplace: feature.id, path: path, segment: segment, endpoint: endpoint)
        if let value = parameters.pathAngle {
            let formula = feature.expressions.first { $0.field == .pathAngle }?.formula
            draft.angle = SketchDimensionInput(value: value, formula: formula)
            draft.angleText = formula?.localized() ?? Dimensions.formatAngle(value)
        }
        if let value = parameters.pathDistance {
            let formula = feature.expressions.first { $0.field == .pathDistance }?.formula
            let distance = SketchDimensionInput(value: value, formula: formula)
            draft.distance = distance
            draft.distanceText = pathPlaneDistanceText(distance)
        }
        pathPlane = draft
        refreshPathPlaneDistance(replaceGuide: true)
        error = nil
        viewportGeneration = UUID()
    }

    func setPathPlanePath(_ path: CADID?) {
        guard let draft = pathPlane, draft.path != path,
              path.map({ id in pathPlaneOptions(before: draft.sketchToReplace).contains { $0.id == id } }) ?? true else { return }
        let segments = sweepPathSegments(in: path)
        pathPlane?.path = path
        setPathPlaneSegment(segments.count == 1 ? segments.first?.id : nil)
    }

    func setPathPlaneSegment(_ segment: CADID?) {
        guard let draft = pathPlane else { return }
        let curve = sweepPathSegments(in: draft.path).first { $0.id == segment }?.curve
        guard segment == nil || curve != nil else { return }
        pathPlane?.segment = segment
        if let curve, !SketchPathEndpoint.supportedPositions(for: curve).contains(draft.endpoint) {
            pathPlane?.endpoint = .start
        }
        refreshPathPlaneDistance(replaceGuide: true)
        viewportGeneration = UUID()
    }

    func setPathPlaneEndpoint(_ endpoint: SketchPathEndpoint) {
        guard let draft = pathPlane,
              let curve = sweepPathSegments(in: draft.path).first(where: { $0.id == draft.segment })?.curve,
              SketchPathEndpoint.supportedPositions(for: curve).contains(endpoint) else { return }
        pathPlane?.endpoint = endpoint
        refreshPathPlaneDistance(replaceGuide: true)
        viewportGeneration = UUID()
    }

    func setPathPlaneAngle(_ text: String) {
        guard let draft = pathPlane, draft.endpoint == .customAngle, text != draft.angleText else { return }
        pathPlane?.angleText = text
        do {
            let angle = try SketchDimensionInput(text, kind: .angle, unit: unit, parameters: parameterValues)
            try SketchParameters.validatePathAngle(angle.value)
            pathPlane?.angle = angle
            pathPlane?.angleIssue = nil
        } catch {
            pathPlane?.angleIssue = error.localizedDescription
        }
        viewportGeneration = UUID()
    }

    func pathPlaneDistanceText(_ input: SketchDimensionInput) -> String {
        input.formula?.localized() ?? Dimensions.formatMeasurement(input.value / unit.multiplier,
                                                                    fractionDigits: 10, grouped: false)
    }

    func setPathPlaneDistance(_ text: String) {
        guard let draft = pathPlane, draft.endpoint.usesPathDistance, text != draft.distanceText else { return }
        pathPlane?.distanceText = text
        refreshPathPlaneDistance(replaceGuide: false)
        viewportGeneration = UUID()
    }

    private func refreshPathPlaneDistance(replaceGuide: Bool) {
        guard var draft = pathPlane, draft.endpoint.usesPathDistance else { return }
        if replaceGuide {
            draft.distanceFrame = nil
            draft.segmentLength = nil
            draft.distanceIssue = nil
        }
        guard let path = draft.path, let source = authoringPart.sketches[path],
              let curve = sweepPathSegments(in: path).first(where: { $0.id == draft.segment })?.curve else {
            pathPlane = draft
            return
        }
        do {
            let length = try draft.segmentLength ?? SketchFrame.pathLength(curve)
            draft.segmentLength = length
            let input: SketchDimensionInput
            if replaceGuide, draft.distance == nil, draft.distanceText.isEmpty {
                input = SketchDimensionInput(value: length / 2)
                draft.distanceText = pathPlaneDistanceText(input)
            } else if let accepted = draft.distance, draft.distanceText == pathPlaneDistanceText(accepted) {
                input = accepted
            } else {
                input = try SketchDimensionInput(draft.distanceText, kind: .length, unit: unit, parameters: parameterValues)
            }
            draft.distanceFrame = try SketchFrame.perpendicularToPath(curve, at: draft.endpoint, in: source.frame,
                                                                      pathDistance: input.value)
            draft.distance = input
            draft.distanceIssue = nil
        } catch {
            draft.distanceIssue = error.localizedDescription
        }
        pathPlane = draft
    }

    func selectPathPlaneSegment(_ reference: ViewportSketchPath.Reference, generation: UUID) {
        guard generation == viewportGeneration, canPickInViewport, let draft = pathPlane,
              pathPlaneOptions(before: draft.sketchToReplace).contains(where: { $0.id == reference.profile }),
              sweepPathSegments(in: reference.profile).contains(where: { $0.id == reference.entity }) else { return }
        pathPlane?.path = reference.profile
        setPathPlaneSegment(reference.entity)
    }

    private func pathPlaneFrame(path: CADID, segment: CADID, endpoint: SketchPathEndpoint,
                                circleAngle: Double? = nil, pathDistance: Double? = nil) -> SketchFrame? {
        guard let source = authoringPart.sketches[path],
              let curve = sweepPathSegments(in: path).first(where: { $0.id == segment })?.curve else { return nil }
        return try? SketchFrame.perpendicularToPath(curve, at: endpoint, in: source.frame,
                                                    circleAngle: circleAngle, pathDistance: pathDistance)
    }

    private var selectedPathPlaneFrame: SketchFrame? {
        guard let draft = pathPlane, let path = draft.path, let segment = draft.segment else { return nil }
        if draft.endpoint.usesPathDistance { return draft.distanceFrame }
        return pathPlaneFrame(path: path, segment: segment, endpoint: draft.endpoint, circleAngle: draft.circleAngle?.value)
    }

    var viewportPathPlane: ViewportPlaneGuide? {
        guard let frame = selectedPathPlaneFrame else { return nil }
        return ViewportPlaneGuide(frame: frame, halfWidth: max(0.0005, Double(camera.radius * camera.scale) * 0.14))
    }

    func lookAtPathPlane(animated: Bool = true) {
        guard let frame = selectedPathPlaneFrame else { return }
        orient(to: Camera.angles(facing: frame.normal), animated: animated)
    }

    func openPathPlaneSketch() {
        guard let draft = pathPlane, let path = draft.path, let segment = draft.segment,
              let frame = selectedPathPlaneFrame, draft.currentAngleIssue == nil, draft.currentDistanceIssue == nil,
              !isWorking else { return }
        let support = FeatureInput.pathNormal(path, segment, draft.endpoint)
        if let id = draft.sketchToReplace {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let parameters) = feature.parameters else { return }
            pathPlane = nil
            openSketchEditor(feature, parameters, frame: frame, support: support,
                             pathAngle: draft.circleAngle, pathDistance: draft.stationDistance)
        } else {
            pathPlane = nil
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: frame, support: support,
                                     pathAngle: draft.circleAngle, pathDistance: draft.stationDistance))
        }
        viewportGeneration = UUID()
    }

    var canChooseMidplane: Bool {
        guard canStartFeature || (isChoosingSketchPlane && !isWorking) else { return false }
        return midplaneBodies(before: nil).reduce(0) { count, body in
            let mesh = body.scene.mesh
            return count + mesh.planarFaceKeys.filter { mesh.faceReferences[$0] != nil }.count
        } >= 2
    }

    func midplaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        let bodies = feature.map { authoringPart.bodies(before: $0) } ?? authoringPart.bodies
        return bodies.filter { body in
            let mesh = body.scene.mesh
            return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil }
        }
    }

    func chooseMidplane() {
        guard canChooseMidplane else { return }
        let bodies = midplaneBodies(before: nil)
        let supports = picks.compactMap { pick -> MidplaneDraft.Side? in
            guard pick.kind == .face, let body = bodies.first(where: { $0.version == pick.version }),
                  let key = modelPlaneFaceKey(pick.key, on: body) else { return nil }
            return MidplaneDraft.Side(body: body.version, face: key)
        }
        let fallback = MidplaneDraft.Side(body: bodies.count == 1 ? bodies.first?.version : nil)
        var draft = MidplaneDraft()
        draft.first = supports.first ?? fallback
        draft.second = supports.dropFirst().first ?? fallback
        draft.focus = draft.first.face != nil && draft.second.face == nil ? .second : .first
        showMidplane(draft)
    }

    func replaceSketchMidplane() {
        guard !editing, let feature = selectedRecord, feature.isMidplaneSketch,
              case .face(let first, let firstFace) = feature.inputs[0],
              case .face(let second, let secondFace) = feature.inputs[1] else { return }
        var draft = MidplaneDraft(sketchToReplace: feature.id, first: .init(body: first, face: firstFace),
                                  second: .init(body: second, face: secondFace))
        let bodies = midplaneBodies(before: feature.id)
        let firstAvailable = bodies.contains { $0.version == first && modelPlaneFaceKey(firstFace, on: $0) != nil }
        if firstAvailable { draft.focus = .second }
        showMidplane(draft)
    }

    private func showMidplane(_ draft: MidplaneDraft) {
        finishMeasurement()
        saveViewForEditing()
        sketchSupportDatums = []
        midplane = draft
        picks = []
        error = nil
        viewportGeneration = UUID()
        resolveMidplane()
    }

    func focusMidplane(_ slot: MidplaneDraft.Slot) {
        guard midplane != nil, !isWorking else { return }
        midplane?.focus = slot
        viewportGeneration = UUID()
    }

    func setMidplaneBody(_ version: BodyVersion?, for slot: MidplaneDraft.Slot) {
        guard let draft = midplane, !isWorking, draft[slot].body != version,
              version.map({ version in midplaneBodies(before: draft.sketchToReplace).contains { $0.version == version } }) ?? true
        else { return }
        midplane?[slot] = .init(body: version)
        midplane?.focus = slot
        resolveMidplane()
    }

    func setMidplaneFace(_ reference: String?, for slot: MidplaneDraft.Slot) {
        guard let draft = midplane, !isWorking, let version = draft[slot].body,
              let body = midplaneBodies(before: draft.sketchToReplace).first(where: { $0.version == version }) else { return }
        let key = reference.flatMap { modelPlaneFaceKey($0, on: body) }
        guard reference == nil || key != nil else { return }
        updateMidplaneFace(.init(body: version, face: key), for: slot)
    }

    func selectMidplaneFace(_ pick: Pick, generation: UUID) {
        guard let draft = midplane, canPickInViewport, generation == viewportGeneration, pick.kind == .face,
              let body = visibleGeometry.first(where: { $0.version == pick.version }),
              let key = modelPlaneFaceKey(pick.key, on: body) else { return }
        updateMidplaneFace(.init(body: body.version, face: key), for: draft.focus)
    }

    private func updateMidplaneFace(_ face: MidplaneDraft.Side, for slot: MidplaneDraft.Slot) {
        guard let draft = midplane, draft[slot] != face else { return }
        midplane?[slot] = face
        midplane?.focus = slot == .first && face.face != nil && draft.second.face == nil ? .second : slot
        resolveMidplane()
    }

    private func resolveMidplane() {
        midplane?.frame = nil
        midplane?.spacing = nil
        error = nil
        viewportGeneration = UUID()
        guard let draft = midplane,
              case .face(let first, let firstFace)? = draft.first.support,
              case .face(let second, let secondFace)? = draft.second.support,
              let firstBody = part.versions[first], let secondBody = part.versions[second] else { return }
        let previousFrame: SketchFrame? = {
            guard let id = draft.sketchToReplace, let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let sketch) = feature.parameters else { return nil }
            return sketch.frame
        }()
        run { document in
            let proposed = try await document.geometry.midplane(first: firstFace, on: firstBody.scene.solid,
                                                                 second: secondFace, on: secondBody.scene.solid)
            try Task.checkCancellation()
            document.midplane?.frame = try previousFrame?.reattached(to: proposed.frame) ?? proposed.frame
            document.midplane?.spacing = proposed.spacing
            document.viewportGeneration = UUID()
        }
    }

    var viewportMidplane: ViewportPlaneGuide? {
        guard let frame = midplane?.frame else { return nil }
        return ViewportPlaneGuide(frame: frame, halfWidth: max(0.0005, Double(camera.radius * camera.scale) * 0.24),
                                  showsThroughBodies: true)
    }

    func openMidplaneSketch() {
        guard let draft = midplane, let frame = draft.frame, let first = draft.first.support,
              let second = draft.second.support, !isWorking else { return }
        if let id = draft.sketchToReplace {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let parameters) = feature.parameters else { return }
            midplane = nil
            openSketchEditor(feature, parameters, frame: frame, support: first, secondSupport: second)
        } else {
            midplane = nil
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: frame, support: first, secondSupport: second))
        }
        viewportGeneration = UUID()
    }

    var canChooseVertexPlane: Bool {
        guard canStartFeature || (isChoosingSketchPlane && !isWorking) else { return false }
        return vertexPlaneBodies(before: nil).reduce(0) { $0 + $1.scene.mesh.vertexReferences.count } >= 3
    }

    func vertexPlaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        let bodies = feature.map { authoringPart.bodies(before: $0) } ?? authoringPart.bodies
        return bodies.filter { !$0.scene.mesh.vertexReferences.isEmpty }
    }

    func chooseVertexPlane() {
        guard canChooseVertexPlane else { return }
        let bodies = vertexPlaneBodies(before: nil)
        let eligible = picks.filter { pick in
            pick.kind == .vertex && bodies.contains { body in
                body.version == pick.version && body.scene.mesh.vertexReferences.values.contains(pick.key)
            }
        }
        var draft = VertexPlaneDraft()
        for slot in VertexPlaneDraft.Slot.allCases {
            if eligible.indices.contains(slot.rawValue) {
                let pick = eligible[slot.rawValue]
                draft[slot] = .init(body: pick.version, key: pick.key)
            } else if bodies.count == 1 {
                draft[slot].body = bodies.first?.version
            }
        }
        draft.focus = VertexPlaneDraft.Slot.allCases.first { draft[$0].key == nil } ?? .origin
        showVertexPlane(draft)
    }

    func editVertexPlane() {
        guard !editing, let feature = selectedRecord, feature.isThreeVertexSketch,
              case .sketch(let parameters) = feature.parameters else { return }
        var draft = VertexPlaneDraft()
        draft.sketchToReplace = feature.id
        draft.offset = parameters.planeOffset
        draft.frame = part.sketches[feature.id]?.supportFrame
        for slot in VertexPlaneDraft.Slot.allCases {
            if case .vertex(let body, let key) = feature.inputs[slot.rawValue] {
                draft[slot] = .init(body: body, key: key)
            }
        }
        if let index = part.blockedInputIndex(for: feature.id), let slot = VertexPlaneDraft.Slot(rawValue: index),
           part.blockedInput(for: feature.id)?.fields.contains(.vertices) == true {
            draft.focus = slot
        }
        showVertexPlane(draft)
    }

    private func showVertexPlane(_ draft: VertexPlaneDraft) {
        finishMeasurement()
        saveViewForEditing()
        sketchSupportDatums = []
        vertexPlane = draft
        picks = []
        resolveVertexPlane()
    }

    func focusVertexPlane(_ slot: VertexPlaneDraft.Slot) {
        guard vertexPlane != nil, !isWorking else { return }
        vertexPlane?.focus = slot
        viewportGeneration = UUID()
    }

    func setVertexPlaneBody(_ version: BodyVersion?, for slot: VertexPlaneDraft.Slot) {
        guard let draft = vertexPlane, !isWorking, draft[slot].body != version,
              version.map({ candidate in vertexPlaneBodies(before: draft.sketchToReplace).contains { $0.version == candidate } }) ?? true
        else { return }
        vertexPlane?[slot] = .init(body: version)
        vertexPlane?.focus = slot
        resolveVertexPlane()
    }

    func setVertexPlaneKey(_ key: String?, for slot: VertexPlaneDraft.Slot) {
        guard let draft = vertexPlane, !isWorking, let version = draft[slot].body,
              let body = vertexPlaneBodies(before: draft.sketchToReplace).first(where: { $0.version == version }),
              key.map(body.scene.mesh.vertexReferences.values.contains) ?? true else { return }
        updateVertexPlanePoint(.init(body: version, key: key), for: slot)
    }

    func selectVertexPlanePoint(_ pick: Pick, generation: UUID) {
        guard let draft = vertexPlane, canPickInViewport, generation == viewportGeneration, pick.kind == .vertex,
              let body = vertexPlaneBodies(before: draft.sketchToReplace).first(where: { $0.version == pick.version }),
              body.scene.mesh.vertexReferences.values.contains(pick.key) else { return }
        updateVertexPlanePoint(.init(body: body.version, key: pick.key), for: draft.focus)
    }

    private func updateVertexPlanePoint(_ point: VertexPlaneDraft.Point, for slot: VertexPlaneDraft.Slot) {
        guard let draft = vertexPlane, draft[slot].body != point.body || draft[slot].key != point.key else { return }
        vertexPlane?[slot] = point
        let slots = VertexPlaneDraft.Slot.allCases
        let following = slots.dropFirst(slot.rawValue + 1) + slots.prefix(slot.rawValue)
        vertexPlane?.focus = point.key == nil ? slot : following.first { vertexPlane?[$0].key == nil } ?? slot
        resolveVertexPlane()
    }

    private func resolveVertexPlane() {
        vertexPlane?.ready = false
        error = nil
        viewportGeneration = UUID()
        guard let draft = vertexPlane, draft.supports.count == VertexPlaneDraft.Slot.allCases.count else { return }
        run { document in
            let evaluator = PartEvaluator(geometry: document.geometry)
            do {
                let frame = try await evaluator.vertexSketchFrame(supports: draft.supports, in: document.authoringPart)
                _ = try frame.placed(atSketchOffset: draft.offset)
                try Task.checkCancellation()
                document.vertexPlane?.frame = frame
                document.vertexPlane?.ready = true
                document.viewportGeneration = UUID()
            } catch let failure as GeometryFailure {
                try Task.checkCancellation()
                if let index = failure.inputIndex, let slot = VertexPlaneDraft.Slot(rawValue: index) {
                    document.vertexPlane?.focus = slot
                }
                throw failure
            }
        }
    }

    var viewportVertexPlane: ViewportPlaneGuide? {
        guard let frame = vertexPlane?.placedFrame else { return nil }
        return ViewportPlaneGuide(frame: frame, halfWidth: max(0.0005, Double(camera.radius * camera.scale) * 0.24),
                                  showsThroughBodies: true)
    }

    func lookAtVertexPlane(animated: Bool = true) {
        guard let frame = vertexPlane?.placedFrame else { return }
        orient(to: Camera.angles(facing: frame.normal), animated: animated)
    }

    func openVertexPlaneSketch() {
        guard let draft = vertexPlane, draft.ready, let frame = draft.frame, !isWorking,
              let origin = draft[.origin].support, let xDirection = draft[.xDirection].support,
              let planeSide = draft[.planeSide].support else { return }
        if let id = draft.sketchToReplace {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let parameters) = feature.parameters else { return }
            vertexPlane = nil
            openSketchEditor(feature, parameters, frame: frame, support: origin, secondSupport: xDirection, thirdSupport: planeSide)
        } else {
            vertexPlane = nil
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: frame, support: origin,
                                     secondSupport: xDirection, thirdSupport: planeSide))
        }
        viewportGeneration = UUID()
    }

    var canChooseAngledPlane: Bool {
        (canStartFeature || (isChoosingSketchPlane && !isWorking)) && !angledPlaneBodies(before: nil).isEmpty
    }

    func angledPlaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        midplaneBodies(before: feature).filter { !$0.scene.mesh.edgeReferences.isEmpty }
    }

    func chooseAngledPlane() {
        guard canChooseAngledPlane else { return }
        let bodies = angledPlaneBodies(before: nil)
        let pick = planarSupport
        let picked = bodies.first { $0.version == pick?.version }
        let face = picked.flatMap { body in pick.flatMap { modelPlaneFaceKey($0.key, on: body) } }
        showAngledPlane(AngledPlaneDraft(body: picked?.version ?? (bodies.count == 1 ? bodies.first?.version : nil), face: face))
    }

    func editAngledPlane() {
        guard !editing, let feature = selectedRecord, feature.isAngledSketch,
              case .sketch(let parameters) = feature.parameters, let angle = parameters.planeAngle,
              case .face(let body, let face) = feature.inputs[0], case .edge(_, let edge) = feature.inputs[1] else { return }
        let formula = feature.expressions.first { $0.field == .planeAngle }?.formula
        let value = SketchDimensionInput(value: angle, formula: formula)
        showAngledPlane(AngledPlaneDraft(sketchToReplace: feature.id, body: body, face: face, edge: edge,
                                        angle: value, angleText: formula?.localized() ?? Dimensions.formatAngle(angle)))
    }

    private func showAngledPlane(_ draft: AngledPlaneDraft) {
        finishMeasurement()
        saveViewForEditing()
        sketchSupportDatums = []
        angledPlane = draft
        picks = []
        resolveAngledPlaneFace()
    }

    func focusAngledPlane(_ picking: AngledPlaneDraft.Picking) {
        guard let draft = angledPlane, !isWorking, picking == .face || !draft.eligibleEdges.isEmpty else { return }
        angledPlane?.picking = picking
        viewportGeneration = UUID()
    }

    func setAngledPlaneBody(_ version: BodyVersion?) {
        guard let draft = angledPlane, !isWorking, draft.body != version,
              version.map({ id in angledPlaneBodies(before: draft.sketchToReplace).contains { $0.version == id } }) ?? true else { return }
        angledPlane?.body = version
        angledPlane?.face = nil
        angledPlane?.edge = nil
        resolveAngledPlaneFace()
    }

    func setAngledPlaneFace(_ key: String?) {
        guard let draft = angledPlane, !isWorking, let version = draft.body,
              let body = angledPlaneBodies(before: draft.sketchToReplace).first(where: { $0.version == version })
        else { return }
        let face = key.flatMap { modelPlaneFaceKey($0, on: body) }
        guard key == nil || face != nil else { return }
        updateAngledPlaneFace(face, on: version)
    }

    private func updateAngledPlaneFace(_ key: String?, on version: BodyVersion) {
        guard let draft = angledPlane, draft.body != version || draft.face != key else { return }
        angledPlane?.body = version
        angledPlane?.face = key
        angledPlane?.edge = nil
        resolveAngledPlaneFace()
    }

    private func resolveAngledPlaneFace() {
        angledPlane?.eligibleEdges = []
        angledPlane?.hinge = nil
        angledPlane?.picking = .face
        error = nil
        viewportGeneration = UUID()
        guard let draft = angledPlane, let version = draft.body, let face = draft.face,
              let body = part.versions[version] else { return }
        run { document in
            let ordinals = try await document.geometry.hingeEdgeOrdinals(on: face, of: body.scene.solid)
            try Task.checkCancellation()
            let mesh = body.scene.mesh
            let eligible = ordinals.filter { mesh.edgeReferences[$0] != nil }.sorted()
            document.angledPlane?.eligibleEdges = eligible
            if !eligible.isEmpty { document.angledPlane?.picking = .edge }
            if let saved = draft.edge {
                let edge = mesh.preferredEdgeReference(saved)
                if eligible.contains(where: { mesh.edgeReferences[$0] == edge }) {
                    let hinge = try await document.geometry.faceHinge(face: face, edge: edge, on: body.scene.solid)
                    try Task.checkCancellation()
                    document.angledPlane?.hinge = hinge
                }
            }
            document.viewportGeneration = UUID()
        }
    }

    var angledPlaneEdgeKeys: Set<String> {
        guard let draft = angledPlane, let version = draft.body, let mesh = part.versions[version]?.scene.mesh else { return [] }
        return Set(draft.eligibleEdges.compactMap { mesh.edgeReferences[$0] })
    }

    func setAngledPlaneEdge(_ reference: String?) {
        guard let draft = angledPlane, !isWorking, let version = draft.body, let face = draft.face,
              let body = part.versions[version] else { return }
        let key = reference.map(body.scene.mesh.preferredEdgeReference)
        guard key != draft.edge, key.map(angledPlaneEdgeKeys.contains) ?? true else { return }
        angledPlane?.edge = key
        angledPlane?.hinge = nil
        error = nil
        viewportGeneration = UUID()
        guard let key else { return }
        run { document in
            let hinge = try await document.geometry.faceHinge(face: face, edge: key, on: body.scene.solid)
            try Task.checkCancellation()
            document.angledPlane?.hinge = hinge
            document.viewportGeneration = UUID()
        }
    }

    func selectAngledPlaneSupport(_ pick: Pick, generation: UUID) {
        guard let draft = angledPlane, canPickInViewport, generation == viewportGeneration else { return }
        switch (draft.picking, pick.kind) {
        case (.face, .face):
            guard let body = visibleGeometry.first(where: { $0.version == pick.version }),
                  let key = modelPlaneFaceKey(pick.key, on: body) else { return }
            updateAngledPlaneFace(key, on: pick.version)
        case (.edge, .edge) where draft.body == pick.version:
            setAngledPlaneEdge(pick.key)
        default:
            return
        }
    }

    func setAngledPlaneAngle(_ text: String) {
        guard let draft = angledPlane, text != draft.angleText else { return }
        angledPlane?.angleText = text
        do {
            let angle = try SketchDimensionInput(text, kind: .angle, unit: unit, parameters: parameterValues)
            try SketchParameters.validatePlaneAngle(angle.value)
            angledPlane?.angle = angle
            angledPlane?.angleIssue = nil
        } catch {
            angledPlane?.angleIssue = error.localizedDescription
        }
        viewportGeneration = UUID()
    }

    var viewportAngledPlane: ViewportPlaneGuide? {
        guard let frame = angledPlane?.frame else { return nil }
        return ViewportPlaneGuide(frame: frame, halfWidth: max(0.0005, Double(camera.radius * camera.scale) * 0.24),
                                  showsThroughBodies: true, marksPositiveX: true)
    }

    func openAngledPlaneSketch() {
        guard let draft = angledPlane, let version = draft.body, let face = draft.face, let edge = draft.edge,
              let frame = draft.frame, draft.angleIssue == nil, !isWorking else { return }
        let support = FeatureInput.face(version, face)
        let hinge = FeatureInput.edge(version, edge)
        if let id = draft.sketchToReplace {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let parameters) = feature.parameters else { return }
            angledPlane = nil
            openSketchEditor(feature, parameters, frame: frame, support: support, secondSupport: hinge, planeAngle: draft.angle)
        } else {
            angledPlane = nil
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: frame, support: support,
                                     secondSupport: hinge, planeAngle: draft.angle))
        }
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
        guard canStartFeature else { return }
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
        if session.secondSupport != nil {
            session.draft.coordinateSpace = .planarFace
        } else if case .face(let version, let key) = session.support {
            session.draft.coordinateSpace = .planarFace
            if let mesh = part.versions[version]?.scene.mesh {
                session.supportOutline = SketchSupportOutline(mesh: mesh, face: mesh.preferredFaceReference(key),
                                                              frame: session.frame)
            }
        } else if case .pathNormal = session.support {
            session.draft.coordinateSpace = .planarFace
        } else {
            session.draft.coordinateSpace = .datum
        }
        finishMeasurement()
        saveViewForEditing()
        sketchTools.reset()
        sketchHistory = SketchDraftHistory()
        canceledSketchGestures.removeAll()
        sketchEdgeProjection = nil
        sketchMirror = nil
        sketchMove = nil
        sketchPattern = nil
        sketchOutline = nil
        sketchFillet = nil
        sketchPaste = nil
        inspectingSolidDuringSketch = false
        sketch = session
        sketchEditFeedback = SketchEditFeedback()
        picks = []
        error = nil
    }

    var sketchProjectionBodies: [EvaluatedBody] {
        sketchProjectionBodies(forFaceBoundary: sketchEdgeProjection?.faceBoundary == true)
    }

    private func sketchProjectionBodies(forFaceBoundary faceBoundary: Bool) -> [EvaluatedBody] {
        guard let sketch else { return [] }
        return authoringPart.bodies(before: sketch.id).filter { body in
            let mesh = body.scene.mesh
            if faceBoundary { return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil } }
            return mesh.edges.contains { $0.isProjectable && $0.role != .seam && mesh.edgeReferences[$0.key] != nil }
        }
    }

    private var canBeginSketchProjection: Bool {
        canChooseSketchTool && solveDraft == nil && sketchTools.guides.isEmpty && sketchTools.pendingTrim == nil
            && sketchTools.pendingExtend == nil
    }

    var canProjectSketchEdge: Bool { canBeginSketchProjection && !sketchProjectionBodies(forFaceBoundary: false).isEmpty }
    var canProjectSketchFaceBoundary: Bool { canBeginSketchProjection && !sketchProjectionBodies(forFaceBoundary: true).isEmpty }

    func sketchProjectionEdgeOptions(for version: BodyVersion) -> [Pick] {
        guard let body = sketchProjectionBodies.first(where: { $0.version == version }) else { return [] }
        let mesh = body.scene.mesh
        return mesh.edges.compactMap { edge in
            guard edge.isProjectable, edge.role != .seam, let key = mesh.edgeReferences[edge.key] else { return nil }
            return Pick(kind: .edge, version: version, key: key, meshOrdinal: edge.key)
        }
    }

    func projectedEdgeLabel(_ version: BodyVersion, key: String) -> String {
        let name = bodyDisplayNames.label(for: version.bodyId)
        guard let mesh = part.versions[version]?.scene.mesh,
              let number = mesh.edgeReferences.first(where: { $0.value == mesh.preferredEdgeReference(key) })?.key else {
            return "Unavailable edge · \(name)"
        }
        let title = mesh.edges.first { $0.key == number }?.isSpline == true ? "Spline edge" : "Edge"
        return "\(name) · \(title) \(number)"
    }

    func sketchProjectionFaceOptions(for version: BodyVersion) -> [Pick] {
        guard let mesh = sketchProjectionBodies.first(where: { $0.version == version })?.scene.mesh else { return [] }
        return mesh.planarFaceKeys.sorted().compactMap { ordinal in
            mesh.faceReferences[ordinal].map { Pick(kind: .face, version: version, key: $0, meshOrdinal: ordinal) }
        }
    }

    func sketchProjectionSourceLabel(_ pick: Pick) -> String {
        if pick.kind == .edge { return projectedEdgeLabel(pick.version, key: pick.key) }
        let name = bodyDisplayNames.label(for: pick.version.bodyId)
        if let number = pick.meshOrdinal { return "\(name) · Face \(number)" }
        return "\(name) · Planar face"
    }

    func beginSketchProjection(replacing entity: CADID? = nil, faceBoundary: Bool = false) {
        guard canBeginSketchProjection, let sketch, entity.map(sketch.projectedEntities.contains) ?? true,
              !faceBoundary || entity == nil else { return }
        let bodies = sketchProjectionBodies(forFaceBoundary: faceBoundary)
        guard !bodies.isEmpty else { return }
        let support: BodyVersion? = if case .face(let version, _) = sketch.support { version } else { nil }
        let preferred = bodies.first { $0.version == support } ?? bodies.first
        stopCameraTurn()
        cancelProjectionTransition()
        sketchEdgeProjection = SketchEdgeProjectionDraft(entity: entity ?? CADID(), replacing: entity != nil,
                                                         faceBoundary: faceBoundary, returnCamera: camera,
                                                         construction: !faceBoundary, body: preferred?.version)
        inspectingSolidDuringSketch = true
        error = nil
        viewportGeneration = UUID()
    }

    func chooseSketchProjectionBody(_ version: BodyVersion) {
        guard !isWorking, var projection = sketchEdgeProjection, projection.body != version,
              sketchProjectionBodies.contains(where: { $0.version == version }) else { return }
        projection.body = version
        projection.source = nil
        projection.solution = nil
        projection.links = []
        sketchEdgeProjection = projection
        error = nil
        viewportGeneration = UUID()
    }

    func setSketchProjectionConstruction(_ construction: Bool) {
        guard !isWorking, var projection = sketchEdgeProjection, !projection.replacing else { return }
        projection.construction = construction
        sketchEdgeProjection = projection
    }

    func previewSketchProjection(_ pick: Pick, generation: UUID) {
        guard !isWorking, generation == viewportGeneration, var projection = sketchEdgeProjection,
              pick.kind == (projection.faceBoundary ? .face : .edge), !pick.key.isEmpty,
              let sketch, let frame = sketch.placedFrame,
              let body = sketchProjectionBodies.first(where: { $0.version == pick.version }) else { return }
        projection.body = body.version
        projection.source = pick
        projection.solution = nil
        projection.links = []
        sketchEdgeProjection = projection
        viewportGeneration = UUID()
        run(previewing: true) { document in
            let keys = try await document.sketchProjectionEdgeKeys(for: pick, on: body, in: frame)
            let mesh = body.scene.mesh
            let existing = Set(sketch.projectedEdges.compactMap { input -> String? in
                guard case .projectedEdge(let version, let key, let id) = input,
                      version == pick.version, id != projection.entity else { return nil }
                return mesh.preferredEdgeReference(key)
            })
            guard keys.allSatisfy({ !existing.contains($0) }) else {
                let message = projection.faceBoundary ? "The boundary includes an edge already linked to this sketch."
                    : "This edge is already linked to the sketch."
                throw SketchError.invalid(message)
            }
            var draft = sketch.draft
            var links: [FeatureInput] = []
            for (index, key) in keys.enumerated() {
                try Task.checkCancellation()
                let entity = index == 0 ? projection.entity : CADID()
                let edge = try await document.geometry.projectionGeometry(ofEdge: key, on: body.scene.solid)
                let curve = try SketchProjection.curve(edge, in: frame, coordinateSpace: draft.coordinateSpace)
                if projection.replacing { try SketchProjection.update(curve, entity: entity, in: &draft) }
                else { try SketchProjection.add(curve, id: entity, to: &draft, construction: projection.construction) }
                links.append(.projectedEdge(pick.version, key, entity))
            }
            let input = draft
            let solver = document.sketchSolver
            let worker = Task.detached(priority: .userInitiated) { try solver.solve(input) }
            let solved = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard var current = document.sketchEdgeProjection, current.id == projection.id,
                  document.sketch?.id == sketch.id else { return }
            guard solved.status.accepted else { throw SketchError.invalid("The projection conflicts with this sketch's constraints.") }
            current.solution = solved
            current.links = links
            document.sketchEdgeProjection = current
            document.viewportGeneration = UUID()
        }
    }

    private func sketchProjectionEdgeKeys(for source: Pick, on body: EvaluatedBody, in frame: SketchFrame) async throws -> [String] {
        let mesh = body.scene.mesh
        if source.kind == .edge { return [mesh.preferredEdgeReference(source.key)] }
        let plane = try await geometry.plane(ofFace: source.key, on: body.scene.solid)
        guard simd_length(simd_cross(plane.normal, frame.normal)) <= sin(SketchSolver.angularTolerance) else {
            throw SketchError.invalid("Choose a planar face parallel to the sketch plane.")
        }
        let ordinals = try await geometry.projectionBoundaryEdges(ofFace: source.key, on: body.scene.solid)
        let keys = ordinals.compactMap { mesh.edgeReferences[$0].map(mesh.preferredEdgeReference) }
        guard keys.count == ordinals.count, !keys.isEmpty, Set(keys).count == keys.count else {
            throw SketchError.invalid("The face boundary needs a persistent reference for every edge.")
        }
        return keys
    }

    func lookAtSketchProjection(animated: Bool = true) {
        let projections = viewportSketchProjections
        let points = projections.flatMap(\.extentPoints)
        guard let first = points.first, let projection = projections.first else { return }
        camera.fit(minimum: points.reduce(first, simd_min), maximum: points.reduce(first, simd_max))
        orient(to: Camera.angles(facing: projection.frame.normal), animated: animated)
    }

    func applySketchProjection() {
        guard !isWorking, let projection = sketchEdgeProjection, !projection.links.isEmpty,
              let result = projection.solution, var session = sketch else { return }
        sketchHistory.record(session, gesture: nil)
        if let index = session.projectedEdges.firstIndex(where: { input in
            if case .projectedEdge(_, _, let id) = input { return id == projection.entity }
            return false
        }) {
            session.projectedEdges[index] = projection.links[0]
        } else {
            session.projectedEdges += projection.links
        }
        session.draft = result.sketch
        let ids = Set(projection.projectedEntities)
        if !projection.replacing {
            for index in session.draft.entities.indices where ids.contains(session.draft.entities[index].id) {
                session.draft.entities[index].construction = projection.construction
            }
        }
        session.status = result.status
        session.degreesOfFreedom = result.degreesOfFreedom
        sketch = session
        sketchTools.choose(.select)
        sketchTools.replaceSelection(projection.projectedEntities.map { SketchRef($0, .entity) })
        sketchEditFeedback = SketchEditFeedback()
        profileIssues = []
        cancelSketchProjection()
    }

    func cancelSketchProjection() {
        guard let projection = sketchEdgeProjection else { return }
        if isWorking { cancelLoad() }
        stopCameraTurn()
        cancelProjectionTransition()
        camera = projection.returnCamera
        sketchEdgeProjection = nil
        inspectingSolidDuringSketch = false
        error = nil
        viewportGeneration = UUID()
    }

    func makeSketchProjectionIndependent(_ entity: CADID) {
        guard sketch?.projectedEntities.contains(entity) == true else { return }
        enqueueSketchEdit(SketchEdit(unlinkProjection: entity) { draft, _ in
            SketchProjection.makeIndependent(entity, in: &draft)
            return []
        })
    }

    var sketchMirrorAxes: [SketchEntity] {
        guard let draft = sketch?.draft else { return [] }
        let copies = sketchMirror?.linked == true ? draft.linkedCopyEntities : []
        let sources = sketchMirror?.editingLink != nil ? sketchMirror?.selection ?? [] : []
        return draft.entities.filter { $0.curve.kind == .line && !copies.contains($0.id) && !sources.contains($0.id) }
    }

    var hasSketchPreviewCommand: Bool {
        sketchMirror != nil || sketchOutline != nil || sketchFillet != nil || sketchPaste != nil || sketchMove != nil
            || sketchPattern != nil
    }

    var sketchGeometryPreview: SketchGeometryPreview? {
        sketchMirror?.preview ?? sketchOutline?.preview ?? sketchFillet?.review?.preview ?? sketchPaste?.preview ?? sketchMove?.preview
            ?? sketchPattern?.preview
    }

    private var canBeginSketchPreviewCommand: Bool {
        canChooseSketchTool && solveDraft == nil && sketchTools.guides.isEmpty
            && sketchTools.pendingTrim == nil && sketchTools.pendingExtend == nil
    }

    var canBeginSketchMirror: Bool {
        canBeginSketchPreviewCommand && sketchTools.selection.contains { $0.entityId != nil } && !sketchMirrorAxes.isEmpty
    }

    var canEditSketchMirror: Bool { canBeginSketchPreviewCommand }

    func beginSketchMirror() {
        guard canBeginSketchMirror else { return }
        let selection = Set(sketchTools.selection.compactMap(\.entityId))
        let axes = sketchMirrorAxes.filter { $0.construction && (selection.count > 1 || !selection.contains($0.id)) }
        sketchTools.choose(.select)
        sketchMirror = SketchMirrorDraft(selection: selection, axis: axes.count == 1 ? axes.first?.id : nil)
        error = nil
    }

    func chooseSketchMirrorAxis(_ axis: CADID?) {
        guard !isWorking, let mirror = sketchMirror, mirror.axis != axis,
              axis.map({ id in sketchMirrorAxes.contains { $0.id == id } }) ?? true else { return }
        sketchMirror?.axis = axis
        sketchMirror?.previewIsCurrent = false
        error = nil
    }

    func setSketchMirrorLinked(_ enabled: Bool) {
        guard !isWorking, var mirror = sketchMirror, mirror.editingLink == nil, mirror.linked != enabled else { return }
        mirror.linked = enabled
        mirror.previewIsCurrent = false
        if enabled, let axis = mirror.axis, sketch?.draft.linkedCopyEntities.contains(axis) == true {
            mirror.axis = nil
        }
        sketchMirror = mirror
        error = nil
    }

    func editSketchMirror(_ id: CADID) {
        guard canEditSketchMirror, let sketch, let link = sketch.draft.mirrorLinks.first(where: { $0.id == id }) else { return }
        sketchTools.choose(.select)
        sketchTools.replaceSelection(link.sourceIDs.map { SketchRef($0, .entity) })
        sketchMirror = .init(selection: Set(link.sourceIDs), axis: link.axisID, linked: true, editingLink: id)
        error = nil
    }

    func previewSketchMirror() {
        guard !isWorking, let mirror = sketchMirror, let axis = mirror.axis, let source = sketch else { return }
        sketchMirror?.previewIsCurrent = false
        run(previewing: true) { document in
            let selected = mirror.selection.subtracting([axis])
            var proposed = source
            let outputs: Set<CADID>
            if mirror.linked {
                let draft = source.draft
                let prior = draft.mirrorLinks.first { $0.id == mirror.editingLink }
                let ids = prior?.sourceIDs ?? draft.entities.map(\.id).filter(selected.contains)
                let link = try SketchMirrorLink(id: mirror.editingLink ?? mirror.linkID, sourceIDs: ids, axisID: axis)
                let worker = Task.detached(priority: .userInitiated) { try draft.settingSketchMirror(link) }
                proposed.draft = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                outputs = link.outputIDs
            } else {
                guard selected.isDisjoint(with: source.projectedEntities) else {
                    throw SketchError.invalid("Make the selected projected curves independent before mirroring them.")
                }
                guard selected.isDisjoint(with: source.linkedEntities) else {
                    throw SketchError.invalid("Make linked copies independent before mirroring them.")
                }
                let reflected = try source.draft.mirror(selected, across: axis)
                proposed.draft = reflected.draft
                proposed.dimensionFormulas = try reflected.dimensionFormulas(copying: source.dimensionFormulas,
                    from: source.draft, parameters: document.parameterValues)
                outputs = Set(reflected.entityIDs.values)
            }
            try Task.checkCancellation()
            let revision = document.part.package.manifest.revision
            let candidate = try await document.prepareCandidate(for: document.sketchFeature(proposed))
            let preview = try document.validatedSketchGeometry(proposed, source: selected, created: outputs,
                action: "mirror", candidate: candidate, revision: revision, allowingDownstreamProblems: mirror.linked)
            guard var current = document.sketchMirror, current.id == mirror.id else { return }
            current.preview = preview
            current.previewIsCurrent = true
            current.downstreamProblems = candidate.downstreamProblems
            document.sketchMirror = current
        }
    }

    var canApplySketchMirror: Bool {
        sketchMirror?.previewIsCurrent == true && canApplySketchGeometry(sketchMirror?.preview)
    }

    func applySketchMirror() {
        guard canApplySketchMirror else { return }
        applySketchGeometry(sketchMirror?.preview)
    }

    func cancelSketchMirror() {
        guard sketchMirror != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchMirror = nil
        error = nil
    }

    func makeSketchMirrorIndependent(_ id: CADID) {
        editSketch { draft in
            guard let link = draft.mirrorLinks.first(where: { $0.id == id }),
                  link.outputIDs.isSubset(of: Set(draft.entities.map(\.id))) else { return }
            draft.makeSketchMirrorIndependent(id)
        }
    }

    func removeSketchMirror(_ id: CADID) {
        editSketch { draft in
            draft = try draft.removingSketchMirror(id)
        }
    }

    var canBeginSketchMove: Bool {
        canBeginSketchPreviewCommand && sketchTools.tool == .select && sketchTools.marquee == nil
            && !selectedSketchCurveIDs.isEmpty
    }

    func beginSketchMove() {
        guard canBeginSketchMove else { return }
        sketchMove = SketchMoveDraft(selection: selectedSketchCurveIDs)
        error = nil
    }

    func setSketchMoveCoordinate(_ value: String, axis: Int) {
        guard !isWorking, var move = sketchMove else { return }
        switch axis {
        case 0 where move.x != value: move.x = value
        case 1 where move.y != value: move.y = value
        default: return
        }
        move.previewIsCurrent = false
        sketchMove = move
        error = nil
    }

    func previewSketchMove() {
        guard !isWorking, let move = sketchMove, let source = sketch else { return }
        sketchMove?.previewIsCurrent = false
        run(previewing: true) { document in
            let displacement = try move.displacement(unit: document.unit, parameters: document.parameterValues)
            let draft = source.draft
            let projected = source.projectedEntities
            let selection = move.selection
            let worker = Task.detached(priority: .userInitiated) {
                try draft.translating(selection, by: displacement, excludingProjected: projected)
            }
            let translation = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            var proposed = source
            proposed.draft = translation.draft
            for constraint in source.draft.constraints where translation.translatedFixedConstraints.contains(constraint.id) {
                guard case .point(let point) = constraint.value else { continue }
                for axis in 0..<2 {
                    let field = SketchDimensionField.coordinate(constraint.id, axis)
                    if let formula = proposed.dimensionFormulas[field] {
                        proposed.dimensionFormulas[field] = try formula.adjusted(
                            from: point[axis], to: point[axis] + displacement[axis], as: .length)
                    }
                }
            }
            let baseline = document.part
            let candidate = try await document.prepareCandidate(for: document.sketchFeature(proposed))
            var preview = try document.validatedSketchGeometry(proposed, source: translation.moved, created: [],
                                                               action: "move", candidate: candidate,
                                                               revision: baseline.package.manifest.revision)
            preview.selectionAfterApply = move.selection.subtracting(translation.derived)
            guard var current = document.sketchMove, current.id == move.id else { return }
            current.preview = preview
            current.previewIsCurrent = true
            current.volumeChanges = document.sketchMoveVolumeChanges(from: baseline, to: candidate.result)
            document.sketchMove = current
        }
    }

    private func sketchMoveVolumeChanges(from baseline: PartEvaluation, to proposed: PartEvaluation) -> [SketchMoveVolumeChange] {
        let before = Dictionary(uniqueKeysWithValues: baseline.bodies.map { ($0.id, $0.scene.properties.volume) })
        let after = Dictionary(uniqueKeysWithValues: proposed.bodies.map { ($0.id, $0.scene.properties.volume) })
        let records = proposed.package.manifest.bodies + baseline.package.manifest.bodies.filter { after[$0.id] == nil }
        var presented = Set<CADID>()
        return records.compactMap { body in
            guard presented.insert(body.id).inserted else { return nil }
            let current = before[body.id] ?? 0
            let changed = after[body.id] ?? 0
            let tolerance = max(0.000001, max(current, changed) * 1e-9)
            guard abs(current - changed) > tolerance else { return nil }
            return SketchMoveVolumeChange(id: body.id, name: body.name, current: current, proposed: changed)
        }
    }

    var canApplySketchMove: Bool {
        sketchMove?.previewIsCurrent == true && canApplySketchGeometry(sketchMove?.preview)
    }

    func applySketchMove() {
        guard canApplySketchMove else { return }
        applySketchGeometry(sketchMove?.preview)
    }

    func cancelSketchMove() {
        guard sketchMove != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchMove = nil
        error = nil
    }

    func beginSketchPaste(_ payload: SketchClipboardPayload) {
        guard canPasteSketchCurves else { return }
        guard payload.formatVersion == SketchClipboardPayload.currentVersion, !payload.geometry.entities.isEmpty else {
            report(SketchError.invalid("The clipboard does not contain a supported MacCad sketch."))
            return
        }
        sketchTools.choose(.select)
        sketchPaste = SketchPasteDraft(payload: payload, in: part.package.manifest.documentId, unit: unit)
        error = nil
    }

    func setSketchPasteCoordinate(_ value: String, axis: Int) {
        guard !isWorking, var paste = sketchPaste else { return }
        switch axis {
        case 0 where paste.x != value: paste.x = value
        case 1 where paste.y != value: paste.y = value
        default: return
        }
        paste.placement = nil
        paste.preview = nil
        sketchPaste = paste
        error = nil
    }

    func placeSketchPaste(at point: Point2) {
        guard !isWorking, sketchPaste != nil, let sketch else { return }
        guard sketch.draft.coordinateSpace.contains(point) else {
            report(SketchError.invalid("The paste anchor is outside the sketch coordinate range."))
            return
        }
        sketchPaste?.place(at: point, unit: unit)
        previewSketchPaste()
    }

    func previewSketchPaste() {
        guard !isWorking, let paste = sketchPaste, let source = sketch else { return }
        let point: Point2
        do {
            point = try paste.target(unit: unit, parameters: parameterValues)
            guard source.draft.coordinateSpace.contains(point) else {
                throw SketchError.invalid("The paste anchor is outside the sketch coordinate range.")
            }
        } catch {
            report(error)
            return
        }
        sketchPaste?.place(at: point, unit: unit)
        run(previewing: true) { document in
            let placed = try source.draft.pasting(paste.payload.geometry, at: point)
            var proposed = source
            proposed.draft = placed.draft
            if paste.formulasKept {
                proposed.dimensionFormulas.merge(try paste.payload.formulas(for: placed)) { _, new in new }
            }
            let preview = try await document.checkSketchGeometry(proposed, source: [], created: Set(placed.entityIDs.values),
                                                                  action: "paste", allowingDownstreamProblems: true)
            guard document.sketchPaste?.id == paste.id, document.sketchPaste?.placement == point else { return }
            document.sketchPaste?.preview = preview
        }
    }

    var canApplySketchPaste: Bool { canApplySketchGeometry(sketchPaste?.preview) }

    func applySketchPaste() { applySketchGeometry(sketchPaste?.preview) }

    func cancelSketchPaste() {
        guard sketchPaste != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchPaste = nil
        error = nil
    }

    var sketchOutlineOptions: [SketchEntity] {
        guard let draft = sketch?.draft else { return [] }
        let copies = draft.linkedCopyEntities
        return draft.entities.filter { !$0.construction && $0.curve.kind != .spline && !copies.contains($0.id) }
    }

    var canBeginSketchOutline: Bool { canBeginSketchPreviewCommand && !sketchOutlineOptions.isEmpty }

    func beginSketchOutline() {
        guard canBeginSketchOutline else { return }
        let selected = Set(sketchTools.selection.compactMap(\.entityId))
        let options = sketchOutlineOptions
        let picked = options.filter { selected.contains($0.id) }
        let boundary = picked.count == 1 ? picked.first?.id : (options.count == 1 ? options.first?.id : nil)
        sketchTools.choose(.select)
        sketchOutline = SketchOutlineDraft(boundary: boundary, distance: Dimensions.format(2, unit: unit))
        error = nil
    }

    func editSketchOutline(_ id: CADID) {
        guard canBeginSketchOutline, let sketch,
              let link = sketch.draft.outlineOffsets.first(where: { $0.id == id }) else { return }
        let distance = sketch.dimensionFormulas[.outlineOffset(id)]?.localized() ?? Dimensions.format(link.distance, unit: unit)
        sketchTools.choose(.select)
        sketchOutline = SketchOutlineDraft(boundary: link.seed, distance: distance,
                                           direction: link.outward ? .outward : .inward, editingLink: id)
        error = nil
    }

    func setSketchOutlineBoundary(_ boundary: CADID?) {
        guard sketchOutline?.editingLink == nil,
              boundary.map({ id in sketchOutlineOptions.contains { $0.id == id } }) ?? true,
              sketchOutline?.boundary != boundary else { return }
        changeSketchOutline { $0.boundary = boundary }
    }

    func setSketchOutlineDistance(_ distance: String) {
        guard sketchOutline?.distance != distance else { return }
        changeSketchOutline { $0.distance = distance }
    }

    func setSketchOutlineDirection(_ direction: SketchOutlineDraft.Direction) {
        guard sketchOutline?.direction != direction else { return }
        changeSketchOutline { $0.direction = direction }
    }

    func setSketchOutlineLinked(_ linked: Bool) {
        guard sketchOutline?.editingLink == nil, sketchOutline?.linked != linked else { return }
        changeSketchOutline { $0.linked = linked }
    }

    private func changeSketchOutline(_ change: (inout SketchOutlineDraft) -> Void) {
        guard !isWorking, var outline = sketchOutline else { return }
        change(&outline)
        outline.preview = nil
        sketchOutline = outline
        error = nil
    }

    func cancelSketchOutline() {
        guard sketchOutline != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchOutline = nil
        error = nil
    }

    func previewSketchOutline() {
        guard !isWorking, let outline = sketchOutline, let boundary = outline.boundary, let source = sketch else { return }
        sketchOutline?.preview = nil
        run(previewing: true) { document in
            let original = source.draft.outlineOffsets.first { $0.id == outline.editingLink }
            let unit = document.unit
            let input: SketchDimensionInput
            if let original, source.dimensionFormulas[.outlineOffset(original.id)] == nil,
               outline.distance == Dimensions.format(original.distance, unit: unit) {
                input = SketchDimensionInput(value: original.distance)
            } else {
                input = try SketchDimensionInput(outline.distance, kind: .length, unit: unit,
                                                 parameters: document.parameterValues)
            }
            let outward = outline.direction == .outward
            let offset = if let id = outline.editingLink {
                try source.draft.editingOutlineOffset(id, distance: input.value, outward: outward)
            } else if outline.linked {
                try source.draft.linkedOffsetOutline(from: boundary, distance: input.value, outward: outward)
            } else {
                try source.draft.offsetOutline(from: boundary, distance: input.value, outward: outward)
            }
            var proposed = source
            proposed.draft = offset.draft
            if outline.linked {
                guard let id = outline.editingLink ?? offset.draft.outlineOffsets.last?.id else {
                    throw SketchError.invalid("The offset could not be linked to its source.")
                }
                proposed.dimensionFormulas[.outlineOffset(id)] = input.formula
            } else {
                proposed.dimensionFormulas = try offset.dimensionFormulas(copying: source.dimensionFormulas, from: source.draft,
                                                                          distance: input.value, distanceFormula: input.formula,
                                                                          outward: outward, parameters: document.parameterValues)
            }
            let preview = try await document.checkSketchGeometry(proposed, source: offset.sourceIDs,
                                                                  created: offset.copiedIDs, action: "offset")
            guard document.sketchOutline?.id == outline.id else { return }
            document.sketchOutline?.preview = preview
        }
    }

    var canApplySketchOutline: Bool { canApplySketchGeometry(sketchOutline?.preview) }

    func applySketchOutline() { applySketchGeometry(sketchOutline?.preview) }

    func makeSketchOutlineIndependent(_ id: CADID) {
        editSketchWithFormulas { draft, formulas in
            draft.makeOutlineOffsetIndependent(id)
            formulas[.outlineOffset(id)] = nil
        }
    }

    func removeSketchOutline(_ id: CADID) {
        guard let outputs = sketch?.draft.outlineOffsets.first(where: { $0.id == id })?.outputIDs else { return }
        deleteSketchCurves(Set(outputs))
    }

    var canEditSketchPattern: Bool { canBeginSketchPreviewCommand }

    var canBeginSketchPattern: Bool {
        guard canEditSketchPattern, let sketch else { return false }
        let sources = selectedSketchCurveIDs
        return !sources.isEmpty && sources.isDisjoint(with: sketch.draft.linkedCopyEntities)
    }

    func beginSketchPattern() { beginSketchPattern(kind: .rectangular) }

    func beginSketchCircularPattern() { beginSketchPattern(kind: .circular) }

    private func beginSketchPattern(kind: SketchPatternDraft.Kind) {
        guard canBeginSketchPattern, let sketch else { return }
        let selection = selectedSketchCurveIDs
        let sources = sketch.draft.entities.map(\.id).filter(selection.contains)
        let step = Dimensions.format(15, unit: unit)
        showSketchPattern(.init(linkID: CADID(), sources: sources, editing: false, kind: kind,
                               fields: [.columns: "2", .rows: "2", .columnSpacing: step, .rowSpacing: step,
                                        .instances: "6", .centerX: "0", .centerY: "0", .sweep: "360"]))
    }

    func editSketchPattern(_ id: CADID) {
        guard canBeginSketchPreviewCommand, let sketch else { return }
        let kind: SketchPatternDraft.Kind
        let sources: [CADID]
        if let link = sketch.draft.rectangularPatterns.first(where: { $0.id == id }) {
            kind = .rectangular
            sources = link.sourceIDs
        } else if let link = sketch.draft.circularPatterns.first(where: { $0.id == id }) {
            kind = .circular
            sources = link.sourceIDs
        } else { return }
        let fields = Dictionary(uniqueKeysWithValues: kind.dimensions.compactMap { field -> (SketchPatternDimension, String)? in
            guard let value = field.storedValue(in: sketch.draft, patternID: id) else { return nil }
            return (field, sketch.dimensionFormulas[.pattern(id, field)]?.localized() ?? field.text(value, unit: unit))
        })
        showSketchPattern(.init(linkID: id, sources: sources, editing: true, kind: kind, fields: fields))
    }

    private func showSketchPattern(_ pattern: SketchPatternDraft) {
        sketchTools.choose(.select)
        sketchTools.replaceSelection(pattern.sources.map { SketchRef($0, .entity) })
        sketchPattern = pattern
        error = nil
    }

    func setSketchPatternField(_ field: SketchPatternDimension, text: String) {
        guard !isWorking, var pattern = sketchPattern, pattern.kind.dimensions.contains(field), pattern.fields[field] != text else { return }
        pattern.fields[field] = text
        pattern.previewIsCurrent = false
        sketchPattern = pattern
        error = nil
    }

    func setSketchPatternKind(_ kind: SketchPatternDraft.Kind) {
        guard !isWorking, var pattern = sketchPattern, !pattern.editing, pattern.kind != kind else { return }
        pattern.kind = kind
        pattern.pickingCenter = false
        pattern.preview = nil
        pattern.previewIsCurrent = false
        pattern.downstreamProblems = []
        sketchPattern = pattern
        error = nil
    }

    func toggleSketchPatternCenterPicking() {
        guard !isWorking, var pattern = sketchPattern, pattern.kind == .circular else { return }
        pattern.pickingCenter.toggle()
        sketchPattern = pattern
        error = nil
    }

    func setSketchPatternCenter(_ point: Point2) {
        guard !isWorking, var pattern = sketchPattern, pattern.pickingCenter,
              sketch?.draft.coordinateSpace.contains(point) == true else { return }
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...11)).grouping(.never)
        pattern.fields[.centerX] = (point.x / unit.multiplier).formatted(number)
        pattern.fields[.centerY] = (point.y / unit.multiplier).formatted(number)
        pattern.pickingCenter = false
        pattern.previewIsCurrent = false
        sketchPattern = pattern
        error = nil
    }

    func previewSketchPattern() {
        guard !isWorking, let pattern = sketchPattern, !pattern.pickingCenter, let source = sketch else { return }
        sketchPattern?.previewIsCurrent = false
        run(previewing: true) { document in
            let unit = document.unit
            let parameters = document.parameterValues
            var proposed = source
            var values: [SketchPatternDimension: Double] = [:]
            for field in pattern.kind.dimensions {
                let key = SketchDimensionField.pattern(pattern.linkID, field)
                let text = pattern.fields[field, default: ""]
                let input: SketchDimensionInput
                if let value = field.storedValue(in: source.draft, patternID: pattern.linkID),
                   source.dimensionFormulas[key] == nil, text == field.text(value, unit: unit) {
                    input = .init(value: value)
                } else {
                    input = try SketchDimensionInput(text, kind: field.parameterKind, unit: unit, parameters: parameters)
                }
                values[field] = input.value
                proposed.dimensionFormulas[key] = input.formula
            }
            let draft = source.draft
            let kind = pattern.kind, id = pattern.linkID, sources = pattern.sources, resolved = values
            let worker = Task.detached(priority: .userInitiated) { () throws -> (SketchDraft, Set<CADID>) in
                switch kind {
                case .rectangular:
                    guard let columns = Int(exactly: resolved[.columns, default: .nan]),
                          let rows = Int(exactly: resolved[.rows, default: .nan]) else {
                        throw SketchError.invalid("Enter whole numbers for columns and rows.")
                    }
                    let link = try SketchRectangularPattern(id: id, sourceIDs: sources, columns: columns, rows: rows,
                        columnSpacing: resolved[.columnSpacing, default: .nan], rowSpacing: resolved[.rowSpacing, default: .nan])
                    return (try draft.settingRectangularPattern(link), link.outputIDs)
                case .circular:
                    guard let count = Int(exactly: resolved[.instances, default: .nan]) else {
                        throw SketchError.invalid("Enter a whole number of instances.")
                    }
                    let center = Point2(resolved[.centerX, default: .nan], resolved[.centerY, default: .nan])
                    let link = try SketchCircularPattern(id: id, sourceIDs: sources, count: count, center: center,
                                                         sweep: resolved[.sweep, default: .nan])
                    return (try draft.settingCircularPattern(link), link.outputIDs)
                }
            }
            let (placed, outputs) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            proposed.draft = placed
            try Task.checkCancellation()
            let revision = document.part.package.manifest.revision
            let candidate = try await document.prepareCandidate(for: document.sketchFeature(proposed))
            let preview = try document.validatedSketchGeometry(proposed, source: Set(pattern.sources), created: outputs,
                                                               action: "pattern", candidate: candidate, revision: revision,
                                                               allowingDownstreamProblems: true)
            guard var current = document.sketchPattern, current.id == pattern.id else { return }
            current.preview = preview
            current.previewIsCurrent = true
            current.downstreamProblems = candidate.downstreamProblems
            document.sketchPattern = current
        }
    }

    var canApplySketchPattern: Bool {
        sketchPattern?.previewIsCurrent == true && sketchPattern?.pickingCenter == false
            && canApplySketchGeometry(sketchPattern?.preview)
    }

    func applySketchPattern() {
        guard canApplySketchPattern else { return }
        applySketchGeometry(sketchPattern?.preview)
    }

    func cancelSketchPattern() {
        guard sketchPattern != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchPattern = nil
        error = nil
    }

    func makeSketchPatternIndependent(_ id: CADID) {
        editSketchWithFormulas { draft, formulas in
            let active = Set(draft.entities.map(\.id))
            if let link = draft.rectangularPatterns.first(where: { $0.id == id }), link.outputIDs.isSubset(of: active) {
                draft.makeRectangularPatternIndependent(id)
            } else if let link = draft.circularPatterns.first(where: { $0.id == id }), link.outputIDs.isSubset(of: active) {
                draft.makeCircularPatternIndependent(id)
            } else { return }
            for field in SketchPatternDimension.allCases { formulas[.pattern(id, field)] = nil }
        }
    }

    func removeSketchPattern(_ id: CADID) {
        editSketchWithFormulas { draft, formulas in
            let rectangular = draft.rectangularPatterns.filter { $0.id != id }
            let circular = draft.circularPatterns.filter { $0.id != id }
            guard rectangular.count != draft.rectangularPatterns.count || circular.count != draft.circularPatterns.count else { return }
            draft = try draft.settingSketchPatterns(rectangular: rectangular, circular: circular, validatingPlacement: false)
            for field in SketchPatternDimension.allCases { formulas[.pattern(id, field)] = nil }
        }
    }

    var sketchFilletOptions: [SketchEntity] {
        guard let sketch else { return [] }
        let linked = sketch.linkedEntities
        return sketch.draft.entities.filter { !$0.construction && $0.curve.kind == .line && !linked.contains($0.id) }
    }

    var canBeginSketchFillet: Bool { canBeginSketchPreviewCommand && sketchFilletOptions.count >= 2 }
    var canBeginSketchChamfer: Bool { canBeginSketchFillet }

    func beginSketchFillet() { beginSketchCorner(.fillet) }

    func beginSketchChamfer() { beginSketchCorner(.chamfer) }

    private func beginSketchCorner(_ kind: SketchFilletDraft.Kind) {
        guard canBeginSketchFillet else { return }
        let selected = sketchTools.selection.compactMap(\.entityId)
        let options = sketchFilletOptions.map(\.id)
        let lines: [CADID]
        if kind == .chamfer {
            var unselected = Set(options)
            lines = selected.filter { unselected.remove($0) != nil }
        } else {
            let selection = Set(selected)
            lines = options.filter(selection.contains)
        }
        sketchTools.choose(.select)
        sketchFillet = SketchFilletDraft(kind: kind, first: lines.count <= 2 ? lines.first : nil,
                                        second: lines.count == 2 ? lines.last : nil,
                                        defaultDistance: Dimensions.format(2, unit: unit))
        error = nil
    }

    func setSketchFilletLine(_ line: CADID?, first: Bool) {
        guard let fillet = sketchFillet,
              line.map({ id in sketchFilletOptions.contains { $0.id == id } }) ?? true,
              line != (first ? fillet.first : fillet.second) else { return }
        if let line, line == (first ? fillet.second : fillet.first) { return }
        changeSketchFillet {
            if first { $0.first = line } else { $0.second = line }
        }
    }

    func pickSketchFilletLine(_ line: CADID) {
        guard let fillet = sketchFillet else { return }
        if fillet.first == line { setSketchFilletLine(nil, first: true) }
        else if fillet.second == line { setSketchFilletLine(nil, first: false) }
        else { setSketchFilletLine(line, first: fillet.first == nil) }
    }

    func setSketchFilletRadius(_ radius: String) {
        guard let fillet = sketchFillet, fillet.kind == .fillet, fillet.radius != radius else { return }
        changeSketchFillet { $0.radius = radius }
    }

    func setSketchChamferSetbacks(_ value: String, first: Bool) {
        guard let chamfer = sketchFillet, chamfer.kind == .chamfer,
              value != (first ? chamfer.firstSetback : chamfer.secondSetback) else { return }
        changeSketchFillet {
            if first { $0.firstSetback = value } else { $0.secondSetback = value }
        }
    }

    func setSketchChamferUsesTwoSetbacks(_ enabled: Bool) {
        guard let chamfer = sketchFillet, chamfer.kind == .chamfer, chamfer.usesTwoSetbacks != enabled else { return }
        changeSketchFillet {
            $0.usesTwoSetbacks = enabled
            if enabled { $0.secondSetback = chamfer.secondSetback }
        }
    }

    private func changeSketchFillet(_ change: (inout SketchFilletDraft) -> Void) {
        guard !isWorking, var fillet = sketchFillet else { return }
        change(&fillet)
        fillet.reviewIsCurrent = false
        if fillet.kind == .fillet { fillet.review = nil }
        sketchFillet = fillet
        error = nil
    }

    func previewSketchFillet() {
        guard !isWorking, var fillet = sketchFillet, let first = fillet.first, let second = fillet.second,
              let source = sketch else { return }
        fillet.reviewIsCurrent = false
        if fillet.kind == .fillet { fillet.review = nil }
        sketchFillet = fillet
        run(previewing: true) { document in
            let unit = document.unit
            let parameters = document.parameterValues
            let change: (draft: SketchDraft, created: CADID, removed: [Curve], released: [SketchConstraint],
                         formulas: [(CADID, ParameterFormula?)])
            switch fillet.kind {
            case .fillet:
                let radius = try SketchDimensionInput(fillet.radius, kind: .length, unit: unit, parameters: parameters)
                let corner = try source.draft.filletCorner(between: first, and: second, radius: radius.value)
                change = (corner.draft, corner.arcID, corner.removed, corner.releasedConstraints,
                          [(corner.radiusConstraintID, radius.formula)])
            case .chamfer:
                let setback = try SketchDimensionInput(fillet.firstSetback, kind: .length, unit: unit, parameters: parameters)
                let other = fillet.usesTwoSetbacks
                    ? try SketchDimensionInput(fillet.secondSetback, kind: .length, unit: unit, parameters: parameters) : nil
                let corner = try source.draft.chamferCorner(between: first, and: second,
                                                           firstSetback: setback.value, secondSetback: other?.value)
                var formulas = [(corner.firstSetbackConstraintID, setback.formula)]
                if let id = corner.secondSetbackConstraintID { formulas.append((id, other?.formula)) }
                change = (corner.draft, corner.bevelID, corner.removed, corner.releasedConstraints, formulas)
            }
            var proposed = source
            proposed.draft = change.draft
            let survivingDimensions = Set(change.draft.constraints.map(\.id) + change.draft.outlineOffsets.map(\.id)
                                          + change.draft.rectangularPatterns.map(\.id) + change.draft.circularPatterns.map(\.id))
            proposed.dimensionFormulas = source.dimensionFormulas.filter { survivingDimensions.contains($0.key.constraint) }
            for (id, formula) in change.formulas { proposed.dimensionFormulas[.scalar(id)] = formula }
            let revision = document.part.package.manifest.revision
            let candidate = try await document.prepareCandidate(for: document.sketchFeature(proposed))
            let preview = try document.validatedSketchGeometry(proposed, source: fillet.lines, created: [change.created],
                action: fillet.kind.rawValue, candidate: candidate, revision: revision,
                allowingDownstreamProblems: fillet.kind == .chamfer)
            guard var corner = document.sketchFillet, corner.id == fillet.id else { return }
            corner.review = .init(preview: preview, removed: change.removed, releasedConstraints: change.released,
                                  downstreamProblems: candidate.downstreamProblems)
            corner.reviewIsCurrent = true
            document.sketchFillet = corner
        }
    }

    var canApplySketchFillet: Bool {
        sketchFillet?.previewMatchesInputs == true && canApplySketchGeometry(sketchFillet?.review?.preview)
    }

    func applySketchFillet() {
        guard canApplySketchFillet else { return }
        applySketchGeometry(sketchFillet?.review?.preview)
    }

    func cancelSketchFillet() {
        guard sketchFillet != nil else { return }
        if isWorking && isPreviewing { cancelLoad() }
        sketchFillet = nil
        error = nil
    }

    private func checkSketchGeometry(_ session: SketchSession, source: Set<CADID>, created: Set<CADID>,
                                     action: String, allowingDownstreamProblems: Bool = false) async throws -> SketchGeometryPreview {
        let revision = part.package.manifest.revision
        let candidate = try await prepareCandidate(for: sketchFeature(session))
        return try validatedSketchGeometry(session, source: source, created: created, action: action,
                                           candidate: candidate, revision: revision,
                                           allowingDownstreamProblems: allowingDownstreamProblems)
    }

    private func validatedSketchGeometry(_ session: SketchSession, source: Set<CADID>, created: Set<CADID>,
                                         action: String, candidate: PartHistory.Candidate, revision: UInt64,
                                         allowingDownstreamProblems: Bool = false) throws -> SketchGeometryPreview {
        if !allowingDownstreamProblems, let problem = candidate.downstreamProblems.first {
            let message = problem.state.message ?? "Review its inputs before applying the \(action)."
            throw SketchError.invalid("The \(action) affects \(problem.name). \(message)")
        }
        guard let solved = candidate.result.sketches[session.id]?.solution, solved.status.accepted else {
            throw SketchError.invalid("The sketch could not be solved with this \(action).")
        }
        var proposed = session
        proposed.draft = solved.sketch
        proposed.status = solved.status
        proposed.degreesOfFreedom = solved.degreesOfFreedom
        return SketchGeometryPreview(session: proposed, source: source, created: created, documentRevision: revision)
    }

    private func canApplySketchGeometry(_ preview: SketchGeometryPreview?) -> Bool {
        guard !isWorking, !fileFinalizing, let preview else { return false }
        return preview.session.id == sketch?.id && preview.documentRevision == part.package.manifest.revision
    }

    private func applySketchGeometry(_ preview: SketchGeometryPreview?) {
        guard canApplySketchGeometry(preview), let preview, let sketch else { return }
        sketchHistory.record(sketch, gesture: nil)
        self.sketch = preview.session
        sketchEditFeedback = SketchEditFeedback()
        profileIssues = []
        sketchTools.clearSelection()
        let selection = preview.selectionAfterApply ?? preview.created
        sketchTools.selection = preview.session.draft.entities.filter { selection.contains($0.id) }
            .map { SketchRef($0.id, .entity) }
        cancelSketchMirror()
        cancelSketchOutline()
        cancelSketchFillet()
        cancelSketchPaste()
        cancelSketchMove()
        cancelSketchPattern()
    }

    func editSketch(_ change: @escaping (inout SketchDraft) throws -> Void) {
        editSketchWithFormulas { draft, _ in try change(&draft) }
    }

    func editSketchWithFormulas(selectAddedProfile: Bool = false,
                                _ change: @escaping (inout SketchDraft, inout [SketchDimensionField: ParameterFormula]) throws -> Void) {
        enqueueSketchEdit(SketchEdit(selectAddedProfile: selectAddedProfile) { draft, formulas in
            try change(&draft, &formulas)
            return []
        })
    }

    func setSketchPlaneOffset(_ offset: SketchDimensionInput, gesture: UUID? = nil) {
        enqueueSketchEdit(SketchEdit(key: .planeOffset, gesture: gesture, planeOffset: offset))
    }

    private func placeSketch(at offset: SketchDimensionInput, gesture: UUID? = nil) throws {
        guard var session = sketch, session.planeOffset != offset else { return }
        _ = try session.frame.placed(atSketchOffset: offset.value)
        sketchHistory.record(session, gesture: gesture)
        session.planeOffset = offset
        sketch = session
        if inspectingSolidDuringSketch { viewportGeneration = UUID() }
    }

    func trimSketch(_ trim: SketchTrim, releasingConstraints: Bool) {
        enqueueSketchEdit(SketchEdit { draft, _ in try draft.applyTrim(trim, releasingConstraints: releasingConstraints) })
    }

    func previewSketchExtension(at reference: SketchRef) throws -> SketchExtend {
        guard let sketch, canChooseSketchTool, !isSolvingSketchDraft, let id = reference.entityId else {
            throw SketchError.invalid("Choose an endpoint in the current sketch.")
        }
        guard !sketch.projectedEntities.contains(id) else {
            throw SketchError.invalid("Make the projected edge independent before extending it.")
        }
        guard !sketch.linkedEntities.contains(id) else {
            throw SketchError.invalid("Make the linked curve independent before extending it.")
        }
        return try sketch.draft.previewExtend(id, endpoint: reference.role)
    }

    func stageSketchExtension(at reference: SketchRef) throws {
        sketchTools.pendingExtend = try previewSketchExtension(at: reference)
        error = nil
    }

    func extendSketch(_ preview: SketchExtend, releasingConstraints: Bool) {
        sketchTools.pendingExtend = nil
        enqueueSketchEdit(SketchEdit { draft, _ in try draft.applyExtend(preview, releasingConstraints: releasingConstraints) })
    }

    func addSketchConstraint(_ choice: SketchDraft.ConstraintChoice, amount: Double?, id: CADID,
                             formula: ParameterFormula? = nil) {
        editSketchWithFormulas { draft, formulas in
            guard let current = draft.constraintChoices(for: choice.references).first(where: { $0.kind == choice.kind }) else {
                throw SketchError.invalid("Choose a constraint that fits the current geometry and is not already applied.")
            }
            let value = current.kind.hasScalar ? amount.map(SketchConstraint.Value.scalar) : current.currentValue
            draft.constraints.append(SketchConstraint(current.kind, current.references, value, id: id))
            formulas[.scalar(id)] = formula
        }
    }

    func dragSketchPoint(_ point: SketchRef, to position: Point2, cursorTolerance: Double? = nil, gesture: UUID? = nil) {
        if let id = point.entityId, sketch?.linkedEntities.contains(id) == true { return }
        enqueueSketchEdit(SketchEdit(key: .point(point), gesture: gesture,
                                     drag: .init(point, to: position, cursorTolerance: cursorTolerance)))
    }

    func replaceSketchConstraint(_ id: CADID, with replacement: SketchConstraint?, scrubbing: Bool, gesture: UUID? = nil) {
        let field = SketchDimensionField.scalar(id)
        let editedFields: Set<SketchDimensionField> = switch replacement?.value {
        case .scalar: [field]
        case .point: [.coordinate(id, 0), .coordinate(id, 1)]
        case nil: []
        }
        enqueueSketchEdit(SketchEdit(key: scrubbing ? .dimension(field) : nil, gesture: gesture,
                                     dimensionFields: editedFields) { draft, formulas in
            guard let index = draft.constraints.firstIndex(where: { $0.id == id }) else { return [] }
            if let replacement {
                if scrubbing && editedFields.contains(where: { formulas[$0] != nil }) { return [] }
                for field in editedFields { formulas[field] = nil }
                draft.constraints[index] = replacement
            }
            else { draft.constraints.remove(at: index) }
            return []
        })
    }

    func scrubSketchCoordinate(_ id: CADID, axis: Int, to value: Double, gesture: UUID? = nil) {
        guard (0..<2).contains(axis) else { return }
        let field = SketchDimensionField.coordinate(id, axis)
        enqueueSketchEdit(SketchEdit(key: .dimension(field), gesture: gesture, dimensionFields: [field]) { draft, formulas in
            guard formulas[field] == nil, let index = draft.constraints.firstIndex(where: { $0.id == id }),
                  case .point(var point) = draft.constraints[index].value else { return [] }
            point[axis] = value
            draft.constraints[index].value = .point(point)
            return []
        })
    }

    private func enqueueSketchEdit(_ edit: SketchEdit) {
        guard sketch != nil, !isWorking, !hasSketchPreviewCommand else { return }
        if let gesture = edit.gesture, canceledSketchGestures.contains(gesture) { return }
        if let key = edit.key, let previous = pendingSketchEdits.last, previous.key == key, previous.gesture == edit.gesture {
            pendingSketchEdits[pendingSketchEdits.count - 1] = edit
        } else {
            pendingSketchEdits.append(edit)
        }
        guard solveDraft == nil else { return }
        let revision = sketchRevision
        solveDraft = Task { [weak self] in
            while let self, !Task.isCancelled, self.sketchRevision == revision,
                  !self.pendingSketchEdits.isEmpty {
                let next = self.pendingSketchEdits.removeFirst()
                self.solvingSketchGesture = next.gesture
                await self.solveSketchEdit(next, revision: revision)
            }
            if let self, self.sketchRevision == revision {
                self.solvingSketchGesture = nil
                self.solveDraft = nil
            }
        }
    }

    @discardableResult
    private func solveSketchEdit(_ edit: SketchEdit, revision: Int) async -> Bool {
        guard sketchRevision == revision, !Task.isCancelled, var session = sketch else { return false }
        if let offset = edit.planeOffset {
            do {
                try placeSketch(at: offset, gesture: edit.gesture)
                return true
            } catch {
                report(error)
                return false
            }
        }
        let old = session.draft
        var proposed = old
        var formulas = session.dimensionFormulas
        let suggestedJoints: [SketchConstraint]
        do { suggestedJoints = try edit.change(&proposed, &formulas) }
        catch {
            report(error)
            return false
        }
        let remainingEntities = Set(proposed.entities.map(\.id))
        let projections = session.projectedEdges.filter { input in
            guard case .projectedEdge(_, _, let entity) = input else { return false }
            return entity != edit.unlinkProjection && remainingEntities.contains(entity)
        }
        let linked = session.projectedEntities.intersection(remainingEntities).subtracting([edit.unlinkProjection].compactMap { $0 })
        if !linked.isEmpty {
            func anchors(in draft: SketchDraft) -> [SketchConstraint] {
                draft.constraints.filter { $0.anchorsProjectedCurve(in: linked) }
            }
            let proposedLinks = proposed.entities.filter { linked.contains($0.id) }
            let originalLinks = old.entities.filter { linked.contains($0.id) }
            guard proposedLinks.elementsEqual(originalLinks, by: { $0.id == $1.id && $0.curve == $1.curve }),
                  anchors(in: proposed) == anchors(in: old) else {
                error = "Replace the projected edge or make it independent before editing its geometry."
                return false
            }
        }

        let input = proposed
        let drag = edit.drag
        let solver = sketchSolver
        let worker = Task.detached(priority: .userInitiated) {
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
                if !formulas.isEmpty {
                    let fields = Set(solution.sketch.constraints.flatMap { SketchDimensionField.fields(of: $0) }
                                     + solution.sketch.outlineOffsets.map { .outlineOffset($0.id) }
                                     + sketchPatternDimensions(in: solution.sketch))
                    formulas = formulas.filter { fields.contains($0.key) }
                }
                if solution.sketch != old || formulas != session.dimensionFormulas || projections != session.projectedEdges {
                    sketchHistory.record(session, gesture: edit.gesture)
                }
                session.draft = solution.sketch
                session.projectedEdges = projections
                session.dimensionFormulas = formulas
                session.status = solution.status
                session.degreesOfFreedom = solution.degreesOfFreedom
                sketch = session
                if edit.selectAddedProfile {
                    let previous = Set(old.entities.map(\.id))
                    let added = solution.sketch.entities.filter { !$0.construction && !previous.contains($0.id) }
                    sketchTools.replaceSelection(added.map { SketchRef($0.id, .entity) })
                }
                if old.entities.contains(where: { !remainingEntities.contains($0.id) }) {
                    let retained = sketchTools.selection.filter { $0.entityId.map(remainingEntities.contains) != false }
                    if retained != sketchTools.selection { sketchTools.selection = retained }
                    if sketchTools.highlightedReference?.entityId.map(remainingEntities.contains) == false {
                        sketchTools.highlightedReference = nil
                    }
                    let constraints = Set(solution.sketch.constraints.map(\.id))
                    if let id = sketchTools.focusedConstraint, !constraints.contains(id) { sketchTools.focusedConstraint = nil }
                    if let id = sketchTools.highlightedConstraint, !constraints.contains(id) { sketchTools.highlightedConstraint = nil }
                }
                if inspectingSolidDuringSketch && solution.sketch != old { viewportGeneration = UUID() }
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
        return SketchEdit(dimensionFields: fields) { draft, formulas in
            var remaining = edits
            for index in draft.constraints.indices {
                let constraint = draft.constraints[index]
                guard let edit = remaining.removeValue(forKey: constraint.id) else { continue }
                guard let value = edit.applying(to: constraint.value) else {
                    throw SketchError.invalid("A pending dimension no longer matches its constraint.")
                }
                draft.constraints[index].value = value
                for field in edit.fields(of: constraint.id) { formulas[field] = edit.formula(for: field) }
            }
            guard remaining.isEmpty else {
                throw SketchError.invalid("A pending dimension is no longer in this sketch.")
            }
            return []
        }
    }

    func finishSketch(applying edits: [CADID: SketchDimensionEdit] = [:], planeOffset: SketchDimensionInput? = nil) {
        guard let session = sketch, !isWorking, !hasSketchPreviewCommand else { return }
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
            if let planeOffset { try document.placeSketch(at: planeOffset) }
            guard let current = document.sketch, current.id == session.id else { return }
            let feature = document.sketchFeature(current)
            let candidate = try await document.prepareCandidate(for: feature)
            if document.featureInsertion != nil || !candidate.downstreamProblems.isEmpty { document.review(candidate) }
            else { try document.accept(candidate, selection: feature.id) }
        }
    }

    private func sketchFeature(_ session: SketchSession) -> Feature {
        var expressions = session.draft.constraints.flatMap { constraint in
            SketchDimensionField.fields(of: constraint).compactMap { field in
                session.dimensionFormulas[field].map { FeatureExpression(field: .sketchDimension(field), formula: $0) }
            }
        }
        expressions += session.draft.outlineOffsets.compactMap { link in
            let field = SketchDimensionField.outlineOffset(link.id)
            return session.dimensionFormulas[field].map { FeatureExpression(field: .sketchDimension(field), formula: $0) }
        }
        expressions += sketchPatternDimensions(in: session.draft).compactMap { field in
            session.dimensionFormulas[field].map { FeatureExpression(field: .sketchDimension(field), formula: $0) }
        }
        if let formula = session.planeOffset.formula { expressions.append(.init(field: .planeOffset, formula: formula)) }
        if let formula = session.planeAngle?.formula { expressions.append(.init(field: .planeAngle, formula: formula)) }
        if let formula = session.pathAngle?.formula { expressions.append(.init(field: .pathAngle, formula: formula)) }
        if let formula = session.pathDistance?.formula { expressions.append(.init(field: .pathDistance, formula: formula)) }
        let parameters = SketchParameters(frame: session.frame, draft: session.draft, planeOffset: session.planeOffset.value,
                                          planeAngle: session.planeAngle?.value, pathAngle: session.pathAngle?.value,
                                          pathDistance: session.pathDistance?.value)
        return Feature(.sketch(parameters), inputs: session.supports + session.projectedEdges,
                       name: session.name, id: session.id, enabled: session.enabled, expressions: expressions)
    }

    private func sketchPatternDimensions(in draft: SketchDraft) -> [SketchDimensionField] {
        let rectangular = draft.rectangularPatterns.flatMap { link in
            SketchPatternDimension.rectangularFields.map { SketchDimensionField.pattern(link.id, $0) }
        }
        let circular = draft.circularPatterns.flatMap { link in
            SketchPatternDimension.circularFields.map { SketchDimensionField.pattern(link.id, $0) }
        }
        return rectangular + circular
    }

    func canBegin(_ kind: ModelCommand.Kind) -> Bool {
        guard canStartFeature else { return false }
        switch kind {
        case .extrude, .revolve: return !authoringPart.sketches.isEmpty
        case .loft: return authoringPart.sketches.count >= Feature.loftSectionCount.lowerBound
        case .sweep: return authoringPart.sketches.count >= 2
        case .cut: return !authoringPart.sketches.isEmpty && !authoringPart.bodies.isEmpty
        case .hole: return planarSupport != nil
        case .shell: return authoringPart.bodies.contains { canShell($0.version) }
        case .boolean: return authoringPart.bodies.count >= 2
        case .chamfer, .fillet, .transform, .bodyPattern, .bodyMirror, .bodySplit, .draft: return !authoringPart.bodies.isEmpty
        }
    }

    func axes(in profile: CADID?) -> [SketchEntity] {
        guard let profile else { return [] }
        return authoringPart.sketches[profile]?.solution.sketch.entities.filter {
            if case .line = $0.curve { return $0.construction }
            return false
        } ?? []
    }

    struct RevolveAxisEdgeOption: Identifiable {
        let id: ModelCommand.EdgeSlot
        let ordinal: UInt32
    }

    func revolveAxisEdgeOptions(for command: ModelCommand) -> [RevolveAxisEdgeOption] {
        guard let profile = command.profile, let frame = authoringPart.sketches[profile]?.frame else { return [] }
        return commandBodies(for: command).flatMap { body in
            let mesh = body.scene.mesh
            return mesh.edges.compactMap { edge -> RevolveAxisEdgeOption? in
                guard let key = mesh.edgeReferences[edge.key], key.isProvenanceKey,
                      revolveAxisLine(on: mesh, edge: edge, in: frame) != nil else { return nil }
                return RevolveAxisEdgeOption(id: .init(body: body.version, key: key), ordinal: edge.key)
            }
        }
    }

    func revolveAxisEdgeLabel(_ slot: ModelCommand.EdgeSlot) -> String {
        let name = bodyDisplayNames.label(for: slot.body.bodyId, includingVisibility: true)
        if let mesh = authoringPart.versions[slot.body]?.scene.mesh,
           let ordinal = mesh.edgeReferences.first(where: { $0.value == mesh.preferredEdgeReference(slot.key) })?.key {
            return "\(name) · Edge \(ordinal)"
        }
        return "\(name) · Unavailable edge"
    }

    private func revolveAxisLine(on mesh: DisplayMesh, edge: DisplayMesh.Edge,
                                 in frame: SketchFrame) -> (start: Point2, end: Point2)? {
        guard edge.isStraight, let first = mesh.edgePoints[edge.points].first,
              let last = mesh.edgePoints[edge.points].last else { return nil }
        return try? RevolveParameters.referenceAxis(start: mesh.worldPoint(first), end: mesh.worldPoint(last), in: frame)
    }

    private func revolveAxisGuide(for command: ModelCommand, sketch: EvaluatedSketch) -> SketchEntity? {
        let line: (start: Point2, end: Point2)
        switch command.revolveAxisSource {
        case .constructionLine:
            return axes(in: command.profile).first { $0.id == command.axis }
        case .sketchX, .sketchY:
            let xAxis = command.revolveAxisSource == .sketchX
            let values = commandProfileCurves(from: sketch.solution.sketch, command: command)
                .flatMap { $0.curve.points.map { xAxis ? $0.x : $0.y } }
            let low = min(0, values.min() ?? 0), high = max(0, values.max() ?? 0)
            let margin = max(2, (high - low) * 0.15)
            line = xAxis ? (Point2(low - margin, 0), Point2(high + margin, 0))
                : (Point2(0, low - margin), Point2(0, high + margin))
        case .referenceEdge:
            guard let slot = command.revolveAxisEdge, let mesh = authoringPart.versions[slot.body]?.scene.mesh,
                  let edge = mesh.edges.first(where: { mesh.edgeReferences[$0.key] == mesh.preferredEdgeReference(slot.key) }),
                  let resolved = revolveAxisLine(on: mesh, edge: edge, in: sketch.frame) else { return nil }
            line = resolved
        }
        return SketchEntity(.line(line.start, line.end), construction: true, id: command.id)
    }

    var viewportRevolveAxis: CADID? {
        guard let command, command.kind == .revolve else { return nil }
        return command.revolveAxisSource == .constructionLine ? command.axis : command.id
    }

    var revolveAxisPickKeys: Set<String>? {
        guard isPickingRevolveAxisEdge, let command else { return nil }
        let visible = Set(authoringPart.visibleBodies.map(\.version))
        return Set(revolveAxisEdgeOptions(for: command).filter { visible.contains($0.id.body) }.map(\.id.key))
    }

    var canPickRevolveAxisEdge: Bool {
        guard let command, command.kind == .revolve, command.revolveAxisSource == .referenceEdge,
              confirmation == nil, !isWorking || isPreviewing else { return false }
        let visible = Set(authoringPart.visibleBodies.map(\.version))
        return revolveAxisEdgeOptions(for: command).contains { visible.contains($0.id.body) }
    }

    func setRevolveAxisSource(_ source: ModelCommand.RevolveAxisSource) {
        guard command?.kind == .revolve, command?.revolveAxisSource != source,
              confirmation == nil, !isWorking || isPreviewing else { return }
        if isPickingRevolveAxisEdge, stopModelPlacement() { automaticPreview = true }
        changeCommand { $0.revolveAxisSource = source }
    }

    func toggleRevolveAxisEdgePicking() {
        if isPickingRevolveAxisEdge {
            if stopModelPlacement() { previewCommand() }
        } else if canPickRevolveAxisEdge {
            let resume = preview != nil || isPreviewing
            showCommandInputs()
            bodyPickRole = nil
            isPickingRevolveAxisEdge = true
            resumesPreviewAfterPlacement = resume
        }
    }

    func setRevolveAxisEdge(_ version: BodyVersion, key: String) {
        guard let command, command.kind == .revolve, confirmation == nil, !isWorking || isPreviewing else { return }
        let slot = ModelCommand.EdgeSlot(body: version, key: key)
        guard revolveAxisEdgeOptions(for: command).contains(where: { $0.id == slot }) else {
            let issue = ModelInputError("Choose a straight edge in the profile's sketch plane.", fields: .axis)
            inputIssue = issue
            error = issue.message
            return
        }
        let resume = isPickingRevolveAxisEdge && stopModelPlacement()
        error = nil
        inputIssue = nil
        changeCommand {
            $0.revolveAxisSource = .referenceEdge
            $0.revolveAxisEdge = slot
        }
        if resume { previewCommand() }
    }

    func clearRevolveAxisEdge() {
        guard command?.kind == .revolve else { return }
        changeCommand { $0.revolveAxisEdge = nil }
    }

    func canBeginAlignment(_ mode: ModelCommand.TransformMode) -> Bool {
        canBegin(.transform) && authoringPart.bodies.filter { supportsAlignment(mode, on: $0.scene.mesh) }.count >= 2
    }

    func beginAlignment(_ mode: ModelCommand.TransformMode) {
        guard canBeginAlignment(mode) else { return }
        beginCommand(.transform)
        setTransformMode(mode)
    }

    func beginThinExtrude() {
        guard canBegin(.extrude) else { return }
        beginCommand(.extrude)
        setUsesThinWall(true)
    }

    func beginCommand(_ kind: ModelCommand.Kind) {
        guard canBegin(kind) else { return }
        finishMeasurement()
        if kind == .hole {
            beginHole()
            return
        }
        let profiles = authoringPart.package.manifest.features.filter { authoringPart.sketches[$0.id] != nil }
        if kind == .sweep {
            let focused = focusedBodies
            let target = focused.count > 1 ? nil : focused.first?.version ?? authoringPart.visibleBodies.first?.version
            var draft = ModelCommand(kind: .sweep, target: target, amount: Dimensions.format(1, unit: unit))
                .usingParameters(parameterValues)
            draft.profile = profiles.last { $0.id == selectedFeature && sweepSectionCenter(for: $0.id) != nil }?.id
                ?? profiles.last { sweepSectionCenter(for: $0.id) != nil }?.id
            let paths = profiles.filter { $0.id != draft.profile && !sweepPathSegments(in: $0.id).isEmpty }
            if case .pathNormal(let path, let segment, _)? = profiles.first(where: { $0.id == draft.profile })?.inputs.first,
               paths.contains(where: { $0.id == path }) {
                draft.sweep.pathSketch = path
                updateSweepRoute(&draft, startingAt: segment)
            } else {
                draft.sweep.pathSketch = paths.first { $0.id == selectedFeature }?.id
                    ?? (paths.count == 1 ? paths.first?.id : nil)
                updateSweepRoute(&draft, startingAt: suggestedSweepStart(for: draft))
            }
            command = draft
            error = nil
            viewportGeneration = UUID()
            return
        }
        if kind == .loft {
            var draft = ModelCommand(kind: .loft, amount: "").usingParameters(parameterValues)
            draft.loftProfiles = profiles.suffix(2).map { Optional($0.id) }
            if let selectedFeature, profiles.contains(where: { $0.id == selectedFeature }),
               !draft.loftProfiles.contains(selectedFeature), let last = profiles.last {
                draft.loftProfiles = [selectedFeature, last.id]
            }
            command = draft
            error = nil
            viewportGeneration = UUID()
            return
        }
        let profile = profiles.first { $0.id == selectedFeature }
            ?? profiles.last { kind != .revolve || !axes(in: $0.id).isEmpty }
            ?? profiles.last
        let support: BodyVersion?
        if profile?.inputs.count == 1, case .face(let version, _) = profile?.inputs.first, kind.usesProfile {
            support = authoringPart.active[version.bodyId]
        } else {
            support = nil
        }
        let focused = focusedBodies
        let suggested = focused.first?.version ?? support ?? authoringPart.visibleBodies.first {
            kind != .shell || canShell($0.version)
        }?.version
        let target = focused.count > 1 || (kind == .shell && !canShell(suggested)) ? nil : suggested
        let otherVisible = kind == .boolean ? authoringPart.visibleBodies.filter { $0.id != target?.bodyId } : []
        let tools = otherVisible.count == 1 ? otherVisible.map(\.version) : []
        let splitOffset = kind == .bodySplit ? centeredSplitOffset(target, on: .yz) : nil
        let amount = if kind == .revolve { "360" }
            else if kind == .draft { "1.5" }
            else if kind.usesSolidPlane { Dimensions.format(splitOffset ?? 0, unit: unit) }
            else { Dimensions.format(kind.usesEdges || kind == .shell ? 1 : 8, unit: unit) }
        command = ModelCommand(kind: kind, profile: profile?.id, target: target, amount: amount, storedAmount: splitOffset,
                               axis: axes(in: profile?.id).first?.id, booleanTools: tools).usingParameters(parameterValues)
        command?.loadPattern(nil, unit: unit)
        if kind == .bodyMirror, let face = planarSupport {
            command?.solidPlane = .face(face.version, face.key)
        }
        if kind == .shell {
            let selectedOpening = planarSupport.flatMap { face -> String? in
                guard face.version == target, let body = authoringPart.versions[face.version] else { return nil }
                if legacyShellOpeningChoices(for: face.version).isEmpty {
                    return modelPlaneFaceKey(face.key, on: body)
                }
                return shellOpeningKey(face.key, on: face.version)
            }
            command?.shellOpening = selectedOpening ?? defaultShellOpening(for: target)
        }
        if kind == .bodyPattern {
            command?.patternKind = .rectangular
            if let target, let bounds = authoringPart.versions[target]?.scene.properties {
                let width = bounds.maximum.x - bounds.minimum.x
                let step = min(100_000, width + max(width * 0.15, 1))
                command?.columnSpacing = Dimensions.format(step, unit: unit)
            }
        }
        if let target {
            if kind == .cut && support == target { command?.direction = .reverse }
            if kind.usesEdges {
                command?.edges = picks.filter { $0.version == target && $0.kind == .edge && !$0.key.isEmpty }.map(\.key)
            }
        }
        error = nil
        viewportGeneration = UUID()
        if kind == .draft, let face = planarSupport, face.version == target {
            setDraftNeutral(face.key)
        }
    }

    private var planarSupport: Pick? {
        guard picks.count == 1, let pick = picks.first, pick.kind == .face, authoringPart.active[pick.version.bodyId] == pick.version,
              let mesh = authoringPart.versions[pick.version]?.scene.mesh,
              mesh.planarFaceKeys.contains(where: { mesh.faceReferences[$0] == pick.key }) else { return nil }
        return pick
    }

    private func modelPlaneFaceKey(_ reference: String, on body: EvaluatedBody) -> String? {
        guard !reference.isEmpty else { return nil }
        let mesh = body.scene.mesh
        let key = mesh.preferredFaceReference(reference)
        return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] == key } ? key : nil
    }

    private func canShell(_ version: BodyVersion?) -> Bool {
        guard let version, let mesh = authoringPart.versions[version]?.scene.mesh else { return false }
        return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil }
    }

    private func defaultShellOpening(for version: BodyVersion?) -> String? {
        guard let version else { return nil }
        let legacy = authoringPart.shellOpenings(for: version)
        return legacy.end ?? legacy.start ?? shellOpeningChoices(for: version).first?.key
    }

    private func legacyShellOpeningChoices(for version: BodyVersion) -> [ShellOpeningChoice] {
        guard let depth = authoringPart.shellExtrusionDepth(for: version) else { return [] }
        let openings = authoringPart.shellOpenings(for: version)
        return [(openings.start, "Start Cap"), (openings.end, "End Cap")].compactMap { reference, label in
            guard let reference, let normal = authoringPart.shellOpeningNormal(reference, for: version) else { return nil }
            return ShellOpeningChoice(key: reference, label: label, area: nil, normal: normal, depth: depth)
        }
    }

    func shellOpeningChoices(for version: BodyVersion) -> [ShellOpeningChoice] {
        if let meshID = authoringPart.versions[version]?.scene.mesh.id,
           let choices = resolvedShellOpenings[meshID] { return choices }
        return legacyShellOpeningChoices(for: version)
    }

    private func resolveShellOpenings() {
        shellOpeningTask?.cancel()
        shellOpeningTask = nil
        isCheckingShellOpenings = false
        shellOpeningIssue = nil
        guard let command, command.kind == .shell else {
            resolvedShellOpenings.removeAll()
            return
        }
        guard let version = command.target,
              let body = authoringPart.versions[version], legacyShellOpeningChoices(for: version).isEmpty else { return }
        if let cached = resolvedShellOpenings[body.scene.mesh.id] {
            settleShellOpenings(cached)
            return
        }
        isCheckingShellOpenings = true
        shellOpeningTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let openings = try await geometry.shellFaceOpenings(of: body.scene.solid)
                try Task.checkCancellation()
                let mesh = body.scene.mesh
                let choices = openings.sorted {
                    $0.area == $1.area ? $0.ordinal < $1.ordinal : $0.area > $1.area
                }.compactMap { opening -> ShellOpeningChoice? in
                    guard let key = mesh.faceReferences[opening.ordinal] else { return nil }
                    return ShellOpeningChoice(key: key, label: "Face \(opening.ordinal)",
                                              area: opening.area, normal: opening.normal, depth: opening.depth)
                }
                resolvedShellOpenings[mesh.id] = choices
                settleShellOpenings(choices)
            } catch {
                guard !Task.isCancelled else { return }
                isCheckingShellOpenings = false
                shellOpeningIssue = error.localizedDescription
            }
            shellOpeningTask = nil
            viewportGeneration = UUID()
        }
    }

    private func settleShellOpenings(_ choices: [ShellOpeningChoice]) {
        isCheckingShellOpenings = false
        if let first = choices.first {
            if command?.shellOpening == nil {
                changeCommand { $0.shellOpening = first.key }
            }
        } else {
            shellOpeningIssue = "Choose a supported prism or a tapered rectangle, rounded rectangle, or circle with intact end caps."
        }
    }

    private func shellOpeningKey(_ reference: String, on version: BodyVersion) -> String? {
        guard let mesh = authoringPart.versions[version]?.scene.mesh else { return nil }
        let key = mesh.preferredFaceReference(reference)
        return shellOpeningChoices(for: version).contains { $0.key == key } ? key : nil
    }

    func shellOpeningLabel(_ reference: String, on version: BodyVersion) -> String {
        guard let body = authoringPart.versions[version], let key = modelPlaneFaceKey(reference, on: body) else {
            return "Unavailable opening"
        }
        if let label = shellOpeningChoices(for: version).first(where: { $0.key == key })?.label { return label }
        let mesh = body.scene.mesh
        return mesh.faceReferences.first(where: { $0.value == key }).map { "Face \($0.key)" } ?? "Unavailable opening"
    }

    private var shellOpeningView: (choice: ShellOpeningChoice, stock: SolidProperties, cavityDepth: Double?)? {
        guard let command, command.kind == .shell, confirmation == nil else { return nil }
        var version = command.target
        var reference = command.shellOpening
        let shown = preview?.result.package.manifest.features.first { $0.id == command.id }
        if case .face(let shownVersion, let shownReference)? = shown?.inputs.last {
            version = shownVersion
            reference = shownReference
        }
        guard let version, let reference, let body = authoringPart.versions[version],
              let key = shellOpeningKey(reference, on: version),
              let choice = shellOpeningChoices(for: version).first(where: { $0.key == key }) else { return nil }
        let cavityDepth: Double?
        if case .shell(let parameters)? = shown?.parameters {
            cavityDepth = choice.depth - (parameters.floorThickness ?? parameters.thickness)
        } else {
            cavityDepth = nil
        }
        return (choice, body.scene.properties, cavityDepth)
    }

    var shellDepths: (stock: Double, cavity: Double?)? {
        shellOpeningView.map { ($0.choice.depth, $0.cavityDepth) }
    }

    var canLookAtShellOpening: Bool { shellOpeningView != nil }

    func lookAtShellOpening(animated: Bool = true) {
        guard let opening = shellOpeningView else { return }
        camera.fit(minimum: opening.stock.minimum, maximum: opening.stock.maximum)
        orient(to: Camera.angles(facing: opening.choice.normal), animated: animated)
    }

    func modelPlaneLabel(_ support: FeatureInput) -> String {
        switch support {
        case .datum(let plane):
            return plane.rawValue + " datum"
        case .face(let version, let reference):
            let name = bodyDisplayNames.label(for: version.bodyId)
            guard let body = part.versions[version], let key = modelPlaneFaceKey(reference, on: body),
                  let number = body.scene.mesh.faceReferences.first(where: { $0.value == key })?.key else {
                return "Unavailable face · \(name)"
            }
            return "\(name) · Face \(number)"
        default:
            return "Unavailable plane"
        }
    }

    func sweepEndFaceBodies(for command: ModelCommand) -> [EvaluatedBody] {
        authoringPart.bodies(before: command.id).filter {
            let mesh = $0.scene.mesh
            return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil }
        }
    }

    func sweepEndFaceLabel(_ support: FeatureInput?, before feature: CADID) -> String {
        guard case .face(let version, let key)? = support else { return "Select a planar face" }
        guard let body = authoringPart.bodies(before: feature).first(where: { $0.version == version }),
              modelPlaneFaceKey(key, on: body) != nil else { return "Unavailable end face" }
        return modelPlaneLabel(.face(version, key))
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
            try command.placeHole(at: location, unit: document.unit)
            command.loadPattern(nil, unit: document.unit)
            document.command = command.usingParameters(document.parameterValues)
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
        if selectedRecord?.isAngledSketch == true {
            editAngledPlane()
            return
        }
        if selectedRecord?.isMidplaneSketch == true {
            replaceSketchMidplane()
            return
        }
        guard let feature = selectedRecord, !editing,
              let support = feature.inputs.first(where: { if case .face = $0 { true } else { false } }),
              case .face(let previous, _) = support else { return }
        finishMeasurement()
        if case .hole = feature.parameters {
            if part.blockedInput(for: feature.id)?.fields.contains(.endFace) == true {
                replaceSelectedHoleEndFace()
            } else {
                showFaceRepair(.feature(feature), before: feature.id, preferredBody: previous.bodyId)
            }
            return
        }
        if let draft = modelDraft(for: feature), draft.picksModelFace {
            command = draft
            if draft.kind == .transform && draft.alignsReferences {
                let issue = part.blockedInput(for: feature.id)
                inputIssue = issue
                let movingField = ModelCommand.AlignmentRole.moving.inputField(for: draft.transformMode)
                let moving = issue?.fields.contains(movingField) == true || issue?.fields.contains(.target) == true
                toggleAlignmentReferencePicking(moving ? .moving : .fixed)
            } else if canPickModelPlaneFace { toggleModelPlaneFacePicking() }
            return
        }
        showFaceRepair(.feature(feature), before: feature.id, preferredBody: previous.bodyId)
    }

    func replaceSelectedHoleEndFace() {
        guard let feature = selectedRecord, !editing,
              case .hole(let parameters) = feature.parameters, parameters.depth == .toFace,
              let draft = modelDraft(for: feature) else { return }
        finishMeasurement()
        command = draft
        inputIssue = part.blockedInput(for: feature.id)
        if canPickSweepEndFaceInViewport { toggleModelPlaneFacePicking() }
    }

    var canChangeHoleSupport: Bool {
        command?.hole != nil && !isPickingHoleOmissions && !isPickingModelPlaneFace
            && confirmation == nil && !fileFinalizing && (!isWorking || isPreviewing)
    }

    func changeHoleSupport() {
        guard canChangeHoleSupport, let command else { return }
        saveViewForEditing()
        let resumePreview = resumesPreviewAfterPlacement || ((preview != nil || isPreviewing) && error == nil && inputIssue == nil)
        let parked = FaceReferenceRepair.HoleEdit(command: command, camera: camera, patternPick: holePatternPick,
                                                  automaticPreview: automaticPreview,
                                                  resumePreview: resumePreview,
                                                  error: error, inputIssue: inputIssue)
        cancelHolePointPlacement()
        cancelLoad()
        self.command = nil
        settledPreview = nil
        automaticPreview = false
        holePatternPick = nil
        resumesPreviewAfterPlacement = false
        inputIssue = nil
        showFaceRepair(.hole(parked), before: command.id, preferredBody: command.target?.bodyId)
    }

    var canChangeHolePlacementOrigin: Bool {
        canChangeHoleSupport && command?.usesHoleSketchCenters == false
            && !hasActiveModelPlacement && !isPlacingHolePoint
    }

    func holeLayoutOptions(for command: ModelCommand) -> [Feature] {
        guard let hole = command.hole else { return [] }
        let part = authoringPart
        return part.package.manifest.features.prefix { $0.id != command.id }.filter { feature in
            guard let sketch = part.sketches[feature.id],
                  HoleParameters.canProjectSketchCenters(from: sketch.frame, onto: hole.layoutFrame) else { return false }
            return sketch.solution.sketch.entities.contains { HoleParameters.sketchCenter(in: $0.curve) != nil }
        }
    }

    func setUsesHoleSketchCenters(_ enabled: Bool) {
        guard let command, let hole = command.hole, hole.usesSketchCenters != enabled else { return }
        cancelHolePointPlacement()
        if stopModelPlacement() { automaticPreview = true }
        changeCommand { $0.hole?.usesSketchCenters = enabled }
    }

    func setHoleLayoutSketch(_ id: CADID?) {
        guard let command, let hole = command.hole, hole.usesSketchCenters, hole.layoutSketch != id,
              id.map({ selected in holeLayoutOptions(for: command).contains { $0.id == selected } }) ?? true else { return }
        let curves = id.flatMap { authoringPart.sketches[$0] }?.solution.sketch.entities ?? []
        let centers = curves.compactMap { HoleParameters.sketchCenter(in: $0.curve) == nil ? nil : $0.id }
        changeCommand { draft in
            draft.hole?.layoutSketch = id
            draft.hole?.sketchCenters = centers.count <= HoleParameters.sketchCenterCount.upperBound ? centers : []
        }
    }

    func setHoleSketchCenters(_ ids: [CADID]) {
        guard command?.usesHoleSketchCenters == true, ids.count <= HoleParameters.sketchCenterCount.upperBound else { return }
        changeCommand { $0.hole?.sketchCenters = ids }
    }

    func holeGuide(for command: ModelCommand) -> HolePlacementGuide? {
        let centers: [Point2]?
        if let hole = command.hole, hole.usesSketchCenters {
            guard let id = hole.layoutSketch, let sketch = authoringPart.sketches[id] else { return nil }
            centers = Self.projectedHoleCenters(hole.sketchCenters, from: sketch, onto: hole.layoutFrame)
        } else {
            centers = nil
        }
        return command.holePlacementGuide(unit: unit, sketchCenters: centers)
    }

    static func projectedHoleCenters(_ ids: [CADID], from sketch: EvaluatedSketch, onto face: SketchFrame) -> [Point2] {
        guard HoleParameters.canProjectSketchCenters(from: sketch.frame, onto: face) else { return [] }
        let entities = Dictionary(uniqueKeysWithValues: sketch.solution.sketch.entities.map { ($0.id, $0.curve) })
        return ids.compactMap { id in
            guard let curve = entities[id], let center = HoleParameters.sketchCenter(in: curve) else { return nil }
            let world = HoleParameters.projectSketchCenter(center, from: sketch.frame, onto: face)
            let offset = world - face.origin
            return Point2(simd_dot(offset, face.xDirection), simd_dot(offset, face.yDirection))
        }
    }

    func lookAtHoleLayout() {
        guard let command, let hole = command.hole, hole.usesSketchCenters else { return }
        let normal = authoringPart.holeOutwardNormals[command.id] ?? hole.frame.normal
        orient(to: Camera.angles(facing: normal), animated: true)
    }

    func setHolePlacementOrigin(_ origin: HoleParameters.PlacementOrigin) {
        guard canChangeHolePlacementOrigin, let previous = command, let hole = previous.hole,
              hole.placementOrigin != origin, case .face(let version, let key) = hole.support,
              let body = authoringPart.versions[version] else { return }
        let repreview = automaticPreview || preview != nil
        if isPreviewing { cancelLoad(keepingPreview: true) }
        run { document in
            let layout = try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid,
                                                                     preserving: hole.frame, origin: origin)
            var updated = previous
            try updated.setHolePlacementOrigin(origin, layoutFrame: layout, unit: document.unit)
            try Task.checkCancellation()
            guard document.command == previous else { return }
            document.command = updated
            document.previewMatchesInputs = false
            document.inputIssue = nil
            document.viewportGeneration = UUID()
            if repreview { document.requestPreview(updated) }
        }
    }

    func centerHoleOnFace() {
        guard canChangeHolePlacementOrigin, var updated = command,
              updated.hole?.placementOrigin == .faceCentroid else { return }
        do {
            try updated.centerHoleOnPlacementOrigin(unit: unit)
            changeCommand { $0 = updated }
        } catch {
            report(error)
        }
    }

    private func showFaceRepair(_ source: FaceReferenceRepair.Source, before feature: CADID, preferredBody: CADID?) {
        let bodies = authoringPart.bodies(before: feature).filter { body in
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
        repair.faceDetails = nil
        repair.holeLayoutFrame = nil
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
        repair.faceDetails = nil
        repair.holeLayoutFrame = nil
        faceRepair = repair
        picks = []
        error = nil
        viewportGeneration = UUID()
        guard let key = key, let original = repair.originalFrame else { return }
        let followsCentroid: Bool = switch repair.source {
        case .feature(let feature):
            if case .hole(let parameters) = feature.parameters { parameters.placementOrigin == .faceCentroid }
            else { false }
        case .hole(let parked): parked.command.hole?.placementOrigin == .faceCentroid
        }
        run { document in
            let plane = try await document.geometry.frame(of: key, on: body.scene.solid)
            let frame = try original.reattached(to: plane)
            let properties = try? await document.geometry.measure(body.scene.solid, key: key, kind: .area)
            let holeLayout = if followsCentroid {
                try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid,
                                                            preserving: frame, origin: .faceCentroid)
            } else { Optional<SketchFrame>.none }
            try Task.checkCancellation()
            document.faceRepair?.frame = frame
            document.faceRepair?.holeLayoutFrame = holeLayout
            document.faceRepair?.faceDetails = .init(plane: plane, properties: properties)
            document.picks = [Pick(kind: .face, version: body.version, key: key)]
            document.viewportGeneration = UUID()
        }
    }

    func lookAtReplacementFace(animated: Bool = true) {
        guard let face = faceRepair?.faceDetails, canFitSelection else { return }
        fitSelection()
        orient(to: Camera.angles(facing: face.plane.normal), animated: animated)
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
                openHoleEditor(feature, parameters, frame: frame, layoutFrame: repair.holeLayoutFrame,
                               support: support, target: version)
                previewCommand()
            default: return
            }
        case .hole(let parked):
            guard case .face(let version, _) = support else { return }
            var draft = parked.command
            draft.target = version
            draft.hole?.reattach(to: frame, layoutFrame: repair.holeLayoutFrame, support: support)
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
        if parked.patternPick != nil { resumesPreviewAfterPlacement = parked.resumePreview }
        else if parked.resumePreview { requestPreview(parked.command) }
    }

    func editSelected() {
        guard let feature = selectedRecord, !editing else { return }
        finishMeasurement()
        let blockedInput = part.blockedInput(for: feature.id)
        if case .sketch(let parameters) = feature.parameters, !feature.projectedEdgeInputs.isEmpty,
           blockedInput?.fields.contains(.edges) == true, let support = feature.inputs.first {
            run { document in
                let evaluator = PartEvaluator(geometry: document.geometry)
                let frame = try await evaluator.sketchSupportFrame(of: feature, in: document.part)
                try Task.checkCancellation()
                document.openSketchEditor(feature, parameters, frame: frame, support: support)
                document.error = blockedInput?.message
            }
            return
        }
        if feature.isAngledSketch, part.sketches[feature.id] == nil {
            editAngledPlane()
            return
        }
        if feature.isMidplaneSketch, part.sketches[feature.id] == nil {
            replaceSketchMidplane()
            return
        }
        if feature.isThreeVertexSketch, part.sketches[feature.id] == nil {
            editVertexPlane()
            return
        }
        if case .blocked = part.states[feature.id], case .transform(let transform) = feature.parameters,
           transform.faceAlignment?.referenceKind == .circularEdge, let draft = modelDraft(for: feature) {
            command = draft
            inputIssue = blockedInput
            let role: ModelCommand.AlignmentRole = blockedInput?.fields.contains(.support) == true ? .fixed : .moving
            if canPickAlignmentReferenceInViewport(role) { toggleAlignmentReferencePicking(role) }
            return
        }
        let repairsFace: Bool = switch feature.parameters {
        case .bodyPattern, .bodyMirror, .bodySplit, .shell, .draft, .twoDistanceChamfer, .distanceAngleChamfer:
            blockedInput?.fields.contains(.support) == true
        case .extrude(let parameters) where parameters.extent == .toFace: blockedInput?.fields.contains(.support) == true
        case .hole: blockedInput?.fields.contains(.profile) != true && blockedInput?.fields.contains(.endFace) != true
        default: true
        }
        if repairsFace, case .blocked = part.states[feature.id],
           feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
            replaceSelectedFace()
            return
        }
        if let draft = modelDraft(for: feature) {
            command = draft
            if let issue = blockedInput,
               issue.fields.contains(where: { [.profile, .path, .axis, .target, .tool, .support, .faces, .endFace].contains($0) }) {
                if draft.kind == .loft, let source = part.blockingReference(for: feature.id)?.featureID,
                   draft.loftProfiles.contains(source) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: source.description)
                } else if draft.kind == .boolean, issue.fields.contains(.tool),
                          let index = part.blockedInputIndex(for: feature.id), draft.booleanTools.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields,
                                                 subshapeKey: draft.booleanTools[index].bodyId.description)
                } else if draft.usesHoleSketchCenters, issue.fields.contains(.profile), let hole = draft.hole,
                          let sketch = hole.layoutSketch, part.sketches[sketch] != nil,
                          let index = part.blockedInputIndex(for: feature.id), hole.sketchCenters.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields,
                                                 subshapeKey: hole.sketchCenters[index].description)
                } else {
                    inputIssue = issue
                }
            }
            if case .bodyPattern(let parameters) = feature.parameters, draft.patternFaceFrame == nil,
               case .face(let version, let key)? = draft.patternFace {
                setBodyPatternFace(version, key: key, preserving: parameters.faceFrame)
            }
            if let neutral = draft.draftNeutral {
                setDraftNeutral(neutral, choosing: false)
            }
        } else if case .sketch(let parameters) = feature.parameters {
            guard let support = feature.inputs.first else { return }
            if case .pathNormal(let path, let segment, let endpoint) = support {
                guard let frame = pathPlaneFrame(path: path, segment: segment, endpoint: endpoint,
                                                 circleAngle: parameters.pathAngle, pathDistance: parameters.pathDistance) else {
                    replaceSketchPathPlane()
                    return
                }
                openSketchEditor(feature, parameters, frame: frame, support: support)
            } else {
                openSketchEditor(feature, parameters, support: support)
            }
        } else if case .hole(let parameters) = feature.parameters,
                  case .target(let target)? = feature.inputs.first, let support = feature.inputs.dropFirst().first {
            if case .face(let version, let key) = support, let body = part.versions[version] {
                // A suppressed feature has no evaluated frame. Resolve it on the
                // current support before allowing click placement in the editor.
                run { document in
                    let layout = try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid,
                                                                             preserving: parameters.frame,
                                                                             origin: parameters.placementOrigin)
                    try Task.checkCancellation()
                    document.openHoleEditor(feature, parameters, layoutFrame: layout, support: support, target: target)
                    document.inputIssue = blockedInput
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
        let values = parameterValues
        func ready(_ draft: ModelCommand) -> ModelCommand {
            draft.usingParameters(values, expressions: feature.expressions)
        }
        func edgeFinish(_ kind: ModelCommand.Kind, distance: Double) -> ModelCommand {
            var draft = editor(kind, amount: Dimensions.format(distance, unit: unit), value: distance)
            draft.edgeSlots = feature.inputs.compactMap {
                if case .edge(let body, let key) = $0 { .init(body: body, key: key) } else { nil }
            }
            if let body = edgeTarget(for: draft) { draft.replacingEdgeIndex = draft.missingEdgeIndices(in: body).first }
            return draft
        }
        switch feature.parameters {
        case .extrude(let parameters):
            var draft = editor(.extrude, amount: Dimensions.format(parameters.distance, unit: unit), value: parameters.distance)
            draft.mode = parameters.mode
            draft.direction = parameters.direction
            draft.extent = parameters.extent
            draft.profileCurveIDs = parameters.profileCurveIDs
            if let offset = parameters.startOffset {
                draft.usesStartOffset = true
                draft.startOffset = Dimensions.format(offset, unit: unit)
                draft.storedStartOffset = offset
            }
            if let thickness = parameters.thinWallThickness {
                draft.usesThinWall = true
                draft.thinWallThickness = Dimensions.format(thickness, unit: unit)
                draft.storedThinWallThickness = thickness
            }
            if parameters.extent == .toFace { draft.endFace = feature.inputs.last }
            draft.loadPattern(parameters.pattern, unit: unit)
            return ready(draft)
        case .hole(let parameters):
            guard let target, let support = feature.inputs.dropFirst().first,
                  let layout = part.holeLayoutFrames[feature.id] else { return nil }
            return holeDraft(feature, parameters, layoutFrame: layout, support: support, target: target)
        case .revolve(let parameters):
            var draft = editor(.revolve, amount: ModelCommand.angleText(parameters.angle), value: parameters.angle)
            draft.profileCurveIDs = parameters.profileCurveIDs
            draft.mode = parameters.mode
            draft.axis = parameters.axisEntityId
            draft.revolveAxisSource = .init(parameters.axis)
            if parameters.axis == .referenceEdge, case .edge(let body, let key)? = feature.inputs.last {
                draft.revolveAxisEdge = .init(body: body, key: key)
            }
            draft.loadPattern(parameters.pattern, unit: unit)
            return ready(draft)
        case .fillet(let radius), .chamfer(let radius):
            let kind: ModelCommand.Kind = if case .fillet = feature.parameters { .fillet } else { .chamfer }
            return ready(edgeFinish(kind, distance: radius))
        case .variableFillet(let parameters):
            var draft = edgeFinish(.fillet, distance: parameters.startRadius)
            draft.variableFillet = true
            draft.filletEndRadius = Dimensions.format(parameters.endRadius, unit: unit)
            draft.storedFilletEndRadius = parameters.endRadius
            draft.filletStartVertex = parameters.startVertexKey
            draft.filletEndVertex = parameters.endVertexKey
            return ready(draft)
        case .twoDistanceChamfer(let chamfer):
            var draft = edgeFinish(.chamfer, distance: chamfer.distance)
            draft.chamferMethod = .twoDistances
            draft.otherChamferDistance = Dimensions.format(chamfer.otherDistance, unit: unit)
            draft.storedOtherChamferDistance = chamfer.otherDistance
            if case .face(_, let key)? = feature.inputs.dropFirst().first { draft.chamferReferenceFace = key }
            return ready(draft)
        case .distanceAngleChamfer(let chamfer):
            var draft = edgeFinish(.chamfer, distance: chamfer.distance)
            draft.chamferMethod = .distanceAngle
            draft.chamferAngle = ModelCommand.angleText(chamfer.angle)
            draft.storedChamferAngle = chamfer.angle
            if case .face(_, let key)? = feature.inputs.dropFirst().first { draft.chamferReferenceFace = key }
            return ready(draft)
        case .boolean(let operation, let keepTool):
            var draft = editor(.boolean)
            draft.operation = operation
            draft.keepBooleanTool = keepTool
            draft.booleanTools = feature.booleanTools
            return ready(draft)
        case .transform(let transform):
            var draft = editor(.transform)
            draft.storedTransform = transform
            draft.rotation = (0..<3).map { ModelCommand.angleText(transform.rotation[$0]) }
            draft.translation = (0..<3).map { Dimensions.format(transform.translation[$0], unit: unit) }
            if let alignment = transform.faceAlignment {
                draft.transformMode = alignment.referenceKind == .circularEdge ? .circularEdges : .faces
                draft.alignmentMovingReference = feature.inputs.dropFirst().first
                draft.alignmentFixedReference = feature.inputs.dropFirst(2).first
                draft.alignmentGap = Dimensions.format(alignment.gap, unit: unit)
                draft.alignmentTwist = ModelCommand.angleText(alignment.twist)
                draft.alignmentNormalRelation = alignment.normalRelation
            }
            return ready(draft)
        case .bodyPattern(let parameters):
            var draft = editor(.bodyPattern)
            draft.patternResult = parameters.result
            draft.patternPlane = parameters.plane ?? .xy
            draft.patternFace = feature.inputs.dropFirst().first
            if draft.patternFace != nil {
                draft.patternFaceFrame = part.bodyPatternFrames[feature.id]
                draft.authoredPatternFaceFrame = parameters.faceFrame
            }
            draft.loadPattern(parameters.pattern, unit: unit)
            return ready(draft)
        case .bodyMirror, .bodySplit:
            guard let plane = feature.inputs.dropFirst().first,
                  let (kind, offset) = feature.parameters.solidPlaneCommand else { return nil }
            var draft = editor(kind, amount: Dimensions.format(offset, unit: unit), value: offset)
            draft.solidPlane = plane
            if case .bodyMirror(let parameters) = feature.parameters {
                draft.mirrorResult = parameters.result
            }
            return ready(draft)
        case .shell(let parameters):
            var draft = editor(.shell, amount: Dimensions.format(parameters.thickness, unit: unit), value: parameters.thickness)
            if let floor = parameters.floorThickness {
                draft.hasIndependentShellFloor = true
                draft.shellFloorThickness = draft.exactDimensionText(floor, for: .floorThickness, unit: unit)
            }
            if case .face(let version, let key)? = feature.inputs.dropFirst().first {
                draft.shellOpening = shellOpeningKey(key, on: version) ?? key
            }
            return ready(draft)
        case .draft(let parameters):
            var draft = editor(.draft, amount: ModelCommand.angleText(parameters.angle), value: parameters.angle)
            let mesh = draft.target.flatMap { part.versions[$0]?.scene.mesh }
            let faces = feature.inputs.compactMap { input -> String? in
                guard case .face(_, let key) = input else { return nil }
                return mesh?.preferredFaceReference(key) ?? key
            }
            draft.draftNeutral = faces.first
            draft.draftWalls = Array(faces.dropFirst())
            return ready(draft)
        case .loft, .hollowLoft:
            let wall = feature.parameters.loftWallThickness
            var draft = editor(.loft, amount: wall.map { Dimensions.format($0, unit: unit) } ?? "", value: wall)
            draft.loftHollow = wall != nil
            draft.loftProfiles = feature.inputs.compactMap { if case .profile(let id) = $0 { id } else { nil } }
                .map(Optional.some)
            draft.loftSectionIndex = draft.loftProfiles.firstIndex { id in
                id.flatMap { part.sketches[$0] } == nil
            } ?? 0
            return ready(draft)
        case .sweep(let parameters):
            let wall = parameters.wallThickness
            var draft = editor(.sweep, amount: Dimensions.format(wall ?? 1, unit: unit), value: wall)
            draft.mode = parameters.mode
            if case .profile(let path)? = feature.inputs.dropFirst().first {
                draft.sweep.pathSketch = path
            }
            draft.sweep.pathEntities = parameters.pathEntityIds
            draft.sweep.closesAtStation = parameters.closesAtStation
            draft.sweep.route = parameters.pathEntityIds.count > 1 ? .connected : .single
            draft.sweep.hollow = wall != nil
            if profile.flatMap({ part.sketches[$0] }) != nil { draft.sweep.picking = .path }
            return ready(draft)
        case .sketch, .importSTEP:
            return nil
        }
    }

    private func openSketchEditor(_ feature: Feature, _ parameters: SketchParameters,
                                  frame: SketchFrame? = nil, support: FeatureInput, secondSupport: FeatureInput? = nil,
                                  thirdSupport: FeatureInput? = nil, planeAngle: SketchDimensionInput? = nil,
                                  pathAngle: SketchDimensionInput? = nil, pathDistance: SketchDimensionInput? = nil) {
        let solved = part.sketches[feature.id]
        let formulas = Dictionary(uniqueKeysWithValues: feature.expressions.compactMap { binding in
            if case .sketchDimension(let field) = binding.field { return (field, binding.formula) }
            return nil
        })
        let offset = SketchDimensionInput(value: parameters.planeOffset,
                                         formula: feature.expressions.first { $0.field == .planeOffset }?.formula)
        let hasSecond = feature.isMidplaneSketch || feature.isAngledSketch || feature.isThreeVertexSketch
        let other = secondSupport ?? (hasSecond ? feature.inputs[1] : nil)
        let third = thirdSupport ?? (feature.isThreeVertexSketch ? feature.inputs[2] : nil)
        let angle = planeAngle ?? parameters.planeAngle.map { value in
            SketchDimensionInput(value: value, formula: feature.expressions.first { $0.field == .planeAngle }?.formula)
        }
        let stationAngle: SketchDimensionInput? = if case .pathNormal(_, _, .customAngle) = support {
            pathAngle ?? parameters.pathAngle.map { value in
                SketchDimensionInput(value: value, formula: feature.expressions.first { $0.field == .pathAngle }?.formula)
            }
        } else { nil }
        let stationDistance: SketchDimensionInput? = if case .pathNormal(_, _, let position) = support,
                                                          position.usesPathDistance {
            pathDistance ?? parameters.pathDistance.map { value in
                SketchDimensionInput(value: value, formula: feature.expressions.first { $0.field == .pathDistance }?.formula)
            }
        } else { nil }
        showSketch(SketchSession(id: feature.id, name: feature.name, frame: frame ?? solved?.supportFrame ?? parameters.frame,
                                 support: support, secondSupport: other, thirdSupport: third, projectedEdges: feature.projectedEdgeInputs,
                                 draft: solved?.solution.sketch ?? parameters.draft,
                                 status: solved?.solution.status, degreesOfFreedom: solved?.solution.degreesOfFreedom,
                                 enabled: feature.enabled, dimensionFormulas: formulas, planeOffset: offset, planeAngle: angle,
                                 pathAngle: stationAngle, pathDistance: stationDistance))
    }

    private func openHoleEditor(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                                layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) {
        command = holeDraft(feature, parameters, frame: frame, layoutFrame: layoutFrame, support: support, target: target)
    }

    private func holeDraft(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                           layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) -> ModelCommand {
        var editor = ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: .hole,
                                  target: target, amount: "")
        let layoutSketch: CADID? = if case .profile(let id)? = feature.inputs.last { id } else { nil }
        editor.hole = HoleCommandDraft(parameters, frame: frame, layoutFrame: layoutFrame, support: support, unit: unit,
                                       layoutSketch: layoutSketch)
        if parameters.depth == .toFace { editor.endFace = feature.inputs.dropFirst(2).first }
        editor.loadPattern(parameters.pattern, unit: unit)
        return editor.usingParameters(parameterValues, expressions: feature.expressions)
    }

    func changeCommand(livePreview: Bool = false, _ change: (inout ModelCommand) -> Void) {
        guard let previous = command, !isWorking || isPreviewing, confirmation == nil else { return }
        var value = previous
        change(&value)
        if let index = value.replacingEdgeIndex, !value.edgeSlots.indices.contains(index) { value.replacingEdgeIndex = nil }
        let replacingFilletSeed = value.variableFillet && previous.edgeSlots.count == 1 && value.edgeSlots.count == 1
        if previous.target != value.target || (previous.edgeSlots != value.edgeSlots && !replacingFilletSeed) {
            value.filletStartVertex = nil
            value.filletEndVertex = nil
        }
        guard value != previous else { return }
        cancelHolePointPlacement()
        if previous.target != value.target || previous.edgeSlots != value.edgeSlots { clearEdgeInspection() }
        previewMatchesInputs = false
        command = value
        if let bodyPickRole, !value.accepts(bodyPickRole) { self.bodyPickRole = nil }
        let changedCenterPlane = isPickingPatternCenter
            && (previous.profile != value.profile || previous.bodyPatternFrame != value.bodyPatternFrame
                || previous.usesStartOffset != value.usesStartOffset || previous.startOffset != value.startOffset
                || !canPickPatternCenter)
        let changedFaceTarget = (isPickingModelPlaneFace || isPickingDraftWalls)
            && (value.kind == .shell || value.kind == .draft) && previous.target != value.target
        let changedChamferEdges = isPickingModelPlaneFace && value.kind == .chamfer
            && (previous.target != value.target || previous.edgeSlots != value.edgeSlots)
        let endedFacePlacement = isPickingModelPlaneFace && !value.picksModelFace
        let endedContourPlacement = isPickingProfileContour
            && (previous.profile != value.profile || value.profileCurveIDs == nil || !value.acceptsSelectedContours)
        let endedOmissionPlacement = isPickingHoleOmissions && (value.hole == nil || previous.patternKind != value.patternKind)
        let unavailableHolePick = holePatternPick.map { !$0.isAvailable(in: value) } ?? false
        if changedCenterPlane || changedFaceTarget || changedChamferEdges || endedFacePlacement || endedContourPlacement
            || endedOmissionPlacement || unavailableHolePick,
           stopModelPlacement() {
            automaticPreview = true
        }
        if preview == nil && (!profileIssues.isEmpty || previous.needsTarget != value.needsTarget ||
                             previous.target != value.target || previous.booleanTools != value.booleanTools ||
                             previous.edgeSlots != value.edgeSlots || previous.profile != value.profile || previous.axis != value.axis
                             || previous.revolveAxisSource != value.revolveAxisSource || previous.revolveAxisEdge != value.revolveAxisEdge
                             || previous.profileCurveIDs != value.profileCurveIDs || previous.usesThinWall != value.usesThinWall
                             || previous.modelFaceSupport != value.modelFaceSupport
                             || previous.alignmentMovingReference != value.alignmentMovingReference
                             || previous.alignmentFixedReference != value.alignmentFixedReference
                             || previous.transformMode != value.transformMode
                             || previous.chamferReferenceFace != value.chamferReferenceFace
                             || previous.chamferMethod != value.chamferMethod
                             || previous.filletStartVertex != value.filletStartVertex || previous.filletEndVertex != value.filletEndVertex
                             || previous.draftWalls != value.draftWalls
                             || previous.loftProfiles != value.loftProfiles || previous.sweep != value.sweep) {
            viewportGeneration = UUID()
        }
        error = nil
        inputIssue = nil
        profileIssues = []
        if !hasActiveModelPlacement, bodyPickRole == nil {
            if livePreview { automaticPreview = true }
            if automaticPreview {
                requestPreview(value, delay: livePreview ? .zero : .milliseconds(100), liveUpdate: livePreview)
            }
        }
    }

    func setCommandProfile(_ profile: CADID?) {
        guard let command, command.kind.usesProfile else { return }
        if command.kind == .loft {
            setLoftProfile(profile, at: command.loftSectionIndex)
            return
        }
        if command.kind == .sweep {
            setSweepSection(profile)
            return
        }
        guard command.profile != profile else { return }
        changeCommand { value in
            value.profile = profile
            if value.profileCurveIDs != nil { value.profileCurveIDs = [] }
            if value.kind == .revolve { value.axis = axes(in: profile).first?.id }
        }
    }

    var profileContourOptions: [ProfileContour] {
        guard let command, command.acceptsSelectedContours,
              let ids = command.profileCurveIDs, let profile = command.profile,
              let sketch = authoringPart.sketches[profile] else { return [] }
        let draft = sketch.solution.sketch
        let options = ProfileContour.closed(in: draft)
        let selection = Set(ids)
        let represented = Set(options.filter { selection.isSuperset(of: $0.entities) }.flatMap(\.entities))
        guard represented != selection else { return options }

        // A later sketch edit can attach an unused branch to an existing selected contour.
        // Keep that contour available if its selected curves still close on their own.
        var subset = draft
        subset.entities.removeAll { !selection.contains($0.id) }
        let selected = ProfileContour.closed(in: subset).filter { !represented.isSuperset(of: $0.entities) }
        return options + selected
    }

    var hasUnavailableProfileContours: Bool {
        guard let command, command.acceptsSelectedContours, let ids = command.profileCurveIDs, !ids.isEmpty else { return false }
        let selection = Set(ids)
        let represented = Set(profileContourOptions.filter { selection.isSuperset(of: $0.entities) }.flatMap(\.entities))
        return represented != selection
    }

    func setUsesSelectedContours(_ enabled: Bool) {
        guard let command, command.acceptsSelectedContours,
              (command.profileCurveIDs != nil) != enabled else { return }
        changeCommand { $0.profileCurveIDs = enabled ? [] : nil }
    }

    func toggleProfileContour(_ id: CADID) {
        guard let ids = command?.profileCurveIDs,
              let contour = profileContourOptions.first(where: { $0.id == id }) else { return }
        var selected = Set(ids)
        if selected.isSuperset(of: contour.entities) { selected.subtract(contour.entities) }
        else { selected.formUnion(contour.entities) }
        changeCommand { $0.profileCurveIDs = selected.sorted() }
    }

    func clearProfileContours() {
        guard command?.profileCurveIDs != nil else { return }
        changeCommand { $0.profileCurveIDs = [] }
    }

    func toggleProfileContourPicking() {
        guard let ids = command?.profileCurveIDs, !fileFinalizing, confirmation == nil, !isWorking || isPreviewing else { return }
        if isPickingProfileContour {
            if stopModelPlacement() { previewCommand() }
            return
        }
        guard !profileContourOptions.isEmpty else { return }
        let resumePreview = preview != nil || isPreviewing || resumesPreviewAfterPlacement
        _ = stopModelPlacement()
        if isPreviewing { cancelLoad(keepingPreview: true) }
        bodyPickRole = nil
        profileContourPickSnapshot = ids
        resumesPreviewAfterPlacement = resumePreview
        viewportGeneration = UUID()
    }

    func setLoftProfile(_ profile: CADID?, at index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index),
              profile.map({ loftProfileAvailable($0, at: index, in: command) }) ?? true else { return }
        changeCommand {
            $0.loftProfiles[index] = profile
            $0.loftSectionIndex = index
        }
    }

    func setLoftHollow(_ enabled: Bool) {
        guard let command, command.kind == .loft, command.loftHollow != enabled else { return }
        changeCommand {
            $0.loftHollow = enabled
            if enabled && $0.amount.isEmpty {
                $0.storedAmount = 1
                $0.amount = $0.exactDimensionText(1, for: .amount, unit: unit)
            }
        }
    }

    func loftProfileAvailable(_ id: CADID, at index: Int, in command: ModelCommand) -> Bool {
        authoringPart.sketches[id] != nil &&
        authoringPart.package.manifest.features.prefix { $0.id != command.id }.contains { $0.id == id } &&
        !command.loftProfiles.enumerated().contains { $0.offset != index && $0.element == id }
    }

    func focusLoftSection(_ index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index),
              !isWorking, confirmation == nil else { return }
        self.command?.loftSectionIndex = index
        viewportGeneration = UUID()
    }

    private var focusedLoftSectionFrame: SketchFrame? {
        guard let command, command.kind == .loft, confirmation == nil, let profile = command.editingProfile else { return nil }
        return authoringPart.sketches[profile]?.frame
    }

    var canLookAtLoftSection: Bool { focusedLoftSectionFrame != nil }

    func lookAtLoftSection() {
        guard let frame = focusedLoftSectionFrame else { return }
        orient(to: Camera.angles(facing: frame.normal), animated: true)
    }

    func addLoftSection() {
        guard let command, command.kind == .loft, command.loftProfiles.count < Feature.loftSectionCount.upperBound else { return }
        changeCommand {
            let index = $0.loftProfiles.count - 1
            $0.loftProfiles.insert(nil, at: index)
            $0.loftSectionIndex = index
        }
    }

    func removeLoftSection(_ index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.count > Feature.loftSectionCount.lowerBound,
              command.loftProfiles.indices.contains(index) else { return }
        changeCommand {
            $0.loftProfiles.remove(at: index)
            $0.loftSectionIndex = min(index, $0.loftProfiles.count - 1)
        }
    }

    func moveLoftSection(_ index: Int, by step: Int) {
        let destination = index + step
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index),
              command.loftProfiles.indices.contains(destination) else { return }
        changeCommand {
            $0.loftProfiles.swapAt(index, destination)
            $0.loftSectionIndex = destination
        }
    }

    func loftPlanePositions(in command: ModelCommand) -> [Double?] {
        let sketches = authoringPart.sketches
        let frames = command.loftProfiles.map { id in id.flatMap { sketches[$0]?.frame } }
        guard let first = frames.first ?? nil else { return frames.map { _ in nil } }
        return frames.map { frame in
            guard let frame, simd_length(simd_cross(first.normal, frame.normal)) <= 1e-9 else { return nil }
            return simd_dot(frame.origin - first.origin, first.normal)
        }
    }

    private var loftOrderByPlane: [Int]? {
        guard let command, command.kind == .loft, command.loftProfiles.count > 2 else { return nil }
        let positions = loftPlanePositions(in: command).compactMap { $0 }
        guard positions.count == command.loftProfiles.count, let first = positions.first, let last = positions.last else { return nil }
        let order = positions.indices.sorted { first < last ? positions[$0] < positions[$1] : positions[$0] > positions[$1] }
        guard order != Array(positions.indices),
              zip(order, order.dropFirst()).allSatisfy({ abs(positions[$0] - positions[$1]) >= 0.001 }) else { return nil }
        return order
    }

    var canOrderLoftSectionsByPlane: Bool {
        (!isWorking || isPreviewing) && confirmation == nil && loftOrderByPlane != nil
    }

    func orderLoftSectionsByPlane() {
        guard let order = loftOrderByPlane else { return }
        changeCommand { draft in
            draft.loftProfiles = order.map { draft.loftProfiles[$0] }
            draft.loftSectionIndex = order.firstIndex(of: draft.loftSectionIndex) ?? 0
        }
    }

    var canReverseLoftSections: Bool {
        guard let command, command.kind == .loft, !isWorking || isPreviewing, confirmation == nil else { return false }
        return command.loftProfiles.allSatisfy { $0 != nil }
    }

    func reverseLoftSections() {
        guard canReverseLoftSections else { return }
        changeCommand {
            $0.loftProfiles.reverse()
            $0.loftSectionIndex = $0.loftProfiles.count - 1 - $0.loftSectionIndex
        }
    }

    func sweepPathSegments(in sketch: CADID?) -> [SketchEntity] {
        guard let sketch, let evaluated = authoringPart.sketches[sketch] else { return [] }
        return evaluated.solution.sketch.entities.filter(SweepParameters.isPathSegment)
    }

    func sweepSketchAvailable(_ id: CADID, as role: SweepCommandDraft.Picking, in command: ModelCommand) -> Bool {
        guard authoringPart.package.manifest.features.prefix(while: { $0.id != command.id }).contains(where: { $0.id == id }) else {
            return false
        }
        switch role {
        case .section: return id != command.sweep.pathSketch && sweepSectionCenter(for: id) != nil
        case .path: return id != command.profile && !sweepPathSegments(in: id).isEmpty
        }
    }

    func focusSweepReference(_ picking: SweepCommandDraft.Picking) {
        guard command?.kind == .sweep, !isWorking, confirmation == nil else { return }
        command?.sweep.picking = picking
        viewportGeneration = UUID()
    }

    func setSweepSection(_ id: CADID?) {
        guard let command, command.kind == .sweep, command.profile != id,
              id.map({ sweepSketchAvailable($0, as: .section, in: command) }) ?? true else { return }
        changeCommand { draft in
            draft.profile = id
            draft.sweep.picking = .section
            if draft.sweep.pathEntities.isEmpty || draft.sweep.route == .connected {
                updateSweepRoute(&draft, startingAt: draft.sweep.pathEntities.first ?? suggestedSweepStart(for: draft))
            }
        }
    }

    func setSweepPath(_ id: CADID?, startingAt first: CADID? = nil) {
        guard let command, command.kind == .sweep,
              id.map({ sweepSketchAvailable($0, as: .path, in: command) }) ?? true,
              first.map({ segment in sweepPathSegments(in: id).contains { $0.id == segment } }) ?? true else { return }
        changeCommand { draft in
            guard draft.sweep.pathSketch != id || first != nil else { return }
            draft.sweep.pathSketch = id
            draft.sweep.picking = .path
            updateSweepRoute(&draft, startingAt: first ?? suggestedSweepStart(for: draft))
        }
    }

    func setSweepStart(_ first: CADID?) {
        guard let command, command.kind == .sweep,
              first.map({ id in sweepPathSegments(in: command.sweep.pathSketch).contains { $0.id == id } }) ?? true else {
            return
        }
        changeCommand { draft in
            draft.sweep.picking = .path
            updateSweepRoute(&draft, startingAt: first)
        }
    }

    func setSweepRoute(_ route: SweepCommandDraft.Route) {
        guard command?.kind == .sweep, route != command?.sweep.route else { return }
        changeCommand { draft in
            draft.sweep.route = route
            updateSweepRoute(&draft, startingAt: draft.sweep.pathEntities.first)
        }
    }

    func sweepSectionProfile(for id: CADID?) -> SweepParameters.SectionProfile? {
        guard let id, let section = authoringPart.sketches[id] else { return nil }
        return SweepParameters.sectionProfile(in: section.solution.sketch)
    }

    private func sweepSectionCenter(for id: CADID?) -> SIMD3<Double>? {
        guard let id, let frame = authoringPart.sketches[id]?.frame, let profile = sweepSectionProfile(for: id) else { return nil }
        return frame.world(profile.center)
    }

    var canLookAtSweepSection: Bool {
        command?.kind == .sweep && confirmation == nil && sweepSectionProfile(for: command?.profile) != nil
    }

    func lookAtSweepSection(animated: Bool = true) {
        guard canLookAtSweepSection, let command, let profile = command.profile,
              let section = authoringPart.sketches[profile] else { return }
        var facing = section.frame.normal
        if let path = command.sweep.pathSketch, let first = command.sweep.pathEntities.first,
           let center = sweepCenterInPath(for: command),
           let pathFrame = authoringPart.sketches[path]?.frame,
           let route = try? authoringPart.sweepPathDraft(section: profile, path: path, startingAt: first),
           let curve = route.entities.first(where: { $0.id == first && SweepParameters.isPathSegment($0) })?.curve,
           let start = curve.point(.start), let end = curve.point(.end) {
            let endpoint: SketchPathEndpoint = simd_distance(start, center) < simd_distance(end, center) ? .start : .end
            if let startPlane = try? SketchFrame.perpendicularToPath(curve, at: endpoint, in: pathFrame),
               simd_dot(facing, startPlane.normal) > 0 {
                facing = -facing
            }
        }
        orient(to: Camera.angles(facing: facing), animated: animated)
    }

    private func sweepCenterInPath(for command: ModelCommand) -> Point2? {
        sweepCenterInPath(section: command.profile, path: command.sweep.pathSketch)
    }

    private func sweepCenterInPath(section: CADID?, path: CADID?) -> Point2? {
        guard let center = sweepSectionCenter(for: section), let path,
              let frame = authoringPart.sketches[path]?.frame else { return nil }
        let offset = center - frame.origin
        return Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
    }

    func sweepPathIsClosed(section: CADID?, path: CADID?, entities: [CADID], closesAtStation: Bool) -> Bool {
        guard let path else { return false }
        if closesAtStation {
            return authoringPart.sweepLoopIsClosed(section: section, path: path, entities: entities)
        }
        guard let draft = try? authoringPart.sweepPathDraft(section: section, path: path, startingAt: entities.first),
              let start = sweepCenterInPath(section: section, path: path) else { return false }
        return SweepParameters.pathIsClosed(in: draft, entities: entities, startingNear: start)
    }

    private func suggestedSweepStart(for command: ModelCommand) -> CADID? {
        if let path = command.sweep.pathSketch,
           let station = authoringPart.sweepPathStation(for: command.profile, on: path) {
            return station.segment
        }
        let segments = sweepPathSegments(in: command.sweep.pathSketch)
        if segments.count == 1 { return segments.first?.id }
        guard let center = sweepCenterInPath(for: command) else { return nil }
        let draft = command.sweep.pathSketch.flatMap { authoringPart.sketches[$0]?.solution.sketch }
        let starts = segments.filter { entity in
            if entity.curve.kind == .circle, let draft {
                return SweepParameters.pathIsClosed(in: draft, entities: [entity.id], startingNear: center)
            }
            return [entity.curve.point(.start), entity.curve.point(.end)].contains { point in
                point.map { simd_distance($0, center) <= SketchSolver.linearTolerance } ?? false
            }
        }
        return starts.count == 1 ? starts.first?.id : nil
    }

    private func updateSweepRoute(_ command: inout ModelCommand, startingAt first: CADID?) {
        command.sweep.routeIssue = nil
        command.sweep.pathEntities = first.map { [$0] } ?? []
        command.sweep.closesAtStation = false
        guard command.sweep.route == .connected, let first, let center = sweepCenterInPath(for: command),
              let id = command.sweep.pathSketch else { return }
        do {
            let route = try authoringPart.connectedSweepPath(section: command.profile, path: id, startingAt: first, near: center)
            command.sweep.pathEntities = route.entities
            command.sweep.closesAtStation = route.closesAtStation
        } catch {
            command.sweep.routeIssue = ModelInputError(error.localizedDescription, fields: .path)
        }
    }

    func setSweepExtent(_ extent: ExtrudeParameters.Extent) {
        guard let command, command.acceptsSweepExtent, extent != command.sweepExtent else { return }
        changeCommand { draft in
            draft.extent = extent
            if extent == .toFace, draft.direction == .symmetric { draft.direction = .normal }
        }
    }

    func setUsesStartOffset(_ enabled: Bool) {
        guard let command, command.acceptsSweepExtent, command.usesStartOffset != enabled else { return }
        changeCommand { $0.setUsesStartOffset(enabled, unit: unit) }
    }

    func setUsesThinWall(_ enabled: Bool) {
        guard let command, command.kind == .extrude || command.kind == .cut,
              command.usesThinWall != enabled else { return }
        changeCommand { $0.setUsesThinWall(enabled, unit: unit) }
    }

    func previewCommand() {
        guard let command, canPreviewCommand else { return }
        automaticPreview = true
        requestPreview(command)
    }

    func toggleHolePatternPick(_ pick: HolePatternPick) {
        guard let command, pick.isAvailable(in: command),
              confirmation == nil, !isWorking || isPreviewing else { return }
        if holePatternPick == pick {
            inputIssue = nil
            if stopModelPlacement() { previewCommand() }
        } else {
            let resumePreview = resumesPreviewAfterPlacement || preview != nil || isPreviewing
            showCommandInputs()
            holePatternPick = pick
            resumesPreviewAfterPlacement = resumePreview
        }
    }

    var canPickHoleOmissions: Bool {
        guard let command, let target = command.target, command.hole != nil,
              confirmation == nil, !isWorking || isPreviewing,
              let guide = command.holePlacementGuide(unit: unit),
              guide.patternedCenters.count > 1 else { return false }
        return commandBodies(for: command).contains { $0.version == target }
    }

    func toggleHoleOmissionPicking() {
        if isPickingHoleOmissions {
            if stopModelPlacement() { previewCommand() }
            return
        }
        guard canPickHoleOmissions, let hole = command?.hole else { return }
        let resume = resumesPreviewAfterPlacement || automaticPreview || preview != nil || isPreviewing
        _ = stopModelPlacement()
        cancelHolePointPlacement()
        if isPreviewing { cancelLoad(keepingPreview: true) }
        holeOmissionSnapshot = hole.omittedPositions
        resumesPreviewAfterPlacement = resume
        viewportGeneration = UUID()
    }

    func toggleHolePatternPosition(_ position: HolePatternPosition) {
        guard !position.isSeed, let command, let hole = command.hole else { return }
        if hole.omittedPositions.contains(position) {
            changeCommand { $0.hole?.omittedPositions.remove(position) }
        } else if let pattern = try? command.repetitionPattern(unit: unit), pattern.holePositions.contains(position) {
            changeCommand { $0.hole?.omittedPositions.insert(position) }
        }
    }

    func restoreHolePatternPositions() {
        changeCommand { $0.hole?.omittedPositions = [] }
    }

    private enum PatternCenterPlane {
        case datum(DatumPlane)
        case sketch(SketchDraft, frame: SketchFrame, usesStartOffset: Bool)
        case face(SketchFrame)

        var frame: SketchFrame {
            switch self {
            case .datum(let plane): SketchFrame(plane)
            case .sketch(_, let frame, _): frame
            case .face(let frame): frame
            }
        }

        var coordinateSpace: SketchCoordinateSpace {
            switch self {
            case .datum: .datum
            case .sketch(let draft, _, _): draft.coordinateSpace
            case .face: .planarFace
            }
        }

        var label: String {
            switch self {
            case .datum(let plane): "\(plane.rawValue) datum"
            case .sketch(_, _, let usesStartOffset): usesStartOffset ? "start plane" : "sketch plane"
            case .face: "pattern plane"
            }
        }
    }

    private var patternCenterPlane: PatternCenterPlane? {
        guard let command, command.patternKind == .circular, confirmation == nil,
              !isWorking || isPreviewing else { return nil }
        if command.kind == .bodyPattern {
            return command.patternFace != nil ? command.patternFaceFrame.map(PatternCenterPlane.face) : .datum(command.patternPlane)
        }
        guard command.supportsProfilePattern, let profile = command.profile, let sketch = authoringPart.sketches[profile],
              let frame = profilePatternFrame(for: command, from: sketch.frame) else { return nil }
        return .sketch(sketch.solution.sketch, frame: frame, usesStartOffset: command.acceptsSweepExtent && command.usesStartOffset)
    }

    var canPickPatternCenter: Bool { patternCenterPlane != nil }

    var patternCenterPickPrompt: String? {
        guard isPickingPatternCenter, let plane = patternCenterPlane else { return nil }
        return "Click the \(plane.label) to place the center."
    }

    func togglePatternCenterPicking() {
        if isPickingPatternCenter {
            if stopModelPlacement() { previewCommand() }
        } else if canPickPatternCenter {
            let resumePreview = preview != nil || isPreviewing
            showCommandInputs()
            bodyPickRole = nil
            isPickingPatternCenter = true
            resumesPreviewAfterPlacement = resumePreview
        }
    }

    var canPickModelPlaneFace: Bool {
        guard let command, command.picksModelFace, confirmation == nil, !fileFinalizing,
              !isWorking || isPreviewing else { return false }
        if command.kind == .shell {
            guard let target = command.target else { return false }
            return !shellOpeningChoices(for: target).isEmpty
        }
        if command.kind == .chamfer { return !chamferReferenceFaces.isEmpty }
        if command.kind == .draft { return command.target != nil }
        if command.kind == .bodyPattern { return !midplaneBodies(before: command.id).isEmpty }
        if command.kind == .transform {
            return !alignmentBodies(for: .moving, command: command).isEmpty
                || !alignmentBodies(for: .fixed, command: command).isEmpty
        }
        if command.isToFace { return !sweepEndFaceBodies(for: command).isEmpty }
        return true
    }

    var chamferReferenceFaces: [(ordinal: UInt32, key: String)] {
        guard let command, command.usesChamferReferenceFace, let body = edgeTarget(for: command) else { return [] }
        return chamferReferenceFaceOrdinals.compactMap { ordinal in
            body.scene.mesh.faceReferences[ordinal].map { (ordinal, $0) }
        }
    }

    func setChamferMethod(_ method: ModelCommand.ChamferMethod) {
        guard command?.kind == .chamfer else { return }
        changeCommand { $0.setChamferMethod(method, unit: unit) }
    }

    func setVariableFillet(_ enabled: Bool) {
        guard let command, command.kind == .fillet, command.variableFillet != enabled else { return }
        changeCommand {
            $0.variableFillet = enabled
            if enabled && $0.filletEndRadius.isEmpty {
                let radius = (try? $0.dimensionValue(.amount, unit: unit)) ?? 1
                $0.storedFilletEndRadius = radius
                $0.filletEndRadius = $0.exactDimensionText(radius, for: .filletEndRadius, unit: unit)
            }
        }
    }

    var orientedVariableFilletEndpoints: (start: VariableFilletEndpoint, end: VariableFilletEndpoint)? {
        guard let command, command.variableFillet, let contour = variableFilletContour else { return nil }
        if command.filletStartVertex == contour.start.key, command.filletEndVertex == contour.end.key {
            return (contour.start, contour.end)
        }
        if command.filletStartVertex == contour.end.key, command.filletEndVertex == contour.start.key {
            return (contour.end, contour.start)
        }
        return nil
    }

    var showsVariableFilletGuide: Bool {
        guard showsModelInputs, let command, command.variableFillet, let target = command.target else { return false }
        return visibleGeometry.contains { $0.version == target }
    }

    var variableFilletEdgeKeys: Set<String>? {
        guard let command, command.variableFillet, let body = edgeTarget(for: command) else { return nil }
        let mesh = body.scene.mesh
        return Set(mesh.edges.lazy.filter { $0.isStraight || $0.isCircular }.compactMap { mesh.edgeReferences[$0.key] })
    }

    func swapVariableFilletEnds() {
        guard let endpoints = orientedVariableFilletEndpoints else { return }
        changeCommand {
            $0.filletStartVertex = endpoints.end.key
            $0.filletEndVertex = endpoints.start.key
        }
    }

    func useCurrentVariableFilletEnds() {
        guard let contour = variableFilletContour else { return }
        changeCommand {
            $0.filletStartVertex = contour.start.key
            $0.filletEndVertex = contour.end.key
        }
    }

    private func resolveVariableFilletEndpoints() {
        variableFilletEndpointTask?.cancel()
        variableFilletEndpointTask = nil
        variableFilletContour = nil
        isCheckingVariableFilletEndpoints = false
        variableFilletEndpointIssue = nil
        guard let command, command.variableFillet, command.edgeSlots.count == 1,
              let body = edgeTarget(for: command), let key = command.resolvedEdgeKeys(in: body).first else { return }
        isCheckingVariableFilletEndpoints = true
        variableFilletEndpointTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let contour = try await geometry.variableFilletContour(on: body.scene.solid, edge: key)
                try Task.checkCancellation()
                variableFilletContour = contour
                isCheckingVariableFilletEndpoints = false
                if self.command?.filletStartVertex == nil, self.command?.filletEndVertex == nil {
                    useCurrentVariableFilletEnds()
                } else if automaticPreview {
                    previewCommand()
                }
            } catch {
                guard !Task.isCancelled else { return }
                isCheckingVariableFilletEndpoints = false
                variableFilletEndpointIssue = error.localizedDescription
            }
            variableFilletEndpointTask = nil
        }
    }

    func setChamferReferenceFace(_ key: String) {
        guard canPickModelPlaneFace, let command, command.kind == .chamfer,
              chamferReferenceFaces.contains(where: { $0.key == key }) else { return }
        let resumePreview = stopModelPlacement()
        changeCommand { $0.chamferReferenceFace = key }
        if resumePreview { previewCommand() }
    }

    private func resolveChamferReferenceFaces() {
        chamferReferenceTask?.cancel()
        chamferReferenceTask = nil
        chamferReferenceFaceOrdinals = []
        chamferReferenceIssue = nil
        isCheckingChamferReferenceFaces = false
        guard let command, command.kind == .chamfer, command.usesChamferReferenceFace,
              !command.edgeSlots.isEmpty, let body = edgeTarget(for: command),
              command.missingEdgeIndices(in: body).isEmpty else { return }
        let edges = command.resolvedEdgeKeys(in: body)
        isCheckingChamferReferenceFaces = true
        chamferReferenceTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let faces = try await geometry.chamferReferenceFaces(on: body.scene.solid, edges: edges)
                try Task.checkCancellation()
                chamferReferenceFaceOrdinals = faces
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                chamferReferenceIssue = error.localizedDescription
            }
            isCheckingChamferReferenceFaces = false
            chamferReferenceTask = nil
            if isPickingModelPlaneFace { viewportGeneration = UUID() }
        }
    }

    var canPickSweepEndFaceInViewport: Bool {
        guard let command, command.isToFace, canPickModelPlaneFace else { return false }
        let visible = Set(part.package.manifest.bodies.filter(\.visible).map(\.id))
        return sweepEndFaceBodies(for: command).contains {
            visible.contains($0.id) || (command.hole != nil && $0.version == command.target)
        }
    }

    func toggleModelPlaneFacePicking() {
        if let command, command.kind == .transform, command.alignsReferences {
            toggleAlignmentReferencePicking(alignmentReferencePick ?? .moving)
            return
        }
        if isPickingModelPlaneFace {
            if command?.kind == .draft, isWorking, !isPreviewing { cancelLoad(keepingPreview: true) }
            if stopModelPlacement() { previewCommand() }
        } else if canPickModelPlaneFace, command?.isToFace != true || canPickSweepEndFaceInViewport {
            let resumePreview = preview != nil || isPreviewing || (command?.hole != nil && automaticPreview)
            if command?.hole != nil {
                _ = stopModelPlacement()
                cancelHolePointPlacement()
                if isPreviewing { cancelLoad(keepingPreview: true) }
                viewportGeneration = UUID()
            } else {
                showCommandInputs()
            }
            bodyPickRole = nil
            isPickingModelPlaneFace = true
            resumesPreviewAfterPlacement = resumePreview
        }
    }

    func setTransformMode(_ mode: ModelCommand.TransformMode) {
        guard let command, command.kind == .transform, command.transformMode != mode else { return }
        if alignmentReferencePick != nil { _ = stopModelPlacement() }
        let available = authoringPart.bodies(before: command.id)
        let current = available.first { $0.version == command.target }
        let substitute = mode == .axes || current.map({ supportsAlignment(mode, on: $0.scene.mesh) }) == true
            ? nil : available.first { supportsAlignment(mode, on: $0.scene.mesh) }?.version
        changeCommand {
            $0.transformMode = mode
            $0.alignmentMovingReference = nil
            $0.alignmentFixedReference = nil
            if let substitute { $0.target = substitute }
        }
    }

    private func supportsAlignment(_ mode: ModelCommand.TransformMode, on mesh: DisplayMesh) -> Bool {
        switch mode {
        case .axes: return true
        case .faces: return mesh.planarFaceKeys.contains { mesh.faceReferences[$0] != nil }
        case .circularEdges: return mesh.circularEdges.contains { mesh.edgeReferences[$0.key] != nil }
        }
    }

    private func circularAlignmentEdge(_ key: String, in mesh: DisplayMesh) -> DisplayMesh.CircularEdge? {
        let reference = mesh.preferredEdgeReference(key)
        return mesh.circularEdges.first { mesh.edgeReferences[$0.key] == reference }
    }

    func alignmentReferenceLabel(_ input: FeatureInput) -> String {
        guard case .edge(let version, let key) = input else { return modelPlaneLabel(input) }
        let name = bodyDisplayNames.label(for: version.bodyId)
        guard let mesh = part.versions[version]?.scene.mesh, let edge = circularAlignmentEdge(key, in: mesh) else {
            return "\(name) · Unavailable rim"
        }
        return "\(name) · Edge \(edge.key) · Ø \(Dimensions.format(2 * edge.radius, unit: unit)) \(unit.rawValue)"
    }

    func alignmentBodies(for role: ModelCommand.AlignmentRole, command: ModelCommand) -> [EvaluatedBody] {
        authoringPart.bodies(before: command.id).filter { body in
            let belongs = role == .moving ? body.version == command.target : body.id != command.target?.bodyId
            return belongs && supportsAlignment(command.transformMode, on: body.scene.mesh)
        }
    }

    var circularAlignmentPickKeys: Set<String>? {
        guard isPickingModelPlaneFace, let role = alignmentReferencePick,
              let command, command.transformMode == .circularEdges else { return nil }
        return Set(alignmentBodies(for: role, command: command).flatMap { body in
            let mesh = body.scene.mesh
            return mesh.circularEdges.compactMap { mesh.edgeReferences[$0.key] }
        })
    }

    var circularAlignmentGuides: [CircularAlignmentGuide] {
        guard showsModelInputs, let command, command.transformMode == .circularEdges else { return [] }
        let displayed = visibleGeometry
        return ModelCommand.AlignmentRole.allCases.compactMap { role in
            guard let selection = command.alignmentSelection(command.alignmentReference(for: role)),
                  let mesh = displayed.first(where: { $0.version == selection.body })?.scene.mesh,
                  let edge = circularAlignmentEdge(selection.key, in: mesh) else { return nil }
            return CircularAlignmentGuide(role: role, center: mesh.worldPoint(edge.center), normal: edge.normal,
                                          radius: edge.radius)
        }
    }

    func canPickAlignmentReferenceInViewport(_ role: ModelCommand.AlignmentRole) -> Bool {
        guard canPickModelPlaneFace, let command, command.kind == .transform, command.alignsReferences else { return false }
        let visible = Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
        return alignmentBodies(for: role, command: command).contains { visible.contains($0.id) }
    }

    func isPickingAlignmentReference(_ role: ModelCommand.AlignmentRole) -> Bool {
        isPickingModelPlaneFace && alignmentReferencePick == role
    }

    var alignmentReferencePickPrompt: String? {
        guard isPickingModelPlaneFace, let role = alignmentReferencePick, let command else { return nil }
        let reference = command.transformMode == .circularEdges ? "circular rim" : "planar face"
        return role == .moving ? "Click a \(reference) on the body to move." : "Click a \(reference) on another body."
    }

    func toggleAlignmentReferencePicking(_ role: ModelCommand.AlignmentRole) {
        if isPickingAlignmentReference(role) {
            if stopModelPlacement() { previewCommand() }
        } else if canPickAlignmentReferenceInViewport(role) {
            let resumePreview = resumesPreviewAfterPlacement || preview != nil || isPreviewing
            showCommandInputs()
            bodyPickRole = nil
            alignmentReferencePick = role
            isPickingModelPlaneFace = true
            resumesPreviewAfterPlacement = resumePreview
        }
    }

    func setAlignmentReference(_ key: String, on version: BodyVersion, role: ModelCommand.AlignmentRole) {
        guard canPickModelPlaneFace, let command, command.kind == .transform, command.alignsReferences,
              let body = alignmentBodies(for: role, command: command).first(where: { $0.version == version }) else { return }
        let reference: FeatureInput
        if command.transformMode == .circularEdges {
            let mesh = body.scene.mesh
            guard let edge = circularAlignmentEdge(key, in: mesh), let stableKey = mesh.edgeReferences[edge.key] else { return }
            reference = .edge(version, stableKey)
        } else {
            guard let stableKey = modelPlaneFaceKey(key, on: body) else { return }
            reference = .face(version, stableKey)
        }
        let resumePreview = stopModelPlacement()
        changeCommand { draft in
            switch role {
            case .moving: draft.alignmentMovingReference = reference
            case .fixed: draft.alignmentFixedReference = reference
            }
        }
        if resumePreview { previewCommand() }
    }

    func setModelPlaneDatum(_ plane: DatumPlane) {
        guard let command, command.kind.usesSolidPlane || command.kind == .bodyPattern,
              !isWorking || isPreviewing, confirmation == nil else { return }
        let resumePreview = stopModelPlacement()
        changeCommand {
            if command.kind == .bodyPattern {
                $0.patternPlane = plane
                $0.patternFace = nil
                $0.patternFaceFrame = nil
                $0.authoredPatternFaceFrame = nil
            } else {
                $0.solidPlane = .datum(plane)
            }
        }
        if resumePreview { previewCommand() }
    }

    func setModelPlaneFace(_ version: BodyVersion, key: String) {
        guard let command, command.kind.usesSolidPlane, canPickModelPlaneFace,
              let body = authoringPart.bodies(before: command.id).first(where: { $0.version == version }),
              let reference = modelPlaneFaceKey(key, on: body) else { return }
        let resumePreview = stopModelPlacement()
        changeCommand { $0.solidPlane = .face(version, reference) }
        if resumePreview { previewCommand() }
    }

    @discardableResult
    func setBodyPatternFace(_ version: BodyVersion, key: String, preserving frame: SketchFrame? = nil) -> Task<Void, Never>? {
        guard let command, command.kind == .bodyPattern, canPickModelPlaneFace,
              let body = authoringPart.bodies(before: command.id).first(where: { $0.version == version }),
              let key = modelPlaneFaceKey(key, on: body) else { return nil }
        if !isPickingModelPlaneFace { toggleModelPlaneFacePicking() }
        guard isPickingModelPlaneFace else { return nil }
        let support = FeatureInput.face(version, key)
        let previous = frame ?? (command.patternFace == support ? command.authoredPatternFaceFrame : nil)
        var resolved: SketchFrame?
        let lookup = run { document in
            let placement = try await document.geometry.patternFaceFrame(of: key, on: body.scene.solid, preserving: previous)
            try Task.checkCancellation()
            resolved = placement
        }
        let request = revision
        return Task { [weak self] in
            await lookup.value
            guard let self, self.revision == request, self.command?.id == command.id,
                  self.isPickingModelPlaneFace, let resolved else { return }
            let resumePreview = self.stopModelPlacement()
            self.changeCommand {
                $0.patternFace = support
                $0.patternFaceFrame = resolved
                $0.authoredPatternFaceFrame = previous ?? resolved
            }
            if resumePreview { self.previewCommand() }
        }
    }

    func setDraftNeutral(_ reference: String, choosing: Bool = true) {
        guard let command, command.kind == .draft, canPickModelPlaneFace, let target = command.target,
              let body = authoringPart.bodies(before: command.id).first(where: { $0.version == target }),
              let key = modelPlaneFaceKey(reference, on: body) else { return }
        if choosing && !isPickingModelPlaneFace { toggleModelPlaneFacePicking() }
        guard !choosing || isPickingModelPlaneFace else { return }
        var choices: [String]?
        let lookup = run { document in
            let ordinals = try await document.geometry.draftWallOrdinals(of: body.scene.solid, neutral: key)
            try Task.checkCancellation()
            choices = ordinals.sorted().compactMap { body.scene.mesh.faceReferences[$0] }
        }
        let request = revision
        Task { [weak self] in
            await lookup.value
            guard let self, self.revision == request, self.command?.id == command.id,
                  self.command?.target == target, !choosing || self.isPickingModelPlaneFace, let choices else { return }
            if choosing {
                let resumePreview = self.stopModelPlacement()
                self.changeCommand {
                    $0.draftNeutral = key
                    $0.draftWallChoices = choices
                    $0.draftWalls.removeAll { $0 == key }
                }
                if resumePreview { self.previewCommand() }
            } else {
                self.command?.draftWallChoices = choices
            }
        }
    }

    func toggleDraftWallPicking() {
        if isPickingDraftWalls {
            if stopModelPlacement() { previewCommand() }
        } else if let command, command.kind == .draft, !command.draftWallChoices.isEmpty,
                  confirmation == nil, !fileFinalizing, !isWorking || isPreviewing {
            let resumePreview = resumesPreviewAfterPlacement || preview != nil || isPreviewing
            showCommandInputs()
            bodyPickRole = nil
            draftWallPickSnapshot = command.draftWalls
            resumesPreviewAfterPlacement = resumePreview
        }
    }

    func toggleDraftWall(_ key: String) {
        guard let command, command.kind == .draft,
              command.draftWalls.contains(key) || command.draftWallChoices.contains(key) else { return }
        changeCommand {
            if let index = $0.draftWalls.firstIndex(of: key) { $0.draftWalls.remove(at: index) }
            else { $0.draftWalls.append(key) }
        }
    }

    func setShellOpening(_ reference: String?) {
        guard let command, command.kind == .shell, let target = command.target,
              let reference, let key = shellOpeningKey(reference, on: target), canPickModelPlaneFace else { return }
        let resumePreview = stopModelPlacement()
        changeCommand { $0.shellOpening = key }
        if resumePreview { previewCommand() }
    }

    func setSweepEndFace(_ version: BodyVersion, key: String) {
        guard let command, command.isToFace, canPickModelPlaneFace,
              let body = authoringPart.bodies(before: command.id).first(where: { $0.version == version }),
              let reference = modelPlaneFaceKey(key, on: body) else { return }
        let chosen = FeatureInput.face(version, reference)
        if let hole = command.hole, let entry = displayedSupport(hole.support), entry == displayedSupport(chosen) {
            let issue = ModelInputError("Choose an end face beyond the hole entry.", fields: .endFace)
            inputIssue = issue
            error = issue.message
            return
        }
        let resumePreview = stopModelPlacement()
        changeCommand { $0.endFace = chosen }
        if resumePreview { previewCommand() }
    }

    private func centeredSplitOffset(_ target: BodyVersion?, on plane: DatumPlane) -> Double? {
        guard let target, let bounds = part.versions[target]?.scene.properties else { return nil }
        let center = (bounds.minimum + bounds.maximum) * 0.5
        let offset = simd_dot(center, SketchFrame(plane).normal)
        return BodySplitParameters.offsetRange.contains(offset) ? offset : nil
    }

    private var splitPlaneCenterOffset: Double? {
        guard canPickModelPlaneFace, let command, command.kind == .bodySplit,
              let datum = command.solidPlaneDatum else { return nil }
        return centeredSplitOffset(command.target, on: datum)
    }

    var canCenterSplitPlane: Bool { splitPlaneCenterOffset != nil }

    func centerSplitPlane() {
        guard let offset = splitPlaneCenterOffset, let command,
              let input = ModelNumericInput(.amount, for: command, sketchSpace: .datum) else { return }
        let resumePreview = stopModelPlacement()
        changeCommand { input.setExact(offset, unit: unit, in: &$0) }
        if resumePreview { previewCommand() }
    }

    private func stopModelPlacement() -> Bool {
        guard hasActiveModelPlacement else { return false }
        let resumePreview = resumesPreviewAfterPlacement
        cancelHolePointPlacement()
        isPickingPatternCenter = false
        isPickingModelPlaneFace = false
        isPickingRevolveAxisEdge = false
        profileContourPickSnapshot = nil
        alignmentReferencePick = nil
        draftWallPickSnapshot = nil
        holePatternPick = nil
        holeOmissionSnapshot = nil
        booleanToolPickSnapshot = nil
        resumesPreviewAfterPlacement = false
        if inputIssue == nil { error = nil }
        viewportGeneration = UUID()
        return resumePreview
    }

    private func sketchPatternSnapPoints(in draft: SketchDraft) -> [Point2] {
        [.zero] + draft.entities.flatMap {
            $0.pointHandles.filter { $0.reference.role != .control1 && $0.reference.role != .control2 }.map(\.position)
        }
    }

    func pickPatternCenter(at cursor: CGPoint, size: CGSize, matrix: simd_float4x4, pane: CGRect,
                           section: ViewportSection?, generation: UUID) {
        guard generation == viewportGeneration, isPickingPatternCenter, pane.contains(cursor),
              let plane = patternCenterPlane else { return }
        let frame = plane.frame
        let projected = camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor, size: size, matrix: matrix)
        let projectionError = "Rotate the view to face the \(plane.label), then pick the center."
        let snapPoints: [Point2]
        switch plane {
        case .datum, .face:
            guard projected != nil else { error = projectionError; return }
            snapPoints = [.zero]
        case .sketch(let draft, _, _):
            snapPoints = sketchPatternSnapPoints(in: draft)
        }
        let snap = snapPoints.compactMap { local -> (Point2, CGFloat)? in
            let world = frame.world(local)
            if let section, !section.retains(world, relativeTo: .zero) { return nil }
            guard let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
            let distance = hypot(point.x - cursor.x, point.y - cursor.y)
            return distance <= 8 ? (local, distance) : nil
        }.min { $0.1 < $1.1 }
        let center: Point2
        if let snap {
            center = snap.0
        } else {
            guard let world = projected else {
                error = projectionError
                return
            }
            if let section, !section.retains(world, relativeTo: .zero) {
                error = "Pick a center on the visible side of the section."
                return
            }
            let offset = world - frame.origin
            center = Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
        }
        let limit = plane.coordinateSpace.coordinateLimit
        guard abs(center.x) <= limit, abs(center.y) <= limit else {
            error = "The center is outside the \(plane.label) coordinate range."
            return
        }
        let resumePreview = stopModelPlacement()
        error = nil
        changeCommand {
            $0.circularCenterX = $0.exactDimensionText(center.x, for: .patternCenterX, unit: unit)
            $0.circularCenterY = $0.exactDimensionText(center.y, for: .patternCenterY, unit: unit)
        }
        if resumePreview { previewCommand() }
    }

    func showCommandInputs() {
        guard command != nil, confirmation == nil, !isWorking || isPreviewing else { return }
        cancelHolePointPlacement()
        clearEdgeInspection()
        automaticPreview = false
        if isPreviewing { cancelLoad() }
        settledPreview = nil
        isPickingPatternCenter = false
        isPickingModelPlaneFace = false
        isPickingRevolveAxisEdge = false
        profileContourPickSnapshot = nil
        alignmentReferencePick = nil
        draftWallPickSnapshot = nil
        holePatternPick = nil
        holeOmissionSnapshot = nil
        booleanToolPickSnapshot = nil
        resumesPreviewAfterPlacement = false
        if inputIssue == nil { error = nil }
        profileIssues = []
        viewportGeneration = UUID()
    }

    private func requestPreview(_ command: ModelCommand, delay: Duration = .zero, liveUpdate: Bool = false) {
        guard !hasActiveModelPlacement, !isPlacingHolePoint, !isCheckingVariableFilletEndpoints else { return }
        previewMatchesInputs = false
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
        clearEdgeInspection()
        if bodyPickRole != nil {
            bodyPickRole = nil
            viewportGeneration = UUID()
        }
        queuePreview(.feature(feature), delay: delay, allowsTransientResult: liveUpdate)
    }

    private func queuePreview(_ input: PreviewInput, delay: Duration, allowsTransientResult: Bool = false) {
        if !isPreviewing { run(previewing: true) { try await $0.evaluatePendingPreviews() } }
        pendingPreview = PreviewRequest(input: input, earliest: .now.advanced(by: delay),
                                        allowsTransientResult: allowsTransientResult)
    }

    private func validateSelection(for command: ModelCommand, feature: Feature) throws {
        let profilePattern: CutPattern? = switch feature.parameters {
        case .extrude(let parameters): parameters.pattern
        case .revolve(let parameters): parameters.pattern
        default: nil
        }
        if case .circular(let pattern)? = profilePattern,
           let profile = command.profile, let sketch = part.sketches[profile] {
            try pattern.validateCenter(in: sketch.solution.sketch.coordinateSpace)
        }
        let available = command.needsTarget || command.isToFace ? authoringPart.bodies(before: command.id) : []
        for (index, input) in feature.inputs.enumerated() {
            switch input {
            case .profile(let profile) where part.sketches[profile] == nil:
                if command.kind == .sweep && index == 1 {
                    throw ModelInputError("Choose an available sweep path sketch.", fields: .path)
                }
                if command.usesHoleSketchCenters {
                    throw ModelInputError("Choose an available layout sketch.", fields: .profile)
                }
                throw ModelInputError("Select an available sketch profile.", fields: .profile)
            case .target(let target) where !available.contains(where: { $0.version == target }):
                throw ModelInputError("Select an available target body.", fields: .target)
            case .tool(let tool) where !available.contains(where: { $0.version == tool }):
                let label = bodyDisplayNames.label(for: tool.bodyId)
                throw ModelInputError("Replace Tool \(index), \(label), or remove it from the Boolean.",
                                      fields: [.tool], subshapeKey: tool.bodyId.description)
            case .edge(let version, _) where command.kind == .revolve:
                guard commandBodies(for: command).contains(where: { $0.version == version }) else {
                    throw ModelInputError("Replace the unavailable reference edge.", fields: .axis)
                }
            case .edge(let version, let key) where command.kind == .transform && command.transformMode == .circularEdges:
                let role: ModelCommand.AlignmentRole = index == 1 ? .moving : .fixed
                guard let body = alignmentBodies(for: role, command: command).first(where: { $0.version == version }),
                      circularAlignmentEdge(key, in: body.scene.mesh) != nil else {
                    let title = role.title(for: command.transformMode).lowercased()
                    throw ModelInputError("Replace the unavailable \(title).", fields: role.inputField(for: command.transformMode))
                }
            case .edge(let target, let edge):
                guard let mesh = part.versions[target]?.scene.mesh,
                      mesh.edgeReferences.values.contains(mesh.preferredEdgeReference(edge)) else {
                    throw ModelInputError("Replace the missing edge in the selection.", fields: .edges)
                }
            case .face(let version, let key) where command.kind.usesSolidPlane || command.kind == .bodyPattern:
                guard let body = available.first(where: { $0.version == version }),
                      modelPlaneFaceKey(key, on: body) != nil else {
                    throw ModelInputError("Choose a datum or replace the unavailable planar face.", fields: .support)
                }
            case .face(let version, let key) where command.isToFace && (command.hole == nil || index == 2):
                guard let body = available.first(where: { $0.version == version }),
                      modelPlaneFaceKey(key, on: body) != nil else {
                    throw ModelInputError("Replace the unavailable end face.", fields: command.endFaceField)
                }
            case .face(let version, let key) where command.kind == .shell:
                guard version == command.target, shellOpeningKey(key, on: version) != nil else {
                    throw ModelInputError("Choose an eligible planar opening on the target body.", fields: .support)
                }
            case .face(let version, let key) where command.kind == .draft:
                if key == command.draftNeutral {
                    guard let body = available.first(where: { $0.version == version }),
                          version == command.target, modelPlaneFaceKey(key, on: body) != nil else {
                        throw ModelInputError("Replace the unavailable neutral face.", fields: .support)
                    }
                } else if version != command.target || !command.draftWallChoices.contains(key) {
                    throw ModelInputError("Remove unavailable walls and select walls that meet the neutral face.", fields: .faces)
                }
            default:
                break
            }
        }
        if command.kind == .revolve, command.revolveAxisSource == .constructionLine,
           !axes(in: command.profile).contains(where: { $0.id == command.axis }) {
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
                let candidate: PartHistory.Candidate
                switch request.input {
                case .feature(let feature):
                    candidate = try await prepareCandidate(for: feature)
                case .parameters(let manifest):
                    candidate = try await prepareParameterCandidate(manifest)
                }
                if let newer = pendingPreview {
                    // Keep scrubbing responsive without replacing the fallback preview.
                    guard request.allowsTransientResult, newer.allowsTransientResult else { continue }
                    transientPreview = candidate
                } else {
                    if case .parameters(let manifest) = request.input { parameterPreviewManifest = manifest }
                    previewMatchesInputs = true
                    settledPreview = candidate
                    transientPreview = nil
                }
                profileIssues = []
                viewportGeneration = UUID()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if pendingPreview != nil { continue }
                transientPreview = nil
                viewportGeneration = UUID()
                if case .feature(let feature) = request.input, let failure = error as? GeometryFailure {
                    var key: String?
                    if failure.fields.contains(.edges), let index = failure.inputIndex {
                        let selectedEdges = feature.inputs.compactMap { input -> String? in
                            if case .edge(_, let key) = input { return key }
                            return nil
                        }
                        if selectedEdges.indices.contains(index) { key = selectedEdges[index] }
                    } else if failure.fields.contains(.path), let index = failure.inputIndex,
                              case .sweep(let parameters) = feature.parameters, parameters.pathEntityIds.indices.contains(index) {
                        key = parameters.pathEntityIds[index].description
                    } else if case .hole(let parameters) = feature.parameters, let centers = parameters.sketchCenters {
                        if let entity = failure.affectedSketchEntities.first {
                            key = entity
                        } else if failure.fields.contains(.endFace), let index = failure.inputIndex, centers.indices.contains(index) {
                            key = centers[index].description
                        }
                    } else if feature.parameters.isLoft,
                              (failure.fields.contains(.profile) || failure.fields.contains(.amount)),
                              let index = failure.inputIndex, feature.inputs.indices.contains(index),
                              case .profile(let sketch) = feature.inputs[index] {
                        key = sketch.description
                    }
                    inputIssue = ModelInputError(failure.message, fields: failure.fields, subshapeKey: key,
                                                 missingTangentEdges: failure.missingTangentEdges)
                } else if case .feature = request.input, preview != nil {
                    inputIssue = ModelInputError(error.localizedDescription)
                }
                throw error
            }
        }
    }

    var canEditCommandProfile: Bool { commandProfile != nil }

    private var commandProfile: Feature? {
        guard featureInsertion == nil, let command else { return nil }
        let source: CADID? = if command.usesHoleSketchCenters { command.hole?.layoutSketch }
            else if command.kind.usesProfile { command.editingProfile }
            else { nil }
        guard let profile = source, part.sketches[profile] != nil else { return nil }
        return part.package.manifest.features.prefix { $0.id != command.id }.first { $0.id == profile }
    }

    func editCommandProfile() {
        guard !isWorking, !fileFinalizing, confirmation == nil, let command, let feature = commandProfile,
              case .sketch(let parameters) = feature.parameters, let support = feature.inputs.first else { return }
        let repair = ProfileRepair(command: command, selectedFeature: selectedFeature, selectedBody: selectedBody,
                                   picks: picks, error: error, inputIssue: inputIssue, entities: profileIssues,
                                   automaticPreview: automaticPreview, resumesPreview: canApplyPreview)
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
        if repaired, var draft = command, draft.kind == .sweep, draft.sweep.routeIssue != nil {
            updateSweepRoute(&draft, startingAt: draft.sweep.pathEntities.first)
            command = draft
        }
        if !repaired {
            picks = repair.picks
            error = repair.error
            inputIssue = repair.inputIssue
            profileIssues = repair.entities
            automaticPreview = repair.automaticPreview
        }
        viewportGeneration = UUID()
        if !repaired && repair.resumesPreview { requestPreview(repair.command) }
    }

    func applyPreview() {
        guard canApplyPreview, let candidate = preview else { return }
        if featureInsertion != nil || !candidate.downstreamProblems.isEmpty { review(candidate) }
        else { commit(candidate) }
    }

    private func review(_ candidate: PartHistory.Candidate) {
        var saved = camera
        saved.projection = camera.projection
        reviewCamera = saved
        reviewView = .proposed
        confirmation = candidate
        if featureInsertion != nil, command != nil {
            stopCameraTurn()
            cancelProjectionTransition()
            camera = saved
            var bounds = ViewBounds()
            for body in part.visibleBodies + candidate.result.visibleBodies { bounds.include(body.scene.properties) }
            if let minimum = bounds.minimum, let maximum = bounds.maximum {
                camera.fit(minimum: minimum, maximum: maximum)
            }
        }
        viewportGeneration = UUID()
    }

    var canInsertBeforeSelectedFeature: Bool { !editing && selectedRecord != nil }

    func beginFeatureInsertion() {
        guard canInsertBeforeSelectedFeature, let anchor = selectedFeature,
              let prefix = part.historyPrefix(before: anchor) else { return }
        finishMeasurement()
        exitBodyIsolation()
        saveViewForEditing()
        featureInsertion = FeatureInsertionDraft(anchor: anchor, prefix: prefix)
        picks = []
        selectedFeature = nil
        selectedBody = nil
        error = nil
        fit()
        viewportGeneration = UUID()
    }

    func setInsertionContinuesBody(_ enabled: Bool) {
        guard canStartFeature else { return }
        featureInsertion?.continuingBody = enabled
    }

    var canMoveSelectedFeature: Bool {
        guard !editing, let id = selectedFeature,
              let bounds = part.package.manifest.featureMoveBounds(for: id) else { return false }
        return bounds.allowed.lowerBound < bounds.allowed.upperBound
    }

    func beginFeatureMove() {
        guard canMoveSelectedFeature, let id = selectedFeature,
              let bounds = part.package.manifest.featureMoveBounds(for: id) else { return }
        finishMeasurement()
        error = nil
        featureMove = FeatureMoveDraft(featureID: id, bounds: bounds)
        viewportGeneration = UUID()
    }

    func setFeatureMoveDestination(_ index: Int?) {
        guard !isWorking, confirmation == nil, let move = featureMove else { return }
        guard index.map({ move.bounds.allowed.contains($0) && $0 != move.bounds.currentIndex }) ?? true else { return }
        featureMove?.destination = index
        error = nil
    }

    func previewFeatureMove() {
        guard !isWorking, confirmation == nil, let move = featureMove, let destination = move.destination else { return }
        run(previewing: true) { document in
            let candidate = try await document.history.prepareMove(move.featureID, to: destination)
            try Task.checkCancellation()
            document.review(candidate)
        }
    }

    var canReturnToEditorFromReview: Bool {
        confirmation != nil && (sketch != nil || command != nil || isEditingParameters || featureMove != nil) && !fileFinalizing
    }

    func returnToEditorFromReview() {
        guard canReturnToEditorFromReview, let candidate = confirmation else { return }
        restoreReviewCamera()
        if sketch != nil {
            inspectingSolidDuringSketch = false
        } else if featureMove == nil {
            // Save a Copy can rebind the review and clear the older preview.
            previewMatchesInputs = true
            settledPreview = candidate
        }
        confirmation = nil
        viewportGeneration = UUID()
    }

    private func restoreReviewCamera() {
        guard let reviewCamera else { return }
        stopCameraTurn()
        cancelProjectionTransition()
        camera = reviewCamera
        self.reviewCamera = nil
    }

    func setReviewView(_ view: ReviewView) {
        guard confirmation != nil || (isEditingParameters && preview != nil), reviewView != view else { return }
        reviewView = view
        viewportGeneration = UUID()
    }

    func canFitContinuation(section: ViewportSection? = nil) -> Bool {
        continuationBodies.contains { section?.retainsAny(of: $0.scene.properties) ?? true }
    }

    func fitContinuation(section: ViewportSection? = nil) {
        var bounds = ViewBounds()
        for body in continuationBodies { bounds.include(body, in: section, caps: []) }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraTurn()
        camera.fit(minimum: minimum, maximum: maximum)
    }

    private var continuationBodies: [EvaluatedBody] {
        guard let confirmation, let id = confirmation.insertionContinuation else { return [] }
        return reviewBodies(for: id, in: part) + reviewBodies(for: id, in: confirmation.result)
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
            case .target(let version), .tool(let version), .face(let version, _), .vertex(let version, _),
                    .projectedEdge(let version, _, _):
                return version.bodyId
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
            if sketchPattern?.pickingCenter == true {
                toggleSketchPatternCenterPicking()
                return
            }
            if sketchPattern != nil {
                cancelSketchPattern()
                return
            }
            if sketchMove != nil {
                cancelSketchMove()
                return
            }
            if sketchPaste != nil {
                cancelSketchPaste()
                return
            }
            if sketchEdgeProjection != nil {
                cancelSketchProjection()
                return
            }
            if sketchMirror != nil {
                cancelSketchMirror()
                return
            }
            if sketchOutline != nil {
                cancelSketchOutline()
                return
            }
            if sketchFillet != nil {
                cancelSketchFillet()
                return
            }
            if faceRepair != nil {
                cancelFaceRepair()
                return
            }
            if let pick = holePatternPick {
                toggleHolePatternPick(pick)
                return
            }
            if let snapshot = holeOmissionSnapshot {
                changeCommand { $0.hole?.omittedPositions = snapshot }
                if stopModelPlacement() { previewCommand() }
                return
            }
            if let snapshot = draftWallPickSnapshot {
                changeCommand { $0.draftWalls = snapshot }
                if stopModelPlacement() { previewCommand() }
                return
            }
            if let snapshot = profileContourPickSnapshot {
                changeCommand { $0.profileCurveIDs = snapshot }
                if stopModelPlacement() { previewCommand() }
                return
            }
            if let snapshot = booleanToolPickSnapshot {
                changeCommand { $0.booleanTools = snapshot }
                if stopModelPlacement() { previewCommand() }
                return
            }
            if isPickingPatternCenter || isPickingModelPlaneFace || isPickingRevolveAxisEdge {
                if isPickingModelPlaneFace, command?.kind == .bodyPattern || command?.kind == .draft, isWorking, !isPreviewing {
                    cancelLoad(keepingPreview: true)
                }
                if stopModelPlacement() { previewCommand() }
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
        if isRebuildingSketch {
            if isWorking { cancelLoad() }
            if let solvingSketchGesture { canceledSketchGestures.insert(solvingSketchGesture) }
            canceledSketchGestures.formUnion(pendingSketchEdits.compactMap(\.gesture))
            retireSketchSolves()
            sketchTools.cancelGesture()
            sketchDraftRestore = UUID()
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
        restoreReviewCamera()
        closeEditor(restoringSketchSelection: sketch != nil || isChoosingSketchPlane || pathPlane != nil
                    || midplane != nil || angledPlane != nil || vertexPlane != nil || featureInsertion != nil)
        error = nil
    }

    func undo() {
        guard canUndo else { return }
        if let session = sketch {
            let previous = sketchHistory.undo(from: session)
            restoreSketch(previous)
            return
        }
        history.undo()
        refresh()
    }

    func redo() {
        guard canRedo else { return }
        if let session = sketch {
            let next = sketchHistory.redo(from: session)
            restoreSketch(next)
            return
        }
        history.redo()
        refresh()
    }

    private func restoreSketch(_ session: SketchSession?) {
        guard let session else { return }
        sketchTools.choose(sketchTools.tool)
        sketchTools.dimensionRequest = nil
        sketchTools.clearSelection()
        sketchEditFeedback = SketchEditFeedback()
        profileIssues = []
        error = nil
        sketch = session
        sketchDraftRestore = UUID()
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
        guard authoringPart.active[id] != nil else { return }
        if measurementMode == .clearance {
            setClearanceBodies(ClearanceBodyPair(first: id))
            return
        }
        picks = []
        selectedFeature = nil
        selectedBody = id
    }

    func selectFeature(_ id: CADID) {
        guard authoringPart.package.manifest.features.contains(where: { $0.id == id }) else { return }
        picks = []
        selectedBody = nil
        selectedFeature = id
    }

    func canPickBody(for role: ModelCommand.BodyRole) -> Bool {
        guard let command, command.accepts(role), confirmation == nil, !isWorking || isPreviewing else { return false }
        let visible = Set(part.package.manifest.bodies.filter(\.visible).map(\.id))
        return commandBodies(for: command).contains {
            visible.contains($0.id) && (role != .tool || $0.id != command.target?.bodyId)
        }
    }

    func commandBodies(for command: ModelCommand) -> [EvaluatedBody] {
        let bodies = authoringPart.bodies(before: command.id)
        return command.kind == .shell ? bodies.filter { canShell($0.version) } : bodies
    }

    func booleanToolChoices(for command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        let assigned = Set(command.booleanTools.enumerated().compactMap { position, tool in
            position == index ? nil : tool.bodyId
        })
        return commandBodies(for: command).filter { body in
            body.id != command.target?.bodyId && !assigned.contains(body.id)
        }
    }

    func setBooleanTool(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.kind == .boolean, confirmation == nil, !isWorking || isPreviewing else { return }
        if let index {
            guard command.booleanTools.indices.contains(index) else { return }
        } else {
            guard version != nil, command.booleanTools.count < Feature.booleanToolLimit else { return }
        }
        if let version, !booleanToolChoices(for: command, replacing: index).contains(where: { $0.version == version }) {
            let issue = ModelInputError("Choose an available body other than the target or an included tool.", fields: .tool)
            inputIssue = issue
            error = issue.message
            return
        }
        changeCommand { value in
            if let index {
                if let version { value.booleanTools[index] = version }
                else { value.booleanTools.remove(at: index) }
            } else if let version {
                value.booleanTools.append(version)
            }
        }
    }

    func toggleBooleanToolPicking() {
        if isPickingBooleanTools {
            if stopModelPlacement() { previewCommand() }
            return
        }
        guard let command, canPickBody(for: .tool), !fileFinalizing else { return }
        let resumePreview = preview != nil || isPreviewing
        if isPreviewing { cancelLoad(keepingPreview: true) }
        bodyPickRole = nil
        booleanToolPickSnapshot = command.booleanTools
        resumesPreviewAfterPlacement = resumePreview
        viewportGeneration = UUID()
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
        if command.kind == .shell, let version, !commandBodies(for: command).contains(where: { $0.version == version }) {
            let issue = ModelInputError("Select a body with a persistent planar face.", fields: .target)
            inputIssue = issue
            error = issue.message
            return
        }
        if role == .tool, let version, version.bodyId == command.target?.bodyId {
            let issue = ModelInputError("Choose a different body as the tool.", fields: .tool)
            inputIssue = issue
            error = issue.message
            return
        }
        if role == .tool, let version, command.booleanTools.dropFirst().contains(where: { $0.bodyId == version.bodyId }) {
            let issue = ModelInputError("This body is already included as a tool.", fields: .tool)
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
                if value.kind == .shell { value.shellOpening = defaultShellOpening(for: version) }
                if value.kind == .draft {
                    value.draftNeutral = nil
                    value.draftWalls = []
                    value.draftWallChoices = []
                }
                if value.kind == .transform {
                    value.alignmentMovingReference = nil
                    if value.alignmentSelection(value.alignmentFixedReference)?.body.bodyId == version?.bodyId {
                        value.alignmentFixedReference = nil
                    }
                }
                if value.kind == .chamfer { value.chamferReferenceFace = nil }
                if !editingFinish { value.edgeSlots.removeAll() }
                value.replacingEdgeIndex = edgeTarget(for: value).flatMap { value.missingEdgeIndices(in: $0).first }
                if let version { value.booleanTools.removeAll { $0.bodyId == version.bodyId } }
            case .tool:
                value.tool = version
            }
        }
    }

    func edgeTarget(for command: ModelCommand) -> EvaluatedBody? {
        guard command.kind.usesEdges, let version = command.target else { return nil }
        return authoringPart.bodies(before: command.id).first { $0.version == version }
    }

    var missingTangentEdgeCount: Int { tangentEdgeAdditions.count }

    private var tangentEdgeAdditions: [ModelCommand.EdgeSlot] {
        guard !isWorking, !fileFinalizing, confirmation == nil, let command, let body = edgeTarget(for: command),
              let missing = inputIssue?.missingTangentEdges, !missing.isEmpty,
              command.missingEdgeIndices(in: body).isEmpty else { return [] }
        let mesh = body.scene.mesh
        let missingKeys = Set(missing.map(mesh.preferredEdgeReference))
        let selected = Set(command.resolvedEdgeKeys(in: body).map(mesh.preferredEdgeReference))
        guard selected.isDisjoint(with: missingKeys) else { return [] }
        let additions = mesh.edges.compactMap { mesh.edgeReferences[$0.key] }.filter(missingKeys.contains)
        guard additions.count == missingKeys.count, missingKeys.count == missing.count else { return [] }
        return additions.map { ModelCommand.EdgeSlot(body: body.version, key: $0) }
    }

    func addMissingTangentEdges() {
        let additions = tangentEdgeAdditions
        guard !additions.isEmpty else { return }
        changeCommand { $0.edgeSlots.append(contentsOf: additions) }
    }

    func inspectCommandEdge(_ key: String, generation: UUID) {
        guard generation == viewportGeneration, canPickInViewport, bodyPickRole == nil, !fileFinalizing,
              let command, let body = edgeTarget(for: command),
              let ordinal = body.scene.mesh.edgeReferences.first(where: { $0.value == key })?.key else { return }
        let pick = Pick(kind: .edge, version: body.version, key: key, meshOrdinal: ordinal)
        guard edgeInspection?.pick != pick else { return }
        clearEdgeInspection()
        edgeInspection = EdgeInspection(pick: pick, ordinal: ordinal)
        let solid = body.scene.solid
        edgeInspectionTask = Task { [weak self, geometry] in
            let reading: EdgeInspection.Reading
            do {
                let (length, centroid) = try await geometry.measure(solid, key: key, kind: .length, meshOrdinal: ordinal)
                reading = .measured(length: length, centroid: centroid)
            } catch {
                reading = .failed(error.localizedDescription)
            }
            guard let self, !Task.isCancelled, self.edgeInspection?.pick == pick else { return }
            self.edgeInspection?.reading = reading
            self.edgeInspectionTask = nil
        }
    }

    func clearEdgeInspection() {
        edgeInspectionTask?.cancel()
        edgeInspectionTask = nil
        if edgeInspection != nil { edgeInspection = nil }
    }

    var canFitInspectedEdge: Bool {
        guard let edgeInspection else { return false }
        return selectionBounds(in: solidViewport?.fittingSection, picks: [edgeInspection.pick]).minimum != nil
    }

    func fitInspectedEdge() {
        if let edgeInspection { fitSelection([edgeInspection.pick]) }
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
                if !toggling || (command.variableFillet && selected == nil) {
                    value.edgeSlots = [selected.map { command.edgeSlots[$0] } ?? replacement]
                }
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
            if isPickingProfileContour {
                guard id == command.profile, !reference.isAxis,
                      let contour = profileContourOptions.first(where: { $0.entities.contains(reference.entity) }) else { return }
                toggleProfileContour(contour.id)
                return
            }
            guard command.kind.usesProfile else { return }
            if reference.isAxis {
                guard command.kind == .revolve, command.profile == id,
                      axes(in: id).contains(where: { $0.id == reference.entity }) else { return }
                changeCommand {
                    $0.axis = reference.entity
                    $0.revolveAxisSource = .constructionLine
                }
            } else if profileAvailableInViewport(id, for: command) {
                if command.kind == .sweep, command.sweep.picking == .path {
                    setSweepPath(id, startingAt: reference.entity)
                } else {
                    setCommandProfile(id)
                }
            }
        } else {
            guard !reference.isAxis, authoringPart.sketches[id] != nil, authoringPart.sketchVisible(id) else { return }
            if additive && selectedFeature == id {
                selectedFeature = nil
            } else {
                selectFeature(id)
            }
        }
    }

    func profileAvailableInViewport(_ id: CADID, for command: ModelCommand) -> Bool {
        if command.kind == .loft {
            return (authoringPart.sketchVisible(id) || command.editingProfile == id)
                && loftProfileAvailable(id, at: command.loftSectionIndex, in: command)
        }
        if command.kind == .sweep {
            return (authoringPart.sketchVisible(id) || command.editingProfile == id)
                && sweepSketchAvailable(id, as: command.sweep.picking, in: command)
        }
        guard authoringPart.sketches[id] != nil, authoringPart.sketchVisible(id) || command.profile == id else { return false }
        return authoringPart.package.manifest.features.prefix { $0.id != command.id }.contains { $0.id == id }
    }

    func select(_ pick: Pick?, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, pick != nil || !additive else { return }
        if let repair = faceRepair {
            if let pick, pick.kind == .face, pick.version == repair.body?.version {
                selectReplacementFace(pick.key)
            } else if pick == nil {
                selectReplacementFace(nil)
            }
            return
        }
        guard canPickInViewport else { return }
        if let pick, !isWithinBodyIsolation(pick.version.bodyId) { return }
        if isPickingRevolveAxisEdge {
            if let pick, pick.kind == .edge { setRevolveAxisEdge(pick.version, key: pick.key) }
            return
        }
        if isPickingBooleanTools {
            guard let pick, pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) else { return }
            if let index = command?.booleanTools.firstIndex(of: pick.version) {
                setBooleanTool(nil, at: index)
            } else {
                setBooleanTool(pick.version)
            }
            return
        }
        if let role = bodyPickRole {
            guard let pick else { setCommandBody(nil, for: role); return }
            guard pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) else { return }
            setCommandBody(pick.version, for: role)
            return
        }
        if isPickingDraftWalls {
            if let pick, pick.kind == .face, pick.version == command?.target,
               command?.draftWallChoices.contains(pick.key) == true {
                toggleDraftWall(pick.key)
            }
            return
        }
        if isPickingModelPlaneFace {
            if let role = alignmentReferencePick {
                guard let command, let pick,
                      pick.kind == (command.transformMode == .circularEdges ? .edge : .face),
                      alignmentBodies(for: role, command: command).contains(where: { $0.version == pick.version }) else {
                    error = alignmentReferencePickPrompt
                    return
                }
                setAlignmentReference(pick.key, on: pick.version, role: role)
                return
            }
            if command?.kind == .shell {
                guard let pick, pick.kind == .face, pick.version == command?.target,
                      let key = shellOpeningKey(pick.key, on: pick.version) else {
                    error = "Pick an eligible opening face on the target body."
                    return
                }
                setShellOpening(key)
                return
            }
            if command?.kind == .chamfer {
                guard let pick, pick.kind == .face, pick.version == command?.target,
                      chamferReferenceFaces.contains(where: { $0.key == pick.key }) else {
                    error = "Pick a planar face shared by all selected edges."
                    return
                }
                setChamferReferenceFace(pick.key)
                return
            }
            guard let pick, pick.kind == .face,
                  let body = visibleGeometry.first(where: { $0.version == pick.version }),
                  let key = modelPlaneFaceKey(pick.key, on: body) else {
                error = "Pick a visible planar face with a persistent reference."
                return
            }
            if command?.isToFace == true {
                setSweepEndFace(pick.version, key: key)
                return
            }
            if command?.kind == .bodyPattern {
                setBodyPatternFace(pick.version, key: key)
                return
            }
            if command?.kind == .draft {
                if pick.version == command?.target { setDraftNeutral(key) }
                return
            }
            setModelPlaneFace(pick.version, key: key)
            return
        }
        if measurementMode == .clearance {
            if let pick, pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) {
                selectClearanceBody(pick.version.bodyId, additive: additive)
            } else if pick == nil {
                clearMeasurementSelection()
            }
            return
        }
        if let pick, pick.kind == .body, measurementMode == .volume || measurementMode == .massProperties,
           visibleGeometry.contains(where: { $0.version == pick.version }) {
            if additive && focusedBody?.id == pick.version.bodyId { clearMeasurementSelection() }
            else { selectBody(pick.version.bodyId) }
            return
        }
        if let pick, !acceptsMeasurementPick(pick) { return }
        guard pick?.kind != .body else { return }
        if let command, command.hole != nil {
            if !command.usesHoleSketchCenters, let pick { placeHolePoint(from: pick, in: command, generation: generation) }
            return
        }
        if let pick {
            if command == nil { selectedFeature = nil }
            let isInspectionPick = command == nil && pick.meshOrdinal != nil && authoringPart.active[pick.version.bodyId] == pick.version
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
            guard command.replacingEdgeIndex == nil, edgeTarget(for: command) != nil else { return }
            changeCommand { $0.edgeSlots.removeAll() }
        }
        if let pick, additive, measurementMode != .wallThickness {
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
        guard let support = displayedSupport(command.hole?.support), support.version == pick.version, support.key == pick.key,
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
                let resumePreview: Bool
                if let patternPick {
                    try positioned.placePattern(patternPick, at: point, unit: self.unit)
                    resumePreview = self.stopModelPlacement()
                } else {
                    try positioned.placeHole(at: point, unit: self.unit)
                    resumePreview = false
                }
                self.inputIssue = nil
                self.error = nil
                self.changeCommand { $0 = positioned }
                if resumePreview { self.previewCommand() }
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

    func measureMassProperties() {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic }
        setMeasurementMode(.massProperties)
    }

    func measureFaceDistance() { beginDistanceMeasurement(.faces) }

    func measureCenterDistance() { beginDistanceMeasurement(.circleCenters) }

    func measureWallThickness() {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic }
        setMeasurementMode(.wallThickness)
    }

    func measurePitchCircle() {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic }
        setMeasurementMode(.pitchCircle)
    }

    private func beginDistanceMeasurement(_ source: DistanceMeasurementSource) {
        guard !editing else { return }
        if measurementMode == .distance {
            setDistanceSource(source)
        } else {
            distanceSource = source
            if measurementMode == nil { measurementMode = .automatic }
            setMeasurementMode(.distance)
        }
    }

    var measurementPickKind: Pick.Kind? {
        switch measurementMode {
        case .diameter: diameterSource.pickKind
        case .distance: distanceSource.pickKind
        case .angle: angleSource.pickKind
        default: measurementMode?.pickKind
        }
    }

    var measuresCircleCenters: Bool { measurementMode == .distance && distanceSource == .circleCenters }
    var measuresCircularEdgesOnly: Bool { measuresCircleCenters || measurementMode == .pitchCircle }

    private func acceptsMeasurementPick(_ pick: Pick) -> Bool {
        if let kind = measurementPickKind, pick.kind != kind { return false }
        guard measuresCircularEdgesOnly else { return true }
        guard let mesh = part.versions[pick.version]?.scene.mesh else { return false }
        if let ordinal = pick.meshOrdinal {
            return mesh.edges.contains { $0.key == ordinal && $0.isCircular }
        }
        let key = mesh.preferredEdgeReference(pick.key)
        return mesh.edges.contains { $0.isCircular && mesh.edgeReferences[$0.key] == key }
    }

    func setMeasurementMode(_ mode: MeasurementMode) {
        guard let previous = measurementMode, previous != mode, !editing else { return }
        let first = focusedBody?.id
        measurementMode = mode
        if mode == .clearance {
            picks = []
            clearanceBodies = ClearanceBodyPair(first: first)
            viewportGeneration = UUID()
        } else {
            if mode == .wallThickness {
                picks = Array(picks.filter { $0.kind == .face && $0.location != nil }.suffix(1))
            } else if measurementPickKind != nil {
                picks = picks.filter(acceptsMeasurementPick)
            }
            if previous == .clearance {
                clearanceBodies = ClearanceBodyPair()
                viewportGeneration = UUID()
            }
        }
        queueMeasurement()
    }

    func setClearanceBody(_ body: CADID?, for role: ClearanceBodyPair.Role) {
        guard measurementMode == .clearance else { return }
        if let body, part.active[body] == nil { return }
        var pair = clearanceBodies
        pair[role] = body
        if let body, pair.first == body, pair.second == body {
            pair[role == .first ? .second : .first] = nil
        }
        setClearanceBodies(pair)
    }

    private func selectClearanceBody(_ body: CADID, additive: Bool) {
        guard additive else {
            setClearanceBodies(ClearanceBodyPair(first: body))
            return
        }
        if clearanceBodies.first == body { setClearanceBody(nil, for: .first) }
        else if clearanceBodies.second == body { setClearanceBody(nil, for: .second) }
        else { setClearanceBody(body, for: clearanceBodies.first == nil ? .first : .second) }
    }

    private func setClearanceBodies(_ pair: ClearanceBodyPair) {
        guard pair != clearanceBodies else { return }
        clearanceBodies = pair
        viewportGeneration = UUID()
        queueMeasurement()
    }

    var viewportClearance: BodyClearance? {
        guard case .clearance(let result) = measurement, let first = clearanceBodies.first,
              let second = clearanceBodies.second else { return nil }
        let visible = visibleGeometry
        guard visible.contains(where: { $0.id == first }), visible.contains(where: { $0.id == second }) else { return nil }
        return result
    }

    var viewportMassCentroid: SIMD3<Double>? {
        guard measurementMode == .massProperties, case .massProperties(let result) = measurement,
              let version = focusedBody?.version, visibleGeometry.contains(where: { $0.version == version }) else { return nil }
        return result.centroid
    }

    var viewportPitchCircle: PitchCircleMeasurement? {
        guard case .pitchCircle(let result) = measurement else { return nil }
        let visible = Set(visibleGeometry.map(\.version))
        return picks.allSatisfy { visible.contains($0.version) } ? result : nil
    }

    func setDiameterSource(_ source: GeometryService.DiameterSource) {
        guard measurementMode == .diameter, source != diameterSource else { return }
        diameterSource = source
        picks = picks.filter { $0.kind == source.pickKind }
        queueMeasurement()
    }

    func setDistanceSource(_ source: DistanceMeasurementSource) {
        guard measurementMode == .distance, source != distanceSource else { return }
        distanceSource = source
        viewportGeneration = UUID()
        picks = picks.filter(acceptsMeasurementPick)
        queueMeasurement()
    }

    func setAngleSource(_ source: AngleMeasurementSource) {
        guard measurementMode == .angle, source != angleSource else { return }
        angleSource = source
        picks = picks.filter { $0.kind == source.pickKind }
        queueMeasurement()
    }

    func clearMeasurementSelection() {
        setClearanceBodies(ClearanceBodyPair())
        picks = []
        selectedBody = nil
        selectedFeature = nil
        queueMeasurement()
    }

    func finishMeasurement() {
        guard measurementMode != nil else { return }
        measurementTask?.cancel()
        measurementTask = nil
        if measurementMode == .clearance {
            clearanceBodies = ClearanceBodyPair()
            viewportGeneration = UUID()
        }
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
                let state: MeasurementState
                if mode == .clearance {
                    guard let firstID = self.clearanceBodies.first, let secondID = self.clearanceBodies.second,
                          let first = self.clearanceSolid(firstID, in: self.part),
                          let second = self.clearanceSolid(secondID, in: self.part) else { return }
                    self.measurement = .working
                    let result = try await self.geometry.clearance(between: first, and: second)
                    state = .clearance(result)
                } else if mode == .massProperties {
                    guard let body = self.focusedBody else { return }
                    self.measurement = .working
                    state = .massProperties(try await self.geometry.massProperties(of: body.scene.solid))
                } else if mode == .pitchCircle {
                    let selection = self.picks
                    guard selection.count >= 3 else { return }
                    self.measurement = .working
                    var samples: [PitchCircleMeasurement.Sample] = []
                    for pick in selection {
                        try Task.checkCancellation()
                        let solid = try self.measurementSolid(for: pick)
                        samples.append(try await self.geometry.circularEdgePlane(solid, key: pick.key, meshOrdinal: pick.meshOrdinal))
                    }
                    state = .pitchCircle(try PitchCircleMeasurement(samples: samples))
                } else {
                    let result = try await self.measureSelection(in: mode)
                    state = result.map(MeasurementState.reading) ?? .ready
                }
                guard !Task.isCancelled else { return }
                self.measurement = state
            } catch {
                guard !Task.isCancelled else { return }
                self.measurement = .failed(error.localizedDescription)
            }
        }
    }

    private func clearanceSolid(_ id: CADID, in evaluation: PartEvaluation) -> Solid? {
        evaluation.active[id].flatMap { evaluation.versions[$0]?.scene.solid }
    }

    private func measurementSolid(for pick: Pick) throws -> Solid {
        guard !pick.key.isEmpty || pick.meshOrdinal != nil, part.active[pick.version.bodyId] == pick.version,
              let solid = part.versions[pick.version]?.scene.solid else {
            throw SketchError.invalid("The selection is missing or ambiguous.")
        }
        return solid
    }

    private func measureSelection(in mode: MeasurementMode) async throws -> MeasurementReading? {
        let selection = picks
        if selection.isEmpty {
            guard mode == .volume || mode == .automatic, let body = focusedBody else { return nil }
            return MeasurementReading(mode: .volume, magnitude: body.scene.properties.volume)
        }
        if mode == .wallThickness {
            guard let pick = selection.first, pick.kind == .face, let point = pick.location else { return nil }
            measurement = .working
            let span = try await geometry.wallThickness(of: measurementSolid(for: pick), faceKey: pick.key,
                                                        meshOrdinal: pick.meshOrdinal, at: point)
            return MeasurementReading(mode: mode, magnitude: span.distance,
                                      span: .init(first: span.firstPoint, second: span.secondPoint))
        }
        if mode == .angle {
            let source = angleSource
            if selection.count == 1, selection[0].kind == source.pickKind { return nil }
            guard selection.count == 2, selection.allSatisfy({ $0.kind == source.pickKind }) else {
                throw SketchError.invalid(source.requiredSelection)
            }
            let first = selection[0], second = selection[1]
            let from = try measurementSolid(for: first), to = try measurementSolid(for: second)
            measurement = .working
            let a = try await angleDirection(first, source: source, on: from)
            let b = try await angleDirection(second, source: source, on: to)
            return MeasurementReading(mode: .angle, magnitude: source.angle(between: a, and: b))
        }
        if mode == .distance || (mode == .automatic && selection.allSatisfy({ $0.kind == .vertex })) {
            let source = mode == .distance ? distanceSource : .vertices
            if selection.count == 1, selection[0].kind == source.pickKind { return nil }
            guard selection.count == 2, selection.allSatisfy({ $0.kind == source.pickKind }) else {
                throw SketchError.invalid(source.requiredSelection)
            }
            let first = selection[0], second = selection[1]
            let from = try measurementSolid(for: first), to = try measurementSolid(for: second)
            measurement = .working
            let a: SIMD3<Double>, b: SIMD3<Double>
            switch source {
            case .faces:
                let result = try await geometry.faceDistance(from, key: first.key, meshOrdinal: first.meshOrdinal,
                                                             to: to, targetKey: second.key, targetMeshOrdinal: second.meshOrdinal)
                return MeasurementReading(mode: .distance, magnitude: result.distance,
                                          span: .init(first: result.firstPoint, second: result.secondPoint))
            case .vertices:
                (_, a) = try await geometry.measure(from, key: first.key, kind: .vertex, meshOrdinal: first.meshOrdinal)
                (_, b) = try await geometry.measure(to, key: second.key, kind: .vertex, meshOrdinal: second.meshOrdinal)
            case .circleCenters:
                a = try await geometry.circularEdgeCenter(from, key: first.key, meshOrdinal: first.meshOrdinal)
                b = try await geometry.circularEdgeCenter(to, key: second.key, meshOrdinal: second.meshOrdinal)
            }
            return MeasurementReading(mode: .distance, magnitude: simd_distance(a, b), span: .init(first: a, second: b))
        }
        if selection.count == 1, let pick = selection.first {
            if mode == .diameter, pick.kind == diameterSource.pickKind {
                measurement = .working
                let diameter = try await geometry.diameter(of: measurementSolid(for: pick), key: pick.key,
                                                          source: diameterSource, meshOrdinal: pick.meshOrdinal)
                return MeasurementReading(mode: .diameter, magnitude: diameter)
            }
            if pick.kind == .edge, mode == .automatic || mode == .length {
                measurement = .working
                let (length, _) = try await geometry.measure(measurementSolid(for: pick), key: pick.key, kind: .length,
                                                            meshOrdinal: pick.meshOrdinal)
                return MeasurementReading(mode: .length, magnitude: length)
            }
            if pick.kind == .face, mode == .automatic || mode == .area {
                measurement = .working
                let (area, _) = try await geometry.measure(measurementSolid(for: pick), key: pick.key, kind: .area,
                                                          meshOrdinal: pick.meshOrdinal)
                return MeasurementReading(mode: .area, magnitude: area)
            }
        }
        throw SketchError.invalid(mode.hint)
    }

    private func angleDirection(_ pick: Pick, source: AngleMeasurementSource, on solid: Solid) async throws -> SIMD3<Double> {
        switch source {
        case .faces:
            return try await geometry.plane(ofFace: pick.key, on: solid, meshOrdinal: pick.meshOrdinal).normal
        case .edges:
            return try await geometry.lineDirection(ofEdge: pick.key, on: solid, meshOrdinal: pick.meshOrdinal)
        }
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
            let retainsUpdate: Bool = switch feature.parameters {
            case .bodyMirror(let mirror): mirror.result == .joinSource
            case .bodyPattern(let pattern): pattern.result == .joinSource
            default: true
            }
            edited.outputs = package.manifest.features[index].outputs.filter {
                $0.disposition != .update || (retainsUpdate && $0.bodyId == target)
            }
            package.manifest.features[index] = edited
        } else {
            edited.name = availableFeatureName(edited.name)
            if let insertion = featureInsertion {
                let candidate = try await history.prepareInsertion(edited, before: insertion.anchor,
                                                                    continuingBody: insertion.continuingBody)
                try Task.checkCancellation()
                return candidate
            }
            package.manifest.features.append(edited)
        }
        let candidate = try await history.prepare(package, editing: feature.id)
        try Task.checkCancellation()
        return candidate
    }

    private func commit(_ candidate: PartHistory.Candidate) {
        do { try accept(candidate, selection: sketch?.id ?? command?.id ?? featureMove?.featureID) }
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

    private func retireSketchSolves() {
        sketchRevision += 1
        solveDraft?.cancel()
        solveDraft = nil
        pendingSketchEdits.removeAll()
        solvingSketchGesture = nil
    }

    private func closeEditor(restoringSketchSelection: Bool = false) {
        clearEdgeInspection()
        retireSketchSolves()
        canceledSketchGestures.removeAll()
        sketchHistory = SketchDraftHistory()
        if let previousView {
            stopCameraTurn()
            cancelProjectionTransition()
            camera = previousView.camera
            picks = previousView.picks
            if restoringSketchSelection {
                selectedFeature = previousView.selectedFeature
                selectedBody = previousView.selectedBody
            }
        }
        previousView = nil
        reviewCamera = nil
        profileRepair = nil
        if sketch != nil { sketchTools.reset() }
        sketch = nil
        sketchSupportDatums = []
        pathPlane = nil
        midplane = nil
        angledPlane = nil
        vertexPlane = nil
        sketchEdgeProjection = nil
        sketchMirror = nil
        sketchMove = nil
        sketchPattern = nil
        sketchOutline = nil
        sketchFillet = nil
        sketchPaste = nil
        inspectingSolidDuringSketch = false
        faceRepair = nil
        bodyPickRole = nil
        booleanToolPickSnapshot = nil
        holePatternPick = nil
        holeOmissionSnapshot = nil
        isPickingPatternCenter = false
        isPickingModelPlaneFace = false
        isPickingRevolveAxisEdge = false
        profileContourPickSnapshot = nil
        alignmentReferencePick = nil
        draftWallPickSnapshot = nil
        resumesPreviewAfterPlacement = false
        command = nil
        isEditingParameters = false
        featureMove = nil
        featureInsertion = nil
        parameterPreviewManifest = nil
        automaticPreview = false
        inputIssue = nil
        sketchEditFeedback = SketchEditFeedback()
        profileIssues = []
        settledPreview = nil
        transientPreview = nil
        confirmation = nil
        viewportGeneration = UUID()
    }

    private func refresh() {
        clearEdgeInspection()
        let wasEmpty = part.visibleBodies.isEmpty && entry == nil
        let previous = part
        let priorMeasurementBody = measurementMode == nil ? nil : focusedBody?.version
        part = history.current
        if let isolation = bodyIsolation, !part.visibleBodies.contains(where: { isolation.ids.contains($0.id) }) {
            exitBodyIsolation()
        }
        if let body = part.bodies.first {
            let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
            entry = Entry(name: name, scene: body.scene)
        } else { entry = nil }
        if let selectedBody, part.active[selectedBody] == nil { self.selectedBody = nil }
        if selectedRecord == nil { selectedFeature = nil }
        if measurementMode != nil {
            refreshMeasurement(from: previous, focused: priorMeasurementBody)
        } else {
            picks = []
        }
        viewportGeneration = UUID()
        if wasEmpty && (!part.visibleBodies.isEmpty || !part.sketches.isEmpty) { fit() }
        scheduleRecovery()
    }

    private func refreshMeasurement(from previous: PartEvaluation, focused priorBody: BodyVersion?) {
        let sameDocument = previous.package.manifest.documentId == part.package.manifest.documentId
        if measurementMode == .clearance {
            var pair = sameDocument ? clearanceBodies : ClearanceBodyPair()
            for role in ClearanceBodyPair.Role.allCases {
                if let id = pair[role], part.active[id] == nil { pair[role] = nil }
            }
            if pair != clearanceBodies { setClearanceBodies(pair) }
            else if [pair.first, pair.second].compactMap({ $0 }).contains(where: {
                clearanceSolid($0, in: part) !== clearanceSolid($0, in: previous)
            }) {
                queueMeasurement()
            }
            return
        }

        func retainsGeometry(_ version: BodyVersion) -> Bool {
            guard sameDocument, part.active[version.bodyId] == version,
                  let prior = previous.versions[version]?.scene, let current = part.versions[version]?.scene else { return false }
            return current.solid === prior.solid && current.mesh.id == prior.mesh.id
        }

        if picks.isEmpty {
            let current = focusedBody?.version
            if !sameDocument || current != priorBody || current.map({ !retainsGeometry($0) }) == true {
                queueMeasurement()
            }
            return
        }

        let wasVisible = Set(previous.package.manifest.bodies.filter(\.visible).map(\.id))
        let nowHidden = Set(part.package.manifest.bodies.filter { !$0.visible }.map(\.id))
        let newlyHidden = nowHidden.intersection(wasVisible)
        // Mesh ordinals stay valid only while the same body and mesh are reused.
        let retained = picks.filter { retainsGeometry($0.version) && !newlyHidden.contains($0.version.bodyId) }
        if retained != picks {
            picks = retained
            selectedBody = retained.last?.version.bodyId
        }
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
