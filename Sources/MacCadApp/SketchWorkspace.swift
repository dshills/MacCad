import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

final class SketchTools: ObservableObject {
    enum Tool: String, CaseIterable { case select = "Select", line = "Line", rectangle = "Rectangle", circle = "Circle", arc = "Arc" }
    @Published var tool = Tool.select
    @Published var selection: [SketchRef] = []
    @Published var guides: [Point2] = []
    var guideRefs: [SketchRef?] = []

    func choose(_ tool: Tool) {
        self.tool = tool
        guides = []
        guideRefs = []
    }

    func select(_ ref: SketchRef, additive: Bool) {
        if additive {
            if let index = selection.firstIndex(of: ref) { selection.remove(at: index) }
            else { selection.append(ref) }
        } else { selection = [ref] }
    }
}

struct SketchCanvas: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    @State private var hover: SketchRef?
    @State private var dragPoint: SketchRef?
    @State private var didDrag = false
    @State private var zoom = 1.0
    @State private var center = Point2(30, 20)

    var body: some View {
        GeometryReader { proxy in
            let plane = Paper(size: proxy.size, center: center, zoom: zoom)
            Canvas { context, size in
                drawGrid(context, plane)
                for entity in session.draft.entities {
                    var path = Path()
                    path.addLines(entity.curve.points.map(plane.screen))
                    let chosen = tools.selection.contains { $0.entityId == entity.id }
                    context.stroke(path, with: .color(chosen ? .orange : Color(red: 0.47, green: 0.83, blue: 0.94)),
                                   style: StrokeStyle(lineWidth: chosen ? 2.4 : 1.6, dash: entity.construction ? [5, 4] : []))
                }
                for (ref, point) in handles {
                    let picked = tools.selection.contains(ref) || hover == ref
                    let location = plane.screen(point)
                    let radius = picked ? 4.0 : 2.7
                    let marker = CGRect(x: location.x - radius, y: location.y - radius, width: 2 * radius, height: 2 * radius)
                    context.fill(Path(ellipseIn: marker), with: .color(picked ? .orange : .white.opacity(0.8)))
                }
                if !tools.guides.isEmpty {
                    var path = Path(); path.addLines(tools.guides.map(plane.screen))
                    context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4]))
                }
            }
            .contentShape(Rectangle())
            .background(Color(red: 0.045, green: 0.065, blue: 0.095))
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard tools.tool == .select, hypot(value.translation.width, value.translation.height) > 3 else { return }
                if !didDrag {
                    dragPoint = hits(at: value.startLocation, plane: plane).first(where: { $0.0 != .origin })?.0
                    didDrag = true
                }
                if let dragPoint, dragPoint != .origin {
                    document.applySketch(session.draft, drag: SketchSolver.Drag(dragPoint, to: plane.world(value.location)))
                }
            }.onEnded { value in
                if !didDrag { click(value.location, plane: plane) }
                didDrag = false
                dragPoint = nil
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hover = hits(at: location, plane: plane, preferOrigin: tools.tool != .select).first?.0
                case .ended: hover = nil
                }
            }
            .accessibilityLabel("Sketch drawing area")
            .overlay(alignment: .topLeading) {
                Text("\(session.name) · \(supportLabel)")
                    .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                    .padding(12)
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 8) {
                    Button { zoom = max(0.12, zoom / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch out")
                    Button { zoom = min(32, zoom * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch in")
                    Button("Fit") { fit() }.accessibilityLabel("Fit sketch")
                }
                .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7)).padding(10)
            }
        }
        .onAppear { fit() }
    }

    private var supportLabel: String {
        if case .datum(let plane) = session.support { return plane.rawValue }
        return "Planar face"
    }

    private var handles: [(SketchRef, Point2)] {
        [(.origin, .zero)] + session.draft.entities.flatMap { entity in
            [SketchRef.Role.start, .end, .center].compactMap { role in
                entity.curve.point(role).map { (SketchRef(entity.id, role), $0) }
            }
        }
    }

    private func fit() {
        let points = session.draft.entities.flatMap(\.curve.points)
        guard let first = points.first else { center = Point2(30, 20); zoom = 1; return }
        let low = points.reduce(first, simd_min), high = points.reduce(first, simd_max)
        center = (low + high) / 2
        zoom = min(32, 65 / max(2, simd_length(high - low)))
    }

    private func hits(at pt: CGPoint, plane: Paper, preferOrigin: Bool = false) -> [(SketchRef, Point2)] {
        let point = plane.world(pt)
        let candidates = handles.filter { simd_distance($0.1, point) * plane.scale <= 8 }
        return candidates.sorted {
            let a = simd_distance($0.1, point), b = simd_distance($1.1, point)
            if a != b { return a < b }
            if ($0.0 == .origin) != ($1.0 == .origin) {
                return preferOrigin ? $0.0 == .origin : $1.0 == .origin
            }
            if $0.0.entityId != $1.0.entityId { return ($0.0.entityId?.description ?? "") < ($1.0.entityId?.description ?? "") }
            return $0.0.role.rawValue < $1.0.role.rawValue
        }
    }

    private func click(_ location: CGPoint, plane: Paper) {
        let candidates = hits(at: location, plane: plane, preferOrigin: tools.tool != .select)
        let nearest = candidates.first
        let point = nearest?.1 ?? plane.world(location)
        if tools.tool == .select {
            let additive = NSEvent.modifierFlags.contains(.shift)
            if let nearest {
                let coincident = candidates.filter { simd_distance($0.1, nearest.1) * plane.scale <= 1 }
                if !additive, let selected = tools.selection.last,
                   let index = coincident.firstIndex(where: { $0.0 == selected }) {
                    tools.select(coincident[(index + 1) % coincident.count].0, additive: false)
                } else { tools.select(nearest.0, additive: additive) }
            } else if let entity = closestEntity(point, limit: 8 / plane.scale) {
                tools.select(SketchRef(entity, .entity), additive: additive)
            } else if !additive { tools.selection = [] }
            return
        }
        tools.guides.append(point)
        tools.guideRefs.append(nearest?.0)
        guard tools.guides.count == (tools.tool == .arc ? 3 : 2) else { return }
        defer { tools.guides = []; tools.guideRefs = [] }
        let a = tools.guides[0], b = tools.guides[1]
        var draft = session.draft
        do {
            switch tools.tool {
            case .select: return
            case .rectangle: try draft.rectangle(a, b)
            case .line: add(.line(a, b), snapped: [(0, .start), (1, .end)], to: &draft)
            case .circle: add(.circle(center: a, radius: simd_distance(a, b)), snapped: [(0, .center)], to: &draft)
            case .arc: add(try Curve.through(a, b, tools.guides[2]), snapped: [(0, .start), (2, .end)], to: &draft)
            }
            document.applySketch(draft)
        } catch { document.report(error) }
    }

    private func add(_ curve: Curve, snapped: [(Int, SketchRef.Role)], to draft: inout SketchDraft) {
        let entity = SketchEntity(curve)
        draft.entities.append(entity)
        for (index, role) in snapped {
            if let ref = tools.guideRefs[index] {
                draft.constraints.append(SketchConstraint(.coincident, [SketchRef(entity.id, role), ref]))
            }
        }
    }

    private func closestEntity(_ point: Point2, limit: Double) -> CADID? {
        var nearest = limit
        var id: CADID?
        for entity in session.draft.entities {
            let points = entity.curve.points
            for (a, b) in zip(points, points.dropFirst()) {
                let segment = b - a
                let t = min(1, max(0, simd_dot(point - a, segment) / max(1e-12, simd_length_squared(segment))))
                let distance = simd_distance(point, a + t * segment)
                if distance < nearest { nearest = distance; id = entity.id }
            }
        }
        return id
    }

    private func drawGrid(_ context: GraphicsContext, _ plane: Paper) {
        let interval = pow(10, ceil(log10(12 / plane.scale)))
        func grid(vertical: Bool) {
            let size = vertical ? plane.size.width : plane.size.height
            let origin = vertical ? plane.screen(.zero).x : plane.screen(.zero).y
            let step = interval * plane.scale
            let start = origin.truncatingRemainder(dividingBy: step)
            var path = Path()
            for value in stride(from: start, through: size, by: step) {
                path.move(to: vertical ? CGPoint(x: value, y: 0) : CGPoint(x: 0, y: value))
                path.addLine(to: vertical ? CGPoint(x: value, y: plane.size.height) : CGPoint(x: plane.size.width, y: value))
            }
            context.stroke(path, with: .color(.white.opacity(0.085)), lineWidth: 1)
        }
        grid(vertical: true); grid(vertical: false)
        let origin = plane.screen(.zero)
        var axes = Path()
        axes.move(to: CGPoint(x: 0, y: origin.y)); axes.addLine(to: CGPoint(x: plane.size.width, y: origin.y))
        axes.move(to: CGPoint(x: origin.x, y: 0)); axes.addLine(to: CGPoint(x: origin.x, y: plane.size.height))
        context.stroke(axes, with: .color(.white.opacity(0.32)), lineWidth: 1)
    }
}

private struct Paper {
    let size: CGSize
    let center: Point2
    let zoom: Double
    var scale: Double { max(1, min(size.width, size.height)) / 90 * zoom }
    func screen(_ p: Point2) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - center.x) * scale, y: size.height / 2 - (p.y - center.y) * scale)
    }
    func world(_ p: CGPoint) -> Point2 {
        center + Point2((p.x - size.width / 2) / scale, (size.height / 2 - p.y) / scale)
    }
}

struct SketchInspector: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    @State private var width = "60"
    @State private var height = "40"
    @State private var diameter = "10"
    @State private var kind = SketchConstraint.Kind.coincident
    @State private var dimension = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Edit Sketch").font(.headline)
            if let status = session.status { Label(status.rawValue, systemImage: "scope").font(.caption) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    drivingDimensions
                    precision
                    if !session.draft.entities.isEmpty {
                        DisclosureGroup("Entities") { entities }
                        DisclosureGroup("Constraints") { constraints }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = document.error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Finish Sketch", action: document.finishSketch).buttonStyle(.borderedProminent)
                    .disabled(document.isWorking)
            }
        }
        .padding(13)
    }

    private var precision: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Precision tools").font(.subheadline.weight(.semibold))
            HStack {
                TextField("Width", text: $width).accessibilityLabel("Rectangle width")
                TextField("Height", text: $height).accessibilityLabel("Rectangle height")
            }
            Button("Add Dimensioned Rectangle") {
                attempt {
                    var draft = session.draft
                    let w = try Dimensions.length(width, unit: document.unit)
                    let h = try Dimensions.length(height, unit: document.unit)
                    guard w > 0, h > 0 else { throw SketchError.invalid("Enter a positive width and height.") }
                    try draft.rectangle(.zero, Point2(w, h), dimensioned: true)
                    document.applySketch(draft)
                }
            }
            if tools.selection.filter({ session.draft.point($0) != nil }).count == 2
                || session.draft.dimensionedRectangleDiagonal != nil {
                HStack {
                    TextField("Diameter", text: $diameter).accessibilityLabel("Centered circle diameter")
                    Button("Centered Circle") { centeredCircle() }
                }
                Text("Uses two selected points or the opposite corners of the first dimensioned rectangle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var drivingDimensions: some View {
        let scalar = session.draft.constraints.filter { $0.kind.hasScalar }
        if !scalar.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("Driving dimensions").font(.subheadline.weight(.semibold))
                ForEach(scalar) { constraint in
                    constraintLine(constraint)
                }
                Divider()
            }
        }
    }

    private var entities: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                HStack {
                    Button("\(entity.curve.kind.rawValue.capitalized) \(index + 1)") {
                        tools.select(SketchRef(entity.id, .entity), additive: NSEvent.modifierFlags.contains(.shift))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(tools.selection.contains { $0.entityId == entity.id } ? Color.orange : Color.primary)
                    Spacer()
                    Button {
                        var draft = session.draft
                        if let match = draft.entities.firstIndex(where: { $0.id == entity.id }) {
                            draft.entities[match].construction.toggle()
                            document.applySketch(draft)
                        }
                    } label: { Image(systemName: entity.construction ? "line.diagonal" : "pencil.line") }
                    .help("Toggle construction geometry").accessibilityLabel("Construction for \(entity.curve.kind.rawValue) \(index + 1)")
                    Button {
                        var draft = session.draft; draft.delete(entity.id)
                        tools.selection.removeAll { $0.entityId == entity.id }
                        document.applySketch(draft)
                    } label: { Image(systemName: "trash") }
                    .help("Delete entity").accessibilityLabel("Delete \(entity.curve.kind.rawValue) \(index + 1)")
                }
            }
        }
    }

    private var constraints: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Add constraint", selection: $kind) {
                ForEach(SketchConstraint.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if kind.hasScalar { TextField("Value", text: $dimension).accessibilityLabel("New driving dimension") }
            Button("Constrain Selection") { addConstraint() }.disabled(tools.selection.isEmpty)
            ForEach(session.draft.constraints.filter { !$0.kind.hasScalar }) { constraint in
                constraintLine(constraint)
            }
        }
    }

    private func constraintLine(_ constraint: SketchConstraint) -> some View {
        ConstraintLine(constraint: constraint, label: label(constraint), unit: document.unit) { replacement in
            var draft = session.draft
            if let index = draft.constraints.firstIndex(where: { $0.id == constraint.id }) {
                if let replacement { draft.constraints[index] = replacement }
                else { draft.constraints.remove(at: index) }
                document.applySketch(draft)
            }
        } onError: { document.report($0) }
    }

    private func label(_ constraint: SketchConstraint) -> String {
        if constraint.kind == .length,
           let id = constraint.refs.first?.entityId,
           let entity = session.draft.entities.first(where: { $0.id == id }),
           case .line(let a, let b) = entity.curve {
            if abs(a.y - b.y) < 1e-6 { return "Width" }
            if abs(a.x - b.x) < 1e-6 { return "Height" }
        }
        return constraint.kind.title
    }

    private func centeredCircle() {
        attempt {
            var draft = session.draft
            let radius = try Dimensions.length(diameter, unit: document.unit) / 2
            let points = tools.selection.filter { session.draft.point($0) != nil }
            if points.count == 2 {
                try draft.centeredCircle(between: points[0], and: points[1], radius: radius)
            } else {
                guard let (first, opposite) = draft.dimensionedRectangleDiagonal else {
                    throw SketchError.invalid("Select two opposite sketch points.")
                }
                try draft.centeredCircle(between: first, and: opposite, radius: radius)
            }
            document.applySketch(draft)
        }
    }

    private func addConstraint() {
        attempt {
            var constraint = SketchConstraint(kind, tools.selection)
            if kind == .fixPoint, let first = constraint.refs.first, let position = session.draft.point(first) {
                constraint.value = .point(position)
            } else if kind.hasScalar {
                constraint.value = .scalar(try kind == .angle ? Dimensions.angle(dimension) : Dimensions.length(dimension, unit: document.unit))
            }
            var draft = session.draft
            draft.constraints.append(constraint)
            document.applySketch(draft)
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action() } catch { document.report(error) }
    }
}

private struct ConstraintLine: View {
    let constraint: SketchConstraint
    let label: String
    let unit: LengthUnit
    let apply: (SketchConstraint?) -> Void
    let onError: (Error) -> Void
    @State private var draft = ""

    var body: some View {
        HStack {
            Text(label).lineLimit(1)
            Spacer()
            if case .scalar = constraint.value {
                TextField(label, text: $draft)
                    .accessibilityIdentifier("dimension-\(label.lowercased())")
                    .frame(width: 68)
                    .onSubmit(commit)
                Button(action: commit) { Image(systemName: "checkmark.circle") }
                    .help("Apply \(label.lowercased())").accessibilityLabel("Apply \(label.lowercased())")
            }
            Button { apply(nil) } label: { Image(systemName: "xmark.circle") }
                .help("Remove constraint").accessibilityLabel("Remove \(label.lowercased()) constraint")
        }
        .font(.caption)
        .onAppear(perform: reload)
        .onChange(of: constraint) { _, _ in reload() }
        .onChange(of: unit) { _, _ in reload() }
    }

    private func reload() {
        guard case .scalar(let amount) = constraint.value else { return }
        draft = constraint.kind == .angle
            ? "\((amount * 180 / .pi).formatted(.number.precision(.fractionLength(0...6)))) deg"
            : Dimensions.format(amount, unit: unit)
    }

    private func commit() {
        var proposed = constraint
        do {
            if case .scalar(let old) = constraint.value, constraint.kind != .angle,
               Dimensions.format(old, unit: unit) == draft { return }
            proposed.value = .scalar(try constraint.kind == .angle ? Dimensions.angle(draft) : Dimensions.length(draft, unit: unit))
            apply(proposed)
        } catch { onError(error) }
    }
}
