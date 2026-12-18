import AppKit
import MacCadCore

enum LearningTour: String, CaseIterable, Codable, Sendable {
    case firstPart, leonardo, denebola, ascari, regent, lesmo, maranello, imperial, spindle

    var title: String {
        switch self {
        case .firstPart: "Make your first part"
        case .leonardo: "Leonardo · Spread the wings"
        case .denebola: "Denebola · Change a gear"
        case .ascari: "Ascari · Tune the suspension"
        case .regent: "Regent · Run a machining cycle"
        case .lesmo: "Lesmo · Trim a wing"
        case .maranello: "Maranello · Test a wing spar"
        case .imperial: "Imperial · Motion and Photo Studio"
        case .spindle: "Spindle · Work with MCP"
        }
    }

    var exampleNumber: Int? {
        switch self {
        case .firstPart: nil
        case .leonardo: 276
        case .denebola: 213
        case .ascari: 270
        case .regent: 247
        case .lesmo: 274
        case .maranello: 273
        case .imperial: 245
        case .spindle: 16
        }
    }

    var minutes: Int {
        switch self {
        case .firstPart, .leonardo, .spindle: 5
        case .regent: 2
        case .denebola, .lesmo: 3
        case .ascari, .maranello, .imperial: 4
        }
    }

    var steps: [LearningTourStep] {
        switch self {
        case .firstPart:
            TutorialStep.allCases.map { .init($0.title, $0.instruction, .plate($0)) }
        case .leonardo: [
            .init("Sight along the wings", "Recall Stroke. Find the two shoulder pivots and follow each spar to the tip. Which joints do you expect to fold?", .view("Stroke")),
            .init("Turn the crank", "Choose Run Linkage. Watch the shoulders lift and the outer wings fold. At 15 rpm the flywheel turns once for every three pedal turns.", .runLinkage,
                  prompt: "Use maccad_linkage on this practice copy with the current revision, previewStep 0 and play true. Report whether the whole stroke closes."),
            .init("Compare the strokes", "Choose Pause, then Results. Drag to 90°, then 270°. Watch the outer wings turn as they rise. Compare the cam angles and input torque.", .pauseLinkage,
                  prompt: "With maccad_linkage, pause at previewStep 30, then 90. Compare cam driverDegrees and torque at 90° and 270°. Find the largest absolute torque over the cycle."),
            .init("Return to the start", "Choose Done to leave playback. Watch the wings return to their starting pose. The saved study remains available.", .closeLinkage),
            .init("Inspect the drives", "Choose Edit Study… and compare wing cams #18 and #19. Each starts at 180°, reaches peak lift at 270° and returns to rest at 360°. Cancel to keep the settings.", .editLinkage,
                  prompt: "Read the saved study with maccad_linkage. Explain the pinion ratio and how the two signed cam lifts mirror one another. Keep the model unchanged."),
            .init("Stretch the spars", "Open Parameters. Change wing_span from 1,360 to 1,440 mm. Preview and apply the change. Each tip moves out 40 mm.", .parameters,
                  prompt: "Preview a change to wing_span from 1360 to 1440 mm with maccad_edit_parameter. Show the affected features and wait for approval before applying."),
            .init("Compare the span", "Recall Planform. Compare the distance between the tips with the width of the central frame. Run Linkage again, or undo the parameter edit to compare the original wings.", .view("Planform"))
        ]
        case .denebola: [
            .init("Count the spokes", "Recall Open web in Saved Views. Follow one brass spoke from the keyed hub to the rim. Count six openings.", .view("Open web")),
            .init("Change one number", "Choose Modify → Parameters. Set arms to 8 and preview. Only the center wheel should change. Apply the preview to keep the eight spokes in this copy.", .parameters),
            .init("Check the mesh", "After closing Parameters, recall Meshing teeth. Orbit the drive to see where the steel pinion meets the brass wheel. The tooth spacing stayed the same.", .view("Meshing teeth")),
            .init("Reframe the assembly", "Recall Denebola. Compare the outer wheels with the new center wheel. Use File → Save to keep your version.", .view("Denebola"))
        ]
        case .ascari: [
            .init("Find the steering linkage", "Recall Parabolica. From above, trace the tie rods from the steering rack to each wheel.", .view("Parabolica")),
            .init("Watch the springs", "Choose Model, then Modify → Suspension Study. Press Cycle. Watch the two red springs move in opposite directions, then pause.", .cycle),
            .init("Measure bump travel", "Center the rack and move both wheels to +25 mm on the travel graph. Look for about 14.46 mm of compression at each damper.", .bump),
            .init("Compare steering setups", "Try Search in the study. Compare peak toe change across 49 positions, then reset and close the study. Recall Chicane for a closer look at the wishbones.", .view("Chicane"))
        ]
        case .regent: [
            .init("Locate the headstock", "Recall Feed train. Look for the four collet fingers around the bar. The stock will feed toward the turret.", .view("Feed train")),
            .init("Follow the stock", "Choose Motion → Play Drive. The fingers open, the stock advances 22 mm, and the spindle accelerates. Watch the turret index.", .play),
            .init("Review the end of the cut", "Pause and scrub near the end of the cycle. Watch the cutoff slide, falling part and right-hand counter drum. Close playback when ready.", .pose(0.95)),
            .init("Make the drive stall", "Choose Edit Drive → Simulate. In Motor load and requirements, change available torque from 1.5 to 0.4 N·m. Press Play. The 0.42 N·m load stalls the drive. Close without saving.", .motor)
        ]
        case .lesmo: [
            .init("Find the three blades", "Recall Cascade. Follow the gold edge of the first blade to the vented endplate.", .view("Cascade")),
            .init("Find the trimmed surface", "Return to Model and select Blade 1 in History. Look for the cut where the blade meets its trimming surface.", .feature("Blade 1")),
            .init("Choose the opposite side", "Edit Blade 1. In Freeform → Kept region, set U to 0.50 and V to 0.05. Choose Keep at probe, then Preview. Volume drops from about 22,652 to 10,082 mm³.", .editBlade),
            .init("Compare with the original", "Cancel the edit and recall Lesmo. The original trimmed edge should meet its gold piping again.", .view("Lesmo"))
        ]
        case .maranello: [
            .init("Look under the bodywork", "Recall Officina to lift the bodywork away from the floor. Locate the rear wing behind the engine cover.", .view("Officina")),
            .init("Find the rear wing", "Recall Monza. Look between the endplates for the narrow spar supporting the flap.", .view("Monza")),
            .init("Choose the load path", "Return to Model and select DRS spar in the navigator. Open Modify → Structural Study. Clamp the low X end and load the other end downward with 500 N at 24 divisions.", .body("DRS spar")),
            .init("Double the load", "In Structural Study, solve at 500 N, then try 1,000 N. Look for tip displacement to double from about 0.347 to 0.694 mm. Close the study when done.", .study)
        ]
        case .imperial: [
            .init("Identify the six stations", "Recall Royal. Pick a toolholder to follow through the next station change.", .view("Royal")),
            .init("Run the indexer", "Choose Motion → Play Drive. Watch the roller enter the slot, turn the wheel and leave as the locking pin seats.", .play),
            .init("Stop halfway", "Pause and move the playhead to 50%. The dial is about 29.43° clockwise and the locking pin is 7.6 mm below its starting position.", .pose(0.5)),
            .init("Seat the next tool", "Scrub to 100%. Check that your tool moved exactly one station. Close playback to return to the starting position.", .pose(1)),
            .init("Light the turret", "Choose Studio and the Gallery preset. Look at how the long softbox reflections wrap around the cobalt enamel, steel and brass.", .studio),
            .init("Compare finishes", "Try the Metallic finish and rotate the light 45°. Follow the highlight along the toolholders. Return to Original to recover the individual materials.", .metallic),
            .init("Render a still", "Choose the Cinema preset with Original materials for a dark backdrop and strip lighting. Orbit to frame the turret, then use Export Studio PNG to choose a resolution and save your still.", .cinema),
            .init("Export the photograph", "Use Export Studio PNG. Select your resolution and a new filename, or cancel to keep experimenting with the live preview.", .render)
        ]
        case .spindle: [
            .init("Identify the two solids", "Select the housing, then copy the prompt to a connected MCP client. Check the two body IDs and revision before suggesting any change.", .body("Aluminum Bearing Housing"),
                  prompt: "Use maccad_get_model on the open spindle cartridge practice copy. Identify Aluminum Bearing Housing and Steel Threaded Spindle. Report their IDs, revision and mounting_pcd. Do not edit anything."),
            .init("Measure the fit", "Choose Inspect → Section to see the spindle in the bore. Ask MCP to measure the clearance. Expect a 1 mm gap and zero overlap.", .section,
                  prompt: "Use maccad_measure with kind clearance between the housing and spindle in this copy. Report distanceMM and overlapMM3."),
            .init("Preview a wider bolt circle", "Use Modify → Parameters to try the change by hand, or send this prompt with the editor closed. Review the preview before applying.", .parameters,
                  prompt: "On the same copy trace mounting_pcd with maccad_trace_dependencies. Preview changing it from 88 to 90 mm with maccad_edit_parameter. Keep thread_length at 15 mm. Wait for approval before applying."),
            .init("Check the drawing", "After applying, ask MCP to check the fit again. Choose Drawing → Shop Drawing for the housing and look for PCD Ø90 mm. Choose a new PDF path for export.", .drawing,
                  prompt: "Recheck the same clearance and overlap. If unchanged, ask me for a new PDF path and export the housing’s saved layout via maccad_shop_drawing. Do not overwrite the original.")
        ]
        }
    }
}

struct LearningTourStep {
    let title: String
    let instruction: String
    let action: Action
    let prompt: String?

    init(_ title: String, _ instruction: String, _ action: Action, prompt: String? = nil) {
        self.title = title
        self.instruction = instruction
        self.action = action
        self.prompt = prompt
    }

    enum Action {
        case plate(TutorialStep), view(String), feature(String), body(String), parameters, editBlade
        case runLinkage, pauseLinkage, closeLinkage, editLinkage
        case cycle, bump, play, pose(Double), motor, section, drawing, study, studio, metallic, cinema, render
    }

    var target: String {
        switch action {
        case .plate(.sketch): "Sketch"
        case .plate(.outline), .plate(.opening): "Precision"
        case .plate(.extrude): "Extrude"
        case .plate(.blueprint), .plate(.section), .section: "Inspect"
        case .view: "Saved Views"
        case .feature, .editBlade: "History"
        case .body: "Navigator"
        case .parameters, .cycle, .study: "Modify"
        case .bump: "Suspension"
        case .play, .motor, .pose, .runLinkage, .pauseLinkage, .closeLinkage, .editLinkage: "Motion"
        case .drawing: "Drawing"
        case .studio, .metallic, .cinema, .render: "Studio"
        }
    }
}

extension LearningTourStep {
    struct Offer {
        let title: String
        let perform: @MainActor () throws -> Void
    }

    /// A fresh practice document may lack earlier geometry. Offer the prerequisite
    /// explicitly, one command at a time. Never replay edits while opening a file.
    @MainActor
    func offer(in document: SceneDocument) -> Offer? {
        guard !document.isWorking, !document.isSolvingSketchDraft, !document.fileFinalizing,
              document.confirmation == nil else { return nil }

        let manifest = document.part.package.manifest
        func model() {
            if document.showsStudio { document.toggleStudio() }
            document.showBlueprint(false)
            document.showSection(false)
        }
        switch action {
        case .plate(let step):
            guard !step.isComplete(in: document) else { return nil }
            // The hole is optional. Any finished solid can go straight to
            // inspection, even if it was imported or built without a sketch.
            let required: TutorialStep
            if !document.part.bodies.isEmpty {
                required = step
            } else {
                let prerequisites: [TutorialStep] = [.sketch, .outline, .extrude]
                required = prerequisites.first {
                    $0.rawValue < step.rawValue && !$0.isComplete(in: document)
                } ?? step
            }
            guard let command = required.action(in: document) else { return nil }
            return Offer(title: command.title) { command.perform(in: document) }
        case .view(let name):
            guard document.canManageSavedCameraViews,
                  let view = manifest.savedCameraViews.first(where: { $0.name == name }) else { return nil }
            return Offer(title: "Recall \(name)") { document.recallCameraView(view.id) }
        case .parameters:
            guard document.canEditParameters else { return nil }
            return Offer(title: "Open Parameters") { model(); document.beginParameterEditing() }
        case .feature(let name):
            guard document.canStartFeature, let feature = manifest.features.first(where: { $0.name == name }) else { return nil }
            return Offer(title: "Select \(name)") { model(); document.selectFeature(feature.id) }
        case .editBlade:
            guard document.canStartFeature, document.surfaceEditor == nil,
                  let feature = manifest.features.first(where: { $0.name == "Blade 1" }) else { return nil }
            return Offer(title: "Edit Blade 1") {
                model()
                document.selectFeature(feature.id)
                document.editSelected()
            }
        case .body(let name):
            guard document.canStartFeature, let body = manifest.bodies.first(where: { $0.name == name }) else { return nil }
            return Offer(title: name == "DRS spar" ? "Select DRS spar" : "Select Housing") {
                model()
                document.selectBody(body.id)
            }
        case .study:
            guard document.canStartFeature, let spar = manifest.bodies.first(where: { $0.name == "DRS spar" }),
                  let window = NSApp.mainWindow as? MacCadWindow, window.sceneDocument === document,
                  window.attachedSheet == nil else { return nil }
            return Offer(title: "Structural Study") {
                model()
                document.selectBody(spar.id)
                document.openStructuralStudy()
            }
        case .cycle, .bump:
            guard document.canStartFeature || document.suspensionOpen,
                  !document.suspensionControls.staged, let study = manifest.suspension else { return nil }
            let cycle: Bool
            if case .cycle = action { cycle = true } else { cycle = false }
            return Offer(title: cycle ? "Cycle Suspension" : "Set +25 mm") {
                let controls = cycle ? SuspensionControls(playing: true) : SuspensionControls(positive: 25, negative: 25)
                try document.checkBindings(study)
                let pose = try controls.solve(study)
                guard pose.minimumGap >= study.setup.minimumGap else { throw MCPFailure("The tires need more clearance.") }
                model()
                if !document.suspensionOpen { document.openSuspension() }
                document.suspensionControls = controls
                document.suspensionPose = pose.motion
            }
        case .runLinkage, .pauseLinkage:
            guard manifest.mechanism?.study != nil else { return nil }
            if let live = document.linkageState {
                if case .pauseLinkage = action {
                    guard live.playing else { return nil }
                    return Offer(title: "Pause") { document.seekLinkage(document.linkageState?.step ?? live.step) }
                }
                guard !live.playing else { return nil }
                return Offer(title: "Play") { document.playLinkage() }
            }
            guard document.canRunLinkage, document.linkageTask == nil else { return nil }
            return Offer(title: "Run Linkage") { document.runLinkage() }
        case .closeLinkage:
            guard document.linkageState != nil else { return nil }
            return Offer(title: "Done") { document.closeLinkage() }
        case .editLinkage:
            guard document.canRunLinkage, document.linkageTask == nil, !document.linkageOpen else { return nil }
            return Offer(title: "Edit Study…") { document.linkageOpen = true }
        case .play:
            guard manifest.motorDrive != nil else { return nil }
            if let playback = document.playbackDrive {
                return Offer(title: "Replay Drive") {
                    document.pauseMotor()
                    document.positionMotor(playback, at: 0)
                    document.playMotor(playback)
                }
            }
            guard document.canBeginMotor else { return nil }
            return Offer(title: "Play Drive") { document.playSavedDrive() }
        case .pose(let fraction):
            guard manifest.motorDrive != nil, document.playbackDrive != nil || document.canBeginMotor else { return nil }
            return Offer(title: "Pause at \(Int(fraction * 100))%") {
                if document.playbackDrive == nil { document.playSavedDrive() }
                guard let drive = document.playbackDrive else { throw MCPFailure("Unable to play this drive.") }
                document.pauseMotor()
                document.positionMotor(drive, at: fraction)
            }
        case .motor:
            guard manifest.motorDrive != nil, document.playbackDrive != nil || document.canBeginMotor else { return nil }
            return Offer(title: "Edit Drive") {
                if document.playbackDrive != nil { document.editPlayingDrive() } else { document.beginMotor() }
            }
        case .section:
            guard document.canInspectViewport, !document.visibleGeometry.isEmpty else { return nil }
            return Offer(title: "Show Section") { document.showSection(true) }
        case .studio, .metallic, .cinema:
            guard document.playbackDrive != nil || document.canSwitchStudio || document.showsStudio else { return nil }
            let title: String
            switch action {
            case .studio: title = "Gallery Lighting"
            case .metallic: title = "Try Metallic"
            default: title = "Cinema Lighting"
            }
            return Offer(title: title) {
                if document.playbackDrive != nil { document.closeMotor() }
                if !document.showsStudio { document.toggleStudio() }
                guard document.effectiveStudioSettings != nil else { throw MCPFailure("Finish editing before opening Studio.") }
                switch action {
                case .metallic:
                    document.studioSettings.finish = .metallic
                    document.studioSettings.lightRotation = 45
                case .studio: document.studioSettings = document.studioSettings.applying(.gallery)
                default: document.studioSettings = document.studioSettings.applying(.cinema)
                }
            }
        case .render:
            guard document.canExportImage(.studio),
                  let controller = NSApp.windows.compactMap({ $0.windowController as? DocumentWindow })
                    .first(where: { $0.sceneDocument === document }) else { return nil }
            return Offer(title: "Export Studio PNG…") { controller.chooseImageExport(.studio) }
        case .drawing:
            guard document.canShowShopDrawing,
                  let housing = manifest.bodies.first(where: { $0.name == "Aluminum Bearing Housing" }),
                  let controller = NSApp.windows.compactMap({ $0.windowController as? DocumentWindow })
                    .first(where: { $0.sceneDocument === document }) else { return nil }
            return Offer(title: "Shop Drawing") { controller.showShopDrawing(body: housing.id) }
        }
    }
}
