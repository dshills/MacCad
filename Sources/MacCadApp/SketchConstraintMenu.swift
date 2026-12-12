import MacCadCore
import MacCadSketch
import SwiftUI

struct SketchConstraintMenu: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    @State private var menu = UUID()
    @State private var addedConstraint: CADID?

    private var dimension: Binding<SketchTools.DimensionRequest?> {
        Binding(get: { tools.dimensionRequest?.menu == menu ? tools.dimensionRequest : nil },
                set: { if tools.dimensionRequest?.menu == menu { tools.dimensionRequest = $0 } })
    }

    var body: some View {
        let projected = session.projectedEntities, linked = session.linkedEntities
        let selectsLinked = tools.selection.contains { $0.entityId.map(linked.contains) ?? false }
        let relations = document.sketchRelationChoices
        let selection = tools.selectionRevision
        let choices = session.draft.constraintChoices(for: tools.selection).filter { choice in
            !SceneDocument.stagedSketchRelationKinds.contains(choice.kind) && !selectsLinked
                && choice.references.contains { $0.entityId.map { !projected.contains($0) } == true }
        }
        return Menu {
            if !relations.isEmpty {
                ForEach(relations, id: \.self) { kind in
                    Button(kind.title + "…") {
                        guard tools.selectionRevision == selection else { return }
                        document.beginSketchRelation(kind)
                    }
                }
                if !choices.isEmpty { Divider() }
            }
            ForEach(choices, id: \.kind) { choice in
                Button(choice.kind.hasScalar ? choice.kind.title + "…" : choice.kind.title) {
                    if choice.kind.hasScalar {
                        tools.dimensionRequest = SketchTools.DimensionRequest(choice: choice, menu: menu)
                    } else {
                        add(choice, amount: nil)
                    }
                }
            }
        } label: {
            Label("Constrain", systemImage: "link")
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled((choices.isEmpty && relations.isEmpty) || document.isWorking || document.hasSketchPreviewCommand)
        .help(selectsLinked ? "Make linked curves independent before constraining them"
              : tools.selection.isEmpty ? "Select sketch points or curves"
              : choices.isEmpty && relations.isEmpty ? "No additional constraint fits this selection"
              : choices.contains(where: { $0.kind == .symmetricPoints }) ? "Keep the two selected points symmetric about the line"
              : "Constrain the selected sketch geometry")
        .popover(item: dimension, arrowEdge: .bottom) { request in
            SketchDrivingInput(choice: request.choice, unit: document.unit, parameters: document.parameterValues) { amount in
                add(request.choice, amount: amount.value, formula: amount.formula)
                dimension.wrappedValue = nil
            } cancel: {
                dimension.wrappedValue = nil
            }
        }
        .onChange(of: session.draft.constraints.map(\.id)) { _, constraints in
            if let id = addedConstraint, constraints.contains(id) { addedConstraint = nil; tools.focus(id) }
        }
        .onChange(of: document.workspace) { _, _ in dimension.wrappedValue = nil }
    }

    private func add(_ choice: SketchDraft.ConstraintChoice, amount: Double?, formula: ParameterFormula? = nil) {
        let id = CADID(); addedConstraint = id
        document.addSketchConstraint(choice, amount: amount, id: id, formula: formula)
    }
}

private struct SketchDrivingInput: View {
    let choice: SketchDraft.ConstraintChoice
    let unit: LengthUnit
    let parameters: [String: ParameterValue]
    let apply: (SketchDimensionInput) -> Void
    let cancel: () -> Void
    private let initialAmount: Double?
    private let initialText: String
    @State private var text: String
    @State private var problem: String?
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(choice: SketchDraft.ConstraintChoice, unit: LengthUnit, parameters: [String: ParameterValue],
         apply: @escaping (SketchDimensionInput) -> Void, cancel: @escaping () -> Void) {
        self.choice = choice; self.unit = unit; self.parameters = parameters; self.apply = apply; self.cancel = cancel
        if case .scalar(let amount) = choice.currentValue, choice.kind.acceptsScalar(amount) {
            initialAmount = amount; initialText = choice.kind.formatScalar(amount, unit: unit)
        } else {
            initialAmount = nil; initialText = ""
        }
        _text = State(initialValue: initialText)
    }

    var body: some View {
        let invalid = WorkspaceStyle(light: colorScheme == .light).invalid
        VStack(alignment: .leading, spacing: 9) {
            Text("Driving \(choice.kind.title.lowercased())").font(.headline)
            if let axis = choice.kind.distanceAxis {
                Text(axis == 0 ? "Second point’s X minus the first’s." : "Second point’s Y minus the first’s.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField(choice.kind == .angle ? "Value in degrees" : "Value in \(unit.rawValue)", text: $text)
                .accessibilityLabel(choice.kind.title)
                .focused($fieldFocused)
                .inputFeedback(problem, tint: invalid)
                .onSubmit(submit)
                .onChange(of: text) { _, _ in problem = nil }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(invalid).fixedSize(horizontal: false, vertical: true)
            }
            InspectorFooter(cancel: cancel, primaryTitle: "Add Constraint", primaryShortcut: false, primary: submit)
        }
        .frame(width: 240).padding(13).defaultFocus($fieldFocused, true)
    }

    private func submit() {
        do {
            let amount = if text == initialText, let initialAmount {
                SketchDimensionInput(value: initialAmount)
            } else {
                try SketchDimensionInput(text, kind: choice.kind.dimensionKind, unit: unit, parameters: parameters)
            }
            guard choice.kind.acceptsScalar(amount.value) else { throw SketchError.invalid(choice.kind.scalarRangeMessage) }
            apply(amount)
        } catch { problem = error.localizedDescription }
    }
}
