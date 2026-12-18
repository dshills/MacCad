import AppKit
import MacCadSketch

/// Read the current model on every visit, including after undo, redo and manual
/// edits. A suggestion only changes the lesson when the user chooses Follow.
struct LearningGuidance {
    var complete = false
    var hint: String?
    var suggestedStep: Int?
    var articleID: String?
    var exploring = false

    @MainActor static func evaluate(_ tour: LearningTour, step index: Int, in d: SceneDocument) -> Self {
        let steps = tour.steps
        guard steps.indices.contains(index) else { return Self() }
        let action = steps[index].action
        let topic = LearningHelp.context(d)
        let manifest = d.part.package.manifest
        let parameter: (name: String, target: Double, label: String) = switch tour {
        case .denebola: ("arms", 8, "spokes")
        case .leonardo: ("wing_span", 1440, "mm wingspan")
        default: ("mounting_pcd", 90, "mm bolt circle")
        }
        func matches(_ action: LearningTourStep.Action) -> Bool {
            switch action {
            case .plate(let step): return step.isComplete(in: d)
            case .view(let name):
                guard let view = manifest.savedCameraViews.first(where: { $0.name == name }) else { return false }
                return d.camera == Camera(savedPose: view.pose)
            case .feature(let name): return manifest.features.contains { $0.id == d.selectedFeature && $0.name == name }
            case .body(let name): return manifest.bodies.contains { $0.id == d.selectedBody && $0.name == name }
            case .parameters: return d.parameterValues[parameter.name]?.value == parameter.target
            case .runLinkage: return d.linkageState?.playing == true
            case .pauseLinkage: return d.linkageState?.playing == false
            case .closeLinkage: return d.linkageState == nil && d.linkageTask == nil
            case .editLinkage: return d.linkageOpen
            case .editBlade: return d.surfaceEditor != nil
            case .cycle: return d.suspensionOpen && d.suspensionControls.playing
            case .bump:
                let c = d.suspensionControls
                return d.suspensionOpen && !c.playing && abs(c.positive - 25) < 0.01
                    && abs(c.negative - 25) < 0.01 && abs(c.rack) < 0.01
            case .play: return d.playbackDrive != nil && d.motorPlaying
            case .pose(let fraction): return d.playbackDrive != nil && !d.motorPlaying && abs(d.motorFraction - fraction) < 0.01
            case .motor: return d.motorEditorID != nil || d.simulationDrive != nil
            case .section: return d.viewportSection != nil
            case .studio: return d.showsStudio && d.studioSettings.lightRig == .gallery && d.studioSettings.environment == .off
            case .metallic: return d.showsStudio && d.studioSettings.finish == .metallic
            case .cinema: return d.showsStudio && d.studioSettings.environment == .atelier
            case .render: return d.isExporting
            case .drawing, .study: return false // External review steps are user-confirmed.
            }
        }
        let done = matches(action)
        func detour(_ text: String, _ suggestion: Int? = nil, article: String? = nil) -> Self {
            Self(complete: done, hint: text, suggestedStep: suggestion == index ? nil : suggestion,
                 articleID: article ?? topic.id, exploring: true)
        }
        if let error = d.error ?? d.inputIssue?.message, !error.isEmpty {
            return detour(LearningHelp.suggestion(topic, for: error) ?? "Review the last change. Your place in this tour is saved.")
        }

        if case .plate(let step) = action {
            let solid = !d.part.bodies.isEmpty
            if solid && step.rawValue < TutorialStep.extrude.rawValue {
                return detour("You already have a solid. Keep your design and explore its section or blueprint.",
                              d.viewportSection == nil ? 4 : 5, article: "section")
            }
            if !solid && step.rawValue > TutorialStep.extrude.rawValue {
                let next = TutorialStep.allCases.first { !$0.isComplete(in: d) } ?? .extrude
                return detour("Build a solid first. You can return to the earliest unfinished step or continue by hand.",
                              next.rawValue, article: next == .extrude ? "extrude" : "sketch")
            }
            if d.command?.kind == .extrude && step != .extrude {
                return detour("You’re already extruding. Try a different depth and compare the preview.", 3)
            }
            if solid && d.viewportSection != nil && step != .section {
                return detour("You found Section. Drag the plane through your part to see where the opening ends.", 5)
            }
            if !solid && d.sketch == nil && TutorialStep.firstSketch(in: d) == nil && step != .sketch {
                return detour("This copy has no sketch yet. Start one on any plane, or return to the first step.", 0, article: "sketch")
            }
            if let sketch = d.sketch {
                let closed = TutorialStep.outline.isComplete(in: d)
                if closed && TutorialStep.opening.isComplete(in: d) && step.rawValue < 2 {
                    return detour("You drew both contours. Try extruding them together.", 3, article: "extrude")
                }
                if closed && sketch.draft.dimensionedRectangleDiagonal == nil && step.rawValue <= 2 {
                    return detour("A different outline works too. Draw a smaller loop inside or extrude this shape as it is.", 3)
                }
                if !closed && !sketch.draft.entities.isEmpty && !d.isSolvingSketchDraft {
                    return detour("Keep drawing. Join the endpoints to make a closed profile, or try a circle.", 1, article: "sketch")
                }
            }
        }

        // Prefer the tool being used over a selection or camera left behind by a prior step.
        func fitsTool(_ a: LearningTourStep.Action) -> Bool {
            switch (topic.id, a) {
            case ("sketch", .plate(.sketch)), ("sketch", .plate(.opening)), ("sketch", .plate(.outline)),
                 ("sketch", .plate(.extrude)), ("extrude", .plate(.extrude)),
                 ("section", .section), ("section", .plate(.blueprint)), ("section", .plate(.section)),
                 ("parameters", .parameters), ("motion", .play), ("motion", .pose), ("motion", .motor),
                 ("leonardo", .runLinkage), ("leonardo", .pauseLinkage),
                 ("leonardo", .closeLinkage), ("leonardo", .editLinkage),
                 ("simulation", .motor), ("suspension", .cycle), ("suspension", .bump),
                 ("freeform", .editBlade), ("studio", .studio), ("studio", .cinema),
                 ("studio", .metallic), ("studio", .render): return true
            default: return false
            }
        }
        // The saved Stroke and Planform cameras intentionally leave Studio on.
        let framingLeonardo = tour == .leonardo && topic.id == "studio"
        if topic.id != "workspace", !framingLeonardo, !fitsTool(action), !done {
            let candidates = steps.indices.filter { fitsTool(steps[$0].action) }
            let target = candidates.last { matches(steps[$0].action) } ?? candidates.first
            if let target {
                return detour("You found another part of the tour. Follow it now or stay on this step.", target)
            }
            if d.editing || d.isShowingExplodedView || d.measurementMode != nil || d.viewportSection != nil || d.showsStudio {
                return detour("Explore this tool at your own pace. Finish or close it to pick up here.")
            }
        }
        if !done, let later = steps.indices.first(where: { i in
            guard i > index else { return false }
            switch steps[i].action {
            case .runLinkage, .pauseLinkage, .editLinkage, .body, .feature, .pose, .play, .cycle, .bump, .editBlade, .section: return matches(steps[i].action)
            default: return false
            }
        }) {
            return detour("You’ve reached “\(steps[later].title)”. Jump there or keep exploring.", later)
        }
        if case .parameters = action, !done, d.part.package.manifest.revision > 1,
           let value = d.parameterValues[parameter.name]?.value {
            let label = parameter.label
            return detour("Your version has \(value.formatted()) \(label). Compare it with the original or keep your setting.", article: "parameters")
        }
        return Self(complete: done)
    }
}

extension TutorialStep {
    /// Recognize small custom profiles using the same region finder as Extrude.
    /// Bound the work during live sketch edits and ignore construction geometry.
    static func recognizes(_ draft: SketchDraft?, opening: Bool) -> Bool {
        guard let draft, !draft.entities.isEmpty, draft.entities.count <= 32 else { return false }
        if !opening && draft.dimensionedRectangleDiagonal != nil { return true }
        guard let regions = try? SketchRegions.find(in: draft) else { return false }
        return opening ? regions.contains { $0.boundaries.count > 1 } : !regions.isEmpty
    }
}
