import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct ShopDrawingPocketEditor: View {
    let sheet: ShopDrawingSheet
    @Binding var dimensions: [ShopDrawingPocketDimension]

    @Environment(\.dismiss) private var dismiss
    @State private var draft: PocketDimensionDraft?

    init(sheet: ShopDrawingSheet, dimensions: Binding<[ShopDrawingPocketDimension]>) {
        self.sheet = sheet
        _dimensions = dimensions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pocket Dimensions").font(.title2.bold())
            if let draft {
                PocketDimensionForm(sheet: sheet, draft: draft, commit: save) { self.draft = nil }
                    .id(draft.id)
            } else {
                dimensionList
                HStack {
                    Button("Add Dimension", systemImage: "plus") {
                        if let target = sheet.pocketCandidates.first { draft = .init(startingWith: target) }
                    }
                    .disabled(sheet.pocketCandidates.isEmpty || dimensions.count >= ShopDrawingSettings.maximumPocketDimensionCount)
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 430, idealWidth: 510, maxWidth: 570)
    }

    @ViewBuilder private var dimensionList: some View {
        if dimensions.isEmpty {
            let instruction = sheet.pocketCandidates.isEmpty
                ? "No verified rectangular pocket is available in this drawing."
                : "Measure a retained pocket floor edge or the distance from its entry to the floor."
            Text(instruction).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(dimensions.enumerated()), id: \.element.id) { index, dimension in
                        dimensionRow(dimension, number: index + 1)
                        if index < dimensions.count - 1 { Divider() }
                    }
                }
                .padding(.trailing, 2)
            }
            .frame(idealHeight: min(280, CGFloat(dimensions.count * 65)), maxHeight: 280)
        }
    }

    private func dimensionRow(_ dimension: ShopDrawingPocketDimension, number: Int) -> some View {
        let candidate = sheet.pocketCandidate(for: dimension)
        let view = ShopDrawingSheet.View(dimensionView: dimension.view)
        return HStack(alignment: .top, spacing: 10) {
            Text("PD\(number)").foregroundStyle(.secondary).monospacedDigit()
            VStack(alignment: .leading, spacing: 3) {
                Text("\(dimension.kind.title) · \(view.title)").fontWeight(.medium)
                if let candidate {
                    Text(sheet.dimensionLabel(candidate.value, tolerance: dimension.tolerance)).monospacedDigit()
                    Text(candidate.title).foregroundStyle(.secondary)
                } else {
                    Label("The saved pocket reference is unavailable.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(candidate == nil ? "Repair" : "Edit") { draft = .init(editing: dimension, candidate: candidate) }
                .accessibilityLabel("\(candidate == nil ? "Repair" : "Edit") dimension PD\(number)")
            Button("Remove", systemImage: "trash") { dimensions.removeAll { $0.id == dimension.id } }
                .labelStyle(.iconOnly)
                .help("Remove PD\(number)")
                .accessibilityLabel("Remove dimension PD\(number)")
        }
        .font(.callout)
    }

    private func save(_ dimension: ShopDrawingPocketDimension) {
        guard sheet.pocketCandidate(for: dimension) != nil else { return }
        if let index = dimensions.firstIndex(where: { $0.id == dimension.id }) {
            dimensions[index] = dimension
        } else {
            guard dimensions.count < ShopDrawingSettings.maximumPocketDimensionCount else { return }
            dimensions.append(dimension)
        }
        draft = nil
    }
}

private struct PocketDimensionDraft {
    let id: CADID
    let original: ShopDrawingPocketDimension?
    var kind: ShopDrawingPocketDimension.Kind
    var view: ShopDrawingDimension.View
    var selection: ShopDrawingPocketCandidate.ID?

    init(startingWith candidate: ShopDrawingPocketCandidate) {
        id = CADID(); original = nil
        kind = candidate.kind; view = candidate.view; selection = nil
    }

    init(editing dimension: ShopDrawingPocketDimension, candidate: ShopDrawingPocketCandidate?) {
        id = dimension.id; original = dimension
        kind = dimension.kind; view = dimension.view; selection = candidate?.id
    }
}

private struct PocketDimensionForm: View {
    let sheet: ShopDrawingSheet
    let commit: (ShopDrawingPocketDimension) -> Void
    let cancel: () -> Void
    @State private var draft: PocketDimensionDraft
    @State private var tolerance: ShopDrawingToleranceInput.Fields
    @State private var toleranceUnit: LengthUnit
    @State private var overlaps = false

    init(sheet: ShopDrawingSheet, draft: PocketDimensionDraft, commit: @escaping (ShopDrawingPocketDimension) -> Void,
         cancel: @escaping () -> Void) {
        self.sheet = sheet; self.commit = commit; self.cancel = cancel
        _draft = State(initialValue: draft)
        _tolerance = State(initialValue: .init(draft.original?.tolerance, unit: sheet.unit))
        _toleranceUnit = State(initialValue: sheet.unit)
    }

    var body: some View {
        let candidates = sheet.pocketCandidates.filter { $0.kind == draft.kind && $0.view == draft.view }
        let selected = candidates.first { $0.id == draft.selection }
        let prior = draft.original?.tolerance
        let resolved = Result { try tolerance.resolved(in: toleranceUnit, original: prior, preserving: prior) }
        let definition: ShopDrawingPocketDimension? = if let selected, case .success(let value) = resolved {
            try? .init(id: draft.id, view: selected.view, kind: selected.kind, cutID: selected.cutID,
                       edgeID: selected.edgeID, tolerance: value)
        } else { nil }

        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Picker("Dimension", selection: $draft.kind) {
                            Text("Width").tag(ShopDrawingPocketDimension.Kind.width)
                            Text("Depth").tag(ShopDrawingPocketDimension.Kind.depth)
                        }.pickerStyle(.segmented)
                        Picker("View", selection: $draft.view) {
                            ForEach(ShopDrawingDimension.View.allCases, id: \.self) { view in
                                Text(ShopDrawingSheet.View(dimensionView: view).title).tag(view)
                            }
                        }.fixedSize()
                    }
                    preview(candidates, selected: selected?.id)
                    let selection = Binding(get: { selected?.id }, set: { @MainActor in select($0) })
                    Picker("Pocket target", selection: selection) {
                        Text("Choose a target").tag(nil as ShopDrawingPocketCandidate.ID?)
                        ForEach(candidates) { candidate in Text(candidate.title).tag(Optional(candidate.id)) }
                    }
                    .disabled(candidates.isEmpty)
                    if overlaps {
                        Text("Several targets overlap here. Choose one from Pocket target.").foregroundStyle(.secondary)
                    }
                    if let selected {
                        LabeledContent("Measured value", value: sheet.dimensionLabel(selected.value, tolerance: definition?.tolerance))
                            .monospacedDigit()
                    } else if candidates.isEmpty {
                        Text("No verified \(draft.kind == .width ? "floor edge" : "depth span") in this view.")
                            .foregroundStyle(.secondary)
                    } else if draft.selection != nil || unavailableOriginal {
                        Text("Choose a new target to repair the unavailable reference.").foregroundStyle(.secondary)
                    }
                    toleranceFields
                    if case .failure(let error) = resolved {
                        Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }
                .padding(2)
            }
            .frame(idealHeight: 325, maxHeight: 410)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(draft.original == nil ? "Add Dimension" : "Update Dimension") {
                    if let definition { commit(definition) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(definition == nil)
            }
        }
        .onChange(of: draft.kind) { _, _ in select(nil) }
        .onChange(of: draft.view) { _, _ in select(nil) }
    }

    private var unavailableOriginal: Bool {
        guard let original = draft.original else { return false }
        return sheet.pocketCandidate(for: original) == nil
    }

    private var toleranceFields: some View {
        HStack(spacing: 12) {
            LabeledContent("Upper (+)") {
                TextField("Optional", text: $tolerance.upper).labelsHidden()
                    .accessibilityLabel("Upper tolerance in \(toleranceUnit.rawValue)")
            }
            LabeledContent("Lower (−)") {
                TextField("Optional", text: $tolerance.lower).labelsHidden()
                    .accessibilityLabel("Lower tolerance in \(toleranceUnit.rawValue)")
            }
            Text(toleranceUnit.rawValue).foregroundStyle(.secondary)
        }
        .help("Enter positive tolerance magnitudes. Leave both fields blank to clear the tolerance.")
    }

    private func select(_ id: ShopDrawingPocketCandidate.ID?) {
        draft.selection = id
        overlaps = false
    }

    private func preview(_ candidates: [ShopDrawingPocketCandidate], selected: ShopDrawingPocketCandidate.ID?) -> some View {
        let view = ShopDrawingSheet.View(dimensionView: draft.view)
        return VStack(alignment: .leading, spacing: 5) {
            if !candidates.isEmpty {
                Text(draft.kind == .width ? "Click a highlighted floor edge." : "Click a highlighted depth span.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let projection = ShopDrawingCenterProjection(view: view, bodySize: sheet.size, origin: sheet.origin,
                                                              canvas: geometry.size)
                Canvas { context, _ in
                    drawPreview(context, view: view, projection: projection, candidates: candidates, selected: selected)
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { event in
                    choose(at: event.location, projection: projection, candidates: candidates)
                })
                .accessibilityLabel("\(view.title) pocket target preview")
            }
            .frame(height: 165)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)).allowsHitTesting(false)
            }
        }
    }

    private func drawPreview(_ context: GraphicsContext, view: ShopDrawingSheet.View, projection: ShopDrawingCenterProjection,
                             candidates: [ShopDrawingPocketCandidate], selected: ShopDrawingPocketCandidate.ID?) {
        let outlines = Path { path in
            for span in sheet.outlines[view, default: []] where span.count > 1 {
                path.addLines(span.map(projection.point))
            }
        }
        context.stroke(outlines, with: .color(.primary.opacity(0.7)), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        let accent = Color.accentColor
        // Draw the selected target last so shared endpoints remain easy to locate.
        for isSelected in [false, true] {
            for candidate in candidates where (candidate.id == selected) == isSelected {
                let start = projection.point(candidate.start), end = projection.point(candidate.end)
                let line = Path { $0.addLines([start, end]) }
                let style = StrokeStyle(lineWidth: isSelected ? 3.4 : 2, lineCap: .round,
                                        dash: candidate.kind == .depth && !isSelected ? [5, 4] : [])
                context.stroke(line, with: .color(accent.opacity(isSelected ? 1 : 0.72)), style: style)
                let radius: CGFloat = isSelected ? 3.3 : 2.2
                for point in [start, end] {
                    let dot = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: dot), with: .color(accent))
                }
            }
        }
    }

    private func choose(at location: CGPoint, projection: ShopDrawingCenterProjection, candidates: [ShopDrawingPocketCandidate]) {
        let nearby = candidates.compactMap { candidate -> (ShopDrawingPocketCandidate.ID, Double)? in
            let start = projection.point(candidate.start), end = projection.point(candidate.end)
            let span = SIMD2<Double>(end.x - start.x, end.y - start.y)
            let delta = SIMD2<Double>(location.x - start.x, location.y - start.y)
            let length = simd_length_squared(span)
            let progress = length > 0 ? min(1, max(0, simd_dot(delta, span) / length)) : 0
            let distance = simd_length(delta - span * progress)
            return distance <= 11 ? (candidate.id, distance) : nil
        }
        guard let nearest = nearby.min(by: { $0.1 < $1.1 }) else { overlaps = false; return }
        if nearby.contains(where: { $0.0 != nearest.0 && $0.1 <= nearest.1 + 1.2 }) {
            overlaps = true
        } else {
            select(nearest.0)
        }
    }
}
