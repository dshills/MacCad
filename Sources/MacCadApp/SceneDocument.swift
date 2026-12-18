import Combine
import Darwin
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import simd

extension DisplayMesh {
    var hasPersistentPlanarFace: Bool { planarFaceKeys.contains { faceReferences[$0] != nil } }
    var persistentPlanarFaceOrdinals: [UInt32] { planarFaceKeys.filter { faceReferences[$0] != nil } }
    func hasPersistentPlanarFace(for key: String) -> Bool { planarFaceKeys.contains { faceReferences[$0] == key } }
    func faceOrdinal(for key: String, hint: UInt32? = nil) -> UInt32? { ordinal(for: key, hint: hint, in: faceReferences) }
    func requiresThickenFace(_ ordinal: UInt32) -> Bool {
        sphericalFaceKeys.contains(ordinal) || freeformFaceKeys.contains(ordinal)
    }
    fileprivate func shellSurfaceLabel(_ ordinal: UInt32) -> String {
        if cylindricalFaceKeys.contains(ordinal) { return "Cylinder \(ordinal)" }
        if conicalFaceKeys.contains(ordinal) { return "Cone \(ordinal)" }
        if toroidalFaceKeys.contains(ordinal) { return "Torus \(ordinal)" }
        if sphericalFaceKeys.contains(ordinal) { return "Sphere \(ordinal)" }
        if freeformFaceKeys.contains(ordinal) { return "Freeform \(ordinal)" }
        return "Face \(ordinal)"
    }
    func edgeOrdinal(for key: String, hint: UInt32? = nil) -> UInt32? { ordinal(for: key, hint: hint, in: edgeReferences) }
    func vertexOrdinal(for key: String, hint: UInt32? = nil) -> UInt32? { ordinal(for: key, hint: hint, in: vertexReferences) }

    private func ordinal(for key: String, hint: UInt32?, in references: [UInt32: String]) -> UInt32? {
        if key.isEmpty { return hint }
        if let hint, references[hint] == key { return hint }
        return references.first(where: { $0.value == key })?.key
    }
}

struct NativeDocumentLocation {
    let url: URL
    private let device: Int32?, inode: UInt64?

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
            return String(localized: "\(body.name) (\(numbers[body.name, default: 1]) of \(total))")
        }
        let plain = Set(names), decorated = Set(names.map(Self.hiddenLabel))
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
final class ViewportCamera: ObservableObject {
    @Published var value = Camera()
}

@MainActor
final class SceneDocument: ObservableObject {
    enum ReviewView: String, CaseIterable { case current = "Current", proposed = "Proposed" }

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

    enum CanvasPartAction: CaseIterable {
        case editBaseFeature, sketchOnFace, hidePart, isolatePart, deleteBaseFeature

        var title: String {
            switch self {
            case .editBaseFeature: "Edit Base Feature"
            case .sketchOnFace: "Sketch on Face"
            case .hidePart: "Hide Part"
            case .isolatePart: "Isolate Part"
            case .deleteBaseFeature: "Delete Base Feature…"
            }
        }
        var icon: String {
            switch self {
            case .editBaseFeature: "slider.horizontal.3"
            case .sketchOnFace: "pencil.and.outline"
            case .hidePart: "eye.slash"
            case .isolatePart: "scope"
            case .deleteBaseFeature: "trash"
            }
        }
    }

    struct CanvasPartTarget {
        let version: BodyVersion
        let bodyName: String
        let baseFeatureName: String?
        let createdBodyCount: Int
        let face: Pick?
        let actions: [CanvasPartAction]
        fileprivate let baseFeature: CADID?
        fileprivate let evaluation: UUID, generation: UUID, selection: UUID
        fileprivate let document: CADID
        fileprivate let revision: UInt64
        fileprivate let split: Double?, section: ViewportSection?
    }

    enum CanvasSketchAction: CaseIterable {
        case offsetOutline, mirror, rectangularPattern, circularPattern, delete

        var title: String {
            switch self {
            case .offsetOutline: "Offset Outline"
            case .mirror: "Mirror Sketch"
            case .rectangularPattern: "Rectangular Pattern"
            case .circularPattern: "Circular Pattern"
            case .delete: "Delete Selection"
            }
        }
        var icon: String {
            switch self {
            case .offsetOutline: "square.inset.filled"
            case .mirror: "arrow.left.and.right"
            case .rectangularPattern: "square.grid.2x2"
            case .circularPattern: "circle.dotted"
            case .delete: "trash"
            }
        }
    }

    struct CanvasSketchTarget {
        let actions: [CanvasSketchAction]
        let count: Int
        fileprivate let generation: UUID, selection: UUID
        fileprivate let document: CADID
        fileprivate let revision: UInt64
    }

    struct SketchProjectionSource {
        let pick: Pick
        let featureName: String
        let sketch: (id: CADID, name: String)?
    }

    struct SketchProjectionVisit {
        let source: SketchProjectionSource
        let returnCamera: Camera
    }

    enum AssemblyMotionFaceRole: Equatable { case parent, child }

    struct AssemblyMotionFaceSelection: Equatable {
        let id = UUID()
        let role: AssemblyMotionFaceRole
        let jointID: CADID
        let pick: Pick
        var bodyID: CADID { pick.version.bodyId }
        var faceKey: String { pick.key }
    }

    private struct AssemblyMotionFaceRequest {
        let role: AssemblyMotionFaceRole, jointID: CADID, excludedBody: CADID?
    }

    struct EdgeInspection {
        enum Reading { case working, measured(length: Double, centroid: SIMD3<Double>), failed(String) }
        let pick: Pick
        let ordinal: UInt32
        var reading = Reading.working
    }

    private struct EdgeRepairTrace {
        let id = UUID()
        let commandID: CADID
        let index: Int
        let original: ModelCommand.EdgeSlot
        let path: [SIMD3<Double>]?
        var replacement: ModelCommand.EdgeSlot?
    }

    struct CircularAlignmentGuide {
        let role: ModelCommand.AlignmentRole
        let center: SIMD3<Double>, normal: SIMD3<Double>
        let radius: Double
    }

    private enum EditingMode {
        case none, sketch(SketchSession), sketchPlane([ViewportDatum], NamedPartStart?), pathPlane(PathPlaneDraft)
        case midplane(MidplaneDraft), angledPlane(AngledPlaneDraft), vertexPlane(VertexPlaneDraft)
        case faceRepair(FaceReferenceRepair), command(ModelCommand), parameters, featureMove(FeatureMoveDraft)
        case independentInstance(CADID), productConfigurations(UUID), manufacturingChecks(UUID)
        case nativeInsertion(NativeInsertionDraft), inlineSolidDimension(InlineSolidDimensionDraft)
        case componentPlacement(ComponentPlacementDraft)
    }

    private struct NamedPartStart {
        let id = UUID()
        let name: String
        let evaluationID: UUID
    }

    private enum SketchSubEditor {
        case projection(SketchEdgeProjectionDraft), mirror(SketchMirrorDraft), move(SketchMoveDraft)
        case pattern(SketchPatternDraft), paste(SketchPasteDraft), outline(SketchOutlineDraft), fillet(SketchFilletDraft)
        case relation(SketchRelationDraft), resizeRectangle(SketchRectangleResizeDraft), closingEdge(ClosingEdgeDraft)
    }

    private struct ClosingEdgeDraft {
        let id = UUID()
        let canvas: UUID
        let evaluation: UUID
        let proposal: SketchClosingEdgeProposal
        let previousError: String?
        var preview: SketchGeometryPreview?
    }

    private enum ModelPlacement: Equatable {
        case body(ModelCommand.BodyRole, previewCommand: ModelCommand?), holePattern(HolePatternPick)
        case booleanTools([BodyVersion], previewCommand: ModelCommand?)
        case stockTargets(StockScope, [BodyVersion], previewCommand: ModelCommand?)
        case holeOmissions(Set<HolePatternPosition>), patternCenter
        case modelPlaneFace(ModelCommand.AlignmentRole? = nil), revolveAxisEdge
        case sweepPathSegment(Int)
        case profileContours([CADID]), profileRegion, finishFaceEdges(GeometryService.FaceBoundaryScope)
        case draftWalls([String], previewCommand: ModelCommand?)
        case threadReference(ModelCommand.ThreadReference)
    }

    private struct RepeatArrangementDrag {
        let token: UUID
        let evaluation: UUID
        let handle: RepeatArrangementHandle
    }

    private enum StockScope: Equatable {
        case cut, join, hole, sketchHole

        func isActive(in command: ModelCommand) -> Bool {
            switch self {
            case .cut: command.isScopedProfileCut
            case .join: command.isScopedProfileJoin
            case .hole: command.isScopedHole
            case .sketchHole: command.isSketchPlaneHole
            }
        }

        func targets(in command: ModelCommand) -> [BodyVersion] {
            switch self {
            case .cut: command.profileCutTargets
            case .join: command.profileJoinTargets
            case .hole: command.additionalHoleTargets
            case .sketchHole: command.sketchHoleTargets
            }
        }

        func setTargets(_ targets: [BodyVersion], in command: inout ModelCommand) {
            switch self {
            case .cut:
                command.profileCutTargets = targets
                command.target = targets.first
            case .join:
                command.profileJoinTargets = targets
                command.target = targets.first
            case .hole:
                command.additionalHoleTargets = targets
            case .sketchHole:
                command.sketchHoleTargets = targets
                command.target = targets.first
            }
        }
    }

    private struct IntersectingProfileTargetCapture {
        let id: UUID
        let work: Task<Void, Never>
        let deadline: Task<Void, Never>
    }

    private enum CameraAnimation: Sendable { case turn, projection }

    private struct CommandFraming {
        let original: Camera
        var reframed = false
    }

    // Each assignment to part replaces this cache, even metadata-only edits and undo.
    // An in-flight export can only populate the old snapshot's cache.
    private struct ManifestCache {
        let drawings = AssemblyProjectionCache()
        var parameterResolution: DocumentParameterResolution?
        var bodyDisplayNames: BodyDisplayNames?
        var visibleBodyIDs: Set<CADID>?
        var assemblyNavigator: AssemblyNavigator?
        var screwDrivePairs: [ScrewDrive.Pair]?
        var canvasBaseFeatures: [CADID: Feature]?
        var canvasFallbackVersions: Set<BodyVersion>?
        var componentOwnership: (features: [CADID: CADID], bodies: [CADID: CADID])?
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isPreviewing = false
    @Published private var repeatDrag: RepeatArrangementDrag?
    @Published private(set) var importingSTEP = false
    @Published private(set) var exportProgress: ExportProgress?
    @Published private(set) var exportActivity: String?
    @Published var exportRequest: ExportRequest?
    @Published private(set) var dependencyInspectorRequest: DependencyInspectorRequest?
    @Published private(set) var dependencyParameterReveal: DependencyParameterReveal?
    @Published private(set) var error: String?
    @Published private(set) var inputIssue: ModelInputError?
    @Published private(set) var edgeInspection: EdgeInspection?
    @Published private(set) var profileIssues: Set<String> = []
    @Published private(set) var sketchEditFeedback = SketchEditFeedback()
    @Published private(set) var exportedName: String?
    @Published private(set) var importIssues: [String] = []
    let viewportCamera = ViewportCamera()
    @Published var adaptiveDetail = true
    @Published var blueprintSplit: Double? {
        didSet {
            if blueprintSplit != nil { cancelExtrusionDepthDrag(); cancelComponentPlacementHandle() }
        }
    }
    @Published var marksSectionCentroid = false {
        didSet { if oldValue != marksSectionCentroid { viewportGeneration = UUID() } }
    }
    @Published var marksSectionAxes = false {
        didSet { if oldValue != marksSectionAxes { viewportGeneration = UUID() } }
    }
    @Published var sectionFocus: CADID? {
        didSet { if (marksSectionCentroid || marksSectionAxes) && oldValue != sectionFocus { viewportGeneration = UUID() } }
    }
    @Published var viewportSection: ViewportSection? {
        didSet {
            if viewportSection != nil { cancelExtrusionDepthDrag(); cancelComponentPlacementHandle() }
            else if oldValue != nil { marksSectionCentroid = false; marksSectionAxes = false; sectionFocus = nil }
        }
    }
    @Published private(set) var showsStudio = false
    @Published var studioSettings = StudioSettings.Preset.showcase.settings
    @Published private(set) var explodedEditorID: UUID?
    @Published private(set) var isShowingExplodedView = false
    @Published private(set) var explodedFraction = 1.0
    @Published private(set) var explosionPlaying = false
    private var explosionTask: Task<Void, Never>?
    @Published private(set) var explodedDraftLayout: ExplodedViewLayout?
    private(set) var explodedAutomationPreview: UUID?
    @Published private(set) var driveReviewIssue: String?
    private var driveReviewTask: Task<Void,Never>?
    private func reviewDrive() {
        driveReviewTask?.cancel()
        driveReviewIssue = nil
        guard let drive = part.package.manifest.motorDrive, drive.intent != nil || drive.load != nil else { return }
        let model = part
        driveReviewTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) { () -> String? in
                do {
                    return try drive.resolve(in: model).findings.first(where: { !$0.passed })?.recommendation
                } catch { return error.localizedDescription }
            }.value
            guard !Task.isCancelled else { return }
            self?.driveReviewIssue = result
        }
    }
    @Published var simulationDrive: MotorDrive.Resolved?
    @Published var simulationTrail: CADID?
    @Published var simulationGhosts = true
    @Published var simulationGapMM: Double?
    @Published var motorEditorID: UUID?
    // Playback controls are ephemeral. The editor and automation retain their own behavior.
    @Published var playbackDrive: MotorDrive.Resolved?
    @Published var handCrank: HandCrank?
    @Published var playbackRate = 1.0
    @Published var playbackLoops = false
    var automatedMotor = false
    @Published var motorPose: [CADID: MotorDrive.Motion] = [:]
    @Published var motorFraction = 0.0
    @Published var motorPlaying = false
    var motorTask: Task<Void, Never>?
    @Published var movieProgress: Double?
    var movieTicket: ShopDrawingExportTicket?
    var movieTask: Task<Void, Never>?
    @Published var linkageOpen = false
    @Published var synthesisOpen = false
    @Published var linkageState: LinkagePlayback?
    var linkagePose: [CADID: MotorDrive.Motion] = [:]
    @Published var linkageTask: Task<Void, Never>?
    @Published var mechanismOpen = false
    @Published var flexibleOpen = false
    @Published var compoundState: CompoundControls?
    var compoundTask: Task<Void, Never>?
    var compoundPose: [CADID: MotorDrive.Motion] = [:]
    @Published var suspensionOpen = false
    @Published var suspensionShowsTrails = true
    @Published var suspensionSweep: [SuspensionStudy.Sample] = []
    @Published var suspensionMarkers: SuspensionStudy.Pose?
    @Published var suspensionPose: [CADID: MotorDrive.Motion] = [:]
    @Published var suspensionControls = SuspensionControls()
    @Published private(set) var assemblyMotionEditorID: UUID?
    @Published private(set) var jointPlayback: JointPlayback?
    private(set) var automatedJointSession: UUID?
    private var jointCycleTask: Task<Void, Never>?
    @Published private var assemblyMotionCandidate: PartHistory.Candidate?
    @Published private(set) var assemblyMotionInterference: AssemblyInterference.Report?
    @Published private(set) var assemblyMotionTravel: [AssemblyInterference.Sample] = []
    @Published private(set) var assemblyMotionFaceSelection: AssemblyMotionFaceSelection?
    @Published private var assemblyMotionFaceRequest: AssemblyMotionFaceRequest?
    private var assemblyMotionRequest: AssemblyConfiguration?
    @Published private var savedConfigurationComparison: ConfigurationComparison?
    @Published private(set) var productConfigurationPreviewID: CADID?
    @Published private(set) var configurationFabricationDrawingBodyID: CADID?
    @Published private var savedManufacturingChecksReport: ManufacturingChecks.Report?
    @Published private(set) var manufacturingFindingID: String?
    @Published private var manufacturingCorrectionPreview: ManufacturingCorrectionPreview?
    @Published private(set) var showsManufacturingCorrection = false
    enum AssemblyMotionStart {
        case standard, createDrive(preferredNut: CADID?), selectDrive(CADID)
    }
    private(set) var assemblyMotionStart = AssemblyMotionStart.standard
    private var assembledCamera: Camera?
    var camera: Camera {
        get { viewportCamera.value }
        set { viewportCamera.value = newValue }
    }
    @Published private var bodyIsolation: BodyIsolation? {
        didSet { if measuresVisibleMass { queueMeasurement() } }
    }
    @Published private var temporarilyHiddenBodyIDs: Set<CADID> = [] {
        didSet { if measuresVisibleMass { queueMeasurement() } }
    }
    @Published private var hiddenComponentIDs: Set<CADID?> = [] {
        didSet { if measuresVisibleMass { queueMeasurement() } }
    }
    @Published private(set) var componentViewReset = UUID()
    @Published private(set) var sketchFitRequest = SketchFitRequest.all(UUID())
    @Published var sketchDatum = DatumPlane.xy
    @Published private(set) var inspectingSolidDuringSketch = false
    @Published private(set) var sketchProjectionVisit: SketchProjectionVisit?
    @Published private var sketchSolidPreviewReturnCamera: Camera?
    private var projectionSourceAfterReview: CADID?
    @Published private var sketchSubEditor: SketchSubEditor?
    @Published private(set) var part: PartEvaluation { didSet { manifestCache = ManifestCache() } }
    @Published private(set) var activeComponentID: CADID?
    @Published private(set) var componentCreationRequest: UUID?
    @Published private(set) var namedPartCreationRequest: UUID?
    @Published private(set) var componentPlacementRequest: UUID?
    @Published private var settledPreview: PartHistory.Candidate?
    @Published private var transientPreview: PartHistory.Candidate?
    @Published private(set) var confirmation: PartHistory.Candidate?
    @Published private(set) var reviewView = ReviewView.proposed
    struct ModelingPlanStatus {
        enum Phase: String { case preparing, ready, failed, canceled, invalidated, applied }
        let id = UUID()
        let label: String
        let revision: UInt64
        let commands: [MacCadModelingPlan.Command]
        let repairConfigurationID: CADID?
        var originalSteps: Data? = nil
        var stepCount: Int { max(1, commands.count) }
        var completedSteps = 0
        var phase = Phase.preparing
        var issue: String?
        var results: [MCPServer.Object] = []

        var isActive: Bool { phase == .preparing || phase == .ready }
    }
    @Published private(set) var modelingPlan: ModelingPlanStatus?
    private var modelingPlanTask: Task<Void, Never>?
    private var modelingPlanDeadline: Task<Void, Never>?
    private var modelingPlanObservation: AnyCancellable?
    private var modelingPlanSourceCheck: (@MainActor () throws -> Void)?
    @Published private(set) var workflowRecording: WorkflowRecording?
    @Published private(set) var workflowDraft: [ModelingWorkflow.Object] = []
    @Published private(set) var workflowRecordingIssue: String?
    private var reviewProfileFeature: CADID?
    @Published private(set) var featureInsertion: FeatureInsertionDraft?
    @Published private var editingMode = EditingMode.none {
        didSet {
            let oldCommand: ModelCommand? = if case .command(let v) = oldValue { v } else { nil }
            let newCommand: ModelCommand? = if case .command(let v) = editingMode { v } else { nil }
            if oldCommand != newCommand {
                retireIntersectingProfileTargetCapture()
                intersectingProfileTargetCaptureFeedback = nil
            }
            if oldCommand?.id != newCommand?.id {
                commandFraming = newCommand != nil && previousView == nil ? CommandFraming(original: camera) : nil
            }
            if oldCommand?.usesChamferReferenceFace == true || newCommand?.usesChamferReferenceFace == true,
               oldCommand?.id != newCommand?.id || oldCommand?.target != newCommand?.target
               || oldCommand?.edgeSlots != newCommand?.edgeSlots
               || oldCommand?.usesChamferReferenceFace != newCommand?.usesChamferReferenceFace {
                resolveChamferReferenceFaces()
            }
            if oldCommand?.variableFillet == true || newCommand?.variableFillet == true,
               oldCommand?.id != newCommand?.id || oldCommand?.target != newCommand?.target
               || oldCommand?.edgeSlots != newCommand?.edgeSlots || oldCommand?.variableFillet != newCommand?.variableFillet {
                resolveVariableFilletEndpoints()
            }
            if oldCommand?.kind == .shell || newCommand?.kind == .shell,
               oldCommand?.id != newCommand?.id || oldCommand?.target != newCommand?.target || oldCommand?.offsetShell != newCommand?.offsetShell {
                resolveShellOpenings()
            }
            updateComponentViewport()
        }
    }
    @Published private(set) var sketchDraftRestore = UUID()
    @Published private var modelPlacement: ModelPlacement?
    @Published private var intersectingProfileTargetCapture: IntersectingProfileTargetCapture?
    @Published private(set) var intersectingProfileTargetCaptureFeedback: String?
    @Published private var threadRimState: ThreadRimState?
    @Published private var holePointPlacement: Task<Void, Never>?
    @Published private(set) var selectedFeature: CADID? {
        didSet {
            guard oldValue != selectedFeature else { return }
            if mcpReferenceRepair?.feature != selectedFeature { mcpReferenceRepair = nil }
            viewportGeneration = UUID(); queueMeasurement()
        }
    }
    @Published private(set) var selectedBody: CADID? {
        didSet {
            guard oldValue != selectedBody else { return }
            viewportGeneration = UUID()
            if !browsesMeasurementSubshapes { queueMeasurement() }
        }
    }
    @Published private(set) var navigatorSearchRequest = UUID()
    @Published var picks: [Pick] = [] {
        didSet {
            let changed = oldValue != picks
            let movedThickness = measurementMode == .wallThickness && oldValue.first?.location != picks.first?.location
            if changed { canvasPartSelectionRevision = UUID(); faceResolution?.cancel() }
            if changed || movedThickness { queueMeasurement() }
        }
    }
    private var canvasPartSelectionRevision = UUID()
    @Published private(set) var measurementMode: MeasurementMode?
    @Published private(set) var massPropertiesScope = MassPropertiesScope.body
    @Published private(set) var massDensitySource = MassDensitySource.uniform
    @Published private(set) var diameterSource: GeometryService.DiameterSource = .edge
    @Published private(set) var distanceSource = DistanceMeasurementSource.vertices
    @Published private(set) var angleSource = AngleMeasurementSource.faces
    @Published private(set) var measurement: MeasurementState = .ready
    @Published private(set) var clearanceBodies = ClearanceBodyPair()
    @Published private var sketchPointMeasurementEndpoints: [ViewportSketchPath.Reference?] = [nil, nil]
    @Published var massDensityText = ""
    @Published private(set) var isCheckingShellOpenings = false
    @Published private(set) var shellOpeningIssue: String?
    private var offsetShellChoices: (mesh: UUID, thicken: Bool, choices: [ShellOpeningChoice])?
    @Published private var resolvedShellOpenings: [UUID: [ShellOpeningChoice]] = [:]
    @Published private var chamferReferenceFaceOrdinals: [UInt32] = []
    @Published private(set) var isCheckingChamferReferenceFaces = false
    @Published private(set) var chamferReferenceIssue: String?
    @Published private(set) var variableFilletContour: (start: VariableFilletEndpoint, end: VariableFilletEndpoint, edgeCount: Int)?
    @Published private(set) var isCheckingVariableFilletEndpoints = false
    @Published private(set) var variableFilletEndpointIssue: String?
    var studyAfterCommandSearch: Selector?
    @Published var commandSearch = false
    var recentCommands: [CommandSearch.Command] = []
    @Published var focusMode = false

    var canFocusViewport: Bool {
        !hasCloseableDraft && !showsSketchCanvas && measurementMode == nil
            && inlineSolidDimensionDraft == nil && error == nil && !visibleGeometry.isEmpty
    }

    var canInspectViewport: Bool {
        !isShowingExplodedView && motorEditorID == nil && sketchProjectionVisit == nil && !isShowingSketchSolidPreview
            && inlineSolidDimensionDraft == nil && !fileFinalizing && !showsSketchCanvas
    }

    func showBlueprint(_ shown: Bool) {
        guard canInspectViewport else { return }
        if shown, effectiveStudioSettings != nil { toggleStudio() }
        blueprintSplit = shown ? (blueprintSplit ?? 0.5) : nil
    }

    func showSection(_ shown: Bool) {
        guard canInspectViewport else { return }
        guard shown else { viewportSection = nil; return }
        guard viewportSection == nil, let extent = ViewportSection.Axis.y.extent(of: visibleGeometry.map(\.scene.properties)) else { return }
        if effectiveStudioSettings != nil { toggleStudio() }
        viewportSection = ViewportSection(offset: (extent.lowerBound + extent.upperBound) / 2,
                                           keepPositive: viewportCamera.value.eyeDirection.y <= 0)
    }

    @Published private(set) var url: URL?
    @Published private(set) var saving = false
    @Published private var openingNativeFile = false
    @Published private(set) var recoveryStatus: String?
    @Published private(set) var fileFinalizing = false
    @Published private(set) var saveConflict = false
    @Published private(set) var savedRevision: UInt64 = 0
    @Published private(set) var viewportGeneration = UUID() {
        didSet {
            guard viewportGeneration != oldValue else { return }
            cancelDirectBodyPlacement()
            cancelComponentPlacementHandle()
            solidOperationDropIndicator.clear()
            solidOperationProfileCache = nil
        }
    }
    @Published private var directBodyPlacement: DirectBodyPlacementGesture?
    @Published private var componentPlacementGesture: ComponentPlacementGesture?
    @Published private var extrusionDepthDrag: ExtrusionDepthDrag?
    @Published private(set) var showsTangentEdges = false
    @Published private var solveDraft: Task<Void, Never>?
    @Published private var queuedSketchPreview: Task<Void, Never>?

    let geometry: GeometryService
    let sketchTools = SketchTools()
    let solidOperationDropIndicator = SolidOperationDrop.Indicator()
    let timelineBuildStory = TimelineBuildStoryController()
    private var solidOperationProfileCache: [SolidOperationDrop.Profile]?
    var qualificationPresentations: ViewportPresentations?
    var observeExchangeRedraw: ((ExchangeProgressStatus, TimeInterval) -> Void)?
    weak var solidViewport: DrawableViewport?
    private(set) var saveLocationFailure: String?
    private(set) var fileGeneration: NativePackage.Generation?

    enum SketchFitRequest: Equatable { case all(UUID), selection(Paper.Bounds, UUID), reveal(Paper.Bounds, UUID) }
    private struct BodyIsolation {
        enum Scope: Equatable { case bodies(Set<CADID>), component(CADID?) }

        let scope: Scope
        let previousCamera: Camera

        var bodyIDs: Set<CADID>? {
            if case .bodies(let ids) = scope { ids } else { nil }
        }
    }
    private enum PreviewInput: Equatable { case feature(Feature), parameters(PartManifest) }
    private struct PreviewRequest { let input: PreviewInput; let earliest: ContinuousClock.Instant; let allowsTransientResult: Bool }
    private enum SketchControlKey: Equatable { case point(SketchRef), dimension(SketchDimensionField), planeOffset }
    private enum SketchOffsetEdit { case set(SketchDimensionInput), scrub(Double) }
    private struct SketchEdit {
        var key: SketchControlKey? = nil, gesture: UUID? = nil, drag: SketchSolver.Drag? = nil
        var dimensionFields: Set<SketchDimensionField> = []
        var planeOffset: SketchOffsetEdit? = nil, unlinkProjections: Set<CADID> = [], selectAddedProfile = false
        var change: (inout SketchDraft, inout [SketchDimensionField: ParameterFormula]) throws -> [SketchConstraint] = { _, _ in [] }
    }
    private struct SketchSupportScrub {
        let field: ModelInputError.Field, gesture: UUID
        let initial: SketchDimensionInput, accepted: SketchDimensionInput
    }
    private enum DirectBodyPlacementKind: Equatable { case translation, rotation }
    private struct DirectBodyPlacementGesture {
        let guide: DirectBodyPlacementGuide
        let draft: ModelCommand
        let kind: DirectBodyPlacementKind
        let axis: Int
        let limit: ClosedRange<Double>?
        let viewportGeneration: UUID
        let documentRevision: UInt64
        var offset = 0.0

        var field: ModelInputError.Field { kind == .translation ? .translation(axis) : .rotation(axis) }
        var initialValue: Double { kind == .translation ? guide.translation[axis] : guide.rotation[axis] }
    }

    private struct ComponentPlacementGesture {
        let draftID: UUID
        let original: ComponentPlacement
        let axis: Int
        let rotating: Bool
        var proposed: ComponentPlacement
    }

    private struct ExtrusionDepthDrag {
        let token = UUID()
        let field: ModelInputError.Field
        let startingDepth: Double
        let start: ModelCommand
        var latest: ModelCommand
        let preview: PartHistory.Candidate
        let automaticPreview: Bool
        let evaluation: UUID
        let documentID: CADID
        let camera: Camera
    }
    private struct ProfileRepair {
        let command: ModelCommand; let selectedFeature: CADID?; let selectedBody: CADID?; let picks: [Pick]
        let error: String?; let inputIssue: ModelInputError?; let entities: Set<String>
        let preview: PartHistory.Candidate?; let previewMatchesInputs: Bool; let automaticPreview: Bool
    }
    private struct EditingView { let camera: Camera; let picks: [Pick]; let selectedFeature: CADID?; let selectedBody: CADID? }
    private struct ComponentViewport {
        let owner: CADID?
        let pose: AssemblyRigidPose
        let worldCamera: Camera
        let worldSection: ViewportSection?
        var referenceBoundary: CADID?
        var referenceRequest = UUID()
    }
    private var componentViewport: ComponentViewport?
    private var componentViewportTask: Task<Void, Never>?
    private var componentViewportReferences: [BodyVersion: (authored: Solid, placed: EvaluatedBody)] = [:]
    private struct SavedRecovery: Equatable { let revision: UInt64; let generation: NativePackage.Generation }
    private struct ConfigurationArchiveRequest: Sendable {
        let id = UUID()
        let fabricationSelection: ConfigurationFabricationSelection?
        private let canceled = OSAllocatedUnfairLock(initialState: false)

        init(fabricationSelection: ConfigurationFabricationSelection? = nil) {
            self.fabricationSelection = fabricationSelection
        }

        nonisolated func cancel() { canceled.withLock { $0 = true } }

        nonisolated func validate() throws {
            try Task.checkCancellation()
            if canceled.withLock({ $0 }) { throw CancellationError() }
        }
    }

    private var pendingImport: (GeometryService.STEPImport, String)?
    private var manifestCache = ManifestCache()
    var drawingProjections: AssemblyProjectionCache { manifestCache.drawings }
    private var profileRegionCache: (evaluation: UUID, profile: CADID, result: Result<[SketchRegion], Error>)?
    private var resumesPreviewAfterPlacement = false
    private var measurementTask: Task<Void, Never>?, shellOpeningTask: Task<Void, Never>?
    private struct MassInput: Equatable {
        let body: CADID
        let solid: ObjectIdentifier
        let density: Double?
    }
    private var massInputs: [MassInput]?
    private var chamferReferenceTask: Task<Void, Never>?, variableFilletEndpointTask: Task<Void, Never>?
    private var waitingForInitialContents = false
    var previousEvaluation: PartEvaluation? { history.previousEvaluation }
    private let history: PartHistory, sketchSolver: SketchSolver
    private let automaticSketchPreviewTimeout: Duration
    private var automaticSketchPreviewRequest: UUID?, automaticSketchPreviewDeadline: Task<Void, Never>?
    private var cameraTurn: Task<Void, Never>?, projectionTransition: Task<Void, Never>?, load: Task<Void, Never>?
    private var inspectedLoftSection: CADID?
    private var pendingPreview: PreviewRequest?, parameterPreviewManifest: PartManifest?
    private var linkedModelScrub: ModelNumericInput.LinkedScrub?
    private var sketchSupportScrub: SketchSupportScrub?
    private var edgeInspectionTask: Task<Void, Never>?, export: Task<Void, Never>?
    private var referenceRepairGuideTask: Task<Void, Never>?
    @Published private var edgeRepairTrace: EdgeRepairTrace?
    private var mcpReferenceRepair: MCPReferenceRepair?
    private var configurationArchiveRequest: ConfigurationArchiveRequest?
    private var fileExportObservation: AnyCancellable?
    private var previewMatchesInputs = false, automaticPreview = false, revision = 0
    private var pendingSketchEdits: [SketchEdit] = [], sketchHistory = SketchDraftHistory(), sketchRevision = 0
    private var sketchCanvasGeneration = UUID()
    private var closingEdgeProposalCache: (canvas: UUID, proposal: SketchClosingEdgeProposal?)?
    private var solvingSketchGesture: UUID?, canceledSketchGestures: Set<UUID> = []
    private var profileRepair: ProfileRepair?, previousView: EditingView?, reviewCamera: Camera?
    private var commandFraming: CommandFraming?
    private var saveRequest: UUID?, saveDestination: NativeDocumentLocation?, replacementToken = UUID()
    private let recovery: RecoveryStore.Session, recoveryDelay: Duration
    private var recoveryClaim: RecoveryStore.Claim?, recoveryTask: Task<Void, Never>?
    private var pendingSaveRecovery: SavedRecovery?, recoveryEpoch: UInt64 = 0, recoveredRevision: UInt64 = 0, recoveryBlocked = false

    var rejectedSketchEdit: RejectedSketchEdit? { sketchEditFeedback.summary }
    var validImportCount: Int { pendingImport?.0.solids.count ?? 0 }
    var selectedBodyName: String? { part.package.manifest.bodies.first { $0.id == selectedBody }?.name }
    var preview: PartHistory.Candidate? {
        let pickingPattern = isPickingPatternCenter || holePatternPick != nil || isPickingHoleOmissions
        let pickingModelReference = isPickingModelPlaneFace || isPickingRevolveAxisEdge || isPickingDraftWalls
            || finishFaceEdgeScope != nil || sweepPathReplacementIndex != nil
        let pickingBody = bodyPickRole != nil || isPickingBooleanTools || isPickingStockTargets
        let repairingEdge = command?.replacingEdgeIndex != nil
        return isPickingProfileContour || isPickingProfileRegion || pickingPattern || pickingModelReference || pickingBody || threadReferencePick != nil || repairingEdge
            ? nil : (transientPreview ?? settledPreview)
    }
    var isPlacingHolePoint: Bool { holePointPlacement != nil }
    var recoveryTitle: String? { recoveryClaim.map { "Recovered \($0.entry.title)" } }

    var bodyDisplayNames: BodyDisplayNames {
        if let cached = manifestCache.bodyDisplayNames { return cached }
        let value = BodyDisplayNames(part.package.manifest.bodies); manifestCache.bodyDisplayNames = value; return value
    }
    var visibleBodyIDs: Set<CADID> {
        if let cached = manifestCache.visibleBodyIDs { return cached }
        let value = Set(part.package.manifest.bodies.filter(\.visible).map(\.id)); manifestCache.visibleBodyIDs = value; return value
    }
    private var authoringVisibleBodyIDs: Set<CADID> {
        featureInsertion == nil ? visibleBodyIDs : Set(authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
    }
    var assemblyNavigator: AssemblyNavigator {
        if let cached = manifestCache.assemblyNavigator { return cached }
        let value = AssemblyNavigator(features: part.package.manifest.features, activeBodies: Set(part.active.keys))
        manifestCache.assemblyNavigator = value; return value
    }
    private var committedParameterResolution: DocumentParameterResolution? {
        if let cached = manifestCache.parameterResolution { return cached }
        let resolution = try? part.package.manifest.parameterResolution()
        manifestCache.parameterResolution = resolution; return resolution
    }
    var parameterValues: [String: ParameterValue] { committedParameterResolution?.values ?? [:] }
    private var parameterNamesByID: [CADID: String] { part.package.manifest.parameterNamesByID }
    private var missingParametersByName: [String: MissingParameterBinding] { committedParameterResolution?.missingByName ?? [:] }

    private(set) var sketch: SketchSession? {
        get { if case .sketch(let v) = editingMode { v } else { nil } }
        set {
            sketchCanvasGeneration = UUID()
            if (sketchTools.pendingTrim != nil || sketchTools.pendingExtend != nil),
               sketch?.id != newValue?.id || sketch?.draft != newValue?.draft {
                sketchTools.pendingTrim = nil
                sketchTools.pendingExtend = nil
            }
            if let newValue { editingMode = .sketch(newValue) }
            else if case .sketch = editingMode { editingMode = .none }
        }
    }
    private(set) var sketchSupportDatums: [ViewportDatum] {
        get { if case .sketchPlane(let v, _) = editingMode { v } else { [] } }
        set { if !newValue.isEmpty { editingMode = .sketchPlane(newValue, nil) } else if case .sketchPlane = editingMode { editingMode = .none } }
    }
    private var namedPartStart: NamedPartStart? {
        if case .sketchPlane(_, let draft) = editingMode { draft } else { nil }
    }
    var startingPartName: String? { namedPartStart?.name }
    private(set) var pathPlane: PathPlaneDraft? {
        get { if case .pathPlane(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .pathPlane(newValue) } else if case .pathPlane = editingMode { editingMode = .none } }
    }
    private(set) var midplane: MidplaneDraft? {
        get { if case .midplane(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .midplane(newValue) } else if case .midplane = editingMode { editingMode = .none } }
    }
    private(set) var angledPlane: AngledPlaneDraft? {
        get { if case .angledPlane(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .angledPlane(newValue) } else if case .angledPlane = editingMode { editingMode = .none } }
    }
    private(set) var vertexPlane: VertexPlaneDraft? {
        get { if case .vertexPlane(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .vertexPlane(newValue) } else if case .vertexPlane = editingMode { editingMode = .none } }
    }
    private(set) var faceRepair: FaceReferenceRepair? {
        get { if case .faceRepair(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .faceRepair(newValue) } else if case .faceRepair = editingMode { editingMode = .none } }
    }
    var command: ModelCommand? {
        get { if case .command(let v) = editingMode { v } else { nil } }
        set {
            if let drag = extrusionDepthDrag, newValue != drag.latest { extrusionDepthDrag = nil }
            if directBodyPlacement != nil, command != newValue { cancelDirectBodyPlacement() }
            if repeatDrag != nil, command != newValue { repeatDrag = nil }
            if command?.id != newValue?.id { linkedModelScrub = nil; inspectedLoftSection = nil }
            else if inspectedLoftSection != nil, command?.editingProfile != newValue?.editingProfile { inspectedLoftSection = nil }
            if let newValue { editingMode = .command(newValue) } else if case .command = editingMode { editingMode = .none }
        }
    }
    private(set) var isEditingParameters: Bool {
        get { if case .parameters = editingMode { true } else { false } }
        set { if newValue { editingMode = .parameters } else if case .parameters = editingMode { editingMode = .none } }
    }
    var inlineSolidDimensionDraft: InlineSolidDimensionDraft? {
        if case .inlineSolidDimension(let draft) = editingMode { return draft }
        return nil
    }
    private(set) var featureMove: FeatureMoveDraft? {
        get { if case .featureMove(let v) = editingMode { v } else { nil } }
        set { if let newValue { editingMode = .featureMove(newValue) } else if case .featureMove = editingMode { editingMode = .none } }
    }

    var independentInstance: CADID? {
        if case .independentInstance(let id) = editingMode { return id }
        return nil
    }

    var productConfigurationEditorID: UUID? {
        if case .productConfigurations(let id) = editingMode { return id }
        return nil
    }

    var manufacturingChecksEditorID: UUID? {
        if case .manufacturingChecks(let id) = editingMode { return id }
        return nil
    }

    private(set) var nativeInsertion: NativeInsertionDraft? {
        get { if case .nativeInsertion(let draft) = editingMode { draft } else { nil } }
        set {
            if let newValue { editingMode = .nativeInsertion(newValue) }
            else if case .nativeInsertion = editingMode { editingMode = .none }
        }
    }
    private var pendingNativeInsertionPicker = false
    private var pendingBodyGroupMove = false
    private var pendingComponentCreation = false
    private var pendingNamedPartCreation = false
    private var pendingComponentPlacement = false
    @Published private(set) var isPreparingBodyGroupMove = false
    @Published private(set) var isPreparingComponentPlacement = false
    enum PartLibraryRequest: Equatable { case browse, captureBodies, captureComponent }
    private var pendingPartLibrary: PartLibraryRequest?
    private var pendingPartsList = false
    private var pendingModelingWorkflows = false
    private var pendingCameraViews = false
    private var pendingImageExport: ImageExportSubject?
    private var pendingSaveOrExport = false
    @Published var saveOrExportRequest: SaveOrExportRequest?
    @Published var showsSavedCameraViews = false

    private(set) var sketchEdgeProjection: SketchEdgeProjectionDraft? {
        get { if case .projection(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .projection(newValue) } else if case .projection = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchMirror: SketchMirrorDraft? {
        get { if case .mirror(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .mirror(newValue) } else if case .mirror = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchMove: SketchMoveDraft? {
        get { if case .move(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .move(newValue) } else if case .move = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchPattern: SketchPatternDraft? {
        get { if case .pattern(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .pattern(newValue) } else if case .pattern = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchPaste: SketchPasteDraft? {
        get { if case .paste(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .paste(newValue) } else if case .paste = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchOutline: SketchOutlineDraft? {
        get { if case .outline(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .outline(newValue) } else if case .outline = sketchSubEditor { sketchSubEditor = nil } }
    }
    private(set) var sketchFillet: SketchFilletDraft? {
        get { if case .fillet(let v) = sketchSubEditor { v } else { nil } }
        set { if let newValue { sketchSubEditor = .fillet(newValue) } else if case .fillet = sketchSubEditor { sketchSubEditor = nil } }
    }
    var sketchRelation: SketchRelationDraft? {
        if case .relation(let draft) = sketchSubEditor { return draft }
        return nil
    }

    var sketchRectangleResize: SketchRectangleResizeDraft? {
        if case .resizeRectangle(let draft) = sketchSubEditor { return draft }
        return nil
    }

    var bodyPickRole: ModelCommand.BodyRole? {
        if case .body(let role, _) = modelPlacement { role } else { nil }
    }
    var isPickingBooleanTools: Bool { if case .booleanTools = modelPlacement { true } else { false } }
    private var stockScopeBeingPicked: StockScope? {
        if case .stockTargets(let scope, _, _) = modelPlacement { scope } else { nil }
    }
    var isPickingStockTargets: Bool { stockScopeBeingPicked != nil }
    var isPickingProfileCutTargets: Bool { stockScopeBeingPicked == .cut }
    var isPickingProfileJoinTargets: Bool { stockScopeBeingPicked == .join }
    var isPickingHoleStock: Bool { stockScopeBeingPicked == .hole }
    var isPickingSketchHoleStock: Bool { stockScopeBeingPicked == .sketchHole }
    var holePatternPick: HolePatternPick? {
        get { if case .holePattern(let p) = modelPlacement { p } else { nil } }
        set { if let newValue { modelPlacement = .holePattern(newValue) } else if case .holePattern = modelPlacement { modelPlacement = nil } }
    }
    private var holeOmissionSnapshot: Set<HolePatternPosition>? { if case .holeOmissions(let s) = modelPlacement { s } else { nil } }
    var isPickingHoleOmissions: Bool { holeOmissionSnapshot != nil }
    var isPickingPatternCenter: Bool { modelPlacement == .patternCenter }
    var isPickingModelPlaneFace: Bool { if case .modelPlaneFace = modelPlacement { true } else { false } }
    var alignmentReferencePick: ModelCommand.AlignmentRole? { if case .modelPlaneFace(let r) = modelPlacement { r } else { nil } }
    var isPickingRevolveAxisEdge: Bool { modelPlacement == .revolveAxisEdge }
    var sweepPathReplacementIndex: Int? { if case .sweepPathSegment(let index) = modelPlacement { index } else { nil } }
    var threadReferencePick: ModelCommand.ThreadReference? {
        if case .threadReference(let reference) = modelPlacement { reference } else { nil }
    }
    private var profileContourPickSnapshot: [CADID]? { if case .profileContours(let s) = modelPlacement { s } else { nil } }
    var isPickingProfileContour: Bool { profileContourPickSnapshot != nil }
    var isPickingProfileRegion: Bool { modelPlacement == .profileRegion }
    var isPickingDraftWalls: Bool { if case .draftWalls = modelPlacement { true } else { false } }
    var finishFaceEdgeScope: GeometryService.FaceBoundaryScope? {
        if case .finishFaceEdges(let scope) = modelPlacement { scope } else { nil }
    }
    private var hasActiveModelPlacement: Bool { modelPlacement != nil }

    init(geometry: GeometryService, recoveryRoot: URL = RecoveryStore.defaultRoot,
         recoveryDelay: Duration = .seconds(25), sketchSolver: SketchSolver = SketchSolver(),
         automaticSketchPreviewTimeout: Duration = .seconds(120)) {
        self.geometry = geometry; self.recoveryDelay = recoveryDelay; self.sketchSolver = sketchSolver
        self.automaticSketchPreviewTimeout = automaticSketchPreviewTimeout
        history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        part = history.current
        recovery = RecoveryStore.Session(root: recoveryRoot, id: history.sessionId)
    }

    var dirty: Bool { part.package.manifest.revision != savedRevision }
    var canSave: Bool { !saving && !openingNativeFile && !fileFinalizing }
    var canDuplicate: Bool { !openingNativeFile && !fileFinalizing && (!waitingForInitialContents || dirty || url != nil) }
    var isChoosingSketchPlane: Bool { !sketchSupportDatums.isEmpty }
    var isSolvingSketchDraft: Bool { solveDraft != nil }
    var isRebuildingSketch: Bool { sketch != nil && (isWorking || isSolvingSketchDraft) }
    var authoringPart: PartEvaluation { featureInsertion?.prefix ?? part }
    var hasNavigatorEntries: Bool {
        !authoringPart.package.manifest.components.isEmpty ||
            !authoringPart.package.manifest.features.isEmpty || !authoringPart.active.isEmpty
    }

    struct ComponentRow: Identifiable {
        let id: CADID?
        let name: String
    }

    struct ComponentPlacementDraft {
        let id = UUID()
        let componentID: CADID?
        let componentName: String
        let placement: ComponentPlacement
        let unit: LengthUnit
        fileprivate let bodyIDs: Set<CADID>
        fileprivate let revision: UInt64
    }

    struct ComponentPlacementHandleGuide {
        let pivot: SIMD3<Double>
        let rotationAxes: [SIMD3<Double>]
        let bodyIDs: Set<CADID>
    }

    struct ComponentPlacementVisual {
        let bodyIDs: Set<CADID>
        let translation: SIMD3<Double>
        let rotation: DirectBodyPlacementWorldRotation?
    }

    struct ComponentPlacementHandleEdit: Equatable {
        let id = UUID()
        let draftID: UUID
        let axis: Int
        let rotating: Bool
        let value: Double
    }

    struct ComponentAlignmentChoice: Identifiable {
        let id: ComponentAlignmentReference
        let title: String
        let ordinal: UInt32
    }

    struct ComponentAlignmentPicking {
        let kind: ComponentAlignmentReference.Kind
        let selectableBodies: Set<BodyVersion>
        let choosingSource: Bool
    }

    struct ComponentAlignmentDraft {
        let kind: ComponentAlignmentReference.Kind
        let base: ComponentPlacement
        let sources: [ComponentAlignmentChoice]
        let destinations: [ComponentAlignmentChoice]
        fileprivate let sourceBodies: Set<BodyVersion>
        fileprivate let destinationBodies: Set<BodyVersion>
        var source: ComponentAlignmentReference?
        var destination: ComponentAlignmentReference?
        var gap: Double? = 0
        var flip = false

        var canPreview: Bool { source != nil && destination != nil && gap != nil }
    }

    @Published private(set) var componentPlacementInput: ComponentPlacement?
    @Published private(set) var componentPlacementHandleEdit: ComponentPlacementHandleEdit?
    @Published private(set) var componentAlignment: ComponentAlignmentDraft?
    private var componentPlacementKeyPreviewTask: Task<Void, Never>?

    var componentPlacementDraft: ComponentPlacementDraft? {
        if case .componentPlacement(let draft) = editingMode { draft } else { nil }
    }

    var hasComponentPlacementReview: Bool { componentPlacementDraft != nil && confirmation != nil }

    private var allowsComponentAlignmentPicking: Bool {
        blueprintSplit == nil && viewportSection == nil && !showsStudio && !isShowingExplodedView
            && !commandSearch && !fileFinalizing
    }

    var canBeginComponentAlignment: Bool {
        guard let draft = componentPlacementDraft, !isWorking, !saving, !fileFinalizing, confirmation == nil,
              componentPlacementGesture == nil, componentPlacementInput != nil else { return false }
        return componentPlacementBodies(in: part, for: draft.componentID).contains { !draft.bodyIDs.contains($0.id) }
    }

    func beginComponentAlignment(_ kind: ComponentAlignmentReference.Kind = .face) {
        guard let draft = componentPlacementDraft, confirmation == nil, !saving, !fileFinalizing,
              !isWorking || isPreparingComponentPlacement, componentPlacementGesture == nil,
              let base = componentAlignment?.base ?? componentPlacementInput,
              componentAlignment?.kind != kind,
              part.package.manifest.revision == draft.revision else { return }
        retireComponentAlignmentPreview()
        cancelComponentPlacementHandle()
        var sources: [ComponentAlignmentChoice] = [], destinations: [ComponentAlignmentChoice] = []
        for body in componentPlacementBodies(in: part, for: draft.componentID) {
            let choices = componentAlignmentChoices(on: body, kind: kind)
            if draft.bodyIDs.contains(body.id) { sources += choices }
            else { destinations += choices }
        }
        componentAlignment = .init(kind: kind, base: base, sources: sources, destinations: destinations,
                                   sourceBodies: Set(sources.map(\.id.version)), destinationBodies: Set(destinations.map(\.id.version)))
    }

    func clearComponentAlignment() {
        guard componentAlignment != nil, !fileFinalizing else { return }
        if hasComponentPlacementReview { returnToEditorFromReview() }
        retireComponentAlignmentPreview()
        componentAlignment = nil
    }

    func setComponentAlignmentSource(_ reference: ComponentAlignmentReference?) {
        guard var alignment = componentAlignment, confirmation == nil, !fileFinalizing,
              reference != alignment.source,
              reference.map({ ref in alignment.sources.contains { $0.id == ref } }) ?? true else { return }
        retireComponentAlignmentPreview()
        alignment.source = reference; alignment.destination = nil
        componentAlignment = alignment
    }

    func setComponentAlignmentDestination(_ reference: ComponentAlignmentReference?) {
        guard var alignment = componentAlignment, confirmation == nil, !fileFinalizing, alignment.source != nil,
              reference != alignment.destination,
              reference.map({ ref in alignment.destinations.contains { $0.id == ref } }) ?? true else { return }
        retireComponentAlignmentPreview()
        alignment.destination = reference
        componentAlignment = alignment
        previewComponentAlignment()
    }

    func setComponentAlignmentOptions(gap: Double?, flip: Bool) {
        guard var alignment = componentAlignment, confirmation == nil, !fileFinalizing else { return }
        let enteredGap = gap.flatMap { ComponentPlacement.translationRange.contains($0) ? $0 : nil }
        let newGap: Double? = alignment.kind == .face ? enteredGap : 0
        let newFlip = alignment.kind == .point ? false : flip
        guard alignment.gap != newGap || alignment.flip != newFlip else { return }
        retireComponentAlignmentPreview()
        alignment.gap = newGap; alignment.flip = newFlip
        componentAlignment = alignment
        previewComponentAlignment()
    }

    @discardableResult
    func previewComponentAlignment() -> Task<Void, Never>? {
        guard let draft = componentPlacementDraft, let alignment = componentAlignment,
              let source = alignment.source, let destination = alignment.destination, let gap = alignment.gap,
              confirmation == nil, !isWorking, !saving, !fileFinalizing,
              part.package.manifest.revision == draft.revision else { return nil }
        let operation = run(previewing: true, then: { $0.isPreparingComponentPlacement = false }) { document in
            let result = try await document.history.prepareComponentAlignment(draft.componentID, moving: source,
                fixed: destination, from: alignment.base, gap: gap, flip: alignment.flip)
            try Task.checkCancellation()
            guard document.componentPlacementDraft?.id == draft.id else { return }
            document.review(result.candidate, fitComparison: true)
        }
        isPreparingComponentPlacement = true
        return operation
    }

    var componentAlignmentPicking: ComponentAlignmentPicking? {
        guard let alignment = componentAlignment, confirmation == nil, !saving, allowsComponentAlignmentPicking else { return nil }
        let choosingSource = alignment.source == nil
        return .init(kind: alignment.kind, selectableBodies: choosingSource ? alignment.sourceBodies : alignment.destinationBodies,
                     choosingSource: choosingSource)
    }

    var componentAlignmentHighlights: [Pick] {
        guard let alignment = componentAlignment, allowsComponentAlignmentPicking else { return [] }
        return [alignment.source, alignment.destination].compactMap { ref in
            guard let ref, let mesh = displayPart.assembledBody(ref.version)?.scene.mesh else { return nil }
            let key = switch ref.kind {
            case .face: mesh.preferredFaceReference(ref.key)
            case .edge: mesh.preferredEdgeReference(ref.key)
            case .point: ref.key
            }
            return Pick(kind: Self.componentAlignmentPickKind(ref.kind), version: ref.version, key: key)
        }
    }

    func pickComponentAlignment(_ pick: Pick) {
        guard let stage = componentAlignmentPicking, stage.selectableBodies.contains(pick.version),
              pick.kind == Self.componentAlignmentPickKind(stage.kind) else { return }
        let reference = ComponentAlignmentReference(version: pick.version, key: pick.key, kind: stage.kind)
        if stage.choosingSource { setComponentAlignmentSource(reference) }
        else { setComponentAlignmentDestination(reference) }
    }

    private func retireComponentAlignmentPreview() {
        if isPreparingComponentPlacement { cancelLoad() }
        error = nil
    }

    private static func componentAlignmentPickKind(_ kind: ComponentAlignmentReference.Kind) -> Pick.Kind {
        switch kind { case .face: .face; case .edge: .edge; case .point: .vertex }
    }

    private func componentAlignmentChoices(on body: EvaluatedBody, kind: ComponentAlignmentReference.Kind) -> [ComponentAlignmentChoice] {
        let mesh = body.scene.mesh
        let keys: [(UInt32, String)]
        let shape: String
        switch kind {
        case .face:
            shape = "Face"
            keys = mesh.planarFaceKeys.sorted().compactMap { ordinal in mesh.faceReferences[ordinal].map { (ordinal, $0) } }
        case .edge:
            shape = "Edge"
            keys = mesh.edges.filter { $0.isStraight && $0.role != .seam }.compactMap { edge in
                mesh.edgeReferences[edge.key].map { (edge.key, $0) }
            }
        case .point:
            shape = "Point"
            keys = mesh.vertexReferences.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        let owner = componentOwner(ofBody: body.id)
        let ownerName = componentRows.first { $0.id == owner }?.name ?? PartComponent.rootName
        let bodyName = bodyDisplayNames.label(for: body.id)
        var seen: Set<String> = []
        return keys.compactMap { ordinal, key in
            guard key.isProvenanceKey, seen.insert(key).inserted else { return nil }
            return .init(id: .init(version: body.version, key: key, kind: kind),
                         title: "\(ownerName) / \(bodyName) · \(shape) \(ordinal)", ordinal: ordinal)
        }
    }

    func canBeginComponentPlacement(_ id: CADID?) -> Bool {
        canManageComponents && workspace == .solid && !showsStudio && history.componentPlacementIssue(id) == nil
    }

    func requestComponentPlacement() {
        guard canBeginComponentPlacement(activeComponentID) else { return }
        if commandSearch { pendingComponentPlacement = true }
        else { componentPlacementRequest = UUID() }
    }

    func takeComponentPlacementRequest() -> Bool {
        defer { pendingComponentPlacement = false }
        return pendingComponentPlacement && canBeginComponentPlacement(activeComponentID)
    }

    func beginComponentPlacement(_ id: CADID?) {
        guard canBeginComponentPlacement(id), !commandSearch, let row = componentRows.first(where: { $0.id == id }) else { return }
        finishMeasurement(); saveViewForEditing()
        let manifest = part.package.manifest
        let bodies = Set(part.active.keys.filter { componentOwner(ofBody: $0) == id })
        editingMode = .componentPlacement(.init(componentID: id, componentName: row.name,
                                                placement: manifest.componentPlacement(id), unit: unit, bodyIDs: bodies,
                                                revision: manifest.revision))
        componentPlacementInput = componentPlacementDraft?.placement
        componentPlacementHandleEdit = nil
        picks = []; error = nil; viewportGeneration = UUID()
        if allowsComponentPlacementHandles { fit() }
    }

    @discardableResult
    func previewComponentPlacement(_ translation: SIMD3<Double>, rotation: SIMD3<Double>,
                                   draftID: UUID) -> Task<Void, Never>? {
        guard let draft = componentPlacementDraft, draft.id == draftID, !isWorking, !saving, confirmation == nil,
              componentPlacementGesture == nil, componentAlignment == nil,
              part.package.manifest.revision == draft.revision else { return nil }
        let placement = ComponentPlacement(translation: translation, rotation: rotation)
        componentPlacementInput = (try? placement.validate()) == nil ? nil : placement
        let operation = run(previewing: true, then: { $0.isPreparingComponentPlacement = false }) { document in
            let candidate = try await document.history.prepareComponentPlacement(draft.componentID, placement: placement)
            try Task.checkCancellation()
            guard document.componentPlacementDraft?.id == draftID else { return }
            document.review(candidate, fitComparison: true)
        }
        isPreparingComponentPlacement = true
        return operation
    }

    func updateComponentPlacementInput(_ placement: ComponentPlacement?, draftID: UUID) {
        guard componentPlacementDraft?.id == draftID, confirmation == nil, !isWorking,
              componentPlacementGesture == nil, componentAlignment == nil, componentPlacementInput != placement else { return }
        componentPlacementKeyPreviewTask?.cancel(); componentPlacementKeyPreviewTask = nil
        componentPlacementInput = placement; error = nil
    }

    private var allowsComponentPlacementHandles: Bool {
        componentPlacementDraft != nil && componentAlignment == nil && confirmation == nil && blueprintSplit == nil && viewportSection == nil
            && !showsStudio && !isShowingExplodedView
    }

    var componentPlacementHandleGuide: ComponentPlacementHandleGuide? {
        guard allowsComponentPlacementHandles, !isWorking, !saving, !fileFinalizing, !commandSearch,
              let draft = componentPlacementDraft, let input = componentPlacementInput,
              part.package.manifest.revision == draft.revision else { return nil }
        let shown = componentPlacementGesture?.proposed ?? input
        return ComponentPlacementHandleGuide(pivot: shown.translation, rotationAxes: Self.eulerAxes(for: shown.rotation),
                                             bodyIDs: draft.bodyIDs)
    }

    var componentPlacementVisual: ComponentPlacementVisual? {
        guard allowsComponentPlacementHandles, let draft = componentPlacementDraft,
              let shown = componentPlacementGesture?.proposed ?? componentPlacementInput,
              error == nil || componentPlacementGesture != nil else { return nil }
        let translation = shown.translation - draft.placement.translation
        let rotation: DirectBodyPlacementWorldRotation?
        if shown.rotation == draft.placement.rotation {
            rotation = nil
        } else {
            let difference = shown.rigidPose.rotation * draft.placement.rigidPose.rotation.inverse
            let axis = difference.real < 0 ? -difference.imag : difference.imag
            let length = simd_length(axis)
            rotation = length > 0
                ? .init(pivot: draft.placement.translation, axis: axis / length,
                        angle: 2 * atan2(length, abs(difference.real))) : nil
        }
        guard translation != .zero || rotation != nil else { return nil }
        return ComponentPlacementVisual(bodyIDs: draft.bodyIDs, translation: translation, rotation: rotation)
    }

    var isComponentPlacementHandleActive: Bool { componentPlacementGesture != nil }
    var componentTranslationAxis: Int? {
        guard let gesture = componentPlacementGesture, !gesture.rotating else { return nil }
        return gesture.axis
    }
    var componentRotationAxis: Int? {
        guard let gesture = componentPlacementGesture, gesture.rotating else { return nil }
        return gesture.axis
    }
    var componentRotationAngle: Double? {
        guard let gesture = componentPlacementGesture, gesture.rotating else { return nil }
        return gesture.proposed.rotation[gesture.axis]
    }

    func beginComponentPlacementHandle(axis: Int, rotating: Bool) -> Bool {
        guard (0..<3).contains(axis), componentPlacementGesture == nil,
              componentPlacementHandleGuide != nil, let draft = componentPlacementDraft, let input = componentPlacementInput else { return false }
        componentPlacementKeyPreviewTask?.cancel(); componentPlacementKeyPreviewTask = nil
        error = nil
        componentPlacementGesture = .init(draftID: draft.id, original: input, axis: axis, rotating: rotating, proposed: input)
        return true
    }

    func updateComponentPlacementHandle(_ offset: Double) {
        guard var gesture = componentPlacementGesture, offset.isFinite else { return }
        guard componentPlacementHandleGuide != nil else { cancelComponentPlacementHandle(); return }
        let adjusted = componentPlacement(gesture.original, offset: offset, axis: gesture.axis, rotating: gesture.rotating)
        guard gesture.proposed != adjusted else { return }
        gesture.proposed = adjusted; componentPlacementGesture = gesture
    }

    func finishComponentPlacementHandle() {
        guard let gesture = componentPlacementGesture else { return }
        componentPlacementGesture = nil
        guard componentPlacementHandleGuide != nil, gesture.proposed != gesture.original else { return }
        acceptComponentHandleValue(gesture.proposed, draftID: gesture.draftID, axis: gesture.axis, rotating: gesture.rotating)
        guard gesture.proposed != componentPlacementDraft?.placement else { return }
        previewComponentPlacement(gesture.proposed.translation, rotation: gesture.proposed.rotation, draftID: gesture.draftID)
    }

    @discardableResult
    func cancelComponentPlacementHandle() -> Bool {
        let active = componentPlacementGesture != nil
        if active { componentPlacementGesture = nil }
        componentPlacementKeyPreviewTask?.cancel(); componentPlacementKeyPreviewTask = nil
        return active
    }

    func stepComponentPlacementHandle(axis: Int, rotating: Bool, direction: Int, coarse: Bool) -> Bool {
        guard (0..<3).contains(axis), direction == -1 || direction == 1, componentPlacementGesture == nil,
              componentPlacementHandleGuide != nil, let draft = componentPlacementDraft, let input = componentPlacementInput else { return false }
        let unit = rotating ? Double.pi / 180 : 1
        let stepped = componentPlacement(input, offset: Double(direction) * unit * (coarse ? 10 : 1), axis: axis, rotating: rotating)
        guard stepped != input else { return true }
        acceptComponentHandleValue(stepped, draftID: draft.id, axis: axis, rotating: rotating)
        componentPlacementKeyPreviewTask?.cancel()
        componentPlacementKeyPreviewTask = nil
        guard stepped != draft.placement else { return true }
        // Arrow repeats can finish before starting one exact native transaction.
        componentPlacementKeyPreviewTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, self.componentPlacementInput == stepped, self.componentPlacementHandleGuide != nil else { return }
            self.componentPlacementKeyPreviewTask = nil
            self.previewComponentPlacement(stepped.translation, rotation: stepped.rotation, draftID: draft.id)
        }
        return true
    }

    private func componentPlacement(_ original: ComponentPlacement, offset: Double, axis: Int, rotating: Bool) -> ComponentPlacement {
        var translation = original.translation, rotation = original.rotation
        if rotating {
            let range = ComponentPlacement.rotationRange
            rotation[axis] = min(range.upperBound, max(range.lowerBound, rotation[axis] + offset))
        } else {
            let range = ComponentPlacement.translationRange
            translation[axis] = min(range.upperBound, max(range.lowerBound, translation[axis] + offset))
        }
        return ComponentPlacement(translation: translation, rotation: rotation)
    }

    private func acceptComponentHandleValue(_ placement: ComponentPlacement, draftID: UUID, axis: Int, rotating: Bool) {
        componentPlacementInput = placement
        componentPlacementHandleEdit = .init(draftID: draftID, axis: axis, rotating: rotating,
                                             value: rotating ? placement.rotation[axis] : placement.translation[axis])
        error = nil
    }

    var componentRows: [ComponentRow] {
        let components = part.package.manifest.components
        return [ComponentRow(id: nil, name: components.first?.name ?? PartComponent.rootName)]
            + components.dropFirst().map { ComponentRow(id: $0.id, name: $0.name) }
    }

    var canManageComponents: Bool { !editing && !saving && !openingNativeFile && !waitingForInitialContents && !isExporting }
    var canStartNamedPart: Bool {
        canManageComponents && saveOrExportRequest == nil && exportRequest == nil
            && componentRows.count < PartComponent.maximumCount
    }

    private var componentOwnership: (features: [CADID: CADID], bodies: [CADID: CADID]) {
        if let indexed = manifestCache.componentOwnership { return indexed }
        let indexed = part.package.manifest.componentOwnership
        manifestCache.componentOwnership = indexed
        return indexed
    }

    func componentOwner(ofFeature id: CADID) -> CADID? { componentOwnership.features[id] }
    func componentOwner(ofBody id: CADID) -> CADID? { componentOwnership.bodies[id] }

    private var effectiveComponentID: CADID? { activeComponentID ?? part.package.manifest.components.first?.id }

    private func updateComponentContext(_ id: CADID?) {
        guard activeComponentID != id else { return }
        activeComponentID = id
        viewportGeneration = UUID()
    }

    var showsComponentSelection: Bool {
        activeComponentID != nil && selectedFeature == nil && selectedBody == nil && picks.isEmpty &&
        !editing && measurementMode == nil && !showsStudio && viewportSection == nil && blueprintSplit == nil &&
        componentIsVisible(activeComponentID)
    }

    func selectNavigatorComponent(_ id: CADID?) {
        guard canManageComponents else { return }
        if activeComponentID != id { activateComponent(id); return }
        finishMeasurement()
        picks = []; selectedFeature = nil; selectedBody = nil
    }

    func zoomToActiveComponent() {
        guard showsComponentSelection else { return }
        var bounds = ViewBounds()
        for body in visibleGeometry where componentOwner(ofBody: body.id) == activeComponentID {
            bounds.include(body.scene.properties)
        }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraAnimations()
        camera.fit(minimum: minimum, maximum: maximum)
    }

    func activateComponent(_ id: CADID?) {
        guard canManageComponents, componentRows.contains(where: { $0.id == id }), activeComponentID != id else { return }
        finishMeasurement()
        picks = []; selectedFeature = nil; selectedBody = nil
        updateComponentContext(id)
    }

    func componentIsVisible(_ id: CADID?) -> Bool { !hiddenComponentIDs.contains(id) }

    var hasComponentVisibilityChange: Bool {
        if case .component? = bodyIsolation?.scope { return true }
        return !hiddenComponentIDs.isEmpty
    }

    func setComponentVisible(_ shown: Bool, for id: CADID?) {
        guard canManageComponents, componentRows.contains(where: { $0.id == id }), componentIsVisible(id) != shown else { return }
        if shown {
            hiddenComponentIDs.remove(id)
        } else {
            hiddenComponentIDs.insert(id)
            if let scope = bodyIsolation?.scope, scope == .component(id) || !hasIsolatedGeometry(scope) { exitBodyIsolation() }
        }
        refreshComponentVisibility()
    }

    func canIsolateComponent(_ id: CADID?) -> Bool {
        canManageComponents && !commandSearch && bodyIsolation?.scope != .component(id)
            && componentRows.contains(where: { $0.id == id }) && componentHasVisibleGeometry(id)
    }

    func isolateComponent(_ id: CADID?) {
        guard canIsolateComponent(id) else { return }
        hiddenComponentIDs.remove(id)
        stopCameraAnimations()
        bodyIsolation = BodyIsolation(scope: .component(id), previousCamera: bodyIsolation?.previousCamera ?? camera)
        refreshComponentVisibility()
        fit()
    }

    func showAllComponents() {
        guard canManageComponents, hasComponentVisibilityChange else { return }
        hiddenComponentIDs.removeAll()
        if case .component? = bodyIsolation?.scope { exitBodyIsolation() }
        refreshComponentVisibility()
    }

    private func resetComponentView() {
        updateComponentContext(nil)
        hiddenComponentIDs.removeAll()
        componentViewReset = UUID()
    }

    private func componentHasVisibleGeometry(_ id: CADID?) -> Bool {
        part.active.contains { body, version in
            componentOwner(ofBody: body) == id && visibleBodyIDs.contains(body)
                && !temporarilyHiddenBodyIDs.contains(body) && part.assembledBody(version) != nil
        } || part.sketches.keys.contains {
            componentOwner(ofFeature: $0) == id && part.sketchVisible($0)
        }
    }

    private func isBodyComponentVisible(_ id: CADID) -> Bool {
        hiddenComponentIDs.isEmpty || componentIsVisible(componentOwner(ofBody: id))
    }

    private func sameComponentPose(_ lhs: AssemblyRigidPose, _ rhs: AssemblyRigidPose) -> Bool {
        lhs.translation == rhs.translation &&
            (lhs.rotation.vector == rhs.rotation.vector || lhs.rotation.vector == -rhs.rotation.vector)
    }

    private func refreshComponentVisibility() {
        let visible = Set(visibleGeometry.map(\.id))
        picks = picks.filter { visible.contains($0.version.bodyId) }
        if let selectedBody, !visible.contains(selectedBody) { self.selectedBody = picks.last?.version.bodyId }
        if let selectedFeature {
            let owner = componentOwner(ofFeature: selectedFeature)
            if !componentIsVisible(owner) || (showsComponentIsolation && bodyIsolation?.scope != .component(owner)) {
                self.selectedFeature = nil
            }
        }
        if measuresSketchPoints { refreshSketchPointMeasurement() }
        viewportGeneration = UUID()
    }

    func requestComponentCreation() {
        guard canManageComponents else { return }
        if commandSearch { pendingComponentCreation = true }
        else { componentCreationRequest = UUID() }
    }

    func takeComponentCreationRequest() -> Bool {
        defer { pendingComponentCreation = false }
        return pendingComponentCreation && canManageComponents
    }

    func requestNamedPartCreation() {
        guard canStartNamedPart else { return }
        if commandSearch { pendingNamedPartCreation = true }
        else { namedPartCreationRequest = UUID() }
    }

    func takeNamedPartCreationRequest() -> Bool {
        defer { pendingNamedPartCreation = false }
        return pendingNamedPartCreation && canStartNamedPart
    }

    @discardableResult
    func createComponent(named name: String) -> Task<Void, Never>? {
        guard canManageComponents else { return nil }
        return run { document in
            let (candidate, id) = try await document.history.prepareCreateComponent(name: name)
            try Task.checkCancellation()
            document.finishMeasurement()
            try document.accept(candidate)
            document.selectedFeature = nil; document.selectedBody = nil
            document.updateComponentContext(id)
        }
    }

    @discardableResult
    func renameComponent(_ id: CADID?, to name: String) -> Task<Void, Never>? {
        guard canManageComponents else { return nil }
        return run { document in
            let candidate = try await document.history.prepareRenameComponent(id, name: name)
            try Task.checkCancellation()
            try document.accept(candidate)
        }
    }

    private func belongsToActiveComponent(feature id: CADID) -> Bool {
        componentOwner(ofFeature: id) == activeComponentID
    }

    private func belongsToActiveComponent(body id: CADID) -> Bool {
        componentOwner(ofBody: id) == activeComponentID
    }

    private func componentBodies(before feature: CADID? = nil) -> [EvaluatedBody] {
        (feature.map { authoringPart.bodies(before: $0) } ?? authoringPart.bodies)
            .filter { belongsToActiveComponent(body: $0.id) }
    }

    private var componentVisibleBodies: [EvaluatedBody] {
        authoringPart.visibleBodies.filter { belongsToActiveComponent(body: $0.id) }
    }

    private var componentFocusedBodies: [EvaluatedBody] {
        focusedBodies.filter { belongsToActiveComponent(body: $0.id) }
    }

    func hasComponentProfile(_ id: CADID) -> Bool { belongsToActiveComponent(feature: id) && hasProfileGeometry(id) }
    var canStartFeature: Bool {
        if case .none = editingMode {
            return !isWorking && confirmation == nil && pendingImport == nil && !fileFinalizing
                && explodedEditorID == nil && !isShowingExplodedView && compoundState == nil && linkageState == nil && !suspensionOpen && assemblyMotionEditorID == nil && motorEditorID == nil
                && modelingPlan?.isActive != true
        }
        return false
    }
    var canInspectTimelineChange: Bool { !editing && workspace == .solid && !showsStudio && !commandSearch }
    var editing: Bool { featureInsertion != nil || !canStartFeature }
    var hasCloseableDraft: Bool { editing && linkageState == nil && compoundState == nil && (explodedEditorID != nil || !isShowingExplodedView) }
    private var canTraverseSketchHistory: Bool {
        showsSketchCanvas && !isWorking && !fileFinalizing && !commandSearch && solveDraft == nil && !hasSketchPreviewCommand
    }
    var canUndo: Bool { sketch == nil ? !editing && history.canUndo : canTraverseSketchHistory && sketchHistory.canUndo }
    var canRedo: Bool { sketch == nil ? !editing && history.canRedo : canTraverseSketchHistory && sketchHistory.canRedo }
    var canApplyPreview: Bool {
        repeatDrag == nil && extrusionDepthDrag == nil && !isDirectBodyPlacementActive && !isCapturingIntersectingProfileTargets && preview != nil && previewMatchesInputs
            && !isWorking && confirmation == nil && inputIssue == nil
            && (inlineSolidDimensionDraft == nil || inlineSolidDimensionIsCurrent)
    }
    var canPreviewCommand: Bool {
        repeatDrag == nil && extrusionDepthDrag == nil && !isDirectBodyPlacementActive && !isCapturingIntersectingProfileTargets && command != nil && !isWorking
            && !isPlacingHolePoint && modelPlacement == nil && confirmation == nil
            && command?.awaitsSketchHandoffChoice != true
            && !isCheckingVariableFilletEndpoints && (command?.kind != .shell || !isCheckingShellOpenings)
            && (command?.kind != .draft || (command?.draftNeutral != nil && command?.draftWalls.isEmpty == false))
            && (command?.kind != .thread || (command?.threadWall != nil && command?.threadRim != nil))
    }
    var canPickInViewport: Bool {
        if motorEditorID != nil { return false }
        if assemblyMotionEditorID != nil { return assemblyMotionFaceRequest != nil && !isWorking }
        if faceRepair?.preview != nil || hasConstructionRepairPreview { return false }
        return extrusionDepthDrag == nil && !isDirectBodyPlacementActive && !isShowingExplodedView && explodedEditorID == nil && !isEditingParameters && featureMove == nil
            && inlineSolidDimensionDraft == nil && componentPlacementDraft == nil
            && independentInstance == nil && nativeInsertion == nil && productConfigurationEditorID == nil && confirmation == nil
            && manufacturingChecksEditorID == nil && modelingPlan?.isActive != true
            && (faceRepair != nil || (!isWorking && preview == nil && (sketch == nil || sketchEdgeProjection != nil)))
    }
    var unit: LengthUnit { part.package.manifest.displayLengthUnit }
    var documentParameters: [DocumentParameter] { part.package.manifest.parameters ?? [] }
    var canEditParameters: Bool { !editing && !commandSearch }

    struct DependencyParameterReveal: Equatable {
        let name: String
        private let request = UUID()

        init(name: String) { self.name = name }
    }

    struct DependencyInspectorRequest {
        let root: DependencyNode.ID
        let direction: DependencyTrace.Direction
    }

    var dependencySelection: DependencyNode.ID? {
        let manifest = part.package.manifest
        if let sketch {
            return manifest.features.contains(where: { $0.id == sketch.id }) ? .feature(sketch.id) : nil
        }
        if let selectedFeature, manifest.features.contains(where: { $0.id == selectedFeature }) { return .feature(selectedFeature) }
        if let selectedBody, manifest.bodies.contains(where: { $0.id == selectedBody }) { return .body(selectedBody) }
        if let last = manifest.features.last { return .feature(last.id) }
        guard let first = manifest.parameters?.first else { return nil }
        return dependencyParameter(named: first.name)
    }

    private func dependencyParameter(named name: String) -> DependencyNode.ID {
        part.package.manifest.parameterIdentity(named: name).map(DependencyNode.ID.parameter) ?? .legacyParameter(name)
    }

    func requestParameterDependencies(named name: String) {
        guard documentParameters.contains(where: { $0.name == name }) else { return }
        requestDependencyInspector(dependencyParameter(named: name), direction: .outputs)
    }

    func requestDependencyInspector(_ target: DependencyNode.ID? = nil, direction: DependencyTrace.Direction = .inputs) {
        guard !fileFinalizing, let selected = target ?? dependencySelection else { return }
        dependencyInspectorRequest = DependencyInspectorRequest(root: selected, direction: direction)
    }

    func canRevealDependency(_ id: DependencyNode.ID) -> Bool {
        guard !isWorking, !fileFinalizing, !commandSearch else { return false }
        switch id {
        case .parameter, .legacyParameter:
            return canEditParameters && dependencyParameterName(id) != nil
        case .feature(let feature):
            return !editing && part.package.manifest.features.contains { $0.id == feature }
        case .body(let body):
            return !editing && part.active[body] != nil
        default: return false
        }
    }

    func revealDependency(_ id: DependencyNode.ID) {
        guard canRevealDependency(id) else { return }
        switch id {
        case .parameter, .legacyParameter:
            guard let name = dependencyParameterName(id) else { return }
            beginParameterEditing()
            dependencyParameterReveal = DependencyParameterReveal(name: name)
        case .feature(let feature):
            finishMeasurement(); selectFeature(feature)
        case .body(let body):
            finishMeasurement(); selectBody(body)
        default: break
        }
    }

    private func dependencyParameterName(_ id: DependencyNode.ID) -> String? {
        let name: String?
        switch id {
        case .parameter(let parameter): name = part.package.manifest.parameterName(for: parameter)
        case .legacyParameter(let legacy): name = legacy
        default: return nil
        }
        guard let name, documentParameters.contains(where: { $0.name == name }) else { return nil }
        return name
    }

    func beginParameterEditing() {
        guard canEditParameters else { return }
        dependencyParameterReveal = nil
        if !measuresSketchPoints { finishMeasurement() }
        error = nil; reviewView = .proposed; isEditingParameters = true; viewportGeneration = UUID()
    }

    func previewParameterChanges(_ manifest: PartManifest) {
        guard isEditingParameters, confirmation == nil, !isWorking, !fileFinalizing else { return }
        automaticPreview = true; reviewView = .proposed; requestParameterPreview(manifest)
    }

    func parameterDraftChanged(_ manifest: PartManifest?) {
        guard isEditingParameters, automaticPreview, confirmation == nil, !fileFinalizing else { return }
        updateParameterPreview(manifest, liveUpdate: false)
    }

    func previewParameterScrub(_ manifest: PartManifest?) {
        guard isEditingParameters, confirmation == nil, !fileFinalizing, !isWorking || isPreviewing else { return }
        automaticPreview = true; reviewView = .proposed; updateParameterPreview(manifest, liveUpdate: true)
    }

    private func updateParameterPreview(_ manifest: PartManifest?, liveUpdate: Bool) {
        if let manifest, manifest != part.package.manifest {
            // Returning to the last verified draft needs no new solve. Never promote
            // a transient result, a saved copy's former candidate or a stale revision.
            if manifest == parameterPreviewManifest, settledPreview != nil,
               manifest.documentId == part.package.manifest.documentId, manifest.revision == part.package.manifest.revision {
                if isPreviewing { cancelLoad(keepingPreview: true) }
                if !previewMatchesInputs {
                    error = nil; profileIssues = []; previewMatchesInputs = true; viewportGeneration = UUID()
                }
            } else {
                requestParameterPreview(manifest, delay: liveUpdate ? .zero : .milliseconds(180), liveUpdate: liveUpdate)
            }
        } else {
            cancelLoad(keepingPreview: true); previewMatchesInputs = false; error = nil
            if manifest != nil { settledPreview = nil }
            viewportGeneration = UUID()
        }
    }

    func canApplyParameterPreview(_ manifest: PartManifest) -> Bool {
        isEditingParameters && canApplyPreview && manifest == parameterPreviewManifest
    }
    func applyParameterPreview(_ manifest: PartManifest) { if canApplyParameterPreview(manifest) { applyPreview() } }

    private func requestParameterPreview(_ manifest: PartManifest, delay: Duration = .zero, liveUpdate: Bool = false) {
        previewMatchesInputs = false; error = nil
        queuePreview(.parameters(manifest), delay: delay, allowsTransientResult: liveUpdate)
    }

    func applyParameters(_ values: [DocumentParameter], onReady: @escaping () -> Void, onError: @escaping (String) -> Void) {
        var manifest = part.package.manifest; manifest.setParameters(values)
        applyParameterChanges(manifest, onReady: onReady, onError: onError)
    }

    func applyParameterChanges(_ manifest: PartManifest, onReady: @escaping () -> Void, onError: @escaping (String) -> Void) {
        guard !editing else { return }
        guard manifest != part.package.manifest else { onReady(); return }
        run { document in
            do {
                let candidate = try await document.prepareParameterCandidate(manifest)
                if candidate.downstreamProblems.isEmpty { try document.accept(candidate) } else { document.review(candidate) }
                onReady()
            } catch is CancellationError {}
            catch { onError(error.localizedDescription) }
        }
    }

    func prepareParameterCandidate(_ manifest: PartManifest) async throws -> PartHistory.Candidate {
        var package = part.package
        guard manifest.documentId == package.manifest.documentId, manifest.revision == package.manifest.revision else {
            throw ModelInputError("The document changed while the parameter editor was open. Reopen the editor to load the current values.")
        }
        package.manifest = manifest
        let candidate = try await history.prepareParameterEdit(package)
        try Task.checkCancellation()
        return candidate
    }

    var canBeginManufacturingChecks: Bool {
        canStartFeature && featureInsertion == nil && !saving && !isExporting && exportRequest == nil && !commandSearch
            && !part.active.isEmpty
    }

    var manufacturingChecksReport: ManufacturingChecks.Report? {
        guard manufacturingChecksEditorID != nil, let report = savedManufacturingChecksReport,
              report.evaluationID == part.evaluationID, report.documentID == part.package.manifest.documentId,
              report.revision == part.package.manifest.revision else { return nil }
        return report
    }

    var selectedManufacturingFindingID: String? { selectedManufacturingFinding?.id }

    var selectedManufacturingFinding: ManufacturingChecks.Finding? {
        guard let id = manufacturingFindingID else { return nil }
        return manufacturingChecksReport?.findings.first { $0.id == id }
    }

    var manufacturingHighlightedBodyIDs: Set<CADID> {
        Set(selectedManufacturingFinding?.bodyIDs ?? [])
    }

    private var currentManufacturingCorrection: ManufacturingCorrectionPreview? {
        guard let preview = manufacturingCorrectionPreview, let report = manufacturingChecksReport,
              preview.reportID == report.id, preview.sourceEvaluationID == report.evaluationID,
              preview.findingID == manufacturingFindingID, preview.updatedReport.settings == report.settings else { return nil }
        return preview
    }

    var manufacturingCorrectionReport: ManufacturingChecks.Report? { currentManufacturingCorrection?.updatedReport }

    var canApplyManufacturingCorrection: Bool {
        showsManufacturingCorrection && currentManufacturingCorrection != nil && !isWorking && !saving && !fileFinalizing
    }

    private(set) var initialManufacturingSettings = ManufacturingChecks.Settings.defaults(for: .fdm)

    func beginManufacturingChecks() {
        beginManufacturingChecks(settings: .defaults(for: .fdm))
    }

    func beginManufacturingChecks(settings: ManufacturingChecks.Settings) {
        guard canBeginManufacturingChecks else { return }
        initialManufacturingSettings = settings
        finishMeasurement(); saveViewForEditing()
        error = nil; editingMode = .manufacturingChecks(UUID()); viewportGeneration = UUID()
    }

    func cancelManufacturingChecks() {
        guard manufacturingChecksEditorID != nil, !fileFinalizing else { return }
        cancelLoad(); closeEditor(restoringSketchSelection: true); error = nil
    }

    func invalidateManufacturingChecks() {
        guard manufacturingChecksEditorID != nil, !fileFinalizing else { return }
        if isPreviewing { cancelLoad() }
        clearManufacturingChecks(); error = nil
    }

    private func clearManufacturingChecks() {
        savedManufacturingChecksReport = nil; manufacturingFindingID = nil
        manufacturingCorrectionPreview = nil; showsManufacturingCorrection = false
        viewportGeneration = UUID()
    }

    @discardableResult
    func runManufacturingChecks(_ settings: ManufacturingChecks.Settings) -> Task<Void, Never>? {
        guard let editor = manufacturingChecksEditorID, !isWorking, !saving, !fileFinalizing else { return nil }
        invalidateManufacturingChecks()
        let source = part
        return run(previewing: true) { document in
            let report = try await ManufacturingChecks.evaluate(source, settings: settings, using: document.geometry)
            try Task.checkCancellation()
            guard document.manufacturingChecksEditorID == editor, document.part.evaluationID == report.evaluationID,
                  report.documentID == document.part.package.manifest.documentId,
                  report.revision == document.part.package.manifest.revision else { return }
            document.savedManufacturingChecksReport = report
        }
    }

    func selectManufacturingFinding(_ id: String?) {
        guard let report = manufacturingChecksReport, !fileFinalizing, id != manufacturingFindingID,
              id == nil || report.findings.contains(where: { $0.id == id }) else { return }
        if isPreviewing { cancelLoad() }
        manufacturingFindingID = id; manufacturingCorrectionPreview = nil; showsManufacturingCorrection = false
        error = nil; viewportGeneration = UUID()
    }

    func fitManufacturingFinding() {
        let ids = manufacturingHighlightedBodyIDs
        var bounds = ViewBounds()
        for body in visibleGeometry where ids.contains(body.id) { bounds.include(body.scene.properties) }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraAnimations(); camera.fit(minimum: minimum, maximum: maximum)
    }

    func openManufacturingFindingFeature() {
        guard !isWorking, !fileFinalizing, let featureID = selectedManufacturingFinding?.featureID else { return }
        cancelManufacturingChecks(); selectFeature(featureID)
    }

    @discardableResult
    func previewManufacturingCorrection() -> Task<Void, Never>? {
        guard let editor = manufacturingChecksEditorID, let report = manufacturingChecksReport,
              let finding = selectedManufacturingFinding, finding.correction != nil, !isWorking, !saving, !fileFinalizing else { return nil }
        manufacturingCorrectionPreview = nil; showsManufacturingCorrection = false; viewportGeneration = UUID()
        return run(previewing: true) { document in
            let preview = try await document.history.prepareManufacturingCorrection(in: report, findingID: finding.id)
            try Task.checkCancellation()
            guard document.manufacturingChecksEditorID == editor, document.manufacturingChecksReport?.id == preview.reportID,
                  document.manufacturingFindingID == preview.findingID, document.part.evaluationID == preview.sourceEvaluationID else { return }
            document.manufacturingCorrectionPreview = preview
            document.showsManufacturingCorrection = true
            document.viewportGeneration = UUID()
        }
    }

    func showCurrentManufacturingGeometry() { setManufacturingCorrectionVisible(false) }

    func showManufacturingCorrectionPreview() { setManufacturingCorrectionVisible(true) }

    private func setManufacturingCorrectionVisible(_ visible: Bool) {
        guard currentManufacturingCorrection != nil, !isWorking, !fileFinalizing, showsManufacturingCorrection != visible else { return }
        showsManufacturingCorrection = visible; viewportGeneration = UUID()
    }

    func applyManufacturingCorrection() {
        guard canApplyManufacturingCorrection, let preview = currentManufacturingCorrection else { return }
        do { try accept(preview.candidate, selection: preview.featureID) }
        catch { report(error) }
    }

    var productConfigurations: [ModelConfiguration] { part.package.manifest.configurations }
    var canEditProductConfigurations: Bool {
        canStartFeature && featureInsertion == nil && !saving && !commandSearch
            && (!documentParameters.isEmpty || !productConfigurations.isEmpty)
    }
    var productConfigurationComparison: ConfigurationComparison? {
        guard let comparison = savedConfigurationComparison, history.configurationComparisonIsCurrent(comparison) else { return nil }
        return comparison
    }
    private var productConfigurationPreview: PartEvaluation? {
        guard let id = productConfigurationPreviewID else { return nil }
        return productConfigurationComparison?.rows.first { $0.id == id && $0.error == nil }?.result
    }
    var canApplyProductConfiguration: Bool {
        productConfigurationEditorID != nil && !isWorking && !saving && !fileFinalizing && productConfigurationPreview != nil
    }

    func beginProductConfigurations() {
        guard canEditProductConfigurations else { return }
        finishMeasurement(); saveViewForEditing()
        error = nil; editingMode = .productConfigurations(UUID()); viewportGeneration = UUID()
    }

    func cancelProductConfigurations() {
        guard productConfigurationEditorID != nil, !fileFinalizing else { return }
        cancelLoad(); closeEditor(restoringSketchSelection: true); error = nil
    }

    func captureProductConfiguration(name: String, replacing id: CADID? = nil) {
        changeProductConfigurations { _ = try $0.captureConfiguration(name: name, replacing: id) }
    }

    func editProductConfiguration(_ id: CADID, name: String, overriding: [CADID: ParameterFormula]) {
        changeProductConfigurations { try $0.editConfiguration(id, name: name, overriding: overriding) }
    }

    func updateConfigurationRules(_ rules: [ConfigurationRule]) {
        changeProductConfigurations { try $0.setConfigurationRules(rules) }
    }

    func removeProductConfiguration(_ id: CADID) {
        changeProductConfigurations { try $0.removeConfiguration(id) }
    }

    private func changeProductConfigurations(_ change: (inout PartManifest) throws -> Void) {
        guard let editor = productConfigurationEditorID, !isWorking, !saving, !fileFinalizing else { return }
        do {
            var manifest = part.package.manifest
            try change(&manifest)
            guard manifest != part.package.manifest else { error = nil; return }
            if configurationArchiveRequest != nil { cancelExport() }
            run { document in
                let candidate = try await document.prepareParameterCandidate(manifest)
                guard document.productConfigurationEditorID == editor else { return }
                guard candidate.downstreamProblems.isEmpty else {
                    throw ModelInputError(candidate.downstreamProblems.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
                }
                try document.accept(candidate, retainingConfigurationEditor: true)
            }
        } catch { report(error) }
    }

    func clearProductConfigurationComparison() {
        guard productConfigurationEditorID != nil else { return }
        if configurationArchiveRequest != nil { cancelExport() }
        history.invalidateConfigurationComparison()
        savedConfigurationComparison = nil
        productConfigurationPreviewID = nil
        configurationFabricationDrawingBodyID = nil
        viewportGeneration = UUID()
    }

    func inspectProductConfigurations(_ ids: [CADID]) async throws -> ConfigurationComparison {
        guard canEditProductConfigurations else { throw ModelInputError("Finish editing before comparing saved configurations.") }
        let comparison = try await history.compareConfigurations(ids)
        guard history.configurationComparisonIsCurrent(comparison) else {
            throw ModelInputError("The model changed. Compare the configurations again.")
        }
        return comparison
    }

    func compareProductConfigurations(_ ids: [CADID]) {
        guard let editor = productConfigurationEditorID, !isWorking, !saving, !fileFinalizing else { return }
        clearProductConfigurationComparison()
        run(previewing: true) { document in
            let comparison = try await document.history.compareConfigurations(ids)
            try Task.checkCancellation()
            guard document.productConfigurationEditorID == editor,
                  document.history.configurationComparisonIsCurrent(comparison) else { return }
            document.savedConfigurationComparison = comparison
            document.viewportGeneration = UUID()
        }
    }

    func previewProductConfiguration(_ id: CADID) {
        guard productConfigurationEditorID != nil, !isWorking, !fileFinalizing,
              let row = productConfigurationComparison?.rows.first(where: { $0.id == id }),
              row.error == nil, row.result != nil else { return }
        if id != productConfigurationPreviewID {
            retireConfigurationFabricationExport()
            configurationFabricationDrawingBodyID = row.bodies.count == 1 && row.bodies[0].solidCount == 1 ? row.bodies[0].id : nil
        }
        error = nil; productConfigurationPreviewID = id; viewportGeneration = UUID()
    }

    func showCurrentProductGeometry() {
        guard productConfigurationEditorID != nil, productConfigurationPreviewID != nil else { return }
        retireConfigurationFabricationExport()
        configurationFabricationDrawingBodyID = nil
        productConfigurationPreviewID = nil; viewportGeneration = UUID()
    }

    func applyProductConfiguration() {
        guard canApplyProductConfiguration, let id = productConfigurationPreviewID,
              let comparison = productConfigurationComparison else { return }
        do {
            let candidate = try history.prepareConfigurationApply(comparison, configurationID: id)
            if configurationArchiveRequest != nil { cancelExport() }
            try accept(candidate)
        } catch { report(error) }
    }

    private var canStartConfigurationArchiveExport: Bool {
        productConfigurationEditorID != nil && !isWorking && !saving && !fileFinalizing && !isExporting
            && exportRequest == nil
    }

    var canExportConfigurationSTLArchive: Bool {
        canStartConfigurationArchiveExport && productConfigurationComparison?.canExportSTLArchive == true
    }

    @discardableResult
    func exportConfigurationSTLArchive(to url: URL, comparisonID: UUID? = nil,
                                       replacingExisting: Bool = false) -> Task<Void, Never>? {
        let activeComparison = productConfigurationComparison
        if let comparisonID, activeComparison?.id != comparisonID {
            if productConfigurationEditorID != nil { report(SketchError.invalid("The comparison changed. Review the current results before exporting.")) }
            return nil
        }
        guard canExportConfigurationSTLArchive, let comparison = activeComparison else { return nil }
        guard validateConfigurationArchiveDestination(url) else { return nil }
        return startConfigurationArchive(comparison, to: url, replacingExisting: replacingExisting)
    }

    private func reportConfigurationArchiveProgress(_ activity: String, requestID: UUID) {
        guard exportProgress == .writing, configurationArchiveRequest?.id == requestID else { return }
        exportActivity = activity
    }

    struct ConfigurationFabricationSelection: Equatable, Sendable {
        let editorID: UUID
        let comparisonID: UUID
        let configurationID: CADID
        let drawingBodyID: CADID
    }

    var configurationFabricationBodies: [ConfigurationBody] {
        guard let id = productConfigurationPreviewID,
              let row = productConfigurationComparison?.rows.first(where: { $0.id == id }),
              row.error == nil, row.result != nil,
              (1...ConfigurationFabricationPackage.maximumBodies).contains(row.bodies.count),
              row.bodies.allSatisfy({ $0.solidCount == 1 }) else { return [] }
        return row.bodies
    }

    var configurationFabricationSelection: ConfigurationFabricationSelection? {
        guard let editorID = productConfigurationEditorID, let comparison = productConfigurationComparison,
              let configurationID = productConfigurationPreviewID, let drawingBodyID = configurationFabricationDrawingBodyID,
              configurationFabricationBodies.contains(where: { $0.id == drawingBodyID }) else { return nil }
        return ConfigurationFabricationSelection(editorID: editorID, comparisonID: comparison.id,
                                                 configurationID: configurationID, drawingBodyID: drawingBodyID)
    }

    var canExportConfigurationFabricationPackage: Bool {
        canStartConfigurationArchiveExport && configurationFabricationSelection != nil
    }

    func selectConfigurationFabricationDrawingBody(_ bodyID: CADID?) {
        guard productConfigurationEditorID != nil, !isWorking, !fileFinalizing,
              bodyID != configurationFabricationDrawingBodyID,
              bodyID == nil || configurationFabricationBodies.contains(where: { $0.id == bodyID }) else { return }
        retireConfigurationFabricationExport()
        configurationFabricationDrawingBodyID = bodyID
        error = nil
    }

    private func retireConfigurationFabricationExport() {
        if configurationArchiveRequest?.fabricationSelection != nil { cancelExport() }
    }

    private func validateConfigurationArchiveDestination(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "zip" else {
            report(SketchError.invalid("Choose a local .zip destination.")); return false
        }
        return true
    }

    @discardableResult
    func exportConfigurationFabricationPackage(to url: URL, selection: ConfigurationFabricationSelection? = nil,
                                               replacingExisting: Bool = false) -> Task<Void, Never>? {
        let current = configurationFabricationSelection
        if let selection, current != selection {
            if productConfigurationEditorID != nil {
                report(SketchError.invalid("The configuration or drawing body changed. Review the selection before exporting."))
            }
            return nil
        }
        guard canStartConfigurationArchiveExport, let current, let comparison = productConfigurationComparison,
              validateConfigurationArchiveDestination(url) else { return nil }
        return startConfigurationArchive(comparison, to: url, replacingExisting: replacingExisting,
            fabrication: (current.configurationID, current.drawingBodyID), request: .init(fabricationSelection: current))
    }

    func exportComparedConfigurations(_ comparison: ConfigurationComparison, to url: URL, replacingExisting: Bool,
                                      drawingBodyID: CADID?, validate: @escaping @Sendable () throws -> Void) async throws {
        guard canEditProductConfigurations, !isExporting, exportRequest == nil,
              history.configurationComparisonIsCurrent(comparison) else {
            throw SketchError.invalid("The comparison changed or another operation started. Compare again before exporting.")
        }
        if let issue = comparison.rows.compactMap(\.error).first { throw SketchError.invalid(issue) }
        var fabrication: (CADID, CADID)?
        if let drawingBodyID {
            guard comparison.rows.count == 1, let row = comparison.rows.first,
                  row.bodies.contains(where: { $0.id == drawingBodyID }) else {
                throw SketchError.invalid("Choose a drawing body in the selected configuration.")
            }
            fabrication = (row.id, drawingBodyID)
        }
        try Task.checkCancellation()
        try validate()
        var failure: Error?
        guard let operation = startConfigurationArchive(comparison, to: url, replacingExisting: replacingExisting,
            fabrication: fabrication, validate: validate, onFailure: { failure = $0 }) else {
            throw SketchError.invalid("Finish the current export before starting another.")
        }
        await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
        if let failure { throw failure }
    }

    private func startConfigurationArchive(_ comparison: ConfigurationComparison, to url: URL, replacingExisting: Bool,
                                           fabrication: (configurationID: CADID, drawingBodyID: CADID)? = nil,
                                           request: ConfigurationArchiveRequest = .init(),
                                           validate: @escaping @Sendable () throws -> Void = {},
                                           onFailure: ((Error) -> Void)? = nil) -> Task<Void, Never>? {
        guard !isExporting else { return nil }
        let geometry = geometry
        configurationArchiveRequest = request
        let activity = fabrication == nil ? "Preparing configuration STL archive…" : "Preparing fabrication package…"
        let check: @Sendable () throws -> Void = { try request.validate(); try validate() }
        let progress: @Sendable (String) async -> Void = { [weak self] message in
            await self?.reportConfigurationArchiveProgress(message, requestID: request.id)
        }
        return startFileExport(to: url, activity: activity, onFailure: onFailure) {
            try check()
            if let fabrication {
                try await ConfigurationFabricationPackage.write(comparison, configurationID: fabrication.configurationID,
                    drawingBodyID: fabrication.drawingBodyID, to: url, using: geometry, replacingExisting: replacingExisting,
                    beforeReplacement: check, progress: progress, drawing: { body, replay in
                        try check()
                        return try await ShopDrawingSheet.fabricationDrawing(for: body, in: replay, geometry: geometry)
                    })
            } else {
                try await ConfigurationSTLArchive.write(comparison, to: url, using: geometry, replacingExisting: replacingExisting,
                                                        beforeReplacement: check, progress: progress)
            }
        }
    }

    enum Workspace: String, CaseIterable { case sketch = "Sketch", solid = "Solid" }
    var workspace: Workspace { showsSketchCanvas ? .sketch : .solid }
    var canSwitchWorkspace: Bool {
        !commandSearch && !isWorking && !fileFinalizing && confirmation == nil && sketchEdgeProjection == nil
            && !hasSketchPreviewCommand && (sketch != nil || canStartFeature)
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
        sketchTools.replaceSelection(sketch.draft.entities.map(\.wholeReference))
    }

    var canDeleteSketchCurves: Bool { canBeginSketchPreviewCommand && !commandSearch && sketchTools.marquee == nil }
    var canDeleteSketchSelection: Bool { canDeleteSketchCurves && sketchTools.tool == .select && sketchSelectionDeletion != nil }
    private var selectedSketchCurveIDs: Set<CADID> {
        let selected = Set(sketchTools.selection)
        return Set(sketch?.draft.entities.filter { selected.contains($0.wholeReference) }.map(\.id) ?? [])
    }

    var canvasSketchTarget: CanvasSketchTarget? {
        guard canDeleteSketchCurves, sketchTools.tool == .select, !sketchTools.placingCurveSpan,
              !saving, !isExporting, saveOrExportRequest == nil, exportRequest == nil else { return nil }
        let selected = selectedSketchCurveIDs
        guard !selected.isEmpty else { return nil }
        var actions: [CanvasSketchAction] = []
        if canBeginSketchOutline && sketchOutlineOptions.contains(where: { selected.contains($0.id) }) { actions.append(.offsetOutline) }
        if canBeginSketchMirror { actions.append(.mirror) }
        if canBeginSketchPattern { actions += [.rectangularPattern, .circularPattern] }
        if canDeleteSketchSelection { actions.append(.delete) }
        guard !actions.isEmpty else { return nil }
        let manifest = part.package.manifest
        return CanvasSketchTarget(actions: actions, count: selected.count, generation: sketchCanvasGeneration,
                                  selection: sketchTools.selectionRevision, document: manifest.documentId, revision: manifest.revision)
    }

    @discardableResult
    func runCanvasSketchAction(_ action: CanvasSketchAction, on target: CanvasSketchTarget) -> Bool {
        guard let current = canvasSketchTarget, current.document == target.document, current.revision == target.revision,
              current.generation == target.generation, current.selection == target.selection,
              target.actions.contains(action), current.actions.contains(action) else { return false }
        switch action {
        case .offsetOutline: beginSketchOutline()
        case .mirror: beginSketchMirror()
        case .rectangularPattern: beginSketchPattern()
        case .circularPattern: beginSketchCircularPattern()
        case .delete: deleteSelectedSketchCurves()
        }
        return true
    }

    var sketchSelectionDeletion: SketchDeletion? { sketchDeletion(for: selectedSketchCurveIDs) }

    func sketchDeletion(for ids: Set<CADID>) -> SketchDeletion? {
        guard !ids.isEmpty, let sketch else { return nil }
        let deletion = sketch.draft.deletion(for: ids)
        return deletion.entityIDs.isEmpty ? nil : deletion
    }

    func deleteSelectedSketchCurves() { if canDeleteSketchSelection { deleteSketchCurves(selectedSketchCurveIDs) } }
    func deleteSketchCurves(_ ids: Set<CADID>) {
        guard canDeleteSketchCurves, sketchDeletion(for: ids) != nil else { return }
        editSketch { draft in draft.delete(ids) }
    }

    var canPasteSketchCurves: Bool { canDeleteSketchCurves && sketchTools.tool == .select }
    var canCopySketchCurves: Bool { canPasteSketchCurves && !selectedSketchCurveIDs.isEmpty }

    func copySketchCurves() throws -> SketchClipboardPayload {
        guard canCopySketchCurves, let sketch else { throw SketchError.invalid("Select whole sketch curves to copy.") }
        let selected = selectedSketchCurveIDs
        return try SketchClipboardPayload.capture(selected, from: sketch.draft, projected: sketch.projectedEntities,
                                                   dimensionFormulas: sketch.dimensionFormulas, in: part.package.manifest)
    }

    var canFindCommand: Bool { !commandSearch && saveOrExportRequest == nil && (canStartFeature || canChooseSketchTool) }
    var canFindInNavigator: Bool { hasNavigatorEntries && canStartFeature && !commandSearch && exportRequest == nil }
    func findInNavigator() { if canFindInNavigator { navigatorSearchRequest = UUID() } }
    func showCommandSearch() { if canFindCommand { commandSearch = true } }
    var showsModelInputs: Bool { preview == nil && confirmation == nil }
    var viewportShowsTangentEdges: Bool {
        showsTangentEdges || measurementPickKind == .edge || additionalMeasurementViewportPickKind == .edge
            || (measuresMixedDistance && distanceSource.supports(.edge)) || angledPlane?.picking == .edge
            || sketchEdgeProjection != nil || isPickingRevolveAxisEdge || threadReferencePick == .rim
            || (alignmentReferencePick != nil && command?.transformMode == .circularEdges)
            || (showsModelInputs && command?.kind.usesEdges == true)
    }
    func toggleTangentEdges() { showsTangentEdges.toggle(); viewportGeneration = UUID() }

    private var selectedInvalidProfile: (sketch: CADID, failure: GeometryFailure)? {
        guard case .none = editingMode, confirmation == nil, featureInsertion == nil,
              let selectedFeature else { return nil }
        return part.invalidProfile(for: selectedFeature)
    }

    private var visibleInvalidProfile: (sketch: CADID, failure: GeometryFailure)? {
        if reviewView == .proposed, let reviewProfileFeature,
           let issue = confirmation?.result.invalidProfile(for: reviewProfileFeature) { return issue }
        return selectedInvalidProfile
    }

    var viewportProfileDiagnostic: (sketch: CADID?, curves: Set<String>) {
        if let diagnosed = visibleInvalidProfile {
            return (diagnosed.sketch, diagnosed.failure.affectedSketchEntities)
        }
        let singleProfile = command.map { $0.acceptsSweepExtent || $0.kind == .revolve } == true
        return (singleProfile ? command?.profile : nil, profileIssues)
    }

    var viewportHighlightedProfile: CADID? {
        if let diagnosed = visibleInvalidProfile { return diagnosed.sketch }
        guard showsModelInputs, !isEditingParameters else { return nil }
        if let command {
            return command.acceptsSelectedContours && command.profileGeometryMode != .whole ? nil : (command.kind.usesProfile ? command.editingProfile : nil)
        }
        if let pathPlane { return pathPlane.path }
        return inspectingSolidDuringSketch ? sketch?.id : selectedFeature
    }

    var viewportSweepPath: Set<ViewportSketchPath.Reference> {
        guard showsModelInputs, let command else { return [] }
        if command.kind == .pathPattern, let profile = command.profile {
            return Set(command.pathPatternRoute.map { .init(profile: profile, entity: $0, isAxis: false) })
        }
        if command.kind == .pointPattern, let profile = command.profile {
            return Set(command.pointPatternCenters.map { .init(profile: profile, entity: $0, isAxis: false) })
        }
        guard command.kind == .sweep, let path = command.sweep.pathSketch else { return [] }
        return Set(command.sweep.pathEntities.map { .init(profile: path, entity: $0, isAxis: false) })
    }
    var viewportSelectedProfileContours: Set<ViewportSketchPath.Reference> {
        guard showsModelInputs, let command, command.acceptsSelectedContours,
              let profile = command.profile else { return [] }
        let ids = selectedProfileRegion?.draft.entities.map(\.id) ?? command.profileCurveIDs ?? []
        return Set(ids.map { .init(profile: profile, entity: $0, isAxis: false) })
    }
    var viewportPickableProfileContours: Set<ViewportSketchPath.Reference> {
        guard let profile = command?.profile else { return [] }
        let ids = isPickingProfileContour ? profileContourOptions.flatMap(\.entities) : handoffRegionBoundaries.map(\.id)
        return Set(ids.map { .init(profile: profile, entity: $0, isAxis: false) })
    }
    private var handoffRegionBoundaries: [SketchEntity] {
        guard isPickingProfileRegion, command?.sketchHandoff != nil else { return [] }
        var seen: Set<CADID> = [], curves: [SketchEntity] = []
        for region in profileRegionOptions {
            for entity in region.draft.entities where seen.insert(entity.id).inserted {
                guard curves.count < 512 else { return [] }
                curves.append(entity)
            }
        }
        return curves
    }
    var viewportPathPlaneSegment: ViewportSketchPath.Reference? {
        guard let path = pathPlane?.path, let segment = pathPlane?.segment else { return nil }
        return .init(profile: path, entity: segment, isAxis: false)
    }

    var viewportSubshapePicks: [Pick] {
        if let sketchProjectionVisit { return [sketchProjectionVisit.source.pick] }
        if isShowingSketchSolidPreview { return [] }
        if let pick = assemblyMotionFaceSelection?.pick { return [pick] }
        guard showsModelInputs, !isChoosingSketchPlane, !isEditingParameters, !hasConstructionRepairPreview,
              productConfigurationEditorID == nil, manufacturingChecksEditorID == nil else { return [] }
        if let projection = sketchEdgeProjection { return [projection.source].compactMap { $0 } }
        switch editingMode {
        case .angledPlane(let draft):
            guard let version = draft.body, let mesh = part.versions[version]?.scene.mesh else { return [] }
            return [draft.face.map { Pick(kind: .face, version: version, key: mesh.preferredFaceReference($0)) },
                    draft.edge.map { Pick(kind: .edge, version: version, key: mesh.preferredEdgeReference($0)) }].compactMap { $0 }
        case .midplane(let draft):
            return MidplaneDraft.Slot.allCases.compactMap { displayedSupport(draft[$0].support) }
        case .vertexPlane(let draft):
            return draft.supports.compactMap { if case .vertex(let v, let k) = $0 { Pick(kind: .vertex, version: v, key: k) } else { nil } }
        case .command(let command):
            if command.kind.usesEdges, let body = edgeTarget(for: command) {
                let mesh = body.scene.mesh
                var highlight = command.resolvedEdgeKeys(in: body).map {
                    Pick(kind: .edge, version: body.version, key: mesh.preferredEdgeReference($0))
                }
                if command.usesChamferReferenceFace, let key = command.chamferReferenceFace,
                   let ref = displayedSupport(.face(body.version, key)) { highlight.append(ref) }
                return highlight
            }
            if command.usesAlignmentControls {
                return ModelCommand.AlignmentRole.allCases.compactMap { role in
                    let ref = command.alignmentReference(for: role)
                    if command.transformMode == .faces { return displayedSupport(ref) }
                    guard let sel = command.alignmentSelection(ref), let mesh = part.versions[sel.body]?.scene.mesh else { return nil }
                    return Pick(kind: .edge, version: sel.body, key: mesh.preferredEdgeReference(sel.key))
                }
            }
            if let hole = command.hole, command.isToFace { return [hole.support, command.endFace].compactMap(displayedSupport) }
            if command.kind == .revolve, command.revolveAxisSource == .referenceEdge,
               let edge = command.revolveAxisEdge, let mesh = authoringPart.versions[edge.body]?.scene.mesh {
                return [Pick(kind: .edge, version: edge.body, key: mesh.preferredEdgeReference(edge.key))]
            }
            if command.kind == .thread, let target = command.target, let mesh = authoringPart.versions[target]?.scene.mesh {
                return [command.threadWall.map { Pick(kind: .face, version: target, key: mesh.preferredFaceReference($0)) },
                        command.threadRim.map { Pick(kind: .edge, version: target, key: mesh.preferredEdgeReference($0)) }].compactMap { $0 }
            }
            let support = [displayedSupport(command.modelFaceSupport)].compactMap { $0 }
            guard command.kind == .draft, let target = command.target else { return support }
            return support + command.draftWalls.compactMap { displayedSupport(.face(target, $0)) }
        default: return picks
        }
    }

    private func displayedSupport(_ support: FeatureInput?) -> Pick? {
        guard case .face(let version, let key) = support, let mesh = part.versions[version]?.scene.mesh else { return nil }
        return Pick(kind: .face, version: version, key: mesh.preferredFaceReference(key))
    }

    var editingGear: SpurGearParameters? {
        guard let command, command.kind == .spurGear, featureInsertion == nil,
              case .spurGear(let gear)? = part.package.manifest.features.first(where: { $0.id == command.id })?.parameters
        else { return nil }
        return gear
    }

    var showsUncommittedGeometry: Bool {
        if assemblyMotionCandidate != nil || nativeInsertion?.candidate != nil || productConfigurationPreview != nil
            || faceRepair?.preview != nil || hasConstructionRepairPreview { return true }
        if showsManufacturingCorrection && currentManufacturingCorrection != nil { return true }
        if inlineSolidDimensionDraft != nil && !inlineSolidDimensionIsCurrent { return false }
        return confirmation != nil || isEditingParameters || inlineSolidDimensionDraft != nil || editingGear != nil
            ? reviewView == .proposed && (confirmation != nil || preview != nil) : preview != nil
    }
    var displayPart: PartEvaluation {
        if let preview = faceRepair?.preview { return preview.result }
        if let preview = constructionRepair?.preview { return preview.candidate.result }
        if let assemblyMotionCandidate { return assemblyMotionCandidate.result }
        if let candidate = nativeInsertion?.candidate { return candidate.result }
        if let preview = productConfigurationPreview { return preview }
        if showsManufacturingCorrection, let correction = currentManufacturingCorrection { return correction.candidate.result }
        if let confirmation { return reviewView == .proposed ? confirmation.result : part }
        return showsUncommittedGeometry ? preview?.result ?? authoringPart : authoringPart
    }
    // Only the live viewport reads this draft. Saving and exporting use committed finishes.
    @Published var finishPreview: (body: CADID, finish: BodyFinish)?

    var viewportAppearancePresets: [CADID: BodyAppearancePreset] {
        Dictionary(uniqueKeysWithValues: displayPart.package.manifest.bodies.compactMap { body in
            body.appearance == .default ? nil : (body.id, body.appearance)
        })
    }
    var legacyViewportScene: SolidScene? { featureInsertion == nil && showsModelInputs && part.bodies.isEmpty ? entry?.scene : nil }
    var showsHoleSelectionGuide: Bool {
        guard !editing, !isShowingExplodedView, !showsStudio, measurementMode == nil,
              blueprintSplit == nil, viewportSection == nil, let selectedFeature,
              part.states[selectedFeature] == .valid, let feature = selectedRecord else { return false }
        return part.drawingHoleParameters(for: feature) != nil
    }

    var selectedRecord: Feature? { authoringPart.package.manifest.features.first { $0.id == selectedFeature } }
    var canSketchOnFace: Bool { planarSupport != nil }
    func report(_ failure: Error) { error = failure.localizedDescription }

    var focusedBodies: [EvaluatedBody] {
        let evaluation = authoringPart
        if let selectedBody, let version = evaluation.active[selectedBody], let body = evaluation.assembledBody(version) { return [body] }
        guard let feature = selectedRecord else { return [] }
        return outputBodies(of: feature, in: evaluation).compactMap { evaluation.active[$0.id].flatMap(evaluation.assembledBody) }
    }
    var focusedBody: EvaluatedBody? { let bodies = focusedBodies; return bodies.count == 1 ? bodies.first : nil }
    var inspectedBodies: [EvaluatedBody] {
        guard selectedFeature == nil && selectedBody == nil else { return focusedBodies }
        return showsBodyIsolation ? visibleGeometry : authoringPart.assembledBodies
    }
    var blueprintDimensionBodies: [EvaluatedBody] {
        let visible = visibleGeometry.filter { displayPart.assembly.bodies[$0.id] == nil }
        if let selectedBody { return visible.filter { $0.id == selectedBody } }
        if let feature = selectedRecord, !feature.outputs.isEmpty {
            let outputs = Set(feature.outputs.map(\.bodyId))
            return visible.filter { outputs.contains($0.id) }
        }
        return visible
    }
    var previewBodies: [EvaluatedBody] {
        guard let result = preview?.result, let feature = previewFeature else { return [] }
        return outputBodies(of: feature, in: result)
    }
    var splitPreviewSourceID: CADID? {
        guard let feature = previewFeature, case .bodySplit = feature.parameters else { return nil }
        return feature.outputs.first { $0.disposition == .update }?.bodyId
    }
    private var previewFeature: Feature? {
        guard let id = command?.id else { return nil }
        return preview?.result.package.manifest.features.first { $0.id == id }
    }
    private func outputBodies(of feature: Feature, in evaluation: PartEvaluation) -> [EvaluatedBody] {
        feature.outputs.compactMap { evaluation.versions[BodyVersion($0.bodyId, feature.id)] }
    }

    private var canUseCanvasPartActions: Bool {
        !editing && !saving && !openingNativeFile && !waitingForInitialContents && !isExporting
            && measurementMode == nil && !commandSearch && !showsStudio && !showsSavedCameraViews
            && saveOrExportRequest == nil && exportRequest == nil
    }

    private var inlineDimensionScope: InlineSolidDimension.Scope {
        let manifest = part.package.manifest
        return .init(document: manifest.documentId, revision: manifest.revision, evaluation: part.evaluationID,
                     feature: selectedFeature, body: selectedBody, picks: canvasPartSelectionRevision)
    }

    @Published private var resolvedFaceEdit: DirectFaceEdit?
    private var faceResolution: Task<Void, Never>?
    @Published var comparesInlineGeometry = true

    var selectedFaceEdit: DirectFaceEdit? {
        guard canUseCanvasPartActions, viewportSection == nil, blueprintSplit == nil, !isShowingExplodedView,
              let resolvedFaceEdit, resolvedFaceEdit.dimension.scope == inlineDimensionScope,
              picks == [resolvedFaceEdit.pick], selectedCanvasPartTarget != nil else { return nil }
        return resolvedFaceEdit
    }

    @discardableResult
    func resolveFaceEdit(open: Bool = false) -> Task<Void, Never>? {
        faceResolution?.cancel()
        guard canUseCanvasPartActions, viewportSection == nil, blueprintSplit == nil, !isShowingExplodedView,
              picks.count == 1, let pick = picks.first, pick.kind == .face,
              let target = selectedCanvasPartTarget else { return nil }
        let scope = inlineDimensionScope
        let base = part, service = geometry
        faceResolution = Task { [weak self] in
            let edit = try? await DirectFaceEdit.resolve(pick, scope: scope, in: base, using: service)
            guard !Task.isCancelled, let self, self.inlineDimensionScope == scope,
                  self.canUseCanvasPartActions, self.picks == [pick] else { return }
            self.resolvedFaceEdit = edit
            if open {
                if let edit, self.beginInlineSolidDimension(edit.dimension) { return }
                if edit == nil, let local = self.localFaceSelection, local.operation == .diameter {
                    self.localFaceEditor = local
                    return
                }
                _ = self.runCanvasPartAction(.editBaseFeature, on: target)
            }
        }
        return faceResolution
    }

    var supportsInlineOverlay: Bool { componentViewport == nil }

    func inlineComparisonMeshes(in bodies: [EvaluatedBody]) -> [DisplayMesh] {
        let isLinkedPreview = modelingPlan?.phase == .ready && modelingPlan?.commands.isEmpty == true
        guard isLinkedPreview || (inlineSolidDimensionDraft != nil && comparesInlineGeometry && canApplyInlineSolidDimension),
              reviewView == .proposed, blueprintSplit == nil, viewportSection == nil, !showsStudio,
              componentViewport == nil else { return [] }
        return changedBodyIndices(in: bodies).compactMap { index in
            part.active[bodies[index].id].flatMap(part.assembledBody)?.scene.mesh
        }
    }

    var inlineSolidDimensions: [InlineSolidDimension] {
        guard canUseCanvasPartActions else { return [] }
        if let edit = selectedFaceEdit { return [edit.dimension] }
        let targets = focusedBodies
        guard !targets.isEmpty else { return [] }
        let fallbacks = manifestCache.canvasFallbackVersions ?? Set(part.upstreamFailures.keys)
        manifestCache.canvasFallbackVersions = fallbacks
        let visible = Set(targets.filter {
            visibleBodyIDs.contains($0.id) && !temporarilyHiddenBodyIDs.contains($0.id)
                && isBodyComponentVisible($0.id) && isWithinBodyIsolation($0.id)
                && !fallbacks.contains($0.version)
        }.map(\.id))
        guard !visible.isEmpty else { return [] }
        let feature: Feature? = if let selectedRecord { selectedRecord } else {
            part.package.manifest.features.reversed().first { row in
                part.states[row.id] == .valid && row.outputs.contains { visible.contains($0.bodyId) }
                    && !InlineSolidDimension.fields(of: row.parameters).isEmpty
            }
        }
        guard let feature, part.states[feature.id] == .valid,
              feature.outputs.contains(where: { visible.contains($0.bodyId) }) else { return [] }
        let scope = inlineDimensionScope
        let kinds = Dictionary(feature.parameters.expressionFields, uniquingKeysWith: { first, _ in first })
        return InlineSolidDimension.fields(of: feature.parameters).compactMap { field, title, value in
            guard let kind = kinds[field] else { return nil }
            let formula = feature.expressions.first(where: { $0.field == field })?.formula
            return InlineSolidDimension(featureID: feature.id, featureName: feature.name, field: field,
                                        title: title, value: value, kind: kind, formula: formula, scope: scope)
        }
    }

    @discardableResult
    func beginInlineSolidDimension(_ dimension: InlineSolidDimension) -> Bool {
        guard inlineSolidDimensions.contains(dimension) else { return false }
        do {
            let draft = try InlineSolidDimensionDraft(dimension: dimension, manifest: part.package.manifest)
            comparesInlineGeometry = true
            error = nil; reviewView = .proposed; editingMode = .inlineSolidDimension(draft); viewportGeneration = UUID()
            return true
        } catch { report(error); return false }
    }

    func setInlineDimensionTarget(_ target: InlineSolidDimension.Target?) {
        guard var draft = inlineSolidDimensionDraft, draft.target != target else { return }
        draft.setTarget(target)
        guard draft.target == target else { return }
        changeInlineSolidDimension(draft)
    }

    func setInlineDimensionText(_ text: String) {
        guard var draft = inlineSolidDimensionDraft, draft.target != nil, draft.text != text else { return }
        draft.setText(text)
        changeInlineSolidDimension(draft)
    }

    private func changeInlineSolidDimension(_ draft: InlineSolidDimensionDraft) {
        if isPreviewing { cancelLoad(keepingPreview: true) }
        previewMatchesInputs = false; error = nil; editingMode = .inlineSolidDimension(draft)
    }

    var inlineSolidDimensionIsCurrent: Bool { inlineSolidDimensionDraft?.dimension.scope == inlineDimensionScope }
    var canPreviewInlineSolidDimension: Bool {
        inlineSolidDimensionIsCurrent && inlineSolidDimensionDraft?.hasChanges == true && !isWorking && !fileFinalizing
    }
    var canApplyInlineSolidDimension: Bool { inlineSolidDimensionIsCurrent && canApplyPreview }

    @discardableResult
    func previewInlineSolidDimension() -> Task<Void, Never>? {
        guard canPreviewInlineSolidDimension, let draft = inlineSolidDimensionDraft else { return nil }
        previewMatchesInputs = false; reviewView = .proposed
        return run(previewing: true, keepingPreview: true) { document in
            let base = document.part
            let package = try draft.package(from: base.package)
            let candidate: PartHistory.Candidate
            if draft.parameter != nil { candidate = try await document.history.prepareParameterEdit(package) }
            else { candidate = try await document.history.prepare(package, editing: draft.dimension.featureID) }
            try Task.checkCancellation()
            guard document.inlineSolidDimensionDraft?.id == draft.id, document.inlineSolidDimensionIsCurrent else { return }
            try draft.validate(candidate, against: base)
            document.settledPreview = candidate; document.previewMatchesInputs = true; document.viewportGeneration = UUID()
        }
    }

    func applyInlineSolidDimension() {
        guard canApplyInlineSolidDimension, let draft = inlineSolidDimensionDraft, let preview else { return }
        do { try accept(preview, selection: draft.dimension.featureID) }
        catch { report(error) }
    }

    func openInlineDimensionFeatureDetails() {
        guard inlineSolidDimensionIsCurrent, let draft = inlineSolidDimensionDraft else { return }
        cancelEditing(); selectFeature(draft.dimension.featureID); editSelected()
    }

    var selectedCanvasPartTarget: CanvasPartTarget? { canvasPartTarget(generation: viewportGeneration) }

    func canvasPartTarget(for body: BodyVersion? = nil, face: Pick? = nil, generation: UUID) -> CanvasPartTarget? {
        guard generation == viewportGeneration, canUseCanvasPartActions else { return nil }
        let version: BodyVersion?
        if let body { version = body }
        else if let first = picks.first {
            version = picks.allSatisfy { $0.version == first.version } ? first.version : nil
        } else { version = focusedBody?.version }
        guard let version, part.active[version.bodyId] == version, visibleBodyIDs.contains(version.bodyId),
              !temporarilyHiddenBodyIDs.contains(version.bodyId), isBodyComponentVisible(version.bodyId), isWithinBodyIsolation(version.bodyId),
              part.states[version.featureId] == .valid, let resolved = part.versions[version] else { return nil }
        let fallbacks = manifestCache.canvasFallbackVersions ?? Set(part.upstreamFailures.keys)
        manifestCache.canvasFallbackVersions = fallbacks
        guard !fallbacks.contains(version) else { return nil }

        let suppliedFace = body == nil && picks.count == 1 ? picks.first : face
        let planarFace: Pick? = if let suppliedFace, suppliedFace.kind == .face, suppliedFace.version == version,
                                    let key = modelPlaneFaceKey(suppliedFace.key, on: resolved) {
            Pick(kind: .face, version: version, key: key, location: suppliedFace.location,
                 meshOrdinal: resolved.scene.mesh.faceOrdinal(for: key))
        } else { nil }
        let base = canvasBaseFeature(for: version.bodyId)
        var actions: [CanvasPartAction] = []
        if base != nil { actions.append(.editBaseFeature) }
        if planarFace != nil { actions.append(.sketchOnFace) }
        actions.append(.hidePart)
        if bodyIsolation?.bodyIDs != [version.bodyId] { actions.append(.isolatePart) }
        if base != nil { actions.append(.deleteBaseFeature) }

        let manifest = part.package.manifest
        return CanvasPartTarget(version: version, bodyName: bodyDisplayNames.label(for: version.bodyId),
                                baseFeatureName: base?.name, createdBodyCount: base?.outputs.count(where: { $0.disposition == .create }) ?? 0,
                                face: planarFace, actions: actions, baseFeature: base?.id, evaluation: part.evaluationID,
                                generation: generation, selection: canvasPartSelectionRevision, document: manifest.documentId,
                                revision: manifest.revision, split: blueprintSplit, section: viewportSection)
    }

    private func canvasBaseFeature(for body: CADID) -> Feature? {
        if let cached = manifestCache.canvasBaseFeatures { return cached[body] }
        var features: [CADID: Feature] = [:]
        for feature in part.package.manifest.features where part.states[feature.id] == .valid {
            switch feature.parameters {
            case .extrude, .revolve:
                for output in feature.outputs where output.disposition == .create { features[output.bodyId] = feature }
            default: break
            }
        }
        manifestCache.canvasBaseFeatures = features
        return features[body]
    }

    private func currentCanvasPartTarget(_ captured: CanvasPartTarget) -> CanvasPartTarget? {
        let manifest = part.package.manifest
        guard captured.document == manifest.documentId, captured.revision == manifest.revision,
              captured.evaluation == part.evaluationID, captured.selection == canvasPartSelectionRevision,
              captured.split == blueprintSplit, captured.section == viewportSection else { return nil }
        return canvasPartTarget(for: captured.version, face: captured.face, generation: captured.generation)
    }

    func canRunCanvasPartAction(_ action: CanvasPartAction, on target: CanvasPartTarget) -> Bool {
        target.actions.contains(action) && currentCanvasPartTarget(target)?.actions.contains(action) == true
    }

    @discardableResult
    func selectCanvasPart(_ target: CanvasPartTarget) -> Bool {
        guard currentCanvasPartTarget(target) != nil else { return false }
        selectBody(target.version.bodyId)
        return true
    }

    @discardableResult
    func runCanvasPartAction(_ action: CanvasPartAction, on target: CanvasPartTarget, confirmingDeletion: Bool = false) -> Bool {
        guard canRunCanvasPartAction(action, on: target) else { return false }
        switch action {
        case .editBaseFeature:
            guard let feature = target.baseFeature else { return false }
            selectFeature(feature); editSelected()
        case .sketchOnFace:
            guard let face = target.face else { return false }
            select(face, additive: false, generation: target.generation); beginSketch(onFace: true)
        case .hidePart:
            hideCanvasPart(target.version.bodyId)
        case .isolatePart:
            isolateBodies([target.version.bodyId])
        case .deleteBaseFeature:
            guard confirmingDeletion, let feature = target.baseFeature else { return false }
            selectFeature(feature); deleteSelected()
        }
        return true
    }

    var canRestoreCanvasParts: Bool { !temporarilyHiddenBodyIDs.isEmpty && canUseCanvasPartActions }
    func restoreCanvasParts() {
        guard canRestoreCanvasParts else { return }
        temporarilyHiddenBodyIDs.removeAll(); viewportGeneration = UUID()
    }

    private func hideCanvasPart(_ body: CADID) {
        let selectedPart = focusedBody?.id == body
        temporarilyHiddenBodyIDs.insert(body)
        picks.removeAll { $0.version.bodyId == body }
        if selectedPart { selectedFeature = nil; selectedBody = picks.last?.version.bodyId }
        if let scope = bodyIsolation?.scope, !hasIsolatedGeometry(scope) { exitBodyIsolation() }
        else { viewportGeneration = UUID() }
    }

    var showsBodyIsolation: Bool {
        guard bodyIsolation != nil, confirmation == nil, !isShowingExplodedView else { return false }
        switch editingMode { case .none, .pathPlane, .featureMove: return true; default: return false }
    }
    private var showsComponentIsolation: Bool {
        if case .component? = bodyIsolation?.scope { return showsBodyIsolation }
        return false
    }

    private func hasIsolatedGeometry(_ scope: BodyIsolation.Scope) -> Bool {
        switch scope {
        case .bodies(let ids):
            return part.active.keys.contains {
                ids.contains($0) && visibleBodyIDs.contains($0) && !temporarilyHiddenBodyIDs.contains($0) && isBodyComponentVisible($0)
            }
        case .component(let owner):
            return componentHasVisibleGeometry(owner)
        }
    }

    private var bodySelectionForIsolation: Set<CADID> { Set(picks.isEmpty ? focusedBodies.map(\.id) : picks.map(\.version.bodyId)) }
    private func bodiesToIsolate(_ ids: Set<CADID>) -> [EvaluatedBody] {
        guard !editing, !commandSearch, !ids.isEmpty else { return [] }
        return part.visibleAssembledBodies.filter {
            ids.contains($0.id) && !temporarilyHiddenBodyIDs.contains($0.id) && isBodyComponentVisible($0.id)
        }
    }
    func isolationCandidates(in ids: Set<CADID>) -> (ids: Set<CADID>, canIsolate: Bool) {
        let eligible = Set(bodiesToIsolate(ids).map(\.id))
        return (eligible, !eligible.isEmpty && eligible != bodyIsolation?.bodyIDs)
    }
    var canIsolateSelection: Bool { canIsolateBodies(bodySelectionForIsolation) }
    func canIsolateBodies(_ bodyIDs: Set<CADID>) -> Bool {
        isolationCandidates(in: bodyIDs).canIsolate
    }
    func isolateSelection() { isolateBodies(bodySelectionForIsolation) }

    func isolateBodies(_ bodyIDs: Set<CADID>) {
        let bodies = bodiesToIsolate(bodyIDs), ids = Set(bodies.map(\.id))
        guard !ids.isEmpty, bodyIsolation?.bodyIDs != ids else { return }
        stopCameraAnimations()
        bodyIsolation = BodyIsolation(scope: .bodies(ids), previousCamera: bodyIsolation?.previousCamera ?? camera)
        let retained = picks.filter { ids.contains($0.version.bodyId) }
        if retained != picks { picks = retained; selectedBody = retained.last?.version.bodyId }
        let focused = focusedBodies
        if retained.isEmpty && (focused.isEmpty || focused.contains(where: { !ids.contains($0.id) })) {
            selectedFeature = nil; selectedBody = bodies.count == 1 ? bodies.first?.id : nil
        }
        var bounds = ViewBounds()
        for body in bodies { bounds.include(body.scene.properties) }
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        if measuresSketchPoints { refreshSketchPointMeasurement() }
        viewportGeneration = UUID()
    }

    func exitBodyIsolation() {
        guard let isolation = bodyIsolation else { return }
        stopCameraTurn(); cancelProjectionTransition()
        bodyIsolation = nil; camera = isolation.previousCamera; viewportGeneration = UUID()
    }
    func isWithinBodyIsolation(_ id: CADID) -> Bool {
        guard showsBodyIsolation, let scope = bodyIsolation?.scope else { return true }
        return isWithinIsolation(id, scope: scope)
    }

    private func isWithinIsolation(_ id: CADID, scope: BodyIsolation.Scope) -> Bool {
        switch scope {
        case .bodies(let ids): ids.contains(id)
        case .component(let owner): componentOwner(ofBody: id) == owner
        }
    }

    var visibleGeometry: [EvaluatedBody] {
        guard componentViewport != nil, !isShowingSketchSolidPreview else { return viewportGeometry }
        return viewportGeometry.compactMap(componentViewportBody)
    }

    private func componentViewportBody(_ body: EvaluatedBody) -> EvaluatedBody? {
        guard let context = componentViewport else { return body }
        let owner = componentOwner(ofBody: body.id)
        if owner == context.owner || sameComponentPose(authoringPart.package.manifest.componentPlacement(owner).rigidPose, context.pose) {
            return body
        }
        guard let reference = componentViewportReferences[body.version], reference.authored === body.scene.solid else { return nil }
        return reference.placed
    }

    private var viewportGeometry: [EvaluatedBody] {
        if let draft = componentPlacementDraft { return componentPlacementBodies(in: displayPart, for: draft.componentID) }
        if let visit = sketchProjectionVisit { return part.versions[visit.source.pick.version].map { [$0] } ?? [] }
        if isShowingSketchSolidPreview { return sketchGeometryPreview?.rebuiltBodies ?? [] }
        if let faceRepair {
            if let preview = faceRepair.preview {
                return preview.result.visibleAssembledBodies.filter { !temporarilyHiddenBodyIDs.contains($0.id) && isBodyComponentVisible($0.id) }
            }
            return faceRepair.body.map { [$0] } ?? []
        }
        if let preview = constructionRepair?.preview {
            return preview.candidate.result.visibleAssembledBodies.filter {
                !temporarilyHiddenBodyIDs.contains($0.id) && isBodyComponentVisible($0.id)
            }
        }
        var visible = authoringVisibleBodyIDs.subtracting(temporarilyHiddenBodyIDs)
        if !hiddenComponentIDs.isEmpty { visible = visible.filter(isBodyComponentVisible) }
        if let projection = sketchEdgeProjection, let sketch {
            return authoringPart.bodies(before: sketch.id).filter { visible.contains($0.id) || projection.body == $0.version }
        }
        switch editingMode {
        case .angledPlane(let draft):
            return angledPlaneBodies(before: draft.sketchToReplace).filter { visible.contains($0.id) || $0.version == draft.body }
        case .midplane(let draft):
            let selected = [draft.first.body, draft.second.body].compactMap { $0 }
            return midplaneBodies(before: draft.sketchToReplace).filter { visible.contains($0.id) || selected.contains($0.version) }
        case .vertexPlane(let draft):
            let selected = draft.bodies
            return vertexPlaneBodies(before: draft.sketchToReplace).filter { visible.contains($0.id) || selected.contains($0.version) }
        case .command(let command) where showsModelInputs && editingGear == nil:
            // The edited result can occlude its own profile or axis.
            let available = authoringPart.bodies(before: command.id)
            if command.kind == .repeatFeature {
                let targets = Set(command.repeatTargets)
                return available.filter { visible.contains($0.id) || targets.contains($0.version) }
            }
            if command.isScopedProfileOperation || command.isScopedHole || command.isSketchPlaneHole {
                let targets = Set(command.isScopedHole || command.isSketchPlaneHole ? command.holeTargetVersions : command.profileOperationTargets)
                let axisOwner = command.kind == .revolve && command.revolveAxisSource == .referenceEdge && !isPickingRevolveAxisEdge
                    ? command.revolveAxisEdge?.body : nil
                return available.filter { visible.contains($0.id) || targets.contains($0.version) || $0.version == axisOwner }
            }
            if command.kind == .boolean && bodyPickRole != .target {
                let operands = Set(command.booleanTools + [command.target].compactMap { $0 })
                return available.filter { visible.contains($0.id) || operands.contains($0.version) }
            }
            if command.usesAlignmentControls && bodyPickRole == nil {
                return visibleAlignmentInputs(in: available, for: command)
            }
            let selectedSupport: BodyVersion? = if command.kind == .shell || command.kind == .draft || command.kind == .thread {
                command.target
            } else if command.picksModelFace && !isPickingModelPlaneFace {
                displayedSupport(command.modelFaceSupport)?.version
            } else if command.kind == .revolve, command.revolveAxisSource == .referenceEdge, !isPickingRevolveAxisEdge {
                command.revolveAxisEdge?.body
            } else if command.kind.usesEdges || command.hole != nil { command.target } else { nil }
            let placementTarget = command.hole != nil || command.isToFace ? command.target : nil
            return available.filter {
                visible.contains($0.id) || (bodyPickRole == nil
                    && ($0.version == selectedSupport || $0.version == placementTarget))
            }
        default: break
        }
        let displayed = displayPart
        if manufacturingChecksEditorID != nil {
            let highlighted = manufacturingHighlightedBodyIDs
            return displayed.assembledBodies.filter { body in
                highlighted.contains(body.id) || (visible.contains(body.id) &&
                    (bodyIsolation.map { isWithinIsolation(body.id, scope: $0.scope) } ?? true))
            }
        }
        if nativeInsertion?.candidate != nil {
            return displayed.bodies.compactMap { body in
                guard part.active[body.id] == nil || visible.contains(body.id) else { return nil }
                return displayed.assembledBody(body.version)
            }
        }
        if confirmation == nil, let command, preview != nil {
            let outputs = Set(previewBodies.map(\.id))
            // Use the displayed feature so an invalid operand edit keeps the settled preview isolated.
            let feature = displayed.package.manifest.features.first { $0.id == command.id }
            let coveredTools = Set(feature?.booleanTools.map(\.bodyId) ?? [])
            return displayed.package.manifest.bodies.compactMap { body in
                guard !coveredTools.contains(body.id),
                      (body.visible && !temporarilyHiddenBodyIDs.contains(body.id) && isBodyComponentVisible(body.id)) || outputs.contains(body.id),
                      let version = displayed.active[body.id] else { return nil }
                return displayed.versions[version]
            }
        }
        let bodies = componentViewport == nil && featureInsertion == nil && (assemblyMotionEditorID != nil || command == nil && sketch == nil)
            ? displayed.visibleAssembledBodies : displayed.visibleBodies
        guard showsBodyIsolation || !temporarilyHiddenBodyIDs.isEmpty || !hiddenComponentIDs.isEmpty else { return bodies }
        return bodies.filter {
            !temporarilyHiddenBodyIDs.contains($0.id) && isBodyComponentVisible($0.id) && isWithinBodyIsolation($0.id)
        }
    }

    private func componentPlacementBodies(in evaluation: PartEvaluation, for owner: CADID?) -> [EvaluatedBody] {
        evaluation.package.manifest.bodies.compactMap { body in
            let shown = body.visible && !temporarilyHiddenBodyIDs.contains(body.id) && isBodyComponentVisible(body.id)
                && (bodyIsolation.map { isWithinIsolation(body.id, scope: $0.scope) } ?? true)
            guard shown || componentOwner(ofBody: body.id) == owner else { return nil }
            return evaluation.active[body.id].flatMap(evaluation.assembledBody)
        }
    }

    private func updateComponentViewport() {
        let boundary: CADID?
        switch editingMode {
        case .command(let command): boundary = command.id
        case .sketch(let sketch): boundary = sketch.id
        case .faceRepair(let repair) where repair.preview == nil: boundary = selectedFeature
        case .pathPlane(let draft): boundary = draft.sketchToReplace
        case .midplane(let draft) where draft.repair?.preview == nil: boundary = draft.sketchToReplace
        case .angledPlane(let draft) where draft.repair?.preview == nil: boundary = draft.sketchToReplace
        case .vertexPlane(let draft): boundary = draft.sketchToReplace
        case .sketchPlane(_, nil): boundary = nil
        case .none where featureInsertion != nil: boundary = featureInsertion?.anchor
        default:
            restoreComponentViewport()
            return
        }
        let manifest = authoringPart.package.manifest
        guard manifest.components.contains(where: { $0.placement != nil }) else { return }
        if componentViewport == nil {
            stopCameraAnimations()
            let pose = manifest.componentPlacement(activeComponentID).rigidPose
            componentViewport = ComponentViewport(owner: activeComponentID, pose: pose, worldCamera: camera,
                                                  worldSection: viewportSection)
            if !pose.isIdentity {
                let inverse = pose.inverse
                camera.rebase(by: inverse)
                if let section = viewportSection {
                    let plane = ViewportSection.Plane.face(origin: inverse.point(section.plane.reference),
                                                           inward: inverse.rotation.act(section.normal))
                    viewportSection = ViewportSection(plane: plane, offset: section.offset, keepPositive: section.keepPositive)
                }
                picks = picks.map { pick in
                    var local = pick
                    local.location = pick.location.map(inverse.point)
                    return local
                }
            }
            prepareComponentReferences(before: boundary)
        } else if componentViewport?.referenceBoundary != boundary {
            prepareComponentReferences(before: boundary)
        }
    }

    private func restoreComponentViewport() {
        guard let context = componentViewport else { return }
        componentViewportTask?.cancel(); componentViewportTask = nil
        componentViewportReferences.removeAll()
        componentViewport = nil
        stopCameraAnimations(); camera = context.worldCamera; viewportSection = context.worldSection
        if previousView == nil { picks = [] }
    }

    private func prepareComponentReferences(before boundary: CADID?) {
        guard var context = componentViewport else { return }
        componentViewportTask?.cancel()
        context.referenceBoundary = boundary; context.referenceRequest = UUID()
        componentViewport = context
        let evaluation = authoringPart
        let manifest = evaluation.package.manifest
        var bodies = boundary.map { evaluation.bodies(before: $0) } ?? evaluation.bodies
        if let feature = manifest.features.first(where: { $0.id == boundary }) {
            var versions = Set(bodies.map(\.version))
            for case .projectedEdge(let version, _, _) in feature.projectedEdgeInputs {
                if versions.insert(version).inserted, let body = evaluation.versions[version] { bodies.append(body) }
            }
        }
        let relative = context.pose.inverse
        let inputs = bodies.compactMap { body -> (EvaluatedBody, AssemblyRigidPose)? in
            let owner = componentOwner(ofBody: body.id)
            guard owner != context.owner else { return nil }
            let source = manifest.componentPlacement(owner).rigidPose
            return sameComponentPose(source, context.pose) ? nil : (body, relative.composed(with: source))
        }
        let cached = componentViewportReferences
        let request = context.referenceRequest
        componentViewportTask = Task { [weak self, geometry] in
            var placed: [BodyVersion: (authored: Solid, placed: EvaluatedBody)] = [:]
            for (body, pose) in inputs {
                guard !Task.isCancelled else { return }
                if let entry = cached[body.version], entry.authored === body.scene.solid {
                    placed[body.version] = entry
                } else if let reference = try? await pose.placed(body, using: geometry) {
                    placed[body.version] = (body.scene.solid, reference)
                }
            }
            guard let self, !Task.isCancelled, self.componentViewport?.referenceRequest == request else { return }
            self.componentViewportReferences = placed
            self.componentViewportTask = nil
            self.viewportGeneration = UUID()
        }
    }

    func changedBodyIndices(in bodies: [EvaluatedBody]) -> IndexSet {
        guard showsUncommittedGeometry else { return IndexSet() }
        if nativeInsertion?.candidate != nil { return IndexSet(bodies.indices.filter { part.active[bodies[$0].id] == nil }) }
        return IndexSet(bodies.indices.filter { index in
            let body = bodies[index]
            guard part.active[body.id] == body.version else { return true }
            let original = componentViewport != nil && !isShowingSketchSolidPreview
                ? part.versions[body.version].flatMap(componentViewportBody) : part.assembledBody(body.version)
            guard let original else { return true }
            return body.scene.solid !== original.scene.solid
        })
    }

    var previewViewportBodies: [EvaluatedBody] {
        guard preview != nil else { return [] }
        let bodies = visibleGeometry, outputs = Set(previewBodies.map(\.id)), changed = changedBodyIndices(in: bodies)
        return bodies.enumerated().compactMap { outputs.contains($1.id) || changed.contains($0) ? $1 : nil }
    }

    var previewRemovedVolume: Double? {
        guard let command else { return nil }
        if command.kind == .repeatFeature, command.repeatMode == .cut, !previewFeatureRepeats.isEmpty {
            return -previewFeatureRepeats.reduce(0) { $0 + $1.volumeChange }
        }
        if command.isScopedProfileCut || command.isScopedHole || command.isSketchPlaneHole {
            let removals = previewScopedCutRemovals
            return removals.isEmpty ? nil : removals.reduce(0) { $0 + $1.removedVolume }
        }
        let cutsMaterial = switch command.kind {
        case .hole, .thread, .cut, .shell: true
        case .extrude, .revolve, .sweep, .loft: command.mode == .cut
        case .boolean: command.operation == .cut || command.operation == .intersect
        default: false
        }
        return cutsMaterial ? previewTargetVolumeChange(for: command).map(-) : nil
    }

    var previewScopedCutRemovals: [ScopedCutRemoval] {
        guard canApplyPreview, let command, command.isScopedProfileCut || command.isScopedHole || command.isSketchPlaneHole else { return [] }
        return preview?.result.scopedCutRemovals[command.id] ?? []
    }

    var previewFeatureRepeats: [FeatureRepeatResult] {
        guard canApplyPreview, let command, command.kind == .repeatFeature else { return [] }
        return preview?.result.repeatResults[command.id] ?? []
    }

    var modelTargetVersions: Set<BodyVersion> {
        guard let command else { return [] }
        if command.isSketchPlaneHole { return Set(command.sketchHoleTargets) }
        if command.kind == .repeatFeature { return Set(command.repeatTargets) }
        if command.isScopedProfileCut { return Set(command.profileCutTargets) }
        if command.isScopedProfileJoin { return Set(command.profileJoinTargets.prefix(1)) }
        return Set((command.needsTarget ? command.target : nil).map { [$0] } ?? [])
    }

    var modelOperandVersions: Set<BodyVersion> {
        guard let command else { return [] }
        if command.isScopedProfileJoin { return Set(command.profileJoinTargets.dropFirst()) }
        if command.isScopedHole { return Set(command.additionalHoleTargets) }
        return Set(command.booleanTools)
    }

    var previewScopedProfileJoin: ScopedJoinResult? {
        guard canApplyPreview, let command, command.isScopedProfileJoin else { return nil }
        return preview?.result.scopedJoinResults[command.id]
    }

    var previewAddedVolume: Double? {
        if command?.isScopedProfileJoin == true { return previewScopedProfileJoin?.addedVolume }
        guard let command, (command.kind == .repeatFeature && command.repeatMode == .join)
            || (command.supportsProfilePattern && command.mode == .join && command.patternKind != .none)
            || ((command.kind == .sweep || command.kind == .loft) && command.mode == .join)
            || (command.kind == .boolean && command.operation == .union) || command.joinsCopySource else { return nil }
        return previewTargetVolumeChange(for: command)
    }

    var previewJoinsCopySource: Bool {
        guard let command, command.kind.createsCopies,
              let feature = preview?.result.package.manifest.features.first(where: { $0.id == command.id }) else { return false }
        switch feature.parameters {
        case .bodyPattern(let p): return p.result == .joinSource
        case .pathPattern(let p): return p.result == .joinSource
        case .pointPattern(let p): return p.result == .joinSource
        case .bodyMirror(let p): return p.result == .joinSource
        default: return false
        }
    }

    private func previewTargetVolumeChange(for command: ModelCommand) -> Double? {
        guard canApplyPreview, let target = command.target,
              let before = part.versions[target]?.scene.properties.volume,
              let after = preview?.result.versions[BodyVersion(target.bodyId, command.id)]?.scene.properties.volume else { return nil }
        return after - before
    }

    var removedBodyCount: Int {
        guard showsUncommittedGeometry else { return 0 }
        let remaining = displayPart.active
        return part.active.keys.filter { remaining[$0] == nil }.count
    }

    private var visibleSketches: [(id: CADID, owner: CADID?, sketch: EvaluatedSketch, showingCopy: Bool)] {
        let displayed = displayPart, inputCommand = showsModelInputs ? command : nil
        if faceRepair != nil || (showsBodyIsolation && !showsComponentIsolation && inputCommand?.sketchHandoff == nil) { return [] }
        let diagnosed = visibleInvalidProfile?.sketch, inspectedSection = viewportLoftSectionOutline?.sketch
        let imported = nativeInsertionPreviewSketchIDs
        let filteredComponents = !hiddenComponentIDs.isEmpty || showsComponentIsolation
        let displayedOwners = filteredComponents ? displayed.package.manifest.componentOwnership.features : [:]
        return displayed.package.manifest.features.prefix { $0.id != inputCommand?.id }.compactMap { feature in
            let id = feature.id
            let source = id == inspectedSection ? authoringPart : displayed
            if let inputCommand, inputCommand.sketchHandoff != nil, id != inputCommand.profile { return nil }
            let showingCopy = imported.contains(id)
            let required = showingCopy || diagnosed == id || inspectedSection == id || inputCommand?.editingProfile == id ||
                  pathPlane?.path == id || inputCommand?.profile == id || inputCommand?.sweep.pathSketch == id ||
                  (inputCommand?.isSketchPlaneHole == true && inputCommand?.hole?.layoutSketch == id) ||
                  inputCommand?.loftProfiles.contains(Optional(id)) == true
            guard let sketch = source.sketches[id], required || displayed.sketchVisible(id) else { return nil }
            if filteredComponents && !required {
                let owner = displayedOwners[id]
                guard componentIsVisible(owner), !showsComponentIsolation || bodyIsolation?.scope == .component(owner) else { return nil }
            }
            return (id, feature.componentID, sketch, showingCopy)
        }
    }

    struct SpatialRoute {
        let reference: ViewportSketchPath.Reference
        let samples: [SIMD3<Double>]
        let stations: [SIMD3<Double>]
    }

    /// Show all standalone routes, but only the selected route through a finished solid.
    var viewportSpatialRoutes: [SpatialRoute] {
        guard !showsSketchCanvas, !isShowingSketchSolidPreview, sketchProjectionVisit == nil,
              !isShowingExplodedView, effectiveStudioSettings == nil, faceRepair == nil,
              !showsBodyIsolation || showsComponentIsolation else { return [] }
        let displayed = displayPart, manifest = displayed.package.manifest
        let standalone = displayed.active.isEmpty
        guard standalone || selectedFeature != nil else { return [] }
        return manifest.features.compactMap { feature in
            let id = feature.id
            guard standalone || id == selectedFeature, case .spatial(.path(let path)) = feature.parameters,
                  displayed.states[id] == .valid, componentIsVisible(feature.componentID),
                  !showsComponentIsolation || bodyIsolation?.scope == .component(feature.componentID),
                  let samples = try? path.samples(subdivisions: 40),
                  let stations = try? path.solved() else { return nil }
            let pose = manifest.componentPlacement(feature.componentID).rigidPose
            let transform = componentViewport.map { $0.pose.inverse.composed(with: pose) } ?? pose
            return SpatialRoute(reference: .init(profile: id, entity: id, isAxis: false),
                                samples: samples.map(transform.point), stations: stations.map(transform.point))
        }
    }

    var viewportSketches: [ViewportSketch] {
        if sketchProjectionVisit != nil || isShowingSketchSolidPreview { return [] }
        let draft = inspectingSolidDuringSketch && confirmation == nil ? sketch : nil
        let boundaries = handoffRegionBoundaries
        let pointLayout = showsModelInputs && command?.kind == .pointPattern
        let manifest = displayPart.package.manifest, hasPlacement = manifest.components.contains { $0.placement != nil }
        var geometry: [ViewportSketch] = visibleSketches.filter { $0.id != draft?.id }.flatMap { id, owner, sketch, showingCopy in
            let entities = boundaries.isEmpty ? sketch.solution.sketch.entities : boundaries
            let frame = hasPlacement ? viewportFrame(sketch.frame, owner: owner, manifest: manifest) : sketch.frame
            return entities.compactMap { entity -> ViewportSketch? in
                if entity.construction {
                    if pointLayout, BodyPointPatternParameters.supports(entity) {
                        return ViewportSketch(reference: .init(profile: id, entity: entity.id, isAxis: false), curve: entity.curve, frame: frame)
                    }
                    let revolveAxis = showsModelInputs && command?.kind == .revolve && command?.profile == id && entity.curve.kind == .line
                    guard showingCopy || revolveAxis else { return nil }
                }
                return ViewportSketch(reference: .init(profile: id, entity: entity.id, isAxis: entity.construction),
                                      curve: entity.curve, frame: frame)
            }
        }
        let projections = viewportSketchProjections
        if let draft, let frame = draft.placedFrame {
            let proposed = sketchEdgeProjection?.solution?.sketch ?? draft.draft
            let previewEntities = Set(projections.map(\.reference.entity))
            geometry += proposed.entities.filter { !$0.construction && !previewEntities.contains($0.id) }.map {
                ViewportSketch(reference: .init(profile: draft.id, entity: $0.id, isAxis: false), curve: $0.curve, frame: frame)
            }
        }
        if showsModelInputs, let command, command.kind == .revolve, command.revolveAxisSource != .constructionLine,
           let profile = command.profile, let sketch = authoringPart.sketches[profile],
           let guide = revolveAxisGuide(for: command, sketch: sketch) {
            geometry.append(.init(reference: .init(profile: profile, entity: guide.id, isAxis: true), curve: guide.curve, frame: sketch.frame))
        }
        if boundaries.isEmpty, showsModelInputs, let profile = command?.profile, let region = selectedProfileRegion,
           let frame = authoringPart.sketches[profile]?.frame {
            geometry += region.draft.entities.map {
                ViewportSketch(reference: .init(profile: profile, entity: $0.id, isAxis: false), curve: $0.curve, frame: frame)
            }
        }
        return geometry + projections
    }

    private func viewportFrame(_ frame: SketchFrame, owner: CADID?, manifest: PartManifest) -> SketchFrame {
        let pose = manifest.componentPlacement(owner).rigidPose
        let transform = componentViewport.map { $0.pose.inverse.composed(with: pose) } ?? pose
        if transform.isIdentity { return frame }
        return SketchFrame(origin: transform.point(frame.origin), xDirection: transform.rotation.act(frame.xDirection),
                           yDirection: transform.rotation.act(frame.yDirection))
    }

    var viewportSketchProjections: [ViewportSketch] {
        guard let sketch, let frame = sketch.placedFrame, let projection = sketchEdgeProjection,
              let proposed = projection.solution?.sketch else { return [] }
        let ids = Set(projection.projectedEntities)
        return proposed.entities.filter { ids.contains($0.id) }.map {
            ViewportSketch(reference: .init(profile: sketch.id, entity: $0.id, isAxis: true), curve: $0.curve, frame: frame)
        }
    }

    var viewportExtrusionStartGuide: [ViewportSketch] {
        guard showsModelInputs, let command, command.acceptsSweepExtent, command.usesStartOffset,
              let profile = command.profile, let sketch = authoringPart.sketches[profile],
              let frame = extrusionStartFrame(for: command, from: sketch.frame), frame != sketch.frame else { return [] }
        return commandProfileCurves(from: sketch.solution.sketch, command: command).map {
            ViewportSketch(reference: .init(profile: profile, entity: $0.id, isAxis: false), curve: $0.curve, frame: frame)
        }
    }

    var viewportExtrusionEndGuides: [ViewportSketch] {
        guard showsModelInputs, let command, command.usesTwoSidedDepth,
              let profile = command.profile, let sketch = authoringPart.sketches[profile],
              let frame = extrusionStartFrame(for: command, from: sketch.frame),
              let forward = try? command.dimensionValue(.amount, unit: unit),
              let reverse = try? command.extrusionReverseDistance(forward: forward, unit: unit) else { return [] }
        let curves = commandProfileCurves(from: sketch.solution.sketch, command: command)
        return [frame.offsetAlongNormal(by: -reverse), frame.offsetAlongNormal(by: forward)].flatMap { end in
            curves.map { ViewportSketch(reference: .init(profile: profile, entity: $0.id, isAxis: false), curve: $0.curve, frame: end) }
        }
    }

    var viewportRevolveEndGuides: [ViewportSketch] {
        guard showsModelInputs, let command, command.kind == .revolve, command.revolveDirection != .oneSide,
              let angles = try? command.revolveAngles(unit: unit), abs(angles.end - angles.start) < 2 * .pi,
              let profile = command.profile, let sketch = authoringPart.sketches[profile],
              let axis = revolveAxisGuide(for: command, sketch: sketch),
              case .line(let start, let end) = axis.curve else { return [] }
        let manifest = authoringPart.package.manifest
        let owner = manifest.features.first { $0.id == profile }?.componentID
        let frame = viewportFrame(sketch.frame, owner: owner, manifest: manifest)
        let curves = commandProfileCurves(from: sketch.solution.sketch, command: command)
        guard let first = try? RevolveParameters.rotatedFrame(frame, about: (start, end), by: angles.start),
              let last = try? RevolveParameters.rotatedFrame(frame, about: (start, end), by: angles.end) else { return [] }
        return [first, last].flatMap { limit in
            curves.map { ViewportSketch(reference: .init(profile: profile, entity: $0.id, isAxis: false), curve: $0.curve, frame: limit) }
        }
    }

    private func extrusionStartFrame(for command: ModelCommand, from frame: SketchFrame) -> SketchFrame? {
        try? ExtrudeParameters.startFrame(from: frame, offset: command.extrusionStartOffset(unit: unit))
    }

    var activeExtrusionDepthField: ModelInputError.Field? { extrusionDepthDrag?.field }

    var extrusionDepthGuides: [ExtrusionDepthGuide] {
        guard let draft = command, draft.enabled, draft.kind == .extrude, draft.extent == .distance,
              blueprintSplit == nil, viewportSection == nil, confirmation == nil, !commandSearch,
              !hasActiveModelPlacement, !fileFinalizing, !saving,
              !draft.awaitsSketchHandoffChoice, let profile = draft.profile, let sketch = authoringPart.sketches[profile],
              let preview, preview.result.states[draft.id] == .valid,
              let frame = extrusionStartFrame(for: draft, from: sketch.frame),
              let forward = try? draft.dimensionValue(.amount, unit: unit) else { return [] }
        let curves = commandProfileCurves(from: sketch.solution.sketch, command: draft)
        guard let bounds = Paper.Bounds(draft: SketchDraft(entities: curves)) else { return [] }
        let anchor = frame.world((bounds.minimum + bounds.maximum) * 0.5)
        func guide(_ field: ModelInputError.Field, depth: Double, sign: Double, scale: Double = 1) -> ExtrusionDepthGuide {
            let direction = frame.normal * sign
            return ExtrusionDepthGuide(field: field, end: anchor + direction * (depth / scale), direction: direction,
                                       value: depth, depthScale: scale, isLinked: !draft.hasLiteralLength(field, unit: unit))
        }
        switch draft.direction {
        case .normal: return [guide(.amount, depth: forward, sign: 1)]
        case .reverse: return [guide(.amount, depth: forward, sign: -1)]
        case .symmetric: return [guide(.amount, depth: forward, sign: 1, scale: 2)]
        case .twoSides:
            guard let reverse = try? draft.dimensionValue(.reverseDistance, unit: unit) else { return [] }
            return [guide(.amount, depth: forward, sign: 1), guide(.reverseDistance, depth: reverse, sign: -1)]
        }
    }

    func beginExtrusionDepthDrag(_ field: ModelInputError.Field) -> UUID? {
        guard extrusionDepthDrag == nil, canApplyPreview, let draft = command, let preview = settledPreview,
              let guide = extrusionDepthGuides.first(where: { $0.field == field && !$0.isLinked }) else { return nil }
        let drag = ExtrusionDepthDrag(field: field, startingDepth: guide.value, start: draft, latest: draft,
                                      preview: preview, automaticPreview: automaticPreview,
                                      evaluation: part.evaluationID, documentID: part.package.manifest.documentId, camera: camera)
        extrusionDepthDrag = drag
        return drag.token
    }

    @discardableResult
    func updateExtrusionDepthDrag(_ token: UUID, to value: Double) -> Bool {
        guard var drag = extrusionDepthDrag, drag.token == token else { return false }
        guard matchesExtrusionDepthDraft(drag), camera == drag.camera, !fileFinalizing, !commandSearch, !saving,
              !isWorking || isPreviewing else {
            cancelExtrusionDepthDrag(token); return false
        }
        guard value.isFinite else { return false }
        let tolerance = 8 * max(1, abs(value), abs(drag.startingDepth)).ulp
        let draft: ModelCommand
        if abs(value - drag.startingDepth) <= tolerance { draft = drag.start }
        else if let updated = draftAdjustingExtrusionDepth(drag.field, to: value, from: drag.latest) { draft = updated }
        else { return false }
        guard draft != drag.latest else { return true }
        drag.latest = draft; extrusionDepthDrag = drag
        changeCommand(livePreview: true, extrusionGesture: token) { $0 = draft }
        return command == draft
    }

    func finishExtrusionDepthDrag(_ token: UUID) {
        guard let drag = extrusionDepthDrag, drag.token == token else { return }
        guard matchesExtrusionDepthDraft(drag), camera == drag.camera else { cancelExtrusionDepthDrag(token); return }
        extrusionDepthDrag = nil
    }

    @discardableResult
    func cancelExtrusionDepthDrag(_ token: UUID? = nil) -> Bool {
        guard let drag = extrusionDepthDrag, token == nil || token == drag.token else { return false }
        extrusionDepthDrag = nil
        guard matchesExtrusionDepthDraft(drag), !fileFinalizing else { return true }
        if isPreviewing { cancelLoad(keepingPreview: true) }
        command = drag.start; settledPreview = drag.preview; transientPreview = nil
        previewMatchesInputs = true; automaticPreview = drag.automaticPreview
        error = nil; inputIssue = nil; profileIssues = []; viewportGeneration = UUID()
        return true
    }

    private func matchesExtrusionDepthDraft(_ drag: ExtrusionDepthDrag) -> Bool {
        part.evaluationID == drag.evaluation && part.package.manifest.documentId == drag.documentID && command == drag.latest
    }

    @discardableResult
    func nudgeExtrusionDepth(_ field: ModelInputError.Field, by millimeters: Double) -> Bool {
        guard extrusionDepthDrag == nil, !isWorking || isPreviewing, let draft = command,
              let guide = extrusionDepthGuides.first(where: { $0.field == field && !$0.isLinked }),
              let next = draftAdjustingExtrusionDepth(field, to: guide.value + millimeters, from: draft) else { return false }
        changeCommand(livePreview: true) { $0 = next }
        return true
    }

    private func draftAdjustingExtrusionDepth(_ field: ModelInputError.Field, to value: Double, from draft: ModelCommand) -> ModelCommand? {
        guard value.isFinite, draft.hasLiteralLength(field, unit: unit),
              let input = ModelNumericInput(field, for: draft, sketchSpace: .datum),
              let starting = input.value(in: draft, unit: unit) else { return nil }
        let limits = input.bounds(at: starting)
        let opposite = field == .amount ? ModelInputError.Field.reverseDistance : .amount
        let other = draft.usesTwoSidedDepth ? (try? draft.dimensionValue(opposite, unit: unit)) ?? 0 : 0
        let upper = max(limits.lowerBound, limits.upperBound - other)
        let clamped = min(upper, max(limits.lowerBound, value))
        let quantized = min(upper, (clamped * 1_000).rounded() / 1_000)
        guard starting != quantized else { return draft }
        var adjusted = draft
        input.setExact(quantized, unit: unit, in: &adjusted)
        return adjusted
    }

    var viewportSketchPatternLayout: SketchPatternLayout? {
        guard showsModelInputs, let command else { return nil }
        if command.kind == .repeatFeature { return repeatLayout(for: command) }
        guard command.supportsProfilePattern, let profile = command.profile,
              let sketch = authoringPart.sketches[profile], let frame = profilePatternFrame(for: command, from: sketch.frame),
              let pattern = try? command.repetitionPattern(unit: unit) else { return nil }
        let draft = sketch.solution.sketch
        if case .circular(let circle) = pattern, (try? circle.validateCenter(in: draft.coordinateSpace)) == nil { return nil }
        var entities = commandProfileCurves(from: draft, command: command)
        if command.kind == .revolve, let axis = revolveAxisGuide(for: command, sketch: sketch) { entities.append(axis) }
        return SketchPatternLayout(profile: profile, frame: frame, entities: entities,
                                   pattern: pattern, snapPoints: isPickingPatternCenter ? sketchPatternSnapPoints(in: draft) : [])
    }

    private func profilePatternFrame(for command: ModelCommand, from frame: SketchFrame) -> SketchFrame? {
        command.acceptsSweepExtent ? extrusionStartFrame(for: command, from: frame) : frame
    }
    private func commandProfileCurves(from draft: SketchDraft, command: ModelCommand) -> [SketchEntity] {
        if command.acceptsSelectedContours, command.usesProfileRegion {
            guard let reference = command.profileRegion, let profile = command.profile else { return [] }
            return (try? profileRegions(for: profile).get())?.first(where: { $0.reference == reference })?.draft.entities ?? []
        }
        let chosen = command.usesThinWall ? nil : command.profileCurveIDs.map(Set.init)
        return draft.entities.filter { $0.contributesToProfile && (chosen?.contains($0.id) ?? true) }
    }

    var viewportBodyPatternGuide: BodyPatternGuide? {
        guard confirmation == nil, !isPickingModelPlaneFace, let command, command.kind == .bodyPattern,
              let frame = command.bodyPatternFrame, command.patternKind == .circular || command.patternFace != nil else { return nil }
        let limit = command.bodyPatternCoordinateSpace.coordinateLimit, range = -limit...limit
        let center: Point2? = if command.patternKind == .circular,
                                 let x = try? command.dimensionValue(.patternCenterX, unit: unit), range.contains(x),
                                 let y = try? command.dimensionValue(.patternCenterY, unit: unit), range.contains(y) {
            Point2(x, y)
        } else { nil }
        return BodyPatternGuide(frame: frame, center: center,
                                showsOrigin: isPickingPatternCenter || command.patternFace != nil,
                                showsAxes: command.patternFace != nil, rise: command.helicalPatternSpan(unit: unit)?.rise)
    }

    var viewportPointPatternGuide: (seed: SIMD3<Double>, copies: [SIMD3<Double>])? {
        guard confirmation == nil, let command, command.kind == .pointPattern,
              let id = command.profile, let sketch = authoringPart.sketches[id],
              let first = command.pointPatternCenters.first else { return nil }
        let manifest = authoringPart.package.manifest
        let owner = manifest.features.first { $0.id == id }?.componentID
        let frame = viewportFrame(sketch.frame, owner: owner, manifest: manifest)
        let layout = sketch.solution.sketch
        if command.pointPatternCenters.count == 1,
           let entity = layout.entities.first(where: { $0.id == first }),
           let point = HoleParameters.sketchCenter(in: entity.curve) {
            return (frame.world(point), [])
        }
        guard let parameters = try? BodyPointPatternParameters(centers: command.pointPatternCenters),
              let points = try? parameters.stationPoints(in: layout), let seed = points.first else { return nil }
        return (frame.world(seed), points.dropFirst().map { frame.world($0) })
    }

    var viewportPathPatternGuide: PathPatternGuide? {
        guard confirmation == nil, let command, command.kind == .pathPattern,
              let id = command.profile, let sketch = authoringPart.sketches[id],
              let parameters = try? command.pathPatternParameters(unit: unit) else { return nil }
        let manifest = authoringPart.package.manifest
        let owner = manifest.features.first { $0.id == id }?.componentID
        let frame = viewportFrame(sketch.frame, owner: owner, manifest: manifest)
        let route = Set(command.pathPatternRoute)
        let selected = sketch.solution.sketch.entities.filter { route.contains($0.id) }
        guard selected.count == route.count else { return nil }
        return PathPatternGuide(parameters: parameters, sketch: SketchDraft(entities: selected), frame: frame)
    }

    @discardableResult
    func showBox() -> Task<Void, Never> {
        let geometry = geometry
        return replaceScene(name: "Box") {
            let solid = try await geometry.box(width: 60, depth: 40, height: 25)
            return try await geometry.scene(for: solid)
        }
    }

    enum ExchangeFormat: String, Sendable { case step = "STEP", stl = "STL" }
    enum ExportProgress { case writing, canceling }
    var isExporting: Bool { exportProgress != nil || movieProgress != nil }

    struct ExportScope: Sendable {
        struct Body: Identifiable, Sendable {
            let id: CADID, label: String, assemblyPath: [String], visible: Bool
            let item: GeometryService.ExchangeBody, properties: SolidProperties

            var componentID: CADID? = nil
            var componentName: String? = nil

            var printingBody: PrintingSTLExport.SelectedBody {
                .init(id: id, name: label, solid: item.solid, properties: properties)
            }
        }
        let bodies: [Body], initialSelection: Set<CADID>, isolatedBodyIDs: Set<CADID>, problems: [String]
        var visibleBodies: [Body] { bodies.filter(\.visible) }
        var visible: [GeometryService.ExchangeBody] { visibleBodies.map(\.item) }
        var isolatedBodies: [Body] { bodies.filter { $0.visible && isolatedBodyIDs.contains($0.id) } }
        func selectedBodies(_ ids: Set<CADID>) -> [Body] { bodies.filter { ids.contains($0.id) } }
        func chosen(_ ids: Set<CADID>) -> [GeometryService.ExchangeBody] { selectedBodies(ids).map(\.item) }
    }

    struct ExportRequest: Identifiable, Sendable {
        let id = UUID()
        let format: ExchangeFormat, fileName: String, displayUnit: LengthUnit, scope: ExportScope
        let evaluationID: UUID, modelRevision: UInt64, entryID: UUID?
    }

    struct STLShellReview: Sendable {
        let requestID: UUID
        let bodyIDs: [CADID]
        let report: PrintingSTLExport.ShellReport
    }

    struct STEPPreparation: Sendable {
        let requestID: UUID
        let bodyIDs: [CADID]
        fileprivate enum Payload: Sendable {
            case file(Data)
            case archive(STEPSet.Prepared)

            func write(to url: URL) throws {
                switch self {
                case .file(let bytes): try bytes.write(to: url)
                case .archive(let set): try set.write(to: url)
                }
            }
        }
        fileprivate let payload: Payload
        var byteCount: Int {
            switch payload {
            case .file(let data): data.count
            case .archive(let set): set.byteCount
            }
        }
        var isArchive: Bool { if case .archive = payload { true } else { false } }
        var occurrenceCount: Int { bodyIDs.count }
    }

    struct ExchangeSaveJob: Sendable {
        let request: ExportRequest
        let bodyIDs: [CADID]
        let stlMode: PrintingSTLExport.Mode
        var stlQuality: STLQuality = .standard
        let review: STLShellReview?
        let acknowledged: Bool
        var stepPreparation: STEPPreparation? = nil
        var stepZIP = false

        var fileExtension: String {
            if request.format == .step, stepZIP { return "zip" }
            if request.format == .stl, stlMode == .perBody, bodyIDs.count > 1 { return "zip" }
            return request.format.rawValue.lowercased()
        }

        var fileName: String {
            if fileExtension == "zip" {
                let stem = (request.fileName as NSString).deletingPathExtension
                return stem + "-" + request.format.rawValue + ".zip"
            }
            return request.fileName
        }

        var hasCurrentShellReview: Bool {
            guard request.format == .stl, stlMode == .separateShells, bodyIDs.count > 1 else { return true }
            guard let review, review.requestID == request.id, review.bodyIDs == bodyIDs else { return false }
            return !review.report.needsAcknowledgment || acknowledged
        }

        var hasPreparedSTEP: Bool {
            guard request.format == .step else { return true }
            guard let stepPreparation else { return false }
            return stepPreparation.requestID == request.id && stepPreparation.bodyIDs == bodyIDs && stepPreparation.isArchive == stepZIP
        }
    }

    var canChooseExport: Bool { entry != nil && !editing && !isExporting && exportRequest == nil && !commandSearch }

    enum FileOutput: Equatable {
        case save, saveCopy, step, stl, image(ImageExportSubject), library
    }

    struct SaveOrExportRequest: Identifiable {
        struct ImageOption: Identifiable {
            let id: ImageExportSubject
            let title: String
            let detail: String
            let available: Bool
        }

        let id = UUID()
        let documentName: String
        let hasSavedLocation: Bool
        let exchangeUnavailable: String?
        let includesRebuildIssues: Bool
        let imageOptions: [ImageOption]
        let preferredImage: ImageExportSubject
        fileprivate let context: FileOutputContext
        fileprivate let imageContext: FileOutputImageContext

        func allows(_ choice: FileOutput) -> Bool {
            switch choice {
            case .save, .library: return true
            case .saveCopy: return hasSavedLocation
            case .step, .stl: return exchangeUnavailable == nil
            case .image(let subject): return imageOptions.contains { $0.id == subject && $0.available }
            }
        }
    }

    fileprivate struct FileOutputContext: Equatable {
        let documentID: CADID, evaluationID: UUID, modelRevision: UInt64, entryID: UUID?
        let url: URL?
        let selectionGeneration: UUID
        let picks: [Pick]
    }

    fileprivate struct FileOutputImageContext: Equatable {
        let camera: Camera
        let section: ViewportSection?
        let split: Double?
        let studio: StudioSettings?
    }

    private var fileOutputContext: FileOutputContext {
        .init(documentID: part.package.manifest.documentId, evaluationID: part.evaluationID,
              modelRevision: part.package.manifest.revision, entryID: entry?.id,
              url: url, selectionGeneration: viewportGeneration, picks: picks)
    }

    private var fileOutputImageContext: FileOutputImageContext {
        .init(camera: camera, section: viewportSection, split: blueprintSplit, studio: effectiveStudioSettings)
    }

    var canRequestSaveOrExport: Bool {
        !editing && !saving && !isExporting && !waitingForInitialContents && exportRequest == nil
            && saveOrExportRequest == nil
    }
    var canShowSaveOrExport: Bool { canRequestSaveOrExport && !commandSearch }

    func requestSaveOrExport() { if canRequestSaveOrExport { pendingSaveOrExport = true } }

    func takeSaveOrExportRequest() -> Bool {
        defer { pendingSaveOrExport = false }
        return pendingSaveOrExport && canShowSaveOrExport
    }

    func showSaveOrExport() {
        guard canShowSaveOrExport else { return }
        let scope = exportScope()
        let options = fileOutputImageOptions(hasRebuildIssues: !scope.problems.isEmpty)
        let preferred = [ImageExportSubject.sketch, .selectedPart, .studio].first { subject in
            options.contains { $0.id == subject && $0.available }
        } ?? .viewport
        saveOrExportRequest = SaveOrExportRequest(
            documentName: url?.deletingPathExtension().lastPathComponent ?? recoveryTitle ?? entry?.name ?? "Untitled",
            hasSavedLocation: url != nil,
            exchangeUnavailable: canChooseExport && !scope.bodies.isEmpty ? nil : "Create or import a valid solid first.",
            includesRebuildIssues: !scope.problems.isEmpty, imageOptions: options, preferredImage: preferred,
            context: fileOutputContext, imageContext: fileOutputImageContext)
    }

    private func fileOutputImageOptions(hasRebuildIssues: Bool) -> [SaveOrExportRequest.ImageOption] {
        let selectedPart = focusedBody.map { bodyDisplayNames.label(for: $0.id) }
        let sketchName = sketchImageSource(nil)?.name
        let studioDetail: String = switch effectiveStudioSettings?.inspection {
        case .draft: "Capture draft colors for the chosen pull direction and angle."
        case .zebra: "Capture reflected stripes for surface inspection."
        default: "Capture the current Studio lighting and backdrop."
        }
        let choices: [(ImageExportSubject, String, String, String)] = [
            (.viewport, "Viewport", "Capture the visible solids and current camera.", "Show a valid solid in the Solid workspace."),
            (.selectedPart, "Selected Part", selectedPart.map { "Capture only \($0)." } ?? "",
             "Select one part in the Solid workspace."),
            (.sketch, "Selected Sketch", sketchName.map { "Capture \($0) with its dimensions." } ?? "",
             "Select a solved sketch with geometry in the feature list."),
            (.studio, "Photo Studio", studioDetail, "Open Photo Studio with a visible solid.")
        ]
        return choices.map { subject, title, detail, unavailable in
            let needsRebuild = subject != .sketch && hasRebuildIssues
            let available = !needsRebuild && canExportImage(subject)
            return .init(id: subject, title: title, detail: available ? detail
                         : needsRebuild ? "Resolve the model’s rebuild issues before capturing a solid image." : unavailable,
                         available: available)
        }
    }

    func matchesSaveOrExport(_ choice: FileOutput, from request: SaveOrExportRequest) -> Bool {
        guard request.context == fileOutputContext, request.allows(choice) else { return false }
        if case .image(let subject) = choice, subject != .sketch { return request.imageContext == fileOutputImageContext }
        return true
    }

    func canContinueSaveOrExport(_ choice: FileOutput, from request: SaveOrExportRequest) -> Bool {
        guard canShowSaveOrExport, matchesSaveOrExport(choice, from: request) else { return false }
        switch choice {
        case .save, .saveCopy: return canSave
        case .step, .stl: return canChooseExport
        case .image(let subject): return canExportImage(subject)
        case .library: return true
        }
    }

    var canInsertReusablePart: Bool {
        !editing && !saving && !waitingForInitialContents && !isExporting && exportRequest == nil
    }

    var canCaptureLibraryPart: Bool { canInsertReusablePart && !part.active.isEmpty }

    var libraryComponentCaptureChoice: PartLibraryWindow.ComponentCaptureChoice? {
        guard canInsertReusablePart else { return nil }
        let manifest = part.package.manifest
        let id = effectiveComponentID ?? manifest.documentId
        guard let component = NativePartInsertion.reusableComponents(in: manifest).first(where: { $0.id == id }) else { return nil }
        let owner = activeComponentID
        let bodyCount = part.active.keys.count { componentOwner(ofBody: $0) == owner }
        let sketchCount = part.sketches.count { id, sketch in
            componentOwner(ofFeature: id) == owner && !sketch.solution.sketch.entities.isEmpty
        }
        guard bodyCount > 0 || sketchCount > 0 else { return nil }
        return .init(id: component.id, name: component.name, bodyCount: bodyCount, sketchCount: sketchCount)
    }

    func requestPartLibrary(_ request: PartLibraryRequest) { pendingPartLibrary = request }

    func takePartLibraryRequest() -> PartLibraryRequest? {
        defer { pendingPartLibrary = nil }
        return pendingPartLibrary
    }

    func requestPartsList() { if canShowPartsList { pendingPartsList = true } }

    func takePartsListRequest() -> Bool {
        defer { pendingPartsList = false }
        return pendingPartsList && canShowPartsList
    }

    func requestModelingWorkflows() { pendingModelingWorkflows = true }

    func takeModelingWorkflowsRequest() -> Bool {
        defer { pendingModelingWorkflows = false }
        return pendingModelingWorkflows
    }

    func requestSavedCameraViews() { pendingCameraViews = true }

    func takeSavedCameraViewsRequest() -> Bool {
        defer { pendingCameraViews = false }
        return pendingCameraViews && canManageSavedCameraViews
    }

    func requestImageExport(_ subject: ImageExportSubject) { pendingImageExport = subject }

    func takeImageExportRequest() -> ImageExportSubject? {
        defer { pendingImageExport = nil }
        guard let pendingImageExport, canExportImage(pendingImageExport) else { return nil }
        return pendingImageExport
    }

    func captureLibraryPart(bodyID: CADID) async throws -> PartLibraryWindow.Capture {
        try await captureLibraryPart(bodyIDs: [bodyID])
    }

    func captureLibraryPart(bodyIDs: Set<CADID>) async throws -> PartLibraryWindow.Capture {
        guard canCaptureLibraryPart, !commandSearch, !bodyIDs.isEmpty,
              bodyIDs.allSatisfy({ part.active[$0] != nil }) else {
            throw SketchError.invalid("Choose active solids after finishing the current edit.")
        }
        let source = part.evaluationID, revision = part.package.manifest.revision, document = part.package.manifest.documentId
        let saved = try await history.captureLibraryPart(bodyIDs: bodyIDs)
        let bodies = saved.assembledBodies
        guard !bodies.isEmpty else {
            throw SketchError.invalid("The library copy has no active solid.")
        }
        let presets = Dictionary(uniqueKeysWithValues: saved.package.manifest.bodies.map { ($0.id, $0.appearance) })
        let thumbnail = try await PartLibraryThumbnail.render(bodies, presets: presets)
        try Task.checkCancellation()
        guard part.evaluationID == source, part.package.manifest.revision == revision,
              part.package.manifest.documentId == document, canCaptureLibraryPart else {
            throw SketchError.invalid("The source document changed. Choose the bodies again to save their current version.")
        }
        return .init(package: saved.package, thumbnail: thumbnail)
    }

    func captureLibraryComponent(_ componentID: CADID, requireActive: Bool = true) async throws -> PartLibraryWindow.Capture {
        func canCapture() -> Bool {
            canInsertReusablePart && !commandSearch && (!requireActive || libraryComponentCaptureChoice?.id == componentID)
        }
        guard canCapture() else {
            throw SketchError.invalid("Activate a component with editable geometry before saving it to the library.")
        }
        let source = part.evaluationID, manifest = part.package.manifest
        let saved = try await history.captureLibraryComponent(componentID)
        let bodies = saved.part.assembledBodies
        let presets = Dictionary(uniqueKeysWithValues: saved.part.package.manifest.bodies.map { ($0.id, $0.appearance) })
        let thumbnail = bodies.isEmpty ? nil : try await PartLibraryThumbnail.render(bodies, presets: presets)
        try Task.checkCancellation()
        guard part.evaluationID == source, part.package.manifest.revision == manifest.revision,
              part.package.manifest.documentId == manifest.documentId, canCapture() else {
            throw SketchError.invalid("The source component changed. Choose its current version before saving.")
        }
        return .init(package: saved.part.package, thumbnail: thumbnail, componentID: saved.componentID)
    }

    func requestNativeInsertionPicker() {
        if canInsertReusablePart { pendingNativeInsertionPicker = true }
    }

    func takeNativeInsertionPickerRequest() -> Bool {
        defer { pendingNativeInsertionPicker = false }
        return pendingNativeInsertionPicker && canInsertReusablePart
    }

    private var bodyGroupMoveVisibleIDs: Set<CADID> {
        let visible = visibleBodyIDs.subtracting(temporarilyHiddenBodyIDs)
        guard showsBodyIsolation || !hiddenComponentIDs.isEmpty else { return visible }
        return visible.filter { isBodyComponentVisible($0) && isWithinBodyIsolation($0) }
    }

    var canBeginBodyGroupMove: Bool {
        guard canInsertReusablePart, workspace == .solid, !showsStudio, workflowRecording == nil else { return false }
        let available = bodyGroupMoveVisibleIDs.subtracting(part.bodyGroupMoveRestrictedIDs)
        return part.active.keys.lazy.filter { available.contains($0) }.prefix(2).count == 2
    }

    var suggestedBodyGroupMoveBodies: [CADID] {
        let selected = Set(focusedBodies.map(\.id) + picks.map(\.version.bodyId))
        let available = selected.intersection(bodyGroupMoveVisibleIDs).subtracting(part.bodyGroupMoveRestrictedIDs)
        return part.package.manifest.bodies.map(\.id).filter { available.contains($0) && part.active[$0] != nil }
    }

    func bodyGroupMoveIssue(for body: CADID) -> String? {
        guard part.active[body] != nil else { return "This body is unavailable." }
        guard bodyGroupMoveVisibleIDs.contains(body) else { return "Show this body in Solid view to include it." }
        return part.bodyGroupMoveRestrictedIDs.contains(body) ? "This body participates in an assembly placement." : nil
    }

    func requestBodyGroupMove() {
        if canBeginBodyGroupMove { pendingBodyGroupMove = true }
    }

    func takeBodyGroupMoveRequest() -> Bool {
        defer { pendingBodyGroupMove = false }
        return pendingBodyGroupMove && canBeginBodyGroupMove
    }

    @discardableResult
    func previewBodyGroupMove(_ targets: [BodyVersion], transform: RigidTransform,
                              revision: UInt64) -> Task<Void, Never>? {
        guard canBeginBodyGroupMove, !commandSearch, revision == part.package.manifest.revision,
              targets.allSatisfy({ bodyGroupMoveIssue(for: $0.bodyId) == nil }) else {
            report(SketchError.invalid("The document or available bodies changed. Choose the bodies again."))
            return nil
        }
        finishMeasurement()
        let operation = run(previewing: true, then: { $0.isPreparingBodyGroupMove = false }) { document in
            let candidate = try await document.history.prepareBodyGroupMove(targets, transform: transform)
            try Task.checkCancellation()
            guard document.part.package.manifest.revision == revision else {
                throw SketchError.invalid("The document changed during the group move preview.")
            }
            document.review(candidate, fitComparison: true)
        }
        isPreparingBodyGroupMove = true
        return operation
    }

    @discardableResult
    func beginNativeInsertion(from url: URL) -> Task<Void, Never>? {
        guard canInsertReusablePart, !commandSearch else { return nil }
        guard url.isFileURL, url.pathExtension.lowercased() == "maccad" else {
            report(SketchError.invalid("Choose a local MacCad package."))
            return nil
        }
        finishMeasurement()
        saveViewForEditing()
        let draft = NativeInsertionDraft(sourceName: url.lastPathComponent)
        nativeInsertion = draft
        picks = []
        viewportGeneration = UUID()
        return run { document in
            let package = try await NativePackage.open(url)
            try Task.checkCancellation()
            let source = try await document.history.prepareOpen(package)
            try Task.checkCancellation()
            guard var loaded = document.nativeInsertion, loaded.id == draft.id else { return }
            if source.bodies.isEmpty {
                guard !source.sketches.isEmpty,
                      let first = NativePartInsertion.reusableComponents(in: source.package.manifest).first else {
                    throw SketchError.invalid("The source part has no active solid bodies or editable sketches.")
                }
                loaded.selection = .component(first.id)
            }
            loaded.source = source
            document.nativeInsertion = loaded
        }
    }

    @discardableResult
    func beginLibraryInsertion(_ entry: ComponentLibraryStore.Entry, at origin: SIMD3<Double> = .zero) -> Task<Void, Never>? {
        guard canInsertReusablePart, !commandSearch, !isShowingExplodedView else { return nil }
        finishMeasurement()
        saveViewForEditing()
        let selection = entry.componentID.map(NativePartInsertion.Selection.component) ?? .all
        let draft = NativeInsertionDraft(sourceName: entry.name, libraryOrigin: origin, selection: selection)
        nativeInsertion = draft
        picks = []
        viewportGeneration = UUID()
        return run(previewing: true) { document in
            let source = try await document.history.prepareOpen(entry.package)
            try Task.checkCancellation()
            guard document.nativeInsertion?.id == draft.id else { return }
            document.nativeInsertion?.source = source
            let candidate = try await document.history.prepareNativeInsertion(source, selection: draft.selection, libraryOrigin: origin,
                                                                               componentID: document.effectiveComponentID)
            try Task.checkCancellation()
            guard document.nativeInsertion?.id == draft.id else { return }
            document.nativeInsertion?.candidate = candidate
            document.viewportGeneration = UUID()
        }
    }

    func setNativeInsertionSelection(_ selection: NativePartInsertion.Selection) {
        guard var draft = nativeInsertion, draft.libraryOrigin == nil,
              let source = draft.source, draft.selection != selection else { return }
        switch selection {
        case .all: break
        case .body(let id): guard source.active[id] != nil else { return }
        case .bodies(let ids): guard ids.allSatisfy({ source.active[$0] != nil }) else { return }
        case .component(let id):
            guard NativePartInsertion.reusableComponents(in: source.package.manifest).contains(where: { $0.id == id }) else { return }
        }
        if isWorking { cancelLoad() }
        draft.selection = selection
        draft.candidate = nil
        nativeInsertion = draft
        error = nil
        viewportGeneration = UUID()
    }

    var canPreviewNativeInsertion: Bool {
        guard let draft = nativeInsertion, draft.source != nil, !isWorking, !fileFinalizing else { return false }
        if case .bodies(let ids) = draft.selection { return !ids.isEmpty }
        return true
    }
    var canApplyNativeInsertion: Bool { nativeInsertion?.candidate != nil && !isWorking && !saving && !fileFinalizing }

    var nativeInsertionPreviewBodies: [EvaluatedBody] {
        guard let result = nativeInsertion?.candidate?.result else { return [] }
        return result.bodies.compactMap { part.active[$0.id] == nil ? result.assembledBody($0.version) : nil }
    }

    private var nativeInsertionPreviewSketchIDs: Set<CADID> {
        guard let insertion = nativeInsertion, let result = insertion.candidate?.result else { return [] }
        switch insertion.selection {
        case .component: break
        case .all where insertion.source?.bodies.isEmpty == true: break
        default: return []
        }
        return Set(result.package.manifest.features.dropFirst(part.package.manifest.features.count).compactMap { feature in
            if case .sketch = feature.parameters { return feature.id }
            return nil
        })
    }

    var nativeInsertionPreviewSketchCount: Int { nativeInsertionPreviewSketchIDs.count }

    var canFitNativeInsertionPreview: Bool {
        if !nativeInsertionPreviewBodies.isEmpty { return true }
        let sketches = nativeInsertionPreviewSketchIDs
        return !sketches.isEmpty && viewportSketches.contains { sketches.contains($0.reference.profile) }
    }

    @discardableResult
    func previewNativeInsertion() -> Task<Void, Never>? {
        guard canPreviewNativeInsertion, let draft = nativeInsertion, let source = draft.source else { return nil }
        nativeInsertion?.candidate = nil
        viewportGeneration = UUID()
        return run(previewing: true) { document in
            let candidate = try await document.history.prepareNativeInsertion(source, selection: draft.selection,
                                                                               libraryOrigin: draft.libraryOrigin,
                                                                               componentID: document.effectiveComponentID)
            try Task.checkCancellation()
            guard let current = document.nativeInsertion, current.id == draft.id, current.selection == draft.selection else { return }
            document.nativeInsertion?.candidate = candidate
            document.viewportGeneration = UUID()
        }
    }

    func fitNativeInsertionPreview() {
        var bounds = ViewBounds()
        for body in nativeInsertionPreviewBodies { bounds.include(body.scene.properties) }
        let sketches = nativeInsertionPreviewSketchIDs
        if !sketches.isEmpty {
            for sketch in viewportSketches where sketches.contains(sketch.reference.profile) {
                for point in sketch.extentPoints { bounds.include(point) }
            }
        }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraAnimations()
        camera.fit(minimum: minimum, maximum: maximum)
        viewportGeneration = UUID()
    }

    func applyNativeInsertion() {
        guard canApplyNativeInsertion, let candidate = nativeInsertion?.candidate else { return }
        let savedCamera = previousView?.camera ?? camera
        do {
            try accept(candidate)
            stopCameraAnimations()
            camera = savedCamera
            viewportGeneration = UUID()
        } catch {
            nativeInsertion?.candidate = nil
            report(error)
            viewportGeneration = UUID()
        }
    }

    func cancelNativeInsertion() {
        if nativeInsertion != nil { cancelEditing() }
    }

    @discardableResult
    func openSTEP(_ url: URL, asNewDocument: Bool = false) -> Task<Void, Never> {
        guard !fileFinalizing else { return Task {} }
        if asNewDocument { waitingForInitialContents = true }
        return run(importingSTEP: true) { document in
            do {
                let budget = try ImportedGeometryBudget(payloads: document.part.package.manifest.payloads)
                let imported = try await document.geometry.importSTEP(url, budget: budget)
                try Task.checkCancellation()
                if imported.skipped.isEmpty { try await document.commitImport(imported, name: url.lastPathComponent) }
                else { document.pendingImport = (imported, url.lastPathComponent); document.importIssues = imported.skipped }
            } catch {
                if !(error is CancellationError) { ModelDiagnostics.failure(.stepImport, .read, .file) }
                throw error
            }
        }
    }

    func resolveImport(accept: Bool) {
        let pending = pendingImport; pendingImport = nil; importIssues = []
        if accept, let pending { run(importingSTEP: true) { try await $0.commitImport(pending.0, name: pending.1) } }
    }

    private func commitImport(_ imported: GeometryService.STEPImport, name: String) async throws {
        var package = part.package, budget = try ImportedGeometryBudget(payloads: package.manifest.payloads)
        for item in imported.solids { try budget.include(bytes: item.payload.count) }
        var records: [ImportedPart] = [], outputs: [FeatureOutput] = []
        for (index, item) in imported.solids.enumerated() {
            let id = CADID()
            let record = ImportedPart(bodyId: id, partKey: item.partKey, payload: CADID(),
                                      instancePath: item.instancePath, instanceNames: item.instanceNames,
                                      bodySlot: item.slot, sourceUnit: item.sourceUnit,
                                      millimetersPerSourceUnit: item.scale, rgba: item.rgba)
            records.append(record)
            outputs.append(FeatureOutput(id, .create, Provenance.imported(partKey: record.partKey, instancePath: record.instancePath, slot: record.bodySlot)))
            package.manifest.payloads.append(PayloadRecord(path: record.payloadPath, bytes: item.payload))
            package.geometry[record.payloadPath] = item.payload
            let trimmed = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(128))
            package.manifest.bodies.append(BodyRecord(id: id, name: trimmed.isEmpty ? "Imported Body \(index + 1)" : trimmed))
        }
        var feature = Feature(.importSTEP(name, records), inputs: [], outputs: outputs)
        feature.componentID = effectiveComponentID
        package.manifest.features.append(feature)
        let candidate = try await history.prepare(package, editing: feature.id)
        try Task.checkCancellation()
        try accept(candidate, selection: feature.id)
        waitingForInitialContents = false; fit()
    }

    func exportScope() -> ExportScope {
        let selected = Set(picks.map(\.version.bodyId) + focusedBodies.map(\.id))
        let names = bodyDisplayNames, manifest = part.package.manifest
        let assemblyPaths = assemblyNavigator.breadcrumbsByBody
        let owners = manifest.componentOwnership.bodies
        let namesByComponent = Dictionary(uniqueKeysWithValues: manifest.components.map { ($0.id, $0.name) })
        let isolated = showsBodyIsolation ? (bodyIsolation?.bodyIDs ?? []) : []
        let unavailable = part.parameterBlockedBodyVersions
        var bodies = manifest.bodies.compactMap { record -> ExportScope.Body? in
            guard let version = part.active[record.id], !unavailable.contains(version), let body = part.assembledBody(version) else { return nil }
            let component = owners[record.id] ?? manifest.components.first?.id
            return ExportScope.Body(id: record.id, label: names.label(for: record.id),
                                    assemblyPath: assemblyPaths[record.id] ?? [], visible: record.visible,
                                    item: .init(solid: body.scene.solid, name: record.name, rgba: body.rgba),
                                    properties: body.scene.properties, componentID: component,
                                    componentName: component.flatMap { namesByComponent[$0] })
        }
        if bodies.isEmpty, manifest.features.isEmpty, let entry {
            bodies.append(.init(id: CADID(), label: entry.name, assemblyPath: [], visible: true,
                                item: .init(solid: entry.scene.solid, name: entry.name), properties: entry.scene.properties))
        }
        return ExportScope(bodies: bodies, initialSelection: selected.intersection(bodies.map(\.id)),
                           isolatedBodyIDs: isolated, problems: manifest.features.compactMap {
                               guard let state = part.states[$0.id], state.message != nil else { return nil }
                               return if part.parameterBlockedFeatures.contains($0.id), let message = state.message {
                                   "\($0.name) · \(message)"
                               } else { "\($0.name) · \(state.title)" }
                           } + assemblyMotionJoints.compactMap { joint in
                               part.assembly.diagnostics[joint.id].map { "\(joint.name) · \($0)" }
                           } + assemblyMotionScrewDrives.compactMap { drive in
                               part.assembly.screwDriveDiagnostics[drive.id].map { "\(drive.name) · \($0)" }
                           })
    }

    func chooseExport(_ format: ExchangeFormat) {
        guard canChooseExport else { return }
        let baseName = url?.deletingPathExtension().lastPathComponent ?? entry?.name ?? "Model"
        exportRequest = ExportRequest(format: format, fileName: baseName + "." + format.rawValue.lowercased(),
                                      displayUnit: unit, scope: exportScope(), evaluationID: part.evaluationID,
                                      modelRevision: part.package.manifest.revision, entryID: entry?.id)
    }

    private func exportRevisionMatches(_ request: ExportRequest) -> Bool {
        request.evaluationID == part.evaluationID && request.modelRevision == part.package.manifest.revision
            && request.entryID == entry?.id
    }

    func prepareSTEPExport(_ request: ExportRequest, bodyIDs: [CADID], asZIP: Bool = false) async throws -> STEPPreparation {
        guard request.format == .step, request.id == exportRequest?.id, exportRevisionMatches(request) else {
            throw SketchError.invalid("The model changed. Reopen STEP export to verify its current bodies.")
        }
        let bodies = request.scope.selectedBodies(Set(bodyIDs))
        guard !bodies.isEmpty, bodies.map(\.id) == bodyIDs else {
            throw SketchError.invalid("Choose current bodies for STEP export.")
        }
        let payload: STEPPreparation.Payload
        if asZIP {
            payload = .archive(try await STEPSet(bodies).prepare(using: geometry, documentID: part.package.manifest.documentId,
                                                                 revision: request.modelRevision, problems: request.scope.problems))
        } else {
            payload = .file(try await geometry.verifiedSTEPExchange(bodies.map(\.item)).bytes)
        }
        try Task.checkCancellation()
        guard request.id == exportRequest?.id, exportRevisionMatches(request) else {
            throw SketchError.invalid("The model changed during verification. Reopen STEP export.")
        }
        return STEPPreparation(requestID: request.id, bodyIDs: bodyIDs, payload: payload)
    }

    func inspectExportShells(_ request: ExportRequest, bodyIDs: [CADID]) async throws -> STLShellReview {
        guard request.format == .stl, request.id == exportRequest?.id, exportRevisionMatches(request) else {
            throw SketchError.invalid("The model changed. Reopen STL export to check its current bodies.")
        }
        let bodies = request.scope.selectedBodies(Set(bodyIDs))
        guard bodies.map(\.id) == bodyIDs else { throw SketchError.invalid("Choose current bodies for the STL shell check.") }
        let report = try await PrintingSTLExport.inspectShells(bodies.map(\.printingBody), geometry: geometry)
        try Task.checkCancellation()
        guard request.id == exportRequest?.id, exportRevisionMatches(request) else {
            throw SketchError.invalid("The model changed. Reopen STL export to check its current bodies.")
        }
        return STLShellReview(requestID: request.id, bodyIDs: bodyIDs, report: report)
    }

    enum ImageExportSubject: Hashable {
        case viewport, selectedPart, sketch, studio

        var menuTitle: String {
            switch self {
            case .viewport: "Export Viewport PNG"
            case .selectedPart: "Export Selected Part PNG"
            case .sketch: "Export Sketch PNG"
            case .studio: "Export Studio PNG"
            }
        }
    }

    struct ImageExportRequest: Sendable {
        enum Content: Sendable {
            case solid(ViewportPNG.Snapshot)
            case sketch(SketchPNG.Source)
        }

        let title: String, filename: String
        let content: Content
        fileprivate let sourceID: CADID?
        fileprivate let documentID: CADID, evaluationID: UUID, revision: UInt64, generation: UUID
        fileprivate let section: ViewportSection?, split: Double?
        fileprivate let studio: StudioSettings?
    }

    private struct ExportTicket: Sendable {
        let staleMessage: String
        private let stale = OSAllocatedUnfairLock(initialState: false)

        func invalidate() { stale.withLock { $0 = true } }

        func validate() throws {
            try Task.checkCancellation()
            if stale.withLock({ $0 }) { throw SketchError.invalid(staleMessage) }
        }
    }

    private func imageBody(_ sourceID: CADID?) -> EvaluatedBody? {
        guard let sourceID else { return focusedBody }
        guard let version = part.active[sourceID] else { return nil }
        return part.assembledBody(version)
    }

    func canExportImage(_ subject: ImageExportSubject, sourceID: CADID? = nil) -> Bool {
        if sourceID != nil, editing || (subject != .sketch && subject != .selectedPart) { return false }
        guard !isWorking, !saving, !fileFinalizing, !isExporting, !waitingForInitialContents, exportRequest == nil else { return false }
        if subject == .sketch { return sketchImageSource(sourceID) != nil }
        guard !hasCloseableDraft, !showsSketchCanvas, solidViewport != nil else { return false }
        if subject == .studio, effectiveStudioSettings == nil { return false }
        if subject == .selectedPart { return imageBody(sourceID) != nil }
        return !visibleGeometry.isEmpty || legacyViewportScene != nil
    }

    func imageExportRequest(for subject: ImageExportSubject, sourceID: CADID? = nil) throws -> ImageExportRequest {
        guard canExportImage(subject, sourceID: sourceID) else { throw SketchError.invalid("Choose a settled sketch, solid, or viewport to export.") }
        let content: ImageExportRequest.Content
        let name: String
        switch subject {
        case .sketch:
            guard let source = sketchImageSource(sourceID) else { throw SketchError.invalid("Choose a solved sketch to export.") }
            content = .sketch(source.source)
            name = source.name
        case .viewport, .selectedPart, .studio:
            guard let solidViewport else { throw SketchError.invalid("Open the Solid workspace before exporting.") }
            let body = subject == .selectedPart ? imageBody(sourceID) : nil
            content = .solid(try solidViewport.pngSnapshot(selected: body))
            let modelName = body.map { bodyDisplayNames.label(for: $0.id) } ?? url?.deletingPathExtension().lastPathComponent ?? "MacCad View"
            name = subject == .studio ? modelName + " Studio" : modelName
        }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let stem = String(name.components(separatedBy: forbidden).joined(separator: "-").prefix(96))
        let manifest = part.package.manifest
        return .init(title: subject.menuTitle, filename: stem + ".png", content: content, sourceID: sourceID,
                     documentID: manifest.documentId,
                     evaluationID: part.evaluationID, revision: manifest.revision, generation: viewportGeneration,
                     section: viewportSection, split: blueprintSplit, studio: effectiveStudioSettings)
    }

    private func sketchImageSource(_ sourceID: CADID?) -> (name: String, source: SketchPNG.Source)? {
        if sourceID == nil, let sketch, showsSketchCanvas, canChooseSketchTool, sketchSubEditor == nil,
           !isSolvingSketchDraft, sketchEditFeedback.summary == nil, sketch.status?.accepted == true, !sketch.draft.entities.isEmpty {
            return (sketch.name, .init(session: sketch, unit: unit))
        }
        guard !editing, let id = sourceID ?? selectedFeature,
              let feature = part.package.manifest.features.first(where: { $0.id == id }), case .sketch = feature.parameters,
              let solution = part.sketches[feature.id]?.solution, solution.status.accepted,
              !solution.sketch.entities.isEmpty else { return nil }
        let projected = Set(feature.inputs.compactMap { input -> CADID? in
            if case .projectedEdge(_, _, let id) = input { return id }
            return nil
        })
        return (feature.name, .init(draft: solution.sketch, unit: unit, projectedEntities: projected))
    }

    @discardableResult
    func exportImage(_ request: ImageExportRequest, resolution: ViewportPNG.Resolution, to url: URL,
                     replacingExisting: Bool) -> Task<Void, Never>? {
        guard !isExporting, url.isFileURL, url.pathExtension.lowercased() == "png",
              !fileFinalizing, !isWorking, !saving else { return nil }
        let manifest = part.package.manifest
        guard request.documentID == manifest.documentId, request.evaluationID == part.evaluationID,
              request.revision == manifest.revision, request.generation == viewportGeneration,
              request.section == viewportSection, request.split == blueprintSplit else {
            report(SketchError.invalid("The model or view changed. Export the current image again."))
            return nil
        }
        if case .sketch(let source) = request.content, sketchImageSource(request.sourceID)?.source != source {
            report(SketchError.invalid("The sketch changed. Export the current sketch again."))
            return nil
        }
        if case .solid = request.content, request.studio != effectiveStudioSettings {
            report(SketchError.invalid("The Studio settings changed. Export the current image again."))
            return nil
        }
        let ticket = ExportTicket(staleMessage: "The model or view changed. Export the current image again.")
        let common = [$part.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                      $viewportGeneration.dropFirst().map { _ in () }.eraseToAnyPublisher()]
        let changes: [AnyPublisher<Void, Never>]
        switch request.content {
        case .solid:
            changes = common + [$viewportSection.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                                $blueprintSplit.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                                $showsStudio.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                                $studioSettings.dropFirst().map { _ in () }.eraseToAnyPublisher()]
        case .sketch:
            changes = common + [$editingMode.dropFirst().map { _ in () }.eraseToAnyPublisher()]
        }
        fileExportObservation = Publishers.MergeMany(changes).sink { ticket.invalidate() }
        return startFileExport(to: url, activity: "Rendering PNG…") {
            try ticket.validate()
            switch request.content {
            case .solid(let snapshot):
                try await ViewportPNG.write(snapshot, resolution: resolution, to: url, replacingExisting: replacingExisting,
                                            beforeReplacement: { try ticket.validate() }, validate: { try ticket.validate() })
            case .sketch(let source):
                let image = try await SketchPNG.render(source)
                try ticket.validate()
                try await STEPDestination.write(to: url, replacingExisting: replacingExisting,
                                                beforeReplacement: { try ticket.validate() }) { staged in
                    try image.data.write(to: staged)
                }
            }
        }
    }

    @discardableResult
    func exportSTEP(to url: URL) -> Task<Void, Never>? { exportGeometry(exportScope().visible, format: .step, to: url) }

    @discardableResult
    func exportSelection(_ job: ExchangeSaveJob, to url: URL) -> Task<Void, Never>? {
        guard !isExporting, !editing else { return nil }
        guard exportRevisionMatches(job.request) else {
            report(SketchError.invalid("The model changed. Reopen export to select the current bodies."))
            return nil
        }
        let bodies = job.request.scope.selectedBodies(Set(job.bodyIDs))
        guard !bodies.isEmpty, bodies.map(\.id) == job.bodyIDs, job.hasCurrentShellReview else {
            report(SketchError.invalid("Review the current body selection and any shell warnings before exporting."))
            return nil
        }
        guard job.hasPreparedSTEP else {
            report(SketchError.invalid("Verify the current STEP selection before saving it."))
            return nil
        }
        let geometry = geometry, printing = bodies.map(\.printingBody)
        let activity = job.request.format == .step ? "Saving verified STEP…"
            : job.stlMode == .nativeUnion && printing.count > 1 ? "Union and STL verification…" : "Verifying STL meshes…"
        return startExchangeExport(evaluationID: job.request.evaluationID, revision: job.request.modelRevision,
                                   to: url, replacingExisting: true, activity: activity) { stage in
            switch job.request.format {
            case .step:
                guard let payload = job.stepPreparation?.payload else {
                    throw SketchError.invalid("The verified STEP bytes are unavailable.")
                }
                try payload.write(to: stage)
            case .stl:
                try await PrintingSTLExport.write(printing, mode: job.stlMode, to: stage,
                                                  geometry: geometry, quality: job.stlQuality)
            }
        }
    }

    /// The caller has reviewed shell warnings for these bodies at the supplied revision.
    func writePrintingSTL(_ bodies: [ExportScope.Body], evaluationID: UUID, revision: UInt64,
                          mode: PrintingSTLExport.Mode, quality: STLQuality, to url: URL,
                          replacingExisting: Bool) async throws -> PrintingSTLExport.Receipt {
        try Task.checkCancellation()
        guard canShowSaveOrExport, !fileFinalizing else {
            throw SketchError.invalid("Finish the current operation before exporting STL.")
        }
        guard part.evaluationID == evaluationID, part.package.manifest.revision == revision,
              bodies.allSatisfy({ body in
                  if let version = part.active[body.id] {
                      return part.assembledBody(version)?.scene.solid === body.item.solid
                  }
                  return part.package.manifest.features.isEmpty && entry?.scene.solid === body.item.solid
              }) else {
            throw SketchError.invalid("The model changed. Select the current bodies and retry STL export.")
        }
        let geometry = geometry, printing = bodies.map(\.printingBody)
        let staged = OSAllocatedUnfairLock<PrintingSTLExport.Receipt?>(initialState: nil)
        var failure: Error?
        guard let operation = startExchangeExport(evaluationID: evaluationID, revision: revision, to: url,
                                                  replacingExisting: replacingExisting, activity: "Verifying STL meshes…",
                                                  onFailure: { failure = $0 }, using: { stage in
            let receipt = try await PrintingSTLExport.write(printing, mode: mode, to: stage, geometry: geometry, quality: quality)
            staged.withLock { $0 = receipt }
        }) else { throw SketchError.invalid("Finish the current export before starting another.") }
        await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
        // The writer finishes before the destination coordinator installs the staged file.
        if let failure { throw failure }
        guard let receipt = staged.withLock({ $0 }) else { throw SketchError.invalid("Missing STL verification receipt.") }
        return receipt
    }

    private func startExchangeExport(evaluationID: UUID, revision: UInt64, to url: URL,
                                     replacingExisting: Bool, activity: String, onFailure: ((Error) -> Void)? = nil,
                                     using writer: @escaping @Sendable (URL) async throws -> Void) -> Task<Void, Never>? {
        guard !isExporting else { return nil }
        let ticket = ExportTicket(staleMessage: "The model changed during export. Reopen export to use its current bodies.")
        let partChanges = $part.dropFirst()
            .filter { $0.evaluationID != evaluationID || $0.package.manifest.revision != revision }
            .map { _ in () }.eraseToAnyPublisher()
        let entryChanges = $entry.map { $0?.id }.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        fileExportObservation = partChanges.merge(with: entryChanges).sink { ticket.invalidate() }
        return startFileExport(to: url, activity: activity, onFailure: onFailure) {
            try await STEPDestination.write(to: url, replacingExisting: replacingExisting,
                                            beforeReplacement: { try ticket.validate() }) { stage in
                try ticket.validate()
                try await writer(stage)
            }
        }
    }

    @discardableResult
    func exportGeometry(_ bodies: [GeometryService.ExchangeBody], format: ExchangeFormat, to url: URL,
                        stlQuality: STLQuality = .standard,
                        afterReplacement: (@Sendable () async -> Void)? = nil) -> Task<Void, Never>? {
        guard !bodies.isEmpty else { return nil }
        let geometry = geometry
        return writeExchange(to: url, afterReplacement: afterReplacement) { stagedFile in
            switch format {
            case .step: try await geometry.writeVerifiedSTEPExchange(bodies, to: stagedFile)
            case .stl: try await geometry.writeSTL(bodies, to: stagedFile, quality: stlQuality)
            }
        }
    }

    private func writeExchange(to url: URL, afterReplacement: (@Sendable () async -> Void)? = nil,
                               using writer: @escaping @Sendable (URL) async throws -> Void) -> Task<Void, Never>? {
        startFileExport(to: url) { try await STEPDestination.write(to: url, afterReplacement: afterReplacement, using: writer) }
    }

    private func startFileExport(to url: URL, activity: String? = nil, onFailure: ((Error) -> Void)? = nil,
                                 using writer: @escaping @Sendable () async throws -> Void) -> Task<Void, Never>? {
        guard !isExporting else { return nil }
        exportProgress = .writing; exportActivity = activity; error = nil; exportedName = nil
        let operation = Task { [weak self] in
            defer {
                self?.export = nil; self?.configurationArchiveRequest = nil
                self?.fileExportObservation = nil
                self?.exportProgress = nil; self?.exportActivity = nil
            }
            do {
                try await writer()
                self?.exportedName = url.path
            } catch is CancellationError {
                self?.exportedName = nil
                onFailure?(CancellationError())
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
                onFailure?(Task.isCancelled ? CancellationError() : error)
            }
        }
        export = operation; return operation
    }

    func cancelExport() {
        if let movieTicket { movieTicket.stop(.canceled); movieTask?.cancel(); return }
        guard exportProgress == .writing else { return }
        configurationArchiveRequest?.cancel()
        exportProgress = .canceling; export?.cancel()
    }

    func stopCameraTurn() { cameraTurn?.cancel(); cameraTurn = nil }
    func orient(_ orientation: Camera.Orientation, animated: Bool = true) { orient(to: orientation.angles, animated: animated) }
    func lookAtSection(_ plane: ViewportSection, animated: Bool = true) { lookAt(normal: plane.cutSide, animated: animated) }

    var canSwitchStudio: Bool {
        canPresentStudio && !visibleGeometry.isEmpty
    }

    private var canPresentStudio: Bool { !hasCloseableDraft && !showsSketchCanvas && !isWorking && !saving && !fileFinalizing }

    var effectiveStudioSettings: StudioSettings? { showsStudio && canPresentStudio ? studioSettings : nil }

    func toggleStudio() {
        guard showsStudio || canSwitchStudio else { return }
        if !showsStudio {
            if isShowingExplodedView { studioSettings.explodedPercent = explodedFraction * 100 }
            finishMeasurement()
            clearEdgeInspection()
        }
        showsStudio.toggle()
    }

    func toggleStudioInspection(_ mode: StudioSettings.SurfaceInspection) {
        guard canSwitchStudio else { return }
        let active = effectiveStudioSettings?.inspection == mode
        if !showsStudio { toggleStudio() }
        studioSettings.inspection = active ? .off : mode
    }

    func composeStudio(_ orientation: Camera.Orientation) {
        guard effectiveStudioSettings != nil else { return }
        orient(orientation, animated: false)
        fit()
    }

    var showsStudioExplosion: Bool {
        (effectiveStudioSettings?.explodedPercent ?? 0) > 0 && part.package.manifest.explodedView != nil
    }

    func studioOffsets(_ settings: StudioSettings?) -> [CADID: SIMD3<Double>] {
        guard let settings else { return explodedPreviewOffsets }
        guard settings.explodedPercent > 0, let layout = part.package.manifest.explodedView else { return [:] }
        return layout.offsets.mapValues { $0 * (settings.explodedPercent / 100) }
    }

    func studioFrame(orientation: Camera.Orientation? = nil, angles: SIMD2<Float>? = nil,
                     projection: Camera.Projection? = nil,
                     fill: Double = 0.88, settings: StudioSettings? = nil) -> Camera? {
        let settings = settings ?? studioSettings
        var pose = camera.studioLens(settings)
        pose.projection = projection ?? camera.projection
        if let target = angles ?? orientation?.angles { pose.angles = target }
        let offsets = studioOffsets(settings)
        return pose.framedForHD(visibleGeometry, offsets: offsets,
                                section: isShowingExplodedView || !offsets.isEmpty ? nil : viewportSection, fill: fill)?.studioLens(nil)
    }

    func applyStudioFrame(_ pose: Camera) {
        guard effectiveStudioSettings != nil else { return }
        stopCameraAnimations()
        studioSettings.framesForHD = true
        camera = pose
    }

    private func resetStudio() {
        focusMode = false
        recentCommands.removeAll()
        showsStudio = false
        studioSettings = StudioSettings.Preset.showcase.settings
    }

    var canManageSavedCameraViews: Bool { !editing && !showsSketchCanvas && !saving && !fileFinalizing }

    func showSavedCameraViews() {
        if canManageSavedCameraViews { showsSavedCameraViews = true }
    }

    func saveCameraView(named name: String) throws {
        guard canManageSavedCameraViews else { throw SketchError.invalid("Finish the current command before saving a view.") }
        stopCameraAnimations()
        _ = try history.addSavedCameraView(name: name, pose: camera.savedPose(studio: effectiveStudioSettings))
        refresh(retainingVisiblePicks: true)
    }

    func recallPlaybackCamera(_ id: CADID) {
        guard playbackDrive != nil || jointPlayback != nil, let view = part.package.manifest.savedCameraViews.first(where: { $0.id == id }) else { return }
        stopCameraAnimations()
        fittedAssemblyCamera = nil
        camera = Camera(savedPose: view.pose)
    }

    func recallCameraView(_ id: CADID) {
        guard canManageSavedCameraViews, let view = part.package.manifest.savedCameraViews.first(where: { $0.id == id }) else { return }
        stopCameraAnimations()
        fittedAssemblyCamera = nil
        if let saved = view.pose.studio, canSwitchStudio {
            if !showsStudio { toggleStudio() }
            studioSettings = StudioSettings(saved: saved)
            if !StudioSettings.rayTracingSupported { studioSettings.rayTracing = false }
        }
        camera = Camera(savedPose: view.pose)
        showsSavedCameraViews = false
    }

    func renameCameraView(_ id: CADID, name: String) throws {
        guard canManageSavedCameraViews else { throw SketchError.invalid("Finish the current command before renaming a view.") }
        if try history.renameSavedCameraView(id, name: name) { refresh(retainingVisiblePicks: true) }
    }

    func updateCameraView(_ id: CADID) throws {
        guard canManageSavedCameraViews else { throw SketchError.invalid("Finish the current command before updating a view.") }
        stopCameraAnimations()
        if try history.updateSavedCameraView(id, pose: camera.savedPose(studio: effectiveStudioSettings)) { refresh(retainingVisiblePicks: true) }
    }

    func removeCameraView(_ id: CADID) throws {
        guard canManageSavedCameraViews else { throw SketchError.invalid("Finish the current command before removing a view.") }
        if try history.removeSavedCameraView(id) { refresh(retainingVisiblePicks: true) }
    }

    func lookAtPatternPlane(animated: Bool = true) {
        guard let command, command.kind == .bodyPattern, confirmation == nil, let frame = command.bodyPatternFrame else { return }
        if case .face(let version, let key)? = command.patternFace, let mesh = authoringPart.versions[version]?.scene.mesh,
           let face = mesh.faceOrdinal(for: mesh.preferredFaceReference(key)) {
            var bounds = ViewBounds()
            bounds.include(face: face, of: mesh, in: nil)
            if let minimum = bounds.minimum, let maximum = bounds.maximum {
                if let (size, region) = shadedViewportFitRegion {
                    // Frame with the final face-on basis so the centroid stays
                    // clear of the Blueprint divider after the camera turns.
                    let destination = Camera.angles(facing: frame.normal)
                    var fitted = camera
                    fitted.angles = destination
                    fitted.fit(minimum: minimum, maximum: maximum, viewport: size, region: region)
                    if animated { fitted.angles = camera.angles }
                    camera = fitted
                    orient(to: destination, animated: animated)
                } else {
                    lookAt(normal: frame.normal, fitting: (minimum, maximum), animated: animated)
                }
                return
            }
        }
        lookAt(normal: frame.normal, animated: animated)
    }

    private func lookAt(normal: SIMD3<Double>, fitting bounds: (SIMD3<Double>, SIMD3<Double>)? = nil, animated: Bool) {
        if let bounds { camera.fit(minimum: bounds.0, maximum: bounds.1) }
        orient(to: Camera.angles(facing: normal), animated: animated)
    }

    private func setCameraTask(_ slot: CameraAnimation, to task: Task<Void, Never>?) {
        switch slot { case .turn: cameraTurn = task; case .projection: projectionTransition = task }
    }

    private func animateCamera(_ slot: CameraAnimation, duration: Duration,
                               step: @escaping @MainActor (SceneDocument, Float) -> Void) {
        let clock = ContinuousClock(), began = clock.now
        setCameraTask(slot, to: Task { [weak self] in
            while let self, !Task.isCancelled {
                let progress = Float(began.duration(to: clock.now) / duration)
                step(self, progress)
                if progress >= 1 { self.setCameraTask(slot, to: nil); return }
                do { try await clock.sleep(for: .milliseconds(8)) } catch { return }
            }
        })
    }

    func orient(to destination: SIMD2<Float>, animated: Bool) {
        stopCameraTurn()
        guard !showsSketchCanvas else { return }
        let start = camera.angles
        guard start != destination else { return }
        guard animated else { camera.angles = destination; return }
        animateCamera(.turn, duration: .milliseconds(200)) {
            $0.camera.angles = Camera.turn(from: start, to: destination, progress: $1)
        }
    }

    func setProjection(_ projection: Camera.Projection, animated: Bool = true) {
        guard !showsSketchCanvas, !animated || camera.projection != projection else { return }
        cancelProjectionTransition()
        let start = camera.perspectiveAmount
        guard animated, start != projection.perspectiveAmount else { camera.projection = projection; return }
        camera.interpolateProjection(to: projection, from: start, progress: 0)
        animateCamera(.projection, duration: .milliseconds(220)) {
            $0.camera.interpolateProjection(to: projection, from: start, progress: $1)
        }
    }

    private func cancelProjectionTransition() { projectionTransition?.cancel(); projectionTransition = nil }

    private func stopCameraAnimations() {
        stopCameraTurn(); cancelProjectionTransition()
        let projection = camera.projection
        if camera.perspectiveAmount != projection.perspectiveAmount { camera.projection = projection }
    }

    private func saveViewForEditing() {
        stopCameraAnimations()
        if previousView == nil {
            previousView = EditingView(camera: camera, picks: picks, selectedFeature: selectedFeature, selectedBody: selectedBody)
        }
    }

    private struct ViewBounds {
        var minimum: SIMD3<Double>?, maximum: SIMD3<Double>?
        mutating func include(_ point: SIMD3<Double>) {
            minimum = minimum.map { simd_min($0, point) } ?? point
            maximum = maximum.map { simd_max($0, point) } ?? point
        }
        mutating func include(_ properties: SolidProperties) { include(properties.minimum); include(properties.maximum) }
        mutating func include(_ body: EvaluatedBody, in section: ViewportSection?, caps: [ViewportSectionGeometry.Slice]) {
            let properties = body.scene.properties
            guard let section else { include(properties); return }
            let extent = section.extent(of: properties)
            let lower = section.retains(extent.lowerBound), upper = section.retains(extent.upperBound)
            if lower && upper { include(properties) }
            else if lower || upper { section.includeVisibleExtrema(of: body.scene.mesh) { include($0) } }
            for slice in caps {
                let mesh = slice.mesh
                for vertex in mesh.vertices { include(mesh.worldPoint(vertex.position)) }
                for point in mesh.edgePoints { include(mesh.worldPoint(point)) }
            }
        }
        mutating func include<Points: Collection>(_ points: Points, of mesh: DisplayMesh,
                                                  in section: ViewportSection?, closed: Bool = false) where Points.Element == SIMD3<Double> {
            if let section { section.includeVisibleExtrema(of: points, relativeTo: mesh.origin, closed: closed) { include($0) } }
            else { for point in points { include(mesh.worldPoint(point)) } }
        }
        mutating func include(_ route: SpatialRoute, in section: ViewportSection?) {
            if let section { section.includeVisibleExtrema(of: route.samples, relativeTo: .zero) { include($0) } }
            else { for point in route.samples { include(point) } }
        }
        mutating func include(face: UInt32, of mesh: DisplayMesh, in section: ViewportSection?) {
            for (triangle, key) in mesh.faceKeys.enumerated() where key == face {
                let first = triangle * 3
                include(mesh.indices[first..<(first + 3)].lazy.map { mesh.vertices[Int($0)].position },
                        of: mesh, in: section, closed: true)
            }
        }
    }

    // Only follow changes in canvas size while the user still has the automatic
    // framing. Orbit, pan, zoom and saved poses always take precedence.
    private var fittedAssemblyCamera: Camera?

    func resizeModelCanvas(_ size: CGSize) {
        guard fittedAssemblyCamera == camera, !editing || editingGear != nil,
              effectiveStudioSettings == nil, blueprintSplit == nil, viewportSection == nil,
              size.width > 0, size.height > 0 else { return }
        frameAssembly(visibleGeometry, in: size)
    }

    private func frameAssembly(_ bodies: [EvaluatedBody], in size: CGSize) {
        if let framed = camera.framedForExplosion(bodies, offsets: [:], viewport: size) {
            camera = framed
            fittedAssemblyCamera = framed
        }
    }

    func fit() {
        stopCameraTurn()
        fittedAssemblyCamera = nil
        if showsSketchCanvas { sketchFitRequest = .all(UUID()); return }
        var bounds = ViewBounds()
        if allowsComponentPlacementHandles, let draft = componentPlacementDraft,
           let shown = componentPlacementGesture?.proposed ?? componentPlacementInput {
            let pose = shown.rigidPose.composed(with: draft.placement.rigidPose.inverse)
            bounds.include(shown.translation)
            for body in visibleGeometry {
                let properties = body.scene.properties
                if !draft.bodyIDs.contains(body.id) || pose.isIdentity {
                    bounds.include(properties)
                    continue
                }
                for x in [properties.minimum.x, properties.maximum.x] {
                    for y in [properties.minimum.y, properties.maximum.y] {
                        for z in [properties.minimum.z, properties.maximum.z] {
                            bounds.include(pose.point(SIMD3(x, y, z)))
                        }
                    }
                }
            }
            camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
            return
        }
        if showsStudioExplosion, let studio = effectiveStudioSettings {
            if let framed = camera.studioLens(studio).framedForExplosion(visibleGeometry, offsets: studioOffsets(studio),
                                                                        viewport: solidViewport?.bounds.size) {
                camera = framed.studioLens(nil)
            }
            return
        }
        if isShowingExplodedView {
            let layout = explodedEditorID == nil ? part.package.manifest.explodedView : explodedDraftLayout
            if let framed = camera.framedForExplosion(visibleGeometry, offsets: layout?.offsets ?? [:],
                                                       viewport: solidViewport?.bounds.size) {
                camera = framed
            }
            return
        }
        let bodies = visibleGeometry, section = bodies.isEmpty ? nil : solidViewport?.fittingSection, caps = fittingCaps
        let routes = viewportSpatialRoutes
        if let size = solidViewport?.bounds.size, bodies.count > 1, section == nil, routes.isEmpty,
           viewportSection == nil, blueprintSplit == nil, effectiveStudioSettings == nil,
           (openingNativeFile || !editing || editingGear != nil), viewportSketches.isEmpty {
            frameAssembly(bodies, in: size)
            return
        }
        for body in bodies { bounds.include(body, in: section, caps: caps[body.version] ?? []) }
        if let scene = legacyViewportScene { bounds.include(scene.properties) }
        for route in routes { bounds.include(route, in: section) }
        for sketch in viewportSketches + viewportExtrusionStartGuide + viewportExtrusionEndGuides + viewportRevolveEndGuides {
            for point in sketch.extentPoints(in: section) { bounds.include(point) }
        }
        for datum in sketchSupportDatums { for point in datum.corners { bounds.include(SIMD3<Double>(point)) } }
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
        stopCameraTurn(); camera.fit(minimum: dimensions.minimum, maximum: dimensions.maximum, viewport: viewport, region: region)
    }

    var sectionAlignmentPick: Pick? {
        guard !editing, picks.count == 1, let pick = picks.first, pick.kind == .face,
              let mesh = visibleGeometry.first(where: { $0.version == pick.version })?.scene.mesh else { return nil }
        let planar = !pick.key.isEmpty ? mesh.hasPersistentPlanarFace(for: pick.key)
            : pick.meshOrdinal.map(mesh.planarFaceKeys.contains) == true
        return planar ? pick : nil
    }

    func sectionAligned(to pick: Pick) async throws -> ViewportSection? {
        guard sectionAlignmentPick == pick, let body = part.assembledBody(pick.version) else { return nil }
        let plane = try await geometry.plane(ofFace: pick.key, on: body.scene.solid, meshOrdinal: pick.meshOrdinal)
        try Task.checkCancellation()
        guard sectionAlignmentPick == pick else { return nil }
        return .aligned(to: plane, on: body.scene.properties)
    }

    private func bodiesForFitSelection(picks: [Pick]) -> [EvaluatedBody] {
        if measurementMode == .clearance {
            return visibleGeometry.filter { $0.id == clearanceBodies.first || $0.id == clearanceBodies.second }
        }
        if picks.isEmpty, confirmation == nil, preview != nil {
            let copies = previewViewportBodies
            if let command, command.kind.createsCopies, !previewJoinsCopySource,
               let source = visibleGeometry.first(where: { $0.version == command.target }) { return [source] + copies }
            return copies
        }
        let bodies = visibleGeometry
        if !picks.isEmpty { let selected = Set(picks.map(\.version)); return bodies.filter { selected.contains($0.version) } }
        if confirmation != nil { return [] }
        if let faceRepair { return bodies.filter { $0.version == faceRepair.body?.version } }
        if command != nil {
            let targets = modelTargetVersions, tools = modelOperandVersions
            return bodies.filter { targets.contains($0.version) || tools.contains($0.version) }
        }
        let selected = Set(focusedBodies.map(\.id))
        return bodies.filter { selected.contains($0.id) }
    }

    private func sketchesForFitSelection(picks: [Pick]) -> [ViewportSketch] {
        guard picks.isEmpty else { return [] }
        if let diagnosed = selectedInvalidProfile {
            return viewportSketches.filter {
                $0.reference.profile == diagnosed.sketch && diagnosed.failure.affectedSketchEntities.contains($0.reference.entity.description)
            }
        }
        let contours = viewportSelectedProfileContours
        if !contours.isEmpty { return viewportSketches.filter { contours.contains($0.reference) } }
        guard let profile = viewportHighlightedProfile else { return [] }
        return viewportSketches.filter { $0.reference.profile == profile }
    }

    private var fittingCaps: [BodyVersion: [ViewportSectionGeometry.Slice]] {
        Dictionary(grouping: solidViewport?.fittingSectionSurfaces ?? [], by: \.body)
    }

    private func selectedRouteBounds(in section: ViewportSection?, picks: [Pick]) -> ViewBounds? {
        guard picks.isEmpty, let selectedFeature, case .spatial(.path)? = selectedRecord?.parameters,
              let route = viewportSpatialRoutes.first(where: { $0.reference.profile == selectedFeature }) else { return nil }
        var bounds = ViewBounds()
        bounds.include(route, in: section)
        return bounds
    }

    var canFitSelection: Bool {
        guard !isShowingExplodedView else { return false }
        if showsSketchCanvas { return sketchSelectionBounds != nil }
        guard !isChoosingSketchPlane else { return false }
        let picks = viewportSubshapePicks
        if let route = selectedRouteBounds(in: solidViewport?.fittingSection, picks: picks) { return route.minimum != nil }
        if let section = solidViewport?.fittingSection { return hasSelectionBounds(in: section, picks: picks) }
        return !bodiesForFitSelection(picks: picks).isEmpty || !sketchesForFitSelection(picks: picks).isEmpty
    }

    private var sketchSelectionBounds: Paper.Bounds? {
        guard let sketch, !sketchTools.selection.isEmpty else { return nil }
        return Paper.Bounds(draft: sketch.draft, selection: sketchTools.selection)
    }

    private func hasSelectionBounds(in section: ViewportSection, picks: [Pick]) -> Bool {
        let selected = Dictionary(grouping: picks, by: \.version), caps = fittingCaps
        for body in bodiesForFitSelection(picks: picks) {
            let bodyPicks = selected[body.version] ?? [], mesh = body.scene.mesh
            if bodyPicks.isEmpty || bodyPicks.contains(where: { $0.kind == .body }) {
                if (caps[body.version] ?? []).contains(where: { !$0.mesh.vertices.isEmpty || !$0.mesh.edgePoints.isEmpty }) { return true }
                let extent = section.extent(of: body.scene.properties)
                let lower = section.retains(extent.lowerBound), upper = section.retains(extent.upperBound)
                if lower && upper { return true }
                if lower || upper,
                   mesh.vertices.contains(where: { section.retains($0.position, relativeTo: mesh.origin) })
                    || mesh.edgePoints.contains(where: { section.retains($0, relativeTo: mesh.origin) }) { return true }
                continue
            }
            for pick in bodyPicks {
                switch pick.kind {
                case .face:
                    guard let face = mesh.faceOrdinal(for: pick.key, hint: pick.meshOrdinal) else { continue }
                    for (triangle, key) in mesh.faceKeys.enumerated() where key == face {
                        let first = triangle * 3
                        if mesh.indices[first..<(first + 3)].contains(where: {
                            section.retains(mesh.vertices[Int($0)].position, relativeTo: mesh.origin)
                        }) { return true }
                    }
                case .edge:
                    guard let key = mesh.edgeOrdinal(for: pick.key, hint: pick.meshOrdinal),
                          let edge = mesh.edges.first(where: { $0.key == key }) else { continue }
                    if mesh.edgePoints[edge.points].contains(where: { section.retains($0, relativeTo: mesh.origin) }) { return true }
                case .vertex:
                    guard let key = mesh.vertexOrdinal(for: pick.key, hint: pick.meshOrdinal), key > 0,
                          mesh.corners.indices.contains(Int(key) - 1) else { continue }
                    if section.retains(mesh.corners[Int(key) - 1], relativeTo: mesh.origin) { return true }
                case .body: break
                }
            }
        }
        return sketchesForFitSelection(picks: picks).contains { !$0.extentPoints(in: section).isEmpty }
    }

    private func selectionBounds(in section: ViewportSection?, picks: [Pick]) -> ViewBounds {
        let selected = Dictionary(grouping: picks, by: \.version), caps = fittingCaps
        var bounds = ViewBounds()
        for body in bodiesForFitSelection(picks: picks) {
            let bodyPicks = selected[body.version] ?? []
            if bodyPicks.isEmpty || bodyPicks.contains(where: { $0.kind == .body }) {
                bounds.include(body, in: section, caps: caps[body.version] ?? []); continue
            }
            let mesh = body.scene.mesh
            for pick in bodyPicks {
                switch pick.kind {
                case .face:
                    guard let face = mesh.faceOrdinal(for: pick.key, hint: pick.meshOrdinal) else { continue }
                    bounds.include(face: face, of: mesh, in: section)
                case .edge:
                    guard let key = mesh.edgeOrdinal(for: pick.key, hint: pick.meshOrdinal),
                          let edge = mesh.edges.first(where: { $0.key == key }) else { continue }
                    bounds.include(mesh.edgePoints[edge.points], of: mesh, in: section)
                case .vertex:
                    guard let key = mesh.vertexOrdinal(for: pick.key, hint: pick.meshOrdinal), key > 0,
                          mesh.corners.indices.contains(Int(key) - 1) else { continue }
                    let point = mesh.corners[Int(key) - 1]
                    if section?.retains(point, relativeTo: mesh.origin) != false { bounds.include(mesh.worldPoint(point)) }
                case .body: break
                }
            }
        }
        for sketch in sketchesForFitSelection(picks: picks) {
            for point in sketch.extentPoints(in: section) { bounds.include(point) }
        }
        return bounds
    }

    func fitSelection() {
        guard !isShowingExplodedView else { return }
        if showsSketchCanvas { if let bounds = sketchSelectionBounds { sketchFitRequest = .selection(bounds, UUID()) }; return }
        guard !isChoosingSketchPlane else { return }
        fitSelection(viewportSubshapePicks)
    }

    private func fitSelection(_ picks: [Pick]) {
        let section = solidViewport?.fittingSection
        let bounds = selectedRouteBounds(in: section, picks: picks) ?? selectionBounds(in: section, picks: picks)
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        stopCameraTurn(); camera.fit(minimum: minimum, maximum: maximum)
    }

    private func reframeCommandIfOffscreen() {
        guard command != nil, confirmation == nil, featureInsertion == nil else { return }
        let bounds = selectionBounds(in: solidViewport?.fittingSection, picks: [])
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        let size = solidViewport?.bounds.size ?? .zero
        let aspect = size.width > 0 && size.height > 0 ? Float(size.width / size.height) : 1
        func mayShow(_ camera: Camera) -> Bool {
            camera.mayShow(minimum: minimum, maximum: maximum, aspect: aspect)
                || (blueprintSplit != nil && camera.mayShow(minimum: minimum, maximum: maximum, aspect: aspect, projection: .orthographic))
        }
        guard !mayShow(camera) else { return }
        stopCameraAnimations()
        commandFraming?.reframed = true
        if let origin = commandFraming?.original, origin.angles == camera.angles,
           origin.projection == camera.projection, mayShow(origin) {
            camera = origin
        } else { camera.fit(minimum: minimum, maximum: maximum) }
    }

    func cancelLoad(keepingPreview: Bool = false) {
        guard !fileFinalizing else { return }
        retireAutomaticSketchPreview()
        retireIntersectingProfileTargetCapture()
        cancelHolePointPlacement()
        revision += 1; load?.cancel(); load = nil
        openingNativeFile = false; importingSTEP = false; pendingPreview = nil; isPreparingBodyGroupMove = false
        isPreparingComponentPlacement = false
        if isPreviewing {
            transientPreview = nil
            if !keepingPreview { settledPreview = nil }
            viewportGeneration = UUID()
        }
        isPreviewing = false; isWorking = false
    }

    var designStudy: DesignStudy?
    var studioBatchJob: StudioBatchJob?

    func cancelOperations() {
        closeLinkage()
        closeCompound()
        designStudy?.cancel()
        studioBatchJob?.task?.cancel()
        closeMotor()
        movieTicket?.stop(.closed)
        movieTask?.cancel()
        stopExplosion()
        timelineBuildStory.reset()
        saveOrExportRequest = nil; pendingSaveOrExport = false
        cancelEditing(); finishMeasurement(); stopCameraTurn(); cancelProjectionTransition()
        cancelExport(); recoveryTask?.cancel()
    }

    private func replaceScene(name: String, loadScene: @escaping () async throws -> SolidScene) -> Task<Void, Never> {
        cancelLoad()
        let request = revision
        error = nil; exportedName = nil; isWorking = true
        let operation = Task { [weak self] in
            defer { if self?.revision == request { self?.isWorking = false } }
            do {
                let scene = try await loadScene()
                guard let self, !Task.isCancelled, self.revision == request else { return }
                self.entry = Entry(name: name, scene: scene); self.viewportGeneration = UUID(); self.fit()
            } catch is CancellationError {}
            catch { if self?.revision == request { self?.error = error.localizedDescription } }
        }
        load = operation; return operation
    }

    @discardableResult
    func openPart(_ url: URL, replacing: Bool = false) -> Task<Void, Never> {
        if configurationArchiveRequest != nil { cancelExport() }
        if manufacturingChecksEditorID != nil { cancelManufacturingChecks() }
        return run(openingNativeFile: true) { document in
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
                document.finishMeasurement(); document.closeEditor(); document.bodyIsolation = nil; document.resetStudio()
                document.temporarilyHiddenBodyIDs.removeAll()
                document.resetComponentView()
                document.discardWorkflowRecording()
                document.replacementToken = UUID(); document.fileGeneration = loaded.generation
                document.savedRevision = document.history.current.package.manifest.revision
                document.url = url; document.saveConflict = false; document.refresh()
                document.selectedFeature = nil; document.selectedBody = nil; document.fit()
            } catch {
                if !(error is CancellationError) { ModelDiagnostics.failure(.open, .read, .file) }
                throw error
            }
        }
    }

    @discardableResult
    func openCopy(_ source: PartPackage, claim: RecoveryStore.Claim? = nil) -> Task<Void, Never> {
        openCopy(claim: claim) { source }
    }

    @discardableResult
    func openTemplate(_ template: PartTemplate) -> Task<Void, Never> {
        openCopy(requiringValidFeatures: true) { [geometry] in try await template.makePackage(using: geometry) }
    }

    func openLearningExample(_ example: LearningExample) -> Task<Void, Never> {
        // Untitled and clean until the first edit. Save always asks for a destination.
        openCopy(clean: true) { try await NativePackage.load(LearningGallery.shared.modelURL(example)).package }
    }

    private func openCopy(claim: RecoveryStore.Claim? = nil, requiringValidFeatures: Bool = false, clean: Bool = false,
                          source: @escaping () async throws -> PartPackage) -> Task<Void, Never> {
        if configurationArchiveRequest != nil { cancelExport() }
        if manufacturingChecksEditorID != nil { cancelManufacturingChecks() }
        return run(openingNativeFile: true) { document in
            var package = try await source(); package.manifest.reidentify(CADID()); package.manifest.revision = 1
            let evaluated = try await document.history.prepareOpen(package)
            try Task.checkCancellation()
            if requiringValidFeatures, let failed = package.manifest.features.first(where: { evaluated.states[$0.id] != .valid }) {
                let reason = evaluated.states[failed.id]?.message ?? "The feature did not rebuild."
                throw SketchError.invalid("Could not create the template. \(failed.name) — \(reason)")
            }
            if document.productConfigurationEditorID != nil || document.sketchSubEditor != nil { document.closeEditor() }
            document.recoveryClaim = claim; document.history.open(evaluated)
            if clean { document.savedRevision = package.manifest.revision }
            document.discardWorkflowRecording()
            document.resetComponentView()
            document.bodyIsolation = nil; document.resetStudio(); document.refresh(); document.fit()
        }
    }

    @discardableResult
    func savePart(to url: URL, asCopy: Bool = false, replacingExisting: Bool = true) -> Task<Bool, Never> {
        guard canSave else { return Task { false } }
        saveConflict = false; saveLocationFailure = nil
        let original = self.url, originalGeneration = fileGeneration
        let sameLocation = original == url || original.map {
            $0.standardizedFileURL.resolvingSymlinksInPath().path == url.standardizedFileURL.resolvingSymlinksInPath().path
        } == true
        let copyLocationError = SketchError.invalid("Choose a different location for the copy.")
        if asCopy && sameLocation { error = copyLocationError.localizedDescription; return Task { false } }
        cancelAutomaticSketchPreview()
        var captured = part.package
        let copiedID = asCopy ? CADID() : nil
        if let copiedID { captured.manifest.reidentify(copiedID) }
        let expected = sameLocation ? originalGeneration : nil, replacement = replacementToken, request = UUID()
        saveRequest = request; saveDestination = NativeDocumentLocation(url)
        saving = true; error = nil
        return Task { [weak self] in
            defer { if let self, self.saveRequest == request { self.saving = false; self.saveRequest = nil; self.saveDestination = nil } }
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
                        if self.productConfigurationEditorID != nil { self.clearProductConfigurationComparison() }
                        if self.manufacturingChecksEditorID != nil { self.clearManufacturingChecks() }
                        let candidate = self.history.reidentify(copiedID, preserving: self.nativeInsertion?.candidate ?? self.confirmation)
                        if self.nativeInsertion != nil { self.nativeInsertion?.candidate = candidate }
                        else { self.confirmation = candidate }
                        self.parameterPreviewManifest?.reidentify(copiedID)
                        self.settledPreview = nil
                    }
                    self.savedRevision = captured.manifest.revision; self.fileGeneration = written; self.url = url
                    if asCopy {
                        self.discardWorkflowRecording()
                        self.refresh()
                        if restorePreview, let command = self.command, !self.isWorking { self.requestPreview(command) }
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
            } catch is CancellationError { return false }
            catch {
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
            if (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteNoPermissionError)
                || (failure.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM), Int(EROFS)].contains(failure.code)) {
                return "MacCad can’t write to this folder."
            }
            if (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError)
                || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC)) {
                return "There isn’t enough space to save this document here."
            }
            cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    func beginCloseFinalization() -> Bool {
        guard !editing, !saving else { return false }
        fileFinalizing = true; return true
    }

    func prepareRecoveryForQuit() async throws -> [RecoveryStore.QuitDiscard] {
        let current = try await recovery.prepareQuitDiscard(epoch: fenceRecovery())
        return [current, recoveryClaim?.quitDiscard].compactMap { $0 }
    }

    func abortCloseFinalization() {
        fileFinalizing = false; let preparedForQuit = recoveryBlocked; recoveryBlocked = false
        scheduleRecovery(immediate: preparedForQuit)
    }

    var hasPendingSaveRecovery: Bool { pendingSaveRecovery != nil }

    func finishPendingSaveRecovery() async {
        guard hasPendingSaveRecovery else { return }
        let epoch = fenceRecovery(); defer { recoveryBlocked = false }
        await retrySaveRecovery(epoch: epoch)
    }

    func discardRecovery() async -> Bool {
        do { try await clearRecovery(all: true); return true }
        catch { report(error); return false }
    }

    private func fenceRecovery() -> UInt64 {
        recoveryBlocked = true; recoveryTask?.cancel(); recoveryTask = nil; recoveryEpoch += 1; return recoveryEpoch
    }

    private func clearRecovery(all: Bool) async throws {
        let epoch = fenceRecovery(); defer { recoveryBlocked = false }
        let through = all ? part.package.manifest.revision : savedRevision
        let remaining: RecoveryStore.Entry?
        do { remaining = try await recovery.clear(through: through, epoch: epoch, all: all, claim: recoveryClaim) }
        catch {
            let retained = await recovery.currentSnapshot
            recoveredRevision = max(recoveredRevision, recoveryRevision(for: retained) ?? 0)
            recoveryBlocked = false
            if all { scheduleRecovery(immediate: true) }
            throw error
        }
        completeRecoveryCleanup(through: through, remaining: remaining)
    }

    private func completeRecoveryCleanup(through revision: UInt64, remaining: RecoveryStore.Entry?) {
        recoveryClaim = nil; pendingSaveRecovery = nil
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
        guard saved.generation == fileGeneration, saved.revision == savedRevision else { pendingSaveRecovery = nil; return }
        do {
            let remaining = try await recovery.clear(through: saved.revision, epoch: epoch, claim: recoveryClaim)
            guard recoveryEpoch == epoch, pendingSaveRecovery == saved else { return }
            completeRecoveryCleanup(through: saved.revision, remaining: remaining)
        } catch is CancellationError {}
        catch {
            guard recoveryEpoch == epoch, pendingSaveRecovery == saved else { return }
            recoveryStatus = "Saved. Recovery cleanup failed: \(error.localizedDescription)"
        }
    }

    private var needsRecoverySnapshot: Bool { dirty && part.package.manifest.revision > recoveredRevision }

    private func scheduleRecovery(immediate: Bool = false) {
        guard qualificationPresentations == nil, !recoveryBlocked, recoveryTask == nil,
              needsRecoverySnapshot || hasPendingSaveRecovery else { return }
        let epoch = recoveryEpoch, delay = recoveryDelay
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
            self.recoveryTask = nil; self.scheduleRecovery()
        }
    }

    func switchWorkspace(to workspace: Workspace) {
        guard canSwitchWorkspace, self.workspace != workspace else { return }
        if workspace == .sketch, sketchProjectionVisit != nil {
            returnToProjectingSketch()
        } else if sketch != nil {
            stopCameraTurn(); inspectingSolidDuringSketch = workspace == .solid; viewportGeneration = UUID()
        } else if featureInsertion == nil, let selectedRecord, case .sketch = selectedRecord.parameters {
            editSelected()
        } else {
            beginSketch(plane: sketchDatum, onFace: canSketchOnFace)
        }
    }

    private func enterPlaneDraft(clearingPicks: Bool = false, _ activate: () -> Void) {
        sketchSupportScrub = nil
        finishMeasurement(); saveViewForEditing(); activate()
        if clearingPicks { picks = [] }
        error = nil; viewportGeneration = UUID()
    }

    private func planeGuide(_ frame: SketchFrame?, scale: Double = 0.24, showsThroughBodies: Bool = true,
                            marksPositiveX: Bool = false) -> ViewportPlaneGuide? {
        frame.map {
            ViewportPlaneGuide(frame: $0, halfWidth: max(0.0005, Double(camera.radius * camera.scale) * scale),
                               showsThroughBodies: showsThroughBodies, marksPositiveX: marksPositiveX)
        }
    }

    private func openResolvedSketch(replacing id: CADID?, frame: SketchFrame, support: FeatureInput,
                                    secondSupport: FeatureInput? = nil, thirdSupport: FeatureInput? = nil,
                                    planeAngle: SketchDimensionInput? = nil, pathAngle: SketchDimensionInput? = nil,
                                    pathDistance: SketchDimensionInput? = nil) {
        if let id {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let parameters) = feature.parameters else { return }
            openSketchEditor(feature, parameters, frame: frame, support: support, secondSupport: secondSupport,
                             thirdSupport: thirdSupport, planeAngle: planeAngle, pathAngle: pathAngle,
                             pathDistance: pathDistance, refreshProjections: true)
        } else {
            showSketch(SketchSession(name: availableFeatureName("Sketch"), frame: frame, support: support,
                                     secondSupport: secondSupport, thirdSupport: thirdSupport,
                                     planeAngle: planeAngle, pathAngle: pathAngle, pathDistance: pathDistance))
        }
        viewportGeneration = UUID()
    }

    private func parsePlaneAngle(_ text: String, resolved: SketchDimensionInput? = nil,
                                 validate: (Double) throws -> Void) -> (angle: SketchDimensionInput?, issue: String?) {
        do {
            let angle = try resolved ?? SketchDimensionInput(text, kind: .angle, unit: unit, parameters: parameterValues)
            try validate(angle.value)
            return (angle, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    func scrubSketchSupport(_ field: ModelInputError.Field, to target: Double, gesture: UUID?) {
        guard !isWorking else { return }
        let current: SketchDimensionInput? = switch field {
        case .planeAngle: angledPlane?.angle
        case .pathAngle: pathPlane?.endpoint == .customAngle ? pathPlane?.angle : nil
        case .pathDistance: pathPlane?.endpoint.usesPathDistance == true ? pathPlane?.distance : nil
        default: nil
        }
        guard let current else { return }
        let initial = if let scrub = sketchSupportScrub, scrub.field == field, gesture == scrub.gesture, current == scrub.accepted {
            scrub.initial
        } else { current }
        do {
            let input = try initial.scrubbed(to: target, kind: field == .pathDistance ? .length : .angle, parameters: parameterValues,
                                            namesByID: parameterNamesByID, missingByName: missingParametersByName)
            let text = field == .pathDistance ? pathPlaneDistanceText(input) : input.formula?.localized() ?? Dimensions.formatAngle(input.value)
            switch field {
            case .planeAngle: setAngledPlaneAngle(text, resolved: input)
            case .pathAngle: setPathPlaneAngle(text, resolved: input)
            case .pathDistance: setPathPlaneDistance(text, resolved: input)
            default: return
            }
            let accepted = switch field {
            case .planeAngle: angledPlane?.angleIssue == nil
            case .pathAngle: pathPlane?.angleIssue == nil
            case .pathDistance: pathPlane?.distanceIssue == nil
            default: false
            }
            if accepted { sketchSupportScrub = gesture.map { SketchSupportScrub(field: field, gesture: $0, initial: initial, accepted: input) } }
        } catch {
            let issue = error.localizedDescription
            switch field {
            case .planeAngle: angledPlane?.angleIssue = issue
            case .pathAngle: pathPlane?.angleIssue = issue
            case .pathDistance: pathPlane?.distanceIssue = issue
            default: break
            }
        }
    }

    func chooseSketchPlane() {
        guard canStartFeature else { return }
        showSketchPlanePicker(namedPart: nil)
    }

    func beginNamedPart(named name: String) {
        guard canStartNamedPart, !commandSearch else { return }
        do {
            let name = try PartComponent.validatedName(name)
            showSketchPlanePicker(namedPart: NamedPartStart(name: name, evaluationID: part.evaluationID))
        } catch { report(error) }
    }

    private func showSketchPlanePicker(namedPart: NamedPartStart?) {
        let halfWidth = max(0.001, camera.radius * camera.scale * 0.55)
        let datums = DatumPlane.allCases.map { ViewportDatum(plane: $0, halfWidth: halfWidth) }
        enterPlaneDraft { editingMode = .sketchPlane(datums, namedPart) }
    }

    private var canSwitchToConstructionPlane: Bool { isChoosingSketchPlane && namedPartStart == nil && !isWorking }

    var canChoosePathPlane: Bool { (canStartFeature || canSwitchToConstructionPlane) && !pathPlaneOptions(before: nil).isEmpty }

    func pathPlaneOptions(before sketch: CADID?) -> [Feature] {
        authoringPart.package.manifest.features.prefix { $0.id != sketch }.filter {
            belongsToActiveComponent(feature: $0.id) && !sweepPathSegments(in: $0.id).isEmpty
        }
    }

    func choosePathPlane() {
        guard canChoosePathPlane else { return }
        let options = pathPlaneOptions(before: nil)
        let path = options.first { $0.id == selectedFeature }?.id ?? (options.count == 1 ? options.first?.id : nil)
        let segments = sweepPathSegments(in: path)
        enterPlaneDraft { pathPlane = PathPlaneDraft(path: path, segment: segments.count == 1 ? segments.first?.id : nil) }
    }

    func replaceSketchPathPlane() {
        guard !editing, let feature = selectedRecord, case .sketch(let parameters) = feature.parameters,
              case .pathNormal(let path, let segment, let endpoint)? = feature.inputs.first else { return }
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
        enterPlaneDraft {
            pathPlane = draft
            refreshPathPlaneDistance(replaceGuide: true)
        }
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
        sketchSupportScrub = nil
        pathPlane?.segment = segment
        if let curve, !SketchPathEndpoint.supportedPositions(for: curve).contains(draft.endpoint) { pathPlane?.endpoint = .start }
        refreshPathPlaneDistance(replaceGuide: true)
        viewportGeneration = UUID()
    }

    func setPathPlaneEndpoint(_ endpoint: SketchPathEndpoint) {
        guard let draft = pathPlane,
              let curve = sweepPathSegments(in: draft.path).first(where: { $0.id == draft.segment })?.curve,
              SketchPathEndpoint.supportedPositions(for: curve).contains(endpoint) else { return }
        sketchSupportScrub = nil
        pathPlane?.endpoint = endpoint
        refreshPathPlaneDistance(replaceGuide: true)
        viewportGeneration = UUID()
    }

    func setPathPlaneAngle(_ text: String, resolved: SketchDimensionInput? = nil) {
        guard let draft = pathPlane, draft.endpoint == .customAngle, resolved != nil || text != draft.angleText else { return }
        if resolved == nil { sketchSupportScrub = nil }
        pathPlane?.angleText = text
        let result = parsePlaneAngle(text, resolved: resolved, validate: SketchParameters.validatePathAngle)
        if let angle = result.angle { pathPlane?.angle = angle }
        pathPlane?.angleIssue = result.issue
        viewportGeneration = UUID()
    }

    func pathPlaneDistanceText(_ input: SketchDimensionInput) -> String {
        input.formula?.localized() ?? Dimensions.formatMeasurement(input.value / unit.multiplier,
                                                                    fractionDigits: 10, grouped: false)
    }

    func setPathPlaneDistance(_ text: String, resolved: SketchDimensionInput? = nil) {
        guard let draft = pathPlane, draft.endpoint.usesPathDistance, resolved != nil || text != draft.distanceText else { return }
        if resolved == nil { sketchSupportScrub = nil }
        pathPlane?.distanceText = text
        refreshPathPlaneDistance(replaceGuide: false, resolved: resolved)
        viewportGeneration = UUID()
    }

    private func refreshPathPlaneDistance(replaceGuide: Bool, resolved: SketchDimensionInput? = nil) {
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
            if let resolved {
                input = resolved
            } else if replaceGuide, draft.distance == nil, draft.distanceText.isEmpty {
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
        pathPlane?.path = reference.profile; setPathPlaneSegment(reference.entity)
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

    var viewportPathPlane: ViewportPlaneGuide? { planeGuide(selectedPathPlaneFrame, scale: 0.14, showsThroughBodies: false) }
    func lookAtPathPlane(animated: Bool = true) { if let frame = selectedPathPlaneFrame { lookAt(normal: frame.normal, animated: animated) } }

    func openPathPlaneSketch() {
        guard let draft = pathPlane, let path = draft.path, let segment = draft.segment,
              let frame = selectedPathPlaneFrame, draft.currentAngleIssue == nil, draft.currentDistanceIssue == nil,
              !isWorking else { return }
        openResolvedSketch(replacing: draft.sketchToReplace, frame: frame,
                           support: .pathNormal(path, segment, draft.endpoint),
                           pathAngle: draft.circleAngle, pathDistance: draft.stationDistance)
    }

    var canChooseMidplane: Bool {
        guard canStartFeature || canSwitchToConstructionPlane else { return false }
        return midplaneBodies(before: nil).reduce(0) { $0 + $1.scene.mesh.persistentPlanarFaceOrdinals.count } >= 2
    }

    func midplaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        componentBodies(before: feature).filter(\.scene.mesh.hasPersistentPlanarFace)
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
        draft.first = supports.first ?? fallback; draft.second = supports.dropFirst().first ?? fallback
        draft.focus = draft.first.face != nil && draft.second.face == nil ? .second : .first
        showMidplane(draft)
    }

    func replaceSketchMidplane() {
        guard !editing, let feature = selectedRecord, feature.isMidplaneSketch,
              case .face(let first, let firstFace) = feature.inputs[0],
              case .face(let second, let secondFace) = feature.inputs[1] else { return }
        var draft = MidplaneDraft(sketchToReplace: feature.id, first: .init(body: first, face: firstFace),
                                  second: .init(body: second, face: secondFace))
        if midplaneBodies(before: feature.id).contains(where: { $0.version == first && modelPlaneFaceKey(firstFace, on: $0) != nil }) {
            draft.focus = .second
        }
        draft.repair = .init(evaluationID: part.evaluationID)
        showMidplane(draft)
        loadConstructionRepairGuides(for: feature)
    }

    private func showMidplane(_ draft: MidplaneDraft) {
        enterPlaneDraft(clearingPicks: true) { midplane = draft }
        resolveMidplane()
    }

    func focusMidplane(_ slot: MidplaneDraft.Slot) {
        guard midplane != nil, !isWorking, !hasConstructionRepairPreview else { return }
        midplane?.focus = slot; viewportGeneration = UUID()
    }

    func setMidplaneBody(_ version: BodyVersion?, for slot: MidplaneDraft.Slot) {
        guard let draft = midplane, !isWorking, !hasConstructionRepairPreview, draft[slot].body != version,
              version.map({ v in midplaneBodies(before: draft.sketchToReplace).contains { $0.version == v } }) ?? true else { return }
        midplane?[slot] = .init(body: version); midplane?.focus = slot; resolveMidplane()
    }

    func setMidplaneFace(_ reference: String?, for slot: MidplaneDraft.Slot) {
        guard let draft = midplane, !isWorking, !hasConstructionRepairPreview, let version = draft[slot].body,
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
        midplane?.frame = nil; midplane?.spacing = nil; error = nil; viewportGeneration = UUID()
        guard let draft = midplane,
              case .face(let first, let firstFace)? = draft.first.support,
              case .face(let second, let secondFace)? = draft.second.support,
              let firstBody = part.versions[first], let secondBody = part.versions[second] else { return }
        let previousFrame: SketchFrame? = draft.sketchToReplace.flatMap { id in
            guard let f = part.package.manifest.features.first(where: { $0.id == id }),
                  case .sketch(let s) = f.parameters else { return nil }
            return s.frame
        }
        run { document in
            let proposed = try await document.geometry.midplane(first: firstFace, on: firstBody.scene.solid,
                                                                 second: secondFace, on: secondBody.scene.solid, preserving: previousFrame)
            try Task.checkCancellation()
            document.midplane?.frame = proposed.frame
            document.midplane?.spacing = proposed.spacing; document.viewportGeneration = UUID()
        }
    }

    var viewportMidplane: ViewportPlaneGuide? { hasConstructionRepairPreview ? nil : planeGuide(midplane?.frame) }

    func openMidplaneSketch() {
        guard let draft = midplane, let frame = draft.frame, let first = draft.first.support,
              let second = draft.second.support, !isWorking, !hasConstructionRepairPreview else { return }
        openResolvedSketch(replacing: draft.sketchToReplace, frame: frame, support: first, secondSupport: second)
    }

    var canChooseVertexPlane: Bool {
        guard canStartFeature || canSwitchToConstructionPlane else { return false }
        return vertexPlaneBodies(before: nil).reduce(0) { $0 + $1.scene.mesh.vertexReferences.count } >= 3
    }

    func vertexPlaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        componentBodies(before: feature).filter { !$0.scene.mesh.vertexReferences.isEmpty }
    }

    func chooseVertexPlane() {
        guard canChooseVertexPlane else { return }
        let bodies = vertexPlaneBodies(before: nil)
        let eligible = picks.filter { pick in
            pick.kind == .vertex && bodies.contains { $0.version == pick.version && $0.scene.mesh.vertexReferences.values.contains(pick.key) }
        }
        var draft = VertexPlaneDraft()
        for slot in VertexPlaneDraft.Slot.allCases {
            if eligible.indices.contains(slot.rawValue) {
                let pick = eligible[slot.rawValue]; draft[slot] = .init(body: pick.version, key: pick.key)
            } else if bodies.count == 1 { draft[slot].body = bodies.first?.version }
        }
        draft.focus = VertexPlaneDraft.Slot.allCases.first { draft[$0].key == nil } ?? .origin
        showVertexPlane(draft)
    }

    func editVertexPlane() {
        guard !editing, let feature = selectedRecord, feature.isThreeVertexSketch,
              case .sketch(let parameters) = feature.parameters else { return }
        var draft = VertexPlaneDraft()
        draft.sketchToReplace = feature.id; draft.offset = parameters.planeOffset; draft.frame = part.sketches[feature.id]?.supportFrame
        for slot in VertexPlaneDraft.Slot.allCases {
            if case .vertex(let body, let key) = feature.inputs[slot.rawValue] { draft[slot] = .init(body: body, key: key) }
        }
        if let index = part.blockedInputIndex(for: feature.id), let slot = VertexPlaneDraft.Slot(rawValue: index),
           part.blockedInput(for: feature.id)?.fields.contains(.vertices) == true { draft.focus = slot }
        showVertexPlane(draft)
    }

    private func showVertexPlane(_ draft: VertexPlaneDraft) {
        enterPlaneDraft(clearingPicks: true) { vertexPlane = draft }
        resolveVertexPlane()
    }

    func focusVertexPlane(_ slot: VertexPlaneDraft.Slot) {
        guard vertexPlane != nil, !isWorking else { return }
        vertexPlane?.focus = slot; viewportGeneration = UUID()
    }

    func setVertexPlaneBody(_ version: BodyVersion?, for slot: VertexPlaneDraft.Slot) {
        guard let draft = vertexPlane, !isWorking, draft[slot].body != version,
              version.map({ v in vertexPlaneBodies(before: draft.sketchToReplace).contains { $0.version == v } }) ?? true else { return }
        vertexPlane?[slot] = .init(body: version); vertexPlane?.focus = slot; resolveVertexPlane()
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
        vertexPlane?.ready = false; error = nil; viewportGeneration = UUID()
        guard let draft = vertexPlane, draft.supports.count == VertexPlaneDraft.Slot.allCases.count else { return }
        run { document in
            do {
                let frame = try await PartEvaluator(geometry: document.geometry).vertexSketchFrame(supports: draft.supports, in: document.authoringPart)
                _ = try frame.placed(atSketchOffset: draft.offset)
                try Task.checkCancellation()
                document.vertexPlane?.frame = frame; document.vertexPlane?.ready = true; document.viewportGeneration = UUID()
            } catch let failure as GeometryFailure {
                try Task.checkCancellation()
                if let index = failure.inputIndex, let slot = VertexPlaneDraft.Slot(rawValue: index) { document.vertexPlane?.focus = slot }
                throw failure
            }
        }
    }

    var viewportVertexPlane: ViewportPlaneGuide? { planeGuide(vertexPlane?.placedFrame) }
    func lookAtVertexPlane(animated: Bool = true) { if let frame = vertexPlane?.placedFrame { lookAt(normal: frame.normal, animated: animated) } }

    func openVertexPlaneSketch() {
        guard let draft = vertexPlane, draft.ready, let frame = draft.frame, !isWorking,
              let origin = draft[.origin].support, let xDirection = draft[.xDirection].support,
              let planeSide = draft[.planeSide].support else { return }
        openResolvedSketch(replacing: draft.sketchToReplace, frame: frame, support: origin, secondSupport: xDirection, thirdSupport: planeSide)
    }

    var canChooseAngledPlane: Bool {
        (canStartFeature || canSwitchToConstructionPlane) && !angledPlaneBodies(before: nil).isEmpty
    }

    func angledPlaneBodies(before feature: CADID?) -> [EvaluatedBody] {
        midplaneBodies(before: feature).filter { !$0.scene.mesh.edgeReferences.isEmpty }
    }

    func chooseAngledPlane() {
        guard canChooseAngledPlane else { return }
        let bodies = angledPlaneBodies(before: nil), pick = planarSupport
        let picked = bodies.first { $0.version == pick?.version }
        let face = picked.flatMap { body in pick.flatMap { modelPlaneFaceKey($0.key, on: body) } }
        showAngledPlane(AngledPlaneDraft(body: picked?.version ?? (bodies.count == 1 ? bodies.first?.version : nil), face: face))
    }

    func editAngledPlane() {
        guard !editing, let feature = selectedRecord, feature.isAngledSketch,
              case .sketch(let parameters) = feature.parameters, let angle = parameters.planeAngle,
              case .face(let body, let face) = feature.inputs[0], case .edge(_, let edge) = feature.inputs[1] else { return }
        let formula = feature.expressions.first { $0.field == .planeAngle }?.formula
        showAngledPlane(AngledPlaneDraft(sketchToReplace: feature.id, body: body, face: face, edge: edge,
                                         angle: SketchDimensionInput(value: angle, formula: formula),
                                         angleText: formula?.localized() ?? Dimensions.formatAngle(angle),
                                         repair: .init(evaluationID: part.evaluationID)))
        loadConstructionRepairGuides(for: feature)
    }

    private func showAngledPlane(_ draft: AngledPlaneDraft) {
        enterPlaneDraft(clearingPicks: true) { angledPlane = draft }
        resolveAngledPlaneFace()
    }

    func focusAngledPlane(_ picking: AngledPlaneDraft.Picking) {
        guard let draft = angledPlane, !isWorking, !hasConstructionRepairPreview, picking == .face || !draft.eligibleEdges.isEmpty else { return }
        angledPlane?.picking = picking; viewportGeneration = UUID()
    }

    func setAngledPlaneBody(_ version: BodyVersion?) {
        guard let draft = angledPlane, !isWorking, !hasConstructionRepairPreview, draft.body != version,
              version.map({ id in angledPlaneBodies(before: draft.sketchToReplace).contains { $0.version == id } }) ?? true else { return }
        angledPlane?.body = version; angledPlane?.face = nil; angledPlane?.edge = nil; resolveAngledPlaneFace()
    }

    func setAngledPlaneFace(_ key: String?) {
        guard let draft = angledPlane, !isWorking, !hasConstructionRepairPreview, let version = draft.body,
              let body = angledPlaneBodies(before: draft.sketchToReplace).first(where: { $0.version == version }) else { return }
        let face = key.flatMap { modelPlaneFaceKey($0, on: body) }
        guard key == nil || face != nil else { return }
        updateAngledPlaneFace(face, on: version)
    }

    private func updateAngledPlaneFace(_ key: String?, on version: BodyVersion) {
        guard let draft = angledPlane, draft.body != version || draft.face != key else { return }
        angledPlane?.body = version; angledPlane?.face = key; angledPlane?.edge = nil; resolveAngledPlaneFace()
    }

    private func resolveAngledPlaneFace() {
        angledPlane?.eligibleEdges = []; angledPlane?.hinge = nil; angledPlane?.picking = .face
        error = nil; viewportGeneration = UUID()
        guard let draft = angledPlane, let version = draft.body, let face = draft.face, let body = part.versions[version] else { return }
        run { document in
            let ordinals = try await document.geometry.hingeEdgeOrdinals(on: face, of: body.scene.solid)
            try Task.checkCancellation()
            let mesh = body.scene.mesh, eligible = ordinals.filter { mesh.edgeReferences[$0] != nil }.sorted()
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
        guard let draft = angledPlane, !isWorking, !hasConstructionRepairPreview, let version = draft.body, let face = draft.face,
              let body = part.versions[version] else { return }
        let key = reference.map(body.scene.mesh.preferredEdgeReference)
        guard key != draft.edge, key.map(angledPlaneEdgeKeys.contains) ?? true else { return }
        angledPlane?.edge = key; angledPlane?.hinge = nil; error = nil; viewportGeneration = UUID()
        guard let key else { return }
        run { document in
            let hinge = try await document.geometry.faceHinge(face: face, edge: key, on: body.scene.solid)
            try Task.checkCancellation()
            document.angledPlane?.hinge = hinge; document.viewportGeneration = UUID()
        }
    }

    func selectAngledPlaneSupport(_ pick: Pick, generation: UUID) {
        guard let draft = angledPlane, canPickInViewport, generation == viewportGeneration else { return }
        switch (draft.picking, pick.kind) {
        case (.face, .face):
            guard let body = visibleGeometry.first(where: { $0.version == pick.version }),
                  let key = modelPlaneFaceKey(pick.key, on: body) else { return }
            updateAngledPlaneFace(key, on: pick.version)
        case (.edge, .edge) where draft.body == pick.version: setAngledPlaneEdge(pick.key)
        default: return
        }
    }

    func setAngledPlaneAngle(_ text: String, resolved: SketchDimensionInput? = nil) {
        guard let draft = angledPlane, !isPreviewing, !hasConstructionRepairPreview,
              resolved != nil || text != draft.angleText else { return }
        if resolved == nil { sketchSupportScrub = nil }
        angledPlane?.angleText = text
        let result = parsePlaneAngle(text, resolved: resolved, validate: SketchParameters.validatePlaneAngle)
        if let angle = result.angle { angledPlane?.angle = angle }
        angledPlane?.angleIssue = result.issue
        viewportGeneration = UUID()
    }

    var viewportAngledPlane: ViewportPlaneGuide? {
        hasConstructionRepairPreview ? nil : planeGuide(angledPlane?.frame, marksPositiveX: true)
    }

    func openAngledPlaneSketch() {
        guard let draft = angledPlane, let version = draft.body, let face = draft.face, let edge = draft.edge,
              let frame = draft.frame, draft.angleIssue == nil, !isWorking, !hasConstructionRepairPreview else { return }
        openResolvedSketch(replacing: draft.sketchToReplace, frame: frame, support: .face(version, face),
                           secondSupport: .edge(version, edge), planeAngle: draft.angle)
    }

    private var constructionRepair: ConstructionReferenceRepair? {
        get { midplane?.repair ?? angledPlane?.repair }
        set {
            if midplane != nil { midplane?.repair = newValue }
            else if angledPlane != nil { angledPlane?.repair = newValue }
        }
    }

    var hasConstructionRepairPreview: Bool { constructionRepair?.preview != nil }

    private var constructionRepairFeature: Feature? {
        guard let id = midplane?.sketchToReplace ?? angledPlane?.sketchToReplace else { return nil }
        return part.package.manifest.features.first { $0.id == id }
    }

    private var constructionRepairIsIdle: Bool {
        guard constructionRepair?.evaluationID == part.evaluationID else { return false }
        return !isWorking && !commandSearch && !saving && !isExporting && !fileFinalizing && !openingNativeFile
    }

    var canPreviewConstructionRepair: Bool {
        guard constructionRepairIsIdle, !hasConstructionRepairPreview else { return false }
        return proposedConstructionRepair != nil
    }

    var canApplyConstructionRepair: Bool {
        constructionRepairIsIdle && hasConstructionRepairPreview
    }

    private var proposedConstructionRepair: Feature? {
        guard var feature = constructionRepairFeature, case .sketch(var parameters) = feature.parameters else { return nil }
        let inputs: [FeatureInput]
        if let draft = midplane, let frame = draft.frame,
           let first = draft.first.support, let second = draft.second.support {
            inputs = [first, second]
            parameters.frame = frame
        } else if let draft = angledPlane, draft.angleIssue == nil,
                  let frame = draft.frame, let body = draft.body, let face = draft.face, let edge = draft.edge {
            inputs = [.face(body, face), .edge(body, edge)]
            parameters.frame = frame
            parameters.planeAngle = draft.angle.value
            if feature.expressions.first(where: { $0.field == .planeAngle })?.formula != draft.angle.formula {
                feature.expressions.removeAll { $0.field == .planeAngle }
                if let formula = draft.angle.formula { feature.expressions.append(.init(field: .planeAngle, formula: formula)) }
            }
        } else { return nil }
        feature.inputs = inputs + feature.projectedEdgeInputs
        feature.parameters = .sketch(parameters)
        return feature
    }

    private func loadConstructionRepairGuides(for feature: Feature) {
        guard let repair = constructionRepair else { return }
        referenceRepairGuideTask?.cancel()
        referenceRepairGuideTask = Task { [weak self] in
            guard let self else { return }
            var guides: [ConstructionReferenceRepair.Guide] = []
            for input in feature.sketchPlaneInputs {
                switch input {
                case .face(let version, _):
                    if let frame = try? await history.referenceRepairFaceFrame(for: feature.id, input: input) {
                        guides.append(.face(version, frame))
                    }
                case .edge(let version, _):
                    if let path = history.referenceRepairEdgePath(for: feature.id, input: input) {
                        guides.append(.edge(version, path))
                    }
                default: break
                }
                guard !Task.isCancelled, constructionRepair?.id == repair.id, part.evaluationID == repair.evaluationID else { return }
            }
            constructionRepair?.original = guides
            referenceRepairGuideTask = nil
        }
    }

    func previewConstructionRepair() {
        guard constructionRepairIsIdle, !hasConstructionRepairPreview, let repair = constructionRepair,
              let edited = proposedConstructionRepair, let saved = constructionRepairFeature,
              case .sketch(let previous) = saved.parameters, case .sketch(let proposed) = edited.parameters else { return }
        guard saved.sketchPlaneInputs != edited.sketchPlaneInputs || previous.planeAngle != proposed.planeAngle ||
              saved.expressions != edited.expressions else {
            report(SketchError.invalid("Choose a different reference or change the plane angle."))
            return
        }
        run(previewing: true) { document in
            let candidate = try await document.prepareCandidate(for: edited)
            try document.validateReferenceRepair(candidate, feature: edited.id)
            var replacement: [ConstructionReferenceRepair.Guide] = []
            for input in edited.sketchPlaneInputs {
                switch input {
                case .face(let version, let key):
                    if let body = candidate.result.versions[version],
                       let frame = try? await document.geometry.patternFaceFrame(of: key, on: body.scene.solid) {
                        replacement.append(.face(version, frame))
                    }
                case .edge(let version, let key):
                    if let path = document.repairEdgePath(.init(body: version, key: key)) {
                        replacement.append(.edge(version, path))
                    }
                default: break
                }
                try Task.checkCancellation()
            }
            guard var current = document.constructionRepair, current.id == repair.id,
                  document.part.evaluationID == repair.evaluationID, document.proposedConstructionRepair == edited else { return }
            current.preview = .init(candidate: candidate, replacement: replacement, pickingCamera: document.camera)
            document.constructionRepair = current
            document.viewportGeneration = UUID()
            document.fitConstructionRepairReferences()
        }
    }

    func showConstructionRepairInputs() {
        guard constructionRepairIsIdle, var repair = constructionRepair, let preview = repair.preview else { return }
        repair.preview = nil
        constructionRepair = repair
        stopCameraAnimations()
        camera = preview.pickingCamera
        error = nil
        viewportGeneration = UUID()
    }

    func applyConstructionRepair() {
        guard canApplyConstructionRepair, let preview = constructionRepair?.preview, let feature = constructionRepairFeature?.id else { return }
        do { try accept(preview.candidate, selection: feature) }
        catch { report(error) }
    }

    func fitConstructionRepairReferences() {
        guard constructionRepair != nil else { return }
        fitReferenceRepairMarkers()
    }

    func selectSketchSupport(_ selection: ViewportPick.Selection, generation: UUID) {
        guard generation == viewportGeneration, isChoosingSketchPlane, canPickInViewport else { return }
        if let draft = namedPartStart {
            switch selection {
            case .datum(let datum):
                guard sketchSupportDatums.contains(where: { $0.plane == datum }) else { return }
                createNamedPart(draft) { _ in .datum(datum) }
            case .solid(let pick):
                guard pick.kind == .face, let displayed = visibleGeometry.first(where: { $0.version == pick.version }),
                      displayed.scene.mesh.hasPersistentPlanarFace(for: pick.key) else {
                    report(SketchError.invalid("Choose a visible planar face with a persistent reference."))
                    return
                }
                let source = part.componentPlacement(for: pick.version)
                guard sameComponentPose(source, part.placementFromComponentLocal(for: pick.version)) else {
                    report(SketchError.invalid("Choose a datum or a face at its authored position. This body is posed by an assembly relationship."))
                    return
                }
                createNamedPart(draft) { document in try await document.resolveNamedPartFace(pick, displayed: displayed) }
            case .sketch: break
            }
            return
        }
        switch selection {
        case .datum(let plane):
            guard sketchSupportDatums.contains(where: { $0.plane == plane }) else { return }
            sketchDatum = plane; sketchSupportDatums = []; beginSketch(plane: plane)
        case .solid(let pick):
            guard pick.kind == .face, let body = visibleGeometry.first(where: { $0.version == pick.version }),
                  componentViewport == nil || belongsToActiveComponent(body: body.id),
                  body.scene.mesh.hasPersistentPlanarFace(for: pick.key) else { return }
            beginSketch(on: pick, in: body)
        case .sketch: break
        }
    }

    private func resolveNamedPartFace(_ pick: Pick, displayed: EvaluatedBody) async throws -> FeatureInput {
        guard let authored = part.versions[pick.version] else {
            throw SketchError.invalid("The support body is unavailable.")
        }
        if displayed.scene.solid === authored.scene.solid {
            return .face(pick.version, pick.key)
        }
        // A placed mesh can have different face keys. Prove the selected face in the author's frame.
        let inverse = part.componentPlacement(for: pick.version).inverse
        let visibleFace = try await geometry.planarFaceCentroid(of: pick.key, on: displayed.scene.solid)
        let center = inverse.point(visibleFace.centroid), normal = inverse.rotation.act(visibleFace.normal)
        let location = pick.location.map(inverse.point)
        var match: String?
        for ordinal in authored.scene.mesh.persistentPlanarFaceOrdinals {
            try Task.checkCancellation()
            guard let key = authored.scene.mesh.faceReferences[ordinal], key.isProvenanceKey else { continue }
            let source = try await geometry.planarFaceCentroid(of: key, on: authored.scene.solid)
            guard simd_distance(center, source.centroid) <= 1e-5, simd_dot(normal, source.normal) >= 1 - 1e-9 else { continue }
            if let location {
                let point = location - simd_dot(location - source.centroid, source.normal) * source.normal
                guard try await geometry.contains(point, onPlanarFace: key, of: authored.scene.solid) else { continue }
            }
            guard match == nil else { throw SketchError.invalid("The placed face matches more than one authored face. Choose another support.") }
            match = key
        }
        guard let match else { throw SketchError.invalid("The placed face could not be matched to its authored face. Choose another support.") }
        return .face(pick.version, match)
    }

    private func createNamedPart(_ draft: NamedPartStart, resolveSupport: @escaping (SceneDocument) async throws -> FeatureInput) {
        guard !commandSearch, !saving, !isExporting, !fileFinalizing, !openingNativeFile,
              draft.evaluationID == part.evaluationID else { return }
        run { document in
            let support = try await resolveSupport(document)
            try Task.checkCancellation()
            guard document.namedPartStart?.id == draft.id, document.part.evaluationID == draft.evaluationID else { return }
            let result = try await document.history.prepareNamedPartSketch(name: draft.name, support: support)
            try Task.checkCancellation()
            guard document.namedPartStart?.id == draft.id, document.part.evaluationID == draft.evaluationID,
                  !document.commandSearch, !document.saving, !document.isExporting, !document.fileFinalizing,
                  let sketch = result.candidate.result.package.manifest.features.first(where: { $0.id == result.sketchID }),
                  case .sketch(let parameters) = sketch.parameters else { return }
            try document.accept(result.candidate)
            document.selectedBody = nil
            document.selectedFeature = sketch.id
            document.updateComponentContext(result.componentID)
            if case .datum(let plane) = support { document.sketchDatum = plane }
            document.openSketchEditor(sketch, parameters, support: support, startsNamedPart: true)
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

    var canImportSketchDXF: Bool { canStartFeature && !editing && !commandSearch }

    static func readSketchDXF(from url: URL, unit: SketchDXF.Unit?) async throws -> SketchDraft {
        let reader = Task.detached(priority: .userInitiated) {
            let file: FileHandle = try url.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw CocoaError(.fileReadInvalidFileName) }
                let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                var metadata = stat()
                guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else {
                    throw SketchError.invalid("Choose a regular DXF file.")
                }
                return file
            }
            defer { try? file.close() }
            try Task.checkCancellation()
            let data = try file.read(upToCount: SketchDXF.maximumFileSize + 1) ?? Data()
            return try SketchDXF.decode(data, unit: unit)
        }
        return try await withTaskCancellationHandler {
            let result = try await reader.value
            try Task.checkCancellation()
            return result
        } onCancel: { reader.cancel() }
    }

    static func sketchDXFImportBaseName(for url: URL) -> String {
        let fileName = url.deletingPathExtension().lastPathComponent
        let cleaned = fileName.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "DXF Sketch" : String(cleaned.unicodeScalars.prefix(100))
    }

    @discardableResult
    func importSketchDXF(_ url: URL, plane: DatumPlane, unit: SketchDXF.Unit? = nil) -> Task<Void, Never>? {
        guard canImportSketchDXF else { return nil }
        return run { document in
            let draft = try await Self.readSketchDXF(from: url, unit: unit)
            let solution = try await document.runSketchSolver(draft)
            try Task.checkCancellation()
            guard solution.status.accepted else { throw SketchError.invalid("The imported curves could not be solved as a sketch.") }
            let base = Self.sketchDXFImportBaseName(for: url)
            document.sketchDatum = plane
            document.showSketch(SketchSession(name: document.availableFeatureName(base), frame: SketchFrame(plane),
                                              support: .datum(plane), draft: solution.sketch,
                                              status: solution.status, degreesOfFreedom: solution.degreesOfFreedom))
        }
    }

    fileprivate struct SketchDXFSource: Equatable, Sendable {
        let id: CADID, name: String, editing: Bool
        let profile: SketchDraft, selection: Set<CADID>
        var contours: SketchDraft {
            guard !selection.isEmpty else { return profile }
            return SketchDraft(entities: profile.entities.filter { selection.contains($0.id) },
                               coordinateSpace: profile.coordinateSpace)
        }
    }

    struct SketchDXFRegionOption: Sendable {
        let reference: SketchRegionReference
        let title: String
        fileprivate let draft: SketchDraft
    }

    struct SketchDXFExportOptions: Sendable {
        let name: String
        let regions: [SketchDXFRegionOption]
        let contourScopeTitle: String
        fileprivate let source: SketchDXFSource
        fileprivate let evaluationID: UUID
    }

    private var canPrepareSketchDXF: Bool {
        !commandSearch && !isWorking && !saving && !fileFinalizing && !isExporting && !waitingForInitialContents && exportRequest == nil
    }

    private var sketchDXFSource: SketchDXFSource? {
        guard canPrepareSketchDXF else { return nil }
        if let sketch, canChooseSketchTool, !isSolvingSketchDraft, sketchEditFeedback.summary == nil {
            return .init(id: sketch.id, name: sketch.name, editing: true,
                         profile: SketchDraft(entities: sketch.draft.entities.filter(\.contributesToProfile),
                                              coordinateSpace: sketch.draft.coordinateSpace),
                         selection: selectedSketchCurveIDs)
        }
        guard !editing, let id = selectedFeature else { return nil }
        return committedSketchDXFSource(id)
    }

    private func committedSketchDXFSource(_ id: CADID, selection: Set<CADID> = []) -> SketchDXFSource? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
              let solution = part.sketches[id]?.solution, solution.status.accepted else { return nil }
        return .init(id: id, name: feature.name, editing: false,
                     profile: SketchDraft(entities: solution.sketch.entities.filter(\.contributesToProfile),
                                          coordinateSpace: solution.sketch.coordinateSpace),
                     selection: selection)
    }

    var sketchDXFExportName: String? {
        guard let source = sketchDXFSource, !source.contours.entities.isEmpty else { return nil }
        return source.name
    }

    func sketchDXFExportOptions() async -> SketchDXFExportOptions? {
        guard let source = sketchDXFSource, !source.contours.entities.isEmpty else { return nil }
        let evaluationID = part.evaluationID
        let regions = (try? await runDetached { try SketchRegions.find(in: source.profile) }) ?? []
        guard !Task.isCancelled, part.evaluationID == evaluationID, sketchDXFSource == source else { return nil }
        let units = unit
        let options = regions.enumerated().compactMap { index, region -> SketchDXFRegionOption? in
            guard let outline = region.boundaries.first, let first = outline.first else { return nil }
            let minimum = outline.reduce(first, simd_min)
            let maximum = outline.reduce(first, simd_max)
            let size = maximum - minimum, center = (maximum + minimum) / 2
            let width = units.formatLength(size.x, fractionDigits: 3)
            let height = units.formatLength(size.y, fractionDigits: 3)
            let x = Dimensions.formatMeasurement(center.x / units.multiplier, fractionDigits: 3)
            let y = Dimensions.formatMeasurement(center.y / units.multiplier, fractionDigits: 3)
            let title = "Region \(index + 1) · \(width) × \(height) · at (\(x), \(y))"
            return .init(reference: region.reference, title: title, draft: region.draft)
        }
        return .init(name: source.name, regions: options, contourScopeTitle: source.selection.isEmpty ? "All Contours" : "Selected Contours",
                     source: source, evaluationID: evaluationID)
    }

    func exportSketchDXF(to url: URL, unit: SketchDXF.Unit, options: SketchDXFExportOptions,
                         region: SketchRegionReference?) async throws {
        let message = "The sketch changed. Reopen Export Sketch DXF to choose a current profile."
        guard part.evaluationID == options.evaluationID, sketchDXFSource == options.source else { throw SketchError.invalid(message) }
        let draft: SketchDraft
        if let region {
            guard let choice = options.regions.first(where: { $0.reference == region }) else {
                throw SketchError.invalid("Choose a region from the current sketch.")
            }
            draft = choice.draft
        } else { draft = options.source.contours }
        try await installSketchDXF(draft, to: url, unit: unit, overwrite: true, observingSelection: true, staleMessage: message)
    }

    func exportSketchDXF(to url: URL, unit: SketchDXF.Unit, sketchID: CADID, revision: UInt64,
                         curveIDs: [CADID]?, region: SketchRegionReference?, overwrite: Bool) async throws -> Int {
        let message = "The sketch or document changed. Read the current revision and choose the profile again."
        guard canPrepareSketchDXF, !editing, part.package.manifest.revision == revision else { throw SketchError.invalid(message) }
        guard curveIDs == nil || region == nil else { throw SketchError.invalid("Choose either complete contours or a bounded region.") }
        let selection = Set(curveIDs ?? [])
        guard let source = committedSketchDXFSource(sketchID, selection: selection) else {
            throw SketchError.invalid("Choose a finished, solved sketch to export.")
        }
        if let curveIDs {
            guard !selection.isEmpty, selection.count == curveIDs.count,
                  selection.isSubset(of: Set(source.profile.entities.map(\.id))) else {
                throw SketchError.invalid("Choose distinct profile curves from the current sketch.")
            }
        }
        let evaluationID = part.evaluationID
        let draft: SketchDraft
        if let region {
            guard let bounded = try await runDetached({
                try SketchRegions.find(in: source.profile).first(where: { $0.reference == region })?.draft
            }) else { throw SketchError.invalid("Choose a bounded region from the current sketch.") }
            draft = bounded
        } else { draft = source.contours }
        guard canPrepareSketchDXF, !editing, part.evaluationID == evaluationID,
              part.package.manifest.revision == revision else { throw SketchError.invalid(message) }
        try await installSketchDXF(draft, to: url, unit: unit, overwrite: overwrite, observingSelection: false, staleMessage: message)
        return draft.entities.count
    }

    private func installSketchDXF(_ draft: SketchDraft, to url: URL, unit: SketchDXF.Unit, overwrite: Bool,
                                  observingSelection: Bool, staleMessage: String) async throws {
        try Self.validateSketchDXFContours(draft)
        try Task.checkCancellation()
        let ticket = ExportTicket(staleMessage: staleMessage)
        let changes = $part.dropFirst().map { _ in () }.eraseToAnyPublisher()
        let editor = $editingMode.dropFirst().map { _ in () }.eraseToAnyPublisher()
        var sources = [changes, editor]
        if observingSelection { sources.append($selectedFeature.dropFirst().map { _ in () }.eraseToAnyPublisher()) }
        fileExportObservation = Publishers.MergeMany(sources).sink { ticket.invalidate() }
        let geometry = geometry
        var failure: Error?
        guard let operation = startFileExport(to: url, onFailure: { failure = $0 }, using: {
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { stagedFile in
                try ticket.validate()
                try await Self.writeSketchDXF(draft, unit: unit, geometry: geometry, to: stagedFile)
            }
        }) else { throw SketchError.invalid("Finish the current export before starting another.") }
        await withTaskCancellationHandler { await operation.value } onCancel: { operation.cancel() }
        if let failure { throw failure }
    }

    @discardableResult
    func exportSketchDXF(to url: URL, unit: SketchDXF.Unit) -> Task<Void, Never>? {
        guard let draft = sketchDXFSource?.contours, !draft.entities.isEmpty else { return nil }
        do { try Self.validateSketchDXFContours(draft) }
        catch { report(error); return nil }
        let geometry = geometry
        return writeExchange(to: url) { stagedFile in
            try await Self.writeSketchDXF(draft, unit: unit, geometry: geometry, to: stagedFile)
        }
    }

    private static func validateSketchDXFContours(_ draft: SketchDraft) throws {
        guard draft.entities.count <= SketchDXF.maximumCurveCount else {
            throw SketchError.invalid("Select up to \(SketchDXF.maximumCurveCount) curves to export.")
        }
        guard ProfileContour.closed(in: draft).reduce(0, { $0 + $1.entities.count }) == draft.entities.count else {
            throw SketchError.invalid("DXF export requires closed contours. Select complete outlines or mark open guides as construction.")
        }
    }

    private nonisolated static func writeSketchDXF(_ draft: SketchDraft, unit: SketchDXF.Unit,
                                                    geometry: GeometryService, to stagedFile: URL) async throws {
        let data = try SketchDXF.encode(draft.entities.map(\.curve), unit: unit)
        // Use the same exact intersection and nesting checks as a solid profile.
        _ = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 1)
        try Task.checkCancellation()
        try data.write(to: stagedFile)
    }

    private func beginSketch(on pick: Pick, in body: EvaluatedBody) {
        updateComponentContext(componentOwner(ofBody: body.id))
        guard let authored = authoringPart.versions[pick.version] else { return }
        let name = availableFeatureName("Sketch")
        run { document in
            let frame = try await document.geometry.frame(of: pick.key, on: authored.scene.solid)
            try Task.checkCancellation()
            document.showSketch(SketchSession(name: name, frame: frame, support: .face(pick.version, pick.key)))
        }
    }

    func showSketch(_ session: SketchSession) {
        cancelAutomaticSketchPreview()
        returnFromSketchSolidPreview()
        var session = session
        if session.secondSupport != nil { session.draft.coordinateSpace = .planarFace }
        else if case .face(let version, let key) = session.support {
            session.draft.coordinateSpace = .planarFace
            if let mesh = part.versions[version]?.scene.mesh {
                let frame = if session.placedFaceAnchor != nil {
                    part.relativeComponentPlacement(from: version, to: componentOwner(ofFeature: session.id)).inverse.applied(to: session.frame)
                } else { session.frame }
                session.supportOutline = SketchSupportOutline(mesh: mesh, face: mesh.preferredFaceReference(key), frame: frame)
            }
        } else if case .pathNormal = session.support { session.draft.coordinateSpace = .planarFace }
        else { session.draft.coordinateSpace = .datum }
        finishMeasurement(); saveViewForEditing()
        sketchTools.reset(); sketchHistory = SketchDraftHistory(); canceledSketchGestures.removeAll()
        sketchSubEditor = nil; sketchProjectionVisit = nil; inspectingSolidDuringSketch = false
        sketch = session; sketchEditFeedback = SketchEditFeedback(); picks = []; error = nil
    }

    var sketchProjectionBodies: [EvaluatedBody] {
        sketchProjectionBodies(forFaceBoundary: sketchEdgeProjection?.faceBoundary == true)
    }

    private func sketchProjectionBodies(forFaceBoundary faceBoundary: Bool) -> [EvaluatedBody] {
        guard let sketch else { return [] }
        return authoringPart.bodies(before: sketch.id).filter { body in
            let mesh = body.scene.mesh
            if faceBoundary { return mesh.hasPersistentPlanarFace }
            return mesh.edges.contains { $0.isProjectable && $0.role != .seam && mesh.edgeReferences[$0.key] != nil }
        }
    }

    private var canBeginSketchPreviewCommand: Bool {
        canChooseSketchTool && solveDraft == nil && sketchTools.guides.isEmpty
            && sketchTools.pendingTrim == nil && sketchTools.pendingExtend == nil
    }

    var canProjectSketchEdge: Bool { canBeginSketchPreviewCommand && !sketchProjectionBodies(forFaceBoundary: false).isEmpty }
    var canProjectSketchFaceBoundary: Bool { canBeginSketchPreviewCommand && !sketchProjectionBodies(forFaceBoundary: true).isEmpty }

    func sketchProjectionEdgeOptions(for version: BodyVersion) -> [Pick] {
        guard let mesh = sketchProjectionBodies.first(where: { $0.version == version })?.scene.mesh else { return [] }
        return mesh.edges.compactMap { edge in
            guard edge.isProjectable, edge.role != .seam, let key = mesh.edgeReferences[edge.key] else { return nil }
            return Pick(kind: .edge, version: version, key: key, meshOrdinal: edge.key)
        }
    }

    func projectedEdgeLabel(_ version: BodyVersion, key: String) -> String {
        let name = bodyDisplayNames.label(for: version.bodyId)
        guard let mesh = part.versions[version]?.scene.mesh,
              let number = mesh.edgeOrdinal(for: mesh.preferredEdgeReference(key)) else {
            return "Unavailable edge · \(name)"
        }
        return "\(name) · \(mesh.edges.first { $0.key == number }?.isSpline == true ? "Spline edge" : "Edge") \(number)"
    }

    var canVisitSketchProjectionSource: Bool {
        canBeginSketchPreviewCommand && !saving && !isExporting && !commandSearch
            && sketchTools.marquee == nil && !sketchTools.placingCurveSpan
    }

    var canEditSketchProjectionSource: Bool {
        canVisitSketchProjectionSource && featureInsertion == nil && profileRepair == nil
    }

    func sketchProjectionSources(for session: SketchSession) -> [CADID: SketchProjectionSource] {
        let features = Dictionary(uniqueKeysWithValues: part.package.manifest.features.map { ($0.id, $0) })
        var sources: [CADID: SketchProjectionSource] = [:]
        for case .projectedEdge(let version, let key, let entity) in session.projectedEdges {
            guard !key.isEmpty, let feature = features[version.featureId], let mesh = part.versions[version]?.scene.mesh else { continue }
            let reference = mesh.preferredEdgeReference(key)
            guard let ordinal = mesh.edgeOrdinal(for: reference) else { continue }
            let pick = Pick(kind: .edge, version: version, key: reference, meshOrdinal: ordinal)
            let profile = projectionSourceSketch(of: pick, features: features)
            sources[entity] = .init(pick: pick, featureName: feature.name, sketch: profile.map { ($0.id, $0.name) })
        }
        return sources
    }

    private func projectionSourceSketch(of pick: Pick, features: [CADID: Feature]) -> Feature? {
        var version = pick.version, key = pick.key
        var visited: Set<BodyVersion> = []
        while visited.insert(version).inserted, let feature = features[version.featureId],
              let output = feature.outputs.first(where: { $0.bodyId == version.bodyId }) {
            if output.disposition == .create {
                switch feature.parameters {
                case .extrude, .revolve:
                    guard let profile = feature.inputs.first(where: { if case .profile = $0 { return true }; return false }),
                          case .profile(let id) = profile, let source = features[id], case .sketch = source.parameters,
                          part.sketches[id] != nil else { return nil }
                    return source
                default: return nil
                }
            }
            // Follow the same body only when the parent still publishes this exact edge reference.
            guard let target = feature.inputs.first(where: {
                if case .target(let body) = $0 { return body.bodyId == version.bodyId }; return false
            }), case .target(let parent) = target, let mesh = part.versions[version]?.scene.mesh,
                  let prior = part.versions[parent]?.scene.mesh, let priorKey = mesh.sharedEdgeReference(key, in: prior) else { return nil }
            version = parent; key = priorKey
        }
        return nil
    }

    func showSketchProjectionSource(_ entity: CADID) {
        guard canVisitSketchProjectionSource, let sketch, let source = sketchProjectionSources(for: sketch)[entity],
              let body = part.versions[source.pick.version].flatMap(componentViewportBody) else { return }
        stopCameraAnimations()
        let previous = camera, bounds = body.scene.properties
        var view = previous
        view.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        if let ordinal = source.pick.meshOrdinal, let edge = body.scene.mesh.edges.first(where: { $0.key == ordinal }) {
            let mesh = body.scene.mesh
            var minimum = SIMD3<Double>(repeating: .infinity), maximum = SIMD3<Double>(repeating: -.infinity)
            mesh.forEachDisplaySegment(of: edge) { start, end in
                minimum = simd_min(minimum, simd_min(start, end)); maximum = simd_max(maximum, simd_max(start, end))
            }
            let extent = simd_max(bounds.maximum - bounds.minimum, SIMD3<Double>(repeating: 0.001))
            let edgeCenter = mesh.worldPoint((minimum + maximum) / 2)
            let direction = (edgeCenter - view.center) / extent
            if simd_length(direction) > 0.001 { view.angles = Camera.angles(facing: direction) }
        }
        sketchProjectionVisit = .init(source: source, returnCamera: previous)
        inspectingSolidDuringSketch = true; camera = view; viewportGeneration = UUID()
    }

    func returnToProjectingSketch() {
        guard let visit = sketchProjectionVisit else { return }
        stopCameraAnimations()
        sketchProjectionVisit = nil; inspectingSolidDuringSketch = false
        camera = visit.returnCamera; viewportGeneration = UUID()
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
        return pick.meshOrdinal.map { "\(name) · Face \($0)" } ?? "\(name) · Planar face"
    }

    func beginSketchProjection(replacing entity: CADID? = nil, faceBoundary: Bool = false) {
        beginSketchProjection(replacing: Set([entity].compactMap { $0 }), faceBoundary: faceBoundary)
    }

    func beginSketchProjection(replacing ids: Set<CADID>, faceBoundary: Bool) {
        guard canBeginSketchPreviewCommand, let sketch, ids.isSubset(of: sketch.projectedEntities),
              faceBoundary || ids.count <= 1 else { return }
        let bodies = sketchProjectionBodies(forFaceBoundary: faceBoundary)
        guard !bodies.isEmpty else { return }
        let support: BodyVersion? = if case .face(let version, _) = sketch.support { version } else { nil }
        let preferred = bodies.first { $0.version == support } ?? bodies.first
        stopCameraTurn(); cancelProjectionTransition()
        sketchEdgeProjection = SketchEdgeProjectionDraft(entity: ids.first ?? CADID(), replacementIDs: ids,
                                                         faceBoundary: faceBoundary, returnCamera: camera,
                                                         construction: !faceBoundary, body: preferred?.version)
        inspectingSolidDuringSketch = true; error = nil; viewportGeneration = UUID()
    }

    func chooseSketchProjectionBody(_ version: BodyVersion) {
        guard !isWorking, var projection = sketchEdgeProjection, projection.body != version,
              sketchProjectionBodies.contains(where: { $0.version == version }) else { return }
        projection.body = version; projection.source = nil; projection.solution = nil; projection.links = []
        sketchEdgeProjection = projection; error = nil; viewportGeneration = UUID()
    }

    func setSketchProjectionConstruction(_ construction: Bool) {
        guard !isWorking, var projection = sketchEdgeProjection, !projection.replacing else { return }
        projection.construction = construction; sketchEdgeProjection = projection
    }

    private func runDetached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private func runSketchSolver(_ draft: SketchDraft, drag: SketchSolver.Drag? = nil,
                                 suggestedJoints: [SketchConstraint] = []) async throws -> SketchSolution {
        let solver = sketchSolver
        return try await runDetached {
            try solver.solve(draft, drag: drag, suggestedJoints: suggestedJoints)
        }
    }

    func previewSketchProjection(_ pick: Pick, generation: UUID) {
        guard !isWorking, generation == viewportGeneration, var projection = sketchEdgeProjection,
              pick.kind == (projection.faceBoundary ? .face : .edge), !pick.key.isEmpty,
              let sketch, let frame = sketch.placedFrame,
              let body = sketchProjectionBodies.first(where: { $0.version == pick.version }) else { return }
        projection.body = body.version; projection.source = pick; projection.solution = nil; projection.links = []
        sketchEdgeProjection = projection; viewportGeneration = UUID()
        run(previewing: true) { document in
            let evaluation = document.authoringPart, owner = document.activeComponentID
            var draft = sketch.draft
            let links: [FeatureInput]
            if projection.faceBoundary {
                let boundary = try await SketchBoundaryProjection.project(face: pick.key, on: body, frame: frame, owner: owner,
                    evaluation: evaluation, geometry: document.geometry, draft: draft, existing: sketch.projectedEdges,
                    replacing: projection.replacementIDs, construction: projection.construction)
                draft = boundary.draft
                links = boundary.links
            } else {
                let edge = try await SketchBoundaryProjection.project(edge: pick.key, on: body, frame: frame,
                    owner: owner, evaluation: evaluation, geometry: document.geometry, draft: draft,
                    existing: sketch.projectedEdges, entity: projection.entity, replacing: projection.replacing,
                    construction: projection.construction)
                draft = edge.draft
                links = edge.links
            }
            let solved = try await document.runSketchSolver(draft)
            try Task.checkCancellation()
            guard var current = document.sketchEdgeProjection, current.id == projection.id, document.sketch?.id == sketch.id else { return }
            guard solved.status.accepted else { throw SketchError.invalid("The projection conflicts with this sketch's constraints.") }
            current.solution = solved; current.links = links; document.sketchEdgeProjection = current
            document.viewportGeneration = UUID()
        }
    }

    func lookAtSketchProjection(animated: Bool = true) {
        let projections = viewportSketchProjections, points = projections.flatMap(\.extentPoints)
        guard let first = points.first, let projection = projections.first else { return }
        lookAt(normal: projection.frame.normal, fitting: (points.reduce(first, simd_min), points.reduce(first, simd_max)), animated: animated)
    }

    func applySketchProjection() {
        guard !isWorking, let projection = sketchEdgeProjection, !projection.links.isEmpty,
              let result = projection.solution, var session = sketch else { return }
        sketchHistory.record(session, gesture: nil)
        session.projectedEdges = SketchBoundaryProjection.merging(projection.links, into: session.projectedEdges,
                                                                   replacing: projection.replacementIDs)
        session.draft = result.sketch
        let ids = Set(projection.projectedEntities)
        session.worldProjectedEdgeIDs.formUnion(ids)
        if !projection.replacing {
            for index in session.draft.entities.indices where ids.contains(session.draft.entities[index].id) {
                session.draft.entities[index].construction = projection.construction
            }
        }
        session.status = result.status; session.degreesOfFreedom = result.degreesOfFreedom
        sketch = session; sketchTools.choose(.select)
        sketchTools.replaceSelection(projection.projectedEntities.map { SketchRef($0, .entity) })
        sketchEditFeedback = SketchEditFeedback(); profileIssues = []
        cancelSketchProjection()
    }

    func cancelSketchProjection() {
        guard let projection = sketchEdgeProjection else { return }
        if isWorking { cancelLoad() }
        stopCameraTurn(); cancelProjectionTransition()
        camera = projection.returnCamera; sketchEdgeProjection = nil
        inspectingSolidDuringSketch = false; error = nil; viewportGeneration = UUID()
    }

    func makeSketchProjectionIndependent(_ entity: CADID) {
        makeSketchProjectionsIndependent([entity])
    }

    func makeSketchProjectionsIndependent(_ ids: Set<CADID>) {
        guard let sketch, !ids.isEmpty, ids.isSubset(of: sketch.projectedEntities) else { return }
        enqueueSketchEdit(SketchEdit(unlinkProjections: ids) { draft, _ in
            for id in ids { SketchProjection.makeIndependent(id, in: &draft) }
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
        switch sketchSubEditor { case nil, .projection: false; default: true }
    }

    var sketchGeometryPreview: SketchGeometryPreview? {
        switch sketchSubEditor {
        case .mirror(let d): d.preview; case .outline(let d): d.preview; case .fillet(let d): d.review?.preview
        case .paste(let d): d.preview; case .move(let d): d.presentedPreview; case .pattern(let d): d.preview
        case .relation(let d): sketchRelationIsCurrent ? d.preview : nil
        case .resizeRectangle(let d): sketchRectangleResizeIsCurrent ? d.preview : nil
        case .closingEdge(let d): isCurrentClosingEdge(d) ? d.preview : nil
        default: nil
        }
    }

    private func cancelSketchPreviewSubEditor() {
        cancelAutomaticSketchPreview()
        returnFromSketchSolidPreview()
        if isWorking && isPreviewing { cancelLoad() }
        sketchSubEditor = nil; error = nil
    }

    var sketchPreviewIsQueued: Bool { queuedSketchPreview != nil }
    var canChangeAutomaticSketchPreviewInputs: Bool {
        (showsSketchCanvas || isShowingSketchSolidPreview) && !fileFinalizing && !saving && !isExporting && !commandSearch
            && (!isWorking || automaticSketchPreviewRequest != nil)
    }

    var isShowingSketchSolidPreview: Bool { sketchSolidPreviewReturnCamera != nil }
    var canShowSketchSolidPreview: Bool {
        canChangeAutomaticSketchPreviewInputs && sketchGeometryPreview?.rebuiltBodies?.isEmpty == false
    }
    var sketchSolidPreviewIsCurrent: Bool {
        guard let preview = sketchGeometryPreview, sketchPreviewMatchesDocument(preview) else { return false }
        return switch sketchSubEditor {
        case .outline(let outline): outline.previewIsCurrent
        case .mirror(let mirror): mirror.previewIsCurrent
        case .pattern(let pattern): pattern.previewIsCurrent && !pattern.pickingCenter
        case .relation: sketchRelationIsCurrent
        case .resizeRectangle(let resize): sketchRectangleResizeIsCurrent && resize.previewIsCurrent
        case .closingEdge: sketchClosingEdgeReady
        default: false
        }
    }

    func toggleSketchSolidPreview() {
        if isShowingSketchSolidPreview { returnFromSketchSolidPreview(); return }
        guard canShowSketchSolidPreview, let bodies = sketchGeometryPreview?.rebuiltBodies else { return }
        stopCameraAnimations()
        sketchSolidPreviewReturnCamera = camera
        var bounds = ViewBounds()
        for body in bodies { bounds.include(body.scene.properties) }
        camera.angles = Camera.Orientation.isometric.angles
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        inspectingSolidDuringSketch = true; viewportGeneration = UUID()
    }

    private func returnFromSketchSolidPreview() {
        guard let previous = sketchSolidPreviewReturnCamera else { return }
        stopCameraAnimations()
        sketchSolidPreviewReturnCamera = nil; inspectingSolidDuringSketch = false
        camera = previous; viewportGeneration = UUID()
    }

    private func redrawSketchSolidPreview() {
        guard isShowingSketchSolidPreview else { return }
        if sketchGeometryPreview?.rebuiltBodies?.isEmpty == false { viewportGeneration = UUID() }
        else { returnFromSketchSolidPreview() }
    }

    private var readyAutomaticSketchPreview: UUID? {
        switch sketchSubEditor {
        case .outline(let outline) where canPreviewSketchOutline: outline.id
        case .mirror(let mirror) where canPreviewSketchMirror: mirror.id
        case .pattern(let pattern) where canPreviewSketchPattern: pattern.id
        case .relation(let relation) where canPreviewSketchRelation: relation.id
        case .resizeRectangle(let resize) where canPreviewSketchRectangleResize: resize.id
        default: nil
        }
    }

    private func scheduleAutomaticSketchPreview() {
        cancelAutomaticSketchPreview()
        if isShowingSketchSolidPreview && sketchGeometryPreview?.rebuiltBodies?.isEmpty != false { returnFromSketchSolidPreview() }
        guard let editor = readyAutomaticSketchPreview else { return }
        queuedSketchPreview = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            queuedSketchPreview = nil
            guard readyAutomaticSketchPreview == editor else { return }
            switch sketchSubEditor {
            case .outline: previewSketchOutline()
            case .mirror: previewSketchMirror()
            case .pattern: previewSketchPattern()
            case .relation: previewSketchRelation()
            case .resizeRectangle: previewSketchRectangleResize()
            default: break
            }
        }
    }

    private func retireAutomaticSketchPreview() {
        if let queuedSketchPreview { queuedSketchPreview.cancel(); self.queuedSketchPreview = nil }
        automaticSketchPreviewDeadline?.cancel(); automaticSketchPreviewDeadline = nil
        automaticSketchPreviewRequest = nil
    }

    private func cancelAutomaticSketchPreview() {
        if automaticSketchPreviewRequest != nil { cancelLoad(keepingPreview: true) }
        else if queuedSketchPreview != nil { retireAutomaticSketchPreview() }
    }

    private func runAutomaticSketchPreview(_ action: @escaping (SceneDocument) async throws -> Void) {
        let request = UUID(), timeout = automaticSketchPreviewTimeout
        run(previewing: true, then: { document in
            if document.automaticSketchPreviewRequest == request { document.retireAutomaticSketchPreview() }
        }, action)
        automaticSketchPreviewRequest = request
        automaticSketchPreviewDeadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, automaticSketchPreviewRequest == request else { return }
            cancelLoad(keepingPreview: true)
            error = "The sketch preview timed out. Choose Preview to retry."
        }
    }

    static let stagedSketchRelationKinds: Set<SketchConstraint.Kind> = [
        .coincident, .horizontal, .vertical, .parallel, .perpendicular, .tangent
    ]

    private var sketchRelationScope: SketchRelationDraft.Scope {
        let manifest = part.package.manifest
        return .init(documentID: manifest.documentId, documentRevision: manifest.revision, evaluation: part.evaluationID,
                     canvas: sketchCanvasGeneration, selection: sketchTools.selectionRevision)
    }

    private var eligibleSketchRelations: [SketchConstraint.Kind: [SketchDraft.ConstraintChoice]] {
        guard canBeginSketchPreviewCommand, !saving, !isExporting, let sketch, sketch.enabled,
              sketchEdgeProjection == nil, sketchTools.marquee == nil else { return [:] }
        let selection = sketchTools.selection
        guard (1...32).contains(selection.count), Set(selection).count == selection.count else { return [:] }
        let projected = sketch.projectedEntities
        func hasEditableCurve(_ choice: SketchDraft.ConstraintChoice) -> Bool {
            choice.references.contains { $0.entityId.map { !projected.contains($0) } == true }
        }
        var result: [SketchConstraint.Kind: [SketchDraft.ConstraintChoice]] = [:]
        for choice in sketch.draft.constraintChoices(for: selection)
            where Self.stagedSketchRelationKinds.contains(choice.kind) && hasEditableCurve(choice) {
            result[choice.kind] = [choice]
        }
        if selection.count > 1 {
            let individual = selection.map { sketch.draft.constraintChoices(for: [$0]) }
            for kind in [SketchConstraint.Kind.horizontal, .vertical] {
                let choices = individual.compactMap { $0.first { $0.kind == kind && hasEditableCurve($0) } }
                if choices.count == selection.count { result[kind] = choices }
            }
        }
        return result
    }

    var sketchRelationChoices: [SketchConstraint.Kind] {
        let eligible = eligibleSketchRelations
        return SketchConstraint.Kind.allCases.filter { eligible[$0] != nil }
    }

    func beginSketchRelation(_ kind: SketchConstraint.Kind) {
        guard !commandSearch, let choices = eligibleSketchRelations[kind], let sketch else { return }
        guard sketch.draft.entities.count <= 512 else {
            error = "Relation preview supports sketches with up to 512 entities."
            return
        }
        sketchTools.choose(.select)
        let constraints = choices.map { SketchConstraint(kind, $0.references, $0.currentValue) }
        sketchSubEditor = .relation(.init(kind: kind, constraints: constraints, scope: sketchRelationScope))
        error = nil; scheduleAutomaticSketchPreview()
    }

    var sketchRelationIsCurrent: Bool { sketchRelation?.scope == sketchRelationScope }
    var canPreviewSketchRelation: Bool { sketchRelationIsCurrent && canChangeAutomaticSketchPreviewInputs }
    var canApplySketchRelation: Bool { sketchRelationIsCurrent && canApplySketchGeometry(sketchRelation?.preview) }

    func previewSketchRelation() {
        guard canPreviewSketchRelation, let relation = sketchRelation, let source = sketch else { return }
        runAutomaticSketchPreview { document in
            let baseline = try await document.runSketchSolver(source.draft)
            guard baseline.status.accepted else {
                throw SketchError.invalid("Repair the existing sketch constraints first. \(baseline.status.rawValue).")
            }
            var proposed = source
            proposed.draft = baseline.sketch; proposed.draft.constraints += relation.constraints
            let selected = Set(relation.constraints.flatMap(\.refs).compactMap(\.entityId))
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: selected, created: [],
                                                                                 action: relation.kind.title.lowercased() + " relation")
            let before = baseline.sketch, after = preview.session.draft
            try await document.runDetached { try Self.validateSketchProfiles(before: before, after: after, action: "relation") }
            try document.validateSketchBodyPreview(preview, candidate: candidate, action: "relation")
            try Task.checkCancellation()
            guard var current = document.sketchRelation, current.id == relation.id, document.sketchRelationIsCurrent else { return }
            current.preview = preview; document.sketchSubEditor = .relation(current); document.redrawSketchSolidPreview()
        }
    }

    nonisolated static func validateSketchProfiles(before: SketchDraft, after: SketchDraft, action: String) throws {
        let contours = Set(ProfileContour.closed(in: before).map { Set($0.entities) })
        let updated = Set(ProfileContour.closed(in: after).map { Set($0.entities) })
        guard contours.isSubset(of: updated) else { throw SketchError.invalid("This \(action) opens an existing closed contour.") }
        guard let regions = try? SketchRegions.find(in: before), !regions.isEmpty else { return }
        try Task.checkCancellation()
        let afterRegions: Set<SketchRegionReference>
        do { afterRegions = Set(try SketchRegions.find(in: after).map(\.reference)) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("This \(action) makes an existing closed region unusable. \(error.localizedDescription)") }
        guard Set(regions.map(\.reference)).isSubset(of: afterRegions) else {
            throw SketchError.invalid("This \(action) removes an existing closed region.")
        }
    }

    func applySketchRelation() {
        guard canApplySketchRelation, let relation = sketchRelation else { return }
        applySketchGeometry(relation.preview, keepingSelection: true)
        if let constraint = relation.constraints.first { sketchTools.focus(constraint.id) }
    }

    func cancelSketchRelation() { if sketchRelation != nil { cancelSketchPreviewSubEditor() } }

    var canBeginSketchRectangleResize: Bool {
        guard canBeginSketchPreviewCommand, !saving, !isExporting, sketchTools.marquee == nil,
              sketchProjectionVisit == nil, let sketch, sketch.enabled else { return false }
        return (4...512).contains(sketch.draft.entities.count)
    }

    func beginSketchRectangleResize() {
        guard canBeginSketchRectangleResize, !commandSearch, let sketch else { return }
        do {
            guard sketch.status?.accepted == true else { throw SketchError.invalid("Repair the sketch constraints before resizing a rectangle.") }
            let rectangle = try SketchRectangleResize.find(in: sketch.draft, selection: sketchTools.selection)
            sketchTools.choose(.select)
            sketchSubEditor = .resizeRectangle(.init(rectangle: rectangle, scope: sketchRelationScope, unit: unit))
            error = nil
        } catch { report(error) }
    }

    var sketchRectangleResizeIsCurrent: Bool {
        sketchRectangleResize?.scope == sketchRelationScope
    }

    var canPreviewSketchRectangleResize: Bool {
        sketchRectangleResizeIsCurrent && canChangeAutomaticSketchPreviewInputs
    }

    var canApplySketchRectangleResize: Bool {
        sketchRectangleResizeIsCurrent && canChangeAutomaticSketchPreviewInputs
            && sketchRectangleResize?.previewIsCurrent == true && canApplySketchGeometry(sketchRectangleResize?.preview)
    }

    func updateSketchRectangleResize(width: String? = nil, height: String? = nil) {
        guard canPreviewSketchRectangleResize, var resize = sketchRectangleResize else { return }
        let newWidth = width ?? resize.width, newHeight = height ?? resize.height
        guard newWidth != resize.width || newHeight != resize.height else { return }
        resize.width = newWidth; resize.height = newHeight; resize.inputRevision = UUID()
        resize.previewIsCurrent = false; sketchSubEditor = .resizeRectangle(resize)
        error = nil; scheduleAutomaticSketchPreview()
    }

    func previewSketchRectangleResize() {
        guard canPreviewSketchRectangleResize, let resize = sketchRectangleResize, let source = sketch else { return }
        runAutomaticSketchPreview { document in
            let size = resize.rectangle, baseline = source.draft
            let change = try SketchRectangleChange(rectangle: size, requested: resize.requestedSize())
            let updated = try await document.runDetached {
                try change.apply(to: baseline, projected: source.projectedEntities, formulas: source.dimensionFormulas)
            }
            var proposed = source
            proposed.draft = updated.draft
            for id in updated.changedLengths { proposed.dimensionFormulas.removeValue(forKey: .scalar(id)) }
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: size.edgeIDs, created: [],
                                                                                 action: "rectangle resize")
            let solved = preview.session.draft
            try await document.runDetached { try change.validate(before: baseline, after: solved) }
            try document.validateSketchBodyPreview(preview, candidate: candidate, action: "rectangle resize")
            try Task.checkCancellation()
            guard var current = document.sketchRectangleResize, current.id == resize.id,
                  current.inputRevision == resize.inputRevision, document.sketchRectangleResizeIsCurrent else { return }
            current.preview = preview; current.previewIsCurrent = true
            document.sketchSubEditor = .resizeRectangle(current); document.redrawSketchSolidPreview()
        }
    }

    func applySketchRectangleResize() {
        if canApplySketchRectangleResize { applySketchGeometry(sketchRectangleResize?.preview, keepingSelection: true) }
    }

    func cancelSketchRectangleResize() { if sketchRectangleResize != nil { cancelSketchPreviewSubEditor() } }

    private func validateSketchBodyPreview(_ preview: SketchGeometryPreview, candidate: PartHistory.Candidate, action: String) throws {
        try Self.validateSketchBodies(before: part, after: candidate.result, rebuilt: preview.rebuiltBodies, action: action)
    }

    static func validateSketchBodies(before part: PartEvaluation, after result: PartEvaluation,
                                     rebuilt: [EvaluatedBody]?, action: String) throws {
        guard Set(result.active.keys) == Set(part.active.keys), rebuilt?.allSatisfy({ body in
            let properties = body.scene.properties
            return properties.solidCount == 1 && properties.volume.isFinite && properties.volume > 0
                && (0..<3).allSatisfy { properties.minimum[$0].isFinite && properties.maximum[$0].isFinite }
        }) == true else {
            throw SketchError.invalid("The \(action) did not preserve a valid set of solid bodies.")
        }
        let before = part.assembly, after = result.assembly
        for (old, new) in [(before.diagnostics, after.diagnostics), (before.fittedDiagnostics, after.fittedDiagnostics),
                           (before.screwDriveDiagnostics, after.screwDriveDiagnostics)] {
            if let issue = new.first(where: { old[$0.key] != $0.value })?.value { throw SketchError.invalid(issue) }
        }
    }

    private var closingEdgeDraft: ClosingEdgeDraft? {
        if case .closingEdge(let draft) = sketchSubEditor { draft } else { nil }
    }

    private func isCurrentClosingEdge(_ draft: ClosingEdgeDraft) -> Bool {
        draft.canvas == sketchCanvasGeneration && draft.evaluation == part.evaluationID && sketch != nil
    }

    var isReviewingSketchClosingEdge: Bool { closingEdgeDraft != nil }

    var sketchClosingEdgeProposal: SketchClosingEdgeProposal? {
        if let draft = closingEdgeDraft { return isCurrentClosingEdge(draft) ? draft.proposal : nil }
        guard canBeginSketchPreviewCommand, !saving, !isExporting, !commandSearch, sketchProjectionVisit == nil,
              sketchTools.tool == .select, sketchTools.marquee == nil, sketchEditFeedback.summary == nil,
              let sketch, sketch.enabled, sketch.status?.accepted == true else { return nil }
        if let cached = closingEdgeProposalCache, cached.canvas == sketchCanvasGeneration { return cached.proposal }
        let proposal = sketch.draft.closingEdgeProposal()
        closingEdgeProposalCache = (sketchCanvasGeneration, proposal)
        return proposal
    }

    var isPreparingSketchClosingEdge: Bool { isReviewingSketchClosingEdge && isWorking }

    var sketchClosingEdgeReady: Bool {
        guard let draft = closingEdgeDraft, isCurrentClosingEdge(draft), !saving, !isExporting, !commandSearch else { return false }
        return canApplySketchGeometry(draft.preview)
    }

    func previewSketchClosingEdge() {
        guard let source = sketch, let proposal = sketchClosingEdgeProposal, !isWorking,
              !saving, !isExporting, !fileFinalizing, !commandSearch, closingEdgeDraft?.preview == nil else { return }
        let draft = closingEdgeDraft ?? ClosingEdgeDraft(canvas: sketchCanvasGeneration, evaluation: part.evaluationID,
                                                        proposal: proposal, previousError: error)
        sketchSubEditor = .closingEdge(draft)
        runAutomaticSketchPreview { document in
            let original = source.draft
            let changed = try await document.runDetached { try original.addingClosingEdge(proposal) }
            var proposed = source
            proposed.draft = changed
            let originalIDs = Set(original.entities.map(\.id))
            let added = changed.entities.filter { !originalIDs.contains($0.id) }
            guard added.count == 1, let edge = added.first else {
                throw SketchError.invalid("The repair must add exactly one closing edge.")
            }
            let ends = Set([proposal.first.entityId, proposal.second.entityId].compactMap { $0 })
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: ends, created: [edge.id],
                                                                                action: "closing edge")
            let solved = preview.session.draft
            try await document.runDetached { try solved.validateClosedProfile() }
            for feature in document.part.package.manifest.features
                where document.part.invalidProfile(for: feature.id)?.sketch == source.id {
                guard candidate.result.states[feature.id] == .valid else {
                    let detail = candidate.result.states[feature.id]?.message ?? "The solid is still unavailable."
                    throw SketchError.invalid("\(feature.name) — \(detail)")
                }
            }
            if preview.rebuiltBodies?.isEmpty != false {
                try await solved.validateClosingSolid(using: document.geometry)
            }
            try Task.checkCancellation()
            guard var current = document.closingEdgeDraft, current.id == draft.id, document.isCurrentClosingEdge(current) else { return }
            current.preview = preview
            document.sketchSubEditor = .closingEdge(current)
        }
    }

    func applySketchClosingEdge() {
        guard sketchClosingEdgeReady else { return }
        applySketchGeometry(closingEdgeDraft?.preview)
    }

    func cancelSketchClosingEdge() {
        guard let draft = closingEdgeDraft else { return }
        cancelSketchPreviewSubEditor()
        if isCurrentClosingEdge(draft) { error = draft.previousError }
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
        error = nil; scheduleAutomaticSketchPreview()
    }

    func chooseSketchMirrorAxis(_ axis: CADID?) {
        guard canChangeAutomaticSketchPreviewInputs, let mirror = sketchMirror, mirror.axis != axis,
              axis.map({ id in sketchMirrorAxes.contains { $0.id == id } }) ?? true else { return }
        sketchMirror?.axis = axis; sketchMirror?.previewIsCurrent = false; error = nil; scheduleAutomaticSketchPreview()
    }

    func setSketchMirrorLinked(_ enabled: Bool) {
        guard canChangeAutomaticSketchPreviewInputs, var mirror = sketchMirror, mirror.editingLink == nil, mirror.linked != enabled else { return }
        mirror.linked = enabled; mirror.previewIsCurrent = false
        if enabled, let axis = mirror.axis, sketch?.draft.linkedCopyEntities.contains(axis) == true { mirror.axis = nil }
        sketchMirror = mirror; error = nil; scheduleAutomaticSketchPreview()
    }

    func editSketchMirror(_ id: CADID) {
        guard canEditSketchMirror, let sketch, let link = sketch.draft.mirrorLinks.first(where: { $0.id == id }) else { return }
        let sources = Set(link.sourceIDs)
        sketchTools.choose(.select)
        sketchTools.replaceSelection(sketch.draft.entities.filter { sources.contains($0.id) }.map(\.wholeReference))
        sketchMirror = .init(selection: Set(link.sourceIDs), axis: link.axisID, linked: true, editingLink: id); error = nil
        scheduleAutomaticSketchPreview()
    }

    var canPreviewSketchMirror: Bool {
        guard let mirror = sketchMirror, let axis = mirror.axis else { return false }
        return canChangeAutomaticSketchPreviewInputs && mirror.selection.contains { $0 != axis }
    }

    func previewSketchMirror() {
        guard canPreviewSketchMirror, let mirror = sketchMirror, let axis = mirror.axis, let source = sketch else { return }
        sketchMirror?.previewIsCurrent = false
        runAutomaticSketchPreview { document in
            let selected = mirror.selection.subtracting([axis])
            var proposed = source
            let outputs: Set<CADID>
            if mirror.linked {
                let draft = source.draft, prior = draft.mirrorLinks.first { $0.id == mirror.editingLink }
                let ids = prior?.sourceIDs ?? draft.entities.map(\.id).filter(selected.contains)
                let link = try SketchMirrorLink(id: mirror.editingLink ?? mirror.linkID, sourceIDs: ids, axisID: axis)
                proposed.draft = try await document.runDetached { try draft.settingSketchMirror(link) }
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
                    from: source.draft, parameters: document.parameterValues,
                    parameterIdentities: document.part.package.manifest.parameterIDsByName)
                outputs = Set(reflected.entityIDs.values)
            }
            try Task.checkCancellation()
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: selected, created: outputs,
                action: "mirror", allowingDownstreamProblems: mirror.linked)
            guard var current = document.sketchMirror, current.id == mirror.id else { return }
            current.preview = preview; current.previewIsCurrent = true; current.downstreamProblems = candidate.downstreamProblems
            document.sketchMirror = current; document.redrawSketchSolidPreview()
        }
    }

    var canApplySketchMirror: Bool {
        canChangeAutomaticSketchPreviewInputs && sketchMirror?.previewIsCurrent == true && canApplySketchGeometry(sketchMirror?.preview)
    }
    func applySketchMirror() { if canApplySketchMirror { applySketchGeometry(sketchMirror?.preview) } }
    func cancelSketchMirror() { if sketchMirror != nil { cancelSketchPreviewSubEditor() } }

    func makeSketchMirrorIndependent(_ id: CADID) {
        editSketch { draft in
            guard let link = draft.mirrorLinks.first(where: { $0.id == id }),
                  link.outputIDs.isSubset(of: Set(draft.entities.map(\.id))) else { return }
            draft.makeSketchMirrorIndependent(id)
        }
    }

    func removeSketchMirror(_ id: CADID) { editSketch { $0 = try $0.removingSketchMirror(id) } }

    func beginSketchDirectGesture(_ kind: SketchDirectTransformKind, at anchor: SketchRef) throws -> SketchDirectGesture? {
        guard canChooseSketchTool, !commandSearch, !saving, !isExporting, !isSolvingSketchDraft, let sketch,
              sketchTools.tool.directTransform == kind else { return nil }
        error = nil
        let plan = try sketch.draft.planDirectTransform(kind, from: anchor,
                                                        excludingProjected: sketch.projectedEntities.union(sketch.linkedEntities))
        let manifest = part.package.manifest
        return SketchDirectGesture(kind: kind, anchor: anchor, plan: plan, canvas: sketchCanvasGeneration,
                                   activation: sketchTools.toolActivation, cancellation: sketchTools.cancellation,
                                   document: manifest.documentId, revision: manifest.revision)
    }

    func sketchDirectGestureIsCurrent(_ gesture: SketchDirectGesture) -> Bool {
        let manifest = part.package.manifest
        return showsSketchCanvas && !hasSketchPreviewCommand && !fileFinalizing && !saving && !isExporting
            && !commandSearch && !isSolvingSketchDraft
            && gesture.canvas == sketchCanvasGeneration && gesture.activation == sketchTools.toolActivation
            && gesture.cancellation == sketchTools.cancellation && gesture.kind == sketchTools.tool.directTransform
            && gesture.document == manifest.documentId && gesture.revision == manifest.revision
    }

    @discardableResult
    func finishSketchDirectGesture(_ gesture: SketchDirectGesture, to target: Point2) -> Bool {
        guard !isWorking, sketchDirectGestureIsCurrent(gesture), let source = sketch else { return false }
        do {
            guard let edit = try gesture.plan.edit(to: target) else { return false }
            var proposed = source; proposed.draft = edit.draft
            let action = gesture.kind == .translate ? "translation" : "deformation"
            run(previewing: true) { document in
                let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: edit.entityIDs,
                                                                                     created: [], action: action)
                let solved = preview.session.draft
                let before = source.draft
                try await document.runDetached {
                    try edit.validate(after: solved)
                    if before.entities.contains(where: { $0.contributesToProfile && $0.curve.kind == .spline }) {
                        try Self.validateSketchProfiles(before: before, after: solved, action: action)
                    }
                }
                guard Set(candidate.result.active.keys) == Set(document.part.active.keys) else {
                    throw SketchError.invalid("The \(action) would change the set of solid bodies.")
                }
                try Task.checkCancellation()
                guard document.sketchDirectGestureIsCurrent(gesture) else { return }
                document.sketchHistory.record(source, gesture: nil)
                document.sketch = preview.session
                document.sketchEditFeedback = SketchEditFeedback()
                document.profileIssues = []
            }
            return true
        } catch { report(error); return false }
    }

    var canBeginSketchMove: Bool {
        canBeginSketchPreviewCommand && sketchTools.tool == .select && sketchTools.marquee == nil && !selectedSketchCurveIDs.isEmpty
    }
    func beginSketchMove() { beginSketchTransform(.translate) }
    func beginSketchRotation() { beginSketchTransform(.rotate) }
    func beginSketchScale() { beginSketchTransform(.scale) }

    private func beginSketchTransform(_ mode: SketchMoveDraft.Mode) {
        guard canBeginSketchMove else { return }
        sketchMove = SketchMoveDraft(selection: selectedSketchCurveIDs, mode: mode)
        error = nil
    }

    func setSketchMoveCoordinate(_ value: String, axis: Int) {
        guard !isWorking, var move = sketchMove, !move.pickingPivot else { return }
        switch axis {
        case 0 where move.x != value: move.x = value
        case 1 where move.y != value: move.y = value
        default: return
        }
        move.previewIsCurrent = false; sketchMove = move; error = nil
    }

    func setSketchTransformAmount(_ value: String) {
        guard !isWorking, var move = sketchMove, move.mode.usesPivot, !move.pickingPivot, move.amount != value else { return }
        move.amount = value; move.previewIsCurrent = false; sketchMove = move; error = nil
    }

    func toggleSketchPivotPicking() {
        guard !isWorking, var move = sketchMove, move.mode.usesPivot else { return }
        move.pickingPivot.toggle(); sketchMove = move; error = nil
    }

    var sketchTransformPivot: Point2? {
        guard let move = sketchMove, move.mode.usesPivot,
              let point = try? move.displacement(unit: unit, parameters: parameterValues),
              sketch?.draft.coordinateSpace.contains(point) == true else { return nil }
        return point
    }

    func setSketchTransformPivot(_ point: Point2) {
        guard !isWorking, var move = sketchMove, move.mode.usesPivot, move.pickingPivot,
              sketch?.draft.coordinateSpace.contains(point) == true else { return }
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...11)).grouping(.never)
        move.x = (point.x / unit.multiplier).formatted(number)
        move.y = (point.y / unit.multiplier).formatted(number)
        move.pickingPivot = false; move.previewIsCurrent = false; sketchMove = move; error = nil
    }

    func previewSketchMove() {
        guard !isWorking, let move = sketchMove, !move.pickingPivot, let source = sketch else { return }
        sketchMove?.previewIsCurrent = false
        run(previewing: true) { document in
            let point = try move.displacement(unit: document.unit, parameters: document.parameterValues)
            let amount = try move.transformAmount(unit: document.unit, parameters: document.parameterValues)
            let draft = source.draft, projected = source.projectedEntities, selection = move.selection, mode = move.mode
            let transform = try await document.runDetached {
                switch mode {
                case .translate: try draft.translating(selection, by: point, excludingProjected: projected)
                case .rotate: try draft.rotating(selection, by: amount, around: point, excludingProjected: projected)
                case .scale: try draft.scaling(selection, by: amount, around: point, excludingProjected: projected)
                }
            }
            try Task.checkCancellation()
            var proposed = source; proposed.draft = transform.draft
            proposed.dimensionFormulas = try transform.transportingSketchFormulas(source.dimensionFormulas, from: draft,
                parameters: document.parameterValues, parameterIdentities: document.part.package.manifest.parameterIDsByName)
            let baseline = document.part
            var (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: transform.moved, created: [], action: move.mode.action)
            preview.selectionAfterApply = move.selection.subtracting(transform.derived)
            guard var current = document.sketchMove, current.id == move.id else { return }
            current.preview = preview; current.previewIsCurrent = true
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
            let current = before[body.id] ?? 0, changed = after[body.id] ?? 0
            guard abs(current - changed) > max(0.000001, max(current, changed) * 1e-9) else { return nil }
            return SketchMoveVolumeChange(id: body.id, name: body.name, current: current, proposed: changed)
        }
    }

    var canApplySketchMove: Bool {
        sketchMove?.previewIsCurrent == true && sketchMove?.pickingPivot == false && canApplySketchGeometry(sketchMove?.preview)
    }
    func applySketchMove() { if canApplySketchMove { applySketchGeometry(sketchMove?.preview) } }
    func cancelSketchMove() { if sketchMove != nil { cancelSketchPreviewSubEditor() } }

    func beginSketchPaste(_ payload: SketchClipboardPayload) {
        guard canPasteSketchCurves else { return }
        guard payload.formatVersion == SketchClipboardPayload.currentVersion, !payload.geometry.entities.isEmpty else {
            report(SketchError.invalid("The clipboard does not contain a supported MacCad sketch.")); return
        }
        sketchTools.choose(.select)
        sketchPaste = SketchPasteDraft(payload: payload, in: part.package.manifest.documentId, unit: unit); error = nil
    }

    func setSketchPasteCoordinate(_ value: String, axis: Int) {
        guard !isWorking, var paste = sketchPaste else { return }
        switch axis {
        case 0 where paste.x != value: paste.x = value
        case 1 where paste.y != value: paste.y = value
        default: return
        }
        paste.placement = nil; paste.preview = nil; sketchPaste = paste; error = nil
    }

    func placeSketchPaste(at point: Point2) {
        guard !isWorking, sketchPaste != nil, let sketch else { return }
        guard sketch.draft.coordinateSpace.contains(point) else {
            report(SketchError.invalid("The paste anchor is outside the sketch coordinate range.")); return
        }
        sketchPaste?.place(at: point, unit: unit); previewSketchPaste(revealIfOffscreen: false)
    }

    func previewSketchPaste() { previewSketchPaste(revealIfOffscreen: true) }

    private func previewSketchPaste(revealIfOffscreen: Bool) {
        guard !isWorking, let paste = sketchPaste, let source = sketch else { return }
        let point: Point2
        do {
            point = try paste.target(unit: unit, parameters: parameterValues)
            guard source.draft.coordinateSpace.contains(point) else {
                throw SketchError.invalid("The paste anchor is outside the sketch coordinate range.")
            }
        } catch { report(error); return }
        sketchPaste?.place(at: point, unit: unit)
        run(previewing: true) { document in
            let usesFormulas = paste.formulasKept && !paste.payload.dimensionFormulas.isEmpty
            let placed = try source.draft.pasting(paste.payload.geometry, at: point, checkingCoincidence: !usesFormulas)
            var proposed = source; proposed.draft = placed.draft
            if usesFormulas {
                let formulas = try paste.payload.formulas(for: placed, in: document.part.package.manifest)
                proposed.dimensionFormulas.merge(formulas) { _, new in new }
            }
            let created = Set(placed.entityIDs.values)
            let (preview, _) = try await document.evaluateSketchGeometry(proposed, source: [], created: created,
                                                                         action: "paste", allowingDownstreamProblems: true)
            if usesFormulas { try preview.session.draft.validatePastedCurves(created) }
            guard var current = document.sketchPaste, current.id == paste.id, current.placement == point else { return }
            let shouldReveal = revealIfOffscreen && !current.hasPreviewed
            current.preview = preview
            current.hasPreviewed = true
            document.sketchPaste = current
            if shouldReveal,
               let bounds = Paper.Bounds(draft: preview.session.draft, selection: preview.session.draft.entities.filter { preview.created.contains($0.id) }.map(\.wholeReference)) {
                document.sketchFitRequest = .reveal(bounds, UUID())
            }
        }
    }

    var canApplySketchPaste: Bool { canApplySketchGeometry(sketchPaste?.preview) }
    func applySketchPaste() { applySketchGeometry(sketchPaste?.preview) }
    func cancelSketchPaste() { if sketchPaste != nil { cancelSketchPreviewSubEditor() } }

    var sketchOutlineOptions: [SketchEntity] {
        guard let draft = sketch?.draft else { return [] }
        let copies = draft.linkedCopyEntities
        return draft.entities.filter { $0.contributesToProfile && $0.curve.kind != .spline && !copies.contains($0.id) }
    }
    var canBeginSketchOutline: Bool { canBeginSketchPreviewCommand && !sketchOutlineOptions.isEmpty }

    func beginSketchOutline() {
        guard canBeginSketchOutline else { return }
        let selected = Set(sketchTools.selection.compactMap(\.entityId)), options = sketchOutlineOptions
        let picked = options.filter { selected.contains($0.id) }
        let boundary = picked.count == 1 ? picked.first?.id : (options.count == 1 ? options.first?.id : nil)
        sketchTools.choose(.select)
        sketchOutline = SketchOutlineDraft(boundary: boundary, distance: Dimensions.format(2, unit: unit)); error = nil
        scheduleAutomaticSketchPreview()
    }

    func editSketchOutline(_ id: CADID) {
        guard canBeginSketchOutline, let sketch, let link = sketch.draft.outlineOffsets.first(where: { $0.id == id }) else { return }
        let distance = sketch.dimensionFormulas[.outlineOffset(id)]?.localized() ?? Dimensions.format(link.distance, unit: unit)
        sketchTools.choose(.select)
        sketchOutline = SketchOutlineDraft(boundary: link.seed, distance: distance, direction: link.outward ? .outward : .inward, editingLink: id)
        error = nil; scheduleAutomaticSketchPreview()
    }

    func setSketchOutlineBoundary(_ boundary: CADID?) {
        guard sketchOutline?.editingLink == nil, boundary.map({ id in sketchOutlineOptions.contains { $0.id == id } }) ?? true,
              sketchOutline?.boundary != boundary else { return }
        changeSketchOutline { $0.boundary = boundary }
    }
    func setSketchOutlineDistance(_ distance: String) { if sketchOutline?.distance != distance { changeSketchOutline { $0.distance = distance } } }
    func setSketchOutlineDirection(_ direction: SketchOutlineDraft.Direction) {
        if sketchOutline?.direction != direction { changeSketchOutline { $0.direction = direction } }
    }
    func setSketchOutlineLinked(_ linked: Bool) {
        if sketchOutline?.editingLink == nil, sketchOutline?.linked != linked { changeSketchOutline { $0.linked = linked } }
    }
    private func changeSketchOutline(_ change: (inout SketchOutlineDraft) -> Void) {
        guard canChangeAutomaticSketchPreviewInputs, var outline = sketchOutline else { return }
        let boundary = outline.boundary
        change(&outline)
        if outline.boundary != boundary { outline.preview = nil }
        outline.previewIsCurrent = false; sketchOutline = outline; error = nil; scheduleAutomaticSketchPreview()
    }
    func cancelSketchOutline() { if sketchOutline != nil { cancelSketchPreviewSubEditor() } }

    var canPreviewSketchOutline: Bool {
        guard let outline = sketchOutline else { return false }
        return canChangeAutomaticSketchPreviewInputs && outline.boundary != nil
            && !outline.distance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func previewSketchOutline() {
        guard canPreviewSketchOutline, let outline = sketchOutline, let boundary = outline.boundary, let source = sketch else { return }
        sketchOutline?.previewIsCurrent = false
        runAutomaticSketchPreview { document in
            let original = source.draft.outlineOffsets.first { $0.id == outline.editingLink }, unit = document.unit
            let input: SketchDimensionInput = if let original, source.dimensionFormulas[.outlineOffset(original.id)] == nil,
                                                 outline.distance == Dimensions.format(original.distance, unit: unit) {
                SketchDimensionInput(value: original.distance)
            } else {
                try SketchDimensionInput(outline.distance, kind: .length, unit: unit, parameters: document.parameterValues)
            }
            let outward = outline.direction == .outward, draft = source.draft
            let editingLink = outline.editingLink, linked = outline.linked, distance = input.value
            let offset = try await document.runDetached {
                if let id = editingLink { return try draft.editingOutlineOffset(id, distance: distance, outward: outward) }
                if linked { return try draft.linkedOffsetOutline(from: boundary, distance: distance, outward: outward) }
                return try draft.offsetOutline(from: boundary, distance: distance, outward: outward)
            }
            var proposed = source; proposed.draft = offset.draft
            if outline.linked {
                guard let id = outline.editingLink ?? offset.draft.outlineOffsets.last?.id else {
                    throw SketchError.invalid("The offset could not be linked to its source.")
                }
                proposed.dimensionFormulas[.outlineOffset(id)] = input.formula
            } else {
                proposed.dimensionFormulas = try offset.dimensionFormulas(copying: source.dimensionFormulas, from: source.draft,
                    distance: input.value, distanceFormula: input.formula, outward: outward, parameters: document.parameterValues,
                    parameterIdentities: document.part.package.manifest.parameterIDsByName)
            }
            let (preview, _) = try await document.evaluateSketchGeometry(proposed, source: offset.sourceIDs, created: offset.copiedIDs, action: "offset")
            guard var current = document.sketchOutline, current.id == outline.id else { return }
            current.preview = preview; current.previewIsCurrent = true
            document.sketchOutline = current; document.redrawSketchSolidPreview()
        }
    }

    var canApplySketchOutline: Bool {
        canChangeAutomaticSketchPreviewInputs && sketchOutline?.previewIsCurrent == true && canApplySketchGeometry(sketchOutline?.preview)
    }
    func applySketchOutline() { if canApplySketchOutline { applySketchGeometry(sketchOutline?.preview) } }

    func makeSketchOutlineIndependent(_ id: CADID) {
        editSketchWithFormulas { draft, formulas in draft.makeOutlineOffsetIndependent(id); formulas[.outlineOffset(id)] = nil }
    }
    func removeSketchOutline(_ id: CADID) {
        if let outputs = sketch?.draft.outlineOffsets.first(where: { $0.id == id })?.outputIDs { deleteSketchCurves(Set(outputs)) }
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
        let selection = selectedSketchCurveIDs, sources = sketch.draft.entities.map(\.id).filter(selection.contains)
        let step = Dimensions.format(15, unit: unit)
        showSketchPattern(.init(linkID: CADID(), sources: sources, editing: false, kind: kind,
                                fields: [.columns: "2", .rows: "2", .columnSpacing: step, .rowSpacing: step, .gridAngle: "0",
                                         .instances: "6", .centerX: "0", .centerY: "0", .sweep: "360"]))
    }

    func editSketchPattern(_ id: CADID) {
        guard canBeginSketchPreviewCommand, let sketch else { return }
        let (kind, sources): (SketchPatternDraft.Kind, [CADID])
        if let link = sketch.draft.rectangularPatterns.first(where: { $0.id == id }) { (kind, sources) = (.rectangular, link.sourceIDs) }
        else if let link = sketch.draft.circularPatterns.first(where: { $0.id == id }) { (kind, sources) = (.circular, link.sourceIDs) }
        else { return }
        let fields = Dictionary(uniqueKeysWithValues: kind.dimensions.compactMap { field -> (SketchPatternDimension, String)? in
            guard let value = field.storedValue(in: sketch.draft, patternID: id) else { return nil }
            return (field, sketch.dimensionFormulas[.pattern(id, field)]?.localized() ?? field.text(value, unit: unit))
        })
        showSketchPattern(.init(linkID: id, sources: sources, editing: true, kind: kind, fields: fields))
    }

    private func showSketchPattern(_ pattern: SketchPatternDraft) {
        let sources = Set(pattern.sources)
        sketchTools.choose(.select)
        sketchTools.replaceSelection(sketch?.draft.entities.filter { sources.contains($0.id) }.map(\.wholeReference) ?? [])
        sketchPattern = pattern; error = nil; scheduleAutomaticSketchPreview()
    }

    func setSketchPatternField(_ field: SketchPatternDimension, text: String) {
        guard canChangeAutomaticSketchPreviewInputs, var pattern = sketchPattern, !pattern.pickingCenter,
              pattern.kind.dimensions.contains(field), pattern.fields[field] != text else { return }
        pattern.fields[field] = text; pattern.previewIsCurrent = false; sketchPattern = pattern; error = nil
        scheduleAutomaticSketchPreview()
    }

    func setSketchPatternKind(_ kind: SketchPatternDraft.Kind) {
        guard canChangeAutomaticSketchPreviewInputs, var pattern = sketchPattern, !pattern.editing, !pattern.pickingCenter, pattern.kind != kind else { return }
        pattern.kind = kind; pattern.pickingCenter = false; pattern.preview = nil
        pattern.previewIsCurrent = false; pattern.downstreamProblems = []; sketchPattern = pattern; error = nil
        scheduleAutomaticSketchPreview()
    }

    func toggleSketchPatternCenterPicking() {
        guard canChangeAutomaticSketchPreviewInputs, var pattern = sketchPattern, pattern.kind == .circular else { return }
        pattern.pickingCenter.toggle(); sketchPattern = pattern; error = nil
        if pattern.pickingCenter { cancelAutomaticSketchPreview(); returnFromSketchSolidPreview() }
        else if !pattern.previewIsCurrent { scheduleAutomaticSketchPreview() }
    }

    func setSketchPatternCenter(_ point: Point2) {
        guard canChangeAutomaticSketchPreviewInputs, var pattern = sketchPattern, pattern.pickingCenter,
              sketch?.draft.coordinateSpace.contains(point) == true else { return }
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...11)).grouping(.never)
        pattern.fields[.centerX] = (point.x / unit.multiplier).formatted(number)
        pattern.fields[.centerY] = (point.y / unit.multiplier).formatted(number)
        pattern.pickingCenter = false; pattern.previewIsCurrent = false; sketchPattern = pattern; error = nil
        scheduleAutomaticSketchPreview()
    }

    var canPreviewSketchPattern: Bool {
        guard let pattern = sketchPattern, !pattern.pickingCenter else { return false }
        return canChangeAutomaticSketchPreviewInputs && pattern.kind.dimensions.allSatisfy {
            !pattern.fields[$0, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func previewSketchPattern() {
        guard canPreviewSketchPattern, let pattern = sketchPattern, let source = sketch else { return }
        sketchPattern?.previewIsCurrent = false
        runAutomaticSketchPreview { document in
            let unit = document.unit, parameters = document.parameterValues
            var proposed = source, values: [SketchPatternDimension: Double] = [:]
            for field in pattern.kind.dimensions {
                let key = SketchDimensionField.pattern(pattern.linkID, field), text = pattern.fields[field, default: ""]
                // Editing the angle after switching units must preserve both original
                // distances and the units and bindings of untouched spacing formulas.
                let formula = source.dimensionFormulas[key]
                let input: SketchDimensionInput = if let value = field.storedValue(in: source.draft, patternID: pattern.linkID),
                                                     text == (formula?.localized() ?? field.text(value, unit: unit)) {
                    .init(value: value, formula: formula)
                } else { try SketchDimensionInput(text, kind: field.parameterKind, unit: unit, parameters: parameters) }
                values[field] = input.value; proposed.dimensionFormulas[key] = input.formula
            }
            let draft = source.draft, kind = pattern.kind, id = pattern.linkID, sources = pattern.sources, resolved = values
            let (placed, outputs): (SketchDraft, Set<CADID>) = try await document.runDetached {
                switch kind {
                case .rectangular:
                    guard let columns = Dimensions.wholeCount(resolved[.columns, default: .nan]),
                          let rows = Dimensions.wholeCount(resolved[.rows, default: .nan]) else {
                        throw SketchError.invalid("Enter whole numbers for columns and rows.")
                    }
                    let link = try SketchRectangularPattern(id: id, sourceIDs: sources, columns: columns, rows: rows,
                        columnSpacing: resolved[.columnSpacing, default: .nan], rowSpacing: resolved[.rowSpacing, default: .nan],
                        angle: resolved[.gridAngle, default: .nan])
                    return (try draft.settingRectangularPattern(link), link.outputIDs)
                case .circular:
                    guard let count = Dimensions.wholeCount(resolved[.instances, default: .nan]) else {
                        throw SketchError.invalid("Enter a whole number of instances.")
                    }
                    let link = try SketchCircularPattern(id: id, sourceIDs: sources, count: count,
                        center: Point2(resolved[.centerX, default: .nan], resolved[.centerY, default: .nan]),
                        sweep: resolved[.sweep, default: .nan])
                    return (try draft.settingCircularPattern(link), link.outputIDs)
                }
            }
            proposed.draft = placed; try Task.checkCancellation()
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: Set(pattern.sources), created: outputs,
                action: "pattern", allowingDownstreamProblems: true)
            guard var current = document.sketchPattern, current.id == pattern.id else { return }
            current.preview = preview; current.previewIsCurrent = true; current.downstreamProblems = candidate.downstreamProblems
            document.sketchPattern = current; document.redrawSketchSolidPreview()
        }
    }

    var canApplySketchPattern: Bool {
        canChangeAutomaticSketchPreviewInputs && sketchPattern?.previewIsCurrent == true
            && sketchPattern?.pickingCenter == false && canApplySketchGeometry(sketchPattern?.preview)
    }
    func applySketchPattern() { if canApplySketchPattern { applySketchGeometry(sketchPattern?.preview) } }
    func cancelSketchPattern() { if sketchPattern != nil { cancelSketchPreviewSubEditor() } }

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
            let rectangular = draft.rectangularPatterns.filter { $0.id != id }, circular = draft.circularPatterns.filter { $0.id != id }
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
        let selected = sketchTools.selection.compactMap(\.entityId), options = sketchFilletOptions.map(\.id)
        let lines: [CADID]
        if kind == .chamfer { var unselected = Set(options); lines = selected.filter { unselected.remove($0) != nil } }
        else { let selection = Set(selected); lines = options.filter(selection.contains) }
        sketchTools.choose(.select)
        sketchFillet = SketchFilletDraft(kind: kind, first: lines.count <= 2 ? lines.first : nil,
                                         second: lines.count == 2 ? lines.last : nil, defaultDistance: Dimensions.format(2, unit: unit))
        error = nil
    }

    func setSketchFilletLine(_ line: CADID?, first: Bool) {
        guard let fillet = sketchFillet, line.map({ id in sketchFilletOptions.contains { $0.id == id } }) ?? true,
              line != (first ? fillet.first : fillet.second) else { return }
        if let line, line == (first ? fillet.second : fillet.first) { return }
        changeSketchFillet { if first { $0.first = line } else { $0.second = line } }
    }

    func pickSketchFilletLine(_ line: CADID) {
        guard let fillet = sketchFillet else { return }
        if fillet.first == line { setSketchFilletLine(nil, first: true) }
        else if fillet.second == line { setSketchFilletLine(nil, first: false) }
        else { setSketchFilletLine(line, first: fillet.first == nil) }
    }

    func setSketchFilletRadius(_ radius: String) {
        if let fillet = sketchFillet, fillet.kind == .fillet, fillet.radius != radius { changeSketchFillet { $0.radius = radius } }
    }

    func setSketchChamferSetbacks(_ value: String, first: Bool) {
        guard let chamfer = sketchFillet, chamfer.kind == .chamfer,
              value != (first ? chamfer.firstSetback : chamfer.secondSetback) else { return }
        changeSketchFillet { if first { $0.firstSetback = value } else { $0.secondSetback = value } }
    }

    func setSketchChamferUsesTwoSetbacks(_ enabled: Bool) {
        guard let chamfer = sketchFillet, chamfer.kind == .chamfer, chamfer.usesTwoSetbacks != enabled else { return }
        changeSketchFillet { $0.usesTwoSetbacks = enabled; if enabled { $0.secondSetback = chamfer.secondSetback } }
    }

    private func changeSketchFillet(_ change: (inout SketchFilletDraft) -> Void) {
        guard !isWorking, var fillet = sketchFillet else { return }
        change(&fillet); fillet.reviewIsCurrent = false
        if fillet.kind == .fillet { fillet.review = nil }
        sketchFillet = fillet; error = nil
    }

    func previewSketchFillet() {
        guard !isWorking, var fillet = sketchFillet, let first = fillet.first, let second = fillet.second, let source = sketch else { return }
        fillet.reviewIsCurrent = false; if fillet.kind == .fillet { fillet.review = nil }
        sketchFillet = fillet
        run(previewing: true) { document in
            let unit = document.unit, parameters = document.parameterValues
            let change: (draft: SketchDraft, created: CADID, removed: [Curve], released: [SketchConstraint], formulas: [(CADID, ParameterFormula?)])
            switch fillet.kind {
            case .fillet:
                let radius = try SketchDimensionInput(fillet.radius, kind: .length, unit: unit, parameters: parameters)
                let corner = try source.draft.filletCorner(between: first, and: second, radius: radius.value)
                change = (corner.draft, corner.arcID, corner.removed, corner.releasedConstraints, [(corner.radiusConstraintID, radius.formula)])
            case .chamfer:
                let setback = try SketchDimensionInput(fillet.firstSetback, kind: .length, unit: unit, parameters: parameters)
                let other = fillet.usesTwoSetbacks ? try SketchDimensionInput(fillet.secondSetback, kind: .length, unit: unit, parameters: parameters) : nil
                let corner = try source.draft.chamferCorner(between: first, and: second, firstSetback: setback.value, secondSetback: other?.value)
                var formulas = [(corner.firstSetbackConstraintID, setback.formula)]
                if let id = corner.secondSetbackConstraintID { formulas.append((id, other?.formula)) }
                change = (corner.draft, corner.bevelID, corner.removed, corner.releasedConstraints, formulas)
            }
            var proposed = source; proposed.draft = change.draft
            let surviving = Set(change.draft.constraints.map(\.id) + change.draft.outlineOffsets.map(\.id)
                                + change.draft.rectangularPatterns.map(\.id) + change.draft.circularPatterns.map(\.id))
            proposed.dimensionFormulas = source.dimensionFormulas.filter { surviving.contains($0.key.constraint) }
            for (id, formula) in change.formulas { proposed.dimensionFormulas[.scalar(id)] = formula }
            let (preview, candidate) = try await document.evaluateSketchGeometry(proposed, source: fillet.lines, created: [change.created],
                action: fillet.kind.rawValue, allowingDownstreamProblems: fillet.kind == .chamfer)
            guard var corner = document.sketchFillet, corner.id == fillet.id else { return }
            corner.review = .init(preview: preview, removed: change.removed, releasedConstraints: change.released,
                                  downstreamProblems: candidate.downstreamProblems)
            corner.reviewIsCurrent = true; document.sketchFillet = corner
        }
    }

    var canApplySketchFillet: Bool { sketchFillet?.previewMatchesInputs == true && canApplySketchGeometry(sketchFillet?.review?.preview) }
    func applySketchFillet() { if canApplySketchFillet { applySketchGeometry(sketchFillet?.review?.preview) } }
    func cancelSketchFillet() { if sketchFillet != nil { cancelSketchPreviewSubEditor() } }

    private func evaluateSketchGeometry(_ session: SketchSession, source: Set<CADID>, created: Set<CADID>, action: String,
                                        allowingDownstreamProblems: Bool = false) async throws -> (SketchGeometryPreview, PartHistory.Candidate) {
        let previous = part, manifest = previous.package.manifest, keepsBodies = automaticSketchPreviewRequest != nil
        let candidate = try await prepareCandidate(for: sketchFeature(session))
        try Task.checkCancellation()
        if !allowingDownstreamProblems, let problem = candidate.downstreamProblems.first {
            throw SketchError.invalid("The \(action) affects \(problem.name). \(problem.state.message ?? "Review its inputs before applying the \(action).")")
        }
        guard let solved = candidate.result.sketches[session.id]?.solution, solved.status.accepted else {
            throw SketchError.invalid("The sketch could not be solved with this \(action).")
        }
        var proposed = session
        proposed.draft = solved.sketch; proposed.status = solved.status; proposed.degreesOfFreedom = solved.degreesOfFreedom
        let rebuiltBodies: [EvaluatedBody]? = if keepsBodies && candidate.downstreamProblems.isEmpty {
            candidate.result.bodies.filter { body in
                let original = previous.active[body.id].flatMap { previous.versions[$0] }
                return candidate.result.upstreamFailures[body.version] == nil && original?.scene.solid !== body.scene.solid
            }.compactMap { candidate.result.assembledBody($0.version) }
        } else { nil }
        return (SketchGeometryPreview(session: proposed, source: source, created: created, documentID: manifest.documentId,
                                      documentRevision: manifest.revision, rebuiltBodies: rebuiltBodies), candidate)
    }

    private func canApplySketchGeometry(_ preview: SketchGeometryPreview?) -> Bool {
        guard !isWorking, !fileFinalizing, let preview else { return false }
        return sketchPreviewMatchesDocument(preview)
    }

    private func sketchPreviewMatchesDocument(_ preview: SketchGeometryPreview) -> Bool {
        let manifest = part.package.manifest
        return preview.session.id == sketch?.id && preview.documentID == manifest.documentId && preview.documentRevision == manifest.revision
    }

    private func applySketchGeometry(_ preview: SketchGeometryPreview?, keepingSelection: Bool = false) {
        guard canApplySketchGeometry(preview), let preview, let sketch else { return }
        let previous = sketchTools.selection
        sketchHistory.record(sketch, gesture: nil)
        self.sketch = preview.session; sketchEditFeedback = SketchEditFeedback(); profileIssues = []
        let selection = preview.selectionAfterApply ?? preview.created
        sketchTools.replaceSelection(keepingSelection ? previous : preview.session.draft.entities.filter { selection.contains($0.id) }.map(\.wholeReference))
        cancelSketchPreviewSubEditor()
    }

    func editSketch(_ change: @escaping (inout SketchDraft) throws -> Void) { editSketchWithFormulas { draft, _ in try change(&draft) } }

    func editSketchWithFormulas(selectAddedProfile: Bool = false,
                                _ change: @escaping (inout SketchDraft, inout [SketchDimensionField: ParameterFormula]) throws -> Void) {
        enqueueSketchEdit(SketchEdit(selectAddedProfile: selectAddedProfile) { draft, formulas in try change(&draft, &formulas); return [] })
    }

    func setSketchPlaneOffset(_ offset: SketchDimensionInput, gesture: UUID? = nil) {
        enqueueSketchEdit(SketchEdit(key: .planeOffset, gesture: gesture, planeOffset: .set(offset)))
    }

    func scrubSketchPlaneOffset(to value: Double, gesture: UUID?) {
        enqueueSketchEdit(SketchEdit(key: .planeOffset, gesture: gesture, planeOffset: .scrub(value)))
    }

    private func placeSketch(at offset: SketchDimensionInput, gesture: UUID? = nil) throws {
        guard var session = sketch, session.planeOffset != offset else { return }
        _ = try session.frame.placed(atSketchOffset: offset.value)
        sketchHistory.record(session, gesture: gesture)
        session.planeOffset = offset; sketch = session
        if inspectingSolidDuringSketch { viewportGeneration = UUID() }
    }

    func trimSketch(_ trim: SketchTrim, releasingConstraints: Bool) {
        enqueueSketchEdit(SketchEdit { draft, _ in try draft.applyTrim(trim, releasingConstraints: releasingConstraints) })
    }

    func stageSketchTrim(_ trim: SketchTrim, from draft: SketchDraft) {
        guard canChooseSketchTool, !isSolvingSketchDraft, sketch?.draft == draft else { return }
        sketchTools.pendingTrim = trim.releasedConstraints.isEmpty ? nil : trim
        if trim.releasedConstraints.isEmpty { trimSketch(trim, releasingConstraints: false) }
    }

    func confirmSketchTrim(_ trim: SketchTrim) {
        guard canChooseSketchTool, !isSolvingSketchDraft, sketchTools.pendingTrim == trim else { return }
        sketchTools.pendingTrim = nil
        trimSketch(trim, releasingConstraints: true)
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
        sketchTools.pendingExtend = try previewSketchExtension(at: reference); error = nil
    }

    func confirmSketchExtension(_ preview: SketchExtend) {
        guard canChooseSketchTool, !isSolvingSketchDraft, sketchTools.pendingExtend == preview else { return }
        extendSketch(preview, releasingConstraints: !preview.releasedConstraints.isEmpty)
    }

    func extendSketch(_ preview: SketchExtend, releasingConstraints: Bool) {
        sketchTools.pendingExtend = nil
        enqueueSketchEdit(SketchEdit { draft, _ in try draft.applyExtend(preview, releasingConstraints: releasingConstraints) })
    }

    func addSketchConstraint(_ choice: SketchDraft.ConstraintChoice, amount: Double?, id: CADID, formula: ParameterFormula? = nil) {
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
        enqueueSketchEdit(SketchEdit(key: .point(point), gesture: gesture, drag: .init(point, to: position, cursorTolerance: cursorTolerance)))
    }

    func replaceSketchConstraint(_ id: CADID, with replacement: SketchConstraint?, scrubbing: Bool, gesture: UUID? = nil) {
        let field = SketchDimensionField.scalar(id)
        if scrubbing, case .scalar(let value) = replacement?.value {
            scrubSketchDimension(field, to: value, gesture: gesture)
            return
        }
        let editedFields: Set<SketchDimensionField> = switch replacement?.value {
        case .scalar: [field]; case .point: [.coordinate(id, 0), .coordinate(id, 1)]; case nil: []
        }
        enqueueSketchEdit(SketchEdit(key: scrubbing ? .dimension(field) : nil, gesture: gesture, dimensionFields: editedFields) { draft, formulas in
            guard let index = draft.constraints.firstIndex(where: { $0.id == id }) else { return [] }
            if let replacement {
                if scrubbing && editedFields.contains(where: { formulas[$0] != nil }) { return [] }
                for field in editedFields { formulas[field] = nil }
                draft.constraints[index] = replacement
            } else { draft.constraints.remove(at: index) }
            return []
        })
    }

    func scrubSketchCoordinate(_ id: CADID, axis: Int, to value: Double, gesture: UUID? = nil) {
        guard (0..<2).contains(axis) else { return }
        scrubSketchDimension(.coordinate(id, axis), to: value, gesture: gesture)
    }

    private func scrubSketchDimension(_ field: SketchDimensionField, to value: Double, gesture: UUID?) {
        enqueueSketchEdit(SketchEdit(key: .dimension(field), gesture: gesture, dimensionFields: [field]) { [weak self] draft, formulas in
            guard let self, let index = draft.constraints.firstIndex(where: { $0.id == field.constraint }) else { return [] }
            let constraint = draft.constraints[index]
            let start = self.sketchHistory.start(of: gesture)
            let startingValue = start?.draft.constraints.first(where: { $0.id == constraint.id })?.value ?? constraint.value

            @MainActor func adjustedValue(from original: Double) throws -> Double {
                guard let current = formulas[field] else { return value }
                let source = start?.dimensionFormulas[field] ?? current
                let initial = SketchDimensionInput(value: original, formula: source)
                let evaluated = try initial.scrubbed(to: value, kind: constraint.kind.dimensionKind, parameters: self.parameterValues,
                                                     namesByID: self.parameterNamesByID, missingByName: self.missingParametersByName)
                formulas[field] = evaluated.formula
                return evaluated.value
            }

            switch (field, startingValue, constraint.value) {
            case (.scalar, .scalar(let original), .scalar):
                draft.constraints[index].value = .scalar(try adjustedValue(from: original))
            case (.coordinate(_, let axis), .point(let original), .point(var point)):
                point[axis] = try adjustedValue(from: original[axis])
                draft.constraints[index].value = .point(point)
            default:
                break
            }
            return []
        })
    }

    private func enqueueSketchEdit(_ edit: SketchEdit) {
        guard sketch != nil, !isWorking, !hasSketchPreviewCommand else { return }
        if let gesture = edit.gesture, canceledSketchGestures.contains(gesture) { return }
        if let key = edit.key, let previous = pendingSketchEdits.last, previous.key == key, previous.gesture == edit.gesture {
            pendingSketchEdits[pendingSketchEdits.count - 1] = edit
        } else { pendingSketchEdits.append(edit) }
        guard solveDraft == nil else { return }
        let revision = sketchRevision
        solveDraft = Task { [weak self] in
            while let self, !Task.isCancelled, self.sketchRevision == revision, !self.pendingSketchEdits.isEmpty {
                let next = self.pendingSketchEdits.removeFirst()
                self.solvingSketchGesture = next.gesture
                await self.solveSketchEdit(next, revision: revision)
            }
            if let self, self.sketchRevision == revision { self.solvingSketchGesture = nil; self.solveDraft = nil }
        }
    }

    @discardableResult
    private func solveSketchEdit(_ edit: SketchEdit, revision: Int) async -> Bool {
        guard sketchRevision == revision, !Task.isCancelled, var session = sketch else { return false }
        if let offset = edit.planeOffset {
            do {
                let input: SketchDimensionInput
                switch offset {
                case .set(let typed): input = typed
                case .scrub(let value):
                    let initial = sketchHistory.start(of: edit.gesture)?.planeOffset ?? session.planeOffset
                    input = try initial.scrubbed(to: value, kind: .length, parameters: parameterValues,
                                                namesByID: parameterNamesByID, missingByName: missingParametersByName)
                }
                try placeSketch(at: input, gesture: edit.gesture)
                error = sketchEditFeedback.summary?.message
                return true
            }
            catch { report(error); return false }
        }
        let old = session.draft
        var proposed = old, formulas = session.dimensionFormulas
        let suggestedJoints: [SketchConstraint]
        do { suggestedJoints = try edit.change(&proposed, &formulas) }
        catch {
            if edit.dimensionFields.isEmpty { report(error) }
            else { rejectSketchEdit(edit, from: old, to: proposed, message: error.localizedDescription) }
            return false
        }
        let remainingEntities = Set(proposed.entities.map(\.id))
        let projections = session.projectedEdges.filter {
            if case .projectedEdge(_, _, let entity) = $0 { !edit.unlinkProjections.contains(entity) && remainingEntities.contains(entity) } else { false }
        }
        let linked = session.projectedEntities.intersection(remainingEntities).subtracting(edit.unlinkProjections)
        if !linked.isEmpty {
            let proposedLinks = proposed.entities.filter { linked.contains($0.id) }
            let originalLinks = old.entities.filter { linked.contains($0.id) }
            guard proposedLinks.elementsEqual(originalLinks, by: { $0.id == $1.id && $0.curve == $1.curve }),
                  proposed.constraints.filter({ $0.anchorsProjectedCurve(in: linked) }) == old.constraints.filter({ $0.anchorsProjectedCurve(in: linked) }) else {
                error = "Replace the projected edge or make it independent before editing its geometry."; return false
            }
        }
        do {
            let solution = try await runSketchSolver(proposed, drag: edit.drag, suggestedJoints: suggestedJoints)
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
                session.draft = solution.sketch; session.projectedEdges = projections; session.dimensionFormulas = formulas
                session.worldProjectedEdgeIDs.formIntersection(session.projectedEntities)
                session.status = solution.status; session.degreesOfFreedom = solution.degreesOfFreedom
                sketch = session
                if edit.selectAddedProfile {
                    let previous = Set(old.entities.map(\.id))
                    sketchTools.replaceSelection(solution.sketch.entities.filter { !$0.construction && !previous.contains($0.id) }.map(\.wholeReference))
                }
                if old.entities.contains(where: { !remainingEntities.contains($0.id) }) {
                    let retained = sketchTools.selection.filter { $0.entityId.map(remainingEntities.contains) != false }
                    if retained != sketchTools.selection { sketchTools.selection = retained }
                    if sketchTools.highlightedReference?.entityId.map(remainingEntities.contains) == false { sketchTools.highlightedReference = nil }
                }
                if let id = sketchTools.focusedConstraint, !solution.sketch.constraints.contains(where: { $0.id == id }) {
                    sketchTools.focusedConstraint = nil
                }
                if let id = sketchTools.highlightedConstraint, !solution.sketch.constraints.contains(where: { $0.id == id }) {
                    sketchTools.highlightedConstraint = nil
                }
                if inspectingSolidDuringSketch && solution.sketch != old { viewportGeneration = UUID() }
                if edit.drag == nil {
                    profileIssues = []
                    var feedback = sketchEditFeedback; feedback.other = nil
                    if !feedback.dimensions.isEmpty {
                        let existing = Set(solution.sketch.constraints.filter { $0.value != nil }.map(\.id))
                        feedback.dimensions = feedback.dimensions.filter { existing.contains($0.key.constraint) && !edit.dimensionFields.contains($0.key) }
                    }
                    sketchEditFeedback = feedback; error = feedback.summary?.message
                }
                return true
            } else if edit.drag == nil {
                rejectSketchEdit(edit, from: old, to: proposed, message: solution.status.rawValue)
            }
        } catch {
            guard sketchRevision == revision, !Task.isCancelled, edit.drag == nil else { return false }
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
                    entities: Set(constraint.refs.compactMap(\.entityId)), message: message)
            }
        }
        sketchEditFeedback = feedback; error = message
    }

    func clearRejectedSketchEdit(for id: CADID, field: SketchDimensionField? = nil) {
        var feedback = sketchEditFeedback
        if let field { guard feedback.dimensions.removeValue(forKey: field) != nil else { return } }
        else {
            guard rejectedSketchEdit?.constraints.contains(id) == true else { return }
            if feedback.other?.constraints.contains(id) == true { feedback.other = nil }
            feedback.dimensions = feedback.dimensions.filter { $0.key.constraint != id }
        }
        sketchEditFeedback = feedback; error = feedback.summary?.message
    }

    func applySketchDimension(_ id: CADID, edit: SketchDimensionEdit) { enqueueSketchEdit(sketchDimensionEdits([id: edit])) }

    private func sketchDimensionEdits(_ edits: [CADID: SketchDimensionEdit]) -> SketchEdit {
        SketchEdit(dimensionFields: Set(edits.flatMap { $0.value.fields(of: $0.key) })) { draft, formulas in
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
            guard remaining.isEmpty else { throw SketchError.invalid("A pending dimension is no longer in this sketch.") }
            return []
        }
    }

    var canFinishSketchAndModel: Bool {
        guard let sketch, sketch.enabled, profileRepair == nil, featureInsertion == nil,
              sketch.draft.entities.contains(where: \.contributesToProfile) else { return false }
        return !part.package.manifest.features.contains { $0.inputs.contains(.profile(sketch.id)) }
    }

    private struct FinishedSketchProfile: Sendable {
        let regions: Result<[SketchRegion], Error>
        let authoredContour: Bool
        let splineContours: [ProfileContour]?

        init(_ draft: SketchDraft) throws {
            let curves = draft.entities.filter(\.contributesToProfile)
            let contours = ProfileContour.closed(in: draft)
            authoredContour = contours.count == 1 && contours[0].entities.count == curves.count
            splineContours = curves.contains { $0.curve.kind == .spline } ? contours : nil
            regions = Result { try SketchRegions.find(in: draft) }
            try Task.checkCancellation()
        }
    }

    func finishSketch(applying edits: [CADID: SketchDimensionEdit] = [:], planeOffset: SketchDimensionInput? = nil,
                      startModeling: Bool = false, editingSourceOf linkedEntity: CADID? = nil) {
        guard let session = sketch, !isWorking, !hasSketchPreviewCommand, sketchProjectionVisit == nil else { return }
        let sourceSketch = linkedEntity.flatMap { sketchProjectionSources(for: session)[$0]?.sketch?.id }
        if linkedEntity != nil, (!canEditSketchProjectionSource || sourceSketch == nil) { return }
        let model = ((startModeling || session.startsNamedPart) && canFinishSketchAndModel) || profileRepair?.command.sketchHandoff != nil
        var finishedProfile: FinishedSketchProfile?
        var editSource = false
        let previous = solveDraft
        run(then: { document in
            if editSource, let sourceSketch {
                document.selectFeature(sourceSketch); document.editSelected()
            } else if let finishedProfile { document.modelFinishedSketch(session.id, profile: finishedProfile) }
        }) { document in
            await previous?.value
            try Task.checkCancellation()
            let edit = document.sketchDimensionEdits(edits), openFeedback = document.sketchEditFeedback
            let otherDriving = document.sketch?.draft.constraints.filter {
                $0.value != nil && openFeedback.other?.constraints.contains($0.id) == true
            }.map(\.id) ?? []
            let blocked = !openFeedback.dimensions.isEmpty || !otherDriving.isEmpty
            let targetsRejection = !edit.dimensionFields.isDisjoint(with: openFeedback.dimensions.keys)
                || !Set(otherDriving).isDisjoint(with: edits.keys)
            if blocked && !targetsRejection { document.error = openFeedback.summary?.message; return }
            if !edit.dimensionFields.isEmpty { guard await document.solveSketchEdit(edit, revision: document.sketchRevision) else { return } }
            guard document.sketchEditFeedback.dimensions.isEmpty else { return }
            if let planeOffset { try document.placeSketch(at: planeOffset) }
            guard let current = document.sketch, current.id == session.id else { return }
            let feature = document.sketchFeature(current)
            if current.startsNamedPart, current.draft.entities.isEmpty, document.matchesSavedSketch(feature) {
                document.closeEditor(); return
            }
            if sourceSketch != nil, document.matchesSavedSketch(feature) {
                document.closeEditor(); editSource = true
                return
            }
            let candidate = try await document.prepareCandidate(for: feature)
            if document.featureInsertion != nil || !candidate.downstreamProblems.isEmpty {
                document.projectionSourceAfterReview = sourceSketch
                document.review(candidate)
                return
            }
            let profile: FinishedSketchProfile?
            if model, let draft = candidate.result.sketches[feature.id]?.solution.sketch {
                let worker = Task.detached(priority: .userInitiated) { try FinishedSketchProfile(draft) }
                profile = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
            } else { profile = nil }
            try Task.checkCancellation()
            try document.accept(candidate, selection: feature.id)
            finishedProfile = profile; editSource = sourceSketch != nil
        }
    }

    private func matchesSavedSketch(_ draft: Feature) -> Bool {
        guard let saved = part.package.manifest.features.first(where: { $0.id == draft.id }),
              case .sketch(let savedParameters) = saved.parameters, let solved = part.sketches[draft.id],
              saved.inputs == draft.inputs, saved.name == draft.name, saved.enabled == draft.enabled,
              saved.expressions.count == draft.expressions.count,
              saved.expressions.allSatisfy(draft.expressions.contains) else { return false }
        let replayed = SketchParameters(frame: savedParameters.usesPlacedFaceSupport ? savedParameters.frame : solved.supportFrame,
                                        draft: solved.solution.sketch,
                                        planeOffset: savedParameters.planeOffset, planeAngle: savedParameters.planeAngle,
                                        pathAngle: savedParameters.pathAngle, pathDistance: savedParameters.pathDistance,
                                        worldProjectedEdgeIDs: savedParameters.worldProjectedEdgeIDs,
                                        usesPlacedFaceSupport: savedParameters.usesPlacedFaceSupport)
        return draft.parameters == .sketch(replayed)
    }

    private func modelFinishedSketch(_ id: CADID, profile: FinishedSketchProfile) {
        let resumed = command.flatMap { $0.profile == id && $0.sketchHandoff != nil ? $0 : nil }
        guard (resumed != nil || (canStartFeature && selectedFeature == id)), !saving, let solved = part.sketches[id],
              let source = part.package.manifest.features.first(where: { $0.id == id }) else { return }
        finishMeasurement()
        let handoff: ModelCommand.SketchHandoff
        if case .face(let support, _)? = source.inputs.first, componentOwner(ofBody: support.bodyId) == componentOwner(ofFeature: id) {
            guard let target = part.active[support.bodyId], authoringVisibleBodyIDs.contains(target.bodyId),
                  isWithinBodyIsolation(target.bodyId) else {
                report(SketchError.invalid("Show the sketch’s supporting body before adding or removing material."))
                return
            }
            handoff = .face(target)
        } else {
            handoff = .plane
        }
        var draft = resumed ?? ModelCommand(kind: .extrude, profile: id, amount: Dimensions.format(8, unit: unit))
            .usingParameters(parameterValues)
        draft.sketchHandoff = handoff
        if let target = draft.sketchHandoffFaceTarget { draft.target = target }
        draft.profileCurveIDs = nil; draft.usesProfileRegion = false; draft.profileRegion = nil
        profileRegionCache = (part.evaluationID, id, profile.regions)
        if let contours = profile.splineContours {
            if !profile.authoredContour {
                let available = Set(contours.flatMap(\.entities))
                draft.profileCurveIDs = contours.count == 1 ? contours[0].entities
                    : (resumed?.profileCurveIDs ?? []).filter(available.contains)
            }
        } else {
            let regions = (try? profile.regions.get()) ?? []
            if regions.count != 1 || !profile.authoredContour {
                draft.usesProfileRegion = true
                if regions.count == 1 {
                    draft.profileRegion = regions[0].reference
                } else if let saved = resumed?.profileRegion, regions.contains(where: { $0.reference == saved }) {
                    draft.profileRegion = saved
                }
            }
        }
        command = draft; viewportGeneration = UUID()
        if draft.usesProfileRegion, draft.profileRegion == nil, !profileRegionOptions.isEmpty {
            beginModelPlacement(.profileRegion)
            commandFraming?.reframed = true
            orient(to: Camera.angles(facing: solved.frame.normal), animated: false)
            var bounds = ViewBounds()
            for sketch in viewportSketches { for point in sketch.extentPoints(in: nil) { bounds.include(point) } }
            camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        } else if !draft.awaitsSketchHandoffChoice {
            previewCommand()
        }
    }

    func setSketchHandoffFaceOperation(_ mode: ExtrudeParameters.Mode) {
        guard let target = command?.sketchHandoffFaceTarget, mode == .join || mode == .cut,
              authoringVisibleBodyIDs.contains(target.bodyId), isWithinBodyIsolation(target.bodyId) else { return }
        changeCommand(livePreview: true) {
            $0.mode = mode
            $0.direction = mode == .cut ? .reverse : .normal
        }
    }

    private func sketchFeature(_ session: SketchSession) -> Feature {
        let fields = session.draft.constraints.flatMap { SketchDimensionField.fields(of: $0) }
            + session.draft.outlineOffsets.map { .outlineOffset($0.id) }
            + sketchPatternDimensions(in: session.draft)
        var expressions = fields.compactMap { field in
            session.dimensionFormulas[field].map { FeatureExpression(field: .sketchDimension(field), formula: $0) }
        }
        if let formula = session.planeOffset.formula { expressions.append(.init(field: .planeOffset, formula: formula)) }
        if let formula = session.planeAngle?.formula { expressions.append(.init(field: .planeAngle, formula: formula)) }
        if let formula = session.pathAngle?.formula { expressions.append(.init(field: .pathAngle, formula: formula)) }
        if let formula = session.pathDistance?.formula { expressions.append(.init(field: .pathDistance, formula: formula)) }
        var parameters = SketchParameters(frame: session.placedFaceAnchor ?? session.frame, draft: session.draft, planeOffset: session.planeOffset.value,
                                          planeAngle: session.planeAngle?.value, pathAngle: session.pathAngle?.value,
                                          pathDistance: session.pathDistance?.value, usesPlacedFaceSupport: session.placedFaceAnchor != nil)
        parameters.worldProjectedEdgeIDs = session.worldProjectedEdgeIDs.intersection(session.projectedEntities)
        return Feature(.sketch(parameters), inputs: session.supports + session.projectedEdges,
                       name: session.name, id: session.id, enabled: session.enabled, expressions: expressions)
    }

    private func sketchPatternDimensions(in draft: SketchDraft) -> [SketchDimensionField] {
        draft.rectangularPatterns.flatMap { link in SketchPatternDimension.rectangularFields.map { .pattern(link.id, $0) } }
            + draft.circularPatterns.flatMap { link in SketchPatternDimension.circularFields.map { .pattern(link.id, $0) } }
    }

    private func reportInputIssue(_ message: String, field: ModelInputError.Field) {
        let issue = ModelInputError(message, fields: field); inputIssue = issue; error = issue.message
    }

    private func beginModelPlacement(_ placement: ModelPlacement, preservingResume: Bool = true, includingAutomatic: Bool = false) {
        retireIntersectingProfileTargetCapture()
        repeatDrag = nil
        let resume = (preservingResume && resumesPreviewAfterPlacement) || (includingAutomatic && automaticPreview)
            || preview != nil || isPreviewing
        _ = stopModelPlacement(); cancelHolePointPlacement()
        if isPreviewing { cancelLoad(keepingPreview: true) }
        viewportGeneration = UUID()
        modelPlacement = placement; resumesPreviewAfterPlacement = resume
    }

    private func commitPlacementChange(_ change: (inout ModelCommand) -> Void) {
        let resumePreview = stopModelPlacement()
        changeCommand(change)
        if resumePreview, !canApplyPreview { previewCommand() }
    }

    private func finishSelectionPlacement(reusing settledCommand: ModelCommand?) {
        guard stopModelPlacement(), let command, !isWorking, confirmation == nil else { return }
        if command == settledCommand, settledPreview != nil {
            previewMatchesInputs = true; error = nil; inputIssue = nil
        } else if !canApplyPreview {
            // Validate even when a required selection was cleared and Preview is disabled.
            automaticPreview = true; requestPreview(command)
        }
    }

    func hasProfileGeometry(_ id: CADID) -> Bool {
        authoringPart.sketches[id]?.solution.sketch.entities.contains(where: \.contributesToProfile) == true
    }

    func canBegin(_ kind: ModelCommand.Kind) -> Bool {
        guard canStartFeature else { return false }
        switch kind {
        case .leadScrew, .fastenerBlank, .sheetMetal, .spurGear, .gearRack, .helicalCoil: return true
        case .matchingNut: return !matchingNutSources().isEmpty
        case .extrude, .revolve: return authoringPart.sketches.keys.contains(where: hasComponentProfile)
        case .loft:
            return authoringPart.sketches.keys.filter(hasComponentProfile).count >= Feature.loftSectionCount.lowerBound
        case .sweep: return authoringPart.sketches.keys.filter(hasComponentProfile).count >= 2
        case .pointPattern:
            return !componentBodies().isEmpty && authoringPart.sketches.keys.contains(where: hasPointPatternLayout)
        case .pathPattern:
            return !componentBodies().isEmpty && authoringPart.sketches.keys.contains {
                hasComponentProfile($0) && !pathPatternCurves(in: $0).isEmpty
            }
        case .cut: return !componentBodies().isEmpty && authoringPart.sketches.keys.contains(where: hasComponentProfile)
        case .hole: return planarSupport.map { belongsToActiveComponent(body: $0.version.bodyId) } == true
            || selectedFeature.map(canDrillSketchPlane) == true
        case .repeatFeature: return !eligibleRepeatSources(limit: 1).isEmpty
        case .thread: return componentBodies().contains { !threadWallChoices(on: $0.version).isEmpty }
        case .boolean: return authoringPart.bodies.count >= 2 && !componentBodies().isEmpty
        case .bodyInstance, .fittedPart:
            return !authoringPart.bodies.isEmpty
        case .chamfer, .fillet, .transform, .bodyScale, .bodyPattern, .bodyMirror, .bodySplit, .draft, .shell:
            return !componentBodies().isEmpty
        }
    }

    func solidOperationSource(for tool: SolidOperationTool) -> SolidOperationDrop.Source? {
        guard canBegin(tool.kind), effectiveStudioSettings == nil else { return nil }
        return .init(tool: tool, documentInstance: ObjectIdentifier(self), generation: viewportGeneration,
                     revision: part.package.manifest.revision)
    }

    func acceptsSolidOperationSource(_ source: SolidOperationDrop.Source) -> Bool {
        source.documentInstance == ObjectIdentifier(self) && source.generation == viewportGeneration
            && source.revision == part.package.manifest.revision && canStartFeature && effectiveStudioSettings == nil
    }

    func canDropSolidOperation(on body: CADID) -> Bool { belongsToActiveComponent(body: body) }

    var solidOperationProfiles: [SolidOperationDrop.Profile] {
        if let solidOperationProfileCache { return solidOperationProfileCache }
        let manifest = authoringPart.package.manifest
        let profiles: [SolidOperationDrop.Profile] = visibleSketches.compactMap { id, owner, sketch, _ in
            guard belongsToActiveComponent(feature: id), authoringPart.sketchVisible(id),
                  let feature = authoringPart.package.manifest.features.first(where: { $0.id == id }),
                  let regions = try? profileRegions(for: id).get(), !regions.isEmpty else { return nil }
            return .init(sketch: id, name: feature.name, frame: viewportFrame(sketch.frame, owner: owner, manifest: manifest), regions: regions)
        }
        solidOperationProfileCache = profiles
        return profiles
    }

    @discardableResult
    func beginSolidOperationDrop(_ source: SolidOperationDrop.Source, on target: SolidOperationDrop.Target) -> Bool {
        guard acceptsSolidOperationSource(source) else { return false }
        switch target {
        case .region(let sketch, let boundary):
            guard source.tool == .extrude, solidOperationProfiles.contains(where: { profile in
                profile.sketch == sketch && profile.regions.contains { $0.reference == boundary }
            }) else { return false }
            beginCommand(source.tool.kind)
            changeCommand {
                $0.profile = sketch
                $0.usesProfileRegion = true
                $0.profileRegion = boundary
            }
        case .edge(let version, let key):
            guard source.tool != .extrude, !key.isEmpty,
                  canDropSolidOperation(on: version.bodyId),
                  let body = visibleGeometry.first(where: { $0.version == version }),
                  body.scene.mesh.edges.contains(where: {
                      $0.role == .feature && body.scene.mesh.edgeReferences[$0.key] == key
                  }) else { return false }
            beginCommand(source.tool.kind)
            changeCommand {
                $0.target = version
                $0.edges = [key]
            }
        }
        guard command?.kind == source.tool.kind else { return false }
        previewCommand()
        return true
    }

    struct ThreadWallRequest: Equatable, Hashable {
        let command: CADID, target: BodyVersion, wall: String, meshID: UUID
    }

    struct ThreadRimChoice: Identifiable {
        let key: String, ordinal: UInt32, center: SIMD3<Double>
        let isInternal: Bool, stockDiameter: Double, availableLength: Double
        var id: String { key }
    }

    private struct ThreadRimState {
        let request: ThreadWallRequest
        let choices: [ThreadRimChoice]
        let issue: String?
    }

    func threadWallChoices(on target: BodyVersion) -> [(ordinal: UInt32, key: String)] {
        guard let mesh = authoringPart.versions[target]?.scene.mesh else { return [] }
        return mesh.cylindricalFaceKeys.sorted().compactMap { ordinal in
            guard let key = mesh.faceReferences[ordinal], key.isProvenanceKey else { return nil }
            return (ordinal, key)
        }
    }

    var threadWallRequest: ThreadWallRequest? {
        guard let command, command.kind == .thread, let target = command.target, let wall = command.threadWall,
              let mesh = authoringPart.versions[target]?.scene.mesh else { return nil }
        return ThreadWallRequest(command: command.id, target: target, wall: mesh.preferredFaceReference(wall), meshID: mesh.id)
    }

    var threadRimChoices: [ThreadRimChoice] { threadRimState?.request == threadWallRequest ? threadRimState?.choices ?? [] : [] }
    var threadRimIssue: String? { threadRimState?.request == threadWallRequest ? threadRimState?.issue : nil }
    var isLoadingThreadRims: Bool { threadWallRequest != nil && threadRimState?.request != threadWallRequest }

    func loadThreadRims(_ request: ThreadWallRequest) async {
        guard threadWallRequest == request, threadRimState?.request != request,
              let body = authoringPart.versions[request.target] else { return }
        let mesh = body.scene.mesh
        let state: ThreadRimState
        do {
            let ordinals = try await geometry.threadRims(body.scene.solid, wall: request.wall)
            var choices: [ThreadRimChoice] = []
            for ordinal in ordinals.sorted() {
                try Task.checkCancellation()
                guard let key = mesh.edgeReferences[ordinal],
                      let edge = mesh.circularEdges.first(where: { $0.key == ordinal }) else { continue }
                let support = try await geometry.threadSupport(body.scene.solid, wall: request.wall, start: key)
                choices.append(.init(key: key, ordinal: ordinal, center: mesh.worldPoint(edge.center),
                                     isInternal: support.isInternal, stockDiameter: support.stockDiameter,
                                     availableLength: support.availableLength))
            }
            state = ThreadRimState(request: request, choices: choices,
                                   issue: choices.isEmpty ? "This wall has no persistent circular start rim." : nil)
        } catch is CancellationError { return }
        catch { state = ThreadRimState(request: request, choices: [], issue: error.localizedDescription) }
        if !Task.isCancelled, threadWallRequest == request { threadRimState = state }
    }

    func canPickThreadReference(_ reference: ModelCommand.ThreadReference) -> Bool {
        guard let command, command.kind == .thread, let target = command.target, confirmation == nil,
              !isWorking || isPreviewing else { return false }
        return reference == .wall ? !threadWallChoices(on: target).isEmpty : !threadRimChoices.isEmpty
    }

    func toggleThreadReferencePicking(_ reference: ModelCommand.ThreadReference) {
        if threadReferencePick == reference {
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if canPickThreadReference(reference) {
            beginModelPlacement(.threadReference(reference))
        }
    }

    func setThreadSize(_ size: HolePreset.Size?) {
        guard command?.kind == .thread else { return }
        changeCommand { $0.setThreadSize(size, unit: unit) }
    }

    func setThreadHand(_ hand: ThreadParameters.Hand) {
        guard command?.kind == .thread else { return }
        changeCommand { $0.threadHand = hand }
    }

    func setThreadEntryRelief(_ enabled: Bool) {
        guard command?.kind == .thread else { return }
        changeCommand { $0.setThreadEntryRelief(enabled, unit: unit) }
    }

    func setThreadReference(_ reference: ModelCommand.ThreadReference, key: String) {
        guard canPickThreadReference(reference), let command, let target = command.target else { return }
        if reference == .wall {
            guard threadWallChoices(on: target).contains(where: { $0.key == key }) else { return }
            if command.threadWall == key { if stopModelPlacement(), !canApplyPreview { previewCommand() }; return }
            _ = stopModelPlacement()
            changeCommand { $0.threadWall = key; $0.threadRim = nil }
        } else if threadRimChoices.contains(where: { $0.key == key }) {
            if command.threadRim == key { if stopModelPlacement(), !canApplyPreview { previewCommand() }; return }
            commitPlacementChange { $0.threadRim = key }
        }
    }

    func axes(in profile: CADID?) -> [SketchEntity] {
        guard let profile else { return [] }
        return authoringPart.sketches[profile]?.solution.sketch.entities.filter {
            if case .line = $0.curve { $0.construction } else { false }
        } ?? []
    }

    struct RevolveAxisEdgeOption: Identifiable { let id: ModelCommand.EdgeSlot; let ordinal: UInt32 }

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
           let ordinal = mesh.edgeOrdinal(for: mesh.preferredEdgeReference(slot.key)) { return "\(name) · Edge \(ordinal)" }
        return "\(name) · Unavailable edge"
    }

    private func revolveAxisLine(on mesh: DisplayMesh, edge: DisplayMesh.Edge, in frame: SketchFrame) -> (start: Point2, end: Point2)? {
        guard edge.isStraight, let first = mesh.edgePoints[edge.points].first, let last = mesh.edgePoints[edge.points].last else { return nil }
        return try? RevolveParameters.referenceAxis(start: mesh.worldPoint(first), end: mesh.worldPoint(last), in: frame)
    }

    private func revolveAxisGuide(for command: ModelCommand, sketch: EvaluatedSketch) -> SketchEntity? {
        let line: (start: Point2, end: Point2)
        switch command.revolveAxisSource {
        case .constructionLine: return axes(in: command.profile).first { $0.id == command.axis }
        case .sketchX, .sketchY:
            let xAxis = command.revolveAxisSource == .sketchX
            let values = commandProfileCurves(from: sketch.solution.sketch, command: command).flatMap { $0.curve.points.map { xAxis ? $0.x : $0.y } }
            let low = min(0, values.min() ?? 0), high = max(0, values.max() ?? 0), margin = max(2, (high - low) * 0.15)
            line = xAxis ? (Point2(low - margin, 0), Point2(high + margin, 0)) : (Point2(0, low - margin), Point2(0, high + margin))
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

    var revolveAxisPickEdges: Set<ModelCommand.EdgeSlot>? {
        guard isPickingRevolveAxisEdge, let command else { return nil }
        return Set(visibleRevolveAxisEdges(for: command))
    }

    var canPickRevolveAxisEdge: Bool {
        guard let command, command.kind == .revolve, command.revolveAxisSource == .referenceEdge,
              confirmation == nil, !isWorking || isPreviewing else { return false }
        return !visibleRevolveAxisEdges(for: command).isEmpty
    }

    private func visibleRevolveAxisEdges(for command: ModelCommand) -> [ModelCommand.EdgeSlot] {
        let visible = authoringVisibleBodyIDs
        // The viewport shows the body versions available at the Revolve, before later features consume them.
        return revolveAxisEdgeOptions(for: command).compactMap { visible.contains($0.id.body.bodyId) ? $0.id : nil }
    }

    private var revolveAxisChoicePicks: [Pick] {
        (revolveAxisPickEdges ?? []).map { Pick(kind: .edge, version: $0.body, key: $0.key) }
    }

    var canFitRevolveAxisChoices: Bool {
        let choices = revolveAxisChoicePicks
        guard !choices.isEmpty else { return false }
        guard let section = solidViewport?.fittingSection else { return true }
        return hasSelectionBounds(in: section, picks: choices)
    }

    func fitRevolveAxisChoices() {
        let choices = revolveAxisChoicePicks
        if !choices.isEmpty { fitSelection(choices) }
    }

    func setRevolveAxisSource(_ source: ModelCommand.RevolveAxisSource) {
        guard command?.kind == .revolve, command?.revolveAxisSource != source, confirmation == nil, !isWorking || isPreviewing else { return }
        if isPickingRevolveAxisEdge, stopModelPlacement() { automaticPreview = true }
        changeCommand { $0.revolveAxisSource = source }
    }

    func toggleRevolveAxisEdgePicking() {
        if isPickingRevolveAxisEdge {
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if canPickRevolveAxisEdge {
            beginModelPlacement(.revolveAxisEdge, includingAutomatic: true)
        }
    }

    func setRevolveAxisEdge(_ version: BodyVersion, key: String) {
        guard let command, command.kind == .revolve, confirmation == nil, !isWorking || isPreviewing else { return }
        let slot = ModelCommand.EdgeSlot(body: version, key: key)
        guard revolveAxisEdgeOptions(for: command).contains(where: { $0.id == slot }) else {
            reportInputIssue("Choose a straight edge in the profile's sketch plane.", field: .axis); return
        }
        let resume = isPickingRevolveAxisEdge && stopModelPlacement()
        error = nil; inputIssue = nil
        changeCommand { $0.revolveAxisSource = .referenceEdge; $0.revolveAxisEdge = slot }
        if resume, !canApplyPreview { previewCommand() }
    }

    func clearRevolveAxisEdge() { if command?.kind == .revolve { changeCommand { $0.revolveAxisEdge = nil } } }

    func canBeginAlignment(_ mode: ModelCommand.TransformMode) -> Bool {
        canBegin(.transform)
            && componentBodies().contains { supportsAlignment(mode, on: $0.scene.mesh) }
            && authoringPart.bodies.filter { supportsAlignment(mode, on: $0.scene.mesh) }.count >= 2
    }
    func beginAlignment(_ mode: ModelCommand.TransformMode) {
        guard canBeginAlignment(mode) else { return }
        let maySuggestTarget = focusedBodies.isEmpty
        beginCommand(.transform)
        changeCommand { draft in
            draft.transformMode = mode
            guard maySuggestTarget else { return }
            let choices = componentBodies(before: draft.id).filter { supportsAlignment(mode, on: $0.scene.mesh) }
            let suggested = choices.first { $0.version == draft.target } ?? choices.first
            if let suggested { draft.target = suggested.version }
        }
    }
    func beginThinExtrude() { if canBegin(.extrude) { beginCommand(.extrude); setUsesThinWall(true) } }
    func beginThinRevolve() { if canBegin(.revolve) { beginCommand(.revolve); setUsesThinWall(true) } }

    func beginSymmetricRevolve() {
        guard canBegin(.revolve) else { return }
        beginCommand(.revolve)
        changeCommand {
            $0.revolveSymmetric = true
            $0.amount = ModelCommand.angleText(.pi / 2)
        }
    }

    func beginTwoSidedRevolve() {
        guard canBegin(.revolve) else { return }
        beginCommand(.revolve)
        setRevolveDirection(.twoSides)
    }

    func leadScrewParameters(for version: BodyVersion) -> LeadScrewParameters? {
        authoringPart.leadScrewParameters(for: version)
    }

    private func matchingNutSources(before featureID: CADID? = nil) -> [EvaluatedBody] {
        let source = authoringPart
        let bodies = featureID.map { source.bodies(before: $0) } ?? source.bodies
        return bodies.filter { source.leadScrewParameters(for: $0.version) != nil }
    }

    func canBeginMatchingNut(from bodyID: CADID) -> Bool {
        guard canStartFeature, let version = authoringPart.active[bodyID] else { return false }
        return leadScrewParameters(for: version) != nil
    }

    func beginMatchingNut(from bodyID: CADID) {
        guard canBeginMatchingNut(from: bodyID) else { return }
        beginCommand(.matchingNut)
        setCommandBody(authoringPart.active[bodyID], for: .target)
    }

    private func eligibleRepeatSources(mode: FeatureRepeatParameters.Mode? = nil, before boundary: CADID? = nil,
                                       limit: Int = .max)
        -> [(feature: Feature, mode: FeatureRepeatParameters.Mode, targets: [BodyVersion])] {
        let source = authoringPart
        let candidates = source.package.manifest.features.prefix { $0.id != boundary }.reversed().lazy.compactMap { feature
            -> (feature: Feature, mode: FeatureRepeatParameters.Mode, targets: [BodyVersion])? in
            guard self.belongsToActiveComponent(feature: feature.id),
                  let candidateMode = feature.repeatSourceMode, mode == nil || mode == candidateMode,
                  let targets = try? source.repeatTargetVersions(source: feature.id, mode: candidateMode, before: boundary) else { return nil }
            return (feature, candidateMode, targets)
        }
        return Array(candidates.prefix(limit))
    }

    func repeatSourceChoices(in command: ModelCommand) -> [Feature] {
        eligibleRepeatSources(mode: command.repeatMode, before: command.id).map(\.feature)
    }

    func canRefreshRepeatStock(for command: ModelCommand) -> Bool {
        guard let source = command.repeatSource,
              let current = try? authoringPart.repeatTargetVersions(source: source, mode: command.repeatMode, before: command.id) else { return false }
        return current != command.repeatTargets
    }

    func canRepeatFeature(_ id: CADID) -> Bool {
        guard canStartFeature, let feature = authoringPart.package.manifest.features.first(where: { $0.id == id }),
              let mode = feature.repeatSourceMode else { return false }
        return (try? authoringPart.repeatTargetVersions(source: id, mode: mode)) != nil
    }

    func beginFeatureRepeat(from id: CADID) {
        guard canRepeatFeature(id) else { return }
        finishMeasurement()
        updateComponentContext(componentOwner(ofFeature: id))
        beginFeatureRepeat(preferring: id)
    }

    private func beginFeatureRepeat(preferring source: CADID? = nil) {
        let choices = eligibleRepeatSources()
        let selected = choices.first { $0.feature.id == (source ?? selectedFeature) }
            ?? choices.first { candidate in focusedBody?.version.featureId == candidate.feature.id }
            ?? (choices.count == 1 ? choices.first : nil)
        let mode = selected?.mode ?? choices.first?.mode ?? .cut
        guard let parameters = try? FeatureRepeatParameters(mode: mode, arrangement: .linearX, count: 3, spacing: 15) else { return }
        var draft = ModelCommand(kind: .repeatFeature, target: selected?.targets.first, amount: "")
        let inputs: [FeatureInput] = selected.map { [.featureSource($0.feature.id)] + $0.targets.map(FeatureInput.target) } ?? []
        draft.loadFeatureRepeat(Feature(.repeatFeature(parameters), inputs: inputs, id: draft.id), unit: unit)
        command = draft.usingParameters(parameterValues)
        error = nil
        viewportGeneration = UUID()
    }

    func setRepeatSource(_ id: CADID?) {
        guard let command, command.kind == .repeatFeature, !fileFinalizing, confirmation == nil,
              !isWorking || isPreviewing else { return }
        let targets: [BodyVersion]
        if let id {
            guard belongsToActiveComponent(feature: id) else { return }
            do {
                targets = try authoringPart.repeatTargetVersions(source: id, mode: command.repeatMode, before: command.id)
            } catch let failure as GeometryFailure {
                let issue = ModelInputError(failure.message, fields: failure.fields.isEmpty ? [.profile] : failure.fields)
                self.error = issue.message
                inputIssue = issue
                return
            } catch {
                reportInputIssue(error.localizedDescription, field: .profile)
                return
            }
        } else { targets = [] }
        changeCommand {
            $0.repeatSource = id
            $0.repeatTargets = targets
            $0.target = targets.first
        }
    }

    func setRepeatMode(_ mode: FeatureRepeatParameters.Mode) {
        guard let command, command.kind == .repeatFeature, command.repeatMode != mode,
              !part.package.manifest.features.contains(where: { $0.id == command.id }) else { return }
        let choices = eligibleRepeatSources(mode: mode, before: command.id)
        let available = choices.count == 1 ? choices.first : nil
        changeCommand {
            $0.repeatMode = mode
            $0.repeatSource = available?.feature.id
            $0.repeatTargets = available?.targets ?? []
            $0.target = available?.targets.first
        }
    }

    func repeatTargetLabel(for version: BodyVersion, in command: ModelCommand) -> String {
        let name = bodyDisplayNames.label(for: version.bodyId, includingVisibility: true)
        return authoringPart.bodies(before: command.id).contains(where: { $0.version == version })
            ? name : "\(name) · Unavailable"
    }

    func repeatSourceFrame(for command: ModelCommand) -> SketchFrame? {
        guard let source = command.repeatSource else { return nil }
        return authoringPart.repeatSourceFrame(source: source, before: command.id)
    }

    var canLookAtRepeatSource: Bool {
        command.flatMap(repeatSourceFrame(for:)) != nil && confirmation == nil
    }

    func lookAtRepeatSource(animated: Bool = true) {
        guard let command, let frame = repeatSourceFrame(for: command), confirmation == nil else { return }
        var bounds = ViewBounds()
        for body in bodiesForFitSelection(picks: []) { bounds.include(body.scene.properties) }
        let extents = bounds.minimum.flatMap { minimum in bounds.maximum.map { (minimum, $0) } }
        var direction = frame.normal
        if let id = command.repeatSource, let original = authoringPart.holeLayoutFrames[id],
           let outward = authoringPart.holeOutwardNormals[id], simd_dot(original.normal, outward) < 0 {
            direction = -direction
        }
        lookAt(normal: direction, fitting: extents, animated: animated)
    }

    private func repeatLayout(for command: ModelCommand) -> SketchPatternLayout? {
        guard confirmation == nil, let id = command.repeatSource, let frame = repeatSourceFrame(for: command),
              let source = authoringPart.package.manifest.features.first(where: { $0.id == id }),
              let parameters = try? command.featureRepeatParameters(unit: unit) else { return nil }
        let entities: [SketchEntity]
        switch source.parameters {
        case .hole(let hole):
            guard let center = authoringPart.repeatHoleSeedCenter(hole, source: source) else { return nil }
            let diameter = switch hole.entrance {
            case .standard: hole.diameter
            case .counterbore(let diameter, _), .countersink(let diameter, _): diameter
            }
            entities = [SketchEntity(.circle(center: center, radius: diameter * 0.5), id: id)]
        case .extrude(let extrusion):
            guard case .profile(let sketchID)? = source.inputs.first, let sketch = authoringPart.sketches[sketchID] else { return nil }
            let selected = extrusion.thinWallThickness == nil ? extrusion.profileCurveIDs.map(Set.init) : nil
            entities = sketch.solution.sketch.entities.filter { $0.contributesToProfile && (selected?.contains($0.id) ?? true) }
        default: return nil
        }
        guard !entities.isEmpty else { return nil }
        let snapPoints: [Point2]
        if !isPickingPatternCenter { snapPoints = [] }
        else if case .sketch(let draft, _, _) = patternCenterPlane { snapPoints = sketchPatternSnapPoints(in: draft) }
        else { snapPoints = [.zero] }
        return SketchPatternLayout(profile: id, frame: frame, entities: entities, pattern: parameters.cutPattern,
                                   snapPoints: snapPoints, maximumVertices: 16_384)
    }

    func repeatArrangementDiagram(for command: ModelCommand) -> RepeatArrangementDiagram? {
        guard command.kind == .repeatFeature, let layout = repeatLayout(for: command) else { return nil }
        return RepeatArrangementDiagram(layout: layout, arrangement: command.repeatArrangement)
    }

    var repeatArrangementDrag: UUID? { repeatDrag?.token }

    func setRepeatPlacementConsent(_ allowed: Bool) {
        guard var command, command.kind == .repeatFeature, command.allowsRepeatLiteralPlacement != allowed else { return }
        // This flag is editor state. The current OCCT preview still matches the same feature inputs.
        command.allowsRepeatLiteralPlacement = allowed
        self.command = command
        if isPickingPatternCenter, !canPickPatternCenter { togglePatternCenterPicking() }
    }

    func canDragRepeatArrangement(_ handle: RepeatArrangementHandle) -> Bool {
        guard let command, command.kind == .repeatFeature, repeatDrag == nil, modelPlacement == nil,
              !isWorking, !fileFinalizing, confirmation == nil, !commandSearch,
              handle.isAvailable(in: command.repeatArrangement), repeatSourceFrame(for: command) != nil else { return false }
        return command.allowsRepeatLiteralPlacement || !command.repeatHandleHasFormula(handle, unit: unit)
    }

    func beginRepeatArrangementDrag(_ handle: RepeatArrangementHandle) -> UUID? {
        guard canDragRepeatArrangement(handle) else { return nil }
        let token = UUID()
        repeatDrag = RepeatArrangementDrag(token: token, evaluation: authoringPart.evaluationID, handle: handle)
        return token
    }

    func finishRepeatArrangementDrag(_ token: UUID, edit: RepeatArrangementEdit?) {
        guard let drag = repeatDrag, drag.token == token else { return }
        repeatDrag = nil
        guard let edit, drag.handle == edit.handle, drag.evaluation == authoringPart.evaluationID,
              canDragRepeatArrangement(edit.handle) else { return }
        changeCommand(livePreview: true) { $0.placeRepeatArrangement(edit, unit: unit) }
    }

    @discardableResult
    func cancelRepeatArrangementDrag(_ token: UUID? = nil) -> Bool {
        guard let drag = repeatDrag, token == nil || token == drag.token else { return false }
        repeatDrag = nil
        return true
    }

    func beginCommand(_ kind: ModelCommand.Kind) {
        guard canBegin(kind) else { return }
        finishMeasurement()
        if kind == .hole { beginHole(); return }
        if kind == .repeatFeature { beginFeatureRepeat(); return }
        if kind == .sheetMetal {
            var draft = ModelCommand(kind: kind, amount: Dimensions.format(1.5, unit: unit), storedAmount: 1.5).usingParameters(parameterValues)
            draft.sheet = SheetMetalDraft(unit: unit)
            command = draft; error = nil; viewportGeneration = UUID(); return
        }
        if kind == .fastenerBlank || kind.usesGearDimensions || kind == .helicalCoil {
            var draft = ModelCommand(kind: kind, amount: "").usingParameters(parameterValues)
            if kind == .spurGear { draft.loadSpurGear(nil, unit: unit) }
            else if kind == .gearRack { draft.loadGearRack(nil, unit: unit) }
            else if kind == .helicalCoil { draft.loadHelicalCoil(nil, unit: unit) }
            else {
                draft.loadFastenerBlank(nil, unit: unit)
                if picks.count == 1, let pick = picks.first, pick.kind == .edge,
                   let body = authoringPart.bodies(before: draft.id).first(where: { $0.version == pick.version }),
                   let key = fastenerSeatKey(pick.key, in: body.scene.mesh) {
                    draft.alignmentFixedReference = .edge(pick.version, key)
                }
            }
            command = draft; error = nil; viewportGeneration = UUID(); return
        }
        if kind == .leadScrew || kind == .matchingNut {
            let screws = kind == .matchingNut ? matchingNutSources() : []
            let selected = focusedBodies.count == 1 ? focusedBodies.first?.version : nil
            let target = screws.first { $0.version == selected || $0.version.featureId == selectedFeature }?.version
                ?? (screws.count == 1 ? screws.first?.version : nil)
            var draft = ModelCommand(kind: kind, target: target, amount: "").usingParameters(parameterValues)
            if kind == .leadScrew { draft.loadLeadScrew(nil, unit: unit) }
            if let target, let screw = leadScrewParameters(for: target) {
                draft.suggestMatchingNutDimensions(for: screw, unit: unit)
            }
            command = draft; error = nil; viewportGeneration = UUID(); return
        }
        let profiles = authoringPart.package.manifest.features.filter {
            kind == .pointPattern ? hasPointPatternLayout($0.id) : hasComponentProfile($0.id)
        }
        if kind == .sweep {
            let focused = componentFocusedBodies
            let target = focused.count > 1 ? nil : focused.first?.version ?? componentVisibleBodies.first?.version
            var draft = ModelCommand(kind: .sweep, target: target, amount: Dimensions.format(1, unit: unit)).usingParameters(parameterValues)
            draft.profile = profiles.last { $0.id == selectedFeature && sweepSectionCenter(for: $0.id) != nil }?.id
                ?? profiles.last { sweepSectionCenter(for: $0.id) != nil }?.id
            let paths = profiles.filter { $0.id != draft.profile && !sweepPathSegments(in: $0.id).isEmpty }
            if case .pathNormal(let path, let segment, _)? = profiles.first(where: { $0.id == draft.profile })?.inputs.first,
               paths.contains(where: { $0.id == path }) {
                draft.sweep.pathSketch = path; updateSweepRoute(&draft, startingAt: segment)
            } else {
                draft.sweep.pathSketch = paths.first { $0.id == selectedFeature }?.id ?? (paths.count == 1 ? paths.first?.id : nil)
                updateSweepRoute(&draft, startingAt: suggestedSweepStart(for: draft))
            }
            command = draft; error = nil; viewportGeneration = UUID(); return
        }
        if kind == .loft {
            let focused = componentFocusedBodies
            let target = focused.count > 1 ? nil : focused.first?.version ?? componentVisibleBodies.first?.version
            var draft = ModelCommand(kind: .loft, target: target, amount: "").usingParameters(parameterValues)
            let sections = profiles.filter { !isLoftRail($0.id) }
            let profiles = sections.count >= 2 ? sections : profiles
            draft.loftProfiles = profiles.suffix(2).map { Optional($0.id) }
            if let selectedFeature, profiles.contains(where: { $0.id == selectedFeature }),
               !draft.loftProfiles.contains(selectedFeature), let last = profiles.last { draft.loftProfiles = [selectedFeature, last.id] }
            command = draft; error = nil; viewportGeneration = UUID(); return
        }
        let eligible = kind == .pathPattern ? profiles.filter { !pathPatternCurves(in: $0.id).isEmpty } : profiles
        let profile = eligible.first { $0.id == selectedFeature } ?? eligible.last { kind != .revolve || !axes(in: $0.id).isEmpty } ?? eligible.last
        let support: BodyVersion? = if profile?.inputs.count == 1, case .face(let version, _) = profile?.inputs.first,
                                       kind.usesProfile, belongsToActiveComponent(body: version.bodyId) {
            authoringPart.active[version.bodyId]
        } else { nil }
        let focused = componentFocusedBodies
        let suggested = focused.first?.version ?? support ?? componentVisibleBodies.first {
            kind != .thread || !threadWallChoices(on: $0.version).isEmpty
        }?.version
        let target = focused.count > 1 ? nil : suggested
        let otherVisible = kind == .boolean ? authoringPart.visibleBodies.filter { $0.id != target?.bodyId } : []
        let tools = otherVisible.count == 1 ? otherVisible.map(\.version) : []
        let splitOffset = kind == .bodySplit ? centeredSplitOffset(target, on: .yz) : nil
        let amount = kind == .revolve ? "360" : kind == .draft ? "1.5" : kind == .bodyScale ? "2"
            : kind.usesSolidPlane ? Dimensions.format(splitOffset ?? 0, unit: unit)
            : Dimensions.format(kind.usesEdges || kind == .shell ? 1 : 8, unit: unit)
        var draft = ModelCommand(kind: kind, profile: profile?.id, target: target, amount: amount, storedAmount: splitOffset,
                                 axis: axes(in: profile?.id).first?.id, booleanTools: tools).usingParameters(parameterValues)
        draft.loadPattern(nil, unit: unit)
        if kind == .pathPattern { draft.pathPatternEntity = pathPatternCurves(in: profile?.id).first?.id }
        if kind == .pointPattern { draft.pointPatternCenters = initialPointPatternCenters(in: profile?.id) }
        if kind == .fittedPart { draft.loadFittedPart(nil, unit: unit) }
        if kind == .bodyScale { draft.transformPivot = .centroid }
        if kind == .thread {
            draft.loadThreadDimensions(nil, unit: unit)
            if let target {
                let walls = threadWallChoices(on: target)
                draft.threadWall = picks.first { pick in
                    pick.kind == .face && pick.version == target && walls.contains { $0.key == pick.key }
                }?.key ?? (walls.count == 1 ? walls.first?.key : nil)
            }
        }
        if kind == .bodyMirror, let face = planarSupport, belongsToActiveComponent(body: face.version.bodyId) {
            draft.solidPlane = .face(face.version, face.key)
        }
        if kind == .shell {
            let selectedOpening = planarSupport.flatMap { face -> String? in
                guard face.version == target, let body = authoringPart.versions[face.version] else { return nil }
                return legacyShellOpeningChoices(for: face.version).isEmpty
                    ? modelPlaneFaceKey(face.key, on: body) : shellOpeningKey(face.key, on: face.version)
            }
            draft.shellOpening = selectedOpening ?? defaultShellOpening(for: target)
            if let target, let mesh = authoringPart.versions[target]?.scene.mesh,
               let picked = picks.first(where: { $0.version == target && $0.kind == .face }),
               let ordinal = mesh.faceOrdinal(for: picked.key),
               mesh.isRoundWall(ordinal) || mesh.requiresThickenFace(ordinal),
               let reference = mesh.faceReferences[ordinal] {
                draft.offsetShell = true
                draft.thickenFace = mesh.requiresThickenFace(ordinal)
                draft.shellOpening = reference
            } else if requiresSealedShell(target) {
                draft.offsetShell = true
                draft.sealedShell = true
            }
        }
        if kind == .bodyPattern {
            draft.patternKind = .rectangular
            if let target, let bounds = authoringPart.versions[target]?.scene.properties {
                let width = bounds.maximum.x - bounds.minimum.x
                draft.columnSpacing = Dimensions.format(min(100_000, width + max(width * 0.15, 1)), unit: unit)
            }
        }
        if kind == .bodyInstance, let target, let bounds = authoringPart.versions[target]?.scene.properties {
            draft.translation = linkedInstanceStartingOffset(for: bounds).map { Dimensions.format($0, unit: unit) }
        }
        if let target {
            if kind == .cut && support == target { draft.direction = .reverse }
            if kind.usesEdges { draft.edges = picks.filter { $0.version == target && $0.kind == .edge && !$0.key.isEmpty }.map(\.key) }
        }
        command = draft; error = nil; viewportGeneration = UUID()
        if kind == .draft, let face = planarSupport, face.version == target { setDraftNeutral(face.key) }
    }

    func setFittedPartFollowsSource(_ follows: Bool) {
        guard let command, command.kind == .fittedPart, follows != command.fittedPartFollowsSource else { return }
        let fixedPlacement: FittedPartPlacement?
        if follows {
            fixedPlacement = nil
        } else {
            guard let pose = authoringPart.fittedPartPlacement(for: command.id) ?? command.target.flatMap({ source in
                authoringPart.versions[source] == nil ? nil : authoringPart.resolvedPlacement(for: source)
            }) else {
                reportInputIssue("Choose an available source body before fixing the fitted part position.", field: .target)
                return
            }
            let component = authoringPart.package.manifest.componentPlacement(activeComponentID).rigidPose
            fixedPlacement = FittedPartPlacement(component.inverse.composed(with: pose))
        }
        changeCommand {
            $0.fittedPartFollowsSource = follows
            $0.fittedPartFixedPlacement = fixedPlacement
        }
    }

    private func linkedInstanceStartingOffset(for bounds: SolidProperties) -> [Double] {
        let limit = SketchCoordinateSpace.worldLimit
        for axis in 0..<3 {
            let size = bounds.maximum[axis] - bounds.minimum[axis]
            let offset = size + max(size * 0.15, 1)
            guard offset <= limit else { continue }
            if bounds.maximum[axis] + offset <= limit || bounds.minimum[axis] - offset >= -limit {
                var offsets = [0.0, 0, 0]
                offsets[axis] = bounds.maximum[axis] + offset <= limit ? offset : -offset
                return offsets
            }
        }
        return [0, 0, 0]
    }

    @Published var localFaceEditor: LocalFaceEdit?
    @Published var meshInspection: MeshInspection?
    @Published var shapeStudyOpen = false
    @Published var sculptEditor: SculptEditorItem?
    @Published var surfaceEditor: SurfaceEdit?
    @Published var spatialEditor: SpatialEdit?
    @Published var wrapEditor: WrapEdit?
    @Published var engravingEditor: Engraving?
    var planarSupport: Pick? {
        guard picks.count == 1, let pick = picks.first, pick.kind == .face, authoringPart.active[pick.version.bodyId] == pick.version,
              authoringPart.versions[pick.version]?.scene.mesh.hasPersistentPlanarFace(for: pick.key) == true else { return nil }
        return pick
    }

    private func modelPlaneFaceKey(_ reference: String, on body: EvaluatedBody) -> String? {
        guard !reference.isEmpty else { return nil }
        let key = body.scene.mesh.preferredFaceReference(reference)
        return body.scene.mesh.hasPersistentPlanarFace(for: key) ? key : nil
    }

    private func requiresSealedShell(_ version: BodyVersion?) -> Bool {
        version.flatMap { authoringPart.versions[$0]?.scene.mesh.hasPersistentPlanarFace } == false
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
        if let command, command.offsetShell, let mesh = authoringPart.versions[version]?.scene.mesh {
            if let cached = offsetShellChoices, cached.mesh == mesh.id, cached.thicken == command.thickenFace { return cached.choices }
            var ordinals = mesh.persistentPlanarFaceOrdinals.sorted() + mesh.cylindricalFaceKeys.sorted()
            ordinals += mesh.conicalFaceKeys.sorted() + mesh.toroidalFaceKeys.sorted()
            if command.thickenFace { ordinals += mesh.sphericalFaceKeys.sorted() + mesh.freeformFaceKeys.sorted() }
            var normals: [UInt32: SIMD3<Double>] = [:]
            let eligible = Set(ordinals)
            for (triangle, ordinal) in mesh.faceKeys.enumerated() where eligible.contains(ordinal) && normals[ordinal] == nil {
                normals[ordinal] = SIMD3<Double>(mesh.vertices[Int(mesh.indices[3 * triangle])].normal)
            }
            let choices = ordinals.compactMap { ordinal -> ShellOpeningChoice? in
                guard let key = mesh.faceReferences[ordinal], let normal = normals[ordinal] else { return nil }
                return ShellOpeningChoice(key: key, label: mesh.shellSurfaceLabel(ordinal), area: nil, normal: normal, depth: 0)
            }
            offsetShellChoices = (mesh.id, command.thickenFace, choices)
            return choices
        }
        if let meshID = authoringPart.versions[version]?.scene.mesh.id,
           let choices = resolvedShellOpenings[meshID] { return choices }
        return legacyShellOpeningChoices(for: version)
    }

    private func resolveShellOpenings() {
        shellOpeningTask?.cancel(); shellOpeningTask = nil
        isCheckingShellOpenings = false; shellOpeningIssue = nil
        guard let command, command.kind == .shell else {
            resolvedShellOpenings.removeAll()
            offsetShellChoices = nil
            return
        }
        guard !command.offsetShell else { return }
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
                isCheckingShellOpenings = false; shellOpeningIssue = error.localizedDescription
            }
            shellOpeningTask = nil; viewportGeneration = UUID()
        }
    }

    private func settleShellOpenings(_ choices: [ShellOpeningChoice]) {
        isCheckingShellOpenings = false
        if let first = choices.first {
            if command?.shellOpening == nil {
                changeCommand { $0.shellOpening = first.key }
            }
        } else {
            shellOpeningIssue = "Choose General Offset for other shapes, or use a prism or tapered blank with intact end caps."
        }
    }

    private func shellOpeningKey(_ reference: String, on version: BodyVersion) -> String? {
        guard let mesh = authoringPart.versions[version]?.scene.mesh else { return nil }
        let key = mesh.preferredFaceReference(reference)
        return shellOpeningChoices(for: version).contains { $0.key == key } ? key : nil
    }

    func shellOpeningLabel(_ reference: String, on version: BodyVersion) -> String {
        guard let mesh = authoringPart.versions[version]?.scene.mesh else { return "Unavailable opening" }
        let key = mesh.preferredFaceReference(reference)
        if let label = shellOpeningChoices(for: version).first(where: { $0.key == key })?.label { return label }
        // The feature inspector also needs surface labels after the Shell editor closes.
        return mesh.faceOrdinal(for: key).map { mesh.shellSurfaceLabel($0) } ?? "Unavailable opening"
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
        guard command?.offsetShell != true else { return nil }
        return shellOpeningView.map { ($0.choice.depth, $0.cavityDepth) }
    }

    var canLookAtShellOpening: Bool { shellOpeningView != nil }
    func lookAtShellOpening(animated: Bool = true) {
        if let o = shellOpeningView { lookAt(normal: o.choice.normal, fitting: (o.stock.minimum, o.stock.maximum), animated: animated) }
    }

    func modelPlaneLabel(_ support: FeatureInput) -> String {
        switch support {
        case .datum(let plane): return plane.rawValue + " datum"
        case .profile(let sketch):
            guard let source = authoringPart.package.manifest.features.first(where: { $0.id == sketch }),
                  case .sketch = source.parameters else {
                return "Missing sketch plane"
            }
            return authoringPart.sketches[sketch] == nil ? "Unavailable · " + source.name : source.name
        case .face(let version, let reference):
            let name = bodyDisplayNames.label(for: version.bodyId)
            guard let body = part.versions[version], let key = modelPlaneFaceKey(reference, on: body),
                  let number = body.scene.mesh.faceOrdinal(for: key) else { return "Unavailable face · \(name)" }
            return "\(name) · Face \(number)"
        default: return "Unavailable plane"
        }
    }

    func sweepEndFaceBodies(for command: ModelCommand) -> [EvaluatedBody] {
        componentBodies(before: command.id).filter(\.scene.mesh.hasPersistentPlanarFace)
    }

    func sweepEndFaceLabel(_ support: FeatureInput?, before feature: CADID) -> String {
        guard case .face(let version, let key)? = support else { return "Select a planar face" }
        guard let body = authoringPart.bodies(before: feature).first(where: { $0.version == version }),
              modelPlaneFaceKey(key, on: body) != nil else { return "Unavailable end face" }
        return modelPlaneLabel(.face(version, key))
    }

    private func beginHole() {
        guard let pick = planarSupport, belongsToActiveComponent(body: pick.version.bodyId),
              let body = part.versions[pick.version] else {
            beginSketchPlaneHole()
            return
        }
        let hit = pick.location.map(part.placementFromComponentLocal(for: pick.version).inverse.point)
        run { document in
            let frame: SketchFrame
            do { frame = try await document.geometry.frame(of: pick.key, on: body.scene.solid) }
            catch let failure as GeometryFailure where failure.kind == .reference {
                throw SketchError.invalid("Select one planar face to place the hole.")
            }
            let location: SIMD3<Double>
            if let hit {
                location = try await document.geometry.closestPoint(to: hit, onPlanarFace: pick.key, of: body.scene.solid)
            } else {
                let (_, centroid) = try await document.geometry.measure(body.scene.solid, key: pick.key, kind: .area)
                if try await document.geometry.contains(centroid, onPlanarFace: pick.key, of: body.scene.solid) { location = centroid }
                else {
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

    private func isSketchHoleLayout(_ id: CADID, in evaluation: PartEvaluation) -> Bool {
        evaluation.sketches[id]?.solution.sketch.entities.contains { HoleParameters.sketchCenter(in: $0.curve) != nil } == true
    }

    var canBeginSketchPlaneHole: Bool {
        guard canStartFeature, !componentBodies().isEmpty else { return false }
        return authoringPart.package.manifest.features.contains {
            belongsToActiveComponent(feature: $0.id) && isSketchHoleLayout($0.id, in: authoringPart)
        }
    }

    func canDrillSketchPlane(_ id: CADID) -> Bool {
        canStartFeature && belongsToActiveComponent(feature: id) && !componentBodies().isEmpty && isSketchHoleLayout(id, in: authoringPart)
    }

    func beginSketchPlaneHole(from preferred: CADID? = nil) {
        guard canBeginSketchPlaneHole else { return }
        if let preferred, !canDrillSketchPlane(preferred) { return }
        let model = authoringPart
        let layout = (preferred ?? selectedFeature).flatMap { canDrillSketchPlane($0) ? $0 : nil }
            ?? model.package.manifest.features.last(where: { canDrillSketchPlane($0.id) })?.id
        guard let layout, let solved = model.sketches[layout] else { return }
        finishMeasurement()
        let selected = componentFocusedBodies.map(\.version)
        let targets = selected.count <= HoleParameters.sketchTargetCount.upperBound ? selected : []
        var draft = ModelCommand(kind: .hole, target: targets.first, amount: "")
        var hole = HoleCommandDraft(sketchLayout: layout, frame: solved.frame, unit: unit)
        hole.sketchCenters = defaultHoleCenterIDs(in: solved)
        draft.hole = hole
        draft.sketchHoleTargets = targets
        command = draft.usingParameters(parameterValues)
        error = nil
        viewportGeneration = UUID()
    }

    private func defaultHoleCenterIDs(in sketch: EvaluatedSketch) -> [CADID] {
        let centers = sketch.solution.sketch.entities.compactMap { HoleParameters.sketchCenter(in: $0.curve) == nil ? nil : $0.id }
        return centers.count <= HoleParameters.sketchCenterCount.upperBound ? centers : []
    }

    func setHolePreset(_ preset: HolePreset?) {
        guard command?.hole != nil else { return }
        changeCommand { $0.setHolePreset(preset, unit: unit) }
    }

    private func largestTriangleCenter(on face: String, mesh: DisplayMesh) -> SIMD3<Double>? {
        guard let ordinal = mesh.faceOrdinal(for: face) else { return nil }
        var bestArea = 0.0, center: SIMD3<Double>?
        for (index, key) in mesh.faceKeys.enumerated() where key == ordinal {
            let o = index * 3
            let a = mesh.vertices[Int(mesh.indices[o])].position, b = mesh.vertices[Int(mesh.indices[o + 1])].position, c = mesh.vertices[Int(mesh.indices[o + 2])].position
            let area = simd_length_squared(simd_cross(b - a, c - a))
            if area > bestArea { bestArea = area; center = (a + b + c) / 3 }
        }
        return center.map { mesh.origin + $0 }
    }

    func replaceSelectedFace() {
        if selectedRecord?.isAngledSketch == true { editAngledPlane(); return }
        if selectedRecord?.isMidplaneSketch == true { replaceSketchMidplane(); return }
        guard let feature = selectedRecord, !editing,
              let support = feature.inputs.first(where: { if case .face = $0 { true } else { false } }),
              case .face(let previous, _) = support else { return }
        finishMeasurement()
        if case .hole = feature.parameters {
            if part.blockedInput(for: feature.id)?.fields.contains(.endFace) == true { replaceSelectedHoleEndFace() }
            else { showFaceRepair(.feature(feature), before: feature.id, preferredBody: previous.bodyId) }
            return
        }
        if case .thread = feature.parameters, let draft = modelDraft(for: feature) {
            command = draft
            inputIssue = part.blockedInput(for: feature.id)
            if canPickThreadReference(.wall) { toggleThreadReferencePicking(.wall) }
            return
        }
        if let draft = modelDraft(for: feature), draft.picksModelFace {
            command = draft
            if draft.kind == .transform && draft.alignsReferences {
                let issue = part.blockedInput(for: feature.id); inputIssue = issue
                let movingField = ModelCommand.AlignmentRole.moving.inputField(for: draft.transformMode)
                let moving = issue?.fields.contains(movingField) == true || issue?.fields.contains(.target) == true
                toggleAlignmentReferencePicking(moving ? .moving : .fixed)
            } else if canPickModelPlaneFace { toggleModelPlaneFacePicking() }
            return
        }
        showFaceRepair(.feature(feature), before: feature.id, preferredBody: previous.bodyId)
    }

    func replaceSelectedHoleEndFace() {
        guard let feature = selectedRecord, !editing, case .hole(let parameters) = feature.parameters,
              parameters.depth == .toFace, let draft = modelDraft(for: feature) else { return }
        finishMeasurement(); command = draft; inputIssue = part.blockedInput(for: feature.id)
        if canPickSweepEndFaceInViewport { toggleModelPlaneFacePicking() }
    }

    var canChangeHoleSupport: Bool {
        command?.hole != nil && command?.isSketchPlaneHole == false && !isPickingHoleOmissions && !isPickingModelPlaneFace && !isPickingHoleStock
            && confirmation == nil && !fileFinalizing && (!isWorking || isPreviewing)
    }

    func changeHoleSupport() {
        guard canChangeHoleSupport, let command else { return }
        saveViewForEditing()
        let resumePreview = resumesPreviewAfterPlacement || ((preview != nil || isPreviewing) && error == nil && inputIssue == nil)
        let parked = FaceReferenceRepair.HoleEdit(command: command, camera: camera, patternPick: holePatternPick,
                                                  preview: settledPreview, previewMatchesInputs: canApplyPreview,
                                                  automaticPreview: automaticPreview, resumePreview: resumePreview,
                                                  error: error, inputIssue: inputIssue)
        cancelHolePointPlacement(); cancelLoad()
        previewMatchesInputs = false
        settledPreview = nil; automaticPreview = false; modelPlacement = nil; resumesPreviewAfterPlacement = false; inputIssue = nil
        showFaceRepair(.hole(parked), before: command.id, preferredBody: command.target?.bodyId)
    }

    var canChangeHolePlacementOrigin: Bool {
        canChangeHoleSupport && command?.usesHoleSketchCenters == false && !hasActiveModelPlacement && !isPlacingHolePoint
    }

    var viewportHolePlacementFace: Pick? {
        guard !isPickingModelPlaneFace, !isPickingHoleStock, let hole = command?.hole, !hole.usesSketchCenters else { return nil }
        return displayedSupport(hole.support)
    }

    func holeLayoutOptions(for command: ModelCommand) -> [Feature] {
        guard let hole = command.hole else { return [] }
        let part = authoringPart
        return part.package.manifest.features.prefix { $0.id != command.id }.filter { feature in
            guard belongsToActiveComponent(feature: feature.id), let sketch = part.sketches[feature.id],
                  command.isSketchPlaneHole || HoleParameters.canProjectSketchCenters(from: sketch.frame, onto: hole.layoutFrame) else { return false }
            return isSketchHoleLayout(feature.id, in: part)
        }
    }

    func setUsesHoleSketchCenters(_ enabled: Bool) {
        guard let command, !command.isSketchPlaneHole, let hole = command.hole, hole.usesSketchCenters != enabled else { return }
        cancelHolePointPlacement()
        if stopModelPlacement() { automaticPreview = true }
        changeCommand { $0.hole?.usesSketchCenters = enabled }
    }

    func setHoleLayoutSketch(_ id: CADID?) {
        guard let command, let hole = command.hole, hole.usesSketchCenters, hole.layoutSketch != id,
              id.map({ selected in holeLayoutOptions(for: command).contains { $0.id == selected } }) ?? true else { return }
        let solved = id.flatMap { authoringPart.sketches[$0] }
        let centers = solved.map(defaultHoleCenterIDs(in:)) ?? []
        changeCommand {
            if command.isSketchPlaneHole {
                $0.hole?.setSketchPlaneLayout(id, frame: solved?.frame)
            } else {
                $0.hole?.layoutSketch = id
            }
            $0.hole?.sketchCenters = centers
        }
    }

    func setHoleSketchCenters(_ ids: [CADID]) {
        guard command?.usesHoleSketchCenters == true, ids.count <= HoleParameters.sketchCenterCount.upperBound else { return }
        changeCommand { $0.hole?.sketchCenters = ids }
    }

    func replaceHoleSketchCenter(_ original: CADID, with replacement: CADID) {
        guard let hole = command?.hole, hole.usesSketchCenters, !hole.sketchCenters.contains(replacement),
              let index = hole.sketchCenters.firstIndex(of: original), let layout = hole.layoutSketch,
              let entity = authoringPart.sketches[layout]?.solution.sketch.entities.first(where: { $0.id == replacement }),
              HoleParameters.sketchCenter(in: entity.curve) != nil else { return }
        var centers = hole.sketchCenters
        centers[index] = replacement
        setHoleSketchCenters(centers)
    }

    func holeGuide(for command: ModelCommand) -> HolePlacementGuide? {
        var command = command
        var centers: [Point2]?
        if let hole = command.hole, hole.usesSketchCenters {
            guard let id = hole.layoutSketch, let sketch = authoringPart.sketches[id] else { return nil }
            if command.isSketchPlaneHole { command.hole?.setSketchPlaneLayout(id, frame: sketch.frame) }
            centers = Self.projectedHoleCenters(hole.sketchCenters, from: sketch, onto: command.hole?.layoutFrame ?? hole.layoutFrame)
        }
        return command.holePlacementGuide(unit: unit, sketchCenters: centers)
    }

    nonisolated static func projectedHoleCenters(_ ids: [CADID], from sketch: EvaluatedSketch, onto face: SketchFrame) -> [Point2] {
        guard HoleParameters.canProjectSketchCenters(from: sketch.frame, onto: face) else { return [] }
        let entities = Dictionary(uniqueKeysWithValues: sketch.solution.sketch.entities.map { ($0.id, $0.curve) })
        return ids.compactMap { id in
            guard let curve = entities[id], let center = HoleParameters.sketchCenter(in: curve) else { return nil }
            let offset = HoleParameters.projectSketchCenter(center, from: sketch.frame, onto: face) - face.origin
            return Point2(simd_dot(offset, face.xDirection), simd_dot(offset, face.yDirection))
        }
    }

    func lookAtHoleLayout() {
        guard let command, let hole = command.hole, hole.usesSketchCenters else { return }
        if let direction = hole.sketchDirection, let id = hole.layoutSketch, let frame = authoringPart.sketches[id]?.frame {
            lookAt(normal: direction == .normal ? -frame.normal : frame.normal, animated: true)
            return
        }
        lookAt(normal: authoringPart.holeOutwardNormals[command.id] ?? hole.frame.normal, animated: true)
    }

    func setHolePlacementOrigin(_ origin: HoleParameters.PlacementOrigin) {
        guard canChangeHolePlacementOrigin, let previous = command, let hole = previous.hole,
              hole.placementOrigin != origin, case .face(let version, let key) = hole.support,
              let body = authoringPart.versions[version] else { return }
        let repreview = automaticPreview || preview != nil
        if isPreviewing { cancelLoad(keepingPreview: true) }
        run { document in
            let layout = try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid, preserving: hole.frame, origin: origin)
            var updated = previous
            try updated.setHolePlacementOrigin(origin, layoutFrame: layout, unit: document.unit)
            try Task.checkCancellation()
            guard document.command == previous else { return }
            document.command = updated; document.previewMatchesInputs = false; document.inputIssue = nil; document.viewportGeneration = UUID()
            if repreview { document.requestPreview(updated) }
        }
    }

    func centerHoleOnFace() {
        guard canChangeHolePlacementOrigin, var updated = command, updated.hole?.placementOrigin == .faceCentroid else { return }
        do { try updated.centerHoleOnPlacementOrigin(unit: unit); changeCommand { $0 = updated } }
        catch { report(error) }
    }

    private func showFaceRepair(_ source: FaceReferenceRepair.Source, before feature: CADID, preferredBody: CADID?) {
        let allowsForeignFace: Bool = if case .feature(let record) = source, case .sketch(let parameters) = record.parameters {
            parameters.usesPlacedFaceSupport
        } else { false }
        let choices = allowsForeignFace ? authoringPart.bodies(before: feature) : componentBodies(before: feature)
        let bodies = choices.filter(\.scene.mesh.hasPersistentPlanarFace)
        var repair = FaceReferenceRepair(source: source, bodies: bodies, evaluationID: part.evaluationID)
        if let preferred = bodies.first(where: { $0.id == preferredBody }) ?? bodies.first { repair.support = .body(preferred.version) }
        else if repair.allowsDatum { repair.support = .datum(.xy); repair.frame = SketchFrame(.xy) }
        saveViewForEditing(); faceRepair = repair; picks = []; error = nil; viewportGeneration = UUID(); fit()
        referenceRepairGuideTask?.cancel(); referenceRepairGuideTask = nil
        if let input = repair.originalInput {
            let repairID = repair.id
            referenceRepairGuideTask = Task { [weak self] in
                guard let self else { return }
                let guide = try? await history.referenceRepairFaceFrame(for: feature, input: input)
                guard !Task.isCancelled, faceRepair?.id == repairID else { return }
                faceRepair?.originalGuide = guide
                referenceRepairGuideTask = nil
            }
        }
    }

    func selectReplacementSupport(_ support: FaceReferenceRepair.Support?) {
        guard faceRepair?.support != support else { return }
        showFaceRepairInputs()
        guard var repair = faceRepair else { return }
        switch support {
        case .body(let version): guard repair.bodies.contains(where: { $0.version == version }) else { return }; repair.frame = nil
        case .datum(let plane): guard repair.allowsDatum else { return }; repair.frame = SketchFrame(plane)
        case nil: repair.frame = nil
        }
        if isWorking { cancelLoad() }
        repair.support = support; repair.faceKey = nil; repair.faceDetails = nil; repair.holeLayoutFrame = nil; repair.placedFaceAnchor = nil
        faceRepair = repair; picks = []; error = nil; viewportGeneration = UUID(); fit()
    }

    func selectReplacementFace(_ key: String?) {
        guard faceRepair?.faceKey != key || (key != nil && faceRepair?.faceDetails == nil && !isWorking) else { return }
        showFaceRepairInputs()
        guard var repair = faceRepair, let body = repair.body else { return }
        if let key, !body.scene.mesh.hasPersistentPlanarFace(for: key) {
            error = "Select a planar face with a persistent reference."; return
        }
        if isWorking { cancelLoad() }
        repair.faceKey = key; repair.frame = nil; repair.faceDetails = nil; repair.holeLayoutFrame = nil; repair.placedFaceAnchor = nil
        faceRepair = repair; picks = []; error = nil; viewportGeneration = UUID()
        guard let key, let original = repair.originalFrame else { return }
        let followsCentroid: Bool = switch repair.source {
        case .feature(let f): if case .hole(let p) = f.parameters { p.placementOrigin == .faceCentroid } else { false }
        case .hole(let parked): parked.command.hole?.placementOrigin == .faceCentroid
        }
        run { document in
            let plane = try await document.geometry.frame(of: key, on: body.scene.solid)
            let frame: SketchFrame
            let placedFaceAnchor: SketchFrame?
            if repair.usesPlacedFaceSupport, case .feature(let feature) = repair.source,
               case .face(let previous, _) = feature.inputs.first {
                let before = document.part.componentPlacement(for: previous)
                let after = document.part.componentPlacement(for: body.version)
                let anchor = try after.inverse.composed(with: before).applied(to: original).reattached(to: plane)
                placedFaceAnchor = anchor
                frame = document.part.relativeComponentPlacement(from: body.version, to: feature.componentID).applied(to: anchor)
            } else {
                placedFaceAnchor = nil
                frame = try original.reattached(to: plane)
            }
            let properties = try? await document.geometry.measure(body.scene.solid, key: key, kind: .area)
            let holeLayout = followsCentroid ? try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid, preserving: frame, origin: .faceCentroid) : nil
            try Task.checkCancellation()
            document.faceRepair?.frame = frame; document.faceRepair?.holeLayoutFrame = holeLayout
            document.faceRepair?.placedFaceAnchor = placedFaceAnchor
            document.faceRepair?.faceDetails = .init(plane: plane, properties: properties)
            document.picks = [Pick(kind: .face, version: body.version, key: key)]; document.viewportGeneration = UUID()
        }
    }

    func lookAtReplacementFace(animated: Bool = true) {
        guard faceRepair?.preview == nil, let face = faceRepair?.faceDetails, let body = faceRepair?.body, canFitSelection else { return }
        let frame = repairGuideFrame(face.plane, on: body.version)
        fitSelection(); lookAt(normal: frame.normal, animated: animated)
    }

    var canPreviewFaceRepair: Bool {
        guard let repair = faceRepair, !repair.returnsToHoleEditor, repair.frame != nil, repair.replacementInput != nil,
              repair.preview == nil, repair.evaluationID == part.evaluationID else { return false }
        return !isWorking && !commandSearch && !saving && !isExporting && !fileFinalizing
    }

    var canApplyFaceRepair: Bool {
        guard let repair = faceRepair, repair.preview != nil, repair.evaluationID == part.evaluationID else { return false }
        return !isWorking && !commandSearch && !saving && !isExporting && !fileFinalizing
    }

    func previewFaceRepair() {
        guard canPreviewFaceRepair, let repair = faceRepair, let support = repair.replacementInput, let frame = repair.frame,
              case .feature(let original) = repair.source else { return }
        guard repair.originalInput != support else {
            report(SketchError.invalid("This feature already uses this support. Choose a different reference.")); return
        }
        run(previewing: true) { document in
            var edited = original
            switch original.parameters {
            case .sketch(var parameters):
                parameters.frame = repair.placedFaceAnchor ?? frame
                parameters.usesPlacedFaceSupport = repair.placedFaceAnchor != nil
                edited.parameters = .sketch(parameters)
                edited.inputs[0] = support
            case .hole(let parameters):
                guard case .face(let version, _) = support else { throw SketchError.invalid("Choose a planar entry face.") }
                let draft = document.holeDraft(original, parameters, frame: frame, layoutFrame: repair.holeLayoutFrame,
                                               support: support, target: version)
                edited = try draft.feature(unit: document.unit)
                try document.validateSelection(for: draft, feature: edited)
            default: throw SketchError.invalid("Choose a sketch or face-based Hole.")
            }
            let candidate = try await document.prepareCandidate(for: edited)
            try document.validateReferenceRepair(candidate, feature: edited.id)
            try Task.checkCancellation()
            guard var current = document.faceRepair, current.id == repair.id, current.replacementInput == support,
                  document.part.evaluationID == repair.evaluationID else { return }
            current.pickingCamera = document.camera
            current.preview = candidate
            document.faceRepair = current
            document.picks = []
            document.viewportGeneration = UUID()
            document.fitFaceRepairReferences()
        }
    }

    private func validateReferenceRepair(_ candidate: PartHistory.Candidate, feature: CADID) throws {
        if let failure = candidate.downstreamProblems.first(where: \.isFailure) {
            throw SketchError.invalid("\(failure.name) — \(failure.message)")
        }
        let result = candidate.result
        guard result.states[feature] == .valid else { throw SketchError.invalid("The repaired feature could not rebuild.") }
        var dependent: Set<CADID> = [feature]
        for item in result.package.manifest.features where item.enabled && item.id != feature {
            guard item.inputs.contains(where: { $0.producer.map(dependent.contains) == true }) else { continue }
            dependent.insert(item.id)
            if let issue = result.states[item.id]?.message { throw SketchError.invalid("\(item.name) — \(issue)") }
        }
        let previous = part.assembly, proposed = result.assembly
        for (old, new) in [(previous.diagnostics, proposed.diagnostics), (previous.fittedDiagnostics, proposed.fittedDiagnostics),
                           (previous.screwDriveDiagnostics, proposed.screwDriveDiagnostics)] {
            if let issue = new.first(where: { old[$0.key] != $0.value })?.value { throw SketchError.invalid(issue) }
        }
    }

    func showFaceRepairInputs() {
        guard var repair = faceRepair, repair.preview != nil, !fileFinalizing else { return }
        repair.preview = nil
        let camera = repair.pickingCamera
        repair.pickingCamera = nil
        faceRepair = repair
        if let camera { stopCameraAnimations(); self.camera = camera }
        if case .face(let version, let key) = repair.replacementInput { picks = [Pick(kind: .face, version: version, key: key)] }
        error = nil; viewportGeneration = UUID()
    }

    func applyFaceRepair() {
        guard canApplyFaceRepair, let repair = faceRepair, let candidate = repair.preview,
              case .feature(let feature) = repair.source else { return }
        do { try accept(candidate, selection: feature.id) }
        catch { report(error) }
    }

    private func repairGuideFrame(_ frame: SketchFrame, on body: BodyVersion?) -> SketchFrame {
        let source = body.map(part.componentPlacement(for:)) ?? part.package.manifest.componentPlacement(activeComponentID).rigidPose
        let viewer = componentViewport?.pose ?? .identity
        return viewer.inverse.composed(with: source).applied(to: frame)
    }

    private func repairGuidePlane(_ frame: SketchFrame, halfWidth: Double) -> [[SIMD3<Double>]] {
        let x = frame.xDirection * halfWidth, y = frame.yDirection * halfWidth, center = frame.origin
        let tip = center + frame.normal * (halfWidth * 0.65)
        let arrow = frame.normal * (halfWidth * 0.18), wing = x * 0.12
        return [[center - x - y, center + x - y, center + x + y, center - x + y, center - x - y],
                [center - x * 0.20, center + x * 0.20], [center - y * 0.20, center + y * 0.20],
                [center, tip], [tip - arrow - wing, tip, tip - arrow + wing]]
    }

    var viewportReferenceRepairOverlay: ViewportReferenceRepairOverlay? {
        if let repair = faceRepair {
            let body = repair.body ?? repair.bodies.first
            let span = body.map { $0.scene.properties.maximum - $0.scene.properties.minimum }
            let width = max(0.001, span.map { simd_length($0) * 0.16 } ?? 8)
            let originalBody: BodyVersion? = if case .face(let version, _) = repair.originalInput { version } else { nil }
            let original = repair.originalGuide.map {
                repairGuidePlane(repairGuideFrame($0, on: originalBody), halfWidth: width)
            } ?? []
            let replacement: [[SIMD3<Double>]]
            if let face = repair.faceDetails {
                let plane = SketchFrame(origin: face.properties?.centroid ?? face.plane.origin,
                                        xDirection: face.plane.xDirection, yDirection: face.plane.yDirection)
                replacement = repairGuidePlane(repairGuideFrame(plane, on: repair.body?.version), halfWidth: width)
            } else if case .datum(let datum) = repair.replacementInput {
                replacement = repairGuidePlane(repairGuideFrame(SketchFrame(datum), on: nil), halfWidth: width)
            } else { replacement = [] }
            return original.isEmpty && replacement.isEmpty ? nil : .init(original: original, replacement: replacement)
        }
        if let repair = constructionRepair {
            func paths(for guides: [ConstructionReferenceRepair.Guide]) -> [[SIMD3<Double>]] {
                guides.flatMap { guide in
                    switch guide {
                    case .face(let version, let frame):
                        let span = part.versions[version].map { $0.scene.properties.maximum - $0.scene.properties.minimum }
                        let halfWidth = max(0.001, span.map { simd_length($0) * 0.16 } ?? 8)
                        return repairGuidePlane(repairGuideFrame(frame, on: version), halfWidth: halfWidth)
                    case .edge(let version, let points):
                        return [repairGuidePath(points, on: version)]
                    }
                }
            }
            let original = paths(for: repair.original)
            let replacement = paths(for: repair.preview?.replacement ?? [])
            return original.isEmpty && replacement.isEmpty ? nil : .init(original: original, replacement: replacement)
        }
        guard let command, let trace = edgeRepairTrace, command.id == trace.commandID,
              command.edgeSlots.indices.contains(trace.index) else { return nil }
        let slot: ModelCommand.EdgeSlot?
        if command.edgeSlots[trace.index] == trace.original,
           command.replacingEdgeIndex == trace.index || mcpReferenceRepair?.editor.matches(trace.id) == true {
            slot = edgeInspection.map { .init(body: $0.pick.version, key: $0.pick.key) }
        } else if let replacement = trace.replacement, command.edgeSlots[trace.index] == replacement {
            slot = replacement
        } else { return nil }
        let original = trace.path.map { [repairGuidePath($0, on: trace.original.body)] } ?? []
        let replacement = slot.flatMap { slot in repairEdgePath(slot).map { [repairGuidePath($0, on: slot.body)] } } ?? []
        return original.isEmpty && replacement.isEmpty ? nil : .init(original: original, replacement: replacement)
    }

    func fitFaceRepairReferences() {
        guard faceRepair != nil else { return }
        fitReferenceRepairMarkers()
    }

    private func fitReferenceRepairMarkers() {
        guard let overlay = viewportReferenceRepairOverlay else { fit(); return }
        var bounds = ViewBounds()
        for body in visibleGeometry { bounds.include(body.scene.properties) }
        for path in overlay.original + overlay.replacement { for point in path { bounds.include(point) } }
        stopCameraAnimations()
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
    }

    private func repairGuidePath(_ path: [SIMD3<Double>], on body: BodyVersion) -> [SIMD3<Double>] {
        let viewer = componentViewport?.pose ?? .identity
        let pose = viewer.inverse.composed(with: part.componentPlacement(for: body))
        return path.map(pose.point)
    }

    private func repairEdgePath(_ slot: ModelCommand.EdgeSlot) -> [SIMD3<Double>]? {
        guard let mesh = authoringPart.versions[slot.body]?.scene.mesh, let ordinal = mesh.edgeOrdinal(for: slot.key),
              let edge = mesh.edges.first(where: { $0.key == ordinal }) else { return nil }
        return mesh.edgePoints[edge.points].map(mesh.worldPoint)
    }

    private func traceEdgeRepair(_ command: ModelCommand, index: Int) {
        guard command.edgeSlots.indices.contains(index) else { return }
        let slot = command.edgeSlots[index]
        let path = history.referenceRepairEdgePath(for: command.id, input: .edge(slot.body, slot.key))
        edgeRepairTrace = .init(commandID: command.id, index: index, original: slot, path: path)
    }

    func continueFaceRepair() {
        guard !isWorking, let repair = faceRepair, repair.preview == nil, let frame = repair.frame else { return }
        let support: FeatureInput
        switch repair.support {
        case .datum(let plane): support = .datum(plane)
        case .body(let version): guard let key = repair.faceKey else { return }; support = .face(version, key)
        case nil: return
        }
        switch repair.source {
        case .feature(let feature):
            switch feature.parameters {
            case .sketch(var parameters):
                if parameters.usesPlacedFaceSupport {
                    parameters.usesPlacedFaceSupport = repair.placedFaceAnchor != nil
                    parameters.frame = repair.placedFaceAnchor ?? frame
                }
                openSketchEditor(feature, parameters, frame: frame, support: support, refreshProjections: true)
                if sketch?.status == nil { editSketch { _ in } }
            case .hole(let parameters):
                guard case .face(let version, _) = support else { return }
                openHoleEditor(feature, parameters, frame: frame, layoutFrame: repair.holeLayoutFrame, support: support, target: version)
                previewCommand()
            default: return
            }
        case .hole(let parked):
            guard case .face(let version, _) = support else { return }
            var draft = parked.command
            updateHoleEntry(version, replacing: draft.target, in: &draft)
            draft.hole?.reattach(to: frame, layoutFrame: repair.holeLayoutFrame, support: support)
            previewMatchesInputs = false
            settledPreview = parked.preview
            command = draft; error = nil; previewCommand()
        }
        viewportGeneration = UUID()
    }

    func cancelFaceRepair() {
        guard !fileFinalizing else { return }
        guard let repair = faceRepair, case .hole(let parked) = repair.source else { cancelEditing(); return }
        cancelLoad(); stopCameraTurn(); cancelProjectionTransition()
        referenceRepairGuideTask?.cancel(); referenceRepairGuideTask = nil
        camera = parked.camera; command = parked.command
        modelPlacement = parked.patternPick.map(ModelPlacement.holePattern)
        automaticPreview = parked.automaticPreview; error = parked.error; inputIssue = parked.inputIssue
        previewMatchesInputs = parked.previewMatchesInputs
        settledPreview = parked.preview
        picks = []; viewportGeneration = UUID()
        if parked.patternPick != nil { resumesPreviewAfterPlacement = parked.resumePreview }
        else if parked.resumePreview, !parked.previewMatchesInputs { requestPreview(parked.command) }
    }

    func editSelected() {
        guard let feature = selectedRecord, !editing else { return }
        if case .spatial(.sculpt) = feature.parameters { sculptEditor = SculptEditorItem(featureID: feature.id); return }
        if let edit = SurfaceEdit.existing(feature.id, in: part) { surfaceEditor = edit; return }
        if let edit = SpatialEdit.existing(feature) { spatialEditor = edit; return }
        if let edit = WrapEdit.existing(feature.id, in: part), part.blockedInput(for: feature.id) == nil { wrapEditor = edit; return }
        if let edit = selectedLocalEdit, part.blockedInput(for: feature.id) == nil {
            localFaceEditor = edit
            return
        }
        finishMeasurement()
        updateComponentContext(componentOwner(ofFeature: feature.id))
        defer { reframeCommandIfOffscreen() }
        let blockedInput = part.blockedInput(for: feature.id)
        if case .sketch(let parameters) = feature.parameters, !feature.projectedEdgeInputs.isEmpty,
           blockedInput?.fields.contains(.edges) == true, let support = feature.inputs.first {
            run { document in
                let frame = try await PartEvaluator(geometry: document.geometry).sketchSupportFrame(of: feature, in: document.part)
                try Task.checkCancellation()
                document.openSketchEditor(feature, parameters, frame: frame, support: support)
                document.error = blockedInput?.message
            }
            return
        }
        if part.sketches[feature.id] == nil {
            if feature.isAngledSketch { editAngledPlane(); return }
            if feature.isMidplaneSketch { replaceSketchMidplane(); return }
            if feature.isThreeVertexSketch { editVertexPlane(); return }
        }
        if case .blocked = part.states[feature.id], case .socketHeadFastener(let p) = feature.parameters,
           p.seatAlignment != nil, let draft = modelDraft(for: feature) {
            command = draft; inputIssue = blockedInput
            if canPickAlignmentReferenceInViewport(.fixed) { toggleAlignmentReferencePicking(.fixed) }
            return
        }
        if case .blocked = part.states[feature.id], case .transform(let transform) = feature.parameters,
           transform.faceAlignment?.referenceKind == .circularEdge, let draft = modelDraft(for: feature) {
            command = draft; inputIssue = blockedInput
            let role: ModelCommand.AlignmentRole = blockedInput?.fields.contains(.support) == true ? .fixed : .moving
            if canPickAlignmentReferenceInViewport(role) { toggleAlignmentReferencePicking(role) }
            return
        }
        let repairsFace: Bool = switch feature.parameters {
        case .bodyPattern, .bodyMirror, .bodySplit, .shell, .draft, .localFace, .twoDistanceChamfer, .distanceAngleChamfer:
            blockedInput?.fields.contains(.support) == true
        case .extrude(let p) where p.extent == .toFace: blockedInput?.fields.contains(.support) == true
        case .hole:
            blockedInput?.fields.contains(.profile) != true && blockedInput?.fields.contains(.endFace) != true
                && (!feature.isScopedHole || blockedInput?.fields.contains(.target) != true
                    || (part.blockedInputIndex(for: feature.id) ?? 0) == 0)
        case .thread: false
        default: true
        }
        if repairsFace, case .blocked = part.states[feature.id],
           feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
            replaceSelectedFace(); return
        }
        if let draft = modelDraft(for: feature) {
            command = draft
            if draft.kind == .spurGear {
                reviewView = .proposed
                automaticPreview = true
            }
            if let index = draft.replacingEdgeIndex { traceEdgeRepair(draft, index: index) }
            if let diagnosed = part.invalidProfile(for: feature.id) {
                let failure = diagnosed.failure
                inputIssue = ModelInputError(failure.message, fields: failure.fields)
                profileIssues = failure.affectedSketchEntities
            } else if let issue = part.holeSketchCenterIssue(for: feature.id) {
                inputIssue = issue
            } else if let issue = blockedInput, draft.kind == .thread {
                inputIssue = issue
                if issue.fields.contains(.target) { toggleBodyPicking(for: .target) }
                else if issue.fields.contains(.edges), threadWallRequest != nil {
                    // Rim choices load against the retained wall. Keep the pick cancellable while they arrive.
                    beginModelPlacement(.threadReference(.rim))
                } else if issue.fields.contains(.faces), canPickThreadReference(.wall) {
                    beginModelPlacement(.threadReference(.wall))
                }
            } else if let issue = blockedInput,
                      issue.fields.contains(where: { [.profile, .path, .axis, .target, .tool, .support, .faces, .endFace].contains($0) }) {
                if draft.kind == .loft, let source = part.blockingReference(for: feature.id)?.featureID, draft.loftProfiles.contains(source) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: source.description)
                } else if draft.kind == .sweep, issue.fields.contains(.path),
                          let index = part.blockedInputIndex(for: feature.id), draft.sweep.pathEntities.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: draft.sweep.pathEntities[index].description)
                } else if draft.kind == .boolean, issue.fields.contains(.tool),
                          let index = part.blockedInputIndex(for: feature.id), draft.booleanTools.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: draft.booleanTools[index].bodyId.description)
                } else if draft.isScopedProfileOperation, issue.fields.contains(.target),
                          let index = part.blockedInputIndex(for: feature.id), draft.profileOperationTargets.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: draft.profileOperationTargets[index].bodyId.description)
                } else if draft.isScopedHole || draft.isSketchPlaneHole, issue.fields.contains(.target),
                          let index = part.blockedInputIndex(for: feature.id), draft.holeTargetVersions.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: draft.holeTargetVersions[index].bodyId.description)
                } else if draft.kind == .repeatFeature, issue.fields.contains(.target),
                          let index = part.blockedInputIndex(for: feature.id), draft.repeatTargets.indices.contains(index) {
                    inputIssue = ModelInputError(issue.message, fields: issue.fields, subshapeKey: draft.repeatTargets[index].bodyId.description)
                } else { inputIssue = issue }
                if draft.kind == .hole, issue.fields.contains(.endFace), canPickSweepEndFaceInViewport {
                    toggleModelPlaneFacePicking()
                } else if draft.kind == .revolve, issue.fields.contains(.axis), canPickRevolveAxisEdge {
                    toggleRevolveAxisEdgePicking()
                }
            }
            if case .bodyPattern(let p) = feature.parameters, draft.patternFaceFrame == nil, case .face(let v, let k)? = draft.patternFace {
                setBodyPatternFace(v, key: k, preserving: p.faceFrame)
            }
            if let neutral = draft.draftNeutral { setDraftNeutral(neutral, choosing: false) }
        } else if case .sketch(let parameters) = feature.parameters {
            guard let support = feature.inputs.first else { return }
            if case .pathNormal(let path, let segment, let endpoint) = support {
                guard let frame = pathPlaneFrame(path: path, segment: segment, endpoint: endpoint,
                                                 circleAngle: parameters.pathAngle, pathDistance: parameters.pathDistance) else {
                    replaceSketchPathPlane(); return
                }
                openSketchEditor(feature, parameters, frame: frame, support: support)
            } else { openSketchEditor(feature, parameters, support: support) }
        } else if case .hole(let parameters) = feature.parameters,
                  case .target(let target)? = feature.inputs.first, let support = feature.inputs.dropFirst().first {
            if case .face(let version, let key) = support, let body = part.versions[version] {
                run { document in
                    let layout = try await document.geometry.holeLayoutFrame(of: key, on: body.scene.solid,
                                                                             preserving: parameters.frame, origin: parameters.placementOrigin)
                    try Task.checkCancellation()
                    document.openHoleEditor(feature, parameters, layoutFrame: layout, support: support, target: target)
                    document.inputIssue = blockedInput; document.viewportGeneration = UUID()
                }
            } else { replaceSelectedFace() }
        }
        viewportGeneration = UUID()
    }

    func modelDraft(for feature: Feature) -> ModelCommand? {
        let target = feature.inputs.compactMap { if case .target(let v) = $0 { v } else { nil } }.first
        let profile = feature.inputs.compactMap { if case .profile(let id) = $0 { id } else { nil } }.first
        let values = parameterValues
        func editor(_ kind: ModelCommand.Kind, amount: String = "", value: Double? = nil) -> ModelCommand {
            ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: kind,
                         profile: profile, target: target, amount: amount, storedAmount: value)
        }
        func ready(_ draft: ModelCommand) -> ModelCommand {
            draft.usingParameters(values, expressions: feature.expressions, namesByID: parameterNamesByID,
                                  missingByName: missingParametersByName)
        }
        func edgeFinish(_ kind: ModelCommand.Kind, distance: Double) -> ModelCommand {
            var draft = editor(kind, amount: Dimensions.format(distance, unit: unit), value: distance)
            draft.edgeSlots = feature.inputs.compactMap { if case .edge(let b, let k) = $0 { .init(body: b, key: k) } else { nil } }
            if let body = edgeTarget(for: draft) { draft.replacingEdgeIndex = draft.missingEdgeIndices(in: body).first }
            return draft
        }
        switch feature.parameters {
        case .extrude(let p):
            var draft = editor(.extrude, amount: Dimensions.format(p.distance, unit: unit), value: p.distance)
            draft.mode = p.mode; draft.direction = p.direction; draft.extent = p.extent; draft.profileCurveIDs = p.profileCurveIDs
            draft.profileRegion = p.profileRegion; draft.usesProfileRegion = p.profileRegion != nil
            draft.loadProfileCutScope(feature)
            draft.loadProfileJoinScope(feature)
            if let offset = p.startOffset { draft.usesStartOffset = true; draft.startOffset = Dimensions.format(offset, unit: unit); draft.storedStartOffset = offset }
            if let offset = p.endOffset { draft.loadEndOffset(offset, unit: unit) }
            if let reverse = p.reverseDistance { draft.reverseDistance = Dimensions.format(reverse, unit: unit); draft.storedReverseDistance = reverse }
            if let angle = p.draftAngle { draft.loadExtrudeDraftAngle(angle, unit: unit) }
            draft.loadThinWall(p.thinWallThickness, placement: p.thinWallPlacement, anchor: p.thinWallAnchor, unit: unit)
            if p.extent == .toFace {
                draft.endFace = feature.inputs.last
                draft.requiresEndFaceCoverage = p.requiresEndFaceCoverage
            }
            draft.loadPattern(p.pattern, unit: unit); return ready(draft)
        case .hole(let p):
            if feature.isSketchPlaneHole, let target, case .profile(let layout)? = feature.inputs.last {
                let frame = authoringPart.sketches[layout]?.frame ?? p.frame
                return holeDraft(feature, p, frame: frame, layoutFrame: frame, support: .profile(layout), target: target)
            }
            guard let target, let support = feature.inputs.dropFirst().first, let layout = part.holeLayoutFrames[feature.id] else { return nil }
            return holeDraft(feature, p, layoutFrame: layout, support: support, target: target)
        case .repeatFeature:
            var draft = editor(.repeatFeature)
            draft.loadFeatureRepeat(feature, unit: unit)
            return ready(draft)
        case .thread(let parameters):
            var draft = editor(.thread, amount: "")
            if case .face(_, let key)? = feature.inputs.dropFirst().first { draft.threadWall = key }
            if case .edge(_, let key)? = feature.inputs.last { draft.threadRim = key }
            draft.loadThreadDimensions(parameters, unit: unit)
            return ready(draft)
        case .leadScrew(let parameters):
            var draft = editor(.leadScrew)
            draft.loadLeadScrew(parameters, unit: unit)
            return ready(draft)
        case .spurGear(let parameters):
            var draft = editor(.spurGear)
            draft.loadSpurGear(parameters, unit: unit)
            return ready(draft)
        case .gearRack(let parameters):
            var draft = editor(.gearRack)
            draft.loadGearRack(parameters, unit: unit)
            return ready(draft)
        case .spatial: return nil
        case .helicalCoil(let parameters):
            var draft = editor(.helicalCoil)
            draft.loadHelicalCoil(parameters, unit: unit)
            return ready(draft)
        case .matchingNut(let parameters):
            var draft = editor(.matchingNut)
            draft.loadMatchingNut(parameters, unit: unit)
            return ready(draft)
        case .sheetMetal(let p):
            var draft = editor(.sheetMetal, amount: Dimensions.format(p.thickness, unit: unit), value: p.thickness)
            draft.sheet = SheetMetalDraft(p, unit: unit)
            return ready(draft)
        case .socketHeadFastener(let parameters):
            var draft = editor(.fastenerBlank)
            draft.loadFastenerBlank(parameters, unit: unit, seat: feature.inputs.first)
            return ready(draft)
        case .revolve(let p):
            var draft = editor(.revolve, amount: ModelCommand.angleText(p.angle), value: p.angle)
            draft.loadRevolveDirection(p, unit: unit)
            draft.loadThinWall(p.thinWallThickness, placement: p.thinWallPlacement, anchor: p.thinWallAnchor, unit: unit)
            draft.profileCurveIDs = p.profileCurveIDs; draft.mode = p.mode; draft.axis = p.axisEntityId; draft.revolveAxisSource = .init(p.axis)
            draft.profileRegion = p.profileRegion; draft.usesProfileRegion = p.profileRegion != nil
            if p.axis == .referenceEdge, case .edge(let b, let k)? = feature.inputs.last { draft.revolveAxisEdge = .init(body: b, key: k) }
            draft.loadProfileCutScope(feature)
            draft.loadProfileJoinScope(feature)
            draft.loadPattern(p.pattern, unit: unit); return ready(draft)
        case .fillet(let r), .chamfer(let r):
            return ready(edgeFinish({ if case .fillet = feature.parameters { .fillet } else { .chamfer } }(), distance: r))
        case .variableFillet(let p):
            var draft = edgeFinish(.fillet, distance: p.startRadius)
            draft.variableFillet = true; draft.filletEndRadius = Dimensions.format(p.endRadius, unit: unit)
            draft.storedFilletEndRadius = p.endRadius; draft.filletStartVertex = p.startVertexKey; draft.filletEndVertex = p.endVertexKey
            draft.loadFilletStations(p.stations, unit: unit)
            return ready(draft)
        case .twoDistanceChamfer(let c):
            var draft = edgeFinish(.chamfer, distance: c.distance)
            draft.chamferMethod = .twoDistances; draft.otherChamferDistance = Dimensions.format(c.otherDistance, unit: unit)
            draft.storedOtherChamferDistance = c.otherDistance
            if case .face(_, let key)? = feature.inputs.dropFirst().first { draft.chamferReferenceFace = key }
            return ready(draft)
        case .distanceAngleChamfer(let c):
            var draft = edgeFinish(.chamfer, distance: c.distance)
            draft.chamferMethod = .distanceAngle; draft.chamferAngle = ModelCommand.angleText(c.angle); draft.storedChamferAngle = c.angle
            if case .face(_, let key)? = feature.inputs.dropFirst().first { draft.chamferReferenceFace = key }
            return ready(draft)
        case .boolean(let operation, let keepTool):
            var draft = editor(.boolean); draft.operation = operation; draft.keepBooleanTool = keepTool; draft.booleanTools = feature.booleanTools
            return ready(draft)
        case .transform(let t), .bodyInstance(let t):
            let kind: ModelCommand.Kind = if case .bodyInstance = feature.parameters { .bodyInstance } else { .transform }
            var draft = editor(kind); draft.storedTransform = t
            draft.rotation = (0..<3).map { ModelCommand.angleText(t.rotation[$0]) }
            draft.translation = (0..<3).map { Dimensions.format(t.translation[$0], unit: unit) }
            draft.loadTransformPivot(t.pivot, unit: unit)
            if let a = t.faceAlignment {
                draft.transformMode = a.referenceKind == .circularEdge ? .circularEdges : .faces
                draft.alignmentMovingReference = feature.inputs.dropFirst().first; draft.alignmentFixedReference = feature.inputs.dropFirst(2).first
                draft.alignmentGap = Dimensions.format(a.gap, unit: unit); draft.alignmentTwist = ModelCommand.angleText(a.twist)
                draft.alignmentNormalRelation = a.normalRelation
            }
            return ready(draft)
        case .fittedPart(let parameters):
            var draft = editor(.fittedPart)
            draft.loadFittedPart(parameters, unit: unit)
            return ready(draft)
        case .bodyScale(let parameters):
            var draft = editor(.bodyScale, amount: ModelCommand.numberText(parameters.factor))
            draft.loadTransformPivot(parameters.pivot, unit: unit)
            return ready(draft)
        case .pointPattern(let p):
            var draft = editor(.pointPattern)
            draft.pointPatternCenters = p.centers
            draft.patternResult = p.result
            return ready(draft)
        case .pathPattern(let p):
            var draft = editor(.pathPattern)
            draft.pathPatternEntity = p.entity
            draft.connectedPathPattern = !p.continuation.isEmpty
            draft.pathPatternContinuation = p.continuation
            if let pitch = p.pitch { draft.loadPathPitch(pitch, endPitch: p.endPitch, unit: unit) }
            draft.circularCount = String(p.count)
            draft.reversePathPattern = p.reverse
            draft.keepPatternOrientation = p.keepOrientation
            draft.patternResult = p.result
            draft.omittedPathInstances = p.omittedInstances
            return ready(draft)
        case .bodyPattern(let p):
            var draft = editor(.bodyPattern)
            draft.keepPatternOrientation = p.keepOrientation
            draft.omittedBodyPositions = p.omittedPositions
            draft.patternResult = p.result; draft.patternPlane = p.plane ?? .xy; draft.patternFace = feature.inputs.dropFirst().first
            if draft.patternFace != nil { draft.patternFaceFrame = part.bodyPatternFrames[feature.id]; draft.authoredPatternFaceFrame = p.faceFrame }
            draft.loadPattern(p.pattern, unit: unit, axialStep: p.axialStep); return ready(draft)
        case .bodyMirror, .bodySplit:
            guard let plane = feature.inputs.dropFirst().first, let (kind, offset) = feature.parameters.solidPlaneCommand else { return nil }
            var draft = editor(kind, amount: Dimensions.format(offset, unit: unit), value: offset)
            draft.solidPlane = plane
            if case .bodyMirror(let p) = feature.parameters { draft.mirrorResult = p.result }
            if case .bodySplit(let p) = feature.parameters {
                draft.profile = nil
                draft.splitResult = p.result
            }
            return ready(draft)
        case .shell(let p):
            var draft = editor(.shell, amount: Dimensions.format(p.thickness, unit: unit), value: p.thickness)
            draft.offsetShell = p.method != nil
            if let mounts = p.mounts { draft.loadMounts(mounts, unit: unit) }
            draft.shellDirection = .init(p.method)
            draft.sealedShell = p.method?.isSealed == true
            draft.thickenFace = p.method?.isThickening == true
            draft.roundedShell = p.method == .roundedOutward
            if let outward = p.outwardThickness {
                draft.shellOutwardThickness = draft.exactDimensionText(outward, for: .outwardThickness, unit: unit)
            }
            if let floor = p.floorThickness {
                draft.hasIndependentShellFloor = true; draft.shellFloorThickness = draft.exactDimensionText(floor, for: .floorThickness, unit: unit)
            }
            if draft.offsetShell {
                let mesh = draft.target.flatMap { authoringPart.versions[$0]?.scene.mesh }
                let keys = feature.inputs.compactMap { if case .face(_, let key) = $0 { mesh?.preferredFaceReference(key) ?? key } else { nil } }
                draft.shellOpening = keys.first
                draft.extraShellOpenings = Array(keys.dropFirst())
            } else if case .face(let v, let k)? = feature.inputs.dropFirst().first {
                draft.shellOpening = shellOpeningKey(k, on: v) ?? k
            }
            return ready(draft)
        case .draft(let p):
            var draft = editor(.draft, amount: ModelCommand.angleText(p.angle), value: p.angle)
            let mesh = draft.target.flatMap { part.versions[$0]?.scene.mesh }
            let faces = feature.inputs.compactMap { if case .face(_, let k) = $0 { mesh?.preferredFaceReference(k) ?? k } else { nil } }
            draft.draftNeutral = faces.first; draft.draftWalls = Array(faces.dropFirst()); return ready(draft)
        case .loft, .hollowLoft, .loftOnBody:
            let wall = feature.parameters.loftWallThickness
            var draft = editor(.loft, amount: wall.map { Dimensions.format($0, unit: unit) } ?? "", value: wall)
            draft.mode = feature.parameters.loftMode ?? .newBody
            draft.loftHollow = wall != nil
            if case .featureSource(let id)? = feature.inputs.last { draft.loftGuide = id }
            draft.loftProfiles = feature.inputs.compactMap { if case .profile(let id) = $0 { id } else { nil } }.map(Optional.some)
            draft.loftSectionIndex = draft.loftProfiles.firstIndex { $0.flatMap { part.sketches[$0] } == nil } ?? 0
            return ready(draft)
        case .sweep(let p):
            let wall = p.wallThickness
            var draft = editor(.sweep, amount: Dimensions.format(wall ?? 1, unit: unit), value: wall)
            draft.mode = p.mode
            if case .profile(let path)? = feature.inputs.dropFirst().first { draft.sweep.pathSketch = path }
            draft.sweep.pathEntities = p.pathEntityIds; draft.sweep.closesAtStation = p.closesAtStation
            draft.sweep.route = p.pathEntityIds.count > 1 ? .connected : .single
            draft.sweep.hollow = wall != nil
            draft.sweep.wallPlacement = p.wallPlacement
            if profile.flatMap({ part.sketches[$0] }) != nil { draft.sweep.picking = .path }
            return ready(draft)
        case .sketch, .importSTEP, .localFace: return nil
        }
    }

    private func openSketchEditor(_ feature: Feature, _ parameters: SketchParameters,
                                  frame: SketchFrame? = nil, support: FeatureInput, secondSupport: FeatureInput? = nil,
                                  thirdSupport: FeatureInput? = nil, planeAngle: SketchDimensionInput? = nil,
                                  pathAngle: SketchDimensionInput? = nil, pathDistance: SketchDimensionInput? = nil,
                                  refreshProjections: Bool = false, startsNamedPart: Bool = false) {
        let solved = part.sketches[feature.id]
        let formulas = Dictionary(uniqueKeysWithValues: feature.expressions.compactMap {
            if case .sketchDimension(let field) = $0.field { (field, $0.formula) } else { nil }
        })
        let offset = SketchDimensionInput(value: parameters.planeOffset, formula: feature.expressions.first { $0.field == .planeOffset }?.formula)
        let hasSecond = feature.isMidplaneSketch || feature.isAngledSketch || feature.isThreeVertexSketch
        let angle = planeAngle ?? parameters.planeAngle.map { SketchDimensionInput(value: $0, formula: feature.expressions.first { $0.field == .planeAngle }?.formula) }
        let stationAngle: SketchDimensionInput? = if case .pathNormal(_, _, .customAngle) = support {
            pathAngle ?? parameters.pathAngle.map { SketchDimensionInput(value: $0, formula: feature.expressions.first { $0.field == .pathAngle }?.formula) }
        } else { nil }
        let stationDistance: SketchDimensionInput? = if case .pathNormal(_, _, let position) = support,
                                                          position.usesPathDistance {
            pathDistance ?? parameters.pathDistance.map { value in
                SketchDimensionInput(value: value, formula: feature.expressions.first { $0.field == .pathDistance }?.formula)
            }
        } else { nil }
        let session = SketchSession(id: feature.id, name: feature.name, frame: frame ?? solved?.supportFrame ?? parameters.frame,
                                    support: support, secondSupport: secondSupport ?? (hasSecond ? feature.inputs[1] : nil),
                                    thirdSupport: thirdSupport ?? (feature.isThreeVertexSketch ? feature.inputs[2] : nil),
                                    projectedEdges: feature.projectedEdgeInputs, worldProjectedEdgeIDs: parameters.worldProjectedEdgeIDs,
                                    draft: solved?.solution.sketch ?? parameters.draft,
                                    status: solved?.solution.status, degreesOfFreedom: solved?.solution.degreesOfFreedom,
                                    enabled: feature.enabled, dimensionFormulas: formulas, planeOffset: offset, planeAngle: angle,
                                    pathAngle: stationAngle, pathDistance: stationDistance,
                                    placedFaceAnchor: parameters.usesPlacedFaceSupport ? parameters.frame : nil,
                                    startsNamedPart: startsNamedPart)
        guard refreshProjections, !session.projectedEdges.isEmpty else { showSketch(session); return }
        let needsRepairSession = solved == nil
        run { document in
            let request = document.viewportGeneration
            var refreshed = session
            refreshed.draft.coordinateSpace = if case .datum = support { .datum } else { .planarFace }
            let placed = try session.frame.placed(atSketchOffset: session.planeOffset.value)
            let evaluator = PartEvaluator(geometry: document.geometry)
            var linkFailure: GeometryFailure?
            do {
                let draft = try await evaluator.projectedSketchDraft(refreshed.draft, links: session.projectedEdges,
                                                                     onto: placed, in: document.authoringPart,
                                                                     destinationComponentID: document.componentOwner(ofFeature: session.id),
                                                                     worldProjectedEdgeIDs: session.worldProjectedEdgeIDs)
                let solution = try await document.runSketchSolver(draft)
                guard solution.status.accepted else {
                    throw SketchError.invalid("The projected edges could not solve on the new plane. \(solution.status.rawValue)")
                }
                refreshed.draft = solution.sketch
                refreshed.status = solution.status
                refreshed.degreesOfFreedom = solution.degreesOfFreedom
            } catch {
                try Task.checkCancellation()
                guard request == document.viewportGeneration else { return }
                // A blocked sketch may need both a new support and a new edge.
                // Expose the link editor with the stored draft still unsolved.
                guard needsRepairSession, let failure = error as? GeometryFailure,
                      failure.kind == .reference, !failure.affectedSketchEntities.isEmpty else { throw error }
                linkFailure = failure
            }
            try Task.checkCancellation()
            guard request == document.viewportGeneration else { return }
            document.showSketch(refreshed)
            document.profileIssues = linkFailure?.affectedSketchEntities ?? []
            if let linkFailure {
                let failedLinks = refreshed.draft.entities.filter { linkFailure.affectedSketchEntities.contains($0.id.description) }
                document.sketchTools.replaceSelection(failedLinks.map { SketchRef($0.id, .entity) })
                document.report(linkFailure)
            }
            document.viewportGeneration = UUID()
        }
    }

    private func openHoleEditor(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                                layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) {
        command = holeDraft(feature, parameters, frame: frame, layoutFrame: layoutFrame, support: support, target: target)
    }

    private func holeDraft(_ feature: Feature, _ parameters: HoleParameters, frame: SketchFrame? = nil,
                           layoutFrame: SketchFrame? = nil, support: FeatureInput, target: BodyVersion) -> ModelCommand {
        var editor = ModelCommand(id: feature.id, name: feature.name, enabled: feature.enabled, kind: .hole, target: target, amount: "")
        let layoutSketch: CADID? = if case .profile(let id)? = feature.inputs.last { id } else { nil }
        editor.hole = HoleCommandDraft(parameters, frame: frame, layoutFrame: layoutFrame, support: support, unit: unit, layoutSketch: layoutSketch)
        editor.loadHoleScope(feature)
        if !feature.isSketchPlaneHole { updateHoleEntry(target, replacing: feature.holeTargets.first, in: &editor) }
        if parameters.depth == .toFace { editor.endFace = feature.inputs.dropFirst(2).first }
        if let offset = parameters.endOffset { editor.loadEndOffset(offset, unit: unit) }
        editor.loadPattern(parameters.pattern, unit: unit)
        return editor.usingParameters(parameterValues, expressions: feature.expressions, namesByID: parameterNamesByID,
                                      missingByName: missingParametersByName)
    }

    private func updateHoleEntry(_ entry: BodyVersion, replacing previous: BodyVersion?, in draft: inout ModelCommand) {
        draft.target = entry
        guard let promoted = draft.additionalHoleTargets.firstIndex(where: { $0.bodyId == entry.bodyId }) else { return }
        // Promoting an already selected plate only changes which stock carries the entry.
        if let previous, previous.bodyId != entry.bodyId, commandBodies(for: draft).contains(where: { $0.version == previous }) {
            draft.additionalHoleTargets[promoted] = previous
        } else {
            draft.additionalHoleTargets.remove(at: promoted)
        }
    }

    func scrubCommand(_ input: ModelNumericInput, to value: Double, gesture: UUID?) {
        guard extrusionDepthDrag == nil, let current = command, !isWorking || isPreviewing, confirmation == nil else { return }
        var edited = current
        do {
            linkedModelScrub = try input.scrub(to: value, unit: unit, gesture: gesture, previous: linkedModelScrub, in: &edited)
            if current == edited, inputIssue?.fields.contains(input.field) == true { requestPreview(edited, liveUpdate: true) }
            else { changeCommand(livePreview: true) { $0 = edited } }
        } catch {
            previewMatchesInputs = false
            if isPreviewing { cancelLoad(keepingPreview: true) }
            let issue = ModelInputError(error.localizedDescription, fields: input.field)
            inputIssue = issue; self.error = issue.message
        }
    }

    func changeCommand(livePreview: Bool = false, extrusionGesture: UUID? = nil, _ change: (inout ModelCommand) -> Void) {
        guard extrusionDepthDrag?.token == extrusionGesture, let previous = command,
              !isWorking || isPreviewing, confirmation == nil else { return }
        var value = previous
        change(&value)
        if let support = previous.sketchHandoffFaceTarget, value.target != support || value.isScopedProfileOperation { return }
        if previous.mode != value.mode, value.isScopedProfileOperation { value.target = value.profileOperationTargets.first }
        if let index = value.replacingEdgeIndex {
            let missing = edgeTarget(for: value).map { value.missingEdgeIndices(in: $0) } ?? []
            if !missing.contains(index) { value.replacingEdgeIndex = missing.first }
        }
        let replacingFilletSeed = value.variableFillet && previous.edgeSlots.count == 1 && value.edgeSlots.count == 1
        if previous.target != value.target || (previous.edgeSlots != value.edgeSlots && !replacingFilletSeed) {
            value.filletStartVertex = nil; value.filletEndVertex = nil
        }
        guard value != previous else { return }
        cancelHolePointPlacement()
        if previous.kind == .repeatFeature && previous.repeatSource != value.repeatSource {
            if isPreviewing { cancelLoad(keepingPreview: false) }
            settledPreview = nil
        }
        if previous.target != value.target || previous.edgeSlots != value.edgeSlots { clearEdgeInspection() }
        previewMatchesInputs = false; command = value
        if value.kind == .spurGear { reviewView = .proposed }
        let shouldStopPlacement = (bodyPickRole.map { !value.accepts($0) } ?? false)
            || (stockScopeBeingPicked.map { !$0.isActive(in: value) } ?? false)
            || (isPickingPatternCenter && (previous.profile != value.profile || previous.bodyPatternFrame != value.bodyPatternFrame
                || previous.usesStartOffset != value.usesStartOffset || previous.startOffset != value.startOffset || !canPickPatternCenter))
            || (isPickingPatternCenter && value.kind == .repeatFeature
                && (previous.repeatSource != value.repeatSource || previous.repeatArrangement != value.repeatArrangement))
            || ((isPickingModelPlaneFace || isPickingDraftWalls) && (value.kind == .shell || value.kind == .draft) && previous.target != value.target)
            || (isPickingModelPlaneFace && value.kind == .chamfer && (previous.target != value.target || previous.edgeSlots != value.edgeSlots))
            || (isPickingModelPlaneFace && !value.picksModelFace)
            || (isPickingProfileContour && (previous.profile != value.profile || value.profileCurveIDs == nil || !value.acceptsSelectedContours))
            || (isPickingProfileRegion && (previous.profile != value.profile || !value.usesProfileRegion || !value.acceptsSelectedContours))
            || (sweepPathReplacementIndex != nil && (previous.profile != value.profile || previous.sweep != value.sweep))
            || (isPickingHoleOmissions && (value.hole == nil || previous.patternKind != value.patternKind))
            || (finishFaceEdgeScope != nil && (previous.target != value.target || value.variableFillet || value.replacingEdgeIndex != nil))
            || (holePatternPick.map { !$0.isAvailable(in: value) } ?? false)
        if shouldStopPlacement, stopModelPlacement() { automaticPreview = true }
        if preview == nil && (!profileIssues.isEmpty || previous.needsTarget != value.needsTarget ||
                              previous.target != value.target || previous.booleanTools != value.booleanTools ||
                              previous.isScopedProfileCut != value.isScopedProfileCut || previous.profileCutTargets != value.profileCutTargets ||
                              previous.isScopedProfileJoin != value.isScopedProfileJoin || previous.profileJoinTargets != value.profileJoinTargets ||
                              previous.isScopedHole != value.isScopedHole || previous.additionalHoleTargets != value.additionalHoleTargets ||
                              previous.sketchHoleTargets != value.sketchHoleTargets || previous.hole?.layoutSketch != value.hole?.layoutSketch ||
                              previous.repeatSource != value.repeatSource || previous.repeatTargets != value.repeatTargets ||
                              previous.pointPatternCenters != value.pointPatternCenters ||
                              previous.edgeSlots != value.edgeSlots || previous.profile != value.profile || previous.axis != value.axis
                              || previous.revolveAxisSource != value.revolveAxisSource || previous.revolveAxisEdge != value.revolveAxisEdge
                              || previous.profileCurveIDs != value.profileCurveIDs || previous.usesThinWall != value.usesThinWall
                              || previous.profileRegion != value.profileRegion || previous.usesProfileRegion != value.usesProfileRegion
                              || previous.modelFaceSupport != value.modelFaceSupport
                              || previous.alignmentMovingReference != value.alignmentMovingReference
                              || previous.alignmentFixedReference != value.alignmentFixedReference
                              || previous.transformMode != value.transformMode || previous.chamferReferenceFace != value.chamferReferenceFace
                              || previous.chamferMethod != value.chamferMethod || previous.filletStartVertex != value.filletStartVertex
                              || previous.threadWall != value.threadWall || previous.threadRim != value.threadRim
                              || previous.filletEndVertex != value.filletEndVertex || previous.draftWalls != value.draftWalls
                              || previous.loftProfiles != value.loftProfiles || previous.loftGuide != value.loftGuide || previous.sweep != value.sweep) {
            viewportGeneration = UUID()
        }
        error = nil; inputIssue = nil; profileIssues = []
        if value.awaitsSketchHandoffChoice, isPreviewing || preview != nil { showCommandInputs() }
        if modelPlacement == nil {
            if livePreview { automaticPreview = true }
            if automaticPreview { requestPreview(value, delay: livePreview ? .zero : .milliseconds(100), liveUpdate: livePreview) }
        }
    }

    func setInternalGear(_ enabled: Bool) {
        changeCommand(livePreview: true) { $0.setInternalGear(enabled, unit: unit) }
    }

    func pointPatternChoices(in sketch: CADID?) -> [SketchEntity] {
        sketch.flatMap { authoringPart.sketches[$0]?.solution.sketch.entities.filter(BodyPointPatternParameters.supports) } ?? []
    }

    func hasPointPatternLayout(_ id: CADID) -> Bool {
        guard belongsToActiveComponent(feature: id), let sketch = authoringPart.sketches[id] else { return false }
        var first: Point2?
        for entity in sketch.solution.sketch.entities {
            guard let point = HoleParameters.sketchCenter(in: entity.curve) else { continue }
            if let first {
                if simd_distance(first, point) > SketchSolver.linearTolerance { return true }
            } else { first = point }
        }
        return false
    }

    // Concentric geometry represents one station. Preserve an explicitly chosen seed
    // even when a different curve at its position appears earlier in the sketch.
    func initialPointPatternCenters(in sketch: CADID?, seed: CADID? = nil) -> [CADID] {
        var choices = pointPatternChoices(in: sketch)
        if let seed, let index = choices.firstIndex(where: { $0.id == seed }) {
            let first = choices.remove(at: index)
            choices.insert(first, at: 0)
        }
        var points: [Point2] = [], centers: [CADID] = []
        for entity in choices {
            guard let point = HoleParameters.sketchCenter(in: entity.curve),
                  !points.contains(where: { simd_distance($0, point) <= SketchSolver.linearTolerance }) else { continue }
            if centers.count == BodyPointPatternParameters.countRange.upperBound { return Array(centers.prefix(1)) }
            points.append(point)
            centers.append(entity.id)
        }
        return centers
    }

    func setPointPatternSeed(_ id: CADID) {
        guard let command, command.kind == .pointPattern, command.pointPatternCenters.first != id else { return }
        let choices = pointPatternChoices(in: command.profile)
        guard let entity = choices.first(where: { $0.id == id }),
              let point = HoleParameters.sketchCenter(in: entity.curve) else { return }
        let coincident = Set(choices.compactMap { item -> CADID? in
            guard let other = HoleParameters.sketchCenter(in: item.curve),
                  simd_distance(point, other) <= SketchSolver.linearTolerance else { return nil }
            return item.id
        })
        var centers = command.pointPatternCenters.filter { !coincident.contains($0) }
        if let first = centers.first, first == command.pointPatternCenters.first,
           centers.count == BodyPointPatternParameters.countRange.upperBound || !choices.contains(where: { $0.id == first }) {
            centers.removeFirst()
        }
        setPointPatternCenters([id] + centers)
    }

    func setPointPatternCenters(_ ids: [CADID]) {
        guard command?.kind == .pointPattern, !ids.isEmpty, ids.count <= BodyPointPatternParameters.countRange.upperBound else { return }
        changeCommand { $0.pointPatternCenters = ids }
    }

    func lookAtPointPatternLayout() {
        guard let command, command.kind == .pointPattern, let id = command.profile, let sketch = authoringPart.sketches[id] else { return }
        let manifest = authoringPart.package.manifest
        let owner = manifest.features.first { $0.id == id }?.componentID
        lookAt(normal: viewportFrame(sketch.frame, owner: owner, manifest: manifest).normal, animated: true)
    }

    func pathPatternCurves(in sketch: CADID?) -> [SketchEntity] {
        sketch.flatMap { authoringPart.sketches[$0]?.solution.sketch.entities.filter(BodyPathPatternParameters.supports) } ?? []
    }

    func setPathPatternCurve(_ entity: CADID?, in profile: CADID?) {
        guard let command, command.kind == .pathPattern else { return }
        if let profile {
            guard hasComponentProfile(profile),
                  authoringPart.package.manifest.features.prefix(while: { $0.id != command.id }).contains(where: { $0.id == profile }),
                  entity.map({ id in pathPatternCurves(in: profile).contains { $0.id == id } }) ?? true else { return }
        } else if entity != nil { return }
        changeCommand {
            $0.profile = profile
            $0.pathPatternEntity = entity
            updatePathPatternRoute(&$0)
        }
    }

    func fittedPathMetrics(for command: ModelCommand) -> PathPatternMetrics? {
        guard command.kind == .pathPattern, let profile = command.profile,
              let sketch = authoringPart.sketches[profile]?.solution.sketch else { return nil }
        var fitted = command
        fitted.fixedPathPitch = false
        guard let path = try? fitted.pathPatternParameters(unit: unit) else { return nil }
        return try? PathPatternMetrics(path, in: sketch)
    }

    func setFixedPathPitch(_ enabled: Bool) {
        guard let command, command.kind == .pathPattern, command.fixedPathPitch != enabled else { return }
        changeCommand(livePreview: command.target != nil && command.pathPatternEntity != nil) { draft in
            if enabled, draft.pathPitch.isEmpty {
                let metrics = fittedPathMetrics(for: draft)
                let pitch = metrics.map { min($0.spacing, $0.maximumPitch) } ?? 1
                draft.loadPathPitch(max(SketchParameters.pathDistanceRange.lowerBound, pitch), unit: unit)
            } else {
                // Keep a previous pitch or formula available when comparing layouts.
                draft.fixedPathPitch = enabled
            }
        }
    }

    func setVariablePathPitch(_ enabled: Bool) {
        guard let command, command.kind == .pathPattern, command.fixedPathPitch, command.variablePathPitch != enabled else { return }
        changeCommand(livePreview: command.target != nil && command.pathPatternEntity != nil) { draft in
            draft.variablePathPitch = enabled
            guard enabled, draft.pathEndPitch.isEmpty, let input = numericInput(.pathEndPitch, for: draft) else { return }
            let minimum = SketchParameters.pathDistanceRange.lowerBound
            let start = max(minimum, (try? draft.dimensionValue(.pathDistance, unit: unit)) ?? 1)
            let limit = input.bounds(at: start).upperBound
            // Preserve the first pitch and any formula. Tighten the spacing on a path that is already full.
            let end = limit >= start * 1.5 ? start * 1.5 : min(limit, start * 0.75)
            input.setExact(max(minimum, end), unit: unit, in: &draft)
        }
    }

    func setConnectedPathPattern(_ enabled: Bool) {
        guard let command, command.kind == .pathPattern, enabled != command.connectedPathPattern else { return }
        changeCommand(livePreview: command.target != nil && command.pathPatternEntity != nil) {
            $0.connectedPathPattern = enabled
            // Toggling the mode for comparison keeps an existing route intact.
            if enabled, $0.pathPatternContinuation.isEmpty { updatePathPatternRoute(&$0) }
            else { $0.pathPatternIssue = nil }
        }
    }

    func retracePathPattern() {
        guard let command, command.kind == .pathPattern, command.connectedPathPattern else { return }
        changeCommand(livePreview: command.target != nil) { updatePathPatternRoute(&$0) }
    }

    // Only explicit picks and retraces may replace an authored sequence.
    private func updatePathPatternRoute(_ draft: inout ModelCommand) {
        draft.pathPatternContinuation = []
        draft.pathPatternIssue = nil
        guard draft.connectedPathPattern, let first = draft.pathPatternEntity, let profile = draft.profile,
              let sketch = authoringPart.sketches[profile]?.solution.sketch else { return }
        do {
            draft.pathPatternContinuation = try BodyPathPatternParameters.connectedContinuation(in: sketch, startingAt: first)
        } catch {
            draft.pathPatternIssue = error.localizedDescription
        }
    }

    func setCommandProfile(_ profile: CADID?) {
        guard let command, command.sketchHandoff == nil, command.kind.usesProfile else { return }
        if command.kind == .pointPattern {
            guard command.profile != profile else { return }
            if let profile {
                guard hasPointPatternLayout(profile),
                      authoringPart.package.manifest.features.prefix(while: { $0.id != command.id }).contains(where: { $0.id == profile }) else { return }
            }
            let centers = initialPointPatternCenters(in: profile)
            changeCommand { $0.profile = profile; $0.pointPatternCenters = centers }
            return
        }
        guard profile.map(hasComponentProfile) ?? true else { return }
        if command.kind == .loft { setLoftProfile(profile, at: command.loftSectionIndex); return }
        if command.kind == .sweep { setSweepSection(profile); return }
        guard command.profile != profile else { return }
        if command.kind == .pathPattern {
            setPathPatternCurve(pathPatternCurves(in: profile).first?.id, in: profile)
            return
        }
        changeCommand {
            $0.profile = profile
            if $0.profileCurveIDs != nil { $0.profileCurveIDs = [] }
            $0.profileRegion = nil
            if $0.kind == .revolve { $0.axis = axes(in: profile).first?.id }
        }
    }

    var profileContourOptions: [ProfileContour] {
        guard let command, command.acceptsSelectedContours, let ids = command.profileCurveIDs,
              let profile = command.profile, let draft = authoringPart.sketches[profile]?.solution.sketch else { return [] }
        let options = ProfileContour.closed(in: draft), selection = Set(ids)
        let represented = Set(options.filter { selection.isSuperset(of: $0.entities) }.flatMap(\.entities))
        guard represented != selection else { return options }
        // Keep a previously selected contour available if its curves still close on their own.
        var subset = draft; subset.entities.removeAll { !selection.contains($0.id) }
        return options + ProfileContour.closed(in: subset).filter { !represented.isSuperset(of: $0.entities) }
    }

    func unavailableProfileCurves(among contours: [ProfileContour]) -> Set<CADID> {
        guard let command, command.acceptsSelectedContours, let ids = command.profileCurveIDs, !ids.isEmpty,
              let profile = command.profile, authoringPart.sketches[profile] != nil else { return [] }
        let selected = Set(ids)
        let closedCurves = contours.lazy.filter { selected.isSuperset(of: $0.entities) }.flatMap(\.entities)
        return selected.subtracting(closedCurves)
    }

    func removeUnavailableProfileCurves() {
        let unavailable = unavailableProfileCurves(among: profileContourOptions)
        guard !unavailable.isEmpty else { return }
        changeCommand { $0.profileCurveIDs?.removeAll(where: unavailable.contains) }
    }

    func setUsesSelectedContours(_ enabled: Bool) {
        setProfileGeometry(enabled ? .contours : .whole)
    }

    func setProfileGeometry(_ mode: ModelCommand.ProfileGeometryMode) {
        guard let command, command.sketchHandoff == nil, command.acceptsSelectedContours, command.profileGeometryMode != mode else { return }
        changeCommand {
            $0.profileCurveIDs = mode == .contours ? [] : nil
            $0.usesProfileRegion = mode == .region
            $0.profileRegion = nil
        }
    }

    private func profileRegions(for profile: CADID) -> Result<[SketchRegion], Error> {
        let source = authoringPart
        if let cache = profileRegionCache, cache.evaluation == source.evaluationID, cache.profile == profile { return cache.result }
        let result = Result { try source.sketches[profile].map { try SketchRegions.find(in: $0.solution.sketch) } ?? [] }
        profileRegionCache = (source.evaluationID, profile, result)
        return result
    }

    var profileRegionOptions: [SketchRegion] {
        guard let command, command.acceptsSelectedContours, let profile = command.profile else { return [] }
        return (try? profileRegions(for: profile).get()) ?? []
    }

    var profileRegionIssue: String? {
        guard let command, command.acceptsSelectedContours, command.usesProfileRegion, let profile = command.profile else { return nil }
        switch profileRegions(for: profile) {
        case .failure(let error): return error.localizedDescription
        case .success(let options):
            if let reference = command.profileRegion, !options.contains(where: { $0.reference == reference }) {
                return "The selected region is no longer available. Choose a replacement."
            }
            return options.isEmpty ? "This sketch has no closed regions." : nil
        }
    }

    private var selectedProfileRegion: SketchRegion? {
        guard let command, command.acceptsSelectedContours, command.usesProfileRegion, let reference = command.profileRegion else { return nil }
        return profileRegionOptions.first { $0.reference == reference }
    }

    func setSelectedProfileRegion(_ reference: SketchRegionReference?) {
        guard command?.acceptsSelectedContours == true, command?.usesProfileRegion == true,
              reference == nil || profileRegionOptions.contains(where: { $0.reference == reference }) else { return }
        if command?.sketchHandoff != nil, reference != nil {
            _ = stopModelPlacement()
            changeCommand(livePreview: true) { $0.profileRegion = reference }
        } else {
            changeCommand { $0.profileRegion = reference }
        }
    }

    func toggleProfileRegionPicking() {
        guard command?.usesProfileRegion == true, !fileFinalizing, confirmation == nil, !isWorking || isPreviewing else { return }
        if isPickingProfileRegion { if stopModelPlacement() { previewCommand() }; return }
        if !profileRegionOptions.isEmpty { beginModelPlacement(.profileRegion) }
    }

    var pickedProfileRegionFrame: SketchFrame? {
        guard isPickingProfileRegion, let profile = command?.profile else { return nil }
        return authoringPart.sketches[profile]?.frame
    }

    func selectProfileRegion(at point: SIMD3<Double>, generation: UUID) {
        guard generation == viewportGeneration, let frame = pickedProfileRegionFrame else { return }
        let offset = point - frame.origin
        let local = Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
        let hits = profileRegionOptions.filter { $0.contains(local) }
        guard hits.count == 1, let region = hits.first else { return }
        let guided = command?.sketchHandoff != nil
        setSelectedProfileRegion(region.reference)
        if !guided {
            _ = stopModelPlacement()
            previewCommand()
        }
    }

    func toggleProfileContour(_ id: CADID) {
        guard let ids = command?.profileCurveIDs, let contour = profileContourOptions.first(where: { $0.id == id }) else { return }
        var selected = Set(ids)
        if selected.isSuperset(of: contour.entities) { selected.subtract(contour.entities) } else { selected.formUnion(contour.entities) }
        changeCommand(livePreview: command?.sketchHandoff != nil) { $0.profileCurveIDs = selected.sorted() }
    }

    func clearProfileContours() {
        if command?.acceptsSelectedContours == true, command?.profileCurveIDs != nil { changeCommand { $0.profileCurveIDs = [] } }
    }

    func toggleProfileContourPicking() {
        guard let ids = command?.profileCurveIDs, !fileFinalizing, confirmation == nil, !isWorking || isPreviewing else { return }
        if isPickingProfileContour { if stopModelPlacement() { previewCommand() }; return }
        guard !profileContourOptions.isEmpty else { return }
        beginModelPlacement(.profileContours(ids))
    }

    func setLoftProfile(_ profile: CADID?, at index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index),
              profile.map({ loftProfileAvailable($0, at: index, in: command) }) ?? true else { return }
        changeCommand { $0.loftProfiles[index] = profile; $0.loftSectionIndex = index }
    }

    func setLoftHollow(_ enabled: Bool) {
        guard let command, command.kind == .loft, command.loftHollow != enabled else { return }
        changeCommand {
            $0.loftHollow = enabled
            if enabled && $0.amount.isEmpty { $0.storedAmount = 1; $0.amount = $0.exactDimensionText(1, for: .amount, unit: unit) }
        }
    }

    func isLoftRail(_ id: CADID) -> Bool {
        guard let curves = authoringPart.sketches[id]?.solution.sketch.entities.filter(\.contributesToProfile),
              (1...14).contains(curves.count) else { return false }
        return curves.allSatisfy { if case .spline = $0.curve { return true }; return false }
    }

    func loftProfileAvailable(_ id: CADID, at index: Int, in command: ModelCommand) -> Bool {
        hasComponentProfile(id)
            && authoringPart.package.manifest.features.prefix { $0.id != command.id }.contains { $0.id == id }
            && id != command.loftGuide
            && !command.loftProfiles.enumerated().contains { $0.offset != index && $0.element == id }
    }

    func focusLoftSection(_ index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index), !isWorking, confirmation == nil else { return }
        self.command?.loftSectionIndex = index; viewportGeneration = UUID()
    }

    var viewportLoftSectionOutline: (sketch: CADID, invalid: Bool)? {
        guard confirmation == nil, let id = inspectedLoftSection,
              command?.kind == .loft, command?.editingProfile == id else { return nil }
        return (id, inputIssue?.subshapeKey == id.description)
    }

    private func loftSection(at index: Int?) -> (id: CADID, sketch: EvaluatedSketch)? {
        guard let command, command.kind == .loft, confirmation == nil, !isWorking else { return nil }
        let index = index ?? command.loftSectionIndex
        guard command.loftProfiles.indices.contains(index), let id = command.loftProfiles[index],
              let sketch = authoringPart.sketches[id],
              hasProfileGeometry(id) else { return nil }
        return (id, sketch)
    }

    func canLookAtLoftSection(at index: Int? = nil) -> Bool { loftSection(at: index) != nil }

    func lookAtLoftSection(at index: Int? = nil, animated: Bool = true) {
        guard let (id, sketch) = loftSection(at: index) else { return }
        var bounds = ViewBounds()
        for entity in sketch.solution.sketch.entities where entity.contributesToProfile {
            let outline = ViewportSketch(reference: .init(profile: id, entity: entity.id, isAxis: false),
                                         curve: entity.curve, frame: sketch.frame)
            for point in outline.extentPoints { bounds.include(point) }
        }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        if let index { focusLoftSection(index) }
        inspectedLoftSection = id; viewportGeneration = UUID()
        lookAt(normal: sketch.frame.normal, fitting: (minimum, maximum), animated: animated)
    }

    func hideLoftSectionOutline() {
        guard inspectedLoftSection != nil else { return }
        inspectedLoftSection = nil; viewportGeneration = UUID()
    }

    func addLoftSection() {
        guard let command, command.kind == .loft, command.loftProfiles.count < Feature.loftSectionCount.upperBound else { return }
        changeCommand { let index = $0.loftProfiles.count - 1; $0.loftProfiles.insert(nil, at: index); $0.loftSectionIndex = index }
    }

    func removeLoftSection(_ index: Int) {
        guard let command, command.kind == .loft, command.loftProfiles.count > Feature.loftSectionCount.lowerBound,
              command.loftProfiles.indices.contains(index) else { return }
        changeCommand { $0.loftProfiles.remove(at: index); $0.loftSectionIndex = min(index, $0.loftProfiles.count - 1) }
    }

    func moveLoftSection(_ index: Int, by step: Int) {
        let destination = index + step
        guard let command, command.kind == .loft, command.loftProfiles.indices.contains(index),
              command.loftProfiles.indices.contains(destination) else { return }
        changeCommand { $0.loftProfiles.swapAt(index, destination); $0.loftSectionIndex = destination }
    }

    func loftPlanePositions(in command: ModelCommand) -> [Double?] {
        let frames = command.loftProfiles.map { $0.flatMap { authoringPart.sketches[$0]?.frame } }
        guard let first = frames.first ?? nil else { return frames.map { _ in nil } }
        return frames.map { frame in
            guard let frame, simd_length(simd_cross(first.normal, frame.normal)) <= 1e-9 else { return nil }
            return simd_dot(frame.origin - first.origin, first.normal)
        }
    }

    struct PolygonLoftTurns {
        let sides: Int
        let radians: [Double]
        var limit: Double { .pi / Double(sides) }
        func isAmbiguous(at span: Int) -> Bool { abs(radians[span]) >= limit - 1e-12 }
    }

    private func loftSections(in command: ModelCommand) -> [(id: CADID, draft: SketchDraft, frame: SketchFrame)]? {
        guard command.kind == .loft else { return nil }
        var sections: [(id: CADID, draft: SketchDraft, frame: SketchFrame)] = []
        for profile in command.loftProfiles {
            guard let id = profile, let sketch = authoringPart.sketches[id] else { return nil }
            sections.append((id, sketch.solution.sketch, sketch.frame))
        }
        return sections
    }

    func polygonLoftTurns(in command: ModelCommand) -> PolygonLoftTurns? {
        guard command.loftGuide == nil, let sections = loftSections(in: command),
              let first = sections.first, let turns = GeometryService.polygonLoftTurns(sections),
              turns.count == sections.count - 1 else { return nil }
        return PolygonLoftTurns(sides: first.draft.entities.filter(\.contributesToProfile).count, radians: turns)
    }

    func polygonCircleLoftSides(in command: ModelCommand) -> Int? {
        guard let sections = loftSections(in: command) else { return nil }
        return GeometryService.polygonCircleLoftSides(sections)
    }

    private var loftOrderByPlane: [Int]? {
        guard let command, command.kind == .loft, command.loftProfiles.count > 2 else { return nil }
        let positions = loftPlanePositions(in: command).compactMap { $0 }
        guard positions.count == command.loftProfiles.count, let first = positions.first, let last = positions.last else { return nil }
        let order = positions.indices.sorted { first < last ? positions[$0] < positions[$1] : positions[$0] > positions[$1] }
        guard order != Array(positions.indices), zip(order, order.dropFirst()).allSatisfy({ abs(positions[$0] - positions[$1]) >= 0.001 }) else { return nil }
        return order
    }

    var canOrderLoftSectionsByPlane: Bool { (!isWorking || isPreviewing) && confirmation == nil && loftOrderByPlane != nil }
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
        changeCommand { $0.loftProfiles.reverse(); $0.loftSectionIndex = $0.loftProfiles.count - 1 - $0.loftSectionIndex }
    }

    func sweepPathSegments(in sketch: CADID?) -> [SketchEntity] {
        sketch.flatMap { authoringPart.sketches[$0]?.solution.sketch.entities.filter(SweepParameters.isPathSegment) } ?? []
    }

    func sweepPathReplacementOptions(for draft: SweepCommandDraft, at index: Int) -> [SketchEntity] {
        guard draft.pathEntities.indices.contains(index) else { return [] }
        return draft.replacementOptions(from: sweepPathSegments(in: draft.pathSketch))
    }

    var viewportSweepPathReplacements: Set<ViewportSketchPath.Reference>? {
        guard let index = sweepPathReplacementIndex, let draft = command?.sweep, let path = draft.pathSketch else { return nil }
        return Set(sweepPathReplacementOptions(for: draft, at: index).map { .init(profile: path, entity: $0.id, isAxis: false) })
    }

    func toggleSweepPathReplacement(at index: Int) {
        if sweepPathReplacementIndex == index {
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if let command, command.kind == .sweep, !isWorking || isPreviewing, confirmation == nil,
                  !sweepPathReplacementOptions(for: command.sweep, at: index).isEmpty {
            beginModelPlacement(.sweepPathSegment(index), includingAutomatic: true)
            reframeCommandIfOffscreen()
        }
    }

    func replaceSweepPathSegment(at index: Int, with replacement: CADID) {
        guard let command, command.kind == .sweep, !isWorking || isPreviewing, confirmation == nil,
              sweepPathReplacementOptions(for: command.sweep, at: index).contains(where: { $0.id == replacement }) else { return }
        commitPlacementChange {
            $0.sweep.pathEntities[index] = replacement
            $0.sweep.picking = .path
            $0.sweep.routeIssue = nil
        }
    }

    func sweepSketchAvailable(_ id: CADID, as role: SweepCommandDraft.Picking, in command: ModelCommand) -> Bool {
        guard belongsToActiveComponent(feature: id),
              authoringPart.package.manifest.features.prefix(while: { $0.id != command.id }).contains(where: { $0.id == id }) else { return false }
        return role == .section ? id != command.sweep.pathSketch && sweepSectionCenter(for: id) != nil
            : id != command.profile && !sweepPathSegments(in: id).isEmpty
    }

    func focusSweepReference(_ picking: SweepCommandDraft.Picking) {
        guard command?.kind == .sweep, !isWorking, confirmation == nil, sweepPathReplacementIndex == nil else { return }
        command?.sweep.picking = picking; viewportGeneration = UUID()
    }

    func setSweepSection(_ id: CADID?) {
        guard let command, command.kind == .sweep, command.profile != id,
              id.map({ sweepSketchAvailable($0, as: .section, in: command) }) ?? true else { return }
        changeCommand { draft in
            draft.profile = id; draft.sweep.picking = .section
            // Keep an authored route intact while Preview validates the new section against it.
            let needsInitialTrace = draft.sweep.route == .connected && draft.sweep.pathEntities.count == 1
            if draft.sweep.pathEntities.isEmpty || needsInitialTrace {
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
            draft.sweep.pathSketch = id; draft.sweep.picking = .path
            updateSweepRoute(&draft, startingAt: first ?? suggestedSweepStart(for: draft))
        }
    }

    func setSweepStart(_ first: CADID?) {
        guard let command, command.kind == .sweep,
              first.map({ id in sweepPathSegments(in: command.sweep.pathSketch).contains { $0.id == id } }) ?? true else { return }
        changeCommand { $0.sweep.picking = .path; updateSweepRoute(&$0, startingAt: first) }
    }

    func setSweepHollow(_ enabled: Bool) {
        guard let command, command.kind == .sweep, command.sweep.hollow != enabled else { return }
        changeCommand { $0.setSweepHollow(enabled, unit: unit) }
    }

    func setSweepWallPlacement(_ placement: SweepParameters.WallPlacement) {
        guard let command, command.kind == .sweep, command.sweep.hollow, command.sweep.wallPlacement != placement else { return }
        changeCommand { $0.sweep.wallPlacement = placement }
    }

    func setSweepRoute(_ route: SweepCommandDraft.Route) {
        guard command?.kind == .sweep, route != command?.sweep.route else { return }
        changeCommand { $0.sweep.route = route; updateSweepRoute(&$0, startingAt: $0.sweep.pathEntities.first) }
    }

    func sweepSectionProfile(for id: CADID?) -> SweepParameters.SectionProfile? {
        id.flatMap { authoringPart.sketches[$0].flatMap { SweepParameters.sectionProfile(in: $0.solution.sketch) } }
    }
    private func sweepSectionCenter(for id: CADID?) -> SIMD3<Double>? {
        guard let id, let frame = authoringPart.sketches[id]?.frame, let profile = sweepSectionProfile(for: id) else { return nil }
        return frame.world(profile.center)
    }
    var canLookAtSweepSection: Bool { command?.kind == .sweep && confirmation == nil && sweepSectionProfile(for: command?.profile) != nil }

    func lookAtSweepSection(animated: Bool = true) {
        guard canLookAtSweepSection, let command, let profile = command.profile, let section = authoringPart.sketches[profile] else { return }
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
        lookAt(normal: facing, animated: animated)
    }

    private func sweepCenterInPath(for command: ModelCommand) -> Point2? { sweepCenterInPath(section: command.profile, path: command.sweep.pathSketch) }
    private func sweepCenterInPath(section: CADID?, path: CADID?) -> Point2? {
        guard let center = sweepSectionCenter(for: section), let path, let frame = authoringPart.sketches[path]?.frame else { return nil }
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
            if entity.curve.kind == .circle, let draft { return SweepParameters.pathIsClosed(in: draft, entities: [entity.id], startingNear: center) }
            return [entity.curve.point(.start), entity.curve.point(.end)].contains { $0.map { simd_distance($0, center) <= SketchSolver.linearTolerance } ?? false }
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
        changeCommand { $0.setSweepExtent(extent, unit: unit) }
    }
    func setRevolveDirection(_ direction: ModelCommand.RevolveDirection) {
        guard let command, command.kind == .revolve, command.revolveDirection != direction else { return }
        changeCommand { $0.setRevolveDirection(direction, unit: unit) }
    }
    func setSweepDirection(_ direction: ExtrudeParameters.Direction) {
        guard let command, command.acceptsSweepExtent, direction.supports(command.sweepExtent) else { return }
        changeCommand { $0.setSweepDirection(direction, unit: unit) }
    }
    func setUsesStartOffset(_ enabled: Bool) {
        if let command, command.acceptsSweepExtent, command.usesStartOffset != enabled { changeCommand { $0.setUsesStartOffset(enabled, unit: unit) } }
    }
    func setUsesThinWall(_ enabled: Bool) {
        if let command, command.acceptsThinWall, command.usesThinWall != enabled { changeCommand { $0.setUsesThinWall(enabled, unit: unit) } }
    }

    private var thinWallPath: (closed: Bool, anchor: CADID?)? {
        guard let command, command.usesThinWall, let profile = command.profile,
              let sketch = authoringPart.sketches[profile] else { return nil }
        return try? sketch.solution.sketch.thinWallPath()
    }

    var thinWallPlacementOptions: [ThinWallPlacement] {
        guard command?.usesThinWall == true else { return [] }
        guard let path = thinWallPath else { return [.centered] }
        return path.closed ? [.centered, .inside, .outside] : [.centered, .left, .right]
    }

    func setThinWallPlacement(_ placement: ThinWallPlacement) {
        guard let command, thinWallPlacementOptions.contains(placement) else { return }
        let anchor: CADID?
        if placement == .left || placement == .right {
            let saved = thinWallAnchorMissing ? nil : command.thinWallAnchor
            guard let id = saved ?? thinWallPath?.anchor else { return }
            anchor = id
        } else { anchor = nil }
        changeCommand {
            $0.thinWallPlacement = placement
            $0.thinWallAnchor = anchor
        }
    }

    func flipThinWallPlacement() {
        guard let command else { return }
        switch command.thinWallPlacement {
        case .centered: break
        case .inside: setThinWallPlacement(.outside)
        case .outside: setThinWallPlacement(.inside)
        case .left: setThinWallPlacement(.right)
        case .right: setThinWallPlacement(.left)
        }
    }

    var thinWallAnchorMissing: Bool {
        guard let command, command.usesThinWall, let id = command.thinWallAnchor,
              let profile = command.profile, let sketch = authoringPart.sketches[profile] else { return false }
        return !sketch.solution.sketch.entities.contains { $0.id == id && $0.contributesToProfile }
    }

    struct ThinWallGuide {
        let center, tangent, left: SIMD3<Double>
        let placement: ThinWallPlacement
    }

    var viewportThinWallGuide: ThinWallGuide? {
        guard showsModelInputs, let command, command.usesThinWall, let profile = command.profile,
              let sketch = authoringPart.sketches[profile], let path = thinWallPath, !path.closed,
              let id = (thinWallAnchorMissing ? nil : command.thinWallAnchor) ?? path.anchor,
              let entity = sketch.solution.sketch.entities.first(where: { $0.id == id && $0.contributesToProfile }),
              let startFrame = profilePatternFrame(for: command, from: sketch.frame) else { return nil }
        let center, tangent: Point2
        switch entity.curve {
        case .line(let a, let b):
            center = (a + b) / 2
            tangent = simd_normalize(b - a)
        case .arc(let origin, let radius, let start, let sweep):
            let angle = start + sweep / 2
            let radial = Point2(cos(angle), sin(angle))
            center = origin + radius * radial
            tangent = (sweep > 0 ? 1.0 : -1.0) * Point2(-radial.y, radial.x)
        default: return nil
        }
        let manifest = authoringPart.package.manifest
        let owner = manifest.features.first { $0.id == profile }?.componentID
        let frame = viewportFrame(startFrame, owner: owner, manifest: manifest)
        let forward = tangent.x * frame.xDirection + tangent.y * frame.yDirection
        return ThinWallGuide(center: frame.world(center), tangent: forward, left: simd_cross(frame.normal, forward),
                             placement: command.thinWallPlacement)
    }
    func previewCommand() { guard let command, canPreviewCommand else { return }; automaticPreview = true; requestPreview(command) }

    func toggleHolePatternPick(_ pick: HolePatternPick) {
        guard let command, pick.isAvailable(in: command), confirmation == nil, !isWorking || isPreviewing else { return }
        if holePatternPick == pick {
            inputIssue = nil
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else { beginModelPlacement(.holePattern(pick)) }
    }

    var currentHolePatternCuts: HoleCutPositions? {
        guard canApplyPreview, let feature = previewFeature, case .hole(let hole) = feature.parameters,
              hole.pattern != nil, let diagnostics = preview?.result.patternCutDiagnostics[feature.id] else { return nil }
        return HoleCutPositions(hole: hole, diagnostics: diagnostics)
    }

    var canPickHoleOmissions: Bool {
        guard let command, let target = command.target, command.hole != nil, confirmation == nil, !isWorking || isPreviewing,
              let guide = command.holePlacementGuide(unit: unit), guide.patternedCenters.count > 1 else { return false }
        return commandBodies(for: command).contains { $0.version == target }
    }

    func toggleHoleOmissionPicking() {
        if isPickingHoleOmissions { if stopModelPlacement() { previewCommand() }; return }
        guard canPickHoleOmissions, let hole = command?.hole else { return }
        beginModelPlacement(.holeOmissions(hole.omittedPositions), includingAutomatic: true)
    }

    func toggleHolePatternPosition(_ position: HolePatternPosition) {
        guard !position.isSeed, let command, let hole = command.hole else { return }
        if hole.omittedPositions.contains(position) { changeCommand { $0.hole?.omittedPositions.remove(position) } }
        else if let pattern = try? command.repetitionPattern(unit: unit), pattern.holePositions.contains(position) {
            changeCommand { $0.hole?.omittedPositions.insert(position) }
        }
    }

    func restoreHolePatternPositions() { changeCommand { $0.hole?.omittedPositions = [] } }

    private enum PatternCenterPlane {
        case datum(DatumPlane), sketch(SketchDraft, frame: SketchFrame, usesStartOffset: Bool), face(SketchFrame)
        var frame: SketchFrame {
            switch self { case .datum(let p): SketchFrame(p); case .sketch(_, let f, _): f; case .face(let f): f }
        }
        var coordinateSpace: SketchCoordinateSpace {
            switch self { case .datum: .datum; case .sketch(let d, _, _): d.coordinateSpace; case .face: .planarFace }
        }
        var label: String {
            switch self {
            case .datum(let p): "\(p.rawValue) datum"
            case .sketch(_, _, let offset): offset ? "start plane" : "sketch plane"
            case .face: "pattern plane"
            }
        }
    }

    private var patternCenterPlane: PatternCenterPlane? {
        guard let command, confirmation == nil, !isWorking || isPreviewing else { return nil }
        if command.kind == .repeatFeature {
            guard command.repeatArrangement == .circular,
                  !command.repeatCenterHasExpressions || command.allowsRepeatLiteralPlacement,
                  let frame = repeatSourceFrame(for: command) else { return nil }
            if let source = authoringPart.package.manifest.features.first(where: { $0.id == command.repeatSource }),
               case .extrude(let extrusion) = source.parameters, case .profile(let id)? = source.inputs.first,
               let sketch = authoringPart.sketches[id] {
                return .sketch(sketch.solution.sketch, frame: frame, usesStartOffset: extrusion.startOffset != nil)
            }
            return .face(frame)
        }
        guard command.patternKind == .circular else { return nil }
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
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if canPickPatternCenter {
            beginModelPlacement(.patternCenter)
        }
    }

    var canPickModelPlaneFace: Bool {
        guard let command, command.picksModelFace, confirmation == nil, !fileFinalizing, !isWorking || isPreviewing else { return false }
        switch command.kind {
        case .shell: return !command.sealedShell && (command.target.map { !shellOpeningChoices(for: $0).isEmpty } ?? false)
        case .chamfer: return !chamferReferenceFaces.isEmpty
        case .draft: return command.target != nil
        case .bodyPattern: return !midplaneBodies(before: command.id).isEmpty
        case .transform: return !alignmentBodies(for: .moving, command: command).isEmpty || !alignmentBodies(for: .fixed, command: command).isEmpty
        default: return !command.isToFace || !sweepEndFaceBodies(for: command).isEmpty
        }
    }

    var chamferReferenceFaces: [(ordinal: UInt32, key: String)] {
        guard let command, command.usesChamferReferenceFace, let body = edgeTarget(for: command) else { return [] }
        return chamferReferenceFaceOrdinals.compactMap { ordinal in body.scene.mesh.faceReferences[ordinal].map { (ordinal, $0) } }
    }

    func setChamferMethod(_ method: ModelCommand.ChamferMethod) {
        if command?.kind == .chamfer { changeCommand { $0.setChamferMethod(method, unit: unit) } }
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

    func setFilletMiddleRadius(_ enabled: Bool) {
        guard let command, command.kind == .fillet, command.variableFillet, command.hasMiddleRadius != enabled else { return }
        if enabled { appendFilletStation() }
        else { changeCommand { $0.loadFilletStations([], unit: unit) } }
    }

    func appendFilletStation() {
        guard let command else { return }
        insertFilletStation(at: command.filletStationCount)
    }

    func insertFilletStation(at index: Int) {
        changeCommand { $0.insertFilletStation(at: index, unit: unit) }
    }

    func removeFilletStation(at index: Int) {
        guard command?.kind == .fillet, command?.variableFillet == true else { return }
        changeCommand { $0.removeFilletStation(at: index) }
    }

    var orientedVariableFilletEndpoints: (start: VariableFilletEndpoint, end: VariableFilletEndpoint)? {
        guard let command, command.variableFillet, let contour = variableFilletContour else { return nil }
        if command.filletStartVertex == contour.start.key, command.filletEndVertex == contour.end.key { return (contour.start, contour.end) }
        if command.filletStartVertex == contour.end.key, command.filletEndVertex == contour.start.key { return (contour.end, contour.start) }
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
        if let e = orientedVariableFilletEndpoints { changeCommand { $0.filletStartVertex = e.end.key; $0.filletEndVertex = e.start.key } }
    }

    func useCurrentVariableFilletEnds() {
        if let c = variableFilletContour { changeCommand { $0.filletStartVertex = c.start.key; $0.filletEndVertex = c.end.key } }
    }

    private func resolveVariableFilletEndpoints() {
        variableFilletEndpointTask?.cancel(); variableFilletEndpointTask = nil
        variableFilletContour = nil; isCheckingVariableFilletEndpoints = false; variableFilletEndpointIssue = nil
        guard let command, command.variableFillet, command.edgeSlots.count == 1,
              let body = edgeTarget(for: command), let key = command.resolvedEdgeKeys(in: body).first else { return }
        isCheckingVariableFilletEndpoints = true
        variableFilletEndpointTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let contour = try await geometry.variableFilletContour(on: body.scene.solid, edge: key)
                try Task.checkCancellation()
                variableFilletContour = contour; isCheckingVariableFilletEndpoints = false
                if self.command?.filletStartVertex == nil, self.command?.filletEndVertex == nil { useCurrentVariableFilletEnds() }
                else if automaticPreview { previewCommand() }
            } catch {
                guard !Task.isCancelled else { return }
                isCheckingVariableFilletEndpoints = false; variableFilletEndpointIssue = error.localizedDescription
            }
            variableFilletEndpointTask = nil
        }
    }

    func setChamferReferenceFace(_ key: String) {
        guard canPickModelPlaneFace, let command, command.kind == .chamfer,
              chamferReferenceFaces.contains(where: { $0.key == key }) else { return }
        commitPlacementChange { $0.chamferReferenceFace = key }
    }

    private func resolveChamferReferenceFaces() {
        chamferReferenceTask?.cancel(); chamferReferenceTask = nil
        chamferReferenceFaceOrdinals = []; chamferReferenceIssue = nil; isCheckingChamferReferenceFaces = false
        guard let command, command.kind == .chamfer, command.usesChamferReferenceFace,
              !command.edgeSlots.isEmpty, let body = edgeTarget(for: command), command.missingEdgeIndices(in: body).isEmpty else { return }
        let edges = command.resolvedEdgeKeys(in: body)
        isCheckingChamferReferenceFaces = true
        chamferReferenceTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let faces = try await geometry.chamferReferenceFaces(on: body.scene.solid, edges: edges)
                try Task.checkCancellation()
                chamferReferenceFaceOrdinals = faces
            } catch is CancellationError { return }
            catch { guard !Task.isCancelled else { return }; chamferReferenceIssue = error.localizedDescription }
            isCheckingChamferReferenceFaces = false; chamferReferenceTask = nil
            if isPickingModelPlaneFace { viewportGeneration = UUID() }
        }
    }

    var canPickSweepEndFaceInViewport: Bool {
        guard let command, command.isToFace, canPickModelPlaneFace else { return false }
        let visible = authoringVisibleBodyIDs
        return sweepEndFaceBodies(for: command).contains { visible.contains($0.id) || $0.version == command.target }
    }

    private var sweepEndFaceBodyPicks: [Pick] {
        guard isPickingModelPlaneFace, command?.isToFace == true else { return [] }
        return visibleGeometry.compactMap { body in
            guard belongsToActiveComponent(body: body.id), body.scene.mesh.hasPersistentPlanarFace else { return nil }
            return Pick(kind: .body, version: body.version, key: "")
        }
    }

    var canFitSweepEndFaceBodies: Bool {
        let picks = sweepEndFaceBodyPicks
        guard !picks.isEmpty else { return false }
        guard let section = solidViewport?.fittingSection else { return true }
        return hasSelectionBounds(in: section, picks: picks)
    }

    func fitSweepEndFaceBodies() {
        let picks = sweepEndFaceBodyPicks
        if !picks.isEmpty { fitSelection(picks) }
    }

    func toggleModelPlaneFacePicking() {
        if command?.kind == .fastenerBlank { toggleAlignmentReferencePicking(.fixed); return }
        if let command, command.kind == .transform, command.alignsReferences {
            toggleAlignmentReferencePicking(alignmentReferencePick ?? .moving); return
        }
        if isPickingModelPlaneFace {
            if command?.kind == .draft, isWorking, !isPreviewing { cancelLoad(keepingPreview: true) }
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if canPickModelPlaneFace, command?.isToFace != true || canPickSweepEndFaceInViewport {
            beginModelPlacement(.modelPlaneFace(), preservingResume: false, includingAutomatic: true)
        }
    }

    func setTransformMode(_ mode: ModelCommand.TransformMode) {
        guard let command, command.kind == .transform, command.transformMode != mode else { return }
        if alignmentReferencePick != nil { _ = stopModelPlacement() }
        changeCommand {
            $0.transformMode = mode; $0.alignmentMovingReference = nil; $0.alignmentFixedReference = nil
        }
    }

    func setTransformPivot(_ pivot: ModelCommand.TransformPivot) {
        guard let command, command.usesTransformPivot, command.transformPivot != pivot else { return }
        changeCommand { $0.transformPivot = pivot }
    }

    struct DirectBodyPlacementGuide: Equatable {
        let bodyID: CADID
        /// World point on the presented body's bounds before the incremental drag offset.
        let origin: SIMD3<Double>
        let translation: SIMD3<Double>
        /// Authored rotation in radians about the Move/Rotate inspector's Euler axes.
        let rotation: SIMD3<Double>
        /// The authored pivot after the configured world translation.
        let rotationPivot: SIMD3<Double>?
        let rotationAxes: [SIMD3<Double>]
    }

    struct DirectBodyPlacementWorldRotation: Equatable {
        let pivot: SIMD3<Double>
        let axis: SIMD3<Double>
        let angle: Double
    }

    private var currentDirectBodyPlacement: DirectBodyPlacementGesture? {
        guard let drag = directBodyPlacement, drag.viewportGeneration == viewportGeneration,
              drag.documentRevision == part.package.manifest.revision else { return nil }
        return drag
    }

    var isDirectBodyPlacementActive: Bool { currentDirectBodyPlacement != nil }
    var directBodyPlacementActiveAxis: Int? {
        guard let drag = currentDirectBodyPlacement, drag.kind == .translation else { return nil }
        return drag.axis
    }
    var directBodyRotationActiveAxis: Int? {
        guard let drag = currentDirectBodyPlacement, drag.kind == .rotation else { return nil }
        return drag.axis
    }

    var directBodyRotationAngle: Double? {
        guard let drag = currentDirectBodyPlacement, drag.kind == .rotation else { return nil }
        return drag.initialValue + drag.offset
    }

    var directBodyPlacementDelta: SIMD3<Double> {
        guard let drag = currentDirectBodyPlacement, drag.kind == .translation else { return .zero }
        var delta = SIMD3<Double>.zero
        delta[drag.axis] = drag.offset
        return delta
    }

    var directBodyPlacementWorldRotation: DirectBodyPlacementWorldRotation? {
        guard let drag = currentDirectBodyPlacement, drag.kind == .rotation, drag.offset != 0,
              let pivot = drag.guide.rotationPivot else { return nil }
        return DirectBodyPlacementWorldRotation(pivot: pivot, axis: drag.guide.rotationAxes[drag.axis], angle: drag.offset)
    }

    var directBodyPlacementGuide: DirectBodyPlacementGuide? {
        currentDirectBodyPlacement?.guide ?? directBodyPlacementSource()?.guide
    }

    private func directBodyPlacementSource() -> (guide: DirectBodyPlacementGuide, draft: ModelCommand, bounds: SolidProperties)? {
        guard let command, command.enabled, command.kind == .transform, command.transformMode == .axes,
              let target = command.target, authoringVisibleBodyIDs.contains(target.bodyId),
              !isWorking, !fileFinalizing, !commandSearch, confirmation == nil,
              !hasActiveModelPlacement, inputIssue == nil,
              let feature = try? command.feature(unit: unit), case .transform(let move) = feature.parameters else { return nil }

        let displayedVersion: BodyVersion
        let resolvedMove: ResolvedAxisMove?
        if let preview {
            guard previewMatchesInputs, let published = previewFeature,
                  published.inputs == feature.inputs, case .transform(let settled) = published.parameters,
                  settled == move else { return nil }
            displayedVersion = BodyVersion(target.bodyId, command.id)
            resolvedMove = preview.result.resolvedAxisMoves[command.id]
        } else {
            // The source body already depicts an identity draft. Other values need a settled native preview.
            guard move.rotation == .zero, move.translation == .zero else { return nil }
            displayedVersion = target
            resolvedMove = nil
        }
        guard let body = visibleGeometry.first(where: { $0.version == displayedVersion }),
              body.scene.properties.solidCount == 1 else { return nil }
        let bounds = body.scene.properties
        let origin = bounds.minimum + (bounds.maximum - bounds.minimum) / 2
        let authoredPivot: SIMD3<Double>? = switch move.pivot {
        case nil: .zero
        case .custom(let point): point
        case .bodyCentroid: resolvedMove?.pivot
        }
        let guide = DirectBodyPlacementGuide(bodyID: body.id, origin: origin, translation: move.translation,
                                             rotation: move.rotation, rotationPivot: authoredPivot.map { $0 + move.translation },
                                             rotationAxes: Self.eulerAxes(for: move.rotation))
        return (guide, command, bounds)
    }

    /// For Rz * Ry * Rx, each edited Euler axis is carried by the rotations to its left.
    private static func eulerAxes(for rotation: SIMD3<Double>) -> [SIMD3<Double>] {
        let cosY = cos(rotation.y), sinY = sin(rotation.y)
        let cosZ = cos(rotation.z), sinZ = sin(rotation.z)
        return [SIMD3(cosZ * cosY, sinZ * cosY, -sinY), SIMD3(-sinZ, cosZ, 0), SIMD3(0, 0, 1)]
    }

    @discardableResult
    func beginDirectBodyPlacement(axis: Int) -> Bool {
        beginDirectBodyPlacement(axis: axis, kind: .translation)
    }

    @discardableResult
    func beginDirectBodyRotation(axis: Int) -> Bool {
        beginDirectBodyPlacement(axis: axis, kind: .rotation)
    }

    private func beginDirectBodyPlacement(axis: Int, kind: DirectBodyPlacementKind) -> Bool {
        guard (0..<3).contains(axis), currentDirectBodyPlacement == nil, let starting = directBodyPlacementSource() else { return false }
        let limit: ClosedRange<Double>?
        switch kind {
        case .translation:
            let envelope = SketchCoordinateSpace.worldLimit
            let lower = -envelope - starting.bounds.minimum[axis]
            let upper = envelope - starting.bounds.maximum[axis]
            guard lower <= 0, upper >= 0 else { return false }
            limit = lower...upper
        case .rotation:
            guard starting.guide.rotationPivot != nil else { return false }
            limit = nil
        }
        directBodyPlacement = DirectBodyPlacementGesture(guide: starting.guide, draft: starting.draft,
                                                         kind: kind, axis: axis, limit: limit,
                                                         viewportGeneration: viewportGeneration,
                                                         documentRevision: part.package.manifest.revision)
        return true
    }

    func updateDirectBodyPlacement(offset: Double) {
        updateDirectBodyPlacement(offset, kind: .translation)
    }

    /// Signed, accumulated radians from the start of the drag.
    func updateDirectBodyRotation(angle: Double) {
        updateDirectBodyPlacement(angle, kind: .rotation)
    }

    private func updateDirectBodyPlacement(_ offset: Double, kind: DirectBodyPlacementKind) {
        guard var drag = currentDirectBodyPlacement, drag.kind == kind else { return }
        guard !isWorking, !fileFinalizing, !commandSearch else {
            cancelDirectBodyPlacement(); return
        }
        guard offset.isFinite else { return }
        let bounded = drag.limit.map { min($0.upperBound, max($0.lowerBound, offset)) } ?? offset
        let value = drag.initialValue + bounded
        let shown = value - drag.initialValue
        guard value.isFinite, shown.isFinite, shown != drag.offset else { return }
        drag.offset = shown
        directBodyPlacement = drag
    }

    func finishDirectBodyPlacement() {
        finishDirectBodyPlacement(.translation)
    }

    func finishDirectBodyRotation() {
        finishDirectBodyPlacement(.rotation)
    }

    private func finishDirectBodyPlacement(_ kind: DirectBodyPlacementKind) {
        guard let drag = currentDirectBodyPlacement, drag.kind == kind else { return }
        cancelDirectBodyPlacement()
        guard drag.offset != 0, command == drag.draft, !isWorking, !fileFinalizing, !commandSearch,
              let input = ModelNumericInput(drag.field, for: drag.draft, sketchSpace: .datum) else { return }
        var edited = drag.draft
        do {
            let value = drag.initialValue + drag.offset
            _ = try input.scrub(to: value, unit: unit, gesture: nil, previous: nil, in: &edited)
            changeCommand(livePreview: true) { $0 = edited }
        } catch {
            report(error)
        }
    }

    @discardableResult
    func cancelDirectBodyPlacement() -> Bool {
        guard directBodyPlacement != nil else { return false }
        directBodyPlacement = nil
        return true
    }

    var viewportTransformPivot: (point: SIMD3<Double>, title: String)? {
        guard let command, command.usesTransformPivot, command.target != nil else { return nil }
        let title = command.kind == .bodyScale ? "Scale pivot" : "Rotation pivot"
        if let point = preview?.result.resolvedBodyScalePivots[command.id], showsUncommittedGeometry {
            return (point, canApplyPreview ? title : "Preview pivot")
        }
        if let resolved = preview?.result.resolvedAxisMoves[command.id], showsUncommittedGeometry {
            return (resolved.pivot, canApplyPreview ? title : "Preview pivot")
        }
        if command.transformPivot == .custom, let point = try? command.customTransformPivot(unit: unit) {
            return (point, title)
        }
        return nil
    }

    private func supportsAlignment(_ mode: ModelCommand.TransformMode, on mesh: DisplayMesh) -> Bool {
        switch mode {
        case .axes: true
        case .faces: mesh.hasPersistentPlanarFace
        case .circularEdges: mesh.circularEdges.contains { mesh.edgeReferences[$0.key] != nil }
        }
    }

    private func circularAlignmentEdge(_ key: String, in mesh: DisplayMesh) -> DisplayMesh.CircularEdge? {
        let reference = mesh.preferredEdgeReference(key)
        return mesh.circularEdges.first { mesh.edgeReferences[$0.key] == reference }
    }

    func alignmentRims(in mesh: DisplayMesh, for command: ModelCommand) -> [DisplayMesh.CircularEdge] {
        command.kind == .fastenerBlank ? fastenerSeatRims(in: mesh) : mesh.circularEdges.filter { mesh.edgeReferences[$0.key] != nil }
    }

    private func fastenerSeatRims(in mesh: DisplayMesh) -> [DisplayMesh.CircularEdge] {
        guard !mesh.circularEdges.isEmpty, !mesh.planarFaceKeys.isEmpty else { return [] }
        // The display mesh includes trimmed arcs. The kernel verifies the adjacent seat plane.
        let ends = Dictionary(uniqueKeysWithValues: mesh.edges.lazy.filter(\.isCircular).map { ($0.key, $0.points) })
        return mesh.circularEdges.filter { rim in
            guard mesh.edgeReferences[rim.key] != nil, let points = ends[rim.key], points.count >= 3,
                  let first = points.first, let last = points.last else { return false }
            return simd_distance(mesh.edgePoints[first], mesh.edgePoints[last]) <= min(SketchSolver.linearTolerance, rim.radius * 1e-4)
        }
    }

    private func fastenerSeatKey(_ key: String, in mesh: DisplayMesh) -> String? {
        let stable = mesh.preferredEdgeReference(key)
        return fastenerSeatRims(in: mesh).contains { mesh.edgeReferences[$0.key] == stable } ? stable : nil
    }

    func placeFastenerAtOrigin() {
        guard command?.kind == .fastenerBlank, confirmation == nil, !isWorking || isPreviewing else { return }
        commitPlacementChange { $0.alignmentFixedReference = nil }
    }

    func alignmentReferenceLabel(_ input: FeatureInput) -> String {
        guard case .edge(let version, let key) = input else { return modelPlaneLabel(input) }
        let name = bodyDisplayNames.label(for: version.bodyId)
        guard let mesh = part.versions[version]?.scene.mesh, let edge = circularAlignmentEdge(key, in: mesh) else { return "\(name) · Unavailable rim" }
        return "\(name) · Edge \(edge.key) · Ø \(Dimensions.format(2 * edge.radius, unit: unit)) \(unit.rawValue)"
    }

    func alignmentBodies(for role: ModelCommand.AlignmentRole, command: ModelCommand) -> [EvaluatedBody] {
        authoringPart.bodies(before: command.id).filter { body in
            if command.kind == .fastenerBlank {
                return role == .fixed && !fastenerSeatRims(in: body.scene.mesh).isEmpty
            }
            return (role == .moving ? body.version == command.target : body.id != command.target?.bodyId) && supportsAlignment(command.transformMode, on: body.scene.mesh)
        }
    }

    private func visibleAlignmentInputs(in bodies: [EvaluatedBody], for command: ModelCommand) -> [EvaluatedBody] {
        let visible = authoringVisibleBodyIDs
        let fixed = command.alignmentSelection(command.alignmentFixedReference)?.body
        // Keep explicitly assigned bodies available even when their saved subshape needs replacement.
        return bodies.filter { visible.contains($0.id) || $0.version == command.target || $0.version == fixed }
    }

    private func viewportAlignmentChoices(for role: ModelCommand.AlignmentRole, command: ModelCommand) -> [EvaluatedBody] {
        visibleAlignmentInputs(in: alignmentBodies(for: role, command: command), for: command)
    }

    var circularAlignmentPickEdges: Set<ModelCommand.EdgeSlot>? {
        guard isPickingModelPlaneFace, let role = alignmentReferencePick, let command, command.transformMode == .circularEdges else { return nil }
        return Set(viewportAlignmentChoices(for: role, command: command).flatMap { body in
            let mesh = body.scene.mesh
            return alignmentRims(in: mesh, for: command).compactMap { edge in
                mesh.edgeReferences[edge.key].map { ModelCommand.EdgeSlot(body: body.version, key: $0) }
            }
        })
    }

    private func circularAlignmentGuide(_ role: ModelCommand.AlignmentRole, key: String,
                                        on body: EvaluatedBody?) -> CircularAlignmentGuide? {
        guard let mesh = body?.scene.mesh, let edge = circularAlignmentEdge(key, in: mesh) else { return nil }
        return CircularAlignmentGuide(role: role, center: mesh.worldPoint(edge.center), normal: edge.normal, radius: edge.radius)
    }

    var circularAlignmentGuides: [CircularAlignmentGuide] {
        guard let command, command.kind == .transform else { return [] }
        if showsModelInputs {
            guard command.transformMode == .circularEdges else { return [] }
            let displayed = visibleGeometry
            return ModelCommand.AlignmentRole.allCases.compactMap { role in
                guard let selection = command.alignmentSelection(command.alignmentReference(for: role)) else { return nil }
                return circularAlignmentGuide(role, key: selection.key, on: displayed.first { $0.version == selection.body })
            }
        }

        guard showsUncommittedGeometry else { return [] }
        let result = displayPart
        guard let feature = result.package.manifest.features.first(where: { $0.id == command.id }),
              case .transform(let transform) = feature.parameters, transform.faceAlignment?.referenceKind == .circularEdge,
              let move = result.resolvedFaceMoves[feature.id],
              case .edge(let moving, let movingKey)? = feature.inputs.dropFirst().first,
              case .edge(let fixed, let fixedKey)? = feature.inputs.dropFirst(2).first else { return [] }

        // A later version can retain the rim identity after moving or reshaping it.
        let visible = visibleGeometry
        let movingOutput = BodyVersion(moving.bodyId, feature.id)
        var guides: [CircularAlignmentGuide] = []
        if visible.contains(where: { $0.version == movingOutput }),
           let input = circularAlignmentGuide(.moving, key: movingKey, on: result.versions[moving]) {
            guides.append(CircularAlignmentGuide(role: input.role, center: move.rotation.act(input.center) + move.translation,
                                                 normal: move.rotation.act(input.normal), radius: input.radius))
        }
        if let guide = circularAlignmentGuide(.fixed, key: fixedKey, on: visible.first(where: { $0.version == fixed })) {
            guides.append(guide)
        }
        return guides
    }

    func canPickAlignmentReferenceInViewport(_ role: ModelCommand.AlignmentRole) -> Bool {
        guard canPickModelPlaneFace, let command, command.usesAlignmentControls else { return false }
        return !viewportAlignmentChoices(for: role, command: command).isEmpty
    }

    private var alignmentChoicePicks: [Pick] {
        guard let role = alignmentReferencePick, let command else { return [] }
        return viewportAlignmentChoices(for: role, command: command).map { Pick(kind: .body, version: $0.version, key: "") }
    }

    var canFitAlignmentChoices: Bool {
        let picks = alignmentChoicePicks
        guard !picks.isEmpty else { return false }
        guard let section = solidViewport?.fittingSection else { return true }
        return hasSelectionBounds(in: section, picks: picks)
    }

    func fitAlignmentChoices() {
        let picks = alignmentChoicePicks
        if !picks.isEmpty { fitSelection(picks) }
    }

    func isPickingAlignmentReference(_ role: ModelCommand.AlignmentRole) -> Bool { alignmentReferencePick == role }

    var alignmentReferencePickPrompt: String? {
        guard let role = alignmentReferencePick, let command else { return nil }
        if command.kind == .fastenerBlank { return "Pick a full circular rim on a planar seat for the fastener head." }
        let reference = command.transformMode == .circularEdges ? "circular rim" : "planar face"
        return role == .moving ? "Click a \(reference) on the body to move." : "Click a \(reference) on another body."
    }

    func toggleAlignmentReferencePicking(_ role: ModelCommand.AlignmentRole) {
        if isPickingAlignmentReference(role) {
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
        } else if canPickAlignmentReferenceInViewport(role) {
            beginModelPlacement(.modelPlaneFace(role), includingAutomatic: true)
        }
    }

    func setAlignmentReference(_ key: String, on version: BodyVersion, role: ModelCommand.AlignmentRole) {
        guard canPickModelPlaneFace, let command, command.usesAlignmentControls,
              let body = alignmentBodies(for: role, command: command).first(where: { $0.version == version }) else { return }
        let reference: FeatureInput
        if command.kind == .fastenerBlank {
            guard let seat = fastenerSeatKey(key, in: body.scene.mesh) else {
                error = "Choose a full circular rim on a planar seat."; return
            }
            reference = .edge(version, seat)
        } else if command.transformMode == .circularEdges {
            let mesh = body.scene.mesh
            guard let edge = circularAlignmentEdge(key, in: mesh), let stableKey = mesh.edgeReferences[edge.key] else { return }
            reference = .edge(version, stableKey)
        } else {
            guard let stableKey = modelPlaneFaceKey(key, on: body) else { return }
            reference = .face(version, stableKey)
        }
        commitPlacementChange {
            switch role { case .moving: $0.alignmentMovingReference = reference; case .fixed: $0.alignmentFixedReference = reference }
        }
    }

    func setModelPlaneDatum(_ plane: DatumPlane) {
        guard let command, command.kind.usesSolidPlane || command.kind == .bodyPattern, !isWorking || isPreviewing, confirmation == nil else { return }
        commitPlacementChange {
            if command.kind == .bodyPattern {
                $0.patternPlane = plane; $0.patternFace = nil; $0.patternFaceFrame = nil; $0.authoredPatternFaceFrame = nil
            } else { $0.solidPlane = .datum(plane) }
        }
    }

    func splitSketchPlaneChoices(before feature: CADID) -> [(id: CADID, label: String)] {
        let part = authoringPart
        let earlier = part.package.manifest.features.prefix { $0.id != feature }.enumerated()
            .filter { belongsToActiveComponent(feature: $0.element.id) && part.sketches[$0.element.id] != nil }
        let counts = Dictionary(grouping: earlier, by: { $0.element.name }).mapValues(\.count)
        return earlier.map { index, sketch in
            let label = counts[sketch.name, default: 0] > 1 ? "\(sketch.name) · Feature \(index + 1)" : sketch.name
            return (sketch.id, label)
        }
    }

    func setSplitSketchPlane(_ sketch: CADID) {
        guard let command, command.kind == .bodySplit, !isWorking || isPreviewing, confirmation == nil,
              splitSketchPlaneChoices(before: command.id).contains(where: { $0.id == sketch }) else { return }
        commitPlacementChange { $0.solidPlane = .profile(sketch) }
    }

    var viewportSplitSketchPlane: ViewportPlaneGuide? {
        guard let command, let sketch = command.splitSketchPlane, confirmation == nil, !isPickingModelPlaneFace,
              let frame = authoringPart.sketches[sketch]?.frame,
              let offset = try? command.dimensionValue(.amount, unit: unit), BodySplitParameters.offsetRange.contains(offset),
              let target = command.target, let stock = authoringPart.versions[target] else { return nil }
        let plane = frame.offsetAlongNormal(by: offset)
        let properties = stock.scene.properties
        let center = (properties.minimum + properties.maximum) / 2
        let guideCenter = center - simd_dot(center - plane.origin, plane.normal) * plane.normal
        let guide = SketchFrame(origin: guideCenter, xDirection: plane.xDirection, yDirection: plane.yDirection)
        let halfWidth = max(0.0005, simd_length(properties.maximum - properties.minimum) / 2)
        return ViewportPlaneGuide(frame: guide, halfWidth: halfWidth, showsThroughBodies: true)
    }

    func setModelPlaneFace(_ version: BodyVersion, key: String) {
        guard let command, command.kind.usesSolidPlane, canPickModelPlaneFace,
              let body = componentBodies(before: command.id).first(where: { $0.version == version }),
              let reference = modelPlaneFaceKey(key, on: body) else { return }
        commitPlacementChange { $0.solidPlane = .face(version, reference) }
    }

    @discardableResult
    func setBodyPatternFace(_ version: BodyVersion, key: String, preserving frame: SketchFrame? = nil) -> Task<Void, Never>? {
        guard let command, command.kind == .bodyPattern, canPickModelPlaneFace,
              let body = componentBodies(before: command.id).first(where: { $0.version == version }),
              let key = modelPlaneFaceKey(key, on: body) else { return nil }
        if !isPickingModelPlaneFace { toggleModelPlaneFacePicking() }
        guard isPickingModelPlaneFace else { return nil }
        let support = FeatureInput.face(version, key)
        let previous = frame ?? (command.patternFace == support ? command.authoredPatternFaceFrame : nil)
        var resolved: SketchFrame?
        let lookup = run { document in
            let placement = try await document.geometry.patternFaceFrame(of: key, on: body.scene.solid, preserving: previous)
            try Task.checkCancellation(); resolved = placement
        }
        let request = revision
        return Task { [weak self] in
            await lookup.value
            guard let self, self.revision == request, self.command?.id == command.id, self.isPickingModelPlaneFace, let resolved else { return }
            self.commitPlacementChange { $0.patternFace = support; $0.patternFaceFrame = resolved; $0.authoredPatternFaceFrame = previous ?? resolved }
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
                self.commitPlacementChange { $0.draftNeutral = key; $0.draftWallChoices = choices; $0.draftWalls.removeAll { $0 == key } }
            } else { self.command?.draftWallChoices = choices }
        }
    }

    func toggleDraftWallPicking() {
        if case .draftWalls(_, let previous) = modelPlacement {
            finishSelectionPlacement(reusing: previous)
        } else if let command, command.kind == .draft, !command.draftWallChoices.isEmpty,
                  confirmation == nil, !fileFinalizing, !isWorking || isPreviewing {
            beginModelPlacement(.draftWalls(command.draftWalls, previewCommand: canApplyPreview ? command : nil),
                                includingAutomatic: true)
        }
    }

    func toggleDraftWall(_ key: String) {
        guard let command, command.kind == .draft, command.draftWalls.contains(key) || command.draftWallChoices.contains(key) else { return }
        changeCommand {
            if let index = $0.draftWalls.firstIndex(of: key) { $0.draftWalls.remove(at: index) } else { $0.draftWalls.append(key) }
        }
    }

    func setShellMode(_ mode: ModelCommand.ShellMode) {
        guard command?.kind == .shell else { return }
        changeCommand { value in
            value.offsetShell = mode != .enclosure
            value.thickenFace = mode == .surface
            if mode != .surface && (value.shellDirection == .symmetric || value.shellDirection == .twoSided) {
                value.setShellDirection(.inward, unit: unit)
            }
            value.sealedShell = false
            value.roundedShell = false
            value.extraShellOpenings = []
            if mode == .enclosure { value.shellOpening = nil }
            else { value.setIndependentShellFloor(false, unit: unit) }
            if mode == .general, let target = value.target, let key = value.shellOpening,
               let mesh = authoringPart.versions[target]?.scene.mesh,
               let ordinal = mesh.faceOrdinal(for: mesh.preferredFaceReference(key)), mesh.requiresThickenFace(ordinal) {
                value.shellOpening = nil
            }
        }
    }

    func setShellOpening(_ reference: String?) {
        guard let command, command.kind == .shell, let target = command.target,
              let reference, let key = shellOpeningKey(reference, on: target), canPickModelPlaneFace else { return }
        commitPlacementChange {
            $0.extraShellOpenings.removeAll { $0 == key }
            $0.shellOpening = key
        }
    }

    func toggleExtraShellOpening(_ reference: String) {
        guard let command, command.kind == .shell, command.shellMode == .general, let target = command.target,
              canPickModelPlaneFace else { return }
        if command.extraShellOpenings.contains(reference) {
            commitPlacementChange { $0.extraShellOpenings.removeAll { $0 == reference } }
            return
        }
        guard let key = shellOpeningKey(reference, on: target), key != command.shellOpening else { return }
        guard command.shellOpening != nil else { setShellOpening(key); return }
        guard command.extraShellOpenings.count < ShellParameters.maxOpenings - 1 else {
            error = "Choose up to 16 openings."; return
        }
        commitPlacementChange { $0.extraShellOpenings.append(key) }
    }

    func setSweepEndFace(_ version: BodyVersion, key: String) {
        guard let command, command.isToFace, canPickModelPlaneFace,
              let body = sweepEndFaceBodies(for: command).first(where: { $0.version == version }),
              let reference = modelPlaneFaceKey(key, on: body) else { return }
        // Validate the offset plane during Preview. A negative offset can put an entry face's plane ahead of the opening.
        let endFace = FeatureInput.face(version, reference)
        if command.endFace == endFace {
            if stopModelPlacement(), !canApplyPreview { previewCommand() }
            return
        }
        commitPlacementChange { $0.endFace = endFace }
    }

    private func centeredSplitOffset(_ target: BodyVersion?, on plane: DatumPlane) -> Double? {
        guard let target, let bounds = part.versions[target]?.scene.properties else { return nil }
        let offset = simd_dot((bounds.minimum + bounds.maximum) * 0.5, SketchFrame(plane).normal)
        return BodySplitParameters.offsetRange.contains(offset) ? offset : nil
    }

    private var splitPlaneCenterOffset: Double? {
        guard canPickModelPlaneFace, let command, command.kind == .bodySplit, let datum = command.solidPlaneDatum else { return nil }
        return centeredSplitOffset(command.target, on: datum)
    }

    var canCenterSplitPlane: Bool { splitPlaneCenterOffset != nil }

    func centerSplitPlane() {
        guard let offset = splitPlaneCenterOffset, let command,
              let input = ModelNumericInput(.amount, for: command, sketchSpace: .datum) else { return }
        commitPlacementChange { input.setExact(offset, unit: unit, in: &$0) }
    }

    private func stopModelPlacement() -> Bool {
        guard hasActiveModelPlacement else { return false }
        let resumePreview = resumesPreviewAfterPlacement
        cancelHolePointPlacement(); modelPlacement = nil; resumesPreviewAfterPlacement = false
        if inputIssue == nil { error = nil }
        viewportGeneration = UUID()
        return resumePreview
    }

    private func sketchPatternSnapPoints(in draft: SketchDraft) -> [Point2] {
        [.zero] + draft.entities.flatMap { $0.pointHandles.filter { $0.reference.role != .control1 && $0.reference.role != .control2 }.map(\.position) }
    }

    func pickPatternCenter(at cursor: CGPoint, size: CGSize, matrix: simd_float4x4, pane: CGRect,
                           section: ViewportSection?, generation: UUID) {
        guard generation == viewportGeneration, isPickingPatternCenter, pane.contains(cursor), let plane = patternCenterPlane else { return }
        let frame = plane.frame
        let projected = camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor, size: size, matrix: matrix)
        let projectionError = "Rotate the view to face the \(plane.label), then pick the center."
        let snapPoints: [Point2]
        switch plane {
        case .datum, .face: guard projected != nil else { error = projectionError; return }; snapPoints = [.zero]
        case .sketch(let draft, _, _): snapPoints = sketchPatternSnapPoints(in: draft)
        }
        let snap = snapPoints.compactMap { local -> (Point2, CGFloat)? in
            let world = frame.world(local)
            if let section, !section.retains(world, relativeTo: .zero) { return nil }
            guard let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
            let d = hypot(point.x - cursor.x, point.y - cursor.y)
            return d <= 8 ? (local, d) : nil
        }.min { $0.1 < $1.1 }
        let center: Point2
        if let snap { center = snap.0 } else {
            guard let world = projected else { error = projectionError; return }
            if let section, !section.retains(world, relativeTo: .zero) { error = "Pick a center on the visible side of the section."; return }
            let offset = world - frame.origin
            center = Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
        }
        let limit = plane.coordinateSpace.coordinateLimit
        guard abs(center.x) <= limit, abs(center.y) <= limit else { error = "The center is outside the \(plane.label) coordinate range."; return }
        error = nil
        commitPlacementChange {
            if $0.kind == .repeatFeature {
                $0.placeRepeatCenter(center, unit: unit)
            } else {
                $0.circularCenterX = $0.exactDimensionText(center.x, for: .patternCenterX, unit: unit)
                $0.circularCenterY = $0.exactDimensionText(center.y, for: .patternCenterY, unit: unit)
            }
        }
    }

    func showCommandInputs() {
        guard command != nil, repeatDrag == nil, confirmation == nil, !isWorking || isPreviewing else { return }
        retireIntersectingProfileTargetCapture()
        cancelExtrusionDepthDrag()
        cancelDirectBodyPlacement()
        cancelHolePointPlacement(); clearEdgeInspection(); automaticPreview = false
        if isPreviewing { cancelLoad() }
        settledPreview = nil; modelPlacement = nil; resumesPreviewAfterPlacement = false
        if inputIssue == nil { error = nil }
        profileIssues = []; viewportGeneration = UUID()
        reframeCommandIfOffscreen()
    }

    private func requestPreview(_ command: ModelCommand, delay: Duration = .zero, liveUpdate: Bool = false) {
        guard repeatDrag == nil, !hasActiveModelPlacement, !isPlacingHolePoint, !isCheckingVariableFilletEndpoints,
              !command.awaitsSketchHandoffChoice else { return }
        previewMatchesInputs = false
        let feature: Feature
        do { feature = try command.feature(unit: unit); try validateSelection(for: command, feature: feature) }
        catch {
            if isPreviewing { cancelLoad(keepingPreview: true) }
            inputIssue = error as? ModelInputError ?? ModelInputError(error.localizedDescription)
            self.error = error.localizedDescription; return
        }
        inputIssue = nil; clearEdgeInspection()
        queuePreview(.feature(feature), delay: delay, allowsTransientResult: liveUpdate)
    }

    private func queuePreview(_ input: PreviewInput, delay: Duration, allowsTransientResult: Bool = false) {
        if !isPreviewing { run(previewing: true) { try await $0.evaluatePendingPreviews() } }
        pendingPreview = PreviewRequest(input: input, earliest: .now.advanced(by: delay), allowsTransientResult: allowsTransientResult)
    }

    private func validateSelection(for command: ModelCommand, feature: Feature) throws {
        let profilePattern: CutPattern? = switch feature.parameters {
        case .extrude(let p): p.pattern; case .revolve(let p): p.pattern; default: nil
        }
        if case .circular(let pattern)? = profilePattern, let profile = command.profile, let sketch = part.sketches[profile] {
            try pattern.validateCenter(in: sketch.solution.sketch.coordinateSpace)
        }
        let available = command.needsTarget || command.isToFace || command.kind == .repeatFeature
            ? authoringPart.bodies(before: command.id) : []
        for (index, input) in feature.inputs.enumerated() {
            switch input {
            case .featureSource(let id) where command.kind == .loft:
                guard isLoftRail(id), hasComponentProfile(id) else {
                    throw ModelInputError("Choose one or two guides made of cubic splines. Join segments at section rims.", fields: .path)
                }
            case .featureSource(let id):
                let expected: [BodyVersion]
                do {
                    expected = try authoringPart.repeatTargetVersions(source: id, mode: command.repeatMode, before: command.id)
                } catch let failure as GeometryFailure {
                    throw ModelInputError(failure.message, fields: failure.fields.isEmpty ? [.profile] : failure.fields)
                }
                guard expected == command.repeatTargets else {
                    throw ModelInputError("Refresh the source stock to use its current body versions.", fields: .target)
                }
            case .profile(let sketch) where command.kind == .bodySplit:
                guard splitSketchPlaneChoices(before: command.id).contains(where: { $0.id == sketch }) else {
                    throw ModelInputError("Choose another earlier solved sketch for the split plane.", fields: .support)
                }
            case .profile(let profile) where part.sketches[profile] == nil:
                if command.kind == .sweep && index == 1 { throw ModelInputError("Choose an available sweep path sketch.", fields: .path) }
                if command.usesHoleSketchCenters { throw ModelInputError("Choose an available layout sketch.", fields: .profile) }
                throw ModelInputError("Select an available sketch profile.", fields: .profile)
            case .target(let target) where !available.contains(where: { $0.version == target }):
                if command.isSketchPlaneHole || (command.isScopedHole && index > 0) {
                    throw ModelInputError("Replace the unavailable stock \(bodyDisplayNames.label(for: target.bodyId)) or remove it from the hole.",
                                          fields: [.target], subshapeKey: target.bodyId.description)
                }
                if command.isScopedProfileOperation {
                    throw ModelInputError("Replace the unavailable target \(bodyDisplayNames.label(for: target.bodyId)) or remove it from the operation.",
                                          fields: [.target], subshapeKey: target.bodyId.description)
                }
                throw ModelInputError("Select an available \(command.bodyRoleTitle(.target).lowercased()) body.", fields: .target)
            case .target(let target) where command.kind == .matchingNut && leadScrewParameters(for: target) == nil:
                throw ModelInputError("Select the original output of an available Lead Screw.", fields: .target)
            case .tool(let tool) where !available.contains(where: { $0.version == tool }):
                throw ModelInputError("Replace Tool \(index), \(bodyDisplayNames.label(for: tool.bodyId)), or remove it from the Boolean.",
                                      fields: [.tool], subshapeKey: tool.bodyId.description)
            case .edge(let version, _) where command.kind == .revolve:
                guard commandBodies(for: command).contains(where: { $0.version == version }) else {
                    throw ModelInputError("Replace the unavailable reference edge.", fields: .axis)
                }
            case .edge(let version, let key) where command.kind == .fastenerBlank:
                guard let body = authoringPart.bodies(before: command.id).first(where: { $0.version == version }),
                      fastenerSeatKey(key, in: body.scene.mesh) != nil else {
                    throw ModelInputError("Replace the unavailable seat rim or choose Use Origin.", fields: .support)
                }
            case .edge(let version, let key) where command.kind == .transform && command.transformMode == .circularEdges:
                let role: ModelCommand.AlignmentRole = index == 1 ? .moving : .fixed
                guard let body = alignmentBodies(for: role, command: command).first(where: { $0.version == version }),
                      circularAlignmentEdge(key, in: body.scene.mesh) != nil else {
                    throw ModelInputError("Replace the unavailable \(role.title(for: command.transformMode).lowercased()).",
                                          fields: role.inputField(for: command.transformMode))
                }
            case .edge(let target, let edge):
                guard let mesh = part.versions[target]?.scene.mesh,
                      mesh.edgeReferences.values.contains(mesh.preferredEdgeReference(edge)) else {
                    throw ModelInputError("Replace the missing edge in the selection.", fields: .edges)
                }
            case .face(let version, let key) where command.kind.usesSolidPlane || command.kind == .bodyPattern:
                guard let body = available.first(where: { $0.version == version }), modelPlaneFaceKey(key, on: body) != nil else {
                    throw ModelInputError("Choose a datum or replace the unavailable planar face.", fields: .support)
                }
            case .face(let version, let key) where command.isToFace && (command.hole == nil || index == 2):
                guard let body = available.first(where: { $0.version == version }), modelPlaneFaceKey(key, on: body) != nil else {
                    throw ModelInputError("Replace the unavailable end face.", fields: command.endFaceField)
                }
            case .face(let version, let key) where command.kind == .shell:
                guard version == command.target, shellOpeningKey(key, on: version) != nil else {
                    throw ModelInputError(command.thickenFace ? "Choose a surface to thicken on the target body."
                                          : "Choose an eligible opening on the target body.", fields: .support)
                }
            case .face(let version, let key) where command.kind == .draft:
                if key == command.draftNeutral {
                    guard let body = available.first(where: { $0.version == version }), version == command.target, modelPlaneFaceKey(key, on: body) != nil else {
                        throw ModelInputError("Replace the unavailable neutral face.", fields: .support)
                    }
                } else if version != command.target || !command.draftWallChoices.contains(key) {
                    throw ModelInputError("Remove unavailable walls and select walls that meet the neutral face.", fields: .faces)
                }
            default: break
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
            if request.earliest > clock.now { try await clock.sleep(until: request.earliest); continue }
            pendingPreview = nil
            do {
                let candidate: PartHistory.Candidate = switch request.input {
                case .feature(let feature): try await prepareCandidate(for: feature)
                case .parameters(let manifest): try await prepareParameterCandidate(manifest)
                }
                if case .feature(let feature) = request.input, let trace = edgeRepairTrace, trace.commandID == feature.id,
                   let replacement = trace.replacement, feature.inputs.contains(.edge(replacement.body, replacement.key)) {
                    try validateReferenceRepair(candidate, feature: feature.id)
                }
                // A drag can reverse while OCCT runs. If its newest live draft is
                // identical, this verified result already satisfies both requests.
                if request.allowsTransientResult, let newer = pendingPreview, newer.allowsTransientResult,
                   newer.input == request.input { pendingPreview = nil }
                if let newer = pendingPreview {
                    guard request.allowsTransientResult, newer.allowsTransientResult else { continue }
                    transientPreview = candidate
                } else {
                    if case .parameters(let manifest) = request.input { parameterPreviewManifest = manifest }
                    let firstPreview = preview == nil
                    previewMatchesInputs = true; settledPreview = candidate; transientPreview = nil
                    if firstPreview, !request.allowsTransientResult, case .feature(let feature) = request.input,
                       commandFraming?.reframed == true || part.package.manifest.features.contains(where: { $0.id == feature.id }) {
                        reframeCommandIfOffscreen()
                    }
                }
                profileIssues = []; viewportGeneration = UUID()
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                if pendingPreview != nil { continue }
                transientPreview = nil; viewportGeneration = UUID()
                if case .feature(let feature) = request.input, let failure = error as? GeometryFailure {
                    var key: String?
                    if failure.fields.contains(.edges), let index = failure.inputIndex {
                        let selectedEdges = feature.inputs.compactMap { if case .edge(_, let k) = $0 { k } else { nil } }
                        if selectedEdges.indices.contains(index) { key = selectedEdges[index] }
                    } else if failure.fields.contains(.path), let index = failure.inputIndex,
                              case .sweep(let p) = feature.parameters, p.pathEntityIds.indices.contains(index) {
                        key = p.pathEntityIds[index].description
                    } else if feature.isScopedProfileOperation, failure.fields.contains(.target), let index = failure.inputIndex {
                        let targets = feature.profileOperationTargets
                        if targets.indices.contains(index) { key = targets[index].bodyId.description }
                    } else if feature.isScopedHole || feature.isSketchPlaneHole,
                              failure.fields.contains(.target), let index = failure.inputIndex,
                              feature.holeTargets.indices.contains(index) {
                        key = feature.holeTargets[index].bodyId.description
                    } else if feature.repeatSourceID != nil, failure.fields.contains(.target), let index = failure.inputIndex,
                              feature.repeatTargets.indices.contains(index) {
                        key = feature.repeatTargets[index].bodyId.description
                    } else if case .hole(let p) = feature.parameters, let centers = p.sketchCenters {
                        if let entity = failure.affectedSketchEntities.first { key = entity }
                        else if failure.fields.contains(.endFace), let index = failure.inputIndex, centers.indices.contains(index) {
                            key = centers[index].description
                        }
                    } else if feature.parameters.isLoft, failure.fields.contains(.profile) || failure.fields.contains(.amount),
                              let index = failure.inputIndex, feature.inputs.indices.contains(index),
                              case .profile(let sketch) = feature.inputs[index] {
                        key = sketch.description
                    }
                    inputIssue = ModelInputError(failure.message, fields: failure.fields, subshapeKey: key, missingTangentEdges: failure.missingTangentEdges)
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
        let source = command.usesHoleSketchCenters ? command.hole?.layoutSketch : (command.kind.usesProfile ? command.editingProfile : nil)
        guard let profile = source, part.sketches[profile] != nil else { return nil }
        return part.package.manifest.features.prefix { $0.id != command.id }.first { $0.id == profile }
    }

    func editCommandProfile() {
        guard !isWorking, !fileFinalizing, confirmation == nil, let command, let feature = commandProfile,
              case .sketch(let parameters) = feature.parameters, let support = feature.inputs.first else { return }
        let repair = ProfileRepair(command: command, selectedFeature: selectedFeature, selectedBody: selectedBody,
                                   picks: picks, error: error, inputIssue: inputIssue, entities: profileIssues,
                                   preview: settledPreview, previewMatchesInputs: previewMatchesInputs,
                                   automaticPreview: automaticPreview)
        closeEditor(); selectFeature(feature.id); openSketchEditor(feature, parameters, support: support)
        profileRepair = repair; profileIssues = repair.entities; error = repair.error ?? repair.inputIssue?.message
    }

    private func resumeProfileCommand(_ repair: ProfileRepair, repaired: Bool) {
        selectedFeature = repair.selectedFeature; selectedBody = repair.selectedBody; command = repair.command
        if repaired, var draft = command, draft.kind == .sweep, draft.sweep.routeIssue != nil {
            updateSweepRoute(&draft, startingAt: draft.sweep.pathEntities.first); command = draft
        }
        if repaired, var draft = command, draft.kind == .pathPattern, draft.pathPatternIssue != nil {
            updatePathPatternRoute(&draft); command = draft
        }
        if repaired, let hole = repair.command.hole, hole.usesSketchCenters,
           let issue = part.holeSketchCenterIssue(for: repair.command.id),
           let saved = part.package.manifest.features.first(where: { $0.id == repair.command.id }),
           case .hole(let parameters) = saved.parameters, parameters.sketchCenters == hole.sketchCenters,
           saved.inputs.dropFirst().first == hole.support, saved.inputs.last == hole.layoutSketch.map(FeatureInput.profile) {
            inputIssue = issue
        }
        if !repaired {
            picks = repair.picks; error = repair.error; inputIssue = repair.inputIssue
            profileIssues = repair.entities; automaticPreview = repair.automaticPreview
            settledPreview = repair.preview; previewMatchesInputs = repair.previewMatchesInputs
        }
        viewportGeneration = UUID()
    }

    func applyPreview() {
        if inlineSolidDimensionDraft != nil { applyInlineSolidDimension(); return }
        guard canApplyPreview, let candidate = preview else { return }
        if featureInsertion != nil || !candidate.downstreamProblems.isEmpty { review(candidate); return }
        let proposed = candidate.result
        if let id = command?.id, proposed.package.manifest == part.package.manifest,
           proposed.package.geometry == part.package.geometry,
           proposed.states == part.states, proposed.active == part.active {
            closeEditor()
            selectFeature(id)
            return
        }
        commit(candidate)
    }

    private func review(_ candidate: PartHistory.Candidate, fitComparison: Bool = false) {
        var saved = camera; saved.projection = camera.projection
        reviewProfileFeature = nil
        reviewCamera = saved; reviewView = .proposed; confirmation = candidate
        if fitComparison || (featureInsertion != nil && command != nil) {
            stopCameraTurn(); cancelProjectionTransition(); camera = saved
            var bounds = ViewBounds()
            let bodies = if let draft = componentPlacementDraft {
                componentPlacementBodies(in: part, for: draft.componentID) + componentPlacementBodies(in: candidate.result, for: draft.componentID)
            } else if fitComparison, componentViewport == nil {
                part.visibleAssembledBodies + candidate.result.visibleAssembledBodies
            } else { part.visibleBodies + candidate.result.visibleBodies }
            for body in bodies { bounds.include(body.scene.properties) }
            if let minimum = bounds.minimum, let maximum = bounds.maximum { camera.fit(minimum: minimum, maximum: maximum) }
            else if fitComparison { fit() }
        }
        viewportGeneration = UUID()
    }

    var canInsertBeforeSelectedFeature: Bool { !editing && selectedRecord != nil }

    func beginFeatureInsertion() {
        guard canInsertBeforeSelectedFeature, let anchor = selectedFeature, let prefix = part.historyPrefix(before: anchor) else { return }
        beginFeatureInsertion(before: anchor, using: prefix)
    }

    private func beginFeatureInsertion(before anchor: CADID, using prefix: PartEvaluation) {
        finishMeasurement(); exitBodyIsolation(); saveViewForEditing()
        updateComponentContext(componentOwner(ofFeature: anchor))
        featureInsertion = FeatureInsertionDraft(anchor: anchor, prefix: prefix)
        updateComponentViewport()
        picks = []; selectedFeature = nil; selectedBody = nil; error = nil; fit(); viewportGeneration = UUID()
    }

    private func firstLinkedInstance(of source: CADID) -> Feature? {
        part.package.manifest.features.first { feature in
            guard case .bodyInstance = feature.parameters, case .target(let target)? = feature.inputs.first else { return false }
            return target.bodyId == source
        }
    }

    private func linkedInstanceFeature(of instance: CADID) -> Feature? {
        authoringPart.package.manifest.features.first { feature in
            guard case .bodyInstance = feature.parameters else { return false }
            return feature.outputs.contains { $0.disposition == .create && $0.bodyId == instance }
        }
    }

    func linkedInstanceFeatureID(for body: CADID) -> CADID? {
        linkedInstanceFeature(of: body)?.id
    }

    func linkedSource(of instance: CADID) -> BodyVersion? {
        guard case .target(let source)? = linkedInstanceFeature(of: instance)?.inputs.first else { return nil }
        return source
    }

    func linkedInstanceBodies(for featureID: CADID) -> (source: CADID, instance: CADID)? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == featureID }),
              case .bodyInstance = feature.parameters, case .target(let source)? = feature.inputs.first,
              let instance = feature.outputs.first(where: { $0.disposition == .create }) else { return nil }
        return (source.bodyId, instance.bodyId)
    }

    private var selectedLinkedInstance: CADID? {
        if let feature = selectedRecord, case .bodyInstance = feature.parameters { return feature.id }
        return selectedBody.flatMap { linkedInstanceFeatureID(for: $0) }
    }

    var canMakeInstanceIndependent: Bool {
        selectedLinkedInstance.map(canMakeInstanceIndependent(_:)) ?? false
    }

    func canMakeInstanceIndependent(_ featureID: CADID) -> Bool {
        !editing && part.states[featureID] == .valid && linkedInstanceBodies(for: featureID) != nil
    }

    func beginMakeInstanceIndependent() {
        guard let instance = selectedLinkedInstance else { return }
        beginMakeInstanceIndependent(instance)
    }

    func beginMakeInstanceIndependent(_ featureID: CADID) {
        guard canMakeInstanceIndependent(featureID) else { return }
        finishMeasurement()
        saveViewForEditing()
        selectFeature(featureID)
        editingMode = .independentInstance(featureID)
        previewIndependentInstance()
    }

    func previewIndependentInstance() {
        guard let instance = independentInstance, !isWorking, confirmation == nil else { return }
        run(previewing: true) { document in
            let candidate = try await document.history.prepareIndependentInstance(instance)
            try Task.checkCancellation()
            guard document.independentInstance == instance else { return }
            document.review(candidate)
        }
    }

    func canEditSourceBeforeInstances(_ source: CADID) -> Bool {
        !editing && !commandSearch && firstLinkedInstance(of: source) != nil
    }

    func editSourceBeforeInstances(_ source: CADID) {
        guard canEditSourceBeforeInstances(source), let anchor = firstLinkedInstance(of: source) else { return }
        guard let prefix = part.historyPrefix(before: anchor.id), prefix.active[source] != nil else {
            report(SketchError.invalid("The source body is unavailable before the first linked instance. Repair its earlier features first."))
            return
        }
        beginFeatureInsertion(before: anchor.id, using: prefix)
        selectBody(source)
    }

    func setInsertionContinuesBody(_ enabled: Bool) { if canStartFeature { featureInsertion?.continuingBody = enabled } }

    var canMoveSelectedFeature: Bool {
        guard !editing, let id = selectedFeature, let bounds = part.package.manifest.featureMoveBounds(for: id) else { return false }
        return bounds.allowed.lowerBound < bounds.allowed.upperBound
    }

    func beginFeatureMove() {
        guard canMoveSelectedFeature, let id = selectedFeature, let bounds = part.package.manifest.featureMoveBounds(for: id) else { return }
        finishMeasurement(); error = nil; featureMove = FeatureMoveDraft(featureID: id, bounds: bounds); viewportGeneration = UUID()
    }

    func setFeatureMoveDestination(_ index: Int?) {
        guard !isWorking, confirmation == nil, let move = featureMove,
              index.map({ move.bounds.allowed.contains($0) && $0 != move.bounds.currentIndex }) ?? true else { return }
        featureMove?.destination = index; error = nil
    }

    func previewFeatureMove() {
        guard !isWorking, confirmation == nil, let move = featureMove, let destination = move.destination else { return }
        run(previewing: true) { document in
            let candidate = try await document.history.prepareMove(move.featureID, to: destination)
            try Task.checkCancellation(); document.review(candidate)
        }
    }

    var canReturnToEditorFromReview: Bool {
        confirmation != nil && (sketch != nil || command != nil || isEditingParameters || featureMove != nil || componentPlacementDraft != nil)
            && !fileFinalizing
    }

    func returnToEditorFromReview() {
        guard canReturnToEditorFromReview, let candidate = confirmation else { return }
        let issue = reviewProfileFeature.flatMap { candidate.result.invalidProfile(for: $0) }
        restoreReviewCamera()
        if let sketch {
            inspectingSolidDuringSketch = false
            if let issue, issue.sketch == sketch.id {
                profileIssues = issue.failure.affectedSketchEntities
                error = issue.failure.message
            }
        } else if featureMove == nil, componentPlacementDraft == nil { previewMatchesInputs = true; settledPreview = candidate }
        projectionSourceAfterReview = nil; confirmation = nil; viewportGeneration = UUID()
    }

    private func restoreReviewCamera() {
        reviewProfileFeature = nil
        guard let reviewCamera else { return }
        stopCameraTurn(); cancelProjectionTransition(); camera = reviewCamera; self.reviewCamera = nil
    }

    func setReviewView(_ view: ReviewView) {
        guard confirmation != nil || ((isEditingParameters || inlineSolidDimensionDraft != nil || editingGear != nil) && preview != nil),
              reviewView != view else { return }
        reviewView = view; viewportGeneration = UUID()
    }

    func canFitContinuation(section: ViewportSection? = nil) -> Bool {
        continuationBodies.contains { section?.retainsAny(of: $0.scene.properties) ?? true }
    }

    func fitContinuation(section: ViewportSection? = nil) {
        var bounds = ViewBounds()
        for body in continuationBodies { bounds.include(body, in: section, caps: []) }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        clearReviewProfileFocus()
        stopCameraTurn(); camera.fit(minimum: minimum, maximum: maximum)
    }

    private var continuationBodies: [EvaluatedBody] {
        guard let confirmation, let id = confirmation.insertionContinuation else { return [] }
        return reviewBodies(for: id, in: part) + reviewBodies(for: id, in: confirmation.result)
    }

    func reviewFitView(for featureID: CADID, section: ViewportSection? = nil) -> ReviewView? {
        guard let confirmation, confirmation.downstreamProblems.contains(where: { $0.id == featureID }) else { return nil }
        func hasGeometry(in evaluation: PartEvaluation) -> Bool {
            reviewBodies(for: featureID, in: evaluation).contains { section?.retainsAny(of: $0.scene.properties) ?? true }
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
        for body in reviewBodies(for: featureID, in: evaluation) { bounds.include(body, in: section, caps: caps[body.version] ?? []) }
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        clearReviewProfileFocus()
        stopCameraTurn(); setReviewView(view); camera.fit(minimum: minimum, maximum: maximum)
    }

    func hasReviewProfileIssue(for id: CADID) -> Bool {
        guard let candidate = confirmation, candidate.downstreamProblems.contains(where: { $0.id == id }) else { return false }
        return candidate.result.invalidProfile(for: id) != nil
    }

    private func reviewProfileBounds(for id: CADID, in section: ViewportSection?) -> ViewBounds {
        var bounds = ViewBounds()
        guard hasReviewProfileIssue(for: id), let result = confirmation?.result, let issue = result.invalidProfile(for: id),
              let sketch = result.sketches[issue.sketch] else { return bounds }
        for entity in sketch.solution.sketch.entities
            where !entity.construction && issue.failure.affectedSketchEntities.contains(entity.id.description) {
            let ref = ViewportSketchPath.Reference(profile: issue.sketch, entity: entity.id, isAxis: false)
            let curve = ViewportSketch(reference: ref, curve: entity.curve, frame: sketch.frame)
            for point in curve.extentPoints(in: section) { bounds.include(point) }
        }
        return bounds
    }

    func canFitReviewProfileIssue(for id: CADID, section: ViewportSection? = nil) -> Bool {
        reviewProfileBounds(for: id, in: section).minimum != nil
    }

    func fitReviewProfileIssue(for id: CADID, section: ViewportSection? = nil) {
        let bounds = reviewProfileBounds(for: id, in: section)
        guard let minimum = bounds.minimum, let maximum = bounds.maximum else { return }
        reviewProfileFeature = id
        stopCameraTurn(); setReviewView(.proposed)
        camera.fit(minimum: minimum, maximum: maximum); viewportGeneration = UUID()
    }

    private func clearReviewProfileFocus() {
        guard reviewProfileFeature != nil else { return }
        reviewProfileFeature = nil; viewportGeneration = UUID()
    }

    private func reviewBodies(for featureID: CADID, in evaluation: PartEvaluation) -> [EvaluatedBody] {
        guard let feature = evaluation.package.manifest.features.first(where: { $0.id == featureID }) else { return [] }
        let visible = evaluation.visibleBodies, outputs = Set(feature.outputs.map(\.bodyId))
        let resultingBodies = visible.filter { outputs.contains($0.id) }
        if !resultingBodies.isEmpty { return resultingBodies }
        let inputs = Set(feature.inputs.compactMap { input -> CADID? in
            switch input {
            case .target(let v), .tool(let v), .face(let v, _), .vertex(let v, _), .projectedEdge(let v, _, _): v.bodyId
            default: nil
            }
        })
        return visible.filter { inputs.contains($0.id) }
    }

    func keepChange() {
        if let plan = modelingPlan, plan.isActive {
            guard plan.phase == .ready else { return }
            do { try applyModelingPlan(id: plan.id) }
            catch { self.error = error.localizedDescription }
        } else if let confirmation {
            if let draft = componentPlacementDraft {
                let framing = camera
                do {
                    try accept(confirmation)
                    updateComponentContext(draft.componentID)
                    camera = framing
                } catch { report(error) }
            } else { commit(confirmation) }
        }
    }

    func cancelCommand() {
        guard !fileFinalizing else { return }
        if cancelCurrentModelingPlan() { return }
        if cancelRepeatArrangementDrag() { return }
        if cancelExtrusionDepthDrag() { return }
        if isCapturingIntersectingProfileTargets { cancelIntersectingProfileTargetCapture(); return }
        if cancelDirectBodyPlacement() { return }
        if cancelComponentPlacementHandle() { return }
        if assemblyMotionFaceRequest != nil { assemblyMotionFaceRequest = nil; viewportGeneration = UUID(); return }
        if explodedEditorID != nil { closeExplodedEditor(); return }
        if isShowingExplodedView { showExplodedView(false); return }
        if confirmation != nil { cancelSketchEditing(); return }
        if !commandSearch {
            if isShowingSketchSolidPreview { returnFromSketchSolidPreview(); return }
            switch sketchSubEditor {
            case .pattern(let p) where p.pickingCenter: toggleSketchPatternCenterPicking(); return
            case .move(let move) where move.pickingPivot: toggleSketchPivotPicking(); return
            case .projection: cancelSketchProjection(); return
            case .closingEdge: cancelSketchClosingEdge(); return
            case .mirror, .move, .pattern, .paste, .outline, .fillet, .relation, .resizeRectangle: cancelSketchPreviewSubEditor(); return
            case nil: break
            }
            if faceRepair != nil { cancelFaceRepair(); return }
            switch modelPlacement {
            case .holePattern(let pick): toggleHolePatternPick(pick); return
            case .holeOmissions(let snapshot):
                changeCommand { $0.hole?.omittedPositions = snapshot }
                if stopModelPlacement() { previewCommand() }; return
            case .draftWalls(let snapshot, let previous):
                changeCommand { $0.draftWalls = snapshot }
                finishSelectionPlacement(reusing: previous); return
            case .profileContours(let snapshot):
                changeCommand { $0.profileCurveIDs = snapshot }
                if stopModelPlacement() { previewCommand() }; return
            case .profileRegion:
                toggleProfileRegionPicking(); return
            case .booleanTools(let snapshot, let previous):
                changeCommand { $0.booleanTools = snapshot }
                finishSelectionPlacement(reusing: previous); return
            case .stockTargets(let scope, let snapshot, let previous):
                changeCommand { scope.setTargets(snapshot, in: &$0) }
                finishSelectionPlacement(reusing: previous); return
            case .finishFaceEdges:
                stopFinishFaceEdgePicking(); return
            case .threadReference(let reference): toggleThreadReferencePicking(reference); return
            case .sweepPathSegment(let index): toggleSweepPathReplacement(at: index); return
            case .patternCenter: togglePatternCenterPicking(); return
            case .modelPlaneFace, .revolveAxisEdge:
                if isPickingModelPlaneFace, command?.kind == .bodyPattern || command?.kind == .draft, isWorking, !isPreviewing {
                    cancelLoad(keepingPreview: true)
                }
                if stopModelPlacement(), !canApplyPreview { previewCommand() }; return
            case .body(_, let previous): finishSelectionPlacement(reusing: previous); return
            case nil: break
            }
        }
        guard sketch != nil, !commandSearch else { cancelEditing(); return }
        if isRebuildingSketch {
            if isWorking { cancelLoad() }
            if let solvingSketchGesture { canceledSketchGestures.insert(solvingSketchGesture) }
            canceledSketchGestures.formUnion(pendingSketchEdits.compactMap(\.gesture))
            retireSketchSolves(); sketchTools.cancelGesture(); sketchDraftRestore = UUID()
        } else if inspectingSolidDuringSketch { switchWorkspace(to: .sketch) }
        else { sketchTools.cancelInteraction() }
    }

    func cancelSketchEditing() {
        let resume = fileFinalizing || commandSearch || sketch == nil ? nil : profileRepair
        cancelEditing()
        if let resume { resumeProfileCommand(resume, repaired: false) }
    }

    func cancelEditing() {
        guard !fileFinalizing else { return }
        if cancelCurrentModelingPlan() { return }
        if commandSearch { commandSearch = false; return }
        if motorEditorID != nil { closeMotor(); return }
        if linkageState != nil { closeLinkage(); return }
        if compoundState != nil { closeCompound(); return }
        if suspensionOpen { closeSuspension(); return }
        if assemblyMotionEditorID != nil { cancelAssemblyMotion(); return }
        if productConfigurationEditorID != nil { cancelProductConfigurations(); return }
        if manufacturingChecksEditorID != nil { cancelManufacturingChecks(); return }
        if !editing, measurementMode != nil { finishMeasurement(); return }
        if !editing { picks = []; selectedBody = nil; selectedFeature = nil }
        resolveImport(accept: false); cancelLoad(); restoreReviewCamera()
        let restoreSelection: Bool = featureInsertion != nil || {
            switch editingMode {
            case .sketch, .sketchPlane, .pathPlane, .midplane, .angledPlane, .vertexPlane, .independentInstance, .nativeInsertion,
                 .componentPlacement: true
            default: false
            }
        }()
        let framingOrigin = commandFraming?.reframed == true ? commandFraming?.original : nil
        closeEditor(restoringSketchSelection: restoreSelection)
        if let framingOrigin { stopCameraAnimations(); camera = framingOrigin }
        error = nil
    }

    func undo() {
        guard canUndo else { return }
        if let session = sketch { restoreSketch(sketchHistory.undo(from: session)); return }
        finishWorkflowRecordingForHistory()
        history.undo(); refresh()
    }

    func redo() {
        guard canRedo else { return }
        if let session = sketch { restoreSketch(sketchHistory.redo(from: session)); return }
        finishWorkflowRecordingForHistory()
        history.redo(); refresh()
    }

    private func restoreSketch(_ session: SketchSession?) {
        guard let session else { return }
        sketchTools.choose(sketchTools.tool); sketchTools.dimensionRequest = nil; sketchTools.clearSelection()
        sketchEditFeedback = SketchEditFeedback(); profileIssues = []; error = nil
        sketch = session; sketchDraftRestore = UUID()
    }

    func setUnits(_ unit: LengthUnit) { mutate { $0.manifest.displayLengthUnit = unit } }

    func saveDesignChecks(_ checks: SavedDesignChecks?) throws {
        guard !saving, !fileFinalizing, !isWorking, !isExporting, canStartFeature else {
            throw SketchError.invalid("Finish the current operation before changing saved design checks.")
        }
        if try history.saveDesignChecks(checks) { refresh(retainingVisiblePicks: true) }
    }

    func saveMotorCheck(_ reading: any MotorCheckReading, name: String) throws {
        guard !saving, !fileFinalizing, !isWorking, !isExporting else {
            throw SketchError.invalid("Finish the current operation before saving the check.")
        }
        let checks = try reading.saved(in: self, name: name)
        if try history.saveDesignChecks(checks) {
            closeMotor()
            refresh(retainingVisiblePicks: true)
        }
    }

    func saveMotor(_ drive: MotorDrive?) throws {
        guard !saving, !fileFinalizing, !isWorking, !isExporting, motorEditorID != nil || canStartFeature else {
            throw SketchError.invalid("Finish the current operation before saving the motor.")
        }
        if try history.saveMotorDrive(drive) { refresh(retainingVisiblePicks: true) }
    }

    var canEditAssemblyMotion: Bool {
        canStartFeature && !saving && !commandSearch
            && (part.active.count >= 2 || !assemblyMotionJoints.isEmpty || !assemblyMotionScrewDrives.isEmpty)
    }

    var assemblyMotionJoints: [AssemblyJoint] { part.package.manifest.assemblyJoints }
    var assemblyMotionScrewDrives: [ScrewDrive] { part.package.manifest.screwDrives }
    var assemblyMotionConfiguration: AssemblyConfiguration {
        AssemblyConfiguration(joints: assemblyMotionJoints, drives: assemblyMotionScrewDrives)
    }
    var assemblyMotionDiagnostics: [CADID: String] {
        let pose = displayPart.assembly
        return pose.diagnostics.merging(pose.screwDriveDiagnostics) { ordinary, _ in ordinary }
    }
    var assemblyMotionFaceRole: AssemblyMotionFaceRole? { assemblyMotionFaceRequest?.role }
    var assemblyMotionExcludedBody: CADID? { assemblyMotionFaceRequest?.excludedBody }

    func pickAssemblyMotionFace(_ role: AssemblyMotionFaceRole, jointID: CADID, excluding body: CADID?) {
        guard assemblyMotionEditorID != nil, !isWorking else { return }
        if assemblyMotionFaceRequest?.role == role, assemblyMotionFaceRequest?.jointID == jointID {
            assemblyMotionFaceRequest = nil
        } else {
            assemblyMotionFaceRequest = .init(role: role, jointID: jointID, excludedBody: body)
        }
        assemblyMotionFaceSelection = nil
        error = nil
        viewportGeneration = UUID()
    }

    private func selectAssemblyMotionFace(_ pick: Pick?) {
        guard let request = assemblyMotionFaceRequest else { return }
        guard let pick, pick.kind == .face, !pick.key.isEmpty, pick.version.bodyId != request.excludedBody,
              part.active[pick.version.bodyId] == pick.version,
              part.versions[pick.version]?.scene.mesh.hasPersistentPlanarFace(for: pick.key) == true else {
            error = "Choose a visible planar face on a different body."
            return
        }
        assemblyMotionFaceRequest = nil
        assemblyMotionFaceSelection = .init(role: request.role, jointID: request.jointID, pick: pick)
        error = nil
        viewportGeneration = UUID()
    }

    func assemblyMotionAxis(for joint: CADID) -> SIMD3<Double>? {
        displayPart.assembly.axisByJoint[joint]?.direction
    }

    var hasMovableJoint: Bool {
        !assemblyMotionScrewDrives.isEmpty || assemblyMotionJoints.contains { !$0.movableCoordinates.isEmpty }
    }

    var canMoveJoint: Bool {
        canEditAssemblyMotion && hasMovableJoint && !isExporting && viewportSection == nil && blueprintSplit == nil
    }

    var jointChoices: [(id: CADID, name: String)] {
        assemblyMotionJoints.filter { !$0.movableCoordinates.isEmpty }.map { ($0.id, $0.name) }
            + assemblyMotionScrewDrives.map { ($0.id, $0.name) }
    }

    /// Exact candidates already contain the transforms. Never draw them twice.
    var viewportMotion: [CADID: MotorDrive.Motion] {
        if linkageState != nil { return linkagePose }
        if compoundState != nil { return compoundPose }
        if suspensionOpen { return suspensionPose }
        if let jointPlayback { return assemblyMotionCandidate == nil ? jointPlayback.pose : [:] }
        return motorPose
    }

    func beginMovingJoint() {
        guard canMoveJoint else { return }
        let choices = jointChoices
        let selected = selectedBody
        var initial: JointPlayback?
        var failure: Error?
        for choice in choices {
            do {
                let motion = try InteractiveMotion(id: choice.id, in: part, coordinate: initialCoordinate(for: choice.id))
                guard !motion.members.isDisjoint(with: visibleBodyIDs) else { continue }
                if initial == nil || selected.map(motion.members.contains) == true {
                    initial = JointPlayback(motion, bodies: part.assembledBodies)
                }
                if selected == nil || motion.primary == selected { break }
            } catch { failure = error }
        }
        guard let initial else {
            if let failure { report(failure) }
            else { error = "Show the moving body before starting Move Joint." }
            return
        }
        openJointPlayback(initial, automated: false)
    }

    func openJointPlayback(_ state: JointPlayback, automated: Bool) {
        guard canMoveJoint else { return }
        finishMeasurement()
        stopCameraTurn()
        picks = []
        automatedJointSession = automated ? UUID() : nil
        jointPlayback = state
        assemblyMotionEditorID = UUID()
        checkCurrentAssemblyInterference()
    }

    private func initialCoordinate(for id: CADID) -> AssemblyJoint.Axis? {
        assemblyMotionJoints.first { $0.id == id }?.movableCoordinates.first ?? nil
    }

    func selectMovingJoint(_ id: CADID) {
        selectMovingJoint(id, coordinate: initialCoordinate(for: id))
    }

    func selectMovingJoint(_ id: CADID, coordinate: AssemblyJoint.Axis?) {
        guard let current = jointPlayback, id != current.motion.id || coordinate != current.motion.coordinate else { return }
        do {
            let next = try InteractiveMotion(id: id, in: part, coordinate: coordinate)
            guard !next.members.isDisjoint(with: visibleBodyIDs) else {
                error = "Show the moving body before choosing this motion."
                return
            }
            stopJointCycle()
            assemblyMotionDraftChanged()
            var state = JointPlayback(next, bodies: part.assembledBodies)
            state.stopAtContact = current.stopAtContact
            automatedJointSession = nil
            jointPlayback = state
            checkCurrentAssemblyInterference()
        } catch { report(error) }
    }

    private func stopJointCycle() {
        jointCycleTask?.cancel()
        jointCycleTask = nil
        if jointPlayback?.playing == true { jointPlayback?.playing = false }
    }

    func setJointContact(_ enabled: Bool) {
        guard var state = jointPlayback, state.stopAtContact != enabled else { return }
        stopJointCycle()
        assemblyMotionDraftChanged()
        automatedJointSession = nil
        state.playing = false
        state.stopAtContact = enabled
        state.pendingContact = nil
        state.move(to: state.motion.saved)
        jointPlayback = state
        checkCurrentAssemblyInterference()
    }

    /// One directional sweep serves the entire gesture and subsequent cycles.
    /// Coalesce pointer updates behind the native solve. A reversal onto the
    /// other side of the saved pose cancels the old request and its completion.
    private func requestJointPosition(_ value: Double, finish: Bool) {
        guard let state = jointPlayback, let editor = assemblyMotionEditorID else { return }
        let motion = state.motion, target = motion.clamped(value)
        let increasing = target > motion.saved
        if let pending = state.pendingContact, isWorking, target != motion.saved,
           (pending.target > motion.saved) == increasing {
            jointPlayback?.pendingContact = (target, finish)
            return
        }
        if isWorking || assemblyMotionCandidate != nil || assemblyMotionInterference != nil || error != nil {
            assemblyMotionDraftChanged()
        }
        jointPlayback?.pendingContact = nil
        if state.stopAtContact, target != motion.saved, state.contactBounds[increasing] == nil {
            jointPlayback?.pendingContact = (target, finish)
            let end = increasing ? motion.limits.upperBound : motion.limits.lowerBound
            run(previewing: true, then: { document in
                guard document.assemblyMotionEditorID == editor, document.jointPlayback?.motion.id == motion.id,
                      document.jointPlayback?.motion.coordinate == motion.coordinate,
                      let latest = document.jointPlayback?.pendingContact else { return }
                document.jointPlayback?.pendingContact = nil
                guard document.error == nil else { document.stopJointCycle(); return }
                document.placeJoint(latest.target, finish: latest.finish)
            }) { document in
                let bound = try await motion.contactLimit(toward: end, in: document.part, using: document.geometry)
                try Task.checkCancellation()
                guard document.assemblyMotionEditorID == editor, document.jointPlayback?.motion.id == motion.id,
                      document.jointPlayback?.motion.coordinate == motion.coordinate else { return }
                document.jointPlayback?.contactBounds[increasing] = bound
            }
        } else {
            placeJoint(target, finish: finish)
        }
    }

    private func placeJoint(_ target: Double, finish: Bool) {
        jointPlayback?.move(to: target)
        if finish || (jointPlayback?.playing == true && jointPlayback?.contact != nil) { settleJoint() }
    }

    func scrubJoint(to value: Double, finish: Bool = false) {
        guard jointPlayback != nil, value.isFinite else { return }
        stopJointCycle()
        requestJointPosition(value, finish: finish)
    }

    func settleJoint() {
        stopJointCycle()
        guard let playback = jointPlayback else { return }
        if playback.pendingContact != nil && isWorking {
            jointPlayback?.pendingContact?.finish = true
            return
        }
        if playback.position == playback.motion.saved {
            checkCurrentAssemblyInterference()
        } else {
            do { previewAssemblyMotion(try playback.motion.configuration(at: playback.position)) }
            catch { report(error) }
        }
    }

    var canApplyJointPosition: Bool {
        guard let playback = jointPlayback, !playback.playing, playback.pendingContact == nil,
              let configuration = try? playback.motion.configuration(at: playback.position) else { return false }
        return canApplyAssemblyMotion(configuration)
    }

    func setJointSpeed(_ multiplier: Double) {
        guard [0.25, 0.5, 1, 2].contains(multiplier) else { return }
        jointPlayback?.speed = multiplier
    }

    func toggleJointCycle() {
        guard let playback = jointPlayback, let editor = assemblyMotionEditorID else { return }
        if playback.playing { settleJoint(); return }
        guard playback.pendingContact == nil else { return }
        assemblyMotionDraftChanged()
        jointPlayback?.playing = true
        jointCycleTask = Task { @MainActor [weak self] in
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let self, self.assemblyMotionEditorID == editor, self.jointPlayback?.playing == true else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = min(now - previous, 0.1)
                previous = now
                if self.jointPlayback?.stopAtContact == true {
                    guard self.jointPlayback?.pendingContact == nil,
                          let target = self.jointPlayback?.nextPosition(seconds: elapsed) else { continue }
                    self.requestJointPosition(target, finish: false)
                } else {
                    self.jointPlayback?.advance(seconds: elapsed)
                }
            }
        }
    }

    func beginAssemblyMotion() {
        openAssemblyMotion(start: .standard)
    }

    private func openAssemblyMotion(start: AssemblyMotionStart) {
        guard canEditAssemblyMotion else { return }
        finishMeasurement()
        assemblyMotionStart = start
        assemblyMotionEditorID = UUID()
        picks = []
        error = nil
        if !assemblyMotionJoints.isEmpty || !assemblyMotionScrewDrives.isEmpty { checkCurrentAssemblyInterference() }
    }

    func screwDrivePairs(excluding unavailable: Set<CADID>) -> [ScrewDrive.Pair] {
        let reserved = unavailable.union(part.fitFollowLinks.map(\.child.bodyId))
        let pairs = manifestCache.screwDrivePairs ?? ScrewDrive.availablePairs(in: part)
        manifestCache.screwDrivePairs = pairs
        return pairs.filter { pair in
            !reserved.contains(pair.shaft.bodyID) && !reserved.contains(pair.nut.bodyID)
        }
    }

    private var unassignedScrewDrivePairs: [ScrewDrive.Pair] {
        guard assemblyMotionJoints.count + assemblyMotionScrewDrives.count < AssemblyJoint.maximumCount else { return [] }
        let unavailable = assemblyMotionJoints.map(\.child.bodyID)
            + assemblyMotionScrewDrives.flatMap { [$0.shaft.bodyID, $0.nut.bodyID] }
        return screwDrivePairs(excluding: Set(unavailable))
    }

    func screwDrive(for bodyID: CADID) -> ScrewDrive? {
        assemblyMotionScrewDrives.first { $0.shaft.bodyID == bodyID || $0.nut.bodyID == bodyID }
    }

    var canStartScrewDriveSearch: Bool {
        guard featureInsertion == nil else { return false }
        let selected = selectedBody ?? selectedRecord?.outputs.first?.bodyId
        return selected.flatMap(screwDrive(for:)) != nil || !unassignedScrewDrivePairs.isEmpty
    }

    func canOpenScrewDrive(for bodyID: CADID) -> Bool {
        featureInsertion == nil && canEditAssemblyMotion && (screwDrive(for: bodyID) != nil
            || unassignedScrewDrivePairs.contains {
                $0.shaft.bodyID == bodyID || $0.nut.bodyID == bodyID
            })
    }

    func beginScrewDrive(for bodyID: CADID? = nil) {
        guard featureInsertion == nil, canEditAssemblyMotion else { return }
        let selected = bodyID ?? selectedBody ?? selectedRecord?.outputs.first?.bodyId
        if let selected, let saved = screwDrive(for: selected) {
            openAssemblyMotion(start: .selectDrive(saved.id)); return
        }
        let pairs = unassignedScrewDrivePairs
        guard !pairs.isEmpty else { return }
        let matching = pairs.filter { $0.shaft.bodyID == selected || $0.nut.bodyID == selected }
        guard bodyID == nil || !matching.isEmpty else { return }
        let preferredNut = matching.count == 1 ? matching.first?.nut.bodyID : nil
        openAssemblyMotion(start: .createDrive(preferredNut: preferredNut))
    }

    func assemblyMotionDraftChanged() {
        guard assemblyMotionEditorID != nil else { return }
        if isWorking { cancelLoad() }
        clearAssemblyMotionPreview()
        error = nil
    }

    private func clearAssemblyMotionPreview() {
        assemblyMotionRequest = nil
        assemblyMotionCandidate = nil
        assemblyMotionInterference = nil
        assemblyMotionTravel = []
        viewportGeneration = UUID()
    }

    func canApplyAssemblyMotion(_ joints: [AssemblyJoint]) -> Bool {
        canApplyAssemblyMotion(AssemblyConfiguration(joints: joints, drives: assemblyMotionScrewDrives))
    }

    func canApplyAssemblyMotion(_ configuration: AssemblyConfiguration) -> Bool {
        assemblyMotionEditorID != nil && !isWorking && !saving && !fileFinalizing
            && configuration != assemblyMotionConfiguration && configuration == assemblyMotionRequest && assemblyMotionCandidate != nil
    }

    private func capturingAssemblyClocking(_ joints: [AssemblyJoint]) async throws -> [AssemblyJoint] {
        let saved = Dictionary(uniqueKeysWithValues: assemblyMotionJoints.map { ($0.id, $0) })
        let authored = part
        func capture(_ anchor: AssemblyJoint.Anchor, prior: AssemblyJoint.Anchor?) async throws -> AssemblyJoint.Anchor {
            guard anchor != prior else { return anchor }
            guard let version = authored.active[anchor.bodyID], let body = authored.versions[version] else {
                throw SketchError.invalid("Choose a face on an available body.")
            }
            return try await anchor.capturingClocking(for: body, using: geometry)
        }
        var prepared: [AssemblyJoint] = []
        for joint in joints {
            try Task.checkCancellation()
            if joint.kind.isConstraint { prepared.append(joint); continue }
            let before = saved[joint.id]
            let parent = try await capture(joint.parent, prior: before?.parent)
            let child = try await capture(joint.child, prior: before?.child)
            prepared.append(try AssemblyJoint(id: joint.id, name: joint.name, kind: joint.kind, parent: parent, child: child,
                                              position: joint.position, minimum: joint.minimum, maximum: joint.maximum,
                                              leadMMPerTurn: joint.leadMMPerTurn, axes: joint.axes, cam: joint.cam, spring: joint.spring))
        }
        return prepared
    }

    private func checkCurrentAssemblyInterference() {
        guard let editor = assemblyMotionEditorID else { return }
        run(previewing: true) { document in
            let report = try await document.interferenceReport(for: document.part)
            try Task.checkCancellation()
            guard document.assemblyMotionEditorID == editor else { return }
            document.assemblyMotionInterference = report
            document.viewportGeneration = UUID()
        }
    }

    private func interferenceReport(for evaluation: PartEvaluation) async throws -> AssemblyInterference.Report {
        let report = try await AssemblyInterference.check(bodies: evaluation.assembledBodies,
                                                         moving: Set(evaluation.active.keys), using: geometry)
        let pose = evaluation.assembly
        var placementIssues = Array(pose.diagnostics.values) + Array(pose.fittedDiagnostics.values) + Array(pose.screwDriveDiagnostics.values)
        if let issue = evaluation.featureRebuildIssue { placementIssues.append(issue) }
        return .init(overlaps: report.overlaps, issues: report.issues + placementIssues.sorted().map { .poseUnavailable($0) })
    }

    func previewAssemblyMotion(_ joints: [AssemblyJoint]) {
        previewAssemblyMotion(AssemblyConfiguration(joints: joints, drives: assemblyMotionScrewDrives))
    }

    func previewAssemblyMotion(_ configuration: AssemblyConfiguration) {
        guard let editor = assemblyMotionEditorID, !saving, !fileFinalizing else { return }
        assemblyMotionFaceRequest = nil
        assemblyMotionFaceSelection = nil
        clearAssemblyMotionPreview()
        run(previewing: true) { document in
            let joints = try await document.capturingAssemblyClocking(configuration.joints)
            let prepared = AssemblyConfiguration(joints: joints, drives: configuration.drives)
            let candidate = try await document.history.prepareAssemblyConfiguration(prepared)
            let report = try await document.interferenceReport(for: candidate.result)
            try Task.checkCancellation()
            guard document.assemblyMotionEditorID == editor else { return }
            document.assemblyMotionRequest = configuration
            document.assemblyMotionInterference = report
            document.assemblyMotionCandidate = candidate
            document.viewportGeneration = UUID()
        }
    }

    func applyAssemblyMotion() {
        guard jointPlayback == nil || canApplyJointPosition else { return }
        guard let request = assemblyMotionRequest, canApplyAssemblyMotion(request), let candidate = assemblyMotionCandidate else { return }
        do { try accept(candidate) } catch { report(error) }
    }

    func detachAssemblyJoint(_ id: CADID) {
        guard assemblyMotionEditorID != nil, !isWorking, !saving, !fileFinalizing else { return }
        run { document in
            let candidate = try await document.history.prepareAssemblyDetach(id)
            try Task.checkCancellation()
            try document.accept(candidate)
        }
    }

    func checkAssemblyTravel(_ id: CADID, joints: [AssemblyJoint]) {
        checkAssemblyTravel(id, configuration: AssemblyConfiguration(joints: joints, drives: assemblyMotionScrewDrives))
    }

    func checkAssemblyTravel(_ id: CADID, configuration: AssemblyConfiguration, adaptive: Bool = false,
                             coordinate: AssemblyJoint.Axis? = nil,
                             minimumClearance: Double = 0, clearanceBodyID: CADID? = nil) {
        guard let editor = assemblyMotionEditorID, !isWorking, !saving, !fileFinalizing else { return }
        assemblyMotionTravel = []
        run(previewing: true) { document in
            let samples = try await document.assemblyTravelSamples(id, configuration: configuration, adaptive: adaptive, coordinate: coordinate,
                                                                   minimumClearance: minimumClearance, clearanceBodyID: clearanceBodyID)
            try Task.checkCancellation()
            guard document.assemblyMotionEditorID == editor else { return }
            document.assemblyMotionTravel = samples
        }
    }

    /// Evaluate the proposed motion against a snapshot, without changing the editor or committed pose.
    func assemblyTravelSamples(_ id: CADID, configuration: AssemblyConfiguration,
                               adaptive: Bool, coordinate: AssemblyJoint.Axis? = nil, minimumClearance: Double = 0,
                               clearanceBodyID: CADID? = nil) async throws -> [AssemblyInterference.Sample] {
        let before = part, service = geometry
        let baseline = assemblyMotionConfiguration
        let joints = try await capturingAssemblyClocking(configuration.joints)
        let prepared = AssemblyConfiguration(joints: joints, drives: configuration.drives)
        return try await AssemblyInterference.checkTravel(id, in: before, baseline: baseline,
                                                          configuration: prepared, adaptive: adaptive, minimumClearance: minimumClearance,
                                                          clearanceBodyID: clearanceBodyID, coordinate: coordinate, using: service)
    }

    func cancelAssemblyMotion() {
        guard assemblyMotionEditorID != nil else { return }
        cancelLoad()
        stopJointCycle()
        jointPlayback = nil
        automatedJointSession = nil
        assemblyMotionEditorID = nil
        assemblyMotionStart = .standard
        assemblyMotionFaceRequest = nil
        assemblyMotionFaceSelection = nil
        clearAssemblyMotionPreview()
        error = nil
    }

    var canEditExplodedView: Bool {
        guard case .none = editingMode else { return false }
        return motorEditorID == nil && explodedEditorID == nil && assemblyMotionEditorID == nil && featureInsertion == nil && !isWorking && !saving
            && !fileFinalizing && !commandSearch && confirmation == nil && pendingImport == nil && !part.bodies.isEmpty
    }

    var canToggleExplodedView: Bool {
        isShowingExplodedView || explodedEditorID != nil || (canEditExplodedView && part.package.manifest.explodedView != nil)
    }

    var canShowExplodedDrawing: Bool {
        part.package.manifest.explodedView != nil && !part.bodies.isEmpty && !fileFinalizing && !isWorking
            && (!editing || explodedEditorID != nil || isShowingExplodedView)
    }

    var explodedPreviewOffsets: [CADID: SIMD3<Double>] {
        guard isShowingExplodedView else { return [:] }
        let layout = explodedEditorID == nil ? part.package.manifest.explodedView : explodedDraftLayout
        let offsets = layout?.offsets ?? [:]
        return explodedFraction == 1 ? offsets : offsets.mapValues { $0 * explodedFraction }
    }

    func scrubExplosion(_ fraction: Double) {
        guard isShowingExplodedView, fraction.isFinite else { return }
        stopExplosion()
        explodedFraction = min(1, max(0, fraction))
    }

    func stopExplosion() {
        explosionTask?.cancel()
        explosionTask = nil
        explosionPlaying = false
    }

    func playExplosion() {
        guard isShowingExplodedView, !explosionPlaying else { return }
        if explodedFraction == 1 { explodedFraction = 0 }
        let start = ProcessInfo.processInfo.systemUptime - 3 * explodedFraction
        explosionPlaying = true
        explosionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.isShowingExplodedView {
                self.explodedFraction = min(1, (ProcessInfo.processInfo.systemUptime - start) / 3)
                if self.explodedFraction >= 1 { self.stopExplosion(); return }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    func beginExplodedView() {
        openExplodedEditor(part.package.manifest.explodedView)
    }

    func previewAutomatedExplosion(_ layout: ExplodedViewLayout?) throws -> UUID {
        guard canEditExplodedView, !isShowingExplodedView, !showsStudio, !isExporting, !waitingForInitialContents else {
            throw ModelInputError("Return to the assembled model and finish editing before previewing an explosion.")
        }
        try validateExplodedPlacement(layout)
        let id = UUID()
        openExplodedEditor(layout)
        explodedAutomationPreview = id
        return id
    }

    private func openExplodedEditor(_ layout: ExplodedViewLayout?) {
        guard canEditExplodedView else { return }
        explodedDraftLayout = layout
        explodedEditorID = UUID()
        error = nil
        showExplodedView(true)
    }

    func invalidateExplodedPreview() { explodedAutomationPreview = nil }

    func updateExplodedDraft(_ layout: ExplodedViewLayout?) {
        guard explodedEditorID != nil, explodedDraftLayout != layout else { return }
        scrubExplosion(1)
        invalidateExplodedPreview()
        explodedDraftLayout = layout
    }

    func validateExplodedPlacement(_ layout: ExplodedViewLayout?) throws {
        guard let offsets = layout?.offsets else { return }
        let range = -SketchCoordinateSpace.worldLimit...SketchCoordinateSpace.worldLimit
        for body in part.assembledBodies {
            guard let offset = offsets[body.id] else { continue }
            let bounds = body.scene.properties
            for axis in 0..<3 where !range.contains(bounds.minimum[axis] + offset[axis])
                || !range.contains(bounds.maximum[axis] + offset[axis]) {
                let name = bodyDisplayNames.label(for: body.id)
                throw SketchError.invalid("The offset would move \(name) outside the drawing coordinate limits.")
            }
        }
    }

    @discardableResult
    func saveExplodedView(_ layout: ExplodedViewLayout?) -> Bool {
        guard explodedEditorID != nil, !isWorking, !saving, !fileFinalizing else { return false }
        do {
            try validateExplodedPlacement(layout)
            invalidateExplodedPreview()
            if try history.saveExplodedView(layout) { refresh(retainingVisiblePicks: true) }
            updateExplodedDraft(layout)
            error = nil
            return true
        } catch {
            report(error)
            return false
        }
    }

    func toggleSavedExplodedView() {
        if isShowingExplodedView { showExplodedView(false) }
        else if canEditExplodedView, part.package.manifest.explodedView != nil { showExplodedView(true) }
        else if explodedEditorID != nil { showExplodedView(true) }
    }

    func showExplodedView(_ shown: Bool) {
        guard isShowingExplodedView != shown, !shown || canToggleExplodedView else { return }
        stopExplosion()
        explodedFraction = 1
        stopCameraAnimations()
        if shown {
            finishMeasurement()
            assembledCamera = camera
            isShowingExplodedView = true
            orient(.isometric, animated: false)
            fit()
        } else {
            isShowingExplodedView = false
            if let assembledCamera { camera = assembledCamera }
            assembledCamera = nil
        }
        viewportGeneration = UUID()
    }

    func closeExplodedEditor() {
        showExplodedView(false)
        invalidateExplodedPreview()
        explodedEditorID = nil
        explodedDraftLayout = nil
        error = nil
    }

    var canShowAssemblyDrawing: Bool { !part.bodies.isEmpty && !fileFinalizing && !isWorking && !editing }

    func saveAssemblyDrawing(_ settings: AssemblyDrawingSettings?) -> Bool {
        guard !editing, !saving else {
            error = "Finish the current operation before saving the assembly drawing."
            return false
        }
        do {
            let changed = try history.saveAssemblyDrawing(settings)
            error = nil
            if changed { refresh() }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func saveShopDrawing(_ settings: ShopDrawingSettings) -> Bool {
        guard !editing, !saving else {
            error = "Finish the current operation before saving the shop drawing."
            return false
        }
        do {
            let changed = try history.saveShopDrawing(settings)
            error = nil
            if changed { refresh() }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func toggleSketchVisibility(_ id: CADID) {
        let visible = part.sketchVisible(id)
        mutate { $0.manifest.sketchVisibility[id.description] = !visible }
    }

    func toggleBodyVisibility(_ id: CADID) {
        setBodyVisibility(!visibleBodyIDs.contains(id), for: [id])
    }

    func canSetBodyVisibility(_ shown: Bool, for ids: Set<CADID>) -> Bool {
        guard !editing else { return false }
        let visible = visibleBodyIDs
        return ids.contains { part.active[$0] != nil && visible.contains($0) != shown }
    }

    func setBodyVisibility(_ shown: Bool, for ids: Set<CADID>) {
        guard canSetBodyVisibility(shown, for: ids) else { return }
        do {
            if try history.setBodyVisibility(shown, for: ids) {
                error = nil
                refresh(retainingVisiblePicks: true)
            }
        } catch { report(error) }
    }

    var customFinishSamples: [BodyRecord] {
        var seen = Set<BodyFinish>()
        return part.package.manifest.bodies.filter { record in
            guard case .custom(let finish) = record.appearance, part.active[record.id] != nil else { return false }
            return seen.insert(finish).inserted
        }
    }

    func bodyAppearance(for id: CADID) -> BodyAppearancePreset {
        part.package.manifest.bodies.first(where: { $0.id == id })?.appearance ?? .default
    }

    func setBodyAppearance(_ appearance: BodyAppearancePreset, for id: CADID) {
        setBodyAppearance(appearance, for: [id])
    }

    func setBodyAppearance(_ appearance: BodyAppearancePreset, for ids: Set<CADID>) {
        guard canStartFeature else { return }
        do {
            if try history.setBodyAppearance(appearance, for: ids) {
                error = nil
                refresh()
            }
        } catch { report(error) }
    }

    func canSetAllBodiesVisible(_ shown: Bool) -> Bool {
        guard !editing else { return false }
        let visible = visibleBodyIDs
        return part.active.keys.contains { visible.contains($0) != shown }
    }

    func setAllBodiesVisible(_ shown: Bool) {
        setBodyVisibility(shown, for: Set(part.active.keys))
    }

    private func validatedName(_ name: String, errorMessage: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count) else { error = errorMessage; return nil }
        error = nil
        return trimmed
    }

    func renameSelected(_ name: String) -> String? {
        guard let feature = selectedRecord, !editing,
              let trimmed = validatedName(name, errorMessage: "Enter a name of 1 to 128 characters.") else { return nil }
        if trimmed != feature.name {
            mutate { if let i = $0.manifest.features.firstIndex(where: { $0.id == feature.id }) { $0.manifest.features[i].name = trimmed } }
        }
        return trimmed
    }

    func toggleSuppressed() {
        guard let feature = selectedRecord else { return }
        mutate(affecting: feature.enabled ? feature.id : nil) {
            if let index = $0.manifest.features.firstIndex(where: { $0.id == feature.id }) { $0.manifest.features[index].enabled.toggle() }
        }
    }

    func deleteSelected() {
        guard let feature = selectedRecord else { return }
        mutate(affecting: feature.id) { Self.remove(feature, from: &$0) }
    }

    static func remove(_ feature: Feature, from package: inout PartPackage) {
        let created = Set(feature.outputs.filter { $0.disposition == .create }.map(\.bodyId))
        package.manifest.features.removeAll { $0.id == feature.id }
        package.manifest.bodies.removeAll { created.contains($0.id) }
        package.manifest.sketchVisibility[feature.id.description] = nil
        if case .importSTEP(_, let parts) = feature.parameters {
            var unused = Set(parts.map(\.payloadPath))
            for remaining in package.manifest.features {
                if case .importSTEP(_, let solids) = remaining.parameters { unused.subtract(solids.map(\.payloadPath)) }
            }
            package.manifest.payloads.removeAll { unused.contains($0.path) }
            for path in unused { package.geometry[path] = nil }
        }
    }

    func selectBody(_ id: CADID) {
        guard authoringPart.active[id] != nil else { return }
        if measurementMode == .clearance { setClearanceBodies(ClearanceBodyPair(first: id)); return }
        if measurementMode != nil, focusedBody?.id != id { viewportGeneration = UUID() }
        if !editing, measurementMode == nil { updateComponentContext(componentOwner(ofBody: id)) }
        if !browsesMeasurementSubshapes { picks = [] }
        selectedFeature = nil; selectedBody = id
    }

    func selectFeature(_ id: CADID) {
        guard authoringPart.package.manifest.features.contains(where: { $0.id == id }) else { return }
        if !editing, measurementMode == nil { updateComponentContext(componentOwner(ofFeature: id)) }
        picks = []; selectedBody = nil; selectedFeature = id
    }

    func canPickBody(for role: ModelCommand.BodyRole) -> Bool {
        guard let command, command.accepts(role), confirmation == nil, !isWorking || isPreviewing else { return false }
        let visible = authoringVisibleBodyIDs
        return commandBodies(for: command, role: role).contains { body in
            if role == .target { return visible.contains(body.id) }
            return body.id != command.target?.bodyId &&
                (visible.contains(body.id) || (command.kind == .boolean && command.booleanTools.contains(body.version)))
        }
    }

    func commandBodies(for command: ModelCommand, role: ModelCommand.BodyRole = .target) -> [EvaluatedBody] {
        if command.kind == .matchingNut { return matchingNutSources(before: command.id) }
        if command.kind == .bodyInstance || command.kind == .fittedPart || (role == .tool && command.kind == .boolean) {
            return authoringPart.bodies(before: command.id)
        }
        let bodies = componentBodies(before: command.id)
        switch command.kind {
        case .thread: return bodies.filter { !threadWallChoices(on: $0.version).isEmpty }
        default: return bodies
        }
    }

    func booleanToolChoices(for command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        let assigned = Set(command.booleanTools.enumerated().compactMap { $0.offset == index ? nil : $0.element.bodyId })
        return commandBodies(for: command, role: .tool).filter { $0.id != command.target?.bodyId && !assigned.contains($0.id) }
    }

    func setBooleanTool(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.kind == .boolean, confirmation == nil, !isWorking || isPreviewing else { return }
        if let index { guard command.booleanTools.indices.contains(index) else { return } }
        else { guard version != nil, command.booleanTools.count < Feature.booleanToolLimit else { return } }
        if let version, !booleanToolChoices(for: command, replacing: index).contains(where: { $0.version == version }) {
            reportInputIssue("Choose an available body other than the target or an included tool.", field: .tool); return
        }
        changeCommand { value in
            if let index {
                if let version { value.booleanTools[index] = version } else { value.booleanTools.remove(at: index) }
            } else if let version { value.booleanTools.append(version) }
        }
    }

    func toggleBooleanToolPicking() {
        if case .booleanTools(_, let previous) = modelPlacement { finishSelectionPlacement(reusing: previous); return }
        guard let command, canPickBody(for: .tool), !fileFinalizing else { return }
        beginModelPlacement(.booleanTools(command.booleanTools, previewCommand: canApplyPreview ? command : nil),
                            includingAutomatic: true)
    }

    var isCapturingIntersectingProfileTargets: Bool { intersectingProfileTargetCapture != nil }

    var canCaptureIntersectingProfileTargets: Bool {
        (command?.canCaptureProfileCutTargets == true || command?.canCaptureProfileJoinTargets == true
            || command?.canCaptureSketchHoleTargets == true)
            && !isCapturingIntersectingProfileTargets && !hasActiveModelPlacement
            && !commandSearch && !isWorking && !saving && !fileFinalizing && confirmation == nil
    }

    @discardableResult
    func captureIntersectingProfileTargets() -> Task<Void, Never>? {
        guard canCaptureIntersectingProfileTargets, let draft = command else { return nil }
        var recipe: Feature
        do {
            if draft.isSketchPlaneHole { recipe = try draft.sketchHoleCaptureFeature(unit: unit) }
            else if draft.isProfileJoin { recipe = try draft.profileJoinCaptureFeature(unit: unit) }
            else { recipe = try draft.profileCutCaptureFeature(unit: unit) }
        } catch {
            intersectingProfileTargetCaptureFeedback = error.localizedDescription
            return nil
        }
        recipe.componentID = effectiveComponentID

        let base = authoringPart
        let evaluator = PartEvaluator(geometry: geometry)
        let documentID = part.package.manifest.documentId
        let documentRevision = part.package.manifest.revision
        let evaluationID = part.evaluationID
        let id = UUID()
        intersectingProfileTargetCaptureFeedback = nil
        let work = Task { [weak self] in
            let result: Result<[BodyVersion], Error>
            do {
                let targets = try await evaluator.captureIntersectedProfileTargets(recipe, in: base)
                try Task.checkCancellation()
                result = .success(targets)
            } catch { result = .failure(error) }
            guard let self, self.intersectingProfileTargetCapture?.id == id else { return }
            self.intersectingProfileTargetCapture?.deadline.cancel()
            self.intersectingProfileTargetCapture = nil
            guard self.command == draft, self.part.package.manifest.documentId == documentID,
                  self.part.package.manifest.revision == documentRevision, self.part.evaluationID == evaluationID,
                  self.authoringPart.evaluationID == base.evaluationID,
                  !self.hasActiveModelPlacement, !self.isWorking, !self.fileFinalizing, self.confirmation == nil else { return }
            switch result {
            case .success(let targets) where targets.isEmpty:
                self.intersectingProfileTargetCaptureFeedback = if draft.isProfileJoin {
                    String(localized: "The sweep has no measurable overlap. You can select bodies that meet at a face by name or in the viewport.")
                } else if draft.isSketchPlaneHole {
                    String(localized: "The holes remove no measurable material from the available stock. Check the drill direction and depth.")
                } else {
                    String(localized: "The cut removes no measurable material from the available bodies.")
                }
            case .success(let targets):
                self.stageCapturedProfileTargets(targets, for: draft)
            case .failure(let error):
                self.intersectingProfileTargetCaptureFeedback = error.localizedDescription
            }
        }
        let deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.intersectingProfileTargetCapture?.id == id else { return }
            self.retireIntersectingProfileTargetCapture()
            self.intersectingProfileTargetCaptureFeedback = String(localized: "The target check timed out. Choose targets by name or in the viewport.")
        }
        intersectingProfileTargetCapture = .init(id: id, work: work, deadline: deadline)
        return work
    }

    private func stageCapturedProfileTargets(_ targets: [BodyVersion], for draft: ModelCommand) {
        var ordered = targets
        if draft.isProfileJoin,
           let primary = draft.isScopedProfileJoin ? draft.profileJoinTargets.first : draft.target,
           let position = ordered.firstIndex(where: { $0.bodyId == primary.bodyId }), position != 0 {
            let retained = ordered.remove(at: position)
            ordered.insert(retained, at: 0)
        }
        changeCommand { value in
            if draft.isSketchPlaneHole {
                StockScope.sketchHole.setTargets(ordered, in: &value)
            } else if draft.isProfileJoin {
                value.target = ordered.first
                value.usesMultipleJoinTargets = ordered.count > 1
                value.profileJoinTargets = ordered.count > 1 ? ordered : []
            } else {
                value.target = ordered.first
                value.usesMultipleCutTargets = ordered.count > 1
                value.profileCutTargets = ordered.count > 1 ? ordered : []
            }
        }
        let count = ordered.count == 1 ? String(localized: "Captured 1 target.") : String(localized: "Captured \(ordered.count) targets.")
        let found: String
        if draft.isProfileJoin, let primary = ordered.first {
            let name = bodyDisplayNames.label(for: primary.bodyId)
            found = String(localized: "\(count) Primary body is \(name).")
        } else { found = count }
        intersectingProfileTargetCaptureFeedback = canApplyPreview || isWorking
            ? found : String(localized: "\(found) Choose Preview to verify the result.")
    }

    func cancelIntersectingProfileTargetCapture() {
        guard isCapturingIntersectingProfileTargets else { return }
        retireIntersectingProfileTargetCapture()
        intersectingProfileTargetCaptureFeedback = String(localized: "Target check canceled.")
    }

    private func retireIntersectingProfileTargetCapture() {
        guard let capture = intersectingProfileTargetCapture else { return }
        intersectingProfileTargetCapture = nil
        capture.work.cancel()
        capture.deadline.cancel()
    }

    func setProfileCutScope(_ multiple: Bool) {
        guard let command, command.isProfileCut, command.isScopedProfileCut != multiple,
              !multiple || command.supportsMultipleProfileCutTargets else { return }
        let available = Set(commandBodies(for: command).map(\.version))
        let initialTargets = ([command.target].compactMap { $0 } + focusedBodies.map(\.version)).filter(available.contains)
        changeCommand { draft in
            draft.usesMultipleCutTargets = multiple
            if multiple {
                var seen = Set<CADID>()
                draft.profileCutTargets = Array(initialTargets.filter { seen.insert($0.bodyId).inserted }
                    .prefix(Feature.profileCutTargetCount.upperBound))
                draft.target = draft.profileCutTargets.first
            } else {
                draft.target = draft.profileCutTargets.first
                draft.profileCutTargets = []
            }
        }
    }

    func profileCutTargetChoices(in command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        scopedStockChoices(in: command, for: .cut, replacing: index)
    }

    func profileJoinTargetChoices(in command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        scopedStockChoices(in: command, for: .join, replacing: index)
    }

    func holeStockChoices(in command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        scopedStockChoices(in: command, for: .hole, replacing: index)
    }

    private func scopedStockChoices(in command: ModelCommand, for scope: StockScope, replacing index: Int?) -> [EvaluatedBody] {
        var assigned = Set(scope.targets(in: command).enumerated().compactMap {
            $0.offset == index ? nil : $0.element.bodyId
        })
        if scope == .hole, let owner = command.target?.bodyId { assigned.insert(owner) }
        return commandBodies(for: command).filter { !assigned.contains($0.id) }
    }

    func setHoleScope(_ multiple: Bool) {
        guard let command, command.supportsMultipleHoleTargets, command.usesMultipleHoleTargets != multiple else { return }
        changeCommand { $0.usesMultipleHoleTargets = multiple }
    }

    func setHoleStock(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.isScopedHole, confirmation == nil, !fileFinalizing, !isWorking || isPreviewing else { return }
        var stock = command.additionalHoleTargets
        if let index {
            guard stock.indices.contains(index) else { return }
        } else {
            guard version != nil, stock.count < HoleParameters.targetCount.upperBound - 1 else { return }
        }
        if let version, !holeStockChoices(in: command, replacing: index).contains(where: { $0.version == version }) {
            reportInputIssue("Choose an available body other than the entry body or stock already selected.", field: .target)
            return
        }
        if let index {
            if let version { stock[index] = version } else { stock.remove(at: index) }
        } else if let version {
            stock.append(version)
        }
        changeCommand { $0.additionalHoleTargets = stock }
    }

    func toggleHoleStockPicking() {
        toggleStockPicking(for: .hole)
    }

    func sketchHoleStockChoices(in command: ModelCommand, replacing index: Int? = nil) -> [EvaluatedBody] {
        scopedStockChoices(in: command, for: .sketchHole, replacing: index)
    }

    func setSketchHoleStock(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.isSketchPlaneHole, confirmation == nil, !fileFinalizing,
              !isWorking || isPreviewing else { return }
        var stock = command.sketchHoleTargets
        if let index {
            guard stock.indices.contains(index) else { return }
        } else {
            guard version != nil, stock.count < HoleParameters.sketchTargetCount.upperBound else { return }
        }
        if let version, !sketchHoleStockChoices(in: command, replacing: index).contains(where: { $0.version == version }) {
            reportInputIssue("Choose a distinct body from the current stock.", field: .target)
            return
        }
        if let index {
            if let version { stock[index] = version } else { stock.remove(at: index) }
        } else if let version {
            stock.append(version)
        }
        changeCommand { StockScope.sketchHole.setTargets(stock, in: &$0) }
    }

    func toggleSketchHoleStockPicking() {
        toggleStockPicking(for: .sketchHole)
    }

    func setProfileCutTarget(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.isScopedProfileCut, confirmation == nil, !fileFinalizing,
              !isWorking || isPreviewing else { return }
        if let index {
            guard command.profileCutTargets.indices.contains(index) else { return }
        } else {
            guard version != nil, command.profileCutTargets.count < Feature.profileCutTargetCount.upperBound else { return }
        }
        if let version, !profileCutTargetChoices(in: command, replacing: index).contains(where: { $0.version == version }) {
            reportInputIssue("Choose an available body that is outside the cut scope.", field: .target)
            return
        }
        changeCommand { draft in
            if let index {
                if let version { draft.profileCutTargets[index] = version }
                else { draft.profileCutTargets.remove(at: index) }
            } else if let version {
                draft.profileCutTargets.append(version)
            }
            draft.target = draft.profileCutTargets.first
        }
    }

    func toggleProfileCutTargetPicking() {
        toggleStockPicking(for: .cut)
    }

    func toggleProfileJoinTargetPicking() {
        toggleStockPicking(for: .join)
    }

    private func toggleStockPicking(for scope: StockScope) {
        if case .stockTargets(let current, _, let previous) = modelPlacement, current == scope {
            finishSelectionPlacement(reusing: previous)
            return
        }
        guard let command, scope.isActive(in: command), confirmation == nil, !fileFinalizing,
              !isWorking || isPreviewing else { return }
        let visible = authoringVisibleBodyIDs
        let targets = scope.targets(in: command)
        let selected = Set(targets)
        guard commandBodies(for: command).contains(where: {
            (scope != .hole || $0.id != command.target?.bodyId) && (visible.contains($0.id) || selected.contains($0.version))
        }) else { return }
        beginModelPlacement(.stockTargets(scope, targets, previewCommand: canApplyPreview ? command : nil),
                            includingAutomatic: true)
    }

    func setProfileJoinScope(_ multiple: Bool) {
        guard let command, command.isProfileJoin, command.isScopedProfileJoin != multiple,
              !multiple || command.supportsMultipleProfileJoinTargets else { return }
        let available = Set(commandBodies(for: command).map(\.version))
        let initial = ([command.target].compactMap { $0 } + command.profileJoinTargets + focusedBodies.map(\.version))
            .filter(available.contains)
        changeCommand { draft in
            draft.usesMultipleJoinTargets = multiple
            if multiple {
                var seen = Set<CADID>()
                let targets = Array(initial.filter { seen.insert($0.bodyId).inserted }
                    .prefix(Feature.profileCutTargetCount.upperBound))
                StockScope.join.setTargets(targets, in: &draft)
            } else {
                draft.target = draft.profileJoinTargets.first
            }
        }
    }

    func setProfileJoinTarget(_ version: BodyVersion?, at index: Int? = nil) {
        guard let command, command.isScopedProfileJoin, confirmation == nil, !fileFinalizing,
              !isWorking || isPreviewing else { return }
        var targets = command.profileJoinTargets
        if let index {
            guard targets.indices.contains(index) else { return }
            if index == 0, targets.count > 1, version == nil {
                reportInputIssue("Choose the new primary body before removing this body.", field: .target)
                return
            }
        } else {
            guard version != nil, targets.count < Feature.profileCutTargetCount.upperBound else { return }
        }
        if let version, !profileJoinTargetChoices(in: command, replacing: index).contains(where: { $0.version == version }) {
            reportInputIssue("Choose an available body that is outside the join scope.", field: .target)
            return
        }
        if let index {
            if let version { targets[index] = version }
            else { targets.remove(at: index) }
        } else if let version { targets.append(version) }
        changeCommand { StockScope.join.setTargets(targets, in: &$0) }
    }

    func makeProfileJoinPrimary(_ version: BodyVersion) {
        guard let command, command.isScopedProfileJoin, !fileFinalizing,
              let index = command.profileJoinTargets.firstIndex(of: version), index > 0,
              commandBodies(for: command).contains(where: { $0.version == version }) else { return }
        var targets = command.profileJoinTargets
        targets.remove(at: index)
        targets.insert(version, at: 0)
        changeCommand { StockScope.join.setTargets(targets, in: &$0) }
    }

    func toggleBodyPicking(for role: ModelCommand.BodyRole) {
        if case .body(let activeRole, let previous) = modelPlacement, activeRole == role {
            finishSelectionPlacement(reusing: previous)
        } else if let command, canPickBody(for: role) {
            clearEdgeInspection()
            beginModelPlacement(.body(role, previewCommand: canApplyPreview ? command : nil), includingAutomatic: true)
        }
    }

    func setCommandBody(_ version: BodyVersion?, for role: ModelCommand.BodyRole) {
        guard let command, command.accepts(role), confirmation == nil, !isWorking || isPreviewing else { return }
        if role == .target, let version, !belongsToActiveComponent(body: version.bodyId),
           command.kind != .matchingNut, command.kind != .bodyInstance, command.kind != .fittedPart {
            reportInputIssue("Choose a body in the active component.", field: .target); return
        }
        if command.kind == .matchingNut, let version, !commandBodies(for: command).contains(where: { $0.version == version }) {
            reportInputIssue("Choose an available Lead Screw as the source.", field: .target); return
        }
        if command.kind == .shell, let version, !commandBodies(for: command).contains(where: { $0.version == version }) {
            reportInputIssue("Select a body available before this shell.", field: .target); return
        }
        if role == .tool, let version {
            if version.bodyId == command.target?.bodyId { reportInputIssue("Choose a different body as the tool.", field: .tool); return }
            if command.booleanTools.dropFirst().contains(where: { $0.bodyId == version.bodyId }) {
                reportInputIssue("This body is already included as a tool.", field: .tool); return
            }
        }
        // An edit retains the authored edge slots. A slot's body version
        // stays fixed until the user explicitly replaces that edge.
        let editingFinish = command.kind.usesEdges && part.package.manifest.features.contains { $0.id == command.id }
        let nutDefaultSource = if command.kind == .matchingNut,
                                  !part.package.manifest.features.contains(where: { $0.id == command.id }), let version {
            leadScrewParameters(for: version)
        } else { nil as LeadScrewParameters? }
        changeCommand { value in
            switch role {
            case .target:
                guard value.target != version else { return }
                value.target = version
                if let nutDefaultSource { value.suggestMatchingNutDimensions(for: nutDefaultSource, unit: unit) }
                if value.kind == .shell {
                    if !value.thickenFace && requiresSealedShell(version) {
                        value.offsetShell = true
                        value.sealedShell = true
                        value.setIndependentShellFloor(false, unit: unit)
                    }
                    value.shellOpening = value.sealedShell ? nil : defaultShellOpening(for: version)
                    value.extraShellOpenings = []
                }
                if value.kind == .draft { value.draftNeutral = nil; value.draftWalls = []; value.draftWallChoices = [] }
                if value.kind == .thread {
                    let walls = version.map(threadWallChoices(on:)) ?? []
                    value.threadWall = walls.count == 1 ? walls.first?.key : nil
                    value.threadRim = nil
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
        if version != nil, case .body(_, let previous) = modelPlacement {
            if error == inputIssue?.message { error = nil }
            inputIssue = nil
            finishSelectionPlacement(reusing: previous)
        }
    }

    func edgeTarget(for command: ModelCommand) -> EvaluatedBody? {
        guard command.kind.usesEdges, let version = command.target else { return nil }
        return authoringPart.bodies(before: command.id).first { $0.version == version }
    }

    var canPickFinishFaceEdges: Bool {
        guard !fileFinalizing, confirmation == nil, !isWorking || isPreviewing,
              let command, !command.variableFillet, let body = edgeTarget(for: command) else { return false }
        return body.scene.mesh.hasPersistentPlanarFace && command.missingEdgeIndices(in: body).isEmpty
    }

    func beginFinishFaceEdgePicking(_ scope: GeometryService.FaceBoundaryScope) {
        guard canPickFinishFaceEdges else { return }
        beginModelPlacement(.finishFaceEdges(scope), includingAutomatic: true)
    }

    func stopFinishFaceEdgePicking() {
        guard finishFaceEdgeScope != nil else { return }
        if isWorking { cancelLoad(keepingPreview: true) }
        if stopModelPlacement(), !canApplyPreview { previewCommand() }
    }

    @discardableResult
    func addFinishFaceEdges(_ key: String) -> Task<Void, Never>? {
        guard !isWorking, let scope = finishFaceEdgeScope, let command, let body = edgeTarget(for: command),
              let reference = modelPlaneFaceKey(key, on: body) else { return nil }
        let mesh = body.scene.mesh
        var boundary: [String]?
        let lookup = run { document in
            let ordinals = try await document.geometry.faceBoundaryEdges(ofFace: reference, on: body.scene.solid, scope: scope)
            try Task.checkCancellation()
            let keys = ordinals.compactMap { mesh.edgeReferences[$0] }
            guard !keys.isEmpty, keys.count == ordinals.count, Set(keys).count == keys.count else {
                throw ModelInputError("Every boundary edge needs a unique persistent reference. Choose another face or select individual edges.", fields: .edges)
            }
            boundary = keys
        }
        let request = revision
        return Task { [weak self] in
            await lookup.value
            guard let self, self.revision == request, self.finishFaceEdgeScope == scope,
                  let current = self.command, current.id == command.id, current.target == body.version, let boundary else { return }
            let selected = Set(current.resolvedEdgeKeys(in: body).map(mesh.preferredEdgeReference))
            let additions = boundary.filter { !selected.contains($0) }.map { ModelCommand.EdgeSlot(body: body.version, key: $0) }
            self.commitPlacementChange { $0.edgeSlots.append(contentsOf: additions) }
        }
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
              let ordinal = body.scene.mesh.edgeOrdinal(for: key) else { return }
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
            } catch { reading = .failed(error.localizedDescription) }
            guard let self, !Task.isCancelled, self.edgeInspection?.pick == pick else { return }
            self.edgeInspection?.reading = reading; self.edgeInspectionTask = nil
        }
    }

    func clearEdgeInspection() {
        edgeInspectionTask?.cancel(); edgeInspectionTask = nil
        if edgeInspection != nil { edgeInspection = nil }
    }

    var canFitInspectedEdge: Bool {
        guard let edgeInspection else { return false }
        if let section = solidViewport?.fittingSection { return hasSelectionBounds(in: section, picks: [edgeInspection.pick]) }
        return selectionBounds(in: nil, picks: [edgeInspection.pick]).minimum != nil
    }

    func fitInspectedEdge() { if let edgeInspection { fitSelection([edgeInspection.pick]) } }

    func replaceCommandEdge(at index: Int) {
        guard let command, let body = edgeTarget(for: command),
              command.missingEdgeIndices(in: body).contains(index), confirmation == nil else { return }
        showCommandInputs(); clearEdgeInspection(); traceEdgeRepair(command, index: index)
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
        if let repair = currentMCPReferenceRepair, case .edge = repair.editor {
            guard let choice = repair.choices.firstIndex(where: { $0.input == .edge(body.version, key) }) else {
                report(SketchError.invalid("Choose an available replacement for this repair slot.")); return
            }
            do { try selectMCPReferenceRepair(id: repair.id, choice: choice) }
            catch { report(error) }
            return
        }
        let selected = command.edgeSlots.firstIndex { $0.body == body.version && mesh.preferredEdgeReference($0.key) == key }
        let replacement = ModelCommand.EdgeSlot(body: body.version, key: key)
        if let index = command.replacingEdgeIndex, command.missingEdgeIndices(in: body).contains(index) {
            guard selected == nil else { error = "This edge is already selected. Choose a different replacement."; return }
            if edgeRepairTrace?.commandID != command.id || edgeRepairTrace?.index != index { traceEdgeRepair(command, index: index) }
            edgeRepairTrace?.replacement = replacement
            changeCommand { value in
                value.edgeSlots[index] = replacement
                value.replacingEdgeIndex = value.missingEdgeIndices(in: body).first
            }
            if let updated = self.command, let next = updated.replacingEdgeIndex { traceEdgeRepair(updated, index: next) }
        } else {
            changeCommand { value in
                if !toggling || (command.variableFillet && selected == nil) {
                    value.edgeSlots = [selected.map { command.edgeSlots[$0] } ?? replacement]
                } else if let selected { value.edgeSlots.remove(at: selected) }
                else { value.edgeSlots.append(replacement) }
            }
        }
    }

    func selectSketchPath(_ reference: ViewportSketchPath.Reference, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, canPickInViewport, measurementMode == nil, faceRepair == nil,
              bodyPickRole == nil else { return }
        let id = reference.profile
        if let command {
            if let index = sweepPathReplacementIndex {
                guard id == command.sweep.pathSketch, !reference.isAxis else { return }
                replaceSweepPathSegment(at: index, with: reference.entity); return
            }
            if isPickingProfileContour {
                guard id == command.profile, !reference.isAxis,
                      let contour = profileContourOptions.first(where: { $0.entities.contains(reference.entity) }) else { return }
                toggleProfileContour(contour.id); return
            }
            guard command.kind.usesProfile else { return }
            if reference.isAxis {
                guard command.kind == .revolve, command.profile == id,
                      axes(in: id).contains(where: { $0.id == reference.entity }) else { return }
                changeCommand { $0.axis = reference.entity; $0.revolveAxisSource = .constructionLine }
            } else if profileAvailableInViewport(id, for: command) {
                if command.kind == .sweep, command.sweep.picking == .path { setSweepPath(id, startingAt: reference.entity) }
                else if command.kind == .pathPattern { setPathPatternCurve(reference.entity, in: id) }
                else if command.kind == .pointPattern {
                    setCommandProfile(id)
                    setPointPatternSeed(reference.entity)
                }
                else { setCommandProfile(id) }
            }
        } else {
            let planar = authoringPart.sketches[id] != nil && authoringPart.sketchVisible(id)
            guard !reference.isAxis, planar || viewportSpatialRoutes.contains(where: { $0.reference == reference }) else { return }
            if additive && selectedFeature == id { selectedFeature = nil } else { selectFeature(id) }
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
        guard command.kind == .pointPattern ? hasPointPatternLayout(id) : hasComponentProfile(id),
              authoringPart.sketchVisible(id) || command.profile == id else { return false }
        if command.kind == .pathPattern, pathPatternCurves(in: id).isEmpty { return false }
        return authoringPart.package.manifest.features.prefix { $0.id != command.id }.contains { $0.id == id }
    }

    func select(_ pick: Pick?, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration, pick != nil || !additive else { return }
        if assemblyMotionFaceRequest != nil, canPickInViewport { selectAssemblyMotionFace(pick); return }
        if let repair = faceRepair {
            if let pick, pick.kind == .face, pick.version == repair.body?.version { selectReplacementFace(pick.key) }
            else if pick == nil { selectReplacementFace(nil) }
            return
        }
        guard canPickInViewport else { return }
        if sweepPathReplacementIndex != nil { return }
        if let pick, !isWithinBodyIsolation(pick.version.bodyId) { return }
        if isPickingRevolveAxisEdge {
            if let pick, pick.kind == .edge { setRevolveAxisEdge(pick.version, key: pick.key) }; return
        }
        if let reference = threadReferencePick {
            if let pick, pick.version == command?.target, pick.kind == (reference == .wall ? .face : .edge) {
                setThreadReference(reference, key: pick.key)
            }
            return
        }
        if isPickingBooleanTools {
            guard let pick, pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) else { return }
            if let index = command?.booleanTools.firstIndex(of: pick.version) { setBooleanTool(nil, at: index) }
            else { setBooleanTool(pick.version) }
            return
        }
        if let scope = stockScopeBeingPicked {
            guard let command, let pick, pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) else { return }
            let index = scope.targets(in: command).firstIndex(of: pick.version)
            let version = index == nil ? pick.version : nil
            switch scope {
            case .cut: setProfileCutTarget(version, at: index)
            case .join: if index != 0 { setProfileJoinTarget(version, at: index) }
            case .hole: if pick.version.bodyId != command.target?.bodyId { setHoleStock(version, at: index) }
            case .sketchHole: setSketchHoleStock(version, at: index)
            }
            return
        }
        if let role = bodyPickRole {
            guard let pick else { setCommandBody(nil, for: role); return }
            if pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) { setCommandBody(pick.version, for: role) }
            return
        }
        if isPickingDraftWalls {
            if let pick, pick.kind == .face, pick.version == command?.target,
               command?.draftWallChoices.contains(pick.key) == true { toggleDraftWall(pick.key) }
            return
        }
        if finishFaceEdgeScope != nil {
            if let pick, pick.kind == .face, pick.version == command?.target { addFinishFaceEdges(pick.key) }
            return
        }
        if isPickingModelPlaneFace { selectModelPlaneFacePick(pick, additive: additive); return }
        if measurementMode == .clearance {
            if let pick, pick.kind == .body, visibleGeometry.contains(where: { $0.version == pick.version }) {
                selectClearanceBody(pick.version.bodyId, additive: additive)
            } else if pick == nil { clearMeasurementSelection() }
            return
        }
        if let pick, pick.kind == .body, measurementMode == .volume || measurementMode == .massProperties,
           visibleGeometry.contains(where: { $0.version == pick.version }) {
            if additive && focusedBody?.id == pick.version.bodyId { clearMeasurementSelection() } else { selectBody(pick.version.bodyId) }
            return
        }
        if let pick, !acceptsMeasurementPick(pick) { return }
        guard pick?.kind != .body else { return }
        if let command, command.hole != nil {
            if !command.usesHoleSketchCenters, let pick { placeHolePoint(from: pick, in: command, generation: generation) }
            return
        }
        if let pick {
            if command == nil {
                selectedFeature = nil
                if !editing, measurementMode == nil { updateComponentContext(componentOwner(ofBody: pick.version.bodyId)) }
            }
            let isInspectionPick = command == nil && pick.meshOrdinal != nil && authoringPart.active[pick.version.bodyId] == pick.version
            guard !pick.key.isEmpty || isInspectionPick else {
                selectedBody = pick.version.bodyId
                let message = "This subshape has no unique persistent reference. Select a different one."
                if measurementMode != nil {
                    if !additive { picks = [] }
                    measurementTask?.cancel(); measurement = .failed(message)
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
            if let index = picks.firstIndex(of: pick) { picks.remove(at: index) }
            else if measuresMixedDistance, let index = picks.firstIndex(where: { $0.kind == pick.kind }) { picks[index] = pick }
            else { picks.append(pick) }
        } else {
            picks = pick.map { [$0] } ?? []
            if pick == nil { selectedFeature = nil }
        }
        selectedBody = picks.last?.version.bodyId
        resolveFaceEdit()
    }

    private func selectModelPlaneFacePick(_ pick: Pick?, additive: Bool) {
        if let role = alignmentReferencePick {
            guard let command, let pick, pick.kind == (command.transformMode == .circularEdges ? .edge : .face),
                  alignmentBodies(for: role, command: command).contains(where: { $0.version == pick.version }) else {
                error = alignmentReferencePickPrompt; return
            }
            setAlignmentReference(pick.key, on: pick.version, role: role); return
        }
        if command?.kind == .shell {
            guard let pick, pick.kind == .face, pick.version == command?.target,
                  let key = shellOpeningKey(pick.key, on: pick.version) else {
                error = command?.thickenFace == true ? "Pick a surface to thicken on the target body."
                    : "Pick an eligible opening face on the target body."
                return
            }
            if additive, command?.shellMode == .general { toggleExtraShellOpening(key) }
            else { setShellOpening(key) }
            return
        }
        if command?.kind == .chamfer {
            guard let pick, pick.kind == .face, pick.version == command?.target,
                  chamferReferenceFaces.contains(where: { $0.key == pick.key }) else {
                error = "Pick a planar face shared by all selected edges."; return
            }
            setChamferReferenceFace(pick.key); return
        }
        guard let pick, pick.kind == .face, belongsToActiveComponent(body: pick.version.bodyId),
              let body = visibleGeometry.first(where: { $0.version == pick.version }),
              let key = modelPlaneFaceKey(pick.key, on: body) else {
            error = "Pick a visible planar face with a persistent reference."; return
        }
        if command?.isToFace == true { setSweepEndFace(pick.version, key: key) }
        else if command?.kind == .bodyPattern { setBodyPatternFace(pick.version, key: key) }
        else if command?.kind == .draft { if pick.version == command?.target { setDraftNeutral(key) } }
        else { setModelPlaneFace(pick.version, key: key) }
    }

    private func cancelHolePointPlacement() { holePointPlacement?.cancel(); holePointPlacement = nil }

    private func placeHolePoint(from pick: Pick, in command: ModelCommand, generation: UUID) {
        guard pick.kind == .face, let location = pick.location else { return }
        cancelHolePointPlacement()
        guard let support = viewportHolePlacementFace, support.version == pick.version, support.key == pick.key,
              let solid = part.versions[pick.version]?.scene.solid else {
            reportInputIssue("Click the highlighted support face to place this point.", field: .support); return
        }
        let patternPick = holePatternPick, commandID = command.id
        holePointPlacement = Task { [weak self, geometry] in
            let result: Result<SIMD3<Double>, Error>
            do { result = .success(try await geometry.closestPoint(to: location, onPlanarFace: pick.key, of: solid)) }
            catch { result = .failure(error) }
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
                    try positioned.placeHole(at: point, unit: self.unit); resumePreview = false
                }
                self.inputIssue = nil; self.error = nil
                self.changeCommand { $0 = positioned }
                if resumePreview, !self.canApplyPreview { self.previewCommand() }
            } catch {
                self.inputIssue = error as? ModelInputError ?? ModelInputError(error.localizedDescription)
                self.error = error.localizedDescription
            }
        }
    }

    func measure() {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic; viewportGeneration = UUID() }
        queueMeasurement()
    }

    private func beginMeasurementMode(_ mode: MeasurementMode) {
        guard !editing else { return }
        if measurementMode == nil { measurementMode = .automatic }
        setMeasurementMode(mode)
    }

    func measureMassProperties() { beginMeasurementMode(.massProperties) }
    func measureFaceDistance() { beginDistanceMeasurement(.faces) }
    func measureEdgeDistance() { beginDistanceMeasurement(.edges) }
    func measureEdgeFaceDistance() { beginDistanceMeasurement(.edgeFace) }
    func measureVertexEdgeDistance() { beginDistanceMeasurement(.vertexEdge) }
    func measureVertexFaceDistance() { beginDistanceMeasurement(.vertexFace) }
    func measureCenterDistance() { beginDistanceMeasurement(.circleCenters) }
    func measureSketchPointDistance() { beginDistanceMeasurement(.sketchPoints) }
    func measureWallThickness() { beginMeasurementMode(.wallThickness) }
    func measurePitchCircle() { beginMeasurementMode(.pitchCircle) }

    private func beginDistanceMeasurement(_ source: DistanceMeasurementSource) {
        guard !editing else { return }
        if measurementMode == .distance { setDistanceSource(source) }
        else { distanceSource = source; beginMeasurementMode(.distance) }
    }

    var measurementPickKind: Pick.Kind? {
        switch measurementMode {
        case .diameter: diameterSource.pickKind
        case .distance:
            picks.first?.kind == distanceSource.pickKind ? distanceSource.partner ?? distanceSource.pickKind : distanceSource.pickKind
        case .angle: angleSource.pickKind
        default: measurementMode?.pickKind
        }
    }

    var additionalMeasurementViewportPickKind: Pick.Kind? {
        guard measuresMixedDistance, picks.count == 2 else { return nil }
        return picks.first?.kind
    }

    var measuresCircleCenters: Bool { measurementMode == .distance && distanceSource == .circleCenters }
    var measuresSketchPoints: Bool { measurementMode == .distance && distanceSource == .sketchPoints }
    private var measuresMixedDistance: Bool { measurementMode == .distance && distanceSource.partner != nil }
    private var browsesMeasurementSubshapes: Bool {
        measurementMode == .distance || measurementMode == .angle || measurementMode == .pitchCircle
    }

    private func acceptsMeasurementPick(_ pick: Pick) -> Bool {
        if measuresSketchPoints { return false }
        if measuresMixedDistance { return distanceSource.supports(pick.kind) }
        if let kind = measurementPickKind, pick.kind != kind { return false }
        return !(measuresCircleCenters || measurementMode == .pitchCircle) || matchesMeasurementGeometry(pick)
    }

    private func compatibleMeasurementPicks() -> [Pick] {
        let accepted = picks.filter { acceptsMeasurementPick($0) && matchesMeasurementGeometry($0) }
        if measurementMode == .diameter { return Array(accepted.suffix(1)) }
        guard measuresMixedDistance else { return accepted }
        var kinds = Set<Pick.Kind>()
        return accepted.filter { kinds.insert($0.kind).inserted }
    }

    private func matchesMeasurementGeometry(_ pick: Pick) -> Bool {
        guard part.active[pick.version.bodyId] == pick.version,
              let mesh = part.assembledBody(pick.version)?.scene.mesh else { return false }
        guard let filter = measurementAnalyticFilter else { return true }
        switch pick.kind {
        case .face:
            guard let ordinal = mesh.faceOrdinal(for: mesh.preferredFaceReference(pick.key), hint: pick.meshOrdinal) else { return false }
            return filter.accepts(face: ordinal, in: mesh)
        case .edge:
            guard let ordinal = mesh.edgeOrdinal(for: mesh.preferredEdgeReference(pick.key), hint: pick.meshOrdinal),
                  let edge = mesh.edges.first(where: { $0.key == ordinal }), edge.role != .seam else { return false }
            return filter.accepts(edge)
        default:
            return false
        }
    }

    private func selectedSubshape(matching pick: Pick) -> Pick? {
        picks.first {
            $0 == pick || ($0.kind == pick.kind && $0.version == pick.version && $0.meshOrdinal != nil
                && $0.meshOrdinal == pick.meshOrdinal)
        }
    }

    func isNamedSubshapeSelected(_ pick: Pick) -> Bool { selectedSubshape(matching: pick) != nil }

    func selectNamedSubshape(_ pick: Pick, additive: Bool, generation: UUID) {
        guard generation == viewportGeneration else { return }
        if measurementMode != nil {
            guard acceptsMeasurementPick(pick), matchesMeasurementGeometry(pick) else { return }
        }
        let addsToSelection = additive && measurementMode != .diameter
        let selection = addsToSelection ? selectedSubshape(matching: pick) ?? pick : pick
        select(selection, additive: addsToSelection, generation: generation)
    }

    func setMeasurementMode(_ mode: MeasurementMode) {
        guard let previous = measurementMode, previous != mode, !editing else { return }
        let first = focusedBody?.id
        measurementMode = mode; viewportGeneration = UUID()
        if previous == .massProperties { resetMassMeasurement() }
        sketchPointMeasurementEndpoints = [nil, nil]
        if mode == .clearance {
            picks = []; clearanceBodies = ClearanceBodyPair(first: first)
        } else {
            if mode == .wallThickness {
                picks = Array(picks.filter { $0.kind == .face && $0.location != nil }.suffix(1))
            } else if measurementPickKind != nil || measuresSketchPoints {
                picks = compatibleMeasurementPicks()
            }
            if previous == .clearance { clearanceBodies = ClearanceBodyPair() }
        }
        queueMeasurement()
    }

    func setClearanceBody(_ body: CADID?, for role: ClearanceBodyPair.Role) {
        guard measurementMode == .clearance else { return }
        if let body, part.active[body] == nil { return }
        var pair = clearanceBodies
        pair[role] = body
        if let body, pair.first == body, pair.second == body { pair[role == .first ? .second : .first] = nil }
        setClearanceBodies(pair)
    }

    func inspectClearancePair(_ pair: ClearanceReport.Pair) {
        guard measurementMode == .clearance, part.active[pair.first] != nil, part.active[pair.second] != nil else { return }
        setClearanceBodies(.init(first: pair.first, second: pair.second))
    }

    private func selectClearanceBody(_ body: CADID, additive: Bool) {
        guard additive else { setClearanceBodies(ClearanceBodyPair(first: body)); return }
        if clearanceBodies.first == body { setClearanceBody(nil, for: .first) }
        else if clearanceBodies.second == body { setClearanceBody(nil, for: .second) }
        else { setClearanceBody(body, for: clearanceBodies.first == nil ? .first : .second) }
    }

    private func setClearanceBodies(_ pair: ClearanceBodyPair) {
        guard pair != clearanceBodies else { return }
        clearanceBodies = pair; viewportGeneration = UUID(); queueMeasurement()
    }

    struct SketchPointMeasurementOption {
        let reference: ViewportSketchPath.Reference
        let sketchName: String
        let pointName: String
        let position: SIMD3<Double>
    }

    var canMeasureSketchPoints: Bool {
        !editing && !isWorking && part.sketches.keys.contains { id in
            visibleSketchForMeasurement(id)?.solution.sketch.entities.contains(where: { !$0.construction && $0.curve.kind == .point }) == true
        }
    }

    var sketchPointMeasurementOptions: [SketchPointMeasurementOption] {
        guard measuresSketchPoints, !editing, !isWorking else { return [] }
        let manifest = part.package.manifest
        let components = Dictionary(uniqueKeysWithValues: componentRows.map { ($0.id, $0.name) })
        return manifest.features.flatMap { feature -> [SketchPointMeasurementOption] in
            guard let sketch = visibleSketchForMeasurement(feature.id) else { return [] }
            let owner = componentOwner(ofFeature: feature.id)
            let name = if components.count > 1, let component = components[owner] { "\(component) · \(feature.name)" }
                else { feature.name }
            let pose = manifest.componentPlacement(feature.componentID).rigidPose
            let points = sketch.solution.sketch.entities.compactMap { entity -> (CADID, Point2)? in
                if !entity.construction, case .point(let local) = entity.curve { return (entity.id, local) }
                return nil
            }
            return points.enumerated().map { index, point in
                .init(reference: .init(profile: feature.id, entity: point.0, isAxis: false), sketchName: name,
                      pointName: "Point \(index + 1)", position: pose.point(sketch.frame.world(point.1)))
            }
        }
    }

    var sketchPointMeasurementSelection: [ViewportSketchPath.Reference] {
        sketchPointMeasurementEndpoints.compactMap { $0 }
    }

    func sketchPointMeasurementEndpoint(at index: Int) -> ViewportSketchPath.Reference? {
        guard sketchPointMeasurementEndpoints.indices.contains(index) else { return nil }
        return sketchPointMeasurementEndpoints[index]
    }

    func setSketchPointMeasurementEndpoint(_ reference: ViewportSketchPath.Reference?, at index: Int) {
        guard measuresSketchPoints, !editing, !isWorking, sketchPointMeasurementEndpoints.indices.contains(index),
              sketchPointMeasurementEndpoints[index] != reference else { return }
        if let reference {
            guard sketchPointMeasurementEndpoints[1 - index] != reference, sketchPointWorldPosition(reference) != nil else { return }
        }
        sketchPointMeasurementEndpoints[index] = reference
        viewportGeneration = UUID()
        queueMeasurement()
    }

    func selectSketchPointForMeasurement(_ reference: ViewportSketchPath.Reference, additive: Bool, generation: UUID) {
        guard measuresSketchPoints, canPickInViewport, !editing, !isWorking, generation == viewportGeneration,
              sketchPointWorldPosition(reference) != nil else { return }
        if additive, let index = sketchPointMeasurementEndpoints.firstIndex(of: reference) {
            setSketchPointMeasurementEndpoint(nil, at: index)
        } else if let index = sketchPointMeasurementEndpoints.firstIndex(of: nil) {
            setSketchPointMeasurementEndpoint(reference, at: index)
        } else {
            sketchPointMeasurementEndpoints = [reference, nil]
            viewportGeneration = UUID()
            queueMeasurement()
        }
    }

    private func visibleSketchForMeasurement(_ id: CADID) -> EvaluatedSketch? {
        let owner = componentOwner(ofFeature: id)
        guard !isShowingExplodedView, !showsStudio, part.sketchVisible(id), componentIsVisible(owner),
              !showsBodyIsolation || (showsComponentIsolation && bodyIsolation?.scope == .component(owner)) else { return nil }
        return part.sketches[id]
    }

    private func sketchPointWorldPosition(_ reference: ViewportSketchPath.Reference) -> SIMD3<Double>? {
        guard !reference.isAxis, let sketch = visibleSketchForMeasurement(reference.profile),
              let entity = sketch.solution.sketch.entities.first(where: { $0.id == reference.entity }),
              !entity.construction, case .point(let local) = entity.curve,
              let feature = part.package.manifest.features.first(where: { $0.id == reference.profile }) else { return nil }
        return part.package.manifest.componentPlacement(feature.componentID).rigidPose.point(sketch.frame.world(local))
    }

    func sketchPointDistance(_ first: ViewportSketchPath.Reference, _ second: ViewportSketchPath.Reference) -> MeasurementReading? {
        guard first != second, let a = sketchPointWorldPosition(first), let b = sketchPointWorldPosition(second) else { return nil }
        let span = MeasurementReading.Span(first: a, second: b)
        let length = simd_length(span.delta)
        guard length.isFinite else { return nil }
        return .init(mode: .distance, magnitude: length, span: span)
    }

    private func refreshSketchPointMeasurement(sameDocument: Bool = true) {
        let current = sketchPointMeasurementEndpoints.map { reference in
            reference.flatMap { sameDocument && sketchPointWorldPosition($0) != nil ? $0 : nil }
        }
        if current != sketchPointMeasurementEndpoints { sketchPointMeasurementEndpoints = current }
        queueMeasurement()
    }

    var viewportClearance: BodyClearance? {
        guard case .clearance(let result) = measurement, let first = clearanceBodies.first, let second = clearanceBodies.second,
              visibleGeometry.contains(where: { $0.id == first }), visibleGeometry.contains(where: { $0.id == second }) else { return nil }
        return result
    }

    var viewportReading: MeasurementReading? {
        guard !editing, !measuresSketchPoints || !isWorking else { return nil }
        if case .reading(let reading) = measurement { return reading }
        guard let clearance = viewportClearance, clearance.overlapVolume == 0 else { return nil }
        return clearance.distanceReading
    }

    private var measurementSpanForFit: MeasurementReading.Span? {
        let section = blueprintSplit == nil ? viewportSection : nil
        guard let span = viewportReading?.span?.clipped(in: section)?.span, span.first != span.second else { return nil }
        return span
    }

    var canFitMeasurementSpan: Bool { measurementSpanForFit != nil }

    private var shadedViewportFitRegion: (CGSize, CGRect)? {
        guard let viewport = solidViewport, viewport.bounds.width > 0, viewport.bounds.height > 0,
              let divider = ViewportDivider(blueprintSplit, drawableWidth: Int(viewport.drawableSize.width.rounded())) else { return nil }
        let size = viewport.bounds.size
        let pane = divider.pane(in: CGRect(origin: .zero, size: size), blueprint: false)
        return (size, pane.insetBy(dx: min(28, pane.width / 4), dy: min(52, pane.height / 4)))
    }

    func fitMeasurementSpan() {
        guard let span = measurementSpanForFit else { return }
        let minimum = simd_min(span.first, span.second), maximum = simd_max(span.first, span.second)
        stopCameraAnimations()
        if let (size, region) = shadedViewportFitRegion {
            camera.fit(minimum: minimum, maximum: maximum, viewport: size, region: region)
        } else {
            camera.fit(minimum: minimum, maximum: maximum)
        }
    }

    private var measuresVisibleMass: Bool { measurementMode == .massProperties && massPropertiesScope == .visible }
    var visibleMassBodyCount: Int { measuresVisibleMass ? massInputs?.count ?? 0 : 0 }

    var massDensityRecords: [BodyRecord] {
        let ids = Set((massInputs ?? []).map(\.body))
        return part.package.manifest.bodies.filter { ids.contains($0.id) }
    }

    private func resetMassMeasurement() {
        massPropertiesScope = .body
        massDensitySource = .uniform
        massInputs = nil
    }

    func setMassPropertiesScope(_ scope: MassPropertiesScope) {
        guard measurementMode == .massProperties, massPropertiesScope != scope else { return }
        massPropertiesScope = scope
        viewportGeneration = UUID()
        queueMeasurement()
    }

    func setMassDensitySource(_ source: MassDensitySource) {
        guard measurementMode == .massProperties, massDensitySource != source else { return }
        massDensitySource = source
        massInputs = nil
        queueMeasurement()
    }

    @discardableResult
    func setBodyDensity(_ density: Double?, for id: CADID) -> Bool {
        guard canStartFeature, part.active[id] != nil else { return false }
        do {
            guard try history.setBodyDensity(density, for: [id]) else { return false }
            error = nil
            refresh(retainingVisiblePicks: true)
            return true
        } catch { report(error); return false }
    }

    var viewportMassCentroid: SIMD3<Double>? {
        guard measurementMode == .massProperties else { return nil }
        if !measuresVisibleMass {
            guard let version = focusedBody?.version, visibleGeometry.contains(where: { $0.version == version }) else { return nil }
        }
        switch measurement {
        case .massProperties(let result): return result.centroid
        case .physicalMassProperties(let result): return result.centroid
        default: return nil
        }
    }

    var viewportPitchCircle: PitchCircleMeasurement? {
        guard case .pitchCircle(let result) = measurement else { return nil }
        let visible = Set(visibleGeometry.map(\.version))
        return picks.allSatisfy { visible.contains($0.version) } ? result : nil
    }

    func setDiameterSource(_ source: GeometryService.DiameterSource) {
        guard measurementMode == .diameter, source != diameterSource else { return }
        diameterSource = source; viewportGeneration = UUID(); picks = compatibleMeasurementPicks(); queueMeasurement()
    }

    func setDistanceSource(_ source: DistanceMeasurementSource) {
        guard measurementMode == .distance, source != distanceSource else { return }
        sketchPointMeasurementEndpoints = [nil, nil]
        distanceSource = source; viewportGeneration = UUID(); picks = compatibleMeasurementPicks(); queueMeasurement()
    }

    func setAngleSource(_ source: AngleMeasurementSource) {
        guard measurementMode == .angle, source != angleSource else { return }
        angleSource = source; viewportGeneration = UUID(); picks = compatibleMeasurementPicks(); queueMeasurement()
    }

    func clearMeasurementSelection() {
        if !sketchPointMeasurementSelection.isEmpty {
            sketchPointMeasurementEndpoints = [nil, nil]
            viewportGeneration = UUID()
        }
        setClearanceBodies(ClearanceBodyPair()); picks = []; selectedBody = nil; selectedFeature = nil; queueMeasurement()
    }

    func finishMeasurement() {
        guard measurementMode != nil else { return }
        measurementTask?.cancel(); measurementTask = nil
        if measurementMode == .massProperties { resetMassMeasurement() }
        if measurementMode == .clearance { clearanceBodies = ClearanceBodyPair() }
        sketchPointMeasurementEndpoints = [nil, nil]
        measurementMode = nil; measurement = .ready; viewportGeneration = UUID()
    }

    private func queueMeasurement() {
        guard let mode = measurementMode else { return }
        // Selection changes don't affect a visible assembly. Compare placed solids, not body
        // IDs, because a move or parameter edit can preserve every body and feature ID.
        let bodies = mode == .massProperties ? (measuresVisibleMass ? visibleGeometry : focusedBody.map { [$0] } ?? []) : []
        let useSaved = mode == .massProperties && massDensitySource == .saved
        if mode == .massProperties {
            let densities: [CADID: Double] = useSaved ? Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.compactMap { body in
                body.densityKgM3.map { (body.id, $0) }
            }) : [:]
            let inputs = bodies.map {
                MassInput(body: $0.id, solid: ObjectIdentifier($0.scene.solid), density: densities[$0.id])
            }
            guard massInputs != inputs else { return }
            massInputs = inputs
        }
        measurementTask?.cancel()
        if massInputs?.isEmpty == true {
            measurementTask = nil; measurement = .ready
            return
        }
        let saved = useSaved ? massInputs?.compactMap(\.density) : nil
        if let saved, saved.count != bodies.count {
            measurementTask = nil
            let missing = bodies.count - saved.count
            measurement = .failed(missing == 1 ? "Save a density for the body marked Missing."
                                  : "Save densities for the \(missing) bodies marked Missing.")
            return
        }
        if measuresSketchPoints {
            measurementTask = nil
            if let first = sketchPointMeasurementEndpoints[0], let second = sketchPointMeasurementEndpoints[1] {
                measurement = sketchPointDistance(first, second).map(MeasurementState.reading) ?? .ready
            } else { measurement = .ready }
            return
        }
        measurement = mode == .massProperties ? .working : .ready
        // Read after the selection transaction so the body and subshape list
        // describe the same click. A subsequent click cancels this request.
        measurementTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                let state: MeasurementState
                switch mode {
                case .clearance:
                    guard let firstID = self.clearanceBodies.first, let secondID = self.clearanceBodies.second,
                          let first = self.clearanceSolid(firstID, in: self.part),
                          let second = self.clearanceSolid(secondID, in: self.part) else { return }
                    self.measurement = .working
                    state = .clearance(try await self.geometry.clearance(between: first, and: second))
                case .massProperties:
                    let solids = bodies.map(\.scene.solid)
                    if let saved {
                        state = .physicalMassProperties(try await self.geometry.physicalMassProperties(of: solids, densitiesKgM3: saved))
                    } else {
                        state = .massProperties(try await self.geometry.combinedMassProperties(of: solids))
                    }
                case .pitchCircle:
                    let selection = self.picks
                    guard selection.count >= 3 else { return }
                    self.measurement = .working
                    var samples: [PitchCircleMeasurement.Sample] = []
                    for pick in selection {
                        try Task.checkCancellation()
                        samples.append(try await self.geometry.circularEdgePlane(self.measurementSolid(for: pick),
                                                                                  key: pick.key, meshOrdinal: pick.meshOrdinal))
                    }
                    state = .pitchCircle(try PitchCircleMeasurement(samples: samples))
                default:
                    state = try await self.measureSelection(in: mode).map(MeasurementState.reading) ?? .ready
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
        evaluation.active[id].flatMap { evaluation.assembledBody($0)?.scene.solid }
    }

    private func measurementSolid(for pick: Pick) throws -> Solid {
        guard !pick.key.isEmpty || pick.meshOrdinal != nil, part.active[pick.version.bodyId] == pick.version,
              let solid = part.assembledBody(pick.version)?.scene.solid else {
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
            let radians = try await Self.measuredAngle(source, first: first, from: from, second: second, to: to, geometry: geometry)
            return MeasurementReading(mode: .angle, magnitude: radians)
        }
        if mode == .distance || (mode == .automatic && selection.allSatisfy({ $0.kind == .vertex })) {
            let source = mode == .distance ? distanceSource : .vertices
            if selection.count == 1, source.supports(selection[0].kind) { return nil }
            guard selection.count == 2, selection.allSatisfy({ source.supports($0.kind) }),
                  source.partner == nil || selection[0].kind != selection[1].kind else {
                throw SketchError.invalid(source.requiredSelection)
            }
            let first = selection[0], second = selection[1]
            let from = try measurementSolid(for: first), to = try measurementSolid(for: second)
            measurement = .working
            return try await Self.measuredDistance(source, first: first, from: from, second: second, to: to, geometry: geometry)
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

    func renameBody(_ body: CADID, to name: String) -> String? {
        guard !editing, part.active[body] != nil,
              let current = part.package.manifest.bodies.first(where: { $0.id == body }),
              let trimmed = validatedName(name, errorMessage: "Enter a body name between 1 and 128 characters.") else { return nil }
        if trimmed != current.name {
            mutate { if let i = $0.manifest.bodies.firstIndex(where: { $0.id == body }) { $0.manifest.bodies[i].name = trimmed } }
        }
        return trimmed
    }

    private func mutate(affecting id: CADID? = nil, _ change: (inout PartPackage) -> Void) {
        guard !editing else { return }
        var package = part.package; change(&package)
        run { document in
            let candidate = try await document.history.prepare(package, deletingOrSuppressing: id)
            try Task.checkCancellation()
            if candidate.downstreamProblems.isEmpty { try document.accept(candidate) } else { document.review(candidate) }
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
        var package = part.package, edited = feature
        if let index = package.manifest.features.firstIndex(where: { $0.id == feature.id }) {
            edited.componentID = package.manifest.features[index].componentID
            let target = feature.inputs.compactMap { if case .target(let body) = $0 { body.bodyId } else { nil } }.first
            let retainsUpdate: Bool = switch feature.parameters {
            case .bodyMirror(let mirror): mirror.result == .joinSource
            case .bodyPattern(let pattern): pattern.result == .joinSource
            case .pathPattern(let pattern): pattern.result == .joinSource
            case .pointPattern(let pattern): pattern.result == .joinSource
            default: true
            }
            if feature.isScopedProfileOperation || feature.isScopedHole || feature.isSketchPlaneHole || feature.repeatSourceID != nil {
                edited.outputs = []
            } else {
                edited.outputs = package.manifest.features[index].outputs.filter {
                    $0.disposition != .update || (retainsUpdate && $0.bodyId == target)
                }
            }
            package.manifest.features[index] = edited
        } else {
            edited.componentID = edited.componentID ?? effectiveComponentID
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
        let source = projectionSourceAfterReview
        do {
            try accept(candidate, selection: sketch?.id ?? command?.id ?? featureMove?.featureID ?? independentInstance)
            if let source { selectFeature(source); editSelected() }
        }
        catch { self.error = error.localizedDescription }
    }

    private func accept(_ candidate: PartHistory.Candidate, selection: CADID? = nil, retainingConfigurationEditor: Bool = false) throws {
        try history.commit(candidate)
        if retainingConfigurationEditor {
            clearProductConfigurationComparison(); refresh(retainingVisiblePicks: true); return
        }
        let resume = selection == sketch?.id ? profileRepair : nil
        closeEditor(); refresh(workflowFeature: selection)
        if let resume { resumeProfileCommand(resume, repaired: true) } else if let selection { selectFeature(selection) }
    }

    @discardableResult
    func evaluateMCPModel(at expectedRevision: UInt64, selection: CADID? = nil, preview: Bool = false,
                          allowDownstreamProblems: Bool = false,
                          prepare: (PartHistory) async throws -> PartHistory.Candidate) async throws -> PartEvaluation {
        guard !editing, !saving, part.package.manifest.revision == expectedRevision else {
            throw MCPFailure("Read the current revision and finish any active operation before editing.")
        }
        let candidate = try await prepare(history)
        try Task.checkCancellation()
        guard !editing, !saving, part.package.manifest.revision == expectedRevision else {
            throw MCPFailure("The document changed while evaluating the request.")
        }
        let problems = candidate.downstreamProblems.map { "\($0.name): \($0.message)" }
        guard problems.isEmpty || allowDownstreamProblems else { throw MCPFailure(problems.joined(separator: "\n")) }
        if preview { return candidate.result }
        try accept(candidate, selection: selection)
        return part
    }

    func beginModelingPlan(
        _ plan: MacCadModelingPlan, revision: UInt64, repairConfigurationID: CADID? = nil, originalSteps: Data? = nil,
        sourceCheck: (@MainActor () throws -> Void)? = nil,
        execute: @escaping @MainActor (PartHistory, (Int) -> Void) async throws -> [MCPServer.Object]
    ) throws {
        try beginModelingReview(label: plan.label, commands: plan.steps.map(\.command), revision: revision,
                                repairConfigurationID: repairConfigurationID, originalSteps: originalSteps,
                                sourceCheck: sourceCheck, execute: execute)
    }

    func beginModelingReview(
        label: String, commands: [MacCadModelingPlan.Command], revision: UInt64,
        repairConfigurationID: CADID? = nil, originalSteps: Data? = nil,
        sourceCheck: (@MainActor () throws -> Void)? = nil,
        execute: @escaping @MainActor (PartHistory, (Int) -> Void) async throws -> [MCPServer.Object]
    ) throws {
        guard revision == part.package.manifest.revision, !editing, !saving, !openingNativeFile,
              !waitingForInitialContents, !isExporting, !commandSearch, exportRequest == nil, entry == nil || !part.bodies.isEmpty,
              productConfigurationEditorID == nil, manufacturingChecksEditorID == nil else {
            throw MCPFailure("Read the current revision and finish any active operation before previewing a plan.")
        }
        guard workflowRecording == nil else { throw MCPFailure("Stop recording before previewing a modeling plan.") }
        let status = ModelingPlanStatus(label: label, revision: revision, commands: commands,
                                        repairConfigurationID: repairConfigurationID, originalSteps: originalSteps)
        error = nil
        modelingPlan = status
        modelingPlanSourceCheck = sourceCheck
        let changes = [
            $part.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $selectedFeature.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $selectedBody.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $picks.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            $bodyIsolation.map { $0?.scope }.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]
        modelingPlanObservation = Publishers.MergeMany(changes).sink { [weak self] in
            self?.finishModelingPlan(status.id, phase: .invalidated, issue: "The document or selection changed. Preview the plan again.")
        }
        modelingPlanDeadline = Task { [weak self] in
            do { try await Task.sleep(for: MacCadModelingPlan.timeout) } catch { return }
            self?.finishModelingPlan(status.id, phase: .failed, issue: "The modeling plan exceeded 90 seconds.")
        }
        modelingPlanTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (candidate, results) = try await history.prepareModelingPlan { history in
                    try await execute(history) { count in
                        guard self.modelingPlan?.id == status.id, self.modelingPlan?.phase == .preparing else { return }
                        self.modelingPlan?.completedSteps = count
                    }
                }
                try Task.checkCancellation()
                guard modelingPlan?.id == status.id, modelingPlan?.phase == .preparing else { return }
                try sourceCheck?()
                review(candidate, fitComparison: true)
                var ready = status
                ready.phase = .ready
                ready.completedSteps = status.stepCount
                ready.results = results
                modelingPlan = ready
                modelingPlanTask = nil
                modelingPlanDeadline?.cancel()
                modelingPlanDeadline = nil
            } catch is CancellationError {
                finishModelingPlan(status.id, phase: .canceled)
            } catch {
                finishModelingPlan(status.id, phase: .failed, issue: error.localizedDescription)
            }
        }
    }

    func applyModelingPlan(id: UUID) throws {
        guard let plan = modelingPlan, plan.id == id, plan.phase == .ready, let confirmation,
              !isWorking, !saving, !fileFinalizing else {
            throw MCPFailure("The matching modeling plan must be ready before it can be applied.")
        }
        do {
            try modelingPlanSourceCheck?()
            try history.commit(confirmation)
        } catch {
            finishModelingPlan(id, phase: .invalidated, issue: error.localizedDescription)
            throw error
        }
        finishModelingPlan(id, phase: .applied)
        refresh(retainingVisiblePicks: true)
    }

    func cancelModelingPlan(id: UUID) throws {
        guard let plan = modelingPlan, plan.id == id, plan.isActive else {
            throw MCPFailure("There is no active modeling plan with that ID.")
        }
        finishModelingPlan(id, phase: .canceled)
    }

    @discardableResult private func cancelCurrentModelingPlan() -> Bool {
        guard let plan = modelingPlan, plan.isActive else { return false }
        finishModelingPlan(plan.id, phase: .canceled)
        return true
    }

    private func finishModelingPlan(_ id: UUID, phase: ModelingPlanStatus.Phase, issue: String? = nil) {
        guard var plan = modelingPlan, plan.id == id, plan.isActive else { return }
        modelingPlanObservation = nil
        modelingPlanSourceCheck = nil
        modelingPlanTask?.cancel()
        modelingPlanTask = nil
        modelingPlanDeadline?.cancel()
        modelingPlanDeadline = nil
        if plan.phase == .ready {
            confirmation = nil
            if phase == .applied { reviewCamera = nil } else { restoreReviewCamera() }
            viewportGeneration = UUID()
        }
        plan.phase = phase
        plan.issue = issue
        plan.results = []
        modelingPlan = plan
        if let issue { error = issue }
    }

    private func retireSketchSolves() {
        sketchRevision += 1; solveDraft?.cancel(); solveDraft = nil
        pendingSketchEdits.removeAll(); solvingSketchGesture = nil
    }

    private func closeEditor(restoringSketchSelection: Bool = false) {
        cancelCurrentModelingPlan()
        cancelAutomaticSketchPreview()
        returnFromSketchSolidPreview()
        if assemblyMotionEditorID != nil { cancelAssemblyMotion() }
        if productConfigurationEditorID != nil { clearProductConfigurationComparison() }
        if manufacturingChecksEditorID != nil { clearManufacturingChecks() }
        if explodedEditorID != nil || isShowingExplodedView { closeExplodedEditor() }
        clearEdgeInspection(); retireSketchSolves()
        edgeRepairTrace = nil; referenceRepairGuideTask?.cancel(); referenceRepairGuideTask = nil
        mcpReferenceRepair = nil
        canceledSketchGestures.removeAll()
        sketchHistory = SketchDraftHistory()
        if componentPlacementDraft != nil {
            cancelComponentPlacementHandle()
            componentPlacementInput = nil; componentPlacementHandleEdit = nil; componentAlignment = nil
        }
        restoreComponentViewport()
        if let previousView {
            stopCameraAnimations()
            camera = previousView.camera; picks = previousView.picks
            if restoringSketchSelection { selectedFeature = previousView.selectedFeature; selectedBody = previousView.selectedBody }
        }
        previousView = nil; reviewCamera = nil; reviewProfileFeature = nil; profileRepair = nil
        cancelDirectBodyPlacement()
        extrusionDepthDrag = nil
        repeatDrag = nil
        linkedModelScrub = nil; inspectedLoftSection = nil
        sketchSupportScrub = nil
        if sketch != nil { sketchTools.reset() }
        featureInsertion = nil; editingMode = .none; sketchSubEditor = nil; modelPlacement = nil
        sketchProjectionVisit = nil; projectionSourceAfterReview = nil
        inspectingSolidDuringSketch = false; resumesPreviewAfterPlacement = false
        parameterPreviewManifest = nil; automaticPreview = false; inputIssue = nil
        sketchEditFeedback = SketchEditFeedback(); profileIssues = []
        settledPreview = nil; transientPreview = nil; confirmation = nil
        viewportGeneration = UUID()
    }

    var canRecordWorkflow: Bool {
        !editing && !saving && !openingNativeFile && !waitingForInitialContents && !commandSearch
            && exportRequest == nil && !isExporting && workflowRecording == nil
    }

    func startWorkflowRecording() throws {
        guard canRecordWorkflow else { throw MCPFailure("Finish the current operation before recording.") }
        guard workflowDraft.isEmpty else { throw MCPFailure("Save or discard the previous recording first.") }
        workflowRecordingIssue = nil
        workflowRecording = WorkflowRecording()
    }

    @discardableResult func stopWorkflowRecording() throws -> [ModelingWorkflow.Object] {
        guard let workflowRecording else { throw MCPFailure("There is no active workflow recording.") }
        workflowDraft = workflowRecording.steps
        self.workflowRecording = nil
        return workflowDraft
    }

    func discardWorkflowRecording() {
        workflowRecording = nil
        workflowDraft = []
        workflowRecordingIssue = nil
    }

    private func finishWorkflowRecordingForHistory() {
        guard workflowRecording != nil else { return }
        _ = try? stopWorkflowRecording()
        workflowRecordingIssue = "Recording stopped before changing Undo history."
    }

    private func captureWorkflowEdit(from previous: PartEvaluation, authoredFeature: CADID?) {
        guard var recording = workflowRecording else { return }
        let before = previous.package.manifest, after = part.package.manifest
        guard before.documentId == after.documentId else { discardWorkflowRecording(); return }
        guard after.revision != before.revision else { return }
        do {
            if let skipped = try recording.capture(from: previous, to: part, authoredFeature: authoredFeature) {
                workflowRecordingIssue = skipped
            }
            workflowRecording = recording
        } catch {
            _ = try? stopWorkflowRecording()
            workflowRecordingIssue = error.localizedDescription
        }
    }

    private func refresh(retainingVisiblePicks: Bool = false, workflowFeature: CADID? = nil) {
        clearEdgeInspection()
        let wasEmpty = part.visibleBodies.isEmpty && entry == nil, previous = part
        let priorMeasurementBody = measurementMode == nil ? nil : focusedBody?.version
        part = history.current
        reviewDrive()
        if let activeComponentID, !componentRows.contains(where: { $0.id == activeComponentID }) {
            updateComponentContext(nil)
        }
        if !hiddenComponentIDs.isEmpty {
            let rows = componentRows
            if rows.count > 1 { hiddenComponentIDs.formIntersection(rows.map(\.id)) }
            else { hiddenComponentIDs.removeAll() }
        }
        if part.package.manifest.documentId != previous.package.manifest.documentId { temporarilyHiddenBodyIDs.removeAll() }
        else if !temporarilyHiddenBodyIDs.isEmpty { temporarilyHiddenBodyIDs.formIntersection(part.active.keys) }
        captureWorkflowEdit(from: previous, authoredFeature: workflowFeature)
        if let scope = bodyIsolation?.scope {
            if case .component = scope, componentRows.count == 1 { exitBodyIsolation() }
            else if !hasIsolatedGeometry(scope) { exitBodyIsolation() }
        }
        entry = part.bodies.first.map { body in
            Entry(name: part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body", scene: body.scene)
        }
        if let selectedBody, part.active[selectedBody] == nil { self.selectedBody = nil }
        if selectedRecord == nil { selectedFeature = nil }
        if measurementMode != nil {
            refreshMeasurement(from: previous, focused: priorMeasurementBody)
        } else if retainingVisiblePicks {
            let visible = Set(visibleGeometry.map(\.version))
            let retained = picks.filter { visible.contains($0.version) && retainsPickGeometry($0.version, from: previous) }
            if retained != picks {
                picks = retained
                if let last = retained.last { selectedBody = last.version.bodyId }
            }
        } else { picks = [] }
        viewportGeneration = UUID()
        if wasEmpty && (!part.visibleBodies.isEmpty || !part.sketches.isEmpty || !viewportSpatialRoutes.isEmpty) { fit() }
        scheduleRecovery()
    }

    // Mesh ordinals stay valid only while the same body and mesh are reused.
    private func retainsPickGeometry(_ version: BodyVersion, from previous: PartEvaluation) -> Bool {
        guard previous.package.manifest.documentId == part.package.manifest.documentId,
              part.active[version.bodyId] == version,
              let prior = previous.assembledBody(version)?.scene, let current = part.assembledBody(version)?.scene else { return false }
        return current.solid === prior.solid && current.mesh.id == prior.mesh.id
    }

    private func refreshMeasurement(from previous: PartEvaluation, focused priorBody: BodyVersion?) {
        let sameDocument = previous.package.manifest.documentId == part.package.manifest.documentId
        if measurementMode == .massProperties { queueMeasurement(); return }
        if measuresSketchPoints {
            refreshSketchPointMeasurement(sameDocument: sameDocument)
            return
        }
        if measurementMode == .clearance {
            var pair = sameDocument ? clearanceBodies : ClearanceBodyPair()
            for role in ClearanceBodyPair.Role.allCases where pair[role].map({ part.active[$0] == nil }) == true { pair[role] = nil }
            if pair != clearanceBodies { setClearanceBodies(pair) }
            else if [pair.first, pair.second].compactMap({ $0 }).contains(where: { clearanceSolid($0, in: part) !== clearanceSolid($0, in: previous) }) {
                queueMeasurement()
            }
            return
        }
        if picks.isEmpty {
            let current = focusedBody?.version
            if !sameDocument || current != priorBody || current.map({ !retainsPickGeometry($0, from: previous) }) == true {
                queueMeasurement()
            }
            return
        }
        let wasVisible = Set(previous.package.manifest.bodies.filter(\.visible).map(\.id))
        let newlyHidden = Set(part.package.manifest.bodies.filter { !$0.visible }.map(\.id)).intersection(wasVisible)
        let retained = picks.filter { retainsPickGeometry($0.version, from: previous) && !newlyHidden.contains($0.version.bodyId) }
        if retained != picks { picks = retained; selectedBody = retained.last?.version.bodyId }
    }

    @discardableResult
    private func run(previewing: Bool = false, keepingPreview: Bool = false, openingNativeFile: Bool = false, importingSTEP: Bool = false,
                     then: ((SceneDocument) -> Void)? = nil,
                     _ action: @escaping (SceneDocument) async throws -> Void) -> Task<Void, Never> {
        guard !fileFinalizing, !openingNativeFile || !saving else { return Task {} }
        cancelLoad(keepingPreview: keepingPreview)
        let request = revision
        error = nil; isPreviewing = previewing; self.openingNativeFile = openingNativeFile
        if openingNativeFile && url == nil && !dirty { waitingForInitialContents = true }
        self.importingSTEP = importingSTEP; isWorking = true
        let operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.revision == request {
                    self.isPreviewing = false; self.openingNativeFile = false; self.importingSTEP = false; self.isWorking = false
                    if !Task.isCancelled { then?(self) }
                }
            }
            do {
                try await action(self)
                if openingNativeFile, self.revision == request { self.waitingForInitialContents = false }
            } catch is CancellationError {}
            catch {
                if self.revision == request {
                    self.error = error.localizedDescription
                    if let failure = error as? GeometryFailure, !failure.affectedSketchEntities.isEmpty {
                        self.profileIssues = failure.affectedSketchEntities; self.viewportGeneration = UUID()
                    }
                }
            }
        }
        load = operation
        return operation
    }
}

extension SceneDocument {
    private struct MCPReferenceRepair {
        struct Choice {
            let input: FeatureInput
            let label: String
            var faceChoiceID: Int? = nil
            var extrusionCap: String? = nil

            func summary(id: Int) -> MCPServer.Object {
                switch input {
                case .datum(let plane): return ["id": id, "kind": "datum", "datum": plane.rawValue, "label": label]
                case .face(let body, let key), .edge(let body, let key):
                    let kind = if case .edge = input { "edge" } else { "face" }
                    var entry: MCPServer.Object = ["id": id, "kind": kind, "bodyID": body.bodyId.description,
                                                  "featureID": body.featureId.description, "reference": key, "label": label]
                    if let faceChoiceID { entry["faceChoiceId"] = faceChoiceID }
                    if let extrusionCap { entry["extrusionCap"] = extrusionCap }
                    return entry
                default: return [:]
                }
            }
        }

        enum Editor {
            case face(UUID), edge(trace: UUID, index: Int, original: ModelCommand)
            case midplane(UUID), angled(UUID), endFace(original: ModelCommand)

            var kind: String {
                switch self {
                case .face: "face"
                case .edge: "edge"
                case .endFace: "endFace"
                case .midplane: "midplane"
                case .angled: "angled"
                }
            }

            var isConstruction: Bool {
                switch self { case .midplane, .angled: true; default: false }
            }

            func matches(_ id: UUID) -> Bool {
                if case .edge(let trace, _, _) = self { trace == id } else { false }
            }
        }

        let id = UUID()
        let feature: CADID
        let evaluation: UUID
        let editor: Editor
        var choices: [Choice]
    }

    func openMCPReferenceRepair(featureID: CADID, at revision: UInt64, edgeSlot: Int?, referenceRole: String? = nil) throws {
        guard part.package.manifest.revision == revision, !editing, !isWorking, !fileFinalizing, !commandSearch, !saving, !openingNativeFile,
              !waitingForInitialContents, !isExporting, exportRequest == nil, saveOrExportRequest == nil else {
            throw MCPFailure("Read the current revision and finish the current operation before opening a repair.")
        }
        guard let feature = part.package.manifest.features.first(where: { $0.id == featureID }), feature.enabled else {
            throw MCPFailure("Choose an enabled feature from this document.")
        }
        if let referenceRole {
            guard edgeSlot == nil else { throw MCPFailure("Choose a face role or an edge slot.") }
            switch referenceRole {
            case "endFace":
                try openMCPEndFaceRepair(for: feature)
                return
            case "entryFace":
                guard case .hole = feature.parameters else { throw MCPFailure("Only a Hole has an entry face.") }
            default: throw MCPFailure("Choose entryFace or endFace.")
            }
        }
        switch feature.parameters {
        case .sketch:
            guard edgeSlot == nil, case .face = feature.inputs.first else {
                throw MCPFailure("Choose a sketch with a planar face, midplane, or angled support.")
            }
            finishMeasurement()
            selectFeature(featureID)
            if feature.isMidplaneSketch || feature.isAngledSketch {
                let bodies: [EvaluatedBody]
                if feature.isMidplaneSketch {
                    bodies = midplaneBodies(before: featureID)
                    replaceSketchMidplane()
                } else {
                    bodies = angledPlaneBodies(before: featureID)
                    editAngledPlane()
                }
                guard let draft = constructionRepair else { throw MCPFailure("This sketch could not open construction repair.") }
                let editor: MCPReferenceRepair.Editor = feature.isMidplaneSketch ? .midplane(draft.id) : .angled(draft.id)
                let choices = bodies.flatMap { referenceRepairChoices(on: $0, edges: false) }
                mcpReferenceRepair = .init(feature: featureID, evaluation: part.evaluationID, editor: editor, choices: choices)
                return
            }
            replaceSelectedFace()
            guard let repair = faceRepair, repair.allowsDatum else { throw MCPFailure("This sketch could not open face repair.") }
            let faces = repair.bodies.flatMap { body in referenceRepairChoices(on: body, edges: false) }
            let datums = DatumPlane.allCases.map { MCPReferenceRepair.Choice(input: .datum($0), label: "\($0.rawValue) Datum") }
            mcpReferenceRepair = .init(feature: featureID, evaluation: part.evaluationID, editor: .face(repair.id), choices: faces + datums)
        case .extrude:
            guard edgeSlot == nil else { throw MCPFailure("An extrusion has no edge slot.") }
            try openMCPEndFaceRepair(for: feature)
        case .hole:
            guard edgeSlot == nil, !feature.isSketchPlaneHole,
                  case .face(let previous, _)? = feature.inputs.dropFirst().first else {
                throw MCPFailure("Choose a Hole with a planar entry face.")
            }
            finishMeasurement()
            selectFeature(featureID)
            showFaceRepair(.feature(feature), before: featureID, preferredBody: previous.bodyId)
            guard let repair = faceRepair else { throw MCPFailure("This Hole could not open entry face repair.") }
            let faces = repair.bodies.flatMap { referenceRepairChoices(on: $0, edges: false) }
            guard !faces.isEmpty else {
                cancelFaceRepair()
                throw MCPFailure("No earlier stock has a persistent planar entry face.")
            }
            mcpReferenceRepair = .init(feature: featureID, evaluation: part.evaluationID, editor: .face(repair.id), choices: faces)
        case .fillet, .chamfer:
            guard let draft = modelDraft(for: feature), let body = edgeTarget(for: draft) else {
                throw MCPFailure("The earlier target body for this edge treatment is unavailable.")
            }
            let missing = draft.missingEdgeIndices(in: body)
            let index = edgeSlot ?? missing.first ?? (draft.edgeSlots.count == 1 ? 0 : -1)
            guard draft.edgeSlots.indices.contains(index), missing.allSatisfy({ $0 == index }) else {
                throw MCPFailure("Choose one edge slot with every other edge reference resolved.")
            }
            let assigned = Set(draft.edgeSlots.enumerated().compactMap { slotIndex, slot in
                slotIndex == index ? nil : body.scene.mesh.preferredEdgeReference(slot.key)
            })
            let original = draft.edgeSlots[index]
            let choices = referenceRepairChoices(on: body, edges: true).filter { choice in
                guard case .edge(let version, let key) = choice.input else { return false }
                return !assigned.contains(key) && (version != original.body || key != body.scene.mesh.preferredEdgeReference(original.key))
            }
            guard !choices.isEmpty else { throw MCPFailure("No persistent replacement edge is available at this feature.") }
            finishMeasurement()
            selectFeature(featureID)
            command = draft
            traceEdgeRepair(draft, index: index)
            guard let trace = edgeRepairTrace else { throw MCPFailure("The edge repair could not open.") }
            error = nil; inputIssue = nil; viewportGeneration = UUID()
            mcpReferenceRepair = .init(feature: featureID, evaluation: part.evaluationID,
                                       editor: .edge(trace: trace.id, index: index, original: draft), choices: choices)
            reframeCommandIfOffscreen()
        default: throw MCPFailure("Choose a supported sketch, Hole, To Face extrusion, Fillet, or Chamfer to repair.")
        }
    }

    private func openMCPEndFaceRepair(for feature: Feature) throws {
        guard let draft = modelDraft(for: feature), draft.isToFace, let end = draft.endFace else {
            throw MCPFailure("Choose a To Face extrusion or Hole with an available profile or entry face.")
        }
        finishMeasurement()
        selectFeature(feature.id)
        let choices = sweepEndFaceBodies(for: draft).flatMap { body in
            referenceRepairChoices(on: body, edges: false).filter { choice in
                guard case .face(let version, let key) = end, version == body.version else { return true }
                return choice.input != .face(version, body.scene.mesh.preferredFaceReference(key))
            }
        }
        guard !choices.isEmpty else { throw MCPFailure("There is no other planar face before this feature.") }
        command = draft
        error = nil; inputIssue = nil; viewportGeneration = UUID()
        mcpReferenceRepair = .init(feature: feature.id, evaluation: part.evaluationID, editor: .endFace(original: draft), choices: choices)
        reframeCommandIfOffscreen()
    }

    private func referenceRepairChoices(on body: EvaluatedBody, edges: Bool) -> [MCPReferenceRepair.Choice] {
        let mesh = body.scene.mesh, name = bodyDisplayNames.label(for: body.id)
        let ordinals = edges ? mesh.edges.map(\.key) : mesh.persistentPlanarFaceOrdinals
        let keys = edges ? mesh.edgeReferences : mesh.faceReferences
        let caps = edges ? nil : part.shellOpenings(for: body.version)
        return ordinals.sorted().compactMap { ordinal in
            guard let key = keys[ordinal], !key.isEmpty else { return nil }
            let label = "\(name) · \(edges ? "Edge" : "Face") \(ordinal)"
            let cap = key == caps?.start ? "start" : key == caps?.end ? "end" : nil
            return .init(input: edges ? .edge(body.version, key) : .face(body.version, key), label: label, extrusionCap: cap)
        }
    }

    private var currentMCPReferenceRepair: MCPReferenceRepair? {
        guard let repair = mcpReferenceRepair, repair.evaluation == part.evaluationID, selectedFeature == repair.feature else { return nil }
        switch repair.editor {
        case .face(let id): guard faceRepair?.id == id else { return nil }
        case .midplane(let id): guard midplane?.repair?.id == id else { return nil }
        case .angled(let id): guard angledPlane?.repair?.id == id else { return nil }
        case .endFace(let original):
            guard var edited = command else { return nil }
            edited.endFace = original.endFace
            guard edited == original else { return nil }
        case .edge(let id, let index, let original):
            guard edgeRepairTrace?.id == id, var edited = command, edited.edgeSlots.indices.contains(index) else { return nil }
            edited.edgeSlots[index] = original.edgeSlots[index]
            edited.replacingEdgeIndex = original.replacingEdgeIndex
            guard edited == original else { return nil }
        }
        return repair
    }

    private func requireMCPReferenceRepair(_ id: UUID) throws -> MCPReferenceRepair {
        guard let repair = currentMCPReferenceRepair, repair.id == id else {
            throw MCPFailure("The reference repair is closed or its editor changed. Open a new repair.")
        }
        return repair
    }

    private func repairChoice(in repair: MCPReferenceRepair) -> Int? {
        let input: FeatureInput?
        switch repair.editor {
        case .face: input = faceRepair?.replacementInput
        case .endFace: input = command?.endFace
        case .edge(_, let index, _): input = command.map { .edge($0.edgeSlots[index].body, $0.edgeSlots[index].key) }
        case .midplane, .angled: return nil
        }
        return repair.choices.firstIndex { $0.input == input }
    }

    private func constructionFaceChoice(_ input: FeatureInput?, in repair: MCPReferenceRepair) -> Int? {
        guard case .face(let version, let key) = input, let body = part.versions[version],
              let canonical = modelPlaneFaceKey(key, on: body) else { return nil }
        return repair.choices.firstIndex { $0.input == .face(version, canonical) }
    }

    private func constructionRepairChoiceIDs(in repair: MCPReferenceRepair) -> [Int?] {
        if let draft = midplane {
            return [constructionFaceChoice(draft.first.support, in: repair), constructionFaceChoice(draft.second.support, in: repair)]
        }
        guard let draft = angledPlane, let version = draft.body, let key = draft.face,
              let faceID = constructionFaceChoice(.face(version, key), in: repair) else { return [nil, nil] }
        guard draft.hinge != nil, let edge = draft.edge, let body = part.versions[version] else { return [faceID, nil] }
        let input = FeatureInput.edge(version, body.scene.mesh.preferredEdgeReference(edge))
        let hingeID = repair.choices.firstIndex { $0.faceChoiceID == faceID && $0.input == input }
        return [faceID, hingeID]
    }

    private func registerAngledMCPHinges(in repair: MCPReferenceRepair) -> MCPReferenceRepair {
        guard case .angled = repair.editor, let draft = angledPlane, !draft.eligibleEdges.isEmpty, let version = draft.body,
              let body = part.versions[version], let faceID = constructionRepairChoiceIDs(in: repair)[0],
              !repair.choices.contains(where: { $0.faceChoiceID == faceID }) else { return repair }
        var updated = repair
        let mesh = body.scene.mesh, name = bodyDisplayNames.label(for: body.id)
        for ordinal in draft.eligibleEdges {
            guard let key = mesh.edgeReferences[ordinal] else { continue }
            updated.choices.append(.init(input: .edge(version, key), label: "\(name) · Edge \(ordinal)", faceChoiceID: faceID))
        }
        mcpReferenceRepair = updated
        return updated
    }

    private func hasMCPRepairSelection(_ repair: MCPReferenceRepair) -> Bool {
        repair.editor.isConstruction ? constructionRepairChoiceIDs(in: repair).allSatisfy { $0 != nil }
            : repairChoice(in: repair) != nil
    }

    private func mcpRepairCandidate(for repair: MCPReferenceRepair) -> PartHistory.Candidate? {
        guard hasMCPRepairSelection(repair), !commandSearch, !saving, !isExporting, !fileFinalizing else { return nil }
        switch repair.editor {
        case .face: return canApplyFaceRepair ? faceRepair?.preview : nil
        case .edge, .endFace: return canApplyPreview ? preview : nil
        case .midplane, .angled: return canApplyConstructionRepair ? constructionRepair?.preview?.candidate : nil
        }
    }

    func mcpReferenceRepairStatus(id: UUID? = nil, offset: Int = 0, limit: Int = 50) throws -> MCPServer.Object {
        guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 100.") }
        let revision = part.package.manifest.revision
        guard let opened = try id.map(requireMCPReferenceRepair) ?? currentMCPReferenceRepair else {
            return ["status": "closed", "revision": revision]
        }
        let repair = registerAngledMCPHinges(in: opened)
        let proof = mcpRepairCandidate(for: repair)
        let phase = isWorking ? "working" : proof != nil ? "ready" : error != nil ? "failed" : "open"
        let available: [Int]
        if case .angled = repair.editor {
            let activeFace = constructionRepairChoiceIDs(in: repair)[0]
            let showHinges = angledPlane?.eligibleEdges.isEmpty == false
            available = repair.choices.indices.filter { index in
                let parent = repair.choices[index].faceChoiceID
                return parent == nil || (showHinges && parent == activeFace)
            }
        } else { available = Array(repair.choices.indices) }
        let page = available.dropFirst(min(offset, available.count)).prefix(limit)
        var result: MCPServer.Object = ["status": phase, "revision": revision, "repairId": repair.id.uuidString.lowercased(),
            "featureID": repair.feature.description, "kind": repair.editor.kind, "total": available.count,
            "choices": page.map { repair.choices[$0].summary(id: $0) }]
        if case .face = repair.editor, faceRepair?.allowsDatum == false { result["kind"] = "holeEntry" }
        if repair.editor.isConstruction {
            result["choiceIds"] = constructionRepairChoiceIDs(in: repair).map { $0.map { $0 as Any } ?? NSNull() }
        } else if let selection = repairChoice(in: repair) { result["choiceId"] = selection }
        if let proof {
            result["proofId"] = proof.result.evaluationID.uuidString.lowercased()
            result["bodies"] = proof.result.assembledBodies.map(MacCadMCP.bodySummary)
        }
        if let error { result["error"] = error }
        return result
    }

    func selectMCPReferenceRepair(id: UUID, choice: Int) throws {
        let repair = try requireMCPReferenceRepair(id)
        guard !repair.editor.isConstruction else {
            throw MCPFailure("Use ordered choiceIds for a construction repair.")
        }
        guard !isWorking, !fileFinalizing, !saving, !isExporting, !commandSearch, confirmation == nil else {
            throw MCPFailure("Wait for the native repair check or cancel it before choosing another reference.")
        }
        guard repair.choices.indices.contains(choice) else { throw MCPFailure("Choose a reference from this repair's choices.") }
        let input = repair.choices[choice].input
        switch (repair.editor, input) {
        case (.face, .datum(let plane)):
            showFaceRepairInputs(); error = nil
            selectReplacementSupport(.datum(plane))
        case (.face, .face(let version, let key)):
            showFaceRepairInputs(); error = nil
            selectReplacementSupport(.body(version))
            selectReplacementFace(key)
        case (.endFace, .face):
            showCommandInputs()
            inputIssue = nil; error = nil
            changeCommand { $0.endFace = input }
        case (.edge(_, let index, _), .edge(let version, let key)):
            showCommandInputs()
            edgeRepairTrace?.replacement = .init(body: version, key: key)
            changeCommand { draft in
                draft.edgeSlots[index] = .init(body: version, key: key)
                draft.replacingEdgeIndex = nil
            }
        default: throw MCPFailure("The selected reference does not belong to this repair.")
        }
    }

    func selectMCPReferenceRepair(id: UUID, choices: [Int]) throws {
        let repair = try requireMCPReferenceRepair(id)
        guard repair.editor.isConstruction else { throw MCPFailure("Select one choiceId for this repair.") }
        guard constructionRepairIsIdle, confirmation == nil else {
            throw MCPFailure("Wait for the native repair check or cancel it before choosing another reference.")
        }
        guard (1...2).contains(choices.count), Set(choices).count == choices.count,
              choices.allSatisfy(repair.choices.indices.contains),
              case .face(let first, let firstKey) = repair.choices[choices[0]].input else {
            throw MCPFailure("Choose ordered references from this construction repair's choices.")
        }
        switch repair.editor {
        case .midplane:
            guard choices.count == 2, case .face(let second, let secondKey) = repair.choices[choices[1]].input,
                  var draft = midplane else { throw MCPFailure("Choose two planar faces in first, second order.") }
            showConstructionRepairInputs()
            draft.repair = midplane?.repair
            draft.first = .init(body: first, face: firstKey)
            draft.second = .init(body: second, face: secondKey)
            draft.focus = .second
            midplane = draft
            resolveMidplane()
        case .angled:
            guard var draft = angledPlane else { throw MCPFailure("Open an angled-sketch repair.") }
            let edge: String?
            if choices.count == 2 {
                let hingeChoice = repair.choices[choices[1]]
                guard constructionRepairChoiceIDs(in: repair)[0] == choices[0], hingeChoice.faceChoiceID == choices[0],
                      case .edge(let owner, let key) = hingeChoice.input, owner == first, angledPlaneEdgeKeys.contains(key) else {
                    throw MCPFailure("Choose a verified hinge edge from the current face. Select the face first to list its hinges.")
                }
                edge = key
            } else { edge = nil }
            showConstructionRepairInputs()
            draft.repair = angledPlane?.repair
            draft.body = first
            draft.face = firstKey
            draft.edge = edge
            angledPlane = draft
            resolveAngledPlaneFace()
        default: throw MCPFailure("Select one choiceId for this repair.")
        }
    }

    func previewMCPReferenceRepair(id: UUID) throws {
        let repair = try registerAngledMCPHinges(in: requireMCPReferenceRepair(id))
        guard hasMCPRepairSelection(repair), !isWorking, !fileFinalizing, !saving, !isExporting, !commandSearch else {
            throw MCPFailure("Choose an available replacement and wait for it to resolve before previewing.")
        }
        switch repair.editor {
        case .face:
            showFaceRepairInputs()
            guard canPreviewFaceRepair else { throw MCPFailure("The replacement support is unavailable.") }
            previewFaceRepair()
        case .edge, .endFace:
            guard canPreviewCommand else { throw MCPFailure("Finish selecting the replacement before previewing.") }
            previewCommand()
        case .midplane, .angled:
            showConstructionRepairInputs()
            guard canPreviewConstructionRepair else { throw MCPFailure("Resolve the construction references before previewing.") }
            previewConstructionRepair()
        }
    }

    func applyMCPReferenceRepair(id: UUID, proof: UUID) throws {
        let repair = try registerAngledMCPHinges(in: requireMCPReferenceRepair(id))
        guard let candidate = mcpRepairCandidate(for: repair), candidate.result.evaluationID == proof else {
            throw MCPFailure("The repair proof is stale or unavailable. Preview the current choice before applying.")
        }
        try validateReferenceRepair(candidate, feature: repair.feature)
        try accept(candidate, selection: repair.feature)
    }

    func cancelMCPReferenceRepair(id: UUID) throws {
        _ = try requireMCPReferenceRepair(id)
        guard !fileFinalizing, !commandSearch else { throw MCPFailure("Finish the active dialog before canceling the repair.") }
        cancelEditing()
    }
}
