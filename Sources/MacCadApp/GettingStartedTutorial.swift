import MacCadCore
import MacCadSketch
import SwiftUI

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
        case .outline: Self.draft(in: document)?.dimensionedRectangleDiagonal != nil
        case .opening:
            Self.draft(in: document)?.entities.contains {
                guard !$0.construction, case .circle = $0.curve else { return false }
                return true
            } == true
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
    let dismiss: () -> Void
    @State private var chosenStep = TutorialStep.sketch
    @State private var fitAfterRectangle = false

    var body: some View {
        let steps = TutorialStep.allCases
        let last = steps[steps.count - 1]
        let firstUnfinished = steps.first(where: { !$0.isComplete(in: document) }) ?? last
        let step = steps[min(chosenStep.rawValue, firstUnfinished.rawValue)]
        let action = step.action(in: document)
        HStack(alignment: .center, spacing: 16) {
            TutorialIllustration(step: step)
                .frame(width: 112, height: 76)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(step.title).font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("tutorial-step")
                    Spacer()
                    Text("Step \(step.rawValue + 1) of \(steps.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(action: dismiss) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("Exit Tutorial")
                        .accessibilityLabel("Exit Tutorial")
                }
                Text(step.instruction)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button("Back") { chosenStep = steps[step.rawValue - 1] }
                        .disabled(step == .sketch)
                    if let action {
                        Button(action.title) {
                            fitAfterRectangle = action == .addRectangle
                            action.perform(in: document)
                        }
                            .accessibilityIdentifier("tutorial-action")
                    } else if document.isWorking || document.isSolvingSketchDraft {
                        ProgressView().controlSize(.small).accessibilityLabel("Updating tutorial part")
                    }
                    Spacer()
                    Button(step == last ? "Finish Tutorial" : "Continue") {
                        if step == last { dismiss() }
                        else { chosenStep = steps[step.rawValue + 1] }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!step.isComplete(in: document))
                    .accessibilityIdentifier("tutorial-continue")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .onChange(of: TutorialStep.outline.isComplete(in: document)) { _, completed in
            if completed, fitAfterRectangle {
                fitAfterRectangle = false
                document.fit()
            }
        }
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
