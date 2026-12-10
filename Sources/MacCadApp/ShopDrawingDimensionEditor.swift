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
                ? "Create a hole facing Top, Front, or Right to dimension its center."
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
                    Text(sheet.length(value)).monospacedDigit()
                    Text(resolved.points.map(\.label).joined(separator: " → "))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(resolved.issue == nil ? "Edit" : "Repair") {
                draft = ShopDrawingDimensionDraft(editing: dimension)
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

private struct ShopDrawingDimensionDraft {
    let id: CADID
    let isEditing: Bool
    var view: ShopDrawingDimension.View
    var kind: ShopDrawingDimension.Kind
    var first: ShopDrawingHoleCenter?
    var second: ShopDrawingHoleCenter?

    init(view: ShopDrawingDimension.View) {
        id = CADID()
        isEditing = false
        self.view = view
        kind = .fromLeft
    }

    init(editing dimension: ShopDrawingDimension) {
        id = dimension.id
        isEditing = true
        view = dimension.view
        kind = dimension.kind
        first = dimension.first
        second = dimension.second
    }

    func dimension() throws -> ShopDrawingDimension? {
        guard let first, kind != .centerSpacing || second != nil else { return nil }
        return try ShopDrawingDimension(id: id, view: view, kind: kind, first: first,
                                        second: kind == .centerSpacing ? second : nil)
    }
}

private struct ShopDrawingDimensionForm: View {
    let sheet: ShopDrawingSheet
    @State var draft: ShopDrawingDimensionDraft
    let onCommit: (ShopDrawingDimension) -> Void
    let cancel: () -> Void

    private var centers: [ShopDrawingCenter] {
        sheet.centers(for: draft.view)
    }

    var body: some View {
        let allCenters = centers
        let resolved = (try? draft.dimension()).map { sheet.resolve($0) }
        VStack(alignment: .leading, spacing: 16) {
            Form {
                Picker("View", selection: $draft.view) {
                    ForEach(ShopDrawingDimension.View.allCases, id: \.self) { view in
                        Text(view.editorTitle).tag(view)
                    }
                }
                Picker("Dimension", selection: $draft.kind) {
                    ForEach(ShopDrawingDimension.Kind.allCases, id: \.self) { kind in
                        Text(kind.editorTitle).tag(kind)
                    }
                }
                centerPicker(draft.kind == .centerSpacing ? "First center" : "Hole center",
                             selection: $draft.first, options: allCenters)
                if draft.kind == .centerSpacing {
                    centerPicker("Second center", selection: $draft.second,
                                 options: allCenters.filter { $0.id != draft.first })
                }
            }
            .formStyle(.columns)
            if allCenters.isEmpty {
                Text("No verified hole centers face the \(draft.view.editorTitle) view.")
                    .foregroundStyle(.secondary)
            } else if draft.kind == .centerSpacing, allCenters.count < 2 {
                Text("Center spacing needs two verified centers in the same view.")
                    .foregroundStyle(.secondary)
            } else if let issue = resolved?.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if let value = resolved?.value {
                LabeledContent("Measured value", value: sheet.length(value))
                    .monospacedDigit()
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(draft.isEditing ? "Update Dimension" : "Add Dimension") {
                    if let resolved, resolved.issue == nil, resolved.value != nil { onCommit(resolved.definition) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(resolved?.issue != nil || resolved?.value == nil)
            }
        }
        .onChange(of: draft.view) { _, _ in
            let available = Set(centers.map(\.id))
            if let first = draft.first, !available.contains(first) { draft.first = nil }
            if let second = draft.second, !available.contains(second) { draft.second = nil }
        }
        .onChange(of: draft.first) { _, first in
            if first == draft.second { draft.second = nil }
        }
    }

    private func centerPicker(_ label: String, selection: Binding<ShopDrawingHoleCenter?>,
                              options: [ShopDrawingCenter]) -> some View {
        Picker(label, selection: selection) {
            Text("Choose a center").tag(nil as ShopDrawingHoleCenter?)
            if let chosen = selection.wrappedValue, !options.contains(where: { $0.id == chosen }) {
                Text("Unavailable center").tag(Optional(chosen)).disabled(true)
            }
            ForEach(options) { center in
                Text(center.label).tag(Optional(center.id))
            }
        }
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
        case .fromBottom: "From Bottom"
        case .centerSpacing: "Center Spacing"
        }
    }
}
