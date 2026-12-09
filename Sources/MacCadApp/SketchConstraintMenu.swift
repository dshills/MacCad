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
        Binding(get: {
            tools.dimensionRequest?.menu == menu ? tools.dimensionRequest : nil
        }, set: { request in
            if tools.dimensionRequest?.menu == menu { tools.dimensionRequest = request }
        })
    }

    var body: some View {
        let choices = session.draft.constraintChoices(for: tools.selection)
        return Menu {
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
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(choices.isEmpty || document.isWorking)
        .help(tools.selection.isEmpty ? "Select sketch points or curves"
              : choices.isEmpty ? "No additional constraint fits this selection" : "Constrain the selected sketch geometry")
        .popover(item: dimension, arrowEdge: .bottom) { request in
            SketchDrivingInput(choice: request.choice, unit: document.unit) { amount in
                add(request.choice, amount: amount)
                dimension.wrappedValue = nil
            } cancel: {
                dimension.wrappedValue = nil
            }
        }
        .onChange(of: session.draft.constraints.map(\.id)) { _, constraints in
            if let id = addedConstraint, constraints.contains(id) {
                addedConstraint = nil
                tools.focus(id)
            }
        }
        .onChange(of: document.workspace) { _, _ in dimension.wrappedValue = nil }
    }

    private func add(_ choice: SketchDraft.ConstraintChoice, amount: Double?) {
        let id = CADID()
        addedConstraint = id
        document.addSketchConstraint(choice, amount: amount, id: id)
    }
}

private struct SketchDrivingInput: View {
    let choice: SketchDraft.ConstraintChoice
    let unit: LengthUnit
    let apply: (Double) -> Void
    let cancel: () -> Void
    private let initialAmount: Double?
    private let initialText: String
    @State private var text: String
    @State private var problem: String?
    @FocusState private var fieldFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(choice: SketchDraft.ConstraintChoice, unit: LengthUnit, apply: @escaping (Double) -> Void,
         cancel: @escaping () -> Void) {
        self.choice = choice
        self.unit = unit
        self.apply = apply
        self.cancel = cancel
        if case .scalar(let amount) = choice.currentValue, Self.accepts(amount, of: choice.kind) {
            initialAmount = amount
            initialText = choice.kind == .angle ? ModelCommand.angleText(amount) : Dimensions.format(amount, unit: unit)
        } else {
            initialAmount = nil
            initialText = ""
        }
        _text = State(initialValue: initialText)
    }

    var body: some View {
        let invalid = WorkspaceStyle(light: colorScheme == .light).invalid
        VStack(alignment: .leading, spacing: 9) {
            Text("Driving \(choice.kind.title.lowercased())").font(.headline)
            TextField(choice.kind == .angle ? "Value in degrees" : "Value in \(unit.rawValue)", text: $text)
                .accessibilityLabel(choice.kind.title)
                .focused($fieldFocused)
                .inputFeedback(problem, tint: invalid)
                .onSubmit(submit)
                .onChange(of: text) { _, _ in problem = nil }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Constraint", action: submit).buttonStyle(.borderedProminent)
            }
        }
        .frame(width: 240)
        .padding(13)
        .defaultFocus($fieldFocused, true)
    }

    private static func accepts(_ amount: Double, of kind: SketchConstraint.Kind) -> Bool {
        kind == .angle ? amount > 0 && amount < 2 * .pi : SketchConstraint.linearDimensionRange.contains(amount)
    }

    private func submit() {
        do {
            let amount: Double
            if text == initialText, let initialAmount { amount = initialAmount }
            else if choice.kind == .angle { amount = try Dimensions.angle(text) }
            else { amount = try Dimensions.length(text, unit: unit) }
            guard Self.accepts(amount, of: choice.kind) else {
                throw SketchError.invalid(choice.kind == .angle
                    ? "Enter an angle greater than 0° and less than 360°."
                    : "Enter a value from 0.001 to 200,000 mm.")
            }
            apply(amount)
        } catch {
            problem = error.localizedDescription
        }
    }
}
