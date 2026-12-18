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
        self.sheet = sheet; _dimensions = dimensions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pocket Dimensions").font(.title2.bold())
            if let draft {
                PocketDimensionForm(sheet: sheet, draft: draft, commit: save) { self.draft = nil }.id(draft.id)
            } else {
                dimensionList
                HStack {
                    Button("Add Dimension", systemImage: "plus") {
                        if let target = sheet.pocketCandidates.first { draft = .init(startingWith: target) }
                    }.disabled(sheet.pocketCandidates.isEmpty || dimensions.count >= ShopDrawingSettings.maximumPocketDimensionCount)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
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
            Text(instruction).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(dimensions.enumerated()), id: \.element.id) { index, dimension in
                        let candidate = sheet.pocketCandidate(for: dimension)
                        let view = ShopDrawingSheet.View(dimensionView: dimension.view)
                        ShopDrawingDimensionRow(
                            tag: "PD\(index + 1)",
                            title: "\(dimension.kind.title) · \(view.title)",
                            value: candidate.map { sheet.dimensionLabel($0.value, tolerance: dimension.tolerance) },
                            detail: candidate?.title,
                            issue: candidate == nil ? "The saved pocket reference is unavailable." : nil,
                            onEdit: { draft = .init(editing: dimension, candidate: candidate) },
                            onRemove: { dimensions.removeAll { $0.id == dimension.id } }
                        )
                        if index < dimensions.count - 1 { Divider() }
                    }
                }.padding(.trailing, 2)
            }.frame(idealHeight: min(280, CGFloat(dimensions.count * 65)), maxHeight: 280)
        }
    }

    private func save(_ dimension: ShopDrawingPocketDimension) {
        guard sheet.pocketCandidate(for: dimension) != nil else { return }
        if let index = dimensions.firstIndex(where: { $0.id == dimension.id }) { dimensions[index] = dimension }
        else {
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
        id = CADID(); original = nil; kind = candidate.kind; view = candidate.view; selection = nil
    }

    init(editing dimension: ShopDrawingPocketDimension, candidate: ShopDrawingPocketCandidate?) {
        id = dimension.id; original = dimension; kind = dimension.kind; view = dimension.view; selection = candidate?.id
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
                        CasePicker("View", selection: $draft.view) { ShopDrawingSheet.View(dimensionView: $0).title }.fixedSize()
                    }
                    preview(candidates, selected: selected?.id)
                    let selection = Binding(get: { selected?.id }, set: { @MainActor in select($0) })
                    Picker("Pocket target", selection: selection) {
                        Text("Choose a target").tag(nil as ShopDrawingPocketCandidate.ID?)
                        ForEach(candidates) { candidate in Text(candidate.title).tag(Optional(candidate.id)) }
                    }.disabled(candidates.isEmpty)
                    if overlaps { Text("Several targets overlap here. Choose one from Pocket target.").foregroundStyle(.secondary) }
                    if let selected {
                        LabeledContent("Measured value", value: sheet.dimensionLabel(selected.value, tolerance: definition?.tolerance)).monospacedDigit()
                    } else if candidates.isEmpty {
                        Text("No verified \(draft.kind == .width ? "floor edge" : "depth span") in this view.").foregroundStyle(.secondary)
                    } else if draft.selection != nil || unavailableOriginal {
                        Text("Choose a new target to repair the unavailable reference.").foregroundStyle(.secondary)
                    }
                    ShopDrawingToleranceFieldsRow(fields: $tolerance, unit: toleranceUnit, spacing: 12)
                    if case .failure(let error) = resolved {
                        Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }.padding(2)
            }.frame(idealHeight: 325, maxHeight: 410)
            ModalActionFooter(confirmTitle: draft.original == nil ? "Add Dimension" : "Update Dimension",
                              confirmDisabled: definition == nil, onCancel: cancel) {
                if let definition { commit(definition) }
            }
        }
        .onChange(of: draft.kind) { _, _ in select(nil) }
        .onChange(of: draft.view) { _, _ in select(nil) }
    }

    private var unavailableOriginal: Bool {
        draft.original.map { sheet.pocketCandidate(for: $0) == nil } ?? false
    }

    private func select(_ id: ShopDrawingPocketCandidate.ID?) { draft.selection = id; overlaps = false }

    private func preview(_ candidates: [ShopDrawingPocketCandidate], selected: ShopDrawingPocketCandidate.ID?) -> some View {
        let view = ShopDrawingSheet.View(dimensionView: draft.view)
        return VStack(alignment: .leading, spacing: 5) {
            if !candidates.isEmpty {
                Text(draft.kind == .width ? "Click a highlighted floor edge." : "Click a highlighted depth span.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ShopDrawingOutlineCanvas(sheet: sheet, view: view, height: 165,
                                     accessibilityLabel: "\(view.title) pocket target preview",
                                     draw: { drawPreview($0, projection: $1, candidates: candidates, selected: selected) },
                                     onTap: { choose(at: $0, projection: $1, candidates: candidates) })
        }
    }

    private func drawPreview(_ context: GraphicsContext, projection: ShopDrawingCenterProjection,
                             candidates: [ShopDrawingPocketCandidate], selected: ShopDrawingPocketCandidate.ID?) {
        let accent = Color.accentColor
        for isSelected in [false, true] {
            for candidate in candidates where (candidate.id == selected) == isSelected {
                let start = projection.point(candidate.start), end = projection.point(candidate.end)
                let style = StrokeStyle(lineWidth: isSelected ? 3.4 : 2, lineCap: .round,
                                        dash: candidate.kind == .depth && !isSelected ? [5, 4] : [])
                context.stroke(Path { $0.addLines([start, end]) }, with: .color(accent.opacity(isSelected ? 1 : 0.72)), style: style)
                let r: CGFloat = isSelected ? 3.3 : 2.2
                for p in [start, end] {
                    context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(accent))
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
        if nearby.contains(where: { $0.0 != nearest.0 && $0.1 <= nearest.1 + 1.2 }) { overlaps = true }
        else { select(nearest.0) }
    }
}
