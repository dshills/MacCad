import MacCadCore
import MacCadSketch
import SwiftUI

struct ShopDrawingDimensionEditor: View {
    let sheet: ShopDrawingSheet
    @Binding var dimensions: [ShopDrawingDimension]

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ShopDrawingDimensionDraft?

    init(sheet: ShopDrawingSheet, dimensions: Binding<[ShopDrawingDimension]>) {
        self.sheet = sheet
        _dimensions = dimensions
    }

    private var firstAvailableView: ShopDrawingDimension.View? {
        ShopDrawingDimension.View.allCases.first { !sheet.centers(for: $0).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Hole Dimensions").font(.title2.bold())
            if let draft {
                ShopDrawingDimensionForm(sheet: sheet, draft: draft, onCommit: saveDimension) {
                    self.draft = nil
                }
                .id(draft.id)
            } else {
                dimensionList
                HStack {
                    Button("Add Dimension", systemImage: "plus") {
                        if let firstAvailableView { draft = ShopDrawingDimensionDraft(view: firstAvailableView) }
                    }
                    .disabled(firstAvailableView == nil || dimensions.count >= ShopDrawingSettings.maximumDimensionCount)
                    .help("A layout can store up to \(ShopDrawingSettings.maximumDimensionCount) hole dimensions")
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 540)
    }

    @ViewBuilder private var dimensionList: some View {
        if dimensions.isEmpty {
            let message = firstAvailableView == nil
                ? "No verified hole rims are visible in Top, Front, or Right."
                : "Add a location from a part edge or a spacing between two centers."
            Text(message)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(dimensions.enumerated()), id: \.element.id) { index, dimension in
                        dimensionRow(dimension, number: index + 1)
                        if index < dimensions.count - 1 { Divider() }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: 300)
        }
    }

    private func dimensionRow(_ dimension: ShopDrawingDimension, number: Int) -> some View {
        let resolved = sheet.resolve(dimension)
        return HStack(alignment: .top, spacing: 10) {
            Text("D\(number)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(dimension.kind.editorTitle) · \(dimension.view.editorTitle)")
                    .fontWeight(.medium)
                if let issue = resolved.issue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else if let value = resolved.value {
                    Text(sheet.dimensionLabel(value, tolerance: dimension.tolerance)).monospacedDigit()
                    Text(resolved.points.map(\.label).joined(separator: " → "))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(resolved.issue == nil ? "Edit" : "Repair") {
                let available = sheet.centers(for: dimension.view).referenceIDs
                draft = ShopDrawingDimensionDraft(editing: dimension, available: Array(available))
            }
            .accessibilityLabel(resolved.issue == nil ? "Edit dimension D\(number)" : "Repair dimension D\(number)")
            Button("Remove", systemImage: "trash") {
                dimensions.removeAll { $0.id == dimension.id }
            }
            .labelStyle(.iconOnly)
            .help("Remove D\(number)")
            .accessibilityLabel("Remove dimension D\(number)")
        }
        .font(.callout)
    }

    private func saveDimension(_ dimension: ShopDrawingDimension) {
        if let index = dimensions.firstIndex(where: { $0.id == dimension.id }) {
            dimensions[index] = dimension
        } else {
            dimensions.append(dimension)
        }
        draft = nil
    }
}

struct ShopDrawingDimensionDraft {
    enum Endpoint: String, CaseIterable {
        case first = "First", second = "Second"
    }

    let id: CADID
    let isEditing: Bool
    private(set) var view: ShopDrawingDimension.View
    var kind: ShopDrawingDimension.Kind
    var first: ShopDrawingHoleCenter?
    var second: ShopDrawingHoleCenter?
    var tolerance: ShopDrawingSettings.DimensionTolerance?
    var endpoint: Endpoint = .first

    init(view: ShopDrawingDimension.View) {
        id = CADID()
        isEditing = false
        self.view = view
        kind = .fromLeft
    }

    init(editing dimension: ShopDrawingDimension, available: [ShopDrawingHoleCenter]) {
        id = dimension.id
        isEditing = true
        view = dimension.view
        kind = dimension.kind
        first = dimension.first
        second = dimension.second
        tolerance = dimension.tolerance
        chooseEndpoint(available: Set(available))
    }

    func dimension() throws -> ShopDrawingDimension? {
        guard let first, !kind.requiresSecondCenter || second != nil else { return nil }
        return try ShopDrawingDimension(id: id, view: view, kind: kind, first: first,
                                        second: kind.requiresSecondCenter ? second : nil, tolerance: tolerance)
    }

    mutating func chooseView(_ view: ShopDrawingDimension.View, available: Set<ShopDrawingHoleCenter>) {
        guard self.view != view else { return }
        self.view = view
        chooseEndpoint(available: available)
    }

    mutating func chooseEndpoint(available: Set<ShopDrawingHoleCenter>) {
        endpoint = .first
        if kind.requiresSecondCenter, let first, available.contains(first),
           second.map(available.contains) != true {
            endpoint = .second
        }
    }

    mutating func reconcileAvailableCenters(_ available: Set<ShopDrawingHoleCenter>) {
        guard kind.requiresSecondCenter else { return }
        if let first, !available.contains(first) { endpoint = .first }
        else if let second, !available.contains(second) { endpoint = .second }
    }

    mutating func pick(_ center: ShopDrawingHoleCenter, aliasIDs: Set<ShopDrawingHoleCenter> = []) -> Bool {
        func represents(_ reference: ShopDrawingHoleCenter?) -> Bool {
            guard let reference else { return false }
            return center == reference || aliasIDs.contains(reference)
        }

        guard kind.requiresSecondCenter else {
            if !represents(first) { first = center }
            return true
        }
        if endpoint == .first {
            guard !represents(second) else { return false }
            if !represents(first) { first = center }
            endpoint = .second
        } else {
            guard !represents(first) else { return false }
            if !represents(second) { second = center }
        }
        return true
    }
}

private extension Sequence where Element == ShopDrawingCenter {
    var referenceIDs: Set<ShopDrawingHoleCenter> {
        var references: Set<ShopDrawingHoleCenter> = []
        for center in self {
            references.insert(center.id)
            references.formUnion(center.aliasIDs)
        }
        return references
    }

    func center(representing reference: ShopDrawingHoleCenter?) -> ShopDrawingCenter? {
        guard let reference else { return nil }
        return first { $0.represents(reference) }
    }
}

private struct ShopDrawingDimensionForm: View {
    let sheet: ShopDrawingSheet
    @State private var draft: ShopDrawingDimensionDraft
    @State private var canvasNotice: String?
    @State private var toleranceFields: ShopDrawingToleranceInput.Fields
    @State private var toleranceUnit: LengthUnit
    let onCommit: (ShopDrawingDimension) -> Void
    let cancel: () -> Void

    init(sheet: ShopDrawingSheet, draft: ShopDrawingDimensionDraft,
         onCommit: @escaping (ShopDrawingDimension) -> Void, cancel: @escaping () -> Void) {
        self.sheet = sheet
        _draft = State(initialValue: draft)
        _toleranceFields = State(initialValue: .init(draft.tolerance, unit: sheet.unit))
        _toleranceUnit = State(initialValue: sheet.unit)
        self.onCommit = onCommit
        self.cancel = cancel
    }

    private var centers: [ShopDrawingCenter] {
        sheet.centers(for: draft.view)
    }

    var body: some View {
        let allCenters = centers
        let pickerLabels = sheet.centerPickerLabels(for: draft.view)
        let resolved = (try? draft.dimension()).map { sheet.resolve($0) }
        let repairViews = resolved.map { sheet.repairViews(for: $0.definition) } ?? []
        let tolerance = Result {
            try toleranceFields.resolved(in: toleranceUnit, original: draft.tolerance, preserving: draft.tolerance)
        }
        let dimensionToSave: ShopDrawingDimension? = if resolved?.value != nil, case .success(let value) = tolerance {
            try? dimension(with: value)
        } else {
            nil
        }
        VStack(alignment: .leading, spacing: 16) {
            Form {
                Picker("View", selection: Binding(get: { draft.view }, set: { @MainActor in chooseView($0) })) {
                    ForEach(ShopDrawingDimension.View.allCases, id: \.self) { view in
                        Text(view.editorTitle).tag(view)
                    }
                }
                Picker("Dimension", selection: $draft.kind) {
                    ForEach(ShopDrawingDimension.Kind.allCases, id: \.self) { kind in
                        Text(kind.editorTitle).tag(kind)
                    }
                }
            }
            .formStyle(.columns)
            centerPreview(allCenters, guide: resolved?.guide(relativeTo: sheet.origin))
            Form {
                centerPicker(draft.kind.requiresSecondCenter ? "First center" : "Hole center",
                             selection: $draft.first, options: allCenters, labels: pickerLabels)
                if draft.kind.requiresSecondCenter {
                    let firstCenterID = allCenters.center(representing: draft.first)?.id
                    centerPicker("Second center", selection: $draft.second,
                                 options: allCenters.filter { $0.id != firstCenterID }, labels: pickerLabels)
                }
            }
            .formStyle(.columns)
            if allCenters.isEmpty {
                Text("No verified hole rims are visible in the \(draft.view.editorTitle) view.")
                    .foregroundStyle(.secondary)
            } else if draft.kind.requiresSecondCenter, allCenters.count < 2 {
                Text("Spacing needs two verified centers in the same view.")
                    .foregroundStyle(.secondary)
            } else if let issue = resolved?.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if let value = resolved?.value {
                LabeledContent("Measured value", value: sheet.dimensionLabel(value, tolerance: dimensionToSave?.tolerance))
                    .monospacedDigit()
            }
            ForEach(repairViews, id: \.self) { view in
                Button("Use \(view.editorTitle) View", systemImage: "arrow.triangle.swap") { chooseView(view) }
                    .help("Keep the same hole references and measure them in the \(view.editorTitle) view.")
            }
            HStack(spacing: 16) {
                LabeledContent("Upper (+)") {
                    TextField("Optional", text: $toleranceFields.upper).labelsHidden()
                        .accessibilityLabel("Upper tolerance in \(toleranceUnit.rawValue)")
                }
                LabeledContent("Lower (−)") {
                    TextField("Optional", text: $toleranceFields.lower).labelsHidden()
                        .accessibilityLabel("Lower tolerance in \(toleranceUnit.rawValue)")
                }
                Text(toleranceUnit.rawValue).foregroundStyle(.secondary)
            }
            .help("Enter positive tolerance magnitudes. Leave both fields blank to clear the tolerance.")
            if case .failure(let error) = tolerance {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(draft.isEditing ? "Update Dimension" : "Add Dimension") {
                    if let dimensionToSave { onCommit(dimensionToSave) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(dimensionToSave == nil)
            }
        }
        .onChange(of: draft.kind) { _, _ in
            draft.chooseEndpoint(available: centers.referenceIDs)
            canvasNotice = nil
        }
        .onChange(of: allCenters.referenceIDs) { _, available in
            draft.reconcileAvailableCenters(available)
            canvasNotice = nil
        }
        .onChange(of: draft.endpoint) { _, _ in canvasNotice = nil }
        .onChange(of: draft.first) { _, first in
            if let second = draft.second, first == second || centers.center(representing: first)?.represents(second) == true {
                draft.second = nil
            }
            canvasNotice = nil
        }
        .onChange(of: draft.second) { _, _ in canvasNotice = nil }
    }

    private func dimension(with tolerance: ShopDrawingSettings.DimensionTolerance?) throws -> ShopDrawingDimension? {
        var edited = draft
        edited.tolerance = tolerance
        return try edited.dimension()
    }

    private func chooseView(_ view: ShopDrawingDimension.View) {
        draft.chooseView(view, available: sheet.centers(for: view).referenceIDs)
        canvasNotice = nil
    }

    private func centerPreview(_ centers: [ShopDrawingCenter], guide: ShopDrawingResolvedDimension.Guide?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !centers.isEmpty {
                HStack(spacing: 8) {
                    Text("Click a hole center").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    if draft.kind.requiresSecondCenter {
                        Picker("Pick", selection: $draft.endpoint) {
                            ForEach(ShopDrawingDimensionDraft.Endpoint.allCases, id: \.self) { endpoint in
                                Text(endpoint.rawValue).tag(endpoint)
                            }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                }
            }
            GeometryReader { geometry in
                let view = ShopDrawingSheet.View(dimensionView: draft.view)
                let projection = ShopDrawingCenterProjection(view: view, bodySize: sheet.size,
                                                              origin: sheet.origin, canvas: geometry.size)
                Canvas { context, _ in
                    drawCenters(centers, in: view, using: projection, guide: guide, context: context)
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    switch projection.hit(at: value.location, centers: centers) {
                    case .center(let id):
                        guard let center = centers.first(where: { $0.id == id }) else { return }
                        canvasNotice = draft.pick(id, aliasIDs: center.aliasIDs) ? nil : "Choose a different center for spacing."
                    case .ambiguous:
                        canvasNotice = "These centers overlap here. Choose one by name below."
                    case nil:
                        canvasNotice = nil
                    }
                })
                .accessibilityLabel("\(view.title) hole center preview")
            }
            .frame(height: 184)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.15))
                    .allowsHitTesting(false)
            }
            if let canvasNotice {
                Text(canvasNotice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func drawCenters(_ centers: [ShopDrawingCenter], in view: ShopDrawingSheet.View,
                             using projection: ShopDrawingCenterProjection, guide: ShopDrawingResolvedDimension.Guide?, context: GraphicsContext) {
        let outlines = Path { path in
            for span in sheet.outlines[view, default: []] where span.count > 1 {
                path.addLines(span.map(projection.point))
            }
        }
        let accent = Color.accentColor
        context.stroke(outlines, with: .color(.primary.opacity(0.75)), style: StrokeStyle(lineWidth: 1, lineJoin: .round))

        let spacing = draft.kind.requiresSecondCenter
        let first = centers.center(representing: draft.first)
        let selectedSecond = spacing ? centers.center(representing: draft.second) : nil
        let second = selectedSecond?.id == first?.id ? nil : selectedSecond
        if let guide {
            let start = projection.point(guide.from), end = projection.point(guide.to)
            let span = Path { path in path.addLines([start, end]) }
            context.stroke(span, with: .color(accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            if let target = guide.witness {
                let witness = Path { path in path.addLines([end, projection.point(target)]) }
                context.stroke(witness, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            if guide.marksBound {
                let marker = Path(ellipseIn: CGRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10))
                context.stroke(marker, with: .color(accent), lineWidth: 1.5)
            }
        }

        let marks = Path { path in
            for center in centers where center.id != first?.id && center.id != second?.id {
                let point = projection.point(for: center)
                path.addLines([CGPoint(x: point.x - 4, y: point.y), CGPoint(x: point.x + 4, y: point.y)])
                path.addLines([CGPoint(x: point.x, y: point.y - 4), CGPoint(x: point.x, y: point.y + 4)])
            }
        }
        context.stroke(marks, with: .color(accent), lineWidth: 1.5)

        for (center, label) in [(first, spacing ? "1" : ""), (second, "2")] {
            guard let center else { continue }
            let point = projection.point(for: center)
            let radius: CGFloat = spacing ? 8 : 4
            let marker = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(marker, with: .color(accent))
            if !label.isEmpty { context.draw(Text(label).font(.caption2.bold()).foregroundColor(.white), at: point) }
        }
    }

    private func centerPicker(_ label: String, selection: Binding<ShopDrawingHoleCenter?>,
                              options: [ShopDrawingCenter], labels: [ShopDrawingHoleCenter: String]) -> some View {
        let displayedID: @MainActor @Sendable () -> ShopDrawingHoleCenter? = {
            options.center(representing: selection.wrappedValue)?.id ?? selection.wrappedValue
        }
        let displayedSelection = Binding(get: displayedID, set: { @MainActor newValue in
            if newValue != displayedID() { selection.wrappedValue = newValue }
        })
        let selectedCenter = sheet.holes.lazy.flatMap(\.centers).center(representing: selection.wrappedValue)
        return Picker(label, selection: displayedSelection) {
            Text("Choose a center").tag(nil as ShopDrawingHoleCenter?)
            if let chosen = displayedSelection.wrappedValue, !options.contains(where: { $0.id == chosen }) {
                if let existing = centers.center(representing: chosen) {
                    let short = labels[existing.id] ?? existing.positionLabel
                    Text("\(short) · Already selected")
                        .accessibilityLabel(Text("\(existing.label) · Already selected"))
                        .tag(Optional(chosen)).disabled(true)
                } else {
                    let short = selectedCenter.map { "\($0.positionLabel) · Unavailable in this view" } ?? "Unavailable center"
                    let full = selectedCenter.map { "\($0.label) · Unavailable in this view" } ?? short
                    Text(short).accessibilityLabel(Text(full))
                        .tag(Optional(chosen)).disabled(true)
                }
            }
            ForEach(options) { center in
                Text(labels[center.id] ?? center.positionLabel)
                    .accessibilityLabel(Text(center.label))
                    .help(center.label)
                    .tag(Optional(center.id))
            }
        }
        .help(selectedCenter?.label ?? "")
    }
}

struct ShopDrawingCenterProjection {
    enum Hit: Equatable {
        case center(ShopDrawingHoleCenter)
        case ambiguous
    }

    private let view: ShopDrawingSheet.View
    private let origin: SIMD3<Double>
    private let center: CGPoint
    private let scale: Double

    init(view: ShopDrawingSheet.View, bodySize: SIMD3<Double>, origin: SIMD3<Double>, canvas: CGSize) {
        self.view = view
        self.origin = origin
        center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        let extents = view.extents(of: bodySize)
        scale = min(max(1, canvas.width - 40) / extents.x, max(1, canvas.height - 40) / extents.y)
    }

    func point(_ projected: SIMD2<Double>) -> CGPoint {
        CGPoint(x: center.x + scale * projected.x, y: center.y - scale * projected.y)
    }

    func point(for center: ShopDrawingCenter) -> CGPoint {
        point(view.project(center.world - origin))
    }

    func hit(at location: CGPoint, centers: [ShopDrawingCenter]) -> Hit? {
        let nearby = centers.compactMap { center -> (id: ShopDrawingHoleCenter, distance: CGFloat)? in
            let projected = point(for: center)
            let distance = hypot(projected.x - location.x, projected.y - location.y)
            return distance <= 12 ? (center.id, distance) : nil
        }
        guard let closest = nearby.min(by: { $0.distance < $1.distance }) else { return nil }
        if nearby.contains(where: { $0.id != closest.id && $0.distance <= closest.distance + 1 }) { return .ambiguous }
        return .center(closest.id)
    }
}

private extension ShopDrawingDimension.View {
    var editorTitle: String {
        switch self {
        case .top: "Top"
        case .front: "Front"
        case .right: "Right"
        }
    }
}

private extension ShopDrawingDimension.Kind {
    var editorTitle: String {
        switch self {
        case .fromLeft: "From Left"
        case .fromRight: "From Right"
        case .fromBottom: "From Bottom"
        case .fromTop: "From Top"
        case .centerSpacing: "Center Spacing"
        case .horizontalSpacing: "Horizontal Spacing"
        case .verticalSpacing: "Vertical Spacing"
        }
    }
}
