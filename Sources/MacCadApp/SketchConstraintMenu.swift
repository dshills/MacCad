import MacCadCore
import MacCadSketch
import SwiftUI

struct SketchConstraintMenu: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var tools: SketchTools
    let session: SketchSession
    @State private var showDefinition = false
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
            Button("Fully Define…") { showDefinition = true }
                .disabled(session.degreesOfFreedom == 0 || session.draft.entities.isEmpty)
            if !relations.isEmpty || !choices.isEmpty { Divider() }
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
        .disabled((choices.isEmpty && relations.isEmpty && (session.degreesOfFreedom == 0 || session.draft.entities.isEmpty))
                  || document.isWorking || document.hasSketchPreviewCommand)
        .sheet(isPresented: $showDefinition) {
            SketchDefinitionSheet(source: session.draft, unit: document.unit) { source, plan in
                document.editSketch { draft in
                    guard draft == source else { throw SketchError.invalid("The sketch changed. Preview Fully Define again.") }
                    draft.constraints += plan.additions
                }
            }
        }
        .help(selectsLinked ? "Make linked curves independent before constraining them"
              : tools.selection.isEmpty ? "Fully define this sketch or select points and curves to constrain"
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
    @CurrentWorkspaceStyle private var style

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
        let invalid = style.invalid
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

struct SketchDefinitionSheet: View {
    private struct Request: Equatable { let source: SketchDraft, infer: Bool }

    let source: SketchDraft
    let unit: LengthUnit
    let apply: (SketchDraft, SketchDefinition) -> Void
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var measured: SketchDraft?
    @State private var plan: SketchDefinition?
    @State private var issue: String?
    @State private var infer = true
    @State private var handles = false
    @State private var selected: [SketchRef] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Fully Define", systemImage: "ruler").font(.title2.weight(.semibold))
                Spacer()
                if let plan {
                    Text("\(plan.degreesOfFreedom) DOF").monospacedDigit()
                    Image(systemName: "arrow.right")
                    Text("0 DOF").bold().foregroundStyle(style.valid)
                }
            }
            HStack(spacing: 14) {
                if let plan {
                    map(plan).frame(width: 360, height: 280)
                    VStack {
                        Picker("Preview", selection: $handles) {
                            Text("Additions · \(plan.additions.count)").tag(false)
                            Text("Handles · \(plan.movable.count)").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                        List {
                            if handles {
                                ForEach(plan.movable, id: \.reference) { handle in
                                    row(handle.axes.joined(separator: " · ").uppercased(), refs: [handle.reference])
                                }
                            } else {
                                ForEach(plan.additions) { addition in
                                    row(label(addition), refs: addition.refs)
                                }
                            }
                        }.listStyle(.inset)
                    }.frame(width: 288)
                } else if let issue {
                    Text(issue).foregroundStyle(style.invalid).frame(maxWidth: 460)
                } else {
                    ProgressView("Checking independent dimensions…")
                }
            }.frame(width: 662, height: 280)
            Text("Arrows show movable coordinates. Several handles can share a degree of freedom.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack {
                Toggle("Infer geometric relations", isOn: $infer)
                    .help("Join matching endpoints and centers, align lines and spline handles, and preserve tangent joins.")
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Dimensions") {
                    if let measured, let plan { apply(measured, plan); dismiss() }
                }.disabled(plan?.additions.isEmpty != false).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).background(style.window)
        .onChange(of: handles) { _, _ in selected = [] }
        .task(id: Request(source: source, infer: infer)) {
            plan = nil; issue = nil; selected = []
            do {
                let request = source, relations = infer
                let worker = Task.detached(priority: .userInitiated) { try SketchSolver().definition(request, inferRelations: relations) }
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { measured = request; plan = result }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func label(_ constraint: SketchConstraint) -> String {
        guard case .scalar(let value) = constraint.value else { return constraint.kind.title }
        return constraint.kind.title + " · " + constraint.kind.formatScalar(value, unit: unit) + " " + unit.rawValue
    }

    private func row(_ label: String, refs: [SketchRef]) -> some View {
        let caption = refs.map { ref -> String in
            guard let i = source.entities.firstIndex(where: { $0.id == ref.entityId }) else { return "Origin" }
            let kind = source.entities[i].curve.kind.rawValue.capitalized
            return "\(kind) \(i + 1)" + (ref.role == .entity ? "" : " " + ref.role.rawValue)
        }.joined(separator: " → ")
        return Button {
            selected = selected == refs ? [] : refs
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).fontWeight(.medium).monospacedDigit()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected == refs ? style.linear.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func map(_ plan: SketchDefinition) -> some View {
        Canvas { context, size in
            guard let bounds = Paper.Bounds(draft: source) else { return }
            let paper = Paper.Framing.fitted(bounds).paper(in: size)
            var grid = Path()
            for i in stride(from: 0, through: size.width, by: 20) {
                grid.move(to: CGPoint(x: i, y: 0)); grid.addLine(to: CGPoint(x: i, y: size.height))
            }
            for i in stride(from: 0, through: size.height, by: 20) {
                grid.move(to: CGPoint(x: 0, y: i)); grid.addLine(to: CGPoint(x: size.width, y: i))
            }
            context.stroke(grid, with: .color(style.ink.opacity(0.08)), lineWidth: 0.5)
            func mark(_ point: CGPoint, _ color: Color, radius: CGFloat) {
                context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)),
                             with: .color(color))
            }
            for entity in source.entities {
                let active = selected.contains { $0.entityId == entity.id }
                let color = active ? style.count : style.ink
                context.stroke(paper.path(for: entity.curve), with: .color(color),
                               style: StrokeStyle(lineWidth: active ? 3 : 1.5, dash: entity.construction ? [4, 3] : []))
                if case .point(let p) = entity.curve { mark(paper.screen(p), color, radius: 3) }
                if case .spline(let a, let b, let c, let d) = entity.curve {
                    let guides = Path { p in
                        p.move(to: paper.screen(a)); p.addLine(to: paper.screen(b))
                        p.move(to: paper.screen(c)); p.addLine(to: paper.screen(d))
                    }
                    context.stroke(guides, with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            for handle in plan.movable {
                if handle.axes == ["radius"], let entity = source.entities.first(where: { $0.id == handle.reference.entityId }) {
                    context.stroke(paper.path(for: entity.curve), with: .color(style.linear), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    continue
                }
                guard let p = source.point(handle.reference) else { continue }
                let center = paper.screen(p)
                let color = selected.contains(handle.reference) ? style.count : style.linear
                mark(center, style.paper, radius: 5)
                mark(center, color, radius: 3.5)
                for axis in handle.axes {
                    func arrowPoint(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                        CGPoint(x: center.x + (axis == "x" ? along : across), y: center.y - (axis == "x" ? across : along))
                    }
                    var path = Path()
                    path.move(to: arrowPoint(7, 0)); path.addLine(to: arrowPoint(23, 0))
                    path.move(to: arrowPoint(18, 5)); path.addLine(to: arrowPoint(23, 0)); path.addLine(to: arrowPoint(18, -5))
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }.background(style.paper, in: RoundedRectangle(cornerRadius: 9))
    }
}
