import AppKit
@preconcurrency import AVFoundation
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import UniformTypeIdentifiers

/// Freeze the geometry, finish and camera before the first frame. Upload the meshes once.
@MainActor
struct MotionMovie {
    enum Mode: String, CaseIterable, Codable {
        case timeline, showreel, compound, experience, mounted, comparison, motor, turntable, cinematic, storyboard, cutaway, cinematicCutaway, exploded, stagedExplosion, removal
        var onboard: Bool { self == .mounted || self == .comparison }
        var sections: Bool { self == .cutaway || self == .cinematicCutaway }
        var title: String {
            switch self {
            case .timeline: "Cinema Timeline"
            case .showreel: "Showreel · cameras and motion"
            case .experience: "Experience · bench"
            case .mounted: "Experience · on board"
            case .comparison: "Experience · compare control"
            case .compound: "Compound motion"
            case .motor: "Motor drive"
            case .turntable: "Turntable"
            case .cinematic: "Cinematic orbit"
            case .cutaway: "Section sweep"
            case .cinematicCutaway: "Cinematic cutaway"
            case .exploded: "Explode and assemble"
            case .stagedExplosion: "Explode by group and assemble"
            case .storyboard: "Travel saved Studio views"
            case .removal: "Removal sequence"
            }
        }
    }

    let geometry: GeometryService
    let mode: Mode
    let frameCount: Int
    let fps: Int
    let camera: Camera
    let bodies: [EvaluatedBody]
    let offsets: [CADID: SIMD3<Double>]
    let renderer: ViewportRenderer
    let studio: StudioSettings?
    let drive: MotorDrive.Resolved?
    let light: Bool
    let removal: RemovalMovie?
    let path: [SavedCameraView.Pose]
    let stages: [CADID: Int]
    let stageCount: Int
    let experienceRun: Experience.Run?
    let comparisonRun: Experience.Run?
    let compound: CompoundMotion?
    let driveTurns: Double
    let soundProgram: MechanicalScore.Program?
    let timing: ShotTiming?
    let timeline: CinemaTimeline?
    private let finishes: [CADID: BodyAppearancePreset]
    private let coatings: [CADID: [String: BodyAppearancePreset]]
    private let tangents: Bool

    /// Fractions mark the centers of the holds. Interpolate only between holds, so
    /// the mechanism keeps moving even when the viewer is studying a detail.
    struct ShotTiming {
        let fractions: [Double]
        let hold: Double

        init(count: Int, frames: Int, fractions: [Double]?, hold: Double) throws {
            guard count >= 2, frames >= count, (0...80).contains(hold) else {
                throw SketchError.invalid("Use two or more camera positions and a hold from 0 to 80 percent.")
            }
            let times = fractions ?? (0..<count).map { Double($0) / Double(count - 1) }
            guard times.count == count, times.first == 0, times.last == 1,
                  zip(times, times.dropFirst()).allSatisfy({ ($1 - $0) * Double(frames - 1) >= 1 - 1e-8 }) else {
                throw SketchError.invalid("Use one increasing time fraction per view from 0 to 1, at least one frame apart.")
            }
            self.fractions = times
            self.hold = hold / 100
        }

        func phase(_ t: Double) -> Double {
            let end = fractions.firstIndex { $0 > t } ?? (fractions.count - 1)
            guard end > 0 else { return 0 }
            let local = (t - fractions[end - 1]) / (fractions[end] - fractions[end - 1])
            return Double(end - 1) + min(1, max(0, (local - hold / 2) / (1 - hold)))
        }
    }

    init(document: SceneDocument, mode: Mode, seconds: Double?, fps: Int, removal: RemovalMovie? = nil, ghostBodyIDs: [CADID] = [],
         viewIDs: [CADID]? = nil, viewFractions: [Double]? = nil, holdPercent: Double? = nil, driveTurns: Double? = nil,
         timeline: CinemaTimeline? = nil, sound: Bool? = nil) throws {
        guard (mode == .timeline) == (timeline != nil) else {
            throw SketchError.invalid("Supply a timeline only in Cinema Timeline mode.")
        }
        self.timeline = timeline
        guard (mode == .removal) == (removal != nil), removal?.steps.isEmpty != true else {
            throw SketchError.invalid("Provide a verified removal sequence.")
        }
        self.removal = removal
        guard document.canExportMovie else { throw SketchError.invalid("Show a solid without a section or Blueprint and finish editing.") }
        geometry = document.geometry
        self.mode = mode
        let manifest = document.part.package.manifest
        let operating = mode == .experience || mode.onboard
        let program = operating || mode == .compound || mode == .showreel || mode == .timeline ? manifest.compoundMotion : nil
        guard mode != .compound || program != nil else { throw SketchError.invalid("Save a compound motion rig first.") }
        if let program {
            try program.validate(members: Set(document.part.assembledBodies.map(\.id)))
        }
        guard driveTurns == nil || (program != nil && (-20...20).contains(driveTurns ?? 0)),
              mode == .showreel || (viewFractions == nil && holdPercent == nil) else {
            throw SketchError.invalid("Choose Showreel for camera timing and a compound rig for drive turns (−20 to 20).")
        }
        if operating {
            guard let program, let p = program.experience, driveTurns == nil,
                  !mode.onboard || p.cameraJoint != nil else { throw SketchError.invalid("Save an Experience and choose a camera mount for an on-board shot. Omit drive turns.") }
            let samples = max(121,Int(p.seconds * 60)+1)
            if mode == .comparison {
                guard p.axes.contains(where: { $0.control != nil && $0.locked != true }) else {
                    throw SketchError.invalid("Choose a camera rig with an active controller to compare runs.")
                }
                comparisonRun = try p.uncontrolled().simulate(in:program,samples:samples)
            } else { comparisonRun = nil }
            experienceRun = try p.simulate(in:program,samples:samples)
        } else { experienceRun = nil; comparisonRun = nil }
        compound = program
        self.driveTurns = driveTurns ?? 1
        let playable = mode == .compound || mode == .showreel
        let score = playable && self.driveTurns != 0 ? program?.mechanicalScore?.program : nil
        guard sound != true || score != nil else {throw SketchError.invalid("Use audio with a moving Mechanical Score in Compound or Showreel.")}
        soundProgram = sound == false ? nil : score
        if let timeline {
            guard viewIDs == nil else { throw SketchError.invalid("Set viewID on individual timeline keys.") }
            path = try timeline.poses(in: document, settings: document.effectiveStudioSettings ?? StudioSettings.Preset.gallery.settings)
        } else if mode == .storyboard || mode == .showreel {
            let saved = manifest.savedCameraViews.filter { $0.pose.studio != nil }
            let ids = viewIDs ?? saved.map(\.id)
            guard (2...SavedCameraView.maximumCount).contains(ids.count) else {
                throw SketchError.invalid("Choose 2–20 Studio views for the camera path.")
            }
            path = try ids.map { id in
                guard let view = saved.first(where: { $0.id == id }) else {
                    throw SketchError.invalid("Use views saved in Photo Studio for the camera path.")
                }
                return view.pose
            }
        } else {
            guard viewIDs == nil else { throw SketchError.invalid("Choose Storyboard or Showreel for saved cameras.") }
            path = []
        }
        let motor = (mode == .motor || mode.sections || ((mode == .showreel || mode == .timeline) && program == nil)) ? try manifest.motorDrive?.resolve(in: document.part) : nil
        if mode == .motor, motor == nil { throw SketchError.invalid("Save a motor drive first.") }
        drive = motor
        let automatic: Double? = operating ? program?.experience?.seconds : mode == .timeline ? 12 : mode == .showreel ? max(6, Double(path.count - 1) * 3) : nil
        let removalSeconds = removal.map { Double($0.segmentCount) * 2 } ?? 6.0
        let defaultSeconds = score.map { min(60,max(0.25,$0.seconds * abs(driveTurns ?? 1))) } ?? automatic ?? motor?.duration ?? removalSeconds
        let duration = seconds ?? defaultSeconds
        if let removal, duration < 0.5 * Double(removal.segmentCount) {
            throw SketchError.invalid("Allow at least half a second for each pull or installation.")
        }
        guard (0.25...60).contains(duration), [12,24,30].contains(fps) else {
            throw SketchError.invalid("Choose 0.25–60 seconds at 12, 24 or 30 fps. Adjust motor speed or turns if needed.")
        }
        self.fps = fps
        frameCount = Int((duration * Double(fps)).rounded())
        timing = mode == .showreel ? try ShotTiming(count: path.count, frames: frameCount,
            fractions: viewFractions, hold: holdPercent ?? 24) : nil
        guard frameCount >= path.count else { throw SketchError.invalid("Allow a frame for each Studio view.") }
        let source = removal == nil ? document.visibleGeometry : document.part.assembledBodies
        try timeline?.validate(frames: frameCount, visible: Set(source.map(\.id)), drive: program != nil || motor != nil,
                               explosion: manifest.explodedView != nil)
        if let order = timeline?.buildOrder {
            let records = Dictionary(uniqueKeysWithValues: source.map { ($0.id, $0) })
            let first = Set(order)
            bodies = order.compactMap { records[$0] } + source.filter { !first.contains($0.id) }
        } else { bodies = source }
        guard (1...GeometryService.maximumAssemblyBodyCount).contains(bodies.count) else { throw ViewportPNG.Failure.invalidScene }
        let ghosts = Set(ghostBodyIDs)
        guard ghosts.count == ghostBodyIDs.count, ghosts.isSubset(of: Set(bodies.map(\.id))),
              ghosts.isEmpty || removal == nil else {
            throw SketchError.invalid("Choose distinct visible bodies to ghost outside removal sequences.")
        }
        var schedule: [CADID: Int] = [:], count = 0
        if mode == .stagedExplosion {
            let visible = Set(bodies.map(\.id))
            for group in manifest.explodedView?.groups ?? [] where group.distance > 0 {
                let members = group.bodyIDs.filter { visible.contains($0) }
                guard !members.isEmpty else { continue }
                for body in members { schedule[body] = count }
                count += 1
            }
            guard count > 0 else { throw SketchError.invalid("Show at least one moving group in the saved layout.") }
        }
        stages = schedule; stageCount = count
        var settings = document.effectiveStudioSettings
        if operating || !ghosts.isEmpty || removal != nil || mode == .cinematic || mode == .compound || mode.sections, settings == nil { settings = StudioSettings.Preset.gallery.settings }
        if mode.onboard { settings?.focalLengthMM = 37 }
        settings?.transparentPNG = false
        studio = settings
        let lens = document.camera.studioLens(settings)
        if operating {
            offsets = [:]
            if mode.onboard, let anchor = manifest.savedCameraViews.first(where: { $0.name == "Lens" }) {
                camera = Camera(savedPose:anchor.pose).studioLens(settings)
            } else { camera = lens }
        } else if let removal {
            offsets = [:]; camera = try removal.fitted(lens, bodies: bodies)
        } else if !path.isEmpty {
            offsets = manifest.explodedView?.offsets ?? [:]; camera = Camera(savedPose: path[0])
        } else if mode == .exploded || mode == .stagedExplosion {
            guard let layout = manifest.explodedView else { throw SketchError.invalid("Save an exploded layout first.") }
            offsets = layout.offsets
            camera = lens.framedForExplosion(bodies, offsets: offsets, viewport: CGSize(width: 1920, height: 1080)) ?? lens
        } else if mode.sections {
            offsets = [:]
            camera = motor.flatMap { [bodies] in lens.framedForMotor(bodies, travel: $0.pose(at: 1),
                aspect: 1920.0 / 1080, trackExtrema: $0.trackExtrema, orbit: mode == .cinematicCutaway) } ?? lens.framedForTurntable(bodies, offsets: [:])
        } else if mode == .turntable || mode == .cinematic {
            offsets = document.studioOffsets(settings); camera = lens.framedForTurntable(bodies, offsets: offsets)
        } else if let motor, settings == nil {
            offsets = [:]
            camera = lens.framedForMotor(bodies, travel: motor.pose(at: 1), aspect: 1920.0 / 1080, trackExtrema: motor.trackExtrema) ?? lens
        } else {
            offsets = document.studioOffsets(settings); camera = lens
        }
        let viewport = try ViewportRenderer()
        light = WorkspaceTheme.systemIsLight; renderer = viewport
        renderer.flexibleScene = FlexibleScene(document.part)
        var presets = document.viewportAppearancePresets
        for id in ghosts { presets[id] = .glass }
        coatings = document.viewportFaceFinishes.filter { !ghosts.contains($0.key) }
        finishes = presets
        tangents = document.viewportShowsTangentEdges
        try load(bodies, presets: presets, tangents: tangents)
    }

    private func load(_ bodies: [EvaluatedBody], presets: [CADID: BodyAppearancePreset], tangents: Bool) throws {
        let colors = bodies.map { body -> SIMD3<Float>? in
            guard let c = body.rgba, c.count >= 3 else { return nil }
            return SIMD3(Float(c[0]), Float(c[1]), Float(c[2]))
        }
        try renderer.setMeshes(bodies.map(\.scene.mesh), colors: colors, light: light)
        renderer.bodyAppearance = .init(increasedContrast: false, light: light, showsTangentEdges: tangents,
            presets: Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.offset, presets[$0.element.id] ?? .default) }),
            sources: bodies.map { ($0.id, $0.scene.mesh) }, coatings: coatings)
    }

    // Animate copies of the lens and lights. Start and finish on the authored pose.
    func cinematicPose(_ position: Double) -> (Camera, StudioSettings) {
        var view = camera
        var rig = studio ?? StudioSettings.Preset.gallery.settings
        let phase = position * 2 * Double.pi
        let travel = (1 - cos(phase)) / 2
        view.angles.x += Float(travel * .pi * 0.64)
        let degrees = (rig.lightRotation + 48 * sin(phase)).remainder(dividingBy: 360)
        rig.lightRotation = degrees
        if !rig.depthOfField { rig.aperture = 8 }
        rig.depthOfField = true
        let range = SavedCameraView.Studio.focusRange
        rig.focusOffsetMM = min(range.upperBound, max(range.lowerBound,
            rig.focusOffsetMM + Double(view.radius) * 0.28 * travel))
        return (view, rig)
    }

    // Keep the same photographic treatment for the entire shot. Travel the
    // saved lens, exposure, focus plane, light direction and exploded layout.
    func pathPose(_ position: Double) -> (Camera, StudioSettings)? {
        guard path.count >= 2 else { return nil }
        let sample = timeline?.sample(at: position)
        let phase = timing?.phase(position) ?? (min(1, max(0, position)) * Double(path.count - 1))
        let index = sample?.index ?? min(path.count - 2, Int(phase))
        let a = path[index], b = path[index + 1]
        guard let left = a.studio, let right = b.studio, let first = path[0].studio else { return nil }
        let progress = sample?.progress ?? (phase - Double(index))
        let t = sample?.blend ?? (progress * progress * (3 - 2 * progress))
        let start = timeline?.keys[index], end = timeline?.keys[index + 1]
        func lerp(_ x: Double, _ y: Double) -> Double { x + t * (y - x) }
        func angle(_ x: Double, _ y: Double) -> Double {
            (x + t * (y - x).remainder(dividingBy: 360)).remainder(dividingBy: 360)
        }
        var photo = StudioSettings(saved: first)
        if !StudioSettings.rayTracingSupported { photo.rayTracing = false }
        photo.transparentPNG = false
        photo.focalLengthMM = lerp(left.focalLengthMM, right.focalLengthMM)
        if let timeline, timeline.keys.contains(where: { $0.focusOffsetMM != nil || $0.aperture != nil }) {
            photo.depthOfField = true
        }
        photo.focusOffsetMM = lerp(start?.focusOffsetMM ?? left.focusOffsetMM, end?.focusOffsetMM ?? right.focusOffsetMM)
        photo.aperture = lerp(start?.aperture ?? left.aperture, end?.aperture ?? right.aperture)
        photo.exposure = lerp(start?.exposure ?? left.exposure, end?.exposure ?? right.exposure)
        photo.lightRotation = angle(start?.lightRotation ?? left.lightRotation, end?.lightRotation ?? right.lightRotation)
        photo.environmentRotation = angle(left.environmentRotation, right.environmentRotation)
        photo.explodedPercent = lerp(start?.explodedPercent ?? left.explodedPercent, end?.explodedPercent ?? right.explodedPercent)
        return (.move(from: Camera(savedPose: a), to: Camera(savedPose: b), progress: Float(progress)), photo)
    }

    // Stagger each group with some overlap. The return leg runs in reverse.
    static func separation(at position: Double, index: Int, count: Int) -> Double {
        let phase = max(0, min(1, (1 - abs(2 * position - 1)) / 0.90))
        let duration = max(0.25, 2 / Double(count + 1))
        let start = (1 - duration) * Double(index) / Double(max(1, count - 1))
        let t = max(0, min(1, (phase - start) / duration))
        return t * t * (3 - 2 * t)
    }

    func sweepPlane(_ position: Double) -> ViewportSection? {
        let direction = camera.eyeDirection
        let axis: ViewportSection.Axis = abs(direction.z) >= 0.35 ? .z :
            (abs(direction.x) > abs(direction.y) ? .x : .y)
        guard let range = axis.extent(of: bodies.map({ $0.scene.properties })) else { return nil }
        let positive = direction[axis.rawValue] < 0
        let amount = 0.235 * (1 - cos(position * 2 * .pi)) - 0.01
        guard amount > 0 else { return nil }
        let depth = (range.upperBound - range.lowerBound) * amount
        return ViewportSection(axis: axis, offset: positive ? range.lowerBound + depth : range.upperBound - depth,
                               keepPositive: positive)
    }

    private func caps(_ plane: ViewportSection, visible: [EvaluatedBody], translations: [SIMD3<Double>], motions: CompoundMotion.Frame) async throws -> ViewportSectionGeometry {
        var slices: [ViewportSectionGeometry.Slice] = []
        for (index, body) in visible.enumerated() {
            try Task.checkCancellation()
            var solid = body.scene.solid
            var bounds = body.scene.properties
            var transform = motions[body.id]?.transform ?? RigidTransform()
            transform.translation = translations[index]
            if transform.rotation != .zero || transform.translation != .zero {
                solid = try await geometry.transform(solid, by: transform)
                bounds = try await geometry.properties(of: solid)
            }
            guard plane.intersects(bounds) else { continue }
            if let surface = try await geometry.section(of: solid, origin: plane.sampleOrigin(in: bounds),
                                                        normal: plane.normal) {
                slices.append(.init(body: body.version, surface: surface))
            }
        }
        return ViewportSectionGeometry(surfaces: slices)
    }

    func motions(at position: Double) -> CompoundMotion.Frame {
        let phase = timeline?.sample(at: position).drive ?? position
        if let experienceRun, let compound, let p = compound.experience {
            return p.frame(experienceRun.at(position).states,in:compound)
        }
        if let compound { return compound.frame(SIMD3(360 * driveTurns * phase, 0, 0)) }
        return .init(drive?.pose(at: phase) ?? [:])
    }

    func png(at frame: Int) async throws -> Data {
        let image = try await image(at: frame)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ViewportPNG.Failure.encode
        }
        return data
    }

    func image(at frame: Int) async throws -> CGImage {
        let finish = try await enqueue(frame)
        return try await finish()
    }

    private func enqueue(_ frame: Int) async throws -> ViewportRenderer.PendingImage {
        guard (0..<frameCount).contains(frame) else { throw SketchError.invalid("Choose a frame inside the movie.") }
        let position = timeline?.position(frame: frame, count: frameCount) ?? (Double(frame) / Double(frameCount - 1))
        if let reference = comparisonRun, let active = experienceRun, let compound, let p = compound.experience {
            let off = try await render(frame, position, override:p.frame(reference.at(position).states,in:compound))
            let on = try await render(frame, position)
            return {
                let left = try await off()
                let right = try await on()
                return try Self.compareMounts(left,right,reference,active,position)
            }
        }
        return try await render(frame,position)
    }

    private func render(_ frame: Int, _ position: Double, override: CompoundMotion.Frame? = nil) async throws -> ViewportRenderer.PendingImage {
        let sample = timeline?.sample(at: position)
        let step = removal?.frame(at: position)
        var visible = step.map { current in bodies.filter { !current.absent.contains($0.id) } } ?? bodies
        if let sample, sample.build < 100 {
            // Keep the base visible even at zero. Add complete bodies without altering the model.
            visible = Array(bodies.prefix(1 + Int((Double(bodies.count - 1) * sample.build / 100).rounded())))
        }
        let stock = (mode == .compound || mode == .showreel) ? compound?.roseEngine : nil
        if let stock { visible = stock.displaying(visible, through:360*driveTurns*position) }
        if stock != nil || renderer.bodyAppearance.sources.count != visible.count {
            try load(visible, presets: removal?.records.mapValues(\.appearance) ?? finishes,
                     tangents: removal == nil && tangents)
        }
        let scored = timeline == nil && compound?.mechanicalScore != nil
        let motions = override ?? motions(at: scored ? Double(frame)/Double(frameCount) : position)
        let poseOnPath = pathPose(position)
        let spread = mode == .exploded ? 0.5 - 0.5 * cos(position * 2 * .pi)
            : (poseOnPath?.1.explodedPercent ?? 100) / 100
        var rotations: [Int: ViewportRenderer.BodyRotation] = [:]
        var translations = [SIMD3<Double>]()
        for (index, body) in visible.enumerated() {
            if let step {
                translations.append(step.moving.contains(body.id) ? step.travel : .zero)
                continue
            }
            let pose = motions[body.id]
            let separation = stages[body.id].map { Self.separation(at: position, index: $0, count: stageCount) } ?? spread
            translations.append((offsets[body.id] ?? .zero) * separation + (pose?.translation ?? .zero))
            if let pose, pose.angle != 0 { rotations[index] = .init(pivot: pose.pivot, axis: pose.axis, angle: pose.angle) }
        }
        var view = poseOnPath?.0 ?? camera
        if mode.onboard, let compound, let p = compound.experience {
            view = p.mounted(camera,poses:motions,rig:compound)
        }
        var lighting = poseOnPath?.1 ?? studio
        if mode == .cinematic || mode == .cinematicCutaway { (view, lighting) = cinematicPose(position) }
        // The progressive still budget belongs to PNG exports, not every movie frame.
        lighting?.pathSamples = 0
        if mode == .compound || mode == .showreel, let bank = compound?.writingBank, lighting?.decal == nil {
            lighting?.decal = .writingInk(bank, through: 360 * driveTurns * position, on: visible)
        }
        let plane = mode.sections ? sweepPlane(position) : timeline?.cut(at: sample?.section ?? 0, in: bodies)
        if let plane {
            try renderer.setSection(try await caps(plane, visible: visible, translations: translations, motions: motions))
        } else if mode.sections || timeline != nil {
            try renderer.setSection(nil)
        }
        if mode == .turntable { view.angles.x += Float(frame) * 2 * .pi / Float(frameCount) }
        renderer.setBodyTransforms(offsets: translations, rotations: rotations)
        let background = StudioSettings.clearColor(lighting, light: light, increasedContrast: false, forPNG: false)
        let finish = try renderer.enqueueMovieFrame(camera: view, section: plane, clearColor: background, studio: lighting)
        guard let removal, let step else { return finish }
        return { try await removal.caption(finish(), frame: step) }
    }

    // Codec discovery, AVAssetWriter setup and pixel conversion can all block.
    // Keep one sequential writer off the UI executor. Only rendering and
    // progress publication hop back to the main actor.
    @concurrent nonisolated func encode(to url: URL, ticket: ShopDrawingExportTicket,
                                       progress: @MainActor @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        try ticket.validate()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
            kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true])
        guard writer.canAdd(input) else { throw ViewportPNG.Failure.encode }
        writer.add(input)
        let track = try soundProgram.map {try InstrumentTrack(program:$0,fps:fps,frames:frameCount,turns:driveTurns,writer:writer)}
        guard writer.startWriting() else { throw writer.error ?? MovieFailure() }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adaptor.pixelBufferPool else { throw MovieFailure() }
        // At most two in flight, within the renderer’s three-buffer rings.
        // Consume in order and stop submitting whenever the encoder backs up.
        // AAC priming and H.264 frame reordering need independent queues.
        // Neither track may block the other from receiving its next sample.
        var audioFrame = 0
        func feedAudio() throws {
            guard let track else {return}
            while audioFrame < frameCount && track.input.isReadyForMoreMediaData {
                try track.append(audioFrame)
                audioFrame += 1
                if audioFrame == frameCount { track.input.markAsFinished() }
            }
        }
        var pending = try await enqueue(0)
        for i in 0..<frameCount {
            try Task.checkCancellation()
            try ticket.validate()
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            try feedAudio()
            while !input.isReadyForMoreMediaData {
                try feedAudio()
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? MovieFailure() }
                try await Task.sleep(for: .milliseconds(5))
            }
            let current = pending
            if i + 1 < frameCount { pending = try await enqueue(i + 1) }
            let image = try await current()
            try Task.checkCancellation()
            try ticket.validate()
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw MovieFailure() }
                try Self.draw(image, into: buffer)
                let time = CMTime(value: Int64(i), timescale: CMTimeScale(fps))
                guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? MovieFailure() }
            }
            await progress(Double(i + 1) / Double(frameCount))
        }
        input.markAsFinished()
        let deadline = ContinuousClock.now.advanced(by:.seconds(30))
        while track != nil && audioFrame < frameCount {
            try ticket.validate()
            guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? MovieFailure() }
            try feedAudio()
            try await Task.sleep(for:.milliseconds(5))
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MovieFailure() }
    }
    struct MovieFailure: LocalizedError {
        var errorDescription: String? { "The H.264 movie could not be encoded." }
    }
    private nonisolated static func draw(_ image: CGImage, into buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw MovieFailure() }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1920, height: 1080,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: flags) else { throw MovieFailure() }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    }
}

/// Only enable controls used by the selected export.
private final class MovieOptions: NSStackView {
    var modeChanged: (() -> Void)?
    @objc func updateMode() { modeChanged?() }
}

extension SceneDocument {
    var canExportMovie: Bool {
        !editing && !saving && !isExporting && !showsSketchCanvas && !visibleGeometry.isEmpty &&
            viewportSection == nil && blueprintSplit == nil
    }
    func writeMovie(_ movie: MotionMovie, to url: URL, overwrite: Bool, ticket: ShopDrawingExportTicket) async throws {
        guard canExportMovie else { throw MotionMovie.MovieFailure() }
        movieTicket = ticket
        movieProgress = 0
        defer { movieProgress = nil; movieTicket = nil }
        let observer = $part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        defer { observer.cancel() }
        try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
            try await movie.encode(to: staged, ticket: ticket) { self.movieProgress = $0 }
        }
    }
    func chooseMovie(installation: [RemovalPlanner.Pull] = []) {
        guard canExportMovie else { return }
        let manifest = part.package.manifest, evaluation = part.evaluationID
        let modes = MotionMovie.Mode.allCases.filter { mode in
            if !installation.isEmpty { return mode == .removal }
            return switch mode {
            case .experience: manifest.compoundMotion?.experience != nil
            case .mounted: manifest.compoundMotion?.experience?.cameraJoint != nil
            case .comparison: manifest.compoundMotion?.experience.map {
                $0.cameraJoint != nil && $0.axes.contains(where: { $0.control != nil && $0.locked != true })
            } ?? false
            case .compound: manifest.compoundMotion != nil
            case .motor: manifest.motorDrive != nil
            case .turntable, .cinematic, .cutaway, .cinematicCutaway: true
            case .removal, .timeline: false
            case .storyboard, .showreel: manifest.savedCameraViews.filter { $0.pose.studio != nil }.count >= 2
            case .exploded, .stagedExplosion: manifest.explodedView != nil
            }
        }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        picker.addItems(withTitles: modes.map(\.title))
        let ghostID = selectedBody.flatMap { id in visibleGeometry.contains(where: { $0.id == id }) ? id : nil }
        let ghost = NSButton(checkboxWithTitle: "Ghost selected body", target: nil, action: nil)
        let duration = NSPopUpButton()
        let seconds: [Double?] = [nil, 3, 6, 12, 20, 30, 45, 60]
        duration.addItems(withTitles: seconds.map { value in value.map { "\(Int($0)) seconds" } ?? "Automatic duration" })
        let hold = NSPopUpButton()
        hold.addItems(withTitles: ["Brief holds", "No holds", "Long holds"])
        let turns = NSPopUpButton()
        turns.addItems(withTitles: ["One turn", "Two turns", "Four turns", "Reverse", "Paused"])
        let stack = MovieOptions()
        stack.addArrangedSubview(picker)
        stack.addArrangedSubview(duration)
        hold.setAccessibilityLabel("Camera holds")
        turns.setAccessibilityLabel("Compound drive turns")
        duration.setAccessibilityLabel("Movie duration")
        picker.setAccessibilityLabel("Animation mode")
        stack.modeChanged = { [weak picker, weak hold, weak turns] in
            guard let picker, modes.indices.contains(picker.indexOfSelectedItem) else { return }
            let mode = modes[picker.indexOfSelectedItem]
            hold?.isEnabled = mode == .showreel
            turns?.isEnabled = mode == .compound || mode == .showreel
        }
        picker.target = stack
        picker.action = #selector(MovieOptions.updateMode)
        stack.updateMode()
        stack.orientation = .vertical
        if modes.contains(.showreel) || modes.contains(.compound) {
            let timing = NSStackView()
            if modes.contains(.showreel) { timing.addArrangedSubview(hold) }
            if modes.contains(.compound) { timing.addArrangedSubview(turns) }
            stack.addArrangedSubview(timing)
        }
        let audio=NSButton(checkboxWithTitle:"Include mechanical score",target:nil,action:nil)
        audio.state = .on
        if manifest.compoundMotion?.mechanicalScore != nil { stack.addArrangedSubview(audio) }
        if ghostID != nil { stack.addArrangedSubview(ghost) }
        stack.frame.size = NSSize(width: 320, height: CGFloat(stack.arrangedSubviews.count * 34))
        let accessory: NSView? = installation.isEmpty ? stack : nil
        let name = installation.isEmpty ? "MacCad Animation.mp4" : "Installation.mp4"
        let message = installation.isEmpty ? "Full HD · 24 fps · Holds apply to Showreel. Turns apply to compound motion."
            : "Verified installation · 1080p · 24 fps · Two seconds per step"
        let startExport: (URL) -> Void = { [weak self] url in
            guard let self else { return }
            let mode = modes[picker.indexOfSelectedItem]
            self.movieTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.movieTask = nil }
                do {
                    guard self.part.evaluationID == evaluation else { throw SketchError.invalid("The model changed. Review the route again.") }
                    let route = installation.isEmpty ? nil : RemovalMovie(steps: installation, sequence: .install,
                        records: Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) }))
                    let drivesRig = (mode == .compound || mode == .showreel) && manifest.compoundMotion != nil
                    let movie = try MotionMovie(document: self, mode: mode, seconds: seconds[duration.indexOfSelectedItem],
                        fps: 24, removal: route, ghostBodyIDs: ghost.state == .on ? [ghostID].compactMap { $0 } : [],
                        holdPercent: mode == .showreel ? [24, 0, 55][hold.indexOfSelectedItem] : nil,
                        driveTurns: drivesRig ? [1, 2, 4, -1, 0][turns.indexOfSelectedItem] : nil, sound: audio.state == .on ? nil : false)
                    try await self.writeMovie(movie, to: url, overwrite: true, ticket: ShopDrawingExportTicket())
                } catch is CancellationError {} catch { self.report(error) }
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            MacCadSavePanel.beginSheet(for: window, name: name, types: [.mpeg4Movie], title: "Export Animation",
                                       message: message, accessory: accessory, completion: startExport)
        } else if let url = MacCadSavePanel.choose(name: name, types: [.mpeg4Movie], title: "Export Animation") {
            startExport(url)
        }
    }
}

/// Share the exact PCM waveform with audition and WAV export. Interleave
/// audio in frame-sized chunks as the writer requests more input.
private final class InstrumentTrack {
    let input:AVAssetWriterInput
    let waveform:Data
    let format:CMAudioFormatDescription
    let count:Int

    init(program:MechanicalScore.Program, fps:Int, frames:Int, turns:Double, writer:AVAssetWriter) throws {
        let rate=MechanicalAcoustics.sampleRate
        count=rate/fps
        waveform=try InstrumentBuilder.audio(program,seconds:Double(frames)/Double(fps),turns:turns)
        var pcm=AudioStreamBasicDescription(mSampleRate:Double(rate),mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsSignedInteger|kAudioFormatFlagIsPacked,mBytesPerPacket:2,
            mFramesPerPacket:1,mBytesPerFrame:2,mChannelsPerFrame:1,mBitsPerChannel:16,mReserved:0)
        var description:CMAudioFormatDescription?
        guard waveform.count==44+2*count*frames,
              CMAudioFormatDescriptionCreate(allocator:kCFAllocatorDefault,asbd:&pcm,layoutSize:0,layout:nil,
                    magicCookieSize:0,magicCookie:nil,extensions:nil,formatDescriptionOut:&description)==noErr,
              let description else {throw MotionMovie.MovieFailure()}
        format=description
        input=AVAssetWriterInput(mediaType:.audio,outputSettings:[
            AVFormatIDKey:kAudioFormatMPEG4AAC,AVSampleRateKey:rate,AVNumberOfChannelsKey:1,AVEncoderBitRateKey:128000
        ],sourceFormatHint:format)
        guard writer.canAdd(input) else {throw MotionMovie.MovieFailure()}
        writer.add(input)
    }

    func append(_ frame:Int) throws {
        let size=count*2
        var block:CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator:kCFAllocatorDefault,memoryBlock:nil,blockLength:size,
                  blockAllocator:kCFAllocatorDefault,customBlockSource:nil,offsetToData:0,dataLength:size,
                  flags:0,blockBufferOut:&block)==noErr,let block else {throw MotionMovie.MovieFailure()}
        let copied=waveform.withUnsafeBytes { (buffer:UnsafeRawBufferPointer) in
            CMBlockBufferReplaceDataBytes(with:buffer.baseAddress!.advanced(by:44+size*frame),
                                          blockBuffer:block,offsetIntoDestination:0,dataLength:size)
        }
        let rate=CMTimeScale(MechanicalAcoustics.sampleRate)
        var time=CMSampleTimingInfo(duration:CMTime(value:1,timescale:rate),
            presentationTimeStamp:CMTime(value:Int64(frame*count),timescale:rate),decodeTimeStamp:.invalid)
        var sample:CMSampleBuffer?, bytes=2
        guard copied==noErr,CMSampleBufferCreateReady(allocator:kCFAllocatorDefault,dataBuffer:block,
                 formatDescription:format,sampleCount:count,sampleTimingEntryCount:1,sampleTimingArray:&time,
                 sampleSizeEntryCount:1,sampleSizeArray:&bytes,sampleBufferOut:&sample)==noErr,
              let sample,input.append(sample) else {throw MotionMovie.MovieFailure()}
    }
}

// MOD-155. Both frames use the same lens, clock, settings and camera joint.
// The ordinate is the actual composed rotation, not a sum of Euler angles.
private extension MotionMovie {
    static func compareMounts(_ left: CGImage, _ right: CGImage, _ off: Experience.Run,
                              _ on: Experience.Run, _ fraction: Double) throws -> CGImage {
        let width = 1920, height = 1080
        guard let colorSpace = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:colorSpace,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
            NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:1)
        }
        func text(_ s:String, _ x:CGFloat, _ y:CGFloat, _ size:CGFloat, _ tint:NSColor, numeric:Bool = false) {
            let font = numeric ? NSFont.monospacedDigitSystemFont(ofSize:size,weight:.medium) :
                NSFont.systemFont(ofSize:size,weight:.semibold)
            NSString(string:s).draw(at:CGPoint(x:x,y:y),withAttributes:[.font:font,.foregroundColor:tint])
        }
        func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ tint:NSColor) {
            ctx.setFillColor(tint.cgColor)
            ctx.fill(CGRect(x:x,y:y,width:w,height:h))
        }
        let muted = color(162,182,203), warm = color(255,160,76), cool = color(69,224,207)
        box(0,0,1920,1080,color(11,19,30))
        text("MacCad     /     Experience",48,1000,32,.white)
        text(String(format:"%.2f s   /   %.2f s",on.at(fraction).time,on.frames.last?.time ?? 0),1550,1000,30,muted,numeric:true)
        let top = max(1,ceil(max(off.frames.compactMap(\.mountDegrees).max() ?? 0,on.frames.compactMap(\.mountDegrees).max() ?? 0)))
        text("Mount rotation from rest",48,239,27,muted)
        text(String(format:"0 – %.0f°",top),1700,239,26,muted,numeric:true)
        for y: CGFloat in [48,124,200] { box(48,y,1824,1,color(55,73,92)) }
        ctx.interpolationQuality = .high
        for (image,run,x,tint,title) in [(left,off,CGFloat(48),warm,"Control off"),(right,on,CGFloat(976),cool,"Control on")] {
            box(x,930,8,41,tint)
            text(title,x+24,929,34,tint)
            text(String(format:"%.2f°  RMS",run.mountRMS ?? 0),x+666,930,31,.white,numeric:true)
            ctx.draw(image,in:CGRect(x:x,y:394,width:896,height:504))
            text(String(format:"%.2f°",run.at(fraction).mountDegrees ?? 0),x,307,50,tint,numeric:true)
            text("current angle",x+212,322,26,muted)
            ctx.setStrokeColor(tint.cgColor)
            ctx.setLineWidth(4)
            for (i,frame) in run.frames.enumerated() {
                let point = CGPoint(x:48+1824*Double(i)/Double(run.frames.count-1),y:48+152*(frame.mountDegrees ?? 0)/top)
                if i == 0 { ctx.move(to:point) } else { ctx.addLine(to:point) }
            }
            ctx.strokePath()
        }
        box(47+1824*fraction,38,3,176,.white)
        guard let result = ctx.makeImage() else { throw ViewportPNG.Failure.encode }
        return result
    }
}
