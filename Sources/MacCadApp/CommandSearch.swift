import MacCadCore
import SwiftUI

struct CommandSearch: View {
    enum Command: Hashable {
        case modeling(ModelCommand.Kind)
        case sketchTool(SketchTools.Tool)
        case sketch, sketchPlane, faceSketch, pathSketch, midplaneSketch, angledSketch, edit, measure, measureAngle, measureFaceDistance, clearance, fit, fitSelection
        case tangentEdges, projectEdge, sketchMirror, sketchMove, sketchOutline, sketchFillet, sketchChamfer, featureMove, featureInsert
        case alignFaces, alignCircularEdges
        case thinExtrude, projectFaceBoundary, massProperties, measureCenterDistance, measurePitchCircle, measureWallThickness
        case vertexPlaneSketch
        case sketchPattern, sketchCircularPattern, dimensionedRectangle, regularPolygon, roundedRectangle

        var title: String {
            switch self {
            case .modeling(let kind): kind.rawValue
            case .sketchTool(let tool): tool.rawValue
            case .sketch: "New Sketch"
            case .sketchPlane: "Pick Sketch Plane"
            case .faceSketch: "Sketch on Face"
            case .pathSketch: "Sketch Normal to Path"
            case .midplaneSketch: "Sketch on Midplane"
            case .angledSketch: "Sketch at Angle"
            case .vertexPlaneSketch: "Sketch Through Three Vertices"
            case .edit: "Edit Feature"
            case .measure: "Measure"
            case .measureAngle: "Measure Angle"
            case .measureFaceDistance: "Measure Face Distance"
            case .measureCenterDistance: "Measure Center Distance"
            case .measurePitchCircle: "Measure Pitch Circle"
            case .measureWallThickness: "Measure Wall Thickness"
            case .massProperties: "Mass Properties"
            case .clearance: "Check Interference"
            case .fit: "Fit All"
            case .fitSelection: "Fit Selection"
            case .tangentEdges: "Toggle Tangent Edges"
            case .projectEdge: "Project Edge"
            case .projectFaceBoundary: "Project Face Boundary"
            case .sketchMirror: "Mirror Sketch"
            case .sketchMove: "Move Sketch Curves"
            case .sketchPattern: "Rectangular Sketch Pattern"
            case .sketchCircularPattern: "Circular Sketch Pattern"
            case .sketchOutline: "Offset Outline"
            case .sketchFillet: "Sketch Fillet"
            case .sketchChamfer: "Sketch Chamfer"
            case .dimensionedRectangle: "Dimensioned Rectangle"
            case .regularPolygon: "Regular Polygon"
            case .roundedRectangle: "Rounded Rectangle"
            case .featureMove: "Move Feature in History"
            case .featureInsert: "Insert Before…"
            case .alignFaces: "Align Faces"
            case .alignCircularEdges: "Align Circular Edges"
            case .thinExtrude: "Thin Extrude"
            }
        }

        var keywords: String {
            switch self {
            case .modeling(.hole): "drill blind through countersink counterbore bolt circle layout sketch centers"
            case .modeling(.cut): "pocket rectangular circular pattern array through face"
            case .modeling(.fillet): "round roundover radius edge variable radius taper blend"
            case .modeling(.chamfer): "bevel edge two distances unequal asymmetric setback distance and angle slope"
            case .modeling(.boolean): "join union cut subtract intersect intersection overlap common keep tool bodies"
            case .modeling(.transform): "translate move rotate body"
            case .modeling(.bodyPattern): "rectangular circular polar array duplicate repeat solid join connected tile"
            case .modeling(.bodyMirror): "reflect opposite handed duplicate solid plane symmetric join half merge"
            case .modeling(.bodySplit): "slice partition divide separate solid plane halves"
            case .modeling(.shell): "hollow enclosure housing wall thickness floor cavity cap"
            case .modeling(.draft): "taper mold mould casting neutral face pull"
            case .modeling(.loft): "transition reducer eccentric offset circle rectangle rounded corner adapter taper profiles sections hollow duct"
            case .modeling(.sweep): "tube pipe routing tangent path hollow elbow torus circle rectangle rounded corners duct spline closed loop gasket channel groove rib"
            case .modeling(.extrude): "raise protrusion thickness face"
            case .modeling(.revolve): "turn spin lathe axis reference edge groove radial port rectangular circular pattern"
            case .sketchTool(.select): "cursor point"
            case .sketchTool(.line): "draw segment"
            case .sketchTool(.rectangle): "draw box corners"
            case .sketchTool(.circle): "draw round center radius"
            case .sketchTool(.arc): "draw curve three points"
            case .sketchTool(.spline): "draw cubic Bezier control points"
            case .sketchTool(.trim): "remove span"
            case .sketchTool(.extend): "lengthen line arc endpoint close gap boundary"
            case .sketch, .faceSketch: "draw plane profile"
            case .sketchPlane: "datum xy xz yz support"
            case .pathSketch: "plane perpendicular tangent endpoint sweep circle spline"
            case .midplaneSketch: "construction halfway center centre between parallel faces symmetric"
            case .angledSketch: "construction plane angled hinge straight edge tilt rotate"
            case .vertexPlaneSketch: "construction plane 3 point corner datum tilted"
            case .edit: "change dimensions parameters history"
            case .measure: "distance length area volume"
            case .measureAngle: "degrees normals chamfer bevel planar faces straight edges"
            case .measureFaceDistance: "minimum gap separation closest points"
            case .measureCenterDistance: "hole spacing pitch chord between centers centre to centre rim arc"
            case .measurePitchCircle: "bolt circle diameter PCD fit hole pattern center circle rim inspect"
            case .measureWallThickness: "shell enclosure bore floor material thickness inspect"
            case .massProperties: "measure center centre centroid gravity balance weight density inertia surface area volume"
            case .clearance: "overlap collision clash clearance minimum gap"
            case .fit: "zoom view all"
            case .fitSelection: "zoom selected detail focus"
            case .tangentEdges: "show hide smooth joins viewport"
            case .projectEdge: "linked profile construction reference solid spline"
            case .projectFaceBoundary: "linked face profile solid outline holes openings reuse copy"
            case .sketchMirror: "reflect duplicate copy linked symmetric geometry axis construction line"
            case .sketchMove: "translate reposition shift offset selected profile geometry"
            case .sketchPattern: "array repeat grid rows columns selected profile curves"
            case .sketchCircularPattern: "array repeat polar radial bolt sweep selected profile curves"
            case .sketchOutline: "sketch profile contour inset outset inward outward wall rim"
            case .sketchFillet: "round radius corner tangent sketch profile"
            case .sketchChamfer: "bevel straight corner setbacks equal two distances sketch profile"
            case .dimensionedRectangle: "centered rectangle centre box anchor width height precision sketch"
            case .regularPolygon: "hexagon triangle pentagon octagon precision sketch across flats diameter"
            case .roundedRectangle: "box enclosure panel housing round rectangle corner radius center anchor precision sketch"
            case .featureMove: "reorder timeline earlier later dependency"
            case .featureInsert: "add feature earlier in history timeline rollback marker"
            case .alignFaces: "position move rotate mating planar faces contact gap centroids"
            case .alignCircularEdges: "position move rotate coaxial axis shaft bore hole rim concentric center offset twist"
            case .thinExtrude: "thin wall rib open path sketch profile thickness extrusion"
            }
        }

        @MainActor func prerequisite(in document: SceneDocument) -> String? {
            switch self {
            case .sketchTool:
                return document.canChooseSketchTool ? nil : "Finish the current sketch interaction"
            case .modeling(let kind):
                if document.canBegin(kind) { return nil }
                switch kind {
                case .hole: return "Select one planar face"
                case .extrude: return "Finish a closed sketch"
                case .cut: return "Finish a closed sketch and create a body"
                case .revolve: return "Finish a profile sketch"
                case .boolean: return "Create or import two bodies"
                case .shell: return "Create or import a solid with a planar face"
                case .loft: return "Finish two sections on separate parallel planes"
                case .sweep: return "Finish a section sketch and a path sketch"
                case .chamfer, .fillet, .transform, .bodyPattern, .bodyMirror, .bodySplit, .draft: return "Create or import a solid"
                }
            case .faceSketch:
                return document.canSketchOnFace ? nil : "Select one planar face"
            case .pathSketch:
                return document.canChoosePathPlane ? nil : "Finish a sketch with a line, arc, or spline"
            case .midplaneSketch:
                return document.canChooseMidplane ? nil : "Create two planar faces"
            case .angledSketch:
                return document.canChooseAngledPlane ? nil : "Create a planar face with a straight edge"
            case .vertexPlaneSketch:
                return document.canChooseVertexPlane ? nil : "Create or import a solid with three vertices"
            case .projectEdge:
                return document.canProjectSketchEdge ? nil : "Finish the current interaction and choose an earlier solid with a projectable edge"
            case .projectFaceBoundary:
                return document.canProjectSketchFaceBoundary ? nil : "Finish the current interaction and choose an earlier solid with a planar face"
            case .sketchMirror:
                return document.canBeginSketchMirror ? nil : "Select sketch geometry and use a line as the mirror axis"
            case .sketchMove:
                return document.canBeginSketchMove ? nil : "Select whole curves in Sketch Select"
            case .sketchPattern, .sketchCircularPattern:
                return document.canBeginSketchPattern ? nil : "Select whole source curves in Sketch Select"
            case .sketchOutline:
                return document.canBeginSketchOutline ? nil : "Draw a closed boundary in the sketch"
            case .sketchFillet:
                return document.canBeginSketchFillet ? nil : "Finish the current interaction and draw two connected profile lines"
            case .sketchChamfer:
                return document.canBeginSketchChamfer ? nil : "Finish the current interaction and draw two connected profile lines"
            case .dimensionedRectangle, .regularPolygon, .roundedRectangle:
                return document.canChooseSketchTool ? nil : "Finish the current sketch interaction"
            case .edit:
                guard let selected = document.selectedRecord else { return "Select a feature" }
                if case .importSTEP = selected.parameters { return "Choose an editable modeling feature" }
                return nil
            case .featureMove:
                guard document.selectedRecord != nil else { return "Select a feature" }
                return document.canMoveSelectedFeature ? nil : "The selected feature has no other positions allowed by its references"
            case .featureInsert:
                guard document.selectedRecord != nil else { return "Select a feature" }
                return document.canInsertBeforeSelectedFeature ? nil : "Choose where to insert a feature in history"
            case .alignFaces:
                return document.canBeginAlignment(.faces) ? nil : "Create two active bodies with planar faces"
            case .alignCircularEdges:
                return document.canBeginAlignment(.circularEdges) ? nil : "Create two active bodies with circular edges"
            case .thinExtrude:
                return document.canBegin(.extrude) ? nil : "Finish a sketch to use as the wall path"
            case .fitSelection:
                return document.canFitSelection ? nil : "Select a visible sketch, body, or subshape"
            case .clearance:
                return document.part.bodies.count >= 2 ? nil : "Create or import two bodies"
            case .measureAngle, .measureFaceDistance, .measureCenterDistance, .measurePitchCircle, .measureWallThickness, .massProperties:
                return document.part.bodies.isEmpty ? "Create or import a solid" : nil
            case .sketch, .sketchPlane, .measure, .fit, .tangentEdges:
                return nil
            }
        }

        @MainActor static func matching(_ query: String, in document: SceneDocument) -> [Self] {
            let entries: [Self]
            if document.showsSketchCanvas {
                entries = SketchTools.Tool.allCases.map(Self.sketchTool) + [
                    .sketchMove, .sketchPattern, .sketchCircularPattern, .sketchFillet, .sketchChamfer,
                    .sketchMirror, .sketchOutline, .projectEdge, .projectFaceBoundary,
                    .dimensionedRectangle, .regularPolygon, .roundedRectangle
                ]
            } else if document.canStartFeature {
                let modeling = ModelCommand.Kind.allCases.map(Self.modeling)
                let sketching: [Self] = [.sketch, .sketchPlane, .faceSketch, .pathSketch, .midplaneSketch, .angledSketch, .vertexPlaneSketch]
                let historyAndInspection: [Self] = document.featureInsertion == nil
                    ? [.edit, .featureMove, .featureInsert, .measure, .measureAngle, .measureFaceDistance,
                       .measureCenterDistance, .measurePitchCircle, .measureWallThickness, .massProperties, .clearance] : []
                entries = sketching + modeling + historyAndInspection
                    + [.thinExtrude, .alignFaces, .alignCircularEdges, .fit, .fitSelection, .tangentEdges]
            } else {
                return []
            }
            let words = query.split(whereSeparator: \.isWhitespace)
            let titleQuery = words.joined(separator: " ")
            return entries.enumerated().compactMap { index, command -> (command: Self, order: (Int, Int, Int))? in
                let text = "\(command.title) \(command.keywords)"
                guard words.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { return nil }
                // A command's actual title outranks other commands that only use it as a search keyword.
                let relevance: Int
                if titleQuery.isEmpty || command.title.localizedCaseInsensitiveCompare(titleQuery) == .orderedSame {
                    relevance = 0
                } else if words.allSatisfy({ command.title.localizedCaseInsensitiveContains($0) }) {
                    relevance = 1
                } else {
                    relevance = 2
                }
                let available = command.prerequisite(in: document) == nil
                return (command, (available ? 0 : 1, relevance, index))
            }.sorted { $0.order < $1.order }.map(\.command)
        }

        @MainActor func run(in document: SceneDocument) {
            guard prerequisite(in: document) == nil else { return }
            document.commandSearch = false
            switch self {
            case .modeling(let kind): document.beginCommand(kind)
            case .sketchTool(let tool): document.sketchTools.choose(tool)
            case .sketch: document.beginSketch(plane: document.sketchDatum)
            case .sketchPlane: document.chooseSketchPlane()
            case .faceSketch: document.beginSketch(onFace: true)
            case .pathSketch: document.choosePathPlane()
            case .midplaneSketch: document.chooseMidplane()
            case .angledSketch: document.chooseAngledPlane()
            case .vertexPlaneSketch: document.chooseVertexPlane()
            case .edit: document.editSelected()
            case .measure: document.measure()
            case .measureAngle:
                document.measure()
                document.setMeasurementMode(.angle)
            case .measureFaceDistance: document.measureFaceDistance()
            case .measureCenterDistance: document.measureCenterDistance()
            case .measurePitchCircle: document.measurePitchCircle()
            case .measureWallThickness: document.measureWallThickness()
            case .massProperties: document.measureMassProperties()
            case .clearance:
                document.measure()
                document.setMeasurementMode(.clearance)
            case .fit: document.fit()
            case .fitSelection: document.fitSelection()
            case .tangentEdges: document.toggleTangentEdges()
            case .projectEdge: document.beginSketchProjection()
            case .projectFaceBoundary: document.beginSketchProjection(faceBoundary: true)
            case .sketchMirror: document.beginSketchMirror()
            case .sketchMove: document.beginSketchMove()
            case .sketchPattern: document.beginSketchPattern()
            case .sketchCircularPattern: document.beginSketchCircularPattern()
            case .sketchOutline: document.beginSketchOutline()
            case .sketchFillet: document.beginSketchFillet()
            case .sketchChamfer: document.beginSketchChamfer()
            case .dimensionedRectangle: document.sketchTools.openPrecisionInput(.dimensionedRectangle)
            case .regularPolygon: document.sketchTools.openPrecisionInput(.regularPolygon)
            case .roundedRectangle: document.sketchTools.openPrecisionInput(.roundedRectangle)
            case .featureMove: document.beginFeatureMove()
            case .featureInsert: document.beginFeatureInsertion()
            case .alignFaces: document.beginAlignment(.faces)
            case .alignCircularEdges: document.beginAlignment(.circularEdges)
            case .thinExtrude: document.beginThinExtrude()
            }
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
                                        if let prerequisite {
                                            Text(prerequisite).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 7).padding(.horizontal, 9)
                                    .background(selection == command ? Color.accentColor.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(prerequisite != nil).id(command)
                            }
                        }
                        .padding(8)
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
            selection = offset > 0 ? enabled.first : enabled.last
            return
        }
        selection = enabled[min(enabled.count - 1, max(0, current + offset))]
    }
}
