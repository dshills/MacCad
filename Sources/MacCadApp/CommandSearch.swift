import MacCadCore
import SwiftUI

struct CommandSearch: View {
    enum Command: Hashable {
        case modeling(ModelCommand.Kind)
        case sketchTool(SketchTools.Tool)
        case sketch, sketchPlane, faceSketch, pathSketch, midplaneSketch, angledSketch, edit, measure, measureAngle, measureFaceDistance, measureEdgeDistance, clearance, fit, fitSelection
        case measureEdgeFaceDistance, measureVertexFaceDistance, measureVertexEdgeDistance
        case tangentEdges, projectEdge, sketchMirror, sketchMove, sketchRotate, sketchScale, sketchOutline, sketchFillet, sketchChamfer, featureMove, featureInsert
        case alignFaces, alignCircularEdges
        case thinExtrude, projectFaceBoundary, massProperties, measureCenterDistance, measurePitchCircle, measureWallThickness
        case vertexPlaneSketch
        case sketchPattern, sketchCircularPattern, dimensionedRectangle, dimensionedSlot, regularPolygon, roundedRectangle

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
            case .hole: ("drill blind through countersink counterbore bolt circle layout sketch centers", "Select one planar face")
            case .thread: ("tap tapped metric screw bolt shaft bore helix threaded pitch internal external", "Create or import a cylindrical bore or shaft")
            case .cut: ("pocket rectangular circular pattern array through face taper tapered draft angle", "Finish a closed sketch and create a body")
            case .fillet: ("round roundover radius edge variable radius taper blend", solid)
            case .chamfer: ("bevel edge two distances unequal asymmetric setback distance and angle slope", solid)
            case .boolean: ("join union cut subtract intersect intersection overlap common keep tool bodies", "Create or import two bodies")
            case .transform: ("translate move rotate body rotation pivot centroid center centre world point", solid)
            case .bodyScale: ("resize shrink enlarge solid imported STEP uniform factor pivot", solid)
            case .bodyPattern: ("rectangular circular polar array duplicate repeat solid join connected tile", solid)
            case .bodyMirror: ("reflect opposite handed duplicate solid plane symmetric join half merge", solid)
            case .bodySplit: ("slice partition divide separate solid plane halves", solid)
            case .shell: ("hollow enclosure housing wall thickness floor cavity cap", "Create or import a solid with a planar face")
            case .draft: ("taper mold mould casting neutral face pull", solid)
            case .loft: ("transition reducer eccentric offset circle rectangle rounded corner adapter taper profiles sections hollow duct join boss cut tapered pocket", "Finish two sections on separate parallel planes")
            case .sweep: ("tube pipe routing tangent path hollow elbow torus circle rectangle rounded corners duct spline closed loop gasket channel groove rib", "Finish a section sketch and a path sketch")
            case .extrude: ("raise protrusion thickness face taper tapered draft angle", "Finish a closed sketch")
            case .revolve: ("turn spin lathe axis reference edge groove radial port rectangular circular pattern", "Finish a profile sketch")
            }
            return Spec(kind.rawValue, keywords, { $0.canBegin(kind) ? nil : missing }) { $0.beginCommand(kind) }
        }

        private static let toolKeywords: [SketchTools.Tool: String] = [
            .select: "cursor point", .line: "draw segment", .rectangle: "draw box corners",
            .circle: "draw round center radius", .arc: "draw curve three points",
            .spline: "draw cubic Bezier control points", .trim: "remove span",
            .extend: "lengthen line arc endpoint close gap boundary",
        ]

        private var spec: Spec {
            let needSolid: @MainActor (SceneDocument) -> String? = { $0.part.bodies.isEmpty ? "Create or import a solid" : nil }
            let needTool: @MainActor (SceneDocument) -> String? = { $0.canChooseSketchTool ? nil : "Finish the current sketch interaction" }
            let needPattern: @MainActor (SceneDocument) -> String? = { $0.canBeginSketchPattern ? nil : "Select whole source curves in Sketch Select" }
            return switch self {
            case .modeling(let kind): Self.modelingSpec(kind)
            case .sketchTool(let tool): Spec(tool.rawValue, Self.toolKeywords[tool]!, needTool) { $0.sketchTools.choose(tool) }
            case .sketch: Spec("New Sketch", "draw plane profile") { $0.beginSketch(plane: $0.sketchDatum) }
            case .sketchPlane: Spec("Pick Sketch Plane", "datum xy xz yz support") { $0.chooseSketchPlane() }
            case .faceSketch: Spec("Sketch on Face", "draw plane profile", { $0.canSketchOnFace ? nil : "Select one planar face" }) { $0.beginSketch(onFace: true) }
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
            case .measurePitchCircle: Spec("Measure Pitch Circle", "bolt circle diameter PCD fit hole pattern center circle rim inspect", needSolid) { $0.measurePitchCircle() }
            case .measureWallThickness: Spec("Measure Wall Thickness", "shell enclosure bore floor material thickness inspect", needSolid) { $0.measureWallThickness() }
            case .massProperties: Spec("Mass Properties", "measure center centre centroid gravity balance weight density inertia surface area volume", needSolid) { $0.measureMassProperties() }
            case .clearance: Spec("Check Interference", "overlap collision clash clearance minimum gap", { $0.part.bodies.count >= 2 ? nil : "Create or import two bodies" }) { $0.measure(); $0.setMeasurementMode(.clearance) }
            case .fit: Spec("Fit All", "zoom view all") { $0.fit() }
            case .fitSelection: Spec("Fit Selection", "zoom selected detail focus", { $0.canFitSelection ? nil : "Select a visible sketch, body, or subshape" }) { $0.fitSelection() }
            case .tangentEdges: Spec("Toggle Tangent Edges", "show hide smooth joins viewport") { $0.toggleTangentEdges() }
            case .projectEdge: Spec("Project Edge", "linked profile construction reference solid spline", { $0.canProjectSketchEdge ? nil : "Finish the current interaction and choose an earlier solid with a projectable edge" }) { $0.beginSketchProjection() }
            case .projectFaceBoundary: Spec("Project Face Boundary", "linked face profile solid outline holes openings reuse copy", { $0.canProjectSketchFaceBoundary ? nil : "Finish the current interaction and choose an earlier solid with a planar face" }) { $0.beginSketchProjection(faceBoundary: true) }
            case .sketchMirror: Spec("Mirror Sketch", "reflect duplicate copy linked symmetric geometry axis construction line", { $0.canBeginSketchMirror ? nil : "Select sketch geometry and use a line as the mirror axis" }) { $0.beginSketchMirror() }
            case .sketchMove: Spec("Move Sketch Curves", "translate reposition shift offset selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchMove() }
            case .sketchRotate: Spec("Rotate Sketch Curves", "turn spin angle pivot selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchRotation() }
            case .sketchScale: Spec("Scale Sketch Curves", "resize shrink enlarge uniform factor pivot selected profile geometry", { $0.canBeginSketchMove ? nil : "Select whole curves in Sketch Select" }) { $0.beginSketchScale() }
            case .sketchPattern: Spec("Rectangular Sketch Pattern", "array repeat grid rows columns selected profile curves", needPattern) { $0.beginSketchPattern() }
            case .sketchCircularPattern: Spec("Circular Sketch Pattern", "array repeat polar radial bolt sweep selected profile curves", needPattern) { $0.beginSketchCircularPattern() }
            case .sketchOutline: Spec("Offset Outline", "sketch profile contour inset outset inward outward wall rim", { $0.canBeginSketchOutline ? nil : "Draw a closed boundary in the sketch" }) { $0.beginSketchOutline() }
            case .sketchFillet: Spec("Sketch Fillet", "round radius corner tangent sketch profile", { $0.canBeginSketchFillet ? nil : "Finish the current interaction and draw two connected profile lines" }) { $0.beginSketchFillet() }
            case .sketchChamfer: Spec("Sketch Chamfer", "bevel straight corner setbacks equal two distances sketch profile", { $0.canBeginSketchChamfer ? nil : "Finish the current interaction and draw two connected profile lines" }) { $0.beginSketchChamfer() }
            case .dimensionedRectangle: Spec("Dimensioned Rectangle", "centered rectangle centre box anchor width height precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedRectangle) }
            case .dimensionedSlot: Spec("Dimensioned Slot", "slotted hole obround capsule angle anchor center distance sketch", needTool) { $0.sketchTools.openPrecisionInput(.dimensionedSlot) }
            case .regularPolygon: Spec("Regular Polygon", "hexagon triangle pentagon octagon precision sketch across flats diameter", needTool) { $0.sketchTools.openPrecisionInput(.regularPolygon) }
            case .roundedRectangle: Spec("Rounded Rectangle", "box enclosure panel housing round rectangle corner radius center anchor precision sketch", needTool) { $0.sketchTools.openPrecisionInput(.roundedRectangle) }
            case .featureMove: Spec("Move Feature in History", "reorder timeline earlier later dependency", {
                guard $0.selectedRecord != nil else { return "Select a feature" }
                return $0.canMoveSelectedFeature ? nil : "The selected feature has no other positions allowed by its references"
            }) { $0.beginFeatureMove() }
            case .featureInsert: Spec("Insert Before…", "add feature earlier in history timeline rollback marker", {
                guard $0.selectedRecord != nil else { return "Select a feature" }
                return $0.canInsertBeforeSelectedFeature ? nil : "Choose where to insert a feature in history"
            }) { $0.beginFeatureInsertion() }
            case .alignFaces: Spec("Align Faces", "position move rotate mating planar faces contact gap centroids", { $0.canBeginAlignment(.faces) ? nil : "Create two active bodies with planar faces" }) { $0.beginAlignment(.faces) }
            case .alignCircularEdges: Spec("Align Circular Edges", "position move rotate coaxial axis shaft bore hole rim concentric center offset twist", { $0.canBeginAlignment(.circularEdges) ? nil : "Create two active bodies with circular edges" }) { $0.beginAlignment(.circularEdges) }
            case .thinExtrude: Spec("Thin Extrude", "thin wall rib open path sketch profile thickness extrusion", { $0.canBegin(.extrude) ? nil : "Finish a sketch to use as the wall path" }) { $0.beginThinExtrude() }
            }
        }

        var title: String { spec.title }
        var keywords: String { spec.keywords }
        @MainActor func prerequisite(in document: SceneDocument) -> String? { spec.prerequisite(document) }

        @MainActor static func matching(_ query: String, in document: SceneDocument) -> [Self] {
            let entries: [Self]
            if document.showsSketchCanvas {
                entries = SketchTools.Tool.allCases.map(Self.sketchTool) + [
                    .sketchMove, .sketchRotate, .sketchScale, .sketchPattern, .sketchCircularPattern, .sketchFillet, .sketchChamfer,
                    .sketchMirror, .sketchOutline, .projectEdge, .projectFaceBoundary,
                    .dimensionedRectangle, .dimensionedSlot, .regularPolygon, .roundedRectangle
                ]
            } else if document.canStartFeature {
                let historyAndInspection: [Self] = document.featureInsertion == nil
                    ? [.edit, .featureMove, .featureInsert, .measure, .measureAngle, .measureFaceDistance, .measureEdgeDistance,
                       .measureEdgeFaceDistance, .measureVertexFaceDistance, .measureVertexEdgeDistance,
                       .measureCenterDistance, .measurePitchCircle, .measureWallThickness, .massProperties, .clearance] : []
                entries = [.sketch, .sketchPlane, .faceSketch, .pathSketch, .midplaneSketch, .angledSketch, .vertexPlaneSketch]
                    + ModelCommand.Kind.allCases.map(Self.modeling) + historyAndInspection
                    + [.thinExtrude, .alignFaces, .alignCircularEdges, .fit, .fitSelection, .tangentEdges]
            } else { return [] }
            let words = query.split(whereSeparator: \.isWhitespace)
            let titleQuery = words.joined(separator: " ")
            return entries.enumerated().compactMap { index, command -> (command: Self, order: (Int, Int, Int))? in
                let spec = command.spec
                let text = "\(spec.title) \(spec.keywords)"
                guard words.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { return nil }
                // A command's actual title outranks other commands that only use it as a search keyword.
                let relevance = titleQuery.isEmpty || spec.title.localizedCaseInsensitiveCompare(titleQuery) == .orderedSame ? 0
                    : (words.allSatisfy { spec.title.localizedCaseInsensitiveContains($0) } ? 1 : 2)
                return (command, (spec.prerequisite(document) == nil ? 0 : 1, relevance, index))
            }.sorted { $0.order < $1.order }.map(\.command)
        }

        @MainActor func run(in document: SceneDocument) {
            let spec = self.spec
            guard spec.prerequisite(document) == nil else { return }
            document.commandSearch = false
            spec.run(document)
        }
    }

    @ObservedObject var document: SceneDocument
    @State private var query = ""
    @State private var selection: Command?
    @FocusState private var searchFocused: Bool

    private var hasQuery: Bool { query.contains { !$0.isWhitespace } }
    private var matches: [Command] { Command.matching(query, in: document) }
    private var runnable: [Command] { matches.filter { $0.prerequisite(in: document) == nil } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a CAD command", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($searchFocused).onSubmit {
                        let candidates = runnable
                        if let command = candidates.first(where: { $0 == selection }) ?? (hasQuery ? candidates.first : nil) {
                            command.run(in: document)
                        }
                    }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                Button("Cancel") { document.commandSearch = false }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    if matches.isEmpty {
                        Text("No matching commands").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    } else {
                        VStack(spacing: 3) {
                            ForEach(matches, id: \.self) { command in
                                let prerequisite = command.prerequisite(in: document)
                                Button { command.run(in: document) } label: {
                                    HStack(spacing: 10) {
                                        Text(command.title)
                                        Spacer()
                                        if let prerequisite { Text(prerequisite).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    .padding(.vertical, 7).padding(.horizontal, 9)
                                    .background(selection == command ? Color.accentColor.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(prerequisite != nil).id(command)
                            }
                        }.padding(8)
                    }
                }
                .onChange(of: selection) { _, command in if let command { scroll.scrollTo(command) } }
            }
        }
        .frame(width: 460, height: 350)
        .defaultFocus($searchFocused, true)
        .onChange(of: query) { _, _ in selection = hasQuery ? runnable.first : nil }
    }

    private func move(_ offset: Int) {
        let enabled = runnable
        guard !enabled.isEmpty else { return }
        guard let current = selection.flatMap({ enabled.firstIndex(of: $0) }) else {
            selection = offset > 0 ? enabled.first : enabled.last; return
        }
        selection = enabled[min(enabled.count - 1, max(0, current + offset))]
    }
}
