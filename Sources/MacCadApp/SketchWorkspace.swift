import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

extension SketchEntity {
    var pointHandles: [(reference: SketchRef, position: Point2)] {
        [SketchRef.Role.start, .end, .center].compactMap { role in
            curve.point(role).map { (SketchRef(id, role), $0) }
        }
    }
}

@MainActor
final class SketchTools: ObservableObject {
    struct DimensionRequest: Identifiable {
        let choice: SketchDraft.ConstraintChoice
        let menu: UUID
        let id = UUID()
    }

    enum Tool: String, CaseIterable {
        case select = "Select", line = "Line", rectangle = "Rectangle", circle = "Circle", arc = "Arc", trim = "Trim"

        var icon: String {
            switch self {
            case .select: "cursorarrow"
            case .line: "line.diagonal"
            case .rectangle: "rectangle"
            case .circle: "circle"
            case .arc: "point.topleft.down.to.point.bottomright.curvepath"
            case .trim: "scissors"
            }
        }

        var prompts: [String] {
            switch self {
            case .select: ["Select geometry or drag a point"]
            case .line: ["Place the start point", "Place the end point"]
            case .rectangle: ["Place the first corner", "Place the opposite corner"]
            case .circle: ["Place the center", "Set the radius"]
            case .arc: ["Place the start point", "Place a point on the arc", "Place the end point"]
            case .trim: ["Click the span to remove"]
            }
        }
    }
    @Published var tool = Tool.select
    @Published var selection: [SketchRef] = []
    @Published var guides: [Point2] = []
    @Published var pendingTrim: SketchTrim?
    @Published var dimensionRequest: DimensionRequest?
    @Published var highlightedConstraint: CADID?
    @Published var highlightedReference: SketchRef?
    @Published var focusedConstraint: CADID?
    @Published private(set) var focusRequest = UUID()
    @Published private(set) var toolActivation = UUID()
    @Published private(set) var cancellation = UUID()
    var guideRefs: [SketchRef?] = []

    func choose(_ tool: Tool) {
        self.tool = tool
        guides = []
        guideRefs = []
        pendingTrim = nil
        toolActivation = UUID()
    }

    func cancelInteraction() {
        if dimensionRequest != nil {
            dimensionRequest = nil
        } else if pendingTrim != nil {
            pendingTrim = nil
        } else if tool != .select {
            choose(.select)
        } else {
            clearSelection()
        }
        cancellation = UUID()
    }

    func reset() {
        choose(.select)
        dimensionRequest = nil
        clearSelection()
    }

    func clearSelection() {
        selection = []
        focusedConstraint = nil
        highlightedConstraint = nil
        highlightedReference = nil
    }

    func select(_ ref: SketchRef, additive: Bool) {
        focusedConstraint = nil
        if additive {
            if let index = selection.firstIndex(of: ref) { selection.remove(at: index) }
            else { selection.append(ref) }
        } else { selection = [ref] }
    }

    func focus(_ constraint: CADID) {
        focusedConstraint = constraint
        focusRequest = UUID()
    }
}

struct SketchCanvas: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    let active: Bool
    @State private var hover: SketchRef?
    @State private var trimCursor: CGPoint?
    @State private var guidePoint: Point2?
    @State private var dragPoint: SketchRef?
    @State private var panStart: Point2?
    @State private var didDrag = false
    @State private var zoom = 1.0
    @State private var center = Point2(30, 20)
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        GeometryReader { proxy in
            let plane = Paper(size: proxy.size, center: center, zoom: zoom)
            let marks = SketchDimensionMark.layout(for: session.draft, in: plane, unit: document.unit,
                                                   active: activeConstraint)
            let trim = tools.pendingTrim ?? trimCursor.flatMap { try? previewTrim(at: $0, plane: plane) }
            let rejection = document.rejectedSketchEdit
            ZStack(alignment: .topLeading) {
                drawing(plane, marks: marks, trim: trim, rejection: rejection)
                if tools.tool == .select {
                    ForEach(marks) { mark in
                        let active = mark.id == activeConstraint
                        Button { tools.focus(mark.id) } label: {
                            Group {
                                if mark.fixedPoint {
                                    Image(systemName: "lock")
                                } else {
                                    Text(mark.label)
                                        .lineLimit(1)
                                        .padding(.horizontal, 5).padding(.vertical, 3)
                                }
                            }
                            .font(.system(.caption, design: .monospaced).weight(active ? .semibold : .regular))
                            .foregroundStyle(rejection?.constraints.contains(mark.id) == true
                                             ? style.invalid : mark.angular ? style.count : style.linear)
                            .frame(width: mark.labelSize.width, height: mark.labelSize.height)
                            .background(active ? style.window : style.paper.opacity(0.92), in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(mark.fixedPoint ? "Edit fixed point coordinates"
                              : mark.kind.hasScalar ? "Edit \(mark.kind.title.lowercased())" : "Show \(mark.kind.title.lowercased())")
                        .accessibilityLabel(mark.fixedPoint ? "Edit fixed point coordinates"
                                            : mark.kind.hasScalar ? mark.label : mark.kind.title)
                        .onHover { hovering in
                            if hovering { tools.highlightedConstraint = mark.id }
                            else if tools.highlightedConstraint == mark.id { tools.highlightedConstraint = nil }
                        }
                        .position(mark.labelPosition)
                    }
                }
            }
            .background {
                if active {
                    SketchNavigationInput(pan: { delta in
                        updateViewport(Paper(size: plane.size, center: center, zoom: zoom).panned(by: delta))
                    }, magnify: { factor, anchor in
                        updateViewport(Paper(size: plane.size, center: center, zoom: zoom).magnified(by: factor, around: anchor))
                    })
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(session.name) · \(supportLabel)").foregroundStyle(style.secondary).allowsHitTesting(false)
                    if let pendingTrim = tools.pendingTrim {
                        trimReview(pendingTrim)
                    } else if tools.tool != .select {
                        Text(trimPrompt(trim) ?? tools.tool.prompts[min(tools.guides.count, tools.tool.prompts.count - 1)])
                            .foregroundStyle(style.ink)
                            .allowsHitTesting(false)
                    }
                }
                .font(.caption.weight(.medium)).padding(12)
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 3) {
                    ForEach(SketchTools.Tool.allCases, id: \.self) { tool in
                        let active = tools.tool == tool
                        Button { tools.choose(tool) } label: {
                            Image(systemName: tool.icon)
                                .frame(width: 30, height: 26)
                                .foregroundStyle(active ? style.linear : style.ink)
                                .background(active ? style.linear.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .disabled(!document.canChooseSketchTool)
                        .help(tool.rawValue)
                        .accessibilityLabel(tool.rawValue)
                        .accessibilityAddTraits(active ? [.isSelected] : [])
                    }
                    Divider().frame(height: 18).padding(.horizontal, 3)
                    SketchConstraintMenu(document: document, tools: tools, session: session)
                        .controlSize(.small)
                        .padding(.leading, 3)
                }
                .padding(5)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style.ink.opacity(0.08)))
                .padding(.bottom, 11)
            }
            .overlay(alignment: proxy.size.width < 620 ? .topTrailing : .bottomTrailing) {
                HStack(spacing: 8) {
                    let midpoint = CGPoint(x: plane.size.width / 2, y: plane.size.height / 2)
                    Button { updateViewport(plane.magnified(by: 1 / 1.25, around: midpoint)) } label: { Image(systemName: "minus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch out")
                    Button { updateViewport(plane.magnified(by: 1.25, around: midpoint)) } label: { Image(systemName: "plus.magnifyingglass") }
                        .accessibilityLabel("Zoom sketch in")
                    Button("Fit") { fit() }.accessibilityLabel("Fit sketch")
                }
                .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7)).padding(10)
            }
        }
        .onAppear { fit() }
        .onChange(of: document.sketchFitRequest) { _, _ in fit() }
        .onChange(of: tools.toolActivation) { _, _ in
            hover = nil
            guidePoint = nil
            trimCursor = nil
        }
        .onChange(of: tools.cancellation) { _, _ in
            hover = nil
            guidePoint = nil
            trimCursor = nil
            dragPoint = nil
            panStart = nil
        }
        .onChange(of: active) { _, active in
            if !active {
                hover = nil
                guidePoint = nil
                trimCursor = nil
                tools.pendingTrim = nil
                dragPoint = nil
                panStart = nil
                didDrag = false
                tools.highlightedConstraint = nil
                tools.highlightedReference = nil
            }
        }
    }

    private var activeConstraint: CADID? { tools.highlightedConstraint ?? tools.focusedConstraint }

    private func drawing(_ plane: Paper, marks: [SketchDimensionMark], trim: SketchTrim?, rejection: RejectedSketchEdit?) -> some View {
        let style = style
        let related = session.draft.constraints.first { $0.id == activeConstraint }?.refs ?? []
        let hoveredHandle = hover
        let drawingToolActive = tools.tool != .select
        let emphasized = Set(tools.selection + related + [tools.highlightedReference, hoveredHandle].compactMap { $0 })
        let relatedEntities = Set(related.compactMap(\.entityId))
        return Canvas { context, _ in
            drawGrid(context, plane)
            if let outline = session.supportOutline {
                var path = Path()
                for segment in outline.segments {
                    path.move(to: plane.screen(segment.start))
                    path.addLine(to: plane.screen(segment.end))
                }
                context.stroke(path, with: .color(style.secondary.opacity(0.68)), lineWidth: 1)
            }
            for entity in session.draft.entities {
                let chosen = tools.selection.contains { $0.entityId == entity.id }
                    || tools.highlightedReference?.entityId == entity.id || relatedEntities.contains(entity.id)
                let invalid = document.profileIssues.contains(entity.id.description)
                    || rejection?.entities.contains(entity.id) == true
                context.stroke(plane.path(for: entity.curve), with: .color(invalid ? style.invalid : chosen ? style.linear : style.ink),
                               style: StrokeStyle(lineWidth: invalid || chosen ? 2.4 : 1.6,
                                                  dash: entity.construction ? [5, 4] : []))
            }
            if let trim {
                context.stroke(plane.path(for: trim.removed), with: .color(style.invalid),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            func drawHandle(_ ref: SketchRef, _ point: Point2, emphasized: Bool) {
                let location = plane.screen(point)
                if drawingToolActive, hoveredHandle == ref {
                    let halo = CGRect(x: location.x - 7, y: location.y - 7, width: 14, height: 14)
                    context.stroke(Path(ellipseIn: halo), with: .color(style.linear), lineWidth: 1.5)
                }
                let radius = emphasized ? 4.0 : 2.7
                let marker = CGRect(x: location.x - radius, y: location.y - radius, width: 2 * radius, height: 2 * radius)
                context.fill(Path(ellipseIn: marker), with: .color(emphasized ? style.linear : style.ink.opacity(0.72)))
            }
            let markers = handles
            for (ref, point) in markers where !emphasized.contains(ref) { drawHandle(ref, point, emphasized: false) }
            for (ref, point) in markers where emphasized.contains(ref) { drawHandle(ref, point, emphasized: true) }
            if tools.tool == .select {
                for mark in marks {
                    let color = if rejection?.constraints.contains(mark.id) == true { style.invalid }
                    else { mark.angular ? style.count : style.linear }
                    let active = mark.id == activeConstraint
                    context.stroke(mark.path, with: .color(color.opacity(active ? 1 : 0.68)),
                                   lineWidth: active ? 1.5 : 1)
                }
            }
            if !tools.guides.isEmpty {
                context.stroke(guidePath(in: plane), with: .color(style.count), style: StrokeStyle(lineWidth: 1, dash: [4]))
                for point in tools.guides {
                    let p = plane.screen(point)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                                 with: .color(style.count))
                }
            }
        }
            .contentShape(Rectangle())
            .background(style.paper)
            .gesture(SpatialTapGesture().onEnded {
                if !ViewportNavigation.spaceHeld { click($0.location, plane: plane) }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { value in
                if !didDrag {
                    didDrag = true
                    if ViewportNavigation.spaceHeld || NSEvent.modifierFlags.contains(.shift) {
                        panStart = plane.center
                    } else if tools.tool == .select {
                        dragPoint = hits(at: value.startLocation, plane: plane).first(where: { $0.0 != .origin })?.0
                    }
                }
                if let panStart {
                    let start = Paper(size: plane.size, center: panStart, zoom: plane.zoom)
                    updateViewport(start.panned(by: value.translation))
                } else {
                    updateDraggedPoint(at: value.location, plane: plane)
                }
            }.onEnded { value in
                updateDraggedPoint(at: value.location, plane: plane)
                didDrag = false
                dragPoint = nil
                panStart = nil
            })
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    if tools.tool == .trim {
                        trimCursor = location
                        return
                    }
                    let hit = hits(at: location, plane: plane, preferOrigin: tools.tool != .select).first
                    hover = hit?.0
                    guidePoint = hit?.1 ?? plane.world(location)
                case .ended:
                    hover = nil
                    guidePoint = nil
                    trimCursor = nil
                }
            }
            .accessibilityLabel("Sketch drawing area")
    }

    private func guidePath(in plane: Paper) -> Path {
        var points = tools.guides
        guard let anchor = points.first, let guidePoint else {
            return Path { $0.addLines(points.map(plane.screen)) }
        }
        switch tools.tool {
        case .select, .line, .trim:
            points = [anchor, guidePoint]
        case .rectangle:
            points = [anchor, Point2(guidePoint.x, anchor.y), guidePoint, Point2(anchor.x, guidePoint.y), anchor]
        case .circle:
            return plane.path(for: .circle(center: anchor, radius: simd_distance(anchor, guidePoint)))
        case .arc:
            if points.count == 2, let arc = try? Curve.through(anchor, points[1], guidePoint),
               arc.isValid(in: session.draft.coordinateSpace) {
                return plane.path(for: arc)
            }
            points.append(guidePoint)
        }
        return Path { $0.addLines(points.map(plane.screen)) }
    }

    private var supportLabel: String {
        if case .datum(let plane) = session.support { return plane.rawValue }
        return "Planar face"
    }

    private var handles: [(SketchRef, Point2)] {
        [(.origin, .zero)] + session.draft.entities.flatMap(\.pointHandles)
    }

    private func fit() {
        let points = session.draft.entities.flatMap(\.curve.points)
        let low: Point2, high: Point2
        if let first = points.first {
            low = points.reduce(first, simd_min)
            high = points.reduce(first, simd_max)
        } else if let outline = session.supportOutline {
            low = outline.minimum
            high = outline.maximum
        } else {
            center = Point2(30, 20)
            zoom = 1
            return
        }
        center = (low + high) / 2
        zoom = Paper.clampedZoom(65 / max(0.001, simd_length(high - low)))
    }

    private func updateViewport(_ paper: Paper) {
        center = paper.center
        zoom = paper.zoom
        hover = nil
        guidePoint = nil
        trimCursor = nil
    }

    private func hits(at pt: CGPoint, plane: Paper, preferOrigin: Bool = false) -> [(SketchRef, Point2)] {
        plane.pointHits(handles, at: pt, preferOrigin: preferOrigin)
    }

    private func updateDraggedPoint(at location: CGPoint, plane: Paper) {
        guard let dragPoint else { return }
        // Allow one macOS point of cursor quantization at any sketch zoom.
        document.dragSketchPoint(dragPoint, to: plane.world(location), cursorTolerance: 1 / plane.scale)
    }

    private func click(_ location: CGPoint, plane: Paper) {
        if tools.tool == .trim {
            do {
                let trim = try previewTrim(at: location, plane: plane)
                if trim.releasedConstraints.isEmpty {
                    tools.pendingTrim = nil
                    document.trimSketch(trim, releasingConstraints: false)
                } else {
                    tools.pendingTrim = trim
                }
            } catch {
                tools.pendingTrim = nil
                document.report(error)
            }
            return
        }
        let candidates = hits(at: location, plane: plane, preferOrigin: tools.tool != .select)
        let nearest = candidates.first
        let point = nearest?.1 ?? plane.world(location)
        if tools.tool == .select {
            select(at: location, plane: plane, points: candidates)
            return
        }
        tools.guides.append(point)
        tools.guideRefs.append(nearest?.0)
        let tool = tools.tool
        guard tools.guides.count == (tool == .arc ? 3 : 2) else { return }
        let guides = tools.guides
        let references = tools.guideRefs
        tools.choose(tool)
        document.editSketch { draft in
            let points = guides.enumerated().map { index, point in
                references[index].flatMap(draft.point) ?? point
            }
            let a = points[0], b = points[1]
            switch tool {
            case .select, .trim: return
            case .rectangle: try draft.rectangle(a, b, snapA: references[0], snapB: references[1])
            case .line:
                Self.add(.line(a, b), start: references[0], end: references[1], to: &draft)
            case .circle:
                Self.add(.circle(center: a, radius: simd_distance(a, b)), center: references[0], to: &draft)
            case .arc:
                Self.add(try Curve.through(a, b, points[2]), start: references[0], end: references[2], to: &draft)
            }
        }
    }

    private func previewTrim(at location: CGPoint, plane: Paper) throws -> SketchTrim {
        let point = plane.world(location)
        guard let curve = closestEntity(point, limit: 8 / plane.scale) else {
            throw SketchError.invalid("Click a sketch curve to trim.")
        }
        return try session.draft.previewTrim(curve.id, near: point)
    }

    private func trimPrompt(_ trim: SketchTrim?) -> String? {
        guard let trim, !trim.releasedConstraints.isEmpty else { return nil }
        return "Click to review the affected constraints."
    }

    private func trimReview(_ trim: SketchTrim) -> some View {
        let labels = trim.releasedConstraints.map(\.kind.title).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 7) {
            Text("This trim removes \(labels).")
            HStack(spacing: 8) {
                Button("Keep Span") {
                    tools.pendingTrim = nil
                    trimCursor = nil
                }
                Button("Trim and Remove Constraints") {
                    tools.pendingTrim = nil
                    trimCursor = nil
                    document.trimSketch(trim, releasingConstraints: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(style.invalid)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
    }

    private func select(at location: CGPoint, plane: Paper, points: [(SketchRef, Point2)]) {
        let additive = (NSApp.currentEvent?.modifierFlags ?? []).union(NSEvent.modifierFlags).contains(.shift)
        let cursor = plane.world(location)
        let curve = closestEntity(cursor, limit: 8 / plane.scale)
        if let nearest = plane.preferredPoint(from: points, at: cursor, curveDistance: curve?.distance) {
            let coincident = points.filter { simd_distance($0.1, nearest.1) * plane.scale <= 1 }
            if !additive, let selected = tools.selection.last,
               let index = coincident.firstIndex(where: { $0.0 == selected }) {
                tools.select(coincident[(index + 1) % coincident.count].0, additive: false)
            } else { tools.select(nearest.0, additive: additive) }
        } else if let curve {
            tools.select(SketchRef(curve.id, .entity), additive: additive)
        } else if !additive {
            tools.clearSelection()
        }
    }

    private static func add(_ curve: Curve, start: SketchRef? = nil, end: SketchRef? = nil,
                            center: SketchRef? = nil, to draft: inout SketchDraft) {
        let entity = SketchEntity(curve)
        draft.entities.append(entity)
        let snaps: [(SketchRef.Role, SketchRef?)] = [(.start, start), (.end, end), (.center, center)]
        for (role, reference) in snaps {
            if let reference {
                draft.constraints.append(SketchConstraint(.coincident, [SketchRef(entity.id, role), reference]))
            }
        }
    }

    private func closestEntity(_ point: Point2, limit: Double) -> (id: CADID, distance: Double)? {
        var nearest: (CADID, Double)?
        for entity in session.draft.entities {
            let distance = entity.curve.distance(to: point)
            if distance <= limit, nearest.map({ distance < $0.1 }) ?? true {
                nearest = (entity.id, distance)
            }
        }
        return nearest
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
            context.stroke(path, with: .color(style.ink.opacity(0.085)), lineWidth: 1)
        }
        grid(vertical: true); grid(vertical: false)
        let origin = plane.screen(.zero)
        var axes = Path()
        axes.move(to: CGPoint(x: 0, y: origin.y)); axes.addLine(to: CGPoint(x: plane.size.width, y: origin.y))
        axes.move(to: CGPoint(x: origin.x, y: 0)); axes.addLine(to: CGPoint(x: origin.x, y: plane.size.height))
        context.stroke(axes, with: .color(style.ink.opacity(0.32)), lineWidth: 1)
    }
}

struct Paper {
    static let pointHitRadius: CGFloat = 8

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

    func pointHits(_ handles: [(SketchRef, Point2)], at cursor: CGPoint,
                   preferOrigin: Bool) -> [(SketchRef, Point2)] {
        let visible = CGRect(origin: .zero, size: size)
        return handles.compactMap { handle -> (ref: SketchRef, point: Point2, distance: CGFloat)? in
            let point = screen(handle.1)
            guard visible.contains(point) else { return nil }
            let distance = hypot(point.x - cursor.x, point.y - cursor.y)
            return distance <= Self.pointHitRadius ? (handle.0, handle.1, distance) : nil
        }.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if ($0.ref == .origin) != ($1.ref == .origin) {
                return preferOrigin ? $0.ref == .origin : $1.ref == .origin
            }
            if $0.ref.entityId != $1.ref.entityId {
                return ($0.ref.entityId?.description ?? "") < ($1.ref.entityId?.description ?? "")
            }
            return $0.ref.role.rawValue < $1.ref.role.rawValue
        }.map { ($0.ref, $0.point) }
    }

    func preferredPoint(from hits: [(SketchRef, Point2)], at cursor: Point2,
                        curveDistance: Double?) -> (SketchRef, Point2)? {
        guard let nearest = hits.first else { return nil }
        if let curveDistance, (simd_distance(nearest.1, cursor) - curveDistance) * scale > 1 { return nil }
        return nearest
    }

    static func clampedZoom(_ value: Double) -> Double { min(65_000, max(0.0001, value)) }

    func panned(by delta: CGSize) -> Paper {
        Paper(size: size, center: center + Point2(-delta.width, delta.height) / scale, zoom: zoom)
    }

    func magnified(by factor: Double, around anchor: CGPoint) -> Paper {
        let changed = Paper(size: size, center: center, zoom: Self.clampedZoom(zoom * factor))
        return Paper(size: size, center: center + world(anchor) - changed.world(anchor), zoom: changed.zoom)
    }

    func path(for curve: Curve) -> Path {
        Path { path in
            for span in curveSpans(for: curve) {
                guard let first = span.first else { continue }
                path.move(to: first)
                for point in span.dropFirst() { path.addLine(to: point) }
            }
        }
    }

    func curveSpans(for curve: Curve) -> [[CGPoint]] {
        let center: Point2, radius: Double, start: Double, sweep: Double
        switch curve {
        case .line(let a, let b): return [[screen(a), screen(b)]]
        case .circle(let c, let r): (center, radius, start, sweep) = (c, r, 0, 2 * .pi)
        case .arc(let c, let r, let a, let s): (center, radius, start, sweep) = (c, r, a, s)
        }
        let origin = screen(center)
        let projectedRadius = radius * scale
        let length = abs(sweep)
        guard projectedRadius > 0, projectedRadius.isFinite, length > 0, length.isFinite else { return [] }
        let direction = sweep > 0 ? 1.0 : -1.0
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -3, dy: -3)
        func point(at progress: Double) -> CGPoint {
            let angle = start + direction * progress
            return CGPoint(x: origin.x + projectedRadius * cos(angle), y: origin.y - projectedRadius * sin(angle))
        }

        // Clip the analytic curve first so close inspection never samples an entire offscreen circle.
        var stops = [0.0, length]
        func addStop(at angle: Double) {
            let progress = Curve.positiveAngle(direction * (angle - start))
            if progress > 0, progress < length { stops.append(progress) }
        }
        for edge in [visible.minX, visible.maxX] {
            let cosine = (edge - origin.x) / projectedRadius
            if (-1...1).contains(cosine) {
                let angle = acos(cosine)
                addStop(at: angle)
                addStop(at: -angle)
            }
        }
        for edge in [visible.minY, visible.maxY] {
            let sine = (origin.y - edge) / projectedRadius
            if (-1...1).contains(sine) {
                let angle = asin(sine)
                addStop(at: angle)
                addStop(at: .pi - angle)
            }
        }
        stops.sort()
        var runs: [ClosedRange<Double>] = []
        for (lower, upper) in zip(stops, stops.dropFirst()) where upper > lower {
            guard visible.contains(point(at: (lower + upper) / 2)) else { continue }
            if let last = runs.last, last.upperBound == lower {
                runs[runs.count - 1] = last.lowerBound...upper
            } else {
                runs.append(lower...upper)
            }
        }

        // Sagitta = 2R sin²(step/4), evaluated without subtracting nearly equal numbers.
        let step = min(.pi / 2, 4 * asin(sqrt(min(1, 0.25 / (2 * projectedRadius)))))
        return runs.map { run in
            let extent = run.upperBound - run.lowerBound
            let segments = max(1, Int(ceil(extent / step)))
            return (0...segments).map { point(at: run.lowerBound + extent * Double($0) / Double(segments)) }
        }
    }
}

struct SketchInspector: View {
    private enum Input {
        case width, height, centeredDiameter, centerX, centerY, positionedDiameter
    }

    private struct InputIssue: LocalizedError {
        let field: Input
        let message: String
        var errorDescription: String? { message }
    }

    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    @State private var width = "60"
    @State private var height = "40"
    @State private var diameter = "10"
    @State private var circleX = "10"
    @State private var circleY = "10"
    @State private var positionedDiameter = "6"
    @State private var inputIssue: InputIssue?
    @State private var dimensionDrafts: [CADID: SketchDimensionDraft] = [:]
    @State private var dimensionFailure: SketchDimensionDraft.Failure?
    @State private var expandedPoints: Set<CADID> = []
    @State private var constraintsExpanded = false
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Edit Sketch").font(.headline)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        drivingDimensions
                        precision
                        DisclosureGroup("Entities") { entities }
                        if !session.draft.entities.isEmpty {
                            DisclosureGroup("Constraints", isExpanded: $constraintsExpanded) { constraints }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: tools.focusRequest) { _, _ in
                    guard let id = tools.focusedConstraint,
                          let constraint = session.draft.constraints.first(where: { $0.id == id }) else { return }
                    if !constraint.kind.hasScalar, constraint.kind != .fixPoint {
                        constraintsExpanded = true
                        Task { @MainActor in
                            await Task.yield()
                            scroll.scrollTo(id)
                        }
                    } else {
                        scroll.scrollTo(id, anchor: .top)
                    }
                }
            }
            if let message = inputIssue?.message ?? document.error ?? document.rejectedSketchEdit?.message {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel Sketch", action: document.cancelSketchEditing)
                Spacer()
                Button("Finish Sketch", action: finish).buttonStyle(.borderedProminent)
                    .disabled(document.isWorking)
            }
        }
        .padding(13)
        .onChange(of: session.draft.constraints) { _, constraints in
            let current = Dictionary(uniqueKeysWithValues: constraints.map { ($0.id, $0) })
            dimensionDrafts = dimensionDrafts.filter { id, draft in
                guard let constraint = current[id] else { return false }
                do {
                    guard let edit = try draft.edit(for: constraint, unit: document.unit),
                          let value = edit.applying(to: constraint.value) else { return false }
                    return value != constraint.value
                } catch {
                    return true
                }
            }
            if let dimensionFailure, dimensionDrafts[dimensionFailure.constraint] == nil { self.dimensionFailure = nil }
        }
        .onChange(of: document.unit) { _, _ in
            dimensionDrafts = [:]
            dimensionFailure = nil
        }
    }

    private func finish() {
        do {
            var changes: [CADID: SketchDimensionEdit] = [:]
            for constraint in session.draft.constraints {
                guard let draft = dimensionDrafts[constraint.id],
                      let edit = try draft.edit(for: constraint, unit: document.unit) else { continue }
                changes[constraint.id] = edit
            }
            dimensionFailure = nil
            document.finishSketch(applying: changes)
        } catch let failure as SketchDimensionDraft.Failure {
            dimensionFailure = failure
            tools.focus(failure.constraint)
        } catch { document.report(error) }
    }

    private var precision: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Precision tools").font(.subheadline.weight(.semibold))
            HStack {
                numericField("Width", value: $width, input: .width).accessibilityLabel("Rectangle width")
                numericField("Height", value: $height, input: .height).accessibilityLabel("Rectangle height")
            }
            Button("Add Dimensioned Rectangle") {
                attempt {
                    let w = try length(width, field: .width, label: "width", range: 0.001...100_000)
                    let h = try length(height, field: .height, label: "height", range: 0.001...100_000)
                    document.editSketch { draft in
                        try draft.rectangle(.zero, Point2(w, h), dimensioned: true)
                    }
                }
            }
            if tools.selection.filter({ session.draft.point($0) != nil }).count == 2
                || session.draft.dimensionedRectangleDiagonal != nil {
                HStack {
                    numericField("Diameter", value: $diameter, input: .centeredDiameter).accessibilityLabel("Centered circle diameter")
                    Button("Centered Circle") { centeredCircle() }
                }
                Text("Uses two selected points or the opposite corners of the first dimensioned rectangle.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Positioned Circle") {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Center X")
                        numericField("Center X", value: $circleX, input: .centerX).labelsHidden()
                    }
                    GridRow {
                        Text("Center Y")
                        numericField("Center Y", value: $circleY, input: .centerY).labelsHidden()
                    }
                    GridRow {
                        Text("Diameter")
                        numericField("Circle diameter", value: $positionedDiameter, input: .positionedDiameter).labelsHidden()
                    }
                }
                Button("Add Positioned Circle", action: positionedCircle)
            }
        }
    }

    @ViewBuilder private var drivingDimensions: some View {
        let dimensions = session.draft.constraints.filter { $0.kind.hasScalar || $0.kind == .fixPoint }
        if !dimensions.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text("Driving dimensions").font(.subheadline.weight(.semibold))
                ForEach(dimensions) { constraint in
                    constraintLine(constraint).id(constraint.id)
                }
                Divider()
            }
        }
    }

    private var entities: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                referenceSelection("Origin", reference: .origin, highlighted: tools.selection.contains(.origin))
            }
            .onHover { highlight(.origin, hovering: $0) }
            ForEach(Array(session.draft.entities.enumerated()), id: \.element.id) { index, entity in
                let title = "\(entity.curve.kind.rawValue.capitalized) \(index + 1)"
                let reference = SketchRef(entity.id, .entity)
                let expanded = Binding(get: { expandedPoints.contains(entity.id) }, set: { showing in
                    if showing { expandedPoints.insert(entity.id) }
                    else { expandedPoints.remove(entity.id) }
                })
                DisclosureGroup(isExpanded: expanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(entity.pointHandles, id: \.reference) { handle in
                            let role = handle.reference.role.rawValue
                            HStack(spacing: 6) {
                                referenceSelection(role.capitalized, reference: handle.reference,
                                                   highlighted: tools.selection.contains(handle.reference),
                                                   name: "\(title) \(role)", detail: coordinates(handle.position))
                            }
                            .onHover { highlight(handle.reference, hovering: $0) }
                        }
                    }
                    .padding(.leading, 8)
                } label: {
                    HStack {
                        referenceSelection(title, reference: reference,
                                           highlighted: tools.selection.contains { $0.entityId == entity.id })
                        Button {
                            document.editSketch { draft in
                                if let match = draft.entities.firstIndex(where: { $0.id == entity.id }) {
                                    draft.entities[match].construction.toggle()
                                }
                            }
                        } label: { Image(systemName: entity.construction ? "line.diagonal" : "pencil.line") }
                        .help("Toggle construction geometry").accessibilityLabel("Construction for \(entity.curve.kind.rawValue) \(index + 1)")
                        Button {
                            tools.selection.removeAll { $0.entityId == entity.id }
                            expandedPoints.remove(entity.id)
                            document.editSketch { $0.delete(entity.id) }
                        } label: { Image(systemName: "trash") }
                        .help("Delete entity").accessibilityLabel("Delete \(entity.curve.kind.rawValue) \(index + 1)")
                    }
                    .onHover { highlight(reference, hovering: $0) }
                }
            }
        }
        .onChange(of: tools.selection, initial: true) { _, selection in
            expandedPoints.formUnion(selection.filter { $0.role != .entity }.compactMap(\.entityId))
        }
    }

    private func coordinates(_ point: Point2) -> String {
        let unit = document.unit
        return "X \(Dimensions.format(point.x, unit: unit)) · Y \(Dimensions.format(point.y, unit: unit)) \(unit.rawValue)"
    }

    private func highlight(_ reference: SketchRef, hovering: Bool) {
        if hovering { tools.highlightedReference = reference }
        else if tools.highlightedReference == reference { tools.highlightedReference = nil }
    }

    @ViewBuilder private func referenceSelection(_ title: String, reference: SketchRef, highlighted: Bool,
                                                  name: String? = nil, detail: String? = nil) -> some View {
        let selected = tools.selection.contains(reference)
        let name = name ?? title
        Button(title) {
            tools.select(reference, additive: NSEvent.modifierFlags.contains(.shift))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        Spacer()
        if let detail {
            Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        Button {
            tools.select(reference, additive: true)
        } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
        }
        .buttonStyle(.borderless)
        .help(selected ? "Remove \(name) from selection" : "Add \(name) to selection")
        .accessibilityLabel(selected ? "Deselect \(name)" : "Add \(name) to selection")
    }

    private var constraints: some View {
        VStack(alignment: .leading, spacing: 7) {
            SketchConstraintMenu(document: document, tools: tools, session: session)
            ForEach(session.draft.constraints.filter { !$0.kind.hasScalar && $0.kind != .fixPoint }) { constraint in
                constraintLine(constraint).id(constraint.id)
            }
        }
    }

    private func constraintLine(_ constraint: SketchConstraint) -> some View {
        let id = constraint.id
        let draft = Binding(get: { dimensionDrafts[id] ?? SketchDimensionDraft() }, set: { update in
            if let failure = dimensionFailure, failure.constraint == id,
               dimensionDrafts[id]?[failure.field] != update[failure.field] {
                dimensionFailure = nil
            }
            dimensionDrafts[id] = update.isEmpty ? nil : update
        })
        return ConstraintLine(constraint: constraint, label: label(constraint), unit: document.unit,
                              draft: draft, failure: dimensionFailure?.constraint == id ? dimensionFailure : nil,
                              coordinateLimit: session.draft.coordinateSpace.coordinateLimit,
                              color: constraint.kind == .angle ? style.count : style.linear,
                              invalidColor: style.invalid,
                              rejection: { field in
            if case .point = constraint.value {
                return document.sketchEditFeedback.message(for: .coordinate(id, field == .first ? 0 : 1))
            }
            return field == .first ? document.sketchEditFeedback.message(for: .scalar(id)) : nil
        },
                              focused: tools.focusedConstraint == constraint.id,
                              highlighted: tools.highlightedConstraint == constraint.id,
                              focusRequest: tools.focusRequest,
                              select: { tools.focus(constraint.id) },
                              cancel: document.cancelCommand,
                              commit: { commitDimension(constraint, submittedField: $0) },
                              scrubCoordinate: { axis, value in
            inputIssue = nil
            draft.wrappedValue[axis == 0 ? .first : .second] = nil
            document.scrubSketchCoordinate(constraint.id, axis: axis, to: value)
        }) { replacement, scrubbing in
            inputIssue = nil
            draft.wrappedValue = .init()
            document.replaceSketchConstraint(constraint.id, with: replacement, scrubbing: scrubbing)
        }
        .onHover { hovering in
            if hovering { tools.highlightedConstraint = constraint.id }
            else if tools.highlightedConstraint == constraint.id { tools.highlightedConstraint = nil }
        }
    }

    private func commitDimension(_ constraint: SketchConstraint, submittedField: SketchDimensionDraft.Field?) {
        inputIssue = nil
        if dimensionFailure?.constraint == constraint.id { dimensionFailure = nil }
        do {
            guard let draft = dimensionDrafts[constraint.id],
                  let edit = try draft.edit(for: constraint, unit: document.unit) else {
                dimensionDrafts[constraint.id] = nil
                let field = submittedField.map { field in
                    if case .point = constraint.value {
                        return SketchDimensionField.coordinate(constraint.id, field == .first ? 0 : 1)
                    }
                    return .scalar(constraint.id)
                }
                document.clearRejectedSketchEdit(for: constraint.id, field: field)
                return
            }
            document.applySketchDimension(constraint.id, edit: edit)
        } catch let failure as SketchDimensionDraft.Failure {
            dimensionFailure = failure
        } catch { document.report(error) }
    }

    private func label(_ constraint: SketchConstraint) -> String {
        if constraint.kind == .length,
           let id = constraint.refs.first?.entityId,
           let entity = session.draft.entities.first(where: { $0.id == id }),
           case .line(let a, let b) = entity.curve {
            if abs(a.y - b.y) < 1e-6 { return "Width" }
            if abs(a.x - b.x) < 1e-6 { return "Height" }
        }
        if let ref = constraint.refs.first, let id = ref.entityId,
           let index = session.draft.entities.firstIndex(where: { $0.id == id }),
           session.draft.entities[index].curve.kind == .circle {
            if constraint.kind == .fixPoint { return "Circle \(index + 1) center" }
            if constraint.kind == .radius { return "Circle \(index + 1) radius" }
        }
        if constraint.kind == .fixPoint { return "Anchor" }
        return constraint.kind.title
    }

    private func positionedCircle() {
        attempt {
            let space = session.draft.coordinateSpace
            let limit = space.coordinateLimit
            let x = try length(circleX, field: .centerX, label: "center X", range: -limit...limit)
            let y = try length(circleY, field: .centerY, label: "center Y", range: -limit...limit)
            let diameter = try length(positionedDiameter, field: .positionedDiameter, label: "diameter", range: 0.002...200_000)
            var circle = SketchDraft(coordinateSpace: space)
            let id = try circle.positionedCircle(center: Point2(x, y), radius: diameter / 2)
            let addition = circle
            document.editSketch { draft in
                draft.entities.append(contentsOf: addition.entities)
                draft.constraints.append(contentsOf: addition.constraints)
            }
            tools.select(SketchRef(id, .entity), additive: false)
        }
    }

    private func centeredCircle() {
        attempt {
            let radius = try length(diameter, field: .centeredDiameter, label: "diameter", range: 0.002...200_000) / 2
            let points = tools.selection.filter { session.draft.point($0) != nil }
            document.editSketch { draft in
                if points.count == 2 {
                    try draft.centeredCircle(between: points[0], and: points[1], radius: radius)
                } else {
                    guard let (first, opposite) = draft.dimensionedRectangleDiagonal else {
                        throw SketchError.invalid("Select two opposite sketch points.")
                    }
                    try draft.centeredCircle(between: first, and: opposite, radius: radius)
                }
            }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        inputIssue = nil
        do { try action() }
        catch let issue as InputIssue { inputIssue = issue }
        catch { document.report(error) }
    }

    private func numericField(_ title: String, value: Binding<String>, input: Input) -> some View {
        TextField(title, text: value)
            .inputFeedback(inputIssue?.field == input ? inputIssue?.message : nil, tint: style.invalid)
            .onChange(of: value.wrappedValue) { _, _ in
                if inputIssue?.field == input { inputIssue = nil }
            }
    }

    private func read<T>(_ field: Input, _ parse: () throws -> T) throws -> T {
        do { return try parse() }
        catch { throw InputIssue(field: field, message: error.localizedDescription) }
    }

    private func length(_ text: String, field: Input, label: String, range: ClosedRange<Double>) throws -> Double {
        let value = try read(field) { try Dimensions.length(text, unit: document.unit) }
        guard range.contains(value) else {
            let lower = Dimensions.format(range.lowerBound, unit: .mm)
            let upper = Dimensions.format(range.upperBound, unit: .mm)
            throw InputIssue(field: field, message: "Enter a \(label) from \(lower) to \(upper) mm.")
        }
        return value
    }
}

extension SketchConstraint.Kind {
    var scrubBounds: ClosedRange<Double>? {
        switch self {
        case .length, .distance: SketchConstraint.linearDimensionRange
        case .radius: 0.001...100_000
        case .angle: 1e-6...(2 * .pi - 1e-6)
        default: nil
        }
    }
}

private struct SketchDimensionDraft {
    enum Field: Hashable { case first, second }

    struct Failure: LocalizedError {
        let constraint: CADID
        let field: Field
        let message: String
        var errorDescription: String? { message }
    }

    private var inputs: [Field: String] = [:]
    var isEmpty: Bool { inputs.isEmpty }

    subscript(_ field: Field) -> String? {
        get { inputs[field] }
        set { inputs[field] = newValue }
    }

    static func text(_ value: Double, kind: SketchConstraint.Kind, unit: LengthUnit) -> String {
        kind == .angle ? ModelCommand.angleText(value) : Dimensions.format(value, unit: unit)
    }

    func edit(for constraint: SketchConstraint, unit: LengthUnit) throws -> SketchDimensionEdit? {
        func read(_ field: Field, _ old: Double) throws -> Double? {
            let kind = constraint.kind
            guard let input = inputs[field], input != Self.text(old, kind: kind, unit: unit) else { return nil }
            do { return try kind == .angle ? Dimensions.angle(input) : Dimensions.length(input, unit: unit) }
            catch { throw Failure(constraint: constraint.id, field: field, message: error.localizedDescription) }
        }

        switch constraint.value {
        case .scalar(let amount): return try read(.first, amount).map(SketchDimensionEdit.scalar)
        case .point(let point):
            let x = try read(.first, point.x)
            let y = try read(.second, point.y)
            return x == nil && y == nil ? nil : .point(x: x, y: y)
        case nil: return nil
        }
    }
}

private struct ConstraintLine: View {
    let constraint: SketchConstraint
    let label: String
    let unit: LengthUnit
    @Binding var draft: SketchDimensionDraft
    let failure: SketchDimensionDraft.Failure?
    let coordinateLimit: Double
    let color: Color
    let invalidColor: Color
    let rejection: (SketchDimensionDraft.Field) -> String?
    let focused: Bool
    let highlighted: Bool
    let focusRequest: UUID
    let select: () -> Void
    let cancel: () -> Void
    let commit: (SketchDimensionDraft.Field?) -> Void
    let scrubCoordinate: (Int, Double) -> Void
    let apply: (SketchConstraint?, Bool) -> Void

    private var isRejected: Bool { rejection(.first) != nil || rejection(.second) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row
            if let failure {
                Label(failure.message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(invalidColor).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
    }

    private var row: some View {
        HStack {
            Button(label, action: select)
                .buttonStyle(.plain).lineLimit(1)
                .foregroundStyle(isRejected ? invalidColor : focused || highlighted ? color : Color.primary)
            Spacer()
            if case .scalar(let value) = constraint.value, let bounds = constraint.kind.scrubBounds {
                let step = constraint.kind == .angle ? Double.pi / 180 : 1
                let scrub = ModelDimensionField.Scrub(value: value, step: step, bounds: bounds) { amount in
                    var proposed = constraint
                    proposed.value = .scalar(amount)
                    apply(proposed, true)
                }
                ModelDimensionField(label: label, value: text(.first, amount: value), submit: { commit(.first) }, cancel: cancel,
                   scrub: scrub, textColor: color, focusRequest: focused ? focusRequest : nil,
                   restoredValueOnEscape: fieldText(value))
                    .accessibilityIdentifier("dimension-\(label.lowercased())")
                    .frame(width: 68, height: 21)
                    .inputFeedback(failure?.message ?? rejection(.first), tint: invalidColor)
                DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                                  color: color, change: scrub.change)
            } else if case .point(let point) = constraint.value {
                coordinate("X", field: .first, amount: point.x)
                coordinate("Y", field: .second, amount: point.y)
            }
            if constraint.value != nil {
                let action = isRejected && draft.isEmpty ? "Keep current \(label.lowercased())" : "Apply \(label.lowercased())"
                Button { commit(nil) } label: { Image(systemName: "checkmark.circle") }
                    .help(action).accessibilityLabel(action)
            }
            Button { apply(nil, false) } label: { Image(systemName: "xmark.circle") }
                .help("Remove constraint").accessibilityLabel("Remove \(label.lowercased()) constraint")
        }
    }

    private func coordinate(_ name: String, field: SketchDimensionDraft.Field, amount: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).foregroundStyle(.secondary)
            let scrub = ModelDimensionField.Scrub(value: amount, step: 1, bounds: -coordinateLimit...coordinateLimit) {
                scrubCoordinate(field == .first ? 0 : 1, $0)
            }
            let focusedField = failure?.field ?? .first
            ModelDimensionField(label: "\(label) \(name)", value: text(field, amount: amount), submit: { commit(field) }, cancel: cancel,
               scrub: scrub, textColor: color, focusRequest: focused && field == focusedField ? focusRequest : nil,
               restoredValueOnEscape: fieldText(amount))
                .frame(width: 62, height: 21)
                .inputFeedback((failure?.field == field ? failure?.message : nil) ?? rejection(field), tint: invalidColor)
        }
    }

    private func text(_ field: SketchDimensionDraft.Field, amount: Double) -> Binding<String> {
        let committed = fieldText(amount)
        return Binding(get: { draft[field] ?? committed }, set: { draft[field] = $0 == committed ? nil : $0 })
    }

    private func fieldText(_ amount: Double) -> String {
        SketchDimensionDraft.text(amount, kind: constraint.kind, unit: unit)
    }
}
