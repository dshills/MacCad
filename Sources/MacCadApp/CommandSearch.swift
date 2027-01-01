import Foundation
import MacCadCore
import MacCadSketch
import SwiftUI

enum SketchLocalRequest: Hashable {
    case resize(width: String, height: String)
    case align(SketchConstraint.Kind)

    private static let rectangle = try? NSRegularExpression(
        pattern: #"^(?:make|resize)\s+(?:this|the|selected)\s+rectangle\s+(\d+(?:[.,]\d+)?)\s*(mm|cm|in)?\s*[x×]\s*(\d+(?:[.,]\d+)?)\s*(mm|cm|in)?\.?$"#,
        options: .caseInsensitive
    )
    private static let alignment = try? NSRegularExpression(
        pattern: #"^make\s+(?:these|the\s+selected|selected)\s+lines?\s+(horizontal|vertical)\.?$"#,
        options: .caseInsensitive
    )

    init?(_ query: String, locale: Locale = .current) {
        guard query.utf8.count <= 1_000 else { return nil }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        func capture(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() }
        }
        if let match = Self.rectangle?.firstMatch(in: text, range: range), match.range == range,
           let width = capture(match, 1), let height = capture(match, 3) {
            let widthUnit = capture(match, 2), heightUnit = capture(match, 4)
            let decimal = locale.decimalSeparator ?? "."
            func length(_ number: String, unit: String?) -> String {
                let localized = number.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: ".", with: decimal)
                return unit.map { "\(localized) \($0)" } ?? localized
            }
            self = .resize(width: length(width, unit: widthUnit ?? heightUnit), height: length(height, unit: heightUnit ?? widthUnit))
        } else if let match = Self.alignment?.firstMatch(in: text, range: range), match.range == range,
                  let direction = capture(match, 1), let kind = SketchConstraint.Kind(rawValue: direction) {
            self = .align(kind)
        } else { return nil }
    }
}

enum CommandArea: String, CaseIterable, Identifiable {
    case design = "Design", assemble = "Assemble", analyze = "Analyze", manufacture = "Manufacture", present = "Present"
    var id: Self { self }
    var title: String { rawValue }
    var symbol: String {
        switch self {
        case .design: "pencil.and.ruler"
        case .assemble: "cube.transparent"
        case .analyze: "ruler"
        case .manufacture: "wrench.and.screwdriver"
        case .present: "camera.aperture"
        }
    }
}

extension CommandSearch.Command {
    static let scriptStudio = Self.menu("Script Studio")
    static let conceptStudio = Self.menu("Concept Studio")
    static let scanStudio = Self.menu("Scan Studio")
    static let fieldFit = Self.menu("Field Fit")

    // The same action can be reached by an exercise, its menu name or a task.
    static let aliases = [
        "Script Studio": "python scripting recipe macro batch automate clearance per side",
        "Field Fit": "scan studio rim test gauge cap clearance bronica seating depth calipers",
        "Scan Studio": "scan mesh reverse engineer point cloud photogrammetry rebuild photos calibrate",
        "Photo References": "calibrate trace image reference photograph",
        "Concept Studio": "concepts alternatives variants compare designs rank galileo",
        "Compare Finishes": "appearance color colour material texture",
        "Verify Drawing": "drawing verification compare dimensions",
        "Design History": "compare revisions restore changes",
        "Engineering Toolbox": "calculator engineering tools",
        "Engineering Dashboard": "status design review",
        "MacCad Help Center": "help topics documentation shortcuts learn",
        "Example Gallery": "examples sample projects tutorials browse",
        "Settings": "preferences themes tabs mcp agents connections headless live preview",
        "Export for iPhone AR": "augmented reality phone quick look apple",
        "Export Interactive 3D": "html web browser",
        "Export GLB": "gltf mesh",
        "Linked Dimensions": "parameters relations linked parts",
        "Machine Loads": "machine simulation dynamics",
        "MacPoly Live Link": "sculpt return materials",
        "3D Sketch": "spatial curves",
        "Parameters": "dimensions formulas variables",
        "Place Fasteners": "screws bolts hardware",
        "Cinema Timeline": "animation movie camera",
        "Physics Playground": "gravity simulate dynamics",
        "Assembly Lens": "isolate section assembly",
        "Shape Study": "surface curves compare",
        "Design Checks": "verify requirements",
        "Part Library": "parts library reusable components",
        "My Workshop": "tools workspace"
    ]

    var area: CommandArea {
        switch self {
        case .addComponent, .moveComponent, .alignFaces, .alignCircularEdges, .moveBodies, .makeInstanceIndependent,
             .partLibrary, .insertReusablePart, .saveComponentToLibrary, .saveBodyToLibrary, .assemblyMotion, .moveJoint,
             .mechanism, .linkageStudy, .motionDesigner, .motionSequence, .motorDrive, .screwDrive, .synthesis,
             .connectedDrive, .rightAngleDrive, .compoundMotion, .flexibleComponents, .flexibleMotion,
             .frameDesigner, .drivePlayground, .modeling(.bodyInstance), .modeling(.fittedPart):
            return .assemble
        case .measure, .measureAngle, .measureFaceDistance, .measureEdgeDistance, .measureEdgeFaceDistance,
             .measureVertexFaceDistance, .measureVertexEdgeDistance, .measureSketchPointDistance, .measureCenterDistance,
             .measurePitchCircle, .measureWallThickness, .massProperties, .clearance, .zebraStripes, .draftAnalysis,
             .structural, .loadOptimization, .precisionInspection, .virtualProduction, .dependencyInspector, .section, .suspension,
             .driveEngineering, .acoustics: return .analyze
        case .drawing, .partsList, .printStudio, .manufacturingChecks, .digitalFactory, .robotCell, .constructionPlanner,
             .rolledSheet, .gussetPlate, .modeling(.sheetMetal), .saveOrExport: return .manufacture
        case .fit, .fitSelection, .studio, .imageExport, .blueprint, .savedViews, .focusMode, .tangentEdges,
             .explodedView, .playDrive, .playExplosion, .exportAnimation, .mechanicalScore: return .present
        case .menu(let name):
            switch name {
            case "Place Fasteners", "Linked Assemblies", "Assembly Lens", "Linked Dimensions", "Select Body",
                 "Isolate Selection", "Exit Isolation", "Hide All Bodies", "Show All Bodies": return .assemble
            case "Field Fit", "Verify Drawing", "Design Checks", "Engineering Review", "Engineering Toolbox",
                 "Engineering Dashboard", "Machine Loads", "Design History", "Shape Study", "Physics Playground",
                 "Inspect STL Reference": return .analyze
            case "Export STEP", "Export IGES", "Export STL or 3MF", "Build Book", "Export Sketch DXF", "My Workshop":
                return .manufacture
            case "Export for iPhone AR", "Export USDZ", "Export GLB", "Export Interactive 3D", "Cinema Timeline",
                 "Compare Finishes", "Experience", "MacPoly Live Link", "Show Exploded View", "Show Model Edges",
                 "Isometric", "Front", "Back", "Left", "Right", "Top", "Bottom": return .present
            default: return ModelLighting.allCases.contains { $0.title == name } ? .present : .design
            }
        default: return .design
        }
    }

    @MainActor var menuPath: String? {
        (NSApp.delegate as? Application)?.centerPath(title)
    }

    @MainActor static func unavailable(_ title: String, in doc: SceneDocument) -> String? {
        guard let app = NSApp.delegate as? Application, app.centerPath(title) != nil else { return "Open a document window" }
        guard !doc.editing else { return "Finish the current edit" }
        guard !app.centerAllows(title, in: doc) else { return nil }
        switch title {
        case "Place Fasteners": return "Create a part with holes"
        case "Linked Dimensions": return "Define parameters to link"
        case "Engineering Review", "Design Checks": return "Add a second part or design requirements"
        case "Isolate Selection": return "Select a visible part"
        case "Exit Isolation": return "Isolate a part first"
        case "Export Sketch DXF": return "Choose a finished sketch"
        case "Sketch Workspace", "Solid Workspace": return "Already active or unavailable"
        case "Cinema Timeline": return "Prepare an animation first"
        case "Show Exploded View": return "Save an exploded layout"
        default: return doc.entry == nil ? "Create or import a solid" : "Unavailable for the current selection"
        }
    }
}

struct CommandSearch: View {
    enum Command: Hashable {
        case menu(String)
        case modeling(ModelCommand.Kind)
        case drawing(SceneDocument.DrawingDestination)
        case sketchTool(SketchTools.Tool)
        case sketch, sketchPlane, faceSketch, engrave, pathSketch, midplaneSketch, angledSketch, edit, measure, measureAngle, measureFaceDistance, measureEdgeDistance, clearance, fit, fitSelection
        case measureEdgeFaceDistance, measureVertexFaceDistance, measureVertexEdgeDistance, measureSketchPointDistance
        case tangentEdges, projectEdge, sketchMirror, sketchMove, sketchRotate, sketchScale, sketchOutline, sketchFillet, sketchChamfer, featureMove, featureInsert
        case alignFaces, alignCircularEdges, moveBodies, addComponent, startNamedPart, moveComponent
        case thinExtrude, thinRevolve, symmetricRevolve, twoSidedRevolve, sketchPlaneHole, projectFaceBoundary, massProperties, measureCenterDistance, measurePitchCircle, measureWallThickness
        case frameDesigner, rolledSheet, gussetPlate, flexibleComponents, linkageStudy, motionDesigner, camDesigner, motionSequence, drivePlayground, constructionPlanner, connectedDrive, ornamentalGeometry, acoustics, flexibleMotion, mechanicalScore, roseEngine, writingMachine, synthesis, rightAngleDrive, driveEngineering, precisionInspection, virtualProduction, digitalFactory, robotCell, compoundMotion
        case vertexPlaneSketch, explodedView, assemblyMotion, mechanism, suspension, structural, loadOptimization, moveJoint, screwDrive, motorDrive, playDrive, playExplosion, exportAnimation
        case makeInstanceIndependent, insertReusablePart, partLibrary, saveBodyToLibrary, saveComponentToLibrary, partsList
        case savedViews, studio, zebraStripes, draftAnalysis, blueprint, section, focusMode, saveOrExport, imageExport(SceneDocument.ImageExportSubject)
        case productConfigurations, printStudio, manufacturingChecks, modelingWorkflows, dependencyInspector
        case sketchPattern, sketchCircularPattern, dimensionedRectangle, angledRectangle, resizeRectangle, dimensionedSlot, dimensionedKeyhole, dimensionedBelt, dimensionedArc, dimensionedArcSlot
        case dimensionedShaft, dimensionedKeyway, angledKeyway, dimensionedSplinedShaft, indexedSplinedShaft
        case regularPolygon, angledPolygon, roundedRectangle, angledRoundedRectangle, dogbonePocket, tBonePocket
        case sketchLocalRequest(SketchLocalRequest)

        private struct Spec {
            let title: String, keywords: String
            let prerequisite: @MainActor (SceneDocument) -> String?
            let run: @MainActor (SceneDocument) -> Void
            init(_ title: String, _ keywords: String, _ prerequisite: @escaping @MainActor (SceneDocument) -> String? = { _ in nil },
                 _ run: @escaping @MainActor (SceneDocument) -> Void) {
                self.title = title; self.keywords = keywords; self.prerequisite = prerequisite; self.run = run
            }
        }

        private static func modelingSpec(_ kind: ModelCommand.Kind) -> Spec {
            let solid = "Create or import a solid"
            let (keywords, missing): (String, String) = switch kind {
            case .hole: ("drill blind through countersink counterbore bolt circle grid angle layout sketch centers stacked stock", "Show a solid with a flat face")
            case .thread: ("tap tapped metric unc unf unified screw bolt shaft bore helix pitch internal external left hand relief", "Create or import a cylindrical bore or shaft")
            case .leadScrew: ("leadscrew acme trapezoidal threaded shaft power screw motion left hand starts", "Finish the current edit")
            case .spurGear: ("external internal ring gear annulus rim thickness involute cog pinion teeth module pressure angle profile shift undercut pitch diameter bore integral hub spoked web spokes spoked gear hardware phase tooth thinning backlash clearance helical gear helix angle face twist herringbone double helical straight bevel gear spiral bevel gear worm drive worm wheel differential", "Finish the current edit")
            case .gearRack: ("rack and pinion linear motion drive teeth module pitch pressure angle base thickness travel tooth thinning backlash clearance mounting extensions left right flat ends toothed length helical helix angle herringbone double helical tooth shift", "Finish the current edit")
            case .helicalCoil: ("spring helix spiral winding cylindrical conical cone tapered expanding narrowing solid round wire hollow tube pipe tubing wall thickness bore rectangular strip width flat ribbon square wire constant variable pitch progressive spacing turns fractional phase rise start end mean diameter right left hand", "Finish the current edit")
            case .matchingNut: ("nut acme trapezoidal lead screw threaded radial clearance", "Create a Lead Screw")
            case .sheetMetal: ("bend table edge flanges tray relief bracket channel unfold flat pattern blank K-factor DXF CSV SVG layout round punch keyhole mounting slot perforation", "Finish the current edit")
            case .fastenerBlank: ("insert bolt screw smooth socket head hex allen metric unc unf hardware seat circular edge rim counterbore", "Finish the current edit")
            case .cut: ("pocket rectangular circular pattern array grid angle through face taper tapered draft angle multiple bodies multi body target scope capture intersecting", "Finish a closed sketch and create a body")
            case .fillet: ("round roundover radius edge variable radius stations multiple radii taper blend", solid)
            case .chamfer: ("bevel edge two distances unequal asymmetric setback distance and angle slope", solid)
            case .boolean: ("join union cut subtract intersect intersection overlap common keep tool bodies", "Create or import two bodies")
            case .transform: ("translate move rotate body rotation pivot centroid center centre world point", solid)
            case .bodyScale: ("resize shrink enlarge solid imported STEP uniform factor pivot", solid)
            case .bodyPattern: ("rectangular grid angle rotated rows columns circular polar helical helix spiral axial step angle per step rise array duplicate repeat solid join connected tile", solid)
            case .pathPattern: ("curve driven body pattern along path connected curves chain route loop line arc circle cubic spline tangent equal spacing set pitch fixed pitch vary pitch variable pitch start pitch end pitch seam gap array copies repeat join reverse", "Create a body and a sketch with a line, arc, circle or spline")
            case .pointPattern: ("sketch driven pattern layout points circle arc centers duplicate solid array repeat copies join seed reference", "Create a body and a sketch with at least two points or centers")
            case .repeatFeature: ("pattern machining operation array linear grid angle circular repeat hole pocket boss extrude copies", "Create a supported Hole, Extrude Cut, or Extrude Join")
            case .bodyMirror: ("reflect opposite handed duplicate solid plane symmetric join half merge", solid)
            case .bodyInstance: ("linked component instance source copy associative repeat placement", solid)
            case .fittedPart: ("enclosure bracket sleeve fit clearance wall thickness linked source", solid)
            case .bodySplit: ("slice partition divide separate solid plane halves", solid)
            case .shell: ("hollow enclosure housing locating lip groove rim mounting bosses ribs pilot holes wall thickness floor cavity cap convex polygon prism thicken face sphere spherical dome freeform surface symmetric two sides inward outward", "Create or import a solid to shell")
            case .draft: ("taper mold mould casting neutral face pull", solid)
            case .loft: ("transition reducer eccentric offset polygon to circle rectangle regular convex trapezoid hexagon octagon rounded corner adapter taper profiles sections hollow duct join boss cut tapered pocket paired opposite spline guides rails", "Finish two sections on separate parallel planes")
            case .sweep: ("tube pipe routing tangent path hollow wall thickness side inward centered outward elbow return bend semicircle half turn major arc torus circle rectangle rounded corners convex polygon hexagon trapezoid duct spline closed loop gasket channel groove rib", "Finish a section sketch and a path sketch")
            case .extrude: ("raise protrusion thickness face taper tapered draft angle grid pattern join connected bodies bridge primary absorb capture intersecting", "Finish a closed sketch")
            case .revolve: ("turn spin lathe axis reference edge groove radial port rectangular circular pattern grid angle cut join multiple bodies connected bridge primary target scope capture intersecting", "Finish a profile sketch")
            }
            return Spec(kind.rawValue, keywords, { $0.canRequestModelTool(kind) ? nil : missing }) { $0.requestModelTool(kind) }
        }

        private static let toolKeywords: [SketchTools.Tool: String] = [
            .select: "cursor point", .point: "draw drill center construction location coordinate",
            .line: "draw segment", .rectangle: "draw box corners",
            .circle: "draw round center radius diameter", .slot: "draw capsule oblong centers width", .arc: "draw curve three points",
            .spline: "draw cubic Bezier control points", .trim: "remove span",
            .extend: "lengthen line arc endpoint close gap boundary",
            .translate: "drag move connected group rigid",
            .deform: "drag reshape orthogonal sketch corner stretch",
        ]

        private var spec: Spec {
            let needSolid: @MainActor (SceneDocument) -> String? = { $0.part.bodies.isEmpty ? "Create or import a solid" : nil }
            let needActive: @MainActor (SceneDocument) -> String? = { $0.part.active.isEmpty ? "Create or import a body" : nil }
            let needTool: @MainActor (SceneDocument) -> String? = { $0.canChooseSketchTool ? nil : "Finish the current sketch interaction" }
            let needPattern: @MainActor (SceneDocument) -> String? = { $0.canBeginSketchPattern ? nil : "Select whole source curves in Sketch Select" }
            let needNoSplit: @MainActor (SceneDocument) -> String? = { $0.viewportSection != nil || $0.blueprintSplit != nil ? "Close Section and Blueprint" : nil }
            let needStudio: @MainActor (SceneDocument) -> String? = { $0.canSwitchStudio ? nil : "Show a solid in the viewport" }
            return switch self {
            case .menu(let title):
                Spec(title, Self.aliases[title] ?? "", { Self.unavailable(title, in: $0) }) { $0.requestCenterRoute(title) }
            case .modeling(let kind): Self.modelingSpec(kind)
            case .sketchTool(let tool): Spec(tool.rawValue, Self.toolKeywords[tool]!, needTool) { $0.sketchTools.choose(tool) }
            case .sketch: Spec("New Sketch", "draw plane profile") { $0.beginSketch(plane: $0.sketchDatum) }
            case .sketchPlane: Spec("Pick Sketch Plane", "datum xy xz yz support") { $0.chooseSketchPlane() }
            case .faceSketch: Spec("Sketch on Face", "draw plane profile", { $0.canRequestFaceTool(.sketch) ? nil : "Show a solid with a flat face" }) { $0.requestFaceTool(.sketch) }
            case .engrave: Spec("Engrave Text", "lettering inscription label emboss", { $0.canRequestFaceTool(.engrave) ? nil : "Show a solid with a flat face" }) { $0.requestFaceTool(.engrave) }
            case .sketchPlaneHole: Spec("Hole from Sketch Plane", "drill projected center layout normal reverse blind through stock",
                { $0.canBeginSketchPlaneHole ? nil : "Create a solid and finish a sketch with a point, circle, or arc" }) { $0.beginSketchPlaneHole() }
            case .pathSketch: Spec("Sketch Normal to Path", "plane perpendicular tangent endpoint sweep circle spline", { $0.canChoosePathPlane ? nil : "Finish a sketch with a line, arc, or spline" }) { $0.choosePathPlane() }
            case .midplaneSketch: Spec("Sketch on Midplane", "construction halfway center centre between parallel faces symmetric", { $0.canChooseMidplane ? nil : "Create two planar faces" }) { $0.chooseMidplane() }
            case .angledSketch: Spec("Sketch at Angle", "construction plane angled hinge straight edge tilt rotate", { $0.canChooseAngledPlane ? nil : "Create a planar face with a straight edge" }) { $0.chooseAngledPlane() }
            case .vertexPlaneSketch: Spec("Sketch Through Three Vertices", "construction plane 3 point corner datum tilted", { $0.canChooseVertexPlane ? nil : "Create or import a solid with three vertices" }) { $0.chooseVertexPlane() }
            case .edit: Spec("Edit Feature", "change dimensions parameters history", {
                guard let selected = $0.selectedRecord else { return "Select a feature" }
                if case .importSTEP = selected.parameters { return "Choose an editable modeling feature" }
                return nil
            }) { $0.editSelected() }
            case .measure: Spec("Measure", "distance length area volume") { $0.measure() }
            case .measureAngle: Spec("Measure Angle", "degrees normals chamfer bevel planar faces straight edges", needSolid) { $0.measure(); $0.setMeasurementMode(.angle) }
            case .measureFaceDistance: Spec("Measure Face Distance", "minimum gap separation closest points", needSolid) { $0.measureFaceDistance() }
            case .measureEdgeDistance: Spec("Measure Edge Distance", "minimum edge gap clearance closest points trimmed straight curved arc", needSolid) { $0.measureEdgeDistance() }
            case .measureEdgeFaceDistance: Spec("Measure Edge to Face", "minimum gap from edge to surface face clearance closest points", needSolid) { $0.measureEdgeFaceDistance() }
            case .measureVertexFaceDistance: Spec("Measure Vertex to Face", "minimum gap from vertex point corner to surface face clearance closest points", needSolid) { $0.measureVertexFaceDistance() }
            case .measureVertexEdgeDistance: Spec("Measure Vertex to Edge", "minimum gap from vertex point corner to finite edge line arc clearance closest points", needSolid) { $0.measureVertexEdgeDistance() }
            case .measureCenterDistance: Spec("Measure Center Distance", "hole spacing pitch chord between centers centre to centre rim arc", needSolid) { $0.measureCenterDistance() }
            case .measureSketchPointDistance: Spec("Measure Sketch Points", "world distance between two points coordinate delta", { $0.canMeasureSketchPoints ? nil : "Show a solved sketch with points" }) { $0.measureSketchPointDistance() }
            case .measurePitchCircle: Spec("Measure Pitch Circle", "bolt circle diameter PCD fit hole pattern center circle rim inspect", needSolid) { $0.measurePitchCircle() }
            case .measureWallThickness: Spec("Measure Wall Thickness", "shell enclosure bore floor material thickness inspect map heatmap grid", needSolid) { $0.measureWallThickness() }
            case .massProperties: Spec("Mass Properties", "measure assembly visible bodies combined total mass center centre centroid gravity balance weight density saved material inertia surface area volume", needSolid) { $0.measureMassProperties() }
            case .clearance: Spec("Check Interference", "overlap collision clash clearance minimum gap", { $0.part.bodies.count >= 2 ? nil : "Create or import two bodies" }) { $0.measure(); $0.setMeasurementMode(.clearance) }
            case .fit: Spec("Fit All", "zoom view all") { $0.fit() }
            case .explodedView: Spec("Exploded View", "assembly separate bodies presentation grouping", { $0.part.bodies.isEmpty ? "Create or import a solid first" : nil }) { $0.beginExplodedView() }
            case .moveJoint: Spec("Move Joint", "interactive motion cycle drag hinge slider screw crank", { $0.hasMovableJoint ? needNoSplit($0) : "Save a movable joint or screw drive in Assembly Motion" }) { $0.beginMovingJoint() }
            case .playDrive: Spec("Play Drive", "motion animate animation motor run start playback", { $0.part.package.manifest.motorDrive != nil ? needNoSplit($0) : "Set up and save a Motor Drive first" }) { $0.playSavedDrive() }
            case .playExplosion: Spec("Play Exploded View", "motion animate animation explosion playback", { $0.part.package.manifest.explodedView == nil ? "Save an exploded layout first" : nil }) { $0.playSavedExplosion() }
            case .exportAnimation: Spec("Export Animation", "video mp4 movie turntable motion showreel storyboard", { $0.canExportMovie ? nil : "Show a solid without Section or Blueprint" }) { d in Task { @MainActor in d.chooseMovie() } }
            case .motorDrive: Spec("Motor Drive", "motion animate animation rpm gear mate pulley belt rack pinion playback", { $0.part.bodies.isEmpty ? "Create or import a solid first" : needNoSplit($0) }) { $0.beginMotor() }
            case .rolledSheet: Spec("Rolled Sheet", "cone cylinder duct frustum hopper develop sector sheet metal flat pattern") { $0.startRolledSheet() }
            case .gussetPlate: Spec("Gusset Plate", "truss brace frame weld reinforcement corner triangular plate dxf") { $0.startGussetPlate() }
            case .frameDesigner: Spec("Frame Designer", "skeleton truss miter beam member cut list") { $0.startFrameDesigner() }
            case .flexibleComponents: Spec("Flexible Components", "spring belt pulley cable membrane linen") { $0.flexibleOpen = true }
            case .linkageStudy: Spec("Linkage Study", "leonardo crank torque reactions dynamics sweep cam lift follower", { $0.canRunLinkage ? nil : "Define assembly constraints and close other edits" }) { $0.linkageOpen = true }
            case .motionDesigner: Spec("Motion Designer", "path trace six-bar four-bar crank slider trajectory") { $0.motionDesignerOpen = true }
            case .camDesigner: Spec("Cam Designer", "roller follower groove rise dwell pressure") { $0.camDesignerOpen = true }
            case .motionSequence: Spec("Motion Sequence", "timing dwell trace speed acceleration", { $0.canOpenCompound ? nil : "Open a rigged assembly in Model" }) { $0.openMotionSequence() }
            case .drivePlayground: Spec("Drive Playground", "crank spring contact cam ratchet clutch escapement", { $0.canOpenCompound ? nil : "Open a model with a saved motion rig" }) { $0.openDrivePlayground() }
            case .constructionPlanner: Spec("Construction Planner", "hardware assembly shaft spacer sleeve bearing fasteners") { $0.constructionPlannerOpen = true }
            case .writingMachine: Spec("Writing Machine", "ink calligraphy handwriting pen svg Scrivano") { $0.writingMachineOpen = true }
            case .acoustics: Spec("Mechanical Acoustics", "tune tine bell pitch material audition") { $0.acousticEditorOpen = true }
            case .flexibleMotion: Spec("Flexible Motion", "belt tensioner chain links spring bend") { $0.flexibleMotionOpen = true }
            case .mechanicalScore: Spec("Mechanical Score", "pins instrument pattern tune MIDI Bellagio") { $0.mechanicalScoreOpen = true }
            case .roseEngine: Spec("Rose Engine", "Fiorentina lathe rose engine engraving guilloche design compare dial stock") { $0.roseEngineOpen = true }
            case .ornamentalGeometry: Spec("Ornamental Geometry", "rosette guilloche relief pierced lace knurl") { $0.ornamentalGeometryOpen = true }
            case .connectedDrive: Spec("Connected Drive", "shaft backlash torque load efficiency", { $0.canOpenCompound ? nil : "Open a saved drive" }) { $0.openConnectedDrive() }
            case .synthesis: Spec("Synthesize Linkage", "inverse rocker stroke design crank") { $0.synthesisOpen = true }
            case .mechanism: Spec("Assembly Constraints", "closed loop linkage solver degree freedom spherical universal", needActive) { $0.mechanismOpen = true }
            case .rightAngleDrive: Spec("Right-Angle Drive", "bevel pair differential worm set spiral", { $0.part.package.manifest.features.isEmpty ? nil : "Open a blank part first" }) { $0.studyAfterCommandSearch = #selector(Application.rightAngleDrive) }
            case .driveEngineering: Spec("Drive Engineering", "torque power backlash bearing shaft preload loss optimization") { $0.studyAfterCommandSearch = #selector(Application.driveEngineering) }
            case .virtualProduction: Spec("Virtual Production", "yield monte carlo tolerances process capability batch variation spindle", needActive) { $0.studyAfterCommandSearch = #selector(Application.virtualProduction) }
            case .precisionInspection: Spec("Precision Inspection", "GD&T datum position tolerance cutter tool access setup", needActive) { $0.studyAfterCommandSearch = #selector(Application.precisionInspection) }
            case .digitalFactory: Spec("Digital Factory", "vettore manufacturing machining milling workholding jaws billet", { $0.canOpenFactory ? nil : "Open a solid in Model" }) { $0.openFactory() }
            case .robotCell: Spec("Robot Cell", "volta robotics IK inverse kinematics gripper conveyor routes hoses cables transfer", { $0.canOpenRobot ? nil : "Open an assembly in Model" }) { $0.openRobot() }
            case .compoundMotion: Spec("Compound Motion", "nautilus steer propeller pitch lathe toolroom machine controls torricelli handwheel", { $0.canOpenCompound ? nil : "Open a rigged assembly in Model" }) { $0.showMachineControls() }
            case .structural: Spec("Structural Study", "stress strain displacement safety factor yield FEA force", needActive) { $0.openStructuralStudy() }
            case .loadOptimization: Spec("Optimize Under Load", "structural mass weight deflection Pareto design study", { $0.canOptimizeLoads ? nil : "Create a body and a length parameter" }) { $0.openLoadOptimization() }
            case .suspension: Spec("Suspension Study", "steering wishbone toe camber caster bump steer damper rocker") { $0.openSuspension() }
            case .assemblyMotion: Spec("Assembly Motion", "joint mate fixed hinge slider helical cylindrical pin-slot planar ball lead drive travel interference", { $0.part.active.count >= 2 || !$0.assemblyMotionJoints.isEmpty || !$0.assemblyMotionScrewDrives.isEmpty ? nil : "Create or import two bodies" }) { $0.beginAssemblyMotion() }
            case .screwDrive: Spec("Screw Drive", "create edit lead screw match nut threaded joint assemble axial travel", { $0.canStartScrewDriveSearch ? nil : "Choose an available lead screw and matching nut" }) { $0.beginScrewDrive() }
            case .productConfigurations: Spec("Product Configurations", "parameter overrides save current capture recapture compare variant alternatives family table", { $0.documentParameters.isEmpty && $0.productConfigurations.isEmpty ? "Add document parameters" : nil }) { $0.beginProductConfigurations() }
            case .printStudio: Spec("Print Studio", "3d printer maker tools build plate fdm filament calibration 3mf supports make it fit print reliability printer fingerprint virtual prints", { $0.entry == nil ? "Create or import a solid" : nil }) { $0.printStudioOpen = true }
            case .manufacturingChecks: Spec("Manufacturing Checks", "fabrication fdm 3d printing cnc machining laser sheet cutting overhang tool fit clearance minimum wall", { $0.part.active.isEmpty ? "Create or import a solid" : nil }) { $0.beginManufacturingChecks() }
            case .fitSelection: Spec("Fit Selection", "zoom selected detail focus", { $0.canFitSelection ? nil : "Select a visible sketch, body, or subshape" }) { $0.fitSelection() }
            case .tangentEdges: Spec("Toggle Tangent Edges", "show hide smooth joins viewport") { $0.toggleTangentEdges() }
            case .projectEdge: Spec("Project Edge", "linked profile construction reference solid spline", { $0.canProjectSketchEdge ? nil : "Finish the current interaction and choose an earlier solid with a projectable edge" }) { $0.beginSketchProjection() }
            case .projectFaceBoundary: Spec("Project Face Boundary", "linked face profile solid outline holes openings reuse copy", { $0.canProjectSketchFaceBoundary ? nil : "Finish the current interaction and choose an earlier solid with a planar face" }) { $0.beginSketchProjection(faceBoundary: true) }
            case .sketchMirror: Spec("Mirror Sketch", "reflect duplicate copy linked symmetric geometry axis construction line", { $0.canBeginSketchMirror ? nil : "Select sketch geometry and use a line as the mirror axis" }) { $0.beginSketchMirror() }
            case .sketchMove: Spec("Move Sketch Curves", "translate reposition shift offset selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchMove() }
            case .sketchRotate: Spec("Rotate Sketch Curves", "turn spin angle pivot selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchRotation() }
            case .sketchScale: Spec("Scale Sketch Curves", "resize shrink enlarge uniform factor pivot selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchScale() }
            case .sketchPattern: Spec("Rectangular Sketch Pattern", "array repeat grid angle angled rotated rows columns signed spacing parallel selected profile curves", needPattern) { $0.beginSketchPattern() }
            case .sketchCircularPattern: Spec("Circular Sketch Pattern", "array repeat polar radial bolt sweep selected profile curves", needPattern) { $0.beginSketchCircularPattern() }
            case .sketchOutline: Spec("Offset Outline", "sketch profile contour inset outset inward outward wall rim", { $0.canBeginSketchOutline ? nil : "Draw a closed boundary in the sketch" }) { $0.beginSketchOutline() }
            case .sketchFillet: Spec("Sketch Fillet", "round radius corner tangent sketch profile", { $0.canBeginSketchFillet ? nil : "Finish the current interaction and draw two connected profile lines" }) { $0.beginSketchFillet() }
            case .sketchChamfer: Spec("Sketch Chamfer", "bevel straight corner setbacks equal two distances sketch profile", { $0.canBeginSketchChamfer ? nil : "Finish the current interaction and draw two connected profile lines" }) { $0.beginSketchChamfer() }
            case .dimensionedRectangle: Spec("Dimensioned Rectangle", "axis aligned centered rectangle centre box anchor width height precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedRectangle) }
            case .angledRectangle: Spec("Angled Rectangle", "dimensioned rotated inclined bearing oriented angle center centre anchor box width height precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.angledRectangle) }
            case .resizeRectangle: Spec("Resize Rectangle", "refine change existing rectangle width height dimensions box sketch", { $0.canBeginSketchRectangleResize ? nil : "Open a sketch with an editable rectangle" }) { $0.beginSketchRectangleResize() }
            case .sketchLocalRequest(.resize(let width, let height)):
                Spec("Preview Rectangle Resize", "", { $0.canBeginSketchRectangleResize ? nil : "Open a sketch with an editable rectangle" }) { $0.beginSketchRectangleResize(); $0.updateSketchRectangleResize(width: width, height: height) }
            case .sketchLocalRequest(.align(let kind)):
                Spec("Preview \(kind.title) Relation", "", { $0.sketchRelationChoices.contains(kind) ? nil : "Select editable lines that can accept this relation" }) { $0.beginSketchRelation(kind) }
            case .dimensionedSlot: Spec("Dimensioned Slot", "slotted hole obround capsule angle anchor center distance sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedSlot) }
            case .dimensionedKeyhole: Spec("Dimensioned Keyhole", "key hole mounting slot hanger screw head diameter neck width center distance precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedKeyhole) }
            case .dimensionedBelt: Spec("Dimensioned Belt Path", "belt drive pulley pulleys tangent wrap length center distance precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedBelt) }
            case .dimensionedArc: Spec("Dimensioned Arc", "parametric arc radius start angle sweep semicircle major arc bend guide rail path pattern precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedArc) }
            case .dimensionedArcSlot: Spec("Dimensioned Arc Slot", "curved slot circular radial slotted hole round ends center path radius width start angle sweep precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedArcSlot) }
            case .dimensionedShaft: Spec("Dimensioned D Shaft", "D-shaft D-shaped double-D double D shaft round bar opposing flats diameter bore hub motor precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedShaft) }
            case .dimensionedKeyway: Spec("Dimensioned Keyway", "keyed shaft keyseat key seat slot notch key way bore hub keyway width floor offset precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedKeyway) }
            case .angledKeyway: Spec("Angled Keyway", "rotated indexed key angle shaft keyseat bore hub orientation floor precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.angledKeyway) }
            case .dimensionedSplinedShaft: Spec("Dimensioned Splined Shaft", "straight sided straight-sided spline splines bore hub parallel flanks coupling teeth tooth width root tip radius precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedSplinedShaft) }
            case .indexedSplinedShaft: Spec("Indexed Splined Shaft", "rotated angled first tooth angle orientation phase spline bore coupling precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.indexedSplinedShaft) }
            case .regularPolygon: Spec("Regular Polygon", "hexagon triangle pentagon octagon precision sketch across flats diameter", needTool) { $0.sketchTools.openPrecisionInput(.regularPolygon) }
            case .angledPolygon: Spec("Vertex Angle Polygon", "rotated angled regular polygon first vertex orientation precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.angledPolygon) }
            case .roundedRectangle: Spec("Rounded Rectangle", "box enclosure panel housing round rectangle corner radius center anchor precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.roundedRectangle) }
            case .angledRoundedRectangle: Spec("Angled Rounded Rectangle", "rotated inclined oriented dimensioned angle bearing box corner radius center anchor width height precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.angledRoundedRectangle) }
            case .dogbonePocket: Spec("Dogbone Pocket", "dog bone rectangle corner relief cutter diameter end mill router mortise tab CNC precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dogbonePocket) }
            case .tBonePocket: Spec("T-Bone Pocket", "tbone t bone rectangle side corner relief cutter diameter end mill router mortise tab CNC precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.tBonePocket) }
            case .featureMove: Spec("Move Feature in History", "reorder timeline earlier later dependency", { $0.selectedRecord == nil ? "Select a feature" : $0.canMoveSelectedFeature ? nil : "The selected feature has no other positions allowed by its references" }) { $0.beginFeatureMove() }
            case .featureInsert: Spec("Insert Before…", "add feature earlier in history timeline rollback marker", { $0.selectedRecord == nil ? "Select a feature" : $0.canInsertBeforeSelectedFeature ? nil : "Choose where to insert a feature in history" }) { $0.beginFeatureInsertion() }
            case .makeInstanceIndependent: Spec("Make Independent", "detach linked body occurrence instance editable local history", { $0.canMakeInstanceIndependent ? nil : "Select a valid linked instance or its body" }) { $0.beginMakeInstanceIndependent() }
            case .insertReusablePart: Spec("Insert Reusable Part", "import native maccad file editable body package copy component", { $0.canInsertReusablePart ? nil : "Finish the active operation before inserting a part" }) { $0.requestNativeInsertionPicker() }
            case .partLibrary: Spec("Part Library", "browse saved reusable standard parts hardware catalog favorites recent components insert import export backup") { $0.requestPartLibrary(.browse) }
            case .modelingWorkflows: Spec("Modeling Workflows", "automation record macro adjustable repeat replay command plan") { $0.requestModelingWorkflows() }
            case .dependencyInspector: Spec("Dependency Inspector", "trace references upstream downstream inputs affected outputs", { $0.dependencySelection == nil ? "Finish a sketch or create a feature or parameter" : nil }) { $0.requestDependencyInspector() }
            case .saveBodyToLibrary: Spec("Save to Part Library", "save body to library capture reusable editable solid group component copy", { $0.canCaptureLibraryPart ? nil : "Create or import a solid body" }) { $0.requestPartLibrary(.captureBodies) }
            case .saveComponentToLibrary: Spec("Save Component to Part Library", "capture active named component reusable history sketches", { $0.libraryComponentCaptureChoice == nil ? "Activate a component with editable geometry" : nil }) { $0.requestPartLibrary(.captureComponent) }
            case .drawing(let kind):
                Spec(kind.rawValue, "pdf export drawings sheet plan print " + (kind == .shop ? "part dimensions" : "assembly"),
                     { kind.prerequisite(in: $0) }) { $0.requestDrawing(kind) }
            case .partsList: Spec("Parts List", "bill of materials BOM purchasing cut list order pricing quantity linked occurrences hidden bodies unit mass subtotal weight densities CSV", { $0.canShowPartsList ? nil : "Create or import a solid body" }) { $0.requestPartsList() }
            case .savedViews: Spec("Saved Views", "camera bookmark named position orbit zoom restore recall", { $0.canManageSavedCameraViews ? nil : "Finish the active command" }) { $0.requestSavedCameraViews() }
            case .blueprint: Spec("Blueprint", "views compare drawing lines toggle", { $0.canInspectViewport ? nil : "Return to the solid workspace" }) { $0.showBlueprint($0.effectiveStudioSettings != nil || $0.blueprintSplit == nil) }
            case .section: Spec("Section", "views cross section slice inspect cutaway toggle", { $0.canInspectViewport && ($0.viewportSection != nil || !$0.visibleGeometry.isEmpty) ? nil : "Show a solid in the viewport" }) { $0.showSection($0.viewportSection == nil) }
            case .focusMode: Spec("Focus Mode", "views hide show sidebar inspector fullscreen", { $0.canFocusViewport ? nil : "Finish editing and show a solid" }) { $0.focusMode.toggle() }
            case .studio: Spec("Photo Studio", "render lighting background finish exposure move to model", { $0.canSwitchStudio || $0.showsStudio ? nil : "Show a solid in the viewport" }) { $0.toggleStudio() }
            case .zebraStripes: Spec("Zebra Stripes", "photo studio inspect surface continuity seams reflections bands tangent curvature", needStudio) { $0.toggleStudioInspection(.zebra) }
            case .draftAnalysis: Spec("Draft Analysis", "photo studio inspect surface angle mold mould pull direction taper positive negative", needStudio) { $0.toggleStudioInspection(.draft) }
            case .saveOrExport: Spec("Save or Export", "editable file copy step stl png printing image library backup", { $0.canRequestSaveOrExport ? nil : "Finish the current operation" }) { $0.requestSaveOrExport() }
            case .imageExport(let subject): Spec(subject.menuTitle, "image picture screenshot presentation render", {
                guard !$0.canExportImage(subject) else { return nil }
                return switch subject {
                case .viewport: "Show a solid in the viewport"
                case .selectedPart: "Select one solid"
                case .sketch: "Choose a solved sketch"
                case .studio: "Open Photo Studio"
                }
            }) { $0.requestImageExport(subject) }
            case .alignFaces: Spec("Align Faces", "position move rotate mating planar faces contact gap centroids", { $0.canBeginAlignment(.faces) ? nil : "Create two active bodies with planar faces" }) { $0.beginAlignment(.faces) }
            case .alignCircularEdges: Spec("Align Circular Edges", "position move rotate coaxial axis shaft bore hole rim concentric center offset twist", { $0.canBeginAlignment(.circularEdges) ? nil : "Create two active bodies with circular edges" }) { $0.beginAlignment(.circularEdges) }
            case .moveBodies: Spec("Move Bodies", "translate rotate rigid group solids shared pivot placement", { $0.canBeginBodyGroupMove ? nil : "Finish the active edit and show at least two independently movable bodies" }) { $0.requestBodyGroupMove() }
            case .addComponent: Spec("Add Component", "create new part component assembly group", { $0.canManageComponents ? nil : "Finish the active edit" }) { $0.requestComponentCreation() }
            case .startNamedPart: Spec("Start Named Part", "new part draw first shape sketch plane component", { $0.canStartNamedPart ? nil : "Finish the current operation or free a component slot" }) { $0.requestNamedPartCreation() }
            case .moveComponent: Spec("Move Component", "place position rotate translate world axes component placement", { $0.canBeginComponentPlacement($0.activeComponentID) ? nil : "Activate a component with a movable solid in Solid view" }) { $0.requestComponentPlacement() }
            case .thinExtrude: Spec("Thin Extrude", "thin wall rib open path sketch profile thickness extrusion one sided inside outside left right", { $0.canBegin(.extrude) ? nil : "Finish a sketch to use as the wall path" }) { $0.beginThinExtrude() }
            case .thinRevolve: Spec("Thin Revolve", "thin wall open closed path circle sketch thickness turn spin lathe axis hollow revolution one sided inside outside left right", { $0.canBegin(.revolve) ? nil : "Finish a sketch to use as the wall path" }) { $0.beginThinRevolve() }
            case .symmetricRevolve: Spec("Symmetric Revolve", "centered centred both sides directions total angle half turn axis spin sweep", { $0.canBegin(.revolve) ? nil : "Finish a profile sketch" }) { $0.beginSymmetricRevolve() }
            case .twoSidedRevolve: Spec("Two Sides Revolve", "two sided asymmetric unequal independent forward reverse angles both directions axis lathe sweep", { $0.canBegin(.revolve) ? nil : "Finish a profile sketch" }) { $0.beginTwoSidedRevolve() }
            }
        }

        var symbol: String {
            switch self {
            case .sketchTool(let tool): tool.icon
            case .modeling(.extrude), .thinExtrude: "cube"
            case .modeling(.cut), .modeling(.bodySplit): "scissors"
            case .modeling(.hole), .sketchPlaneHole, .measurePitchCircle: "circle.dotted.circle"
            case .modeling(.fillet), .sketchFillet, .roundedRectangle, .angledRoundedRectangle: "rectangle.roundedtop"
            case .dogbonePocket, .tBonePocket: "rectangle.dashed"
            case .modeling(.chamfer), .sketchChamfer: "triangle"
            case .modeling(.revolve), .thinRevolve, .symmetricRevolve, .twoSidedRevolve, .sketchRotate: "arrow.trianglehead.clockwise.rotate.90"
            case .modeling(.thread), .modeling(.leadScrew), .screwDrive: "cylinder"
            case .modeling(.spurGear): "gearshape"
            case .modeling(.gearRack): "arrow.left.and.right"
            case .modeling(.helicalCoil): "tornado"
            case .modeling(.bodyPattern), .modeling(.repeatFeature), .sketchPattern: "square.grid.3x3"
            case .modeling(.pathPattern), .dimensionedArc: "point.topleft.down.to.point.bottomright.curvepath"
            case .modeling(.pointPattern): "circle.grid.3x3"
            case .modeling(.bodyMirror), .sketchMirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"
            case .menu("Field Fit"), .menu("Scan Studio"): "viewfinder"
            case .menu("Script Studio"): "chevron.left.forwardslash.chevron.right"
            case .menu("Concept Studio"), .menu("Example Gallery"): "square.grid.2x2"
            case .menu("MacCad Help Center"): "questionmark.circle"
            case .menu("Settings"): "gearshape"
            case .menu: area.symbol
            case .modeling, .addComponent, .insertReusablePart: "cube.transparent"
            case .studio: "camera.aperture"
            case .zebraStripes: "rectangle.split.3x1"
            case .draftAnalysis: "angle"
            case .savedViews: "bookmark"
            case .blueprint: "rectangle.split.2x1"
            case .section: "square.split.diagonal"
            case .focusMode: "arrow.up.left.and.arrow.down.right"
            case .explodedView: "square.3.layers.3d"
            case .drawing: "doc.richtext"
            case .faceSketch: "square.and.pencil"
            case .engrave: "textformat"
            case .imageExport: "photo"
            case .saveOrExport: "square.and.arrow.up"
            case .moveJoint: "hand.draw"
            case .rolledSheet: "cone"
            case .gussetPlate: "triangle"
            case .frameDesigner: "square.split.diagonal.2x2"
            case .flexibleComponents: "waveform.path"
            case .linkageStudy: "waveform.path.ecg"
            case .motionDesigner: "point.topleft.down.to.point.bottomright.curvepath"
            case .camDesigner: "gearshape"
            case .motionSequence: "timeline.selection"
            case .drivePlayground: "hand.draw"
            case .constructionPlanner: "wrench.and.screwdriver"
            case .writingMachine: "pencil.and.scribble"
            case .acoustics: "waveform"
            case .flexibleMotion: "link"
            case .mechanicalScore: "music.note.list"
            case .roseEngine: "dial.medium"
            case .ornamentalGeometry: "seal"
            case .connectedDrive: "gearshape.2"
            case .synthesis: "compass.drawing"
            case .mechanism: "point.3.connected.trianglepath.dotted"
            case .rightAngleDrive, .assemblyMotion: "gearshape.2"
            case .driveEngineering, .suspension: "chart.xyaxis.line"
            case .virtualProduction: "chart.bar.xaxis"
            case .precisionInspection: "scope"
            case .structural: "arrow.down.to.line.compact"
            case .loadOptimization: "chart.dots.scatter"
            case .digitalFactory, .robotCell, .compoundMotion, .motorDrive, .playDrive, .playExplosion: "play.circle"
            case .exportAnimation: "film"
            case .productConfigurations: "slider.horizontal.3"
            case .fit, .fitSelection: "viewfinder"
            case .measure, .measureAngle, .measureFaceDistance, .measureEdgeDistance, .clearance,
                 .measureEdgeFaceDistance, .measureVertexFaceDistance, .measureVertexEdgeDistance,
                 .measureSketchPointDistance, .measureCenterDistance, .measureWallThickness: "ruler"
            case .partLibrary, .saveBodyToLibrary, .saveComponentToLibrary: "books.vertical"
            case .printStudio: "printer.fill"
            case .manufacturingChecks: "checklist"
            case .moveBodies, .moveComponent, .sketchMove: "move.3d"
            default: "pencil.and.outline"
            }
        }

        @MainActor func hint(in document: SceneDocument) -> String? {
            switch self {
            case .menu: menuPath
            case .modeling(.hole) where !document.faceToolReady(.hole),
                 .faceSketch where !document.faceToolReady(.sketch),
                 .engrave where !document.faceToolReady(.engrave): "Pick a flat face next"
            case .drawing(.shop): "Single part · PDF"
            case .drawing(.assembly): "Multiple parts · PDF"
            case .drawing(.exploded): "Exploded layout · PDF"
            case .motionDesigner: "Design a path"
            case .flexibleMotion: "Bend a flexible part"
            case .assemblyMotion: "Move a joint"
            case .compoundMotion: "Run a mechanism"
            case .motorDrive: "Set up a motor"
            case .exportAnimation: "Save a movie"
            case .saveOrExport: "CAD, mesh, drawing or image"
            case .modeling(let kind): ModificationGroup.allCases.first { $0.commands.contains(kind) }?.rawValue
            default: nil
            }
        }

        var title: String { spec.title }
        var keywords: String { spec.keywords }
        @MainActor func prerequisite(in document: SceneDocument) -> String? { spec.prerequisite(document) }

        private func insertionTitle(_ title: String) -> String? {
            switch self {
            case .sketchFillet: "Fillet"
            case .sketchChamfer: "Chamfer"
            case .sketch: "Sketch"
            case .modeling, .sketchTool(.point), .sketchTool(.line), .sketchTool(.rectangle), .sketchTool(.circle),
                 .sketchTool(.arc), .sketchTool(.spline), .dimensionedRectangle, .angledRectangle, .dimensionedSlot, .dimensionedKeyhole, .dimensionedBelt, .dimensionedArc, .dimensionedArcSlot,
                 .dimensionedShaft, .dimensionedKeyway, .angledKeyway, .dimensionedSplinedShaft, .indexedSplinedShaft,
                 .regularPolygon, .angledPolygon, .roundedRectangle, .angledRoundedRectangle, .dogbonePocket, .tBonePocket,
                 .sketchPattern, .sketchCircularPattern,
                 .sketchOutline, .thinExtrude, .thinRevolve, .symmetricRevolve, .twoSidedRevolve: title
            default: nil
            }
        }

        struct SearchResults {
            struct Row { let command: Command; let prerequisite: String? }
            let rows: [Row]; let defaultCommand: Command?
            var enabled: [Command] { rows.compactMap { $0.prerequisite == nil ? $0.command : nil } }
        }

        @MainActor static func matching(_ query: String, in document: SceneDocument) -> [Self] {
            search(query, in: document).rows.map(\.command)
        }

        @MainActor static func search(_ query: String, in document: SceneDocument, area: CommandArea? = nil) -> SearchResults {
            let entries: [Self]
            if document.showsSketchCanvas {
                if let request = SketchLocalRequest(query) {
                    let command = Self.sketchLocalRequest(request)
                    let prerequisite = command.prerequisite(in: document)
                    return .init(rows: [.init(command: command, prerequisite: prerequisite)],
                                 defaultCommand: prerequisite == nil ? command : nil)
                }
                entries = SketchTools.Tool.allCases.map(Self.sketchTool) + [
                    .sketchMove, .sketchRotate, .sketchScale, .sketchPattern, .sketchCircularPattern, .sketchFillet, .sketchChamfer,
                    .sketchMirror, .sketchOutline, .projectEdge, .projectFaceBoundary,
                    .dimensionedRectangle, .angledRectangle, .resizeRectangle, .dimensionedSlot, .dimensionedKeyhole, .dimensionedBelt, .dimensionedArc, .dimensionedArcSlot,
                    .dimensionedShaft, .dimensionedKeyway, .angledKeyway, .dimensionedSplinedShaft, .indexedSplinedShaft,
                    .regularPolygon, .angledPolygon, .roundedRectangle, .angledRoundedRectangle, .dogbonePocket, .tBonePocket,
                    .imageExport(.sketch), .dependencyInspector
                ]
            } else if document.canStartFeature {
                let historyAndInspection: [Self] = document.featureInsertion == nil
                    ? [.edit, .featureMove, .featureInsert, .moveBodies, .startNamedPart, .addComponent, .moveComponent, .makeInstanceIndependent,
                       .insertReusablePart, .partLibrary, .saveBodyToLibrary, .saveComponentToLibrary, .partsList, .measure,
                       .measureAngle, .measureFaceDistance, .measureEdgeDistance,
                       .measureEdgeFaceDistance, .measureVertexFaceDistance, .measureVertexEdgeDistance,
                       .measureCenterDistance, .measureSketchPointDistance, .measurePitchCircle, .measureWallThickness, .massProperties, .clearance, .playDrive, .playExplosion, .explodedView,
                       .frameDesigner, .rolledSheet, .gussetPlate, .flexibleComponents, .linkageStudy, .motionDesigner, .camDesigner, .motionSequence, .drivePlayground, .constructionPlanner, .connectedDrive, .ornamentalGeometry, .acoustics, .flexibleMotion, .mechanicalScore, .roseEngine, .writingMachine, .synthesis, .rightAngleDrive, .driveEngineering, .precisionInspection, .virtualProduction, .digitalFactory, .robotCell, .compoundMotion,
                       .assemblyMotion, .mechanism, .suspension, .structural, .loadOptimization, .moveJoint, .screwDrive, .motorDrive, .exportAnimation, .productConfigurations, .printStudio, .manufacturingChecks, .modelingWorkflows, .dependencyInspector,
                       .savedViews, .studio, .zebraStripes, .draftAnalysis, .blueprint, .section, .focusMode,
                       .saveOrExport, .drawing(.shop), .drawing(.assembly), .drawing(.exploded), .imageExport(.viewport), .imageExport(.selectedPart), .imageExport(.sketch), .imageExport(.studio)] : []
                var commands: [Self] = [.sketch, .sketchPlane, .faceSketch, .engrave, .pathSketch, .midplaneSketch, .angledSketch, .vertexPlaneSketch]
                    + ModelCommand.Kind.allCases.map(Self.modeling) + historyAndInspection
                    + [.thinExtrude, .thinRevolve, .symmetricRevolve, .twoSidedRevolve, .sketchPlaneHole, .alignFaces, .alignCircularEdges, .fit, .fitSelection, .tangentEdges]
                if document.featureInsertion == nil, let app = NSApp.delegate as? Application {
                    let native = Set(commands.map(\.title))
                    commands += app.centerTitles.filter { !native.contains($0) }.map(Self.menu)
                }
                entries = commands
            } else { return .init(rows: [], defaultCommand: nil) }
            let words = query.split(whereSeparator: \.isWhitespace)
            let titleQuery = words.joined(separator: " ")
            let insertionWords = words.count > 1 && ["add", "new"].contains(words[0].lowercased()) ? words.dropFirst() : []
            let insertedTitle = insertionWords.joined(separator: " ")
            // Keep partial searches flexible. A named drawing tool should only
            // find related words at their start (Circle vs. semicircle, Line vs. spline).
            let toolName = (insertionWords.isEmpty ? titleQuery : insertedTitle).lowercased()
            let exactTool = document.showsSketchCanvas && SketchTools.Tool.allCases.contains {
                $0.rawValue.lowercased() == toolName
            }
            // For a named studio, avoid incidental substrings such as "inscription".
            let studioName = !toolName.isEmpty && entries.contains { command in
                if case .menu(let name) = command { return name.lowercased() == toolName + " studio" }
                return false
            }
            let matches = entries.enumerated().compactMap { index, command -> (row: SearchResults.Row, order: (Int, Int, Int, Int))? in
                guard area == nil || area == command.area else { return nil }
                let spec = command.spec
                let text = "\(spec.title) \(spec.keywords)"
                let insertionTitle = insertionWords.isEmpty ? nil : command.insertionTitle(spec.title)
                let terms = insertionTitle == nil ? words[...] : insertionWords
                let isExactTitle = spec.title.localizedCaseInsensitiveCompare(titleQuery) == .orderedSame
                let isExactInsertion = insertionTitle?.localizedCaseInsensitiveCompare(insertedTitle) == .orderedSame
                guard isExactInsertion || terms.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { return nil }
                if (exactTool || studioName) && !isExactTitle && !isExactInsertion {
                    let tokens = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                    guard tokens.contains(where: { $0.hasPrefix(toolName) }) else { return nil }
                }
                let titleMatch = terms.allSatisfy { spec.title.localizedCaseInsensitiveContains($0) }
                let group = isExactTitle ? 0 : isExactInsertion ? 1 : 2
                let row = SearchResults.Row(command: command, prerequisite: spec.prerequisite(document))
                return (row, (group, row.prerequisite == nil ? 0 : 1, titleMatch ? 0 : 1, index))
            }.sorted { $0.order < $1.order }
            var rows = matches.map(\.row)
            if words.isEmpty {
                let recent = document.recentCommands.compactMap { command in
                    rows.first { $0.command == command && $0.prerequisite == nil }
                }
                let next = !document.showsSketchCanvas && document.featureInsertion == nil
                    ? document.workspaceSuggestions : []
                let suggested = next.compactMap { suggestion in
                    rows.first { $0.command == suggestion && $0.prerequisite == nil && !document.recentCommands.contains(suggestion) }
                }
                let pinned = Set((recent + suggested).map(\.command))
                rows = recent + suggested + rows.filter { !pinned.contains($0.command) }
            }
            // An exact unavailable command needs a prerequisite, not a different command on Return.
            let defaultCommand = !words.isEmpty && matches.first?.row.prerequisite == nil ? rows.first?.command : nil
            return .init(rows: rows, defaultCommand: defaultCommand)
        }

        @MainActor func run(in document: SceneDocument) {
            let spec = self.spec
            guard spec.prerequisite(document) == nil else { return }
            // Never retain free-form dimension entry or a one-off sketch instruction.
            if case .sketchLocalRequest = self {} else {
                document.recentCommands = [self] + document.recentCommands.filter { $0 != self }.prefix(4)
            }
            if case .menu = self { spec.run(document); return }
            if [.saveOrExport, .addComponent, .startNamedPart, .moveComponent, .dependencyInspector].contains(self) {
                spec.run(document); document.commandSearch = false; return
            }
            if self == .engrave && document.commandSearch && document.faceToolReady(.engrave) {
                document.engraveAfterSearch = true
                document.commandSearch = false
                return
            }
            document.commandSearch = false; spec.run(document)
        }
    }

    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var area: CommandArea?
    @State private var query = ""

    init(document: SceneDocument) {
        self.document = document
        _area = State(initialValue: document.showsSketchCanvas ? nil : document.commandArea)
    }

    private var areaBar: some View {
        HStack(spacing: 4) {
            ForEach([nil] + CommandArea.allCases.map(Optional.some), id: \.self) { item in
                Button {
                    area = item
                    selection = nil
                    searchFocused = true
                } label: {
                    Text(item?.title ?? "All")
                        .font(.callout.weight(area == item ? .semibold : .regular))
                        .foregroundStyle(area == item ? style.linear : style.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(area == item ? style.linear.opacity(0.15) : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(area == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, 7)
    }
    @State private var selection: Command?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = Command.search(query, in: document, area: area)
        let selected = results.enabled.first { $0 == selection } ?? results.defaultCommand
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(style.linear)
                TextField(document.showsSketchCanvas ? "Find a sketch tool" : "Find a command or describe a task", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($searchFocused).onSubmit {
                        selected?.run(in: document)
                    }
                    .onKeyPress(.upArrow) { move(-1, from: selected, among: results.enabled); return .handled }
                    .onKeyPress(.downArrow) { move(1, from: selected, among: results.enabled); return .handled }
                if !query.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { query = ""; searchFocused = true }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(style.secondary)
                }
                Button("Cancel") { document.commandSearch = false }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            if !document.showsSketchCanvas && document.featureInsertion == nil {
                areaBar
                Divider()
            } else if query.isEmpty {
                HStack(spacing: 8) {
                    Text("Try").font(.callout).foregroundStyle(style.secondary)
                    ForEach(document.showsSketchCanvas ? ["Circle", "Slot", "Mirror", "Pattern"] :
                                ["Gear", "Measure", "Motion", "Drawing", "Export"], id: \.self) { term in
                        Button(term) { query = term; searchFocused = true }
                    }
                    Spacer()
                }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 9)
                Divider()
            }
            ScrollViewReader { scroll in
                ScrollView {
                    if results.rows.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(style.linear)
                            Text("No matching commands").font(.headline)
                            Text(document.showsSketchCanvas ? "Try Line, Circle or Rectangle." : "Try Sketch, Extrude or Measure.")
                                .foregroundStyle(style.secondary)
                            if area != nil {
                                Button("Search All Areas") { area = nil; searchFocused = true }
                            } else if !document.editing {
                                Button("Search Help") {
                                    document.helpSearchAfterCenter = query
                                    document.requestCenterRoute("MacCad Help Center")
                                }
                            }
                            Button("Show All Commands") { area = nil; query = ""; searchFocused = true }
                        }.frame(maxWidth: .infinity).padding(.top, 66)
                    } else {
                        LazyVStack(spacing: 3) {
                            ForEach(results.rows, id: \.command) { row in
                                let command = row.command
                                Button { command.run(in: document) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: command.symbol).frame(width: 20)
                                            .foregroundStyle(row.prerequisite == nil ? style.linear : .secondary)
                                            .accessibilityHidden(true)
                                        Text(command.title)
                                        if query.isEmpty, row.prerequisite == nil, document.recentCommands.contains(command) {
                                            Text("Recent").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if let prerequisite = row.prerequisite {
                                            Text(prerequisite).font(.callout).foregroundStyle(.primary)
                                                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                                        } else if let hint = command.hint(in: document) ?? command.menuPath {
                                            Text(hint).font(.callout).foregroundStyle(style.secondary)
                                        }
                                        if selected == command {
                                            Image(systemName: "return").font(.caption).foregroundStyle(style.linear)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .padding(.vertical, 7).padding(.horizontal, 9)
                                    .background(selected == command ? style.linear.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(row.prerequisite != nil)
                                .accessibilityAddTraits(selected == command ? .isSelected : []).id(command)
                            }
                        }.padding(8)
                    }
                }
                .onChange(of: selected) { _, command in if let command { scroll.scrollTo(command) } }
                .onChange(of: area) { _, _ in if let first = results.rows.first { scroll.scrollTo(first.command, anchor: .top) } }
            }
            Divider()
            HStack {
                Text("↑ ↓  Navigate")
                if selected != nil { Text("↩  Run").foregroundStyle(style.linear) }
                else if !results.rows.isEmpty && !query.isEmpty && results.rows.first?.prerequisite != nil {
                    Text("Choose an available command").foregroundStyle(style.count)
                }
                Spacer()
                if !document.editing, !query.isEmpty, let name = selected?.title ?? results.rows.first?.command.title {
                    Button("Help", systemImage: "questionmark.circle") {
                        document.helpSearchAfterCenter = name
                        document.requestCenterRoute("MacCad Help Center")
                    }.buttonStyle(.plain).help("Search Help for " + name)
                }
                Text("Esc  Close")
            }.font(.callout).foregroundStyle(style.secondary).padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 554, height: 424)
        .drawingWindowBackground(style)
        .defaultFocus($searchFocused, true)
        .onChange(of: query) { _, _ in selection = nil }
    }

    private func move(_ offset: Int, from selected: Command?, among enabled: [Command]) {
        guard !enabled.isEmpty else { return }
        guard let current = selected.flatMap({ enabled.firstIndex(of: $0) }) else {
            selection = offset > 0 ? enabled.first : enabled.last; return
        }
        selection = enabled[min(enabled.count - 1, max(0, current + offset))]
    }
}
