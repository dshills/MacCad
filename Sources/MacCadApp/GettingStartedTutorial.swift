import MacCadCore
import MacCadSketch
import SwiftUI
import Combine

enum TutorialStep: Int, CaseIterable {
    case sketch, outline, opening, extrude, blueprint, section

    var title: String {
        switch self {
        case .sketch: "Start on the XY plane"
        case .outline: "Draw the plate outline"
        case .opening: "Add a centered opening"
        case .extrude: "Turn the sketch into a solid"
        case .blueprint: "Compare the solid and its linework"
        case .section: "Look inside the opening"
        }
    }

    var instruction: String {
        switch self {
        case .sketch:
            "Choose XY and New Sketch. You’ll draw the flat profile of a mounting plate."
        case .outline:
            "Open Precision tools and add a 60 × 40 mm Dimensioned Rectangle."
        case .opening:
            "Use Centered Circle in Precision tools. Set the diameter to 10 mm. The center follows the rectangle as you resize it."
        case .extrude:
            "Finish Sketch, then choose Extrude. Set the depth to 8 mm, preview the solid, and apply it."
        case .blueprint:
            "Choose Blueprint above the viewport. Orbit the part or drag the divider to compare both views."
        case .section:
            "Choose Section to cut through the plate. Move the slice to inspect the opening. You can keep this part with File → Save."
        }
    }

    @MainActor
    func isComplete(in document: SceneDocument) -> Bool {
        let hasSolid = !document.part.bodies.isEmpty
        return switch self {
        case .sketch: document.sketch != nil || Self.firstSketch(in: document) != nil
        case .outline, .opening: Self.recognizes(Self.draft(in: document), opening: self == .opening)
        case .extrude: hasSolid
        case .blueprint: hasSolid && document.blueprintSplit != nil
        case .section: hasSolid && document.viewportSection != nil
        }
    }

    @MainActor
    func action(in document: SceneDocument) -> TutorialAction? {
        guard !isComplete(in: document), !document.isWorking, !document.isSolvingSketchDraft else { return nil }
        switch self {
        case .sketch:
            return document.canStartFeature ? .startSketch : nil
        case .outline, .opening:
            if let sketch = document.sketch, document.showsSketchCanvas {
                if self == .outline { return sketch.draft.entities.isEmpty ? .addRectangle : nil }
                return sketch.draft.dimensionedRectangleDiagonal == nil ? nil : .addCircle
            }
            return document.canStartFeature && Self.firstSketch(in: document) != nil ? .editSketch : nil
        case .extrude:
            if document.showsSketchCanvas { return .finishSketch }
            if document.canApplyPreview, document.command?.kind == .extrude { return .applyExtrusion }
            if document.command?.kind == .extrude || document.canBegin(.extrude) { return .previewExtrusion }
            return nil
        case .blueprint:
            return document.part.bodies.isEmpty || document.editing ? nil : .showBlueprint
        case .section:
            return document.part.visibleBodies.isEmpty || document.editing ? nil : .showSection
        }
    }

    @MainActor
    static func firstSketch(in document: SceneDocument) -> CADID? {
        document.part.package.manifest.features.first { document.part.sketches[$0.id] != nil }?.id
    }

    @MainActor
    private static func draft(in document: SceneDocument) -> SketchDraft? {
        document.sketch?.draft ?? firstSketch(in: document).flatMap { document.part.sketches[$0]?.solution.sketch }
    }
}

enum TutorialAction: Equatable {
    case startSketch, addRectangle, addCircle, editSketch, finishSketch, previewExtrusion, applyExtrusion
    case showBlueprint, showSection

    var title: String {
        switch self {
        case .startSketch: "Start XY Sketch"
        case .addRectangle: "Add 60 × 40 Rectangle"
        case .addCircle: "Add 10 mm Centered Circle"
        case .editSketch: "Return to Sketch"
        case .finishSketch: "Finish Sketch"
        case .previewExtrusion: "Preview 8 mm Extrusion"
        case .applyExtrusion: "Apply Extrusion"
        case .showBlueprint: "Show Blueprint"
        case .showSection: "Show Section"
        }
    }

    @MainActor
    func perform(in document: SceneDocument) {
        switch self {
        case .startSketch: document.beginSketch(plane: .xy)
        case .addRectangle:
            document.editSketch { draft in
                try draft.positionedRectangle(anchor: .zero, placement: .lowerLeft, width: 60, height: 40)
            }
        case .addCircle:
            document.editSketch { draft in
                guard let (first, opposite) = draft.dimensionedRectangleDiagonal else { return }
                try draft.centeredCircle(between: first, and: opposite, radius: 5)
            }
        case .editSketch:
            guard let sketch = TutorialStep.firstSketch(in: document) else { return }
            document.selectFeature(sketch)
            document.editSelected()
        case .finishSketch:
            document.finishSketch()
        case .previewExtrusion:
            if document.command == nil {
                guard let sketch = TutorialStep.firstSketch(in: document) else { return }
                document.selectFeature(sketch)
                document.beginCommand(.extrude)
            }
            guard document.command?.kind == .extrude else { return }
            document.changeCommand { $0.amount = "8 mm" }
            document.previewCommand()
        case .applyExtrusion:
            document.applyPreview()
            document.fit()
        case .showBlueprint:
            document.blueprintSplit = 0.5
        case .showSection:
            guard let body = document.part.visibleBodies.first else { return }
            let properties = body.scene.properties
            let middle = (properties.minimum.z + properties.maximum.z) / 2
            document.viewportSection = ViewportSection(axis: .z, offset: middle)
        }
    }
}

struct GettingStartedTutorial: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject private var tours = LearningTours.shared
    @State private var fitAfterRectangle = false
    @State private var copiedPrompt: String?
    @State private var settledCamera: Camera?

    var body: some View {
        if let content = tours.content(in: document) {
            switch content {
            case .tour(let session):
                if !session.hidden {
                    if session.paused {
                        HStack {
                            Text(session.tour.title).fontWeight(.medium)
                            Text("Step \(session.index + 1) of \(session.steps.count)").foregroundStyle(.secondary)
                            Spacer()
                            Button("Resume Tour") { run("resume") }
                            closeButton
                        }
                        .padding(.horizontal, 16).padding(.vertical, 6)
                    } else {
                        // NSHostingController also probes at zero width to compute
                        // window minima. Keep that pass within the workspace width.
                        lesson(session).frame(minWidth: 740)
                    }
                    Divider()
                }
            case .exercise(_, let title, let instruction):
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "graduationcap").font(.title2).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.headline)
                        ViewThatFits(in: .vertical) {
                            Text(instruction).font(.callout).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            ScrollView { Text(instruction).font(.callout).textSelection(.enabled) }
                        }.frame(maxHeight: 78)
                    }
                    Spacer()
                    let topic = LearningHelp.context(document)
                    Button {
                        NotificationCenter.default.post(name: .learningHelpRequested, object: topic.id)
                    } label: { Image(systemName: "questionmark.circle") }
                        .help(topic.title).accessibilityLabel(topic.title)
                    closeButton
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
            }
        }
    }

    private var closeButton: some View {
        Button { tours.dismiss(in: document) } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .help("Exit (Esc) · Find tours in Help → Guided Tours")
            .accessibilityLabel("Exit Tutorial")
            .accessibilityIdentifier("tutorial-exit")
    }

    private func lesson(_ session: LearningTours.Session) -> some View {
        let _ = settledCamera
        let step = session.step
        let guidance = LearningGuidance.evaluate(session.tour, step: session.index, in: document)
        let offer = step.offer(in: document)
        return HStack(spacing: 16) {
            if case .plate(let plate) = step.action {
                TutorialIllustration(step: plate)
                    .frame(width: 112, height: 76)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if guidance.complete {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            .accessibilityLabel("Complete")
                    }
                    Text(step.title).font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("tutorial-step")
                    Spacer()
                    Text("Step \(session.index + 1) of \(session.steps.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Menu("Explore") {
                        ForEach(session.steps.indices, id: \.self) { i in
                            Button("\(i + 1) · \(session.steps[i].title)") {
                                do { try tours.control("jump", in: document, step: i + 1) }
                                catch { document.report(error) }
                            }.disabled(i == session.index)
                        }
                        Divider()
                        Button("Help for Current Tool") {
                            NotificationCenter.default.post(name: .learningHelpRequested, object: LearningHelp.context(document).id)
                        }
                    }.fixedSize().help("Jump to any step without changing the model.")
                    Button("Pause", systemImage: "pause.fill") { run("pause") }
                        .buttonStyle(.borderless).help("Minimize the tour and keep working")
                    closeButton
                }
                Text(step.instruction).font(.callout).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if let hint = guidance.hint {
                    Label(hint, systemImage: guidance.exploring ? "safari" : "lightbulb")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button(session.returnIndex.map { "Return to step \($0 + 1)" } ?? "Back") { run("back") }
                        .disabled(session.index == 0 && session.returnIndex == nil)
                    if let offer {
                        Button(offer.title) {
                            fitAfterRectangle = offer.title == TutorialAction.addRectangle.title
                            run("perform")
                        }
                        .accessibilityIdentifier("tutorial-action")
                    } else if document.isWorking || document.isSolvingSketchDraft {
                        ProgressView().controlSize(.small).accessibilityLabel("Updating tutorial part")
                    }
                    if let prompt = step.prompt {
                        Button(copiedPrompt == prompt ? "Copied" : "Copy MCP Prompt") {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(prompt, forType: .string) { copiedPrompt = prompt }
                        }.help(prompt)
                    }
                    if let index = guidance.suggestedStep, session.steps.indices.contains(index), index != session.index {
                        let next = session.steps[index].title
                        Button { run("follow") } label: {
                            ViewThatFits(in: .horizontal) {
                                Text("Follow · \(next)").fixedSize()
                                Text("Follow step \(index + 1)")
                            }
                        }.lineLimit(1).help("Follow your work to step \(index + 1) · \(next)")
                    }
                    if let article = guidance.articleID {
                        Button {
                            NotificationCenter.default.post(name: .learningHelpRequested, object: article)
                        } label: { Image(systemName: "questionmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Related help").help("Related help")
                    }
                    Spacer(minLength: 0)
                    Button("Skip") { run("skip") }.buttonStyle(.borderless)
                    Button(session.isLast ? "Finish Tour" : "Next") { run("next") }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.tour == .firstPart && !guidance.complete)
                        .accessibilityIdentifier("tutorial-continue")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            ProgressView(value: Double(session.index + 1), total: Double(session.steps.count))
                .progressViewStyle(.linear).controlSize(.mini).accessibilityHidden(true)
        }
        .onReceive(document.viewportCamera.$value.removeDuplicates().debounce(for: .milliseconds(120), scheduler: RunLoop.main)) { camera in
            // Observe settled framing without re-evaluating the guide on every orbit frame.
            if case .view = session.step.action { settledCamera = camera }
        }
        .onChange(of: session.index) { _, _ in copiedPrompt = nil }
        .onChange(of: fitAfterRectangle && TutorialStep.outline.isComplete(in: document)) { _, ready in
            if ready { fitAfterRectangle = false; document.fit() }
        }
    }

    private func run(_ action: String) {
        do { try tours.control(action, in: document) }
        catch { document.report(error) }
    }
}

private struct TutorialIllustration: View {
    let step: TutorialStep

    var body: some View {
        Canvas { context, _ in
            let ink = Color.accentColor
            let plate = CGRect(x: 20, y: 14, width: 72, height: 48)
            let rim = CGRect(x: 50, y: 32, width: 12, height: 12)
            let frame = Path(roundedRect: CGRect(x: 1, y: 1, width: 110, height: 74), cornerRadius: 8)
            context.fill(frame, with: .color(ink.opacity(0.08)))
            context.stroke(frame, with: .color(ink.opacity(0.32)))

            switch step {
            case .sketch:
                for x in stride(from: 20.0, through: 92.0, by: 12) {
                    context.stroke(line(CGPoint(x: x, y: 14), CGPoint(x: x, y: 62)), with: .color(ink.opacity(0.24)))
                }
                for y in stride(from: 14.0, through: 62.0, by: 12) {
                    context.stroke(line(CGPoint(x: 20, y: y), CGPoint(x: 92, y: y)), with: .color(ink.opacity(0.24)))
                }
                context.stroke(line(CGPoint(x: 20, y: 62), CGPoint(x: 20, y: 13)), with: .color(ink), lineWidth: 2)
                context.stroke(line(CGPoint(x: 20, y: 62), CGPoint(x: 93, y: 62)), with: .color(ink), lineWidth: 2)
            case .outline, .opening, .blueprint:
                context.stroke(Path(plate), with: .color(ink), lineWidth: 2)
                if step != .outline { context.stroke(Path(ellipseIn: rim), with: .color(ink), lineWidth: 1.5) }
                if step == .opening {
                    context.stroke(line(CGPoint(x: plate.minX, y: plate.maxY), CGPoint(x: plate.maxX, y: plate.minY)),
                                   with: .color(ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if step == .blueprint {
                    context.fill(Path(CGRect(x: 20, y: 14, width: 34, height: 48)), with: .color(ink.opacity(0.25)))
                    context.stroke(line(CGPoint(x: 54, y: 8), CGPoint(x: 54, y: 68)), with: .color(ink.opacity(0.7)))
                }
            case .extrude:
                let top = polygon([CGPoint(x: 23, y: 38), CGPoint(x: 66, y: 17), CGPoint(x: 92, y: 34), CGPoint(x: 49, y: 55)])
                let front = polygon([CGPoint(x: 23, y: 38), CGPoint(x: 49, y: 55), CGPoint(x: 49, y: 62), CGPoint(x: 23, y: 45)])
                let side = polygon([CGPoint(x: 49, y: 55), CGPoint(x: 92, y: 34), CGPoint(x: 92, y: 41), CGPoint(x: 49, y: 62)])
                context.fill(top, with: .color(ink.opacity(0.2)))
                context.fill(front, with: .color(ink.opacity(0.45)))
                context.fill(side, with: .color(ink.opacity(0.32)))
                for face in [top, front, side] { context.stroke(face, with: .color(ink), lineWidth: 1.5) }
                context.stroke(Path(ellipseIn: CGRect(x: 51, y: 32, width: 14, height: 8)), with: .color(ink), lineWidth: 1.5)
            case .section:
                var section = Path(plate)
                section.addEllipse(in: rim)
                context.fill(section, with: .color(ink.opacity(0.18)), style: FillStyle(eoFill: true))
                var hatch = context
                hatch.clip(to: section, style: FillStyle(eoFill: true))
                for x in stride(from: -22.0, through: 95.0, by: 6) {
                    hatch.stroke(line(CGPoint(x: x, y: 62), CGPoint(x: x + 48, y: 14)), with: .color(ink.opacity(0.5)))
                }
                context.stroke(section, with: .color(ink), lineWidth: 1.5)
            }
        }
    }

    private func line(_ start: CGPoint, _ end: CGPoint) -> Path {
        Path { $0.move(to: start); $0.addLine(to: end) }
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        Path { $0.addLines(points); $0.closeSubpath() }
    }
}
