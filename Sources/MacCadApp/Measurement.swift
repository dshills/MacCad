import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension LengthUnit {
    func formatLength(_ value: Double, fractionDigits: Int = 6, grouped: Bool = true, locale: Locale = .current) -> String {
        formatQuantity(value, power: 1, suffix: "", fractionDigits: fractionDigits, grouped: grouped, locale: locale)
    }
    func formatArea(_ value: Double, fractionDigits: Int = 6, grouped: Bool = true, locale: Locale = .current) -> String {
        formatQuantity(value, power: 2, suffix: "²", fractionDigits: fractionDigits, grouped: grouped, locale: locale)
    }
    func formatAreaMoment(_ value: Double, locale: Locale = .current) -> String {
        let scaled = value / pow(multiplier, 4)
        if scaled < 0.0001 || scaled >= 1e9 {
            return String(format: "%.5g", locale: locale, scaled) + " " + rawValue + "⁴"
        }
        return formatQuantity(value, power: 4, suffix: "⁴", fractionDigits: 6, grouped: true, locale: locale)
    }
    func formatVolume(_ value: Double, fractionDigits: Int = 3, grouped: Bool = true, locale: Locale = .current) -> String {
        formatQuantity(value, power: 3, suffix: "³", fractionDigits: fractionDigits, grouped: grouped, locale: locale)
    }
    static func formatAngle(_ radians: Double, fractionDigits: Int = 6, grouped: Bool = false, locale: Locale = .current) -> String {
        "\(Dimensions.formatMeasurement(radians * 180 / .pi, fractionDigits: fractionDigits, grouped: grouped, locale: locale))°"
    }
    private func formatQuantity(_ value: Double, power: Int, suffix: String, fractionDigits: Int,
                                grouped: Bool, locale: Locale) -> String {
        let formatted = Dimensions.formatMeasurement(value / pow(multiplier, Double(power)),
                                                     fractionDigits: fractionDigits, grouped: grouped, locale: locale)
        return "\(formatted) \(rawValue)\(suffix)"
    }
}

enum MeasurementMode: String, CaseIterable {
    case automatic = "Automatic", length = "Length", diameter = "Diameter", area = "Area"
    case volume = "Volume", massProperties = "Mass Properties", distance = "Distance"
    case wallThickness = "Wall Thickness", pitchCircle = "Pitch Circle", angle = "Angle", clearance = "Interference"

    var pickKind: SceneDocument.Pick.Kind? {
        switch self {
        case .automatic, .diameter, .angle: nil
        case .length, .pitchCircle: .edge
        case .area, .wallThickness: .face
        case .volume, .massProperties, .clearance: .body
        case .distance: .vertex
        }
    }

    var hint: String {
        switch self {
        case .automatic: "Select a body, one edge, one face, or two vertices. Shift-click to add a vertex."
        case .length: "Select one edge."
        case .diameter: "Select a circular edge, cylindrical face or spherical face."
        case .area: "Select one face."
        case .volume: "Select one body in the viewport or navigator."
        case .massProperties: "Choose one body to measure its volume, surface area, and center of mass."
        case .distance: "Select a vertex, then Shift-click a second vertex."
        case .wallThickness: "Click a point on a planar, cylindrical, spherical, conical, or toroidal face. MacCad measures inward until the material ends."
        case .pitchCircle: "Select a hole rim, then Shift-click two more rims on the same plane."
        case .angle: "Select two planar faces or two straight edges."
        case .clearance: "Choose two bodies or click the first body and Shift-click the second."
        }
    }
}

enum DistanceMeasurementSource: String, CaseIterable {
    case vertices = "Vertices", edges = "Edges", faces = "Faces"
    case vertexEdge = "Vertex and Edge", vertexFace = "Vertex and Face", edgeFace = "Edge and Face"
    case circleCenters = "Circle Centers", sketchPoints = "Sketch Points"

    var pickKind: SceneDocument.Pick.Kind? {
        switch self {
        case .vertices, .vertexEdge, .vertexFace: .vertex
        case .edges, .edgeFace, .circleCenters: .edge
        case .faces: .face
        case .sketchPoints: nil
        }
    }

    var resultTitle: String? {
        switch self {
        case .vertices: nil
        case .edges: "Minimum Edge Distance"
        case .faces: "Minimum Face Distance"
        case .vertexEdge: "Minimum Vertex-to-Edge Distance"
        case .vertexFace: "Minimum Vertex-to-Face Distance"
        case .edgeFace: "Minimum Edge-to-Face Distance"
        case .circleCenters: "Center-to-Center Distance"
        case .sketchPoints: "Sketch Point Distance"
        }
    }

    var requiredSelection: String {
        switch self {
        case .vertices: "Select two vertices."
        case .edges: "Select two different edges."
        case .faces: "Select two different faces."
        case .vertexEdge: "Select one vertex and one edge."
        case .vertexFace: "Select one vertex and one face."
        case .edgeFace: "Select one edge and one face."
        case .circleCenters: "Select two different circular edges."
        case .sketchPoints: "Select two different sketch points."
        }
    }

    var partner: SceneDocument.Pick.Kind? {
        switch self {
        case .vertexEdge: .edge
        case .vertexFace, .edgeFace: .face
        default: nil
        }
    }

    func supports(_ kind: SceneDocument.Pick.Kind) -> Bool {
        kind == pickKind || kind == partner
    }

    func hint(after first: SceneDocument.Pick.Kind?) -> String {
        if let partner {
            let subject = self == .edgeFace ? "an edge" : "a vertex"
            let target = partner == .edge ? "an edge" : "a face"
            if first == pickKind { return "Shift-click \(target) to measure the gap." }
            if first == partner { return "Shift-click \(subject) to measure the gap." }
            return "Select \(subject), then Shift-click \(target)."
        }
        let element: String
        switch self {
        case .vertices, .vertexEdge, .vertexFace: element = "vertex"
        case .edges, .edgeFace: element = "edge"
        case .faces: element = "face"
        case .circleCenters: element = "circular edge"
        case .sketchPoints: return "Click two visible sketch points or choose them by name."
        }
        if first != nil { return "Shift-click another \(element)." }
        if self == .circleCenters { return "Select a hole rim or circular arc, then Shift-click another." }
        let article = self == .edges ? "an" : "a"
        return "Select \(article) \(element), then Shift-click another."
    }
}

enum AngleMeasurementSource: String, CaseIterable {
    case faces = "Planar Faces", edges = "Straight Edges"

    var pickKind: SceneDocument.Pick.Kind { self == .faces ? .face : .edge }
    var resultTitle: String { self == .faces ? "Angle between normals" : "Smaller angle between edges" }
    var requiredSelection: String { self == .faces ? "Select two planar faces." : "Select two straight edges." }

    func hint(selectingSecond: Bool) -> String {
        let element = self == .faces ? "planar face" : "straight edge"
        return selectingSecond ? "Shift-click a second \(element)." : "Select a \(element), then Shift-click a second one."
    }

    func angle(between first: SIMD3<Double>, and second: SIMD3<Double>) -> Double {
        let dot = simd_dot(first, second)
        return atan2(simd_length(simd_cross(first, second)), self == .edges ? abs(dot) : dot)
    }
}

extension SceneDocument {
    var measurementAnalyticFilter: ViewportPick.AnalyticFilter? {
        switch measurementMode {
        case .angle: angleSource == .edges ? .straightEdge : .planarFace
        case .diameter: diameterSource == .edge ? .circularEdge : .diameterFace
        case .distance where measuresCircleCenters, .pitchCircle: .circularEdge
        case .wallThickness: .wallThicknessFace
        default: nil
        }
    }

    func namedSubshapePicks(on body: EvaluatedBody, kind: Pick.Kind) -> [Pick] {
        let mesh = body.scene.mesh, filter = measurementAnalyticFilter
        let references: [UInt32: String], ordinals: [UInt32]
        switch kind {
        case .edge:
            references = mesh.edgeReferences
            ordinals = mesh.edges.compactMap { edge in
                guard measurementMode == nil || edge.role != .seam,
                      filter?.accepts(edge) ?? true else { return nil }
                return edge.key
            }.sorted()
        case .face:
            references = mesh.faceReferences
            ordinals = Set(mesh.faceKeys).filter { filter?.accepts(face: $0, in: mesh) ?? true }.sorted()
        case .vertex:
            references = mesh.vertexReferences
            ordinals = mesh.corners.indices.map { UInt32($0 + 1) }
        case .body:
            return []
        }
        return ordinals.map { Pick(kind: kind, version: body.version, key: references[$0] ?? "", meshOrdinal: $0) }
    }
}

struct ClearanceReport {
    static let limit = 256
    enum Status: String {
        case overlap, contact, belowMinimum, clear

        init(_ reading: BodyClearance, minimum: Double) {
            if reading.overlapVolume > 0 { self = .overlap; return }
            if reading.distance == 0 { self = .contact; return }
            self = reading.fallsBelow(minimum) ? .belowMinimum : .clear
        }
    }
    struct Pair {
        let first: CADID, second: CADID
        let reading: BodyClearance
        let status: Status
    }
    enum InputError: LocalizedError {
        case groups, count, minimum, inactive(CADID)

        var errorDescription: String? {
            switch self {
            case .groups: "Choose at least two distinct bodies or two nonempty groups with no repeated bodies."
            case .count: "Choose smaller groups to check at most \(ClearanceReport.limit) pairs."
            case .minimum: "Enter a finite, nonnegative minimum clearance."
            case .inactive(let id): "There is no active body with ID \(id). Read the current model."
            }
        }
    }

    let minimum: Double
    let pairs: [Pair]
    var issueCount: Int { pairs.filter { $0.status != .clear }.count }

    static func check(_ ids: [CADID], against others: [CADID]?, minimum: Double,
                      part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        guard minimum.isFinite, minimum >= 0 else { throw InputError.minimum }
        let all = ids + (others ?? [])
        guard !ids.isEmpty, others?.isEmpty != true, all.count >= 2,
              Set(all).count == all.count else { throw InputError.groups }
        guard all.count <= limit + 1,
              (others.map { ids.count * $0.count } ?? (ids.count * (ids.count - 1) / 2)) <= limit else {
            throw InputError.count
        }
        let bodies = try all.map { id in
            guard let version = part.active[id], let body = part.assembledBody(version) else {
                throw InputError.inactive(id)
            }
            return body
        }
        var pairs: [Pair] = []
        for i in ids.indices {
            let first = bodies[i]
            for second in bodies[(others == nil ? i + 1 : ids.count)...] {
                try Task.checkCancellation()
                let reading = try await geometry.clearance(between: first.scene.solid, and: second.scene.solid,
                                                           includeOverlapMesh: false)
                let status = Status(reading, minimum: minimum)
                pairs.append(Pair(first: first.id, second: second.id, reading: reading, status: status))
            }
        }
        try Task.checkCancellation()
        // Keep the input order for ties, with interference before contact.
        pairs.sort {
            if $0.reading.distance != $1.reading.distance { return $0.reading.distance < $1.reading.distance }
            return $0.reading.overlapVolume > $1.reading.overlapVolume
        }
        return Self(minimum: minimum, pairs: pairs)
    }
}

struct ClearanceBodyPair: Equatable {
    enum Role: String, CaseIterable { case first = "First Body", second = "Second Body" }
    var first: CADID?, second: CADID?
    subscript(role: Role) -> CADID? {
        get { role == .first ? first : second }
        set { if role == .first { first = newValue } else { second = newValue } }
    }
}

extension GeometryService.DiameterSource {
    var pickKind: SceneDocument.Pick.Kind { self == .edge ? .edge : .face }
    var hint: String {
        self == .edge
            ? "Select a circular edge. An arc reports the diameter of its full circle."
            : "Select a cylindrical or spherical face to measure its full diameter."
    }
}

struct MeasurementReading: Equatable {
    struct Span: Equatable {
        let first: SIMD3<Double>, second: SIMD3<Double>
        var delta: SIMD3<Double> { second - first }

        struct Projection {
            let start: CGPoint, end: CGPoint
            let visibleVertices: [CGPoint]
            let isSectionClipped: Bool
        }

        func clipped(in section: ViewportSection?) -> (span: Span, retainsFirst: Bool, retainsSecond: Bool)? {
            let retainsFirst = section?.retains(first, relativeTo: .zero) ?? true
            let retainsSecond = section?.retains(second, relativeTo: .zero) ?? true
            guard retainsFirst || retainsSecond else { return nil }
            let crossing = retainsFirst != retainsSecond ? section?.intersection(from: first, to: second) : nil
            return (Span(first: retainsFirst ? first : (crossing ?? second),
                         second: retainsSecond ? second : (crossing ?? first)), retainsFirst, retainsSecond)
        }

        func projected(camera: Camera, matrix: simd_float4x4, size: CGSize, section: ViewportSection? = nil) -> Projection? {
            guard let (visible, retainsFirst, retainsSecond) = clipped(in: section) else { return nil }
            let transform = ViewportClip.preciseTransform(matrix)
            let a = transform * SIMD4(visible.first - camera.center, 1)
            let b = transform * SIMD4(visible.second - camera.center, 1)
            // Clip before perspective division so a vertex beyond the near plane cannot hide the visible part.
            guard let (start, end) = ViewportClip.segment(a, b, against: ViewportClip.frustum),
                  start.w > 0, end.w > 0 else { return nil }
            let screenStart = screenPoint(start, size: size), screenEnd = screenPoint(end, size: size)
            let vertices = (retainsFirst && start == a ? [screenStart] : []) + (retainsSecond && end == b ? [screenEnd] : [])
            return Projection(start: screenStart, end: screenEnd, visibleVertices: vertices,
                              isSectionClipped: retainsFirst != retainsSecond)
        }
    }

    let mode: MeasurementMode
    let magnitude: Double
    var span: Span? = nil

    func formatted(in unit: LengthUnit, locale: Locale = .current) -> String {
        switch mode {
        case .angle: LengthUnit.formatAngle(magnitude, locale: locale)
        case .area: unit.formatArea(magnitude, grouped: false, locale: locale)
        case .volume: unit.formatVolume(magnitude, fractionDigits: 6, grouped: false, locale: locale)
        default: unit.formatLength(magnitude, grouped: false, locale: locale)
        }
    }
}

enum MeasurementState: Equatable {
    case ready, working, reading(MeasurementReading), pitchCircle(PitchCircleMeasurement)
    case massProperties(BodyMassProperties), clearance(BodyClearance), failed(String)
    case physicalMassProperties(PhysicalMassProperties)
}

enum MassPropertiesScope: String, CaseIterable {
    case body = "Body", visible = "Visible"
}

enum MassDensitySource: String, CaseIterable {
    case uniform = "Uniform", saved = "Saved"

    static func parse(_ text: String) -> Double? {
        let density = try? Dimensions.evaluateFormula(text, kind: .number, unit: .mm) { _ in
            throw SketchError.invalid("Enter a numeric density.")
        }.value
        guard let density, density.isFinite, density > 0 else { return nil }
        return density
    }
}

struct MassDensityEditor: View {
    @ObservedObject var document: SceneDocument
    @State private var drafts: [CADID: String] = [:]

    var body: some View {
        enumPicker("Density", selection: Binding(get: { document.massDensitySource }, set: { document.setMassDensitySource($0) }))
            .pickerStyle(.segmented)
            .help("Uniform uses one temporary density. Saved uses each body's own density, independent of its appearance.")
        if document.massDensitySource == .saved {
            let records = document.massDensityRecords
            let focus = document.focusedBody?.id
            if let record = records.first(where: { $0.id == focus }) ?? records.first(where: { $0.densityKgM3 == nil }) ?? records.first {
                if document.massPropertiesScope == .visible {
                    let names = document.bodyDisplayNames
                    Picker("Edit body", selection: Binding(get: { record.id }, set: { document.selectBody($0) })) {
                        ForEach(records) { item in
                            Text("\(names.label(for: item.id)) · \(savedLabel(item))").tag(item.id)
                        }
                    }
                }
                densityFields(record)
            }
        }
    }

    private func savedLabel(_ record: BodyRecord) -> String {
        record.densityKgM3.map { ModelCommand.numberText($0) + " kg/m³" } ?? "Missing"
    }

    private func densityFields(_ record: BodyRecord) -> some View {
        let id = record.id
        let text = Binding(get: { drafts[id] ?? record.densityKgM3.map(ModelCommand.numberText) ?? "" },
                           set: { drafts[id] = $0 })
        let density = MassDensitySource.parse(text.wrappedValue)
        let canSave = density != nil && density != record.densityKgM3 && document.canStartFeature
        func save() {
            guard canSave, let density else { return }
            if document.setBodyDensity(density, for: id) { drafts[id] = nil }
        }
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Saved density", value: savedLabel(record)).font(.caption).monospacedDigit()
            HStack {
                TextField("Density", text: text).monospacedDigit()
                    .accessibilityLabel("Body density in kilograms per cubic meter")
                    .onSubmit(save).id(id)
                Text("kg/m³").font(.caption)
                Button("Save", action: save).disabled(!canSave)
                    .help("Store this density on the body. This changes the document.")
                Button("Clear") {
                    if document.setBodyDensity(nil, for: id) { drafts[id] = nil }
                }.disabled(record.densityKgM3 == nil || !document.canStartFeature)
                    .help("Remove the saved density from this body.")
            }
            if !text.wrappedValue.isEmpty && density == nil {
                Text("Enter a positive density in kg/m³.").font(.caption).foregroundStyle(.orange)
            } else if canSave {
                Text("Measurements use the saved value until you choose Save.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct MassPropertiesInspector: View {
    let measurement: MeasurementState
    let unit: LengthUnit
    let style: WorkspaceStyle
    @Binding var densityText: String

    private static let axes = ["X", "Y", "Z"]
    private static let diagonalLabels = ["Ixx", "Iyy", "Izz"]
    private static let offDiagonalLabels = ["Ixy", "Ixz", "Iyz"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch measurement {
            case .massProperties(let properties):
                geometryRows(properties.volume, properties.surfaceArea, properties.centroid)
                uniformDensity(properties)
            case .physicalMassProperties(let properties):
                geometryRows(properties.volume, properties.surfaceArea, properties.centroid)
                weightedRows(properties.mass, properties.diagonal, properties.offDiagonal)
            default: EmptyView()
            }
        }
    }

    private func geometryRows(_ volume: Double, _ area: Double, _ center: SIMD3<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            geometryRow("Volume", .volume, volume)
            geometryRow("Surface area", .area, area)
            Divider()
            Text("Center of Mass").font(.subheadline.weight(.semibold)).help("World coordinates in the current model.")
            ForEach(0..<3, id: \.self) { geometryRow(Self.axes[$0], .length, center[$0]) }
        }
        .padding(10).background(style.window, in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private func uniformDensity(_ properties: BodyMassProperties) -> some View {
        LabeledContent("Density (kg/m³)") {
            TextField("Optional", text: $densityText).labelsHidden()
                .font(.system(.body, design: .monospaced)).frame(width: 110)
                .accessibilityLabel("Uniform density in kilograms per cubic meter")
        }
        .help("Enter a temporary uniform density to calculate mass and inertia.")
        if !densityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let density = MassDensitySource.parse(densityText), let values = properties.weighted(densityKgM3: density) {
                weightedRows(values.mass, values.diagonal, values.offDiagonal)
            } else {
                Label("Enter a positive density in kg/m³ that gives finite mass and inertia.", systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func weightedRows(_ mass: Double, _ diagonal: SIMD3<Double>, _ offDiagonal: SIMD3<Double>) -> some View {
        valueRow("Mass", "\(format(mass)) kg")
        DisclosureGroup("Centroidal Inertia (kg·m²)") {
            VStack(alignment: .leading, spacing: 5) {
                Text("Axes parallel to world X, Y, and Z.").font(.caption).foregroundStyle(style.secondary)
                ForEach(0..<3, id: \.self) { valueRow(Self.diagonalLabels[$0], format(diagonal[$0])) }
                ForEach(0..<3, id: \.self) { valueRow(Self.offDiagonalLabels[$0], format(offDiagonal[$0])) }
            }.padding(.top, 5)
        }
    }

    private func geometryRow(_ label: String, _ mode: MeasurementMode, _ value: Double) -> some View {
        valueRow(label, MeasurementReading(mode: mode, magnitude: value).formatted(in: unit))
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        LabeledContent { Text(value).monospacedDigit().textSelection(.enabled) } label: { Text(label) }.font(.callout)
    }

    private func format(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude >= 1e9 || (magnitude > 0 && magnitude < 0.0001) {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...6)))
        }
        return Dimensions.formatMeasurement(value, fractionDigits: 6, grouped: false)
    }
}

extension BodyClearance {
    var distanceReading: MeasurementReading {
        MeasurementReading(mode: .distance, magnitude: distance, span: .init(first: firstPoint, second: secondPoint))
    }
}

private func screenPoint(_ clip: SIMD4<Double>, size: CGSize) -> CGPoint {
    CGPoint(x: (clip.x / clip.w + 1) * size.width / 2, y: (1 - clip.y / clip.w) * size.height / 2)
}

private func strokeCrosshair(in context: GraphicsContext, at point: CGPoint, halfSize: CGFloat, color: Color) {
    let cross = Path {
        $0.move(to: CGPoint(x: point.x - halfSize, y: point.y)); $0.addLine(to: CGPoint(x: point.x + halfSize, y: point.y))
        $0.move(to: CGPoint(x: point.x, y: point.y - halfSize)); $0.addLine(to: CGPoint(x: point.x, y: point.y + halfSize))
    }
    context.stroke(cross, with: .color(color), lineWidth: 1)
}

private func drawMarker(in context: GraphicsContext, at point: CGPoint, radius: CGFloat, fill: Color, stroke: Color) {
    let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
    context.fill(dot, with: .color(fill))
    context.stroke(dot, with: .color(stroke), lineWidth: 1.5)
}

struct MeasurementSpanOverlay: View {
    let span: MeasurementReading.Span
    let annotation: String
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let style: WorkspaceStyle
    var marksCenters = false
    var tint: Color? = nil

    var body: some View {
        ViewportGuideCanvas(camera: camera, split: split, section: section) { context, size, matrix, pane, section in
            draw(context, size: size, matrix: matrix, in: pane, section: section)
        }
    }

    private func draw(_ canvas: GraphicsContext, size: CGSize, matrix: simd_float4x4, in pane: CGRect, section: ViewportSection?) {
        guard let projection = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { return }
        let first = projection.start, second = projection.end, accent = tint ?? style.count
        var context = canvas
        context.clip(to: Path(pane))
        let line = Path { $0.move(to: first); $0.addLine(to: second) }
        context.stroke(line, with: .color(style.paper.opacity(0.9)), lineWidth: 3)
        context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        for point in projection.visibleVertices {
            drawMarker(in: context, at: point, radius: 4, fill: style.paper, stroke: accent)
            if marksCenters { strokeCrosshair(in: context, at: point, halfSize: 6, color: accent) }
        }
        let center = CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        guard !projection.isSectionClipped, pane.contains(center),
              CGRect(origin: .zero, size: size).insetBy(dx: 48, dy: 32).contains(center) else { return }
        let text = context.resolve(Text(annotation).font(.system(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(accent))
        let labelSize = text.measure(in: size)
        let labelWidth = labelSize.width + 10, margin: CGFloat = 4
        guard pane.width >= labelWidth + 2 * margin else { return }
        let labelX = min(pane.maxX - labelWidth - margin, max(pane.minX + margin, center.x - labelWidth / 2))
        let label = CGRect(x: labelX, y: center.y - labelSize.height - 17, width: labelWidth, height: labelSize.height + 6)
        context.fill(Path(roundedRect: label, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
        context.draw(text, at: CGPoint(x: label.midX, y: label.midY))
    }
}

struct PitchCircleOverlay: View {
    let measurement: PitchCircleMeasurement
    let unit: LengthUnit
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let style: WorkspaceStyle

    var body: some View {
        let offset = measurement.centers[0] - measurement.center
        let radial = simd_normalize(offset - simd_dot(offset, measurement.normal) * measurement.normal)
        let tangent = simd_cross(measurement.normal, radial)
        let rim = (0..<96).map { index -> SIMD3<Double> in
            let angle = 2 * Double.pi * Double(index) / 96
            return measurement.center + measurement.radius * (cos(angle) * radial + sin(angle) * tangent)
        }
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { context, size, matrix, pane, section in
            draw(rim, in: context, size: size, matrix: matrix, pane: pane, section: section)
        }
    }

    private func draw(_ rim: [SIMD3<Double>], in canvas: GraphicsContext, size: CGSize, matrix: simd_float4x4,
                      pane: CGRect, section: ViewportSection?) {
        let transform = ViewportClip.preciseTransform(matrix)
        func projectSegment(from first: SIMD3<Double>, to second: SIMD3<Double>) -> (CGPoint, CGPoint)? {
            var a = first, b = second
            if let section {
                let r1 = section.retains(first, relativeTo: .zero), r2 = section.retains(second, relativeTo: .zero)
                guard r1 || r2 else { return nil }
                if r1 != r2 {
                    guard let crossing = section.intersection(from: first, to: second) else { return nil }
                    if r1 { b = crossing } else { a = crossing }
                }
            }
            guard let (start, end) = ViewportClip.segment(transform * SIMD4(a - camera.center, 1),
                                                         transform * SIMD4(b - camera.center, 1),
                                                         against: ViewportClip.frustum),
                  start.w > 0, end.w > 0 else { return nil }
            return (screenPoint(start, size: size), screenPoint(end, size: size))
        }
        var context = canvas
        context.clip(to: Path(pane))
        var ring = Path(), tail: CGPoint?
        for index in rim.indices {
            guard let (first, last) = projectSegment(from: rim[index], to: rim[(index + 1) % rim.count]) else { tail = nil; continue }
            if tail != first { ring.move(to: first) }
            ring.addLine(to: last); tail = last
        }
        context.stroke(ring, with: .color(style.paper), lineWidth: 3)
        context.stroke(ring, with: .color(style.count), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))

        func marker(at world: SIMD3<Double>, radius: CGFloat) -> CGPoint? {
            guard section?.retains(world, relativeTo: .zero) != false,
                  let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
            drawMarker(in: context, at: point, radius: radius, fill: style.paper, stroke: style.count)
            return point
        }
        for world in measurement.centers { _ = marker(at: world, radius: 3) }
        guard let center = marker(at: measurement.center, radius: 6) else { return }
        strokeCrosshair(in: context, at: center, halfSize: 9, color: style.count)
        let label = context.resolve(Text("PCD \(unit.formatLength(measurement.diameter, grouped: false))").font(.caption.monospaced().bold()).foregroundStyle(style.count))
        let labelSize = label.measure(in: size)
        let width = labelSize.width + 12, height = labelSize.height + 6
        let box = CGRect(x: center.x + 14 + width < pane.maxX ? center.x + 14 : center.x - 14 - width,
                         y: center.y - height / 2, width: width, height: height)
        guard pane.contains(box) else { return }
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(style.paper))
        context.draw(label, at: CGPoint(x: box.midX, y: box.midY))
    }
}

/// Projects guides through the same shaded and Blueprint lenses as the viewport.
struct ViewportGuideCanvas: View {
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let draw: (GraphicsContext, CGSize, simd_float4x4, CGRect, ViewportSection?) -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixelWidth = Int((size.width * displayScale).rounded()), pixelHeight = Int((size.height * displayScale).rounded())
            guard pixelWidth > 0, pixelHeight > 0 else { return }
            let aspect = Float(pixelWidth) / Float(pixelHeight)
            let matrix = camera.matrix(aspect: aspect, relativeTo: camera.center)
            let viewport = CGRect(origin: .zero, size: size)
            if let divider = ViewportDivider(split, drawableWidth: pixelWidth) {
                let (shaded, blueprint) = viewport.divided(atDistance: divider.fraction * size.width, from: .minXEdge)
                draw(context, size, matrix, shaded, nil)
                draw(context, size, camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center), blueprint, section)
            } else {
                draw(context, size, matrix, viewport, section)
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension SceneDocument {
    static func measuredAngle(_ source: AngleMeasurementSource, first: Pick, from: Solid, second: Pick, to: Solid,
                              geometry: GeometryService) async throws -> Double {
        func direction(_ pick: Pick, on solid: Solid) async throws -> SIMD3<Double> {
            switch source {
            case .faces: try await geometry.plane(ofFace: pick.key, on: solid, meshOrdinal: pick.meshOrdinal).normal
            case .edges: try await geometry.lineDirection(ofEdge: pick.key, on: solid, meshOrdinal: pick.meshOrdinal)
            }
        }
        let a = try await direction(first, on: from)
        let b = try await direction(second, on: to)
        return source.angle(between: a, and: b)
    }

    static func measuredDistance(_ source: DistanceMeasurementSource, first: Pick, from: Solid, second: Pick, to: Solid,
                                 geometry: GeometryService) async throws -> MeasurementReading {
        let a: SIMD3<Double>, b: SIMD3<Double>
        switch source {
        case .sketchPoints: throw SketchError.invalid(source.requiredSelection)
        case .faces:
            let result = try await geometry.faceDistance(from, key: first.key, meshOrdinal: first.meshOrdinal,
                                                         to: to, targetKey: second.key, targetMeshOrdinal: second.meshOrdinal,
                                                         distinctOccurrences: first.version.bodyId != second.version.bodyId)
            return MeasurementReading(mode: .distance, magnitude: result.distance,
                                      span: .init(first: result.firstPoint, second: result.secondPoint))
        case .edges:
            let result = try await geometry.edgeDistance(from, key: first.key, meshOrdinal: first.meshOrdinal,
                                                         to: to, targetKey: second.key, targetMeshOrdinal: second.meshOrdinal,
                                                         distinctOccurrences: first.version.bodyId != second.version.bodyId)
            return MeasurementReading(mode: .distance, magnitude: result.distance,
                                      span: .init(first: result.firstPoint, second: result.secondPoint))
        case .vertexEdge, .vertexFace, .edgeFace:
            let partnerIsFirst = first.kind == source.partner
            let (subject, partner) = partnerIsFirst ? (second, first) : (first, second)
            let (subjectSolid, partnerSolid) = partnerIsFirst ? (to, from) : (from, to)
            let (distance, subjectPoint, partnerPoint): (Double, SIMD3<Double>, SIMD3<Double>)
            switch source {
            case .edgeFace:
                (distance, subjectPoint, partnerPoint) = try await geometry.edgeFaceDistance(
                    subjectSolid, edgeKey: subject.key, edgeMeshOrdinal: subject.meshOrdinal,
                    to: partnerSolid, faceKey: partner.key, faceMeshOrdinal: partner.meshOrdinal)
            case .vertexFace:
                (distance, subjectPoint, partnerPoint) = try await geometry.vertexFaceDistance(
                    subjectSolid, vertexKey: subject.key, vertexMeshOrdinal: subject.meshOrdinal,
                    to: partnerSolid, faceKey: partner.key, faceMeshOrdinal: partner.meshOrdinal)
            default:
                (distance, subjectPoint, partnerPoint) = try await geometry.vertexEdgeDistance(
                    subjectSolid, vertexKey: subject.key, vertexMeshOrdinal: subject.meshOrdinal,
                    to: partnerSolid, edgeKey: partner.key, edgeMeshOrdinal: partner.meshOrdinal)
            }
            let span = partnerIsFirst ? MeasurementReading.Span(first: partnerPoint, second: subjectPoint)
                : MeasurementReading.Span(first: subjectPoint, second: partnerPoint)
            return MeasurementReading(mode: .distance, magnitude: distance, span: span)
        case .vertices:
            (_, a) = try await geometry.measure(from, key: first.key, kind: .vertex, meshOrdinal: first.meshOrdinal)
            (_, b) = try await geometry.measure(to, key: second.key, kind: .vertex, meshOrdinal: second.meshOrdinal)
        case .circleCenters:
            a = try await geometry.circularEdgeCenter(from, key: first.key, meshOrdinal: first.meshOrdinal)
            b = try await geometry.circularEdgeCenter(to, key: second.key, meshOrdinal: second.meshOrdinal)
        }
        return MeasurementReading(mode: .distance, magnitude: simd_distance(a, b), span: .init(first: a, second: b))
    }
}
