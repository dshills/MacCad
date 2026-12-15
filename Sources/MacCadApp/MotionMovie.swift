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
        case motor, turntable, cinematic, cutaway, cinematicCutaway, exploded, removal
        var sections: Bool { self == .cutaway || self == .cinematicCutaway }
        var title: String {
            switch self {
            case .motor: "Motor drive"
            case .turntable: "Turntable"
            case .cinematic: "Cinematic orbit"
            case .cutaway: "Section sweep"
            case .cinematicCutaway: "Cinematic cutaway"
            case .exploded: "Explode and assemble"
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

    init(document: SceneDocument, mode: Mode, seconds: Double?, fps: Int, removal: RemovalMovie? = nil, ghostBodyIDs: [CADID] = []) throws {
        guard (mode == .removal) == (removal != nil), removal?.steps.isEmpty != true else {
            throw SketchError.invalid("Provide a verified removal sequence.")
        }
        self.removal = removal
        guard document.canExportMovie else { throw SketchError.invalid("Show a solid without a section or Blueprint and finish editing.") }
        geometry = document.geometry
        self.mode = mode
        let manifest = document.part.package.manifest
        let motor = (mode == .motor || mode.sections) ? try manifest.motorDrive?.resolve(in: document.part) : nil
        if mode == .motor, motor == nil { throw SketchError.invalid("Save a motor drive first.") }
        drive = motor
        let duration = seconds ?? motor?.duration ?? removal.map { Double($0.segmentCount) * 2 } ?? 6
        if let removal, duration < 0.5 * Double(removal.segmentCount) {
            throw SketchError.invalid("Allow at least half a second for each pull or installation.")
        }
        guard (0.25...60).contains(duration), [12,24,30].contains(fps) else {
            throw SketchError.invalid("Choose 0.25–60 seconds at 12, 24 or 30 fps. Adjust motor speed or turns if needed.")
        }
        self.fps = fps
        frameCount = Int((duration * Double(fps)).rounded())
        bodies = removal == nil ? document.visibleGeometry : document.part.assembledBodies
        guard (1...GeometryService.maximumAssemblyBodyCount).contains(bodies.count) else { throw ViewportPNG.Failure.invalidScene }
        let ghosts = Set(ghostBodyIDs)
        guard ghosts.count == ghostBodyIDs.count, ghosts.isSubset(of: Set(bodies.map(\.id))),
              ghosts.isEmpty || removal == nil else {
            throw SketchError.invalid("Choose distinct visible bodies to ghost outside removal sequences.")
        }
        var settings = document.effectiveStudioSettings
        if !ghosts.isEmpty || removal != nil || mode == .cinematic || mode.sections, settings == nil { settings = StudioSettings.Preset.gallery.settings }
        settings?.transparentPNG = false
        studio = settings
        let lens = document.camera.studioLens(settings)
        if let removal {
            offsets = [:]
            camera = try removal.fitted(lens, bodies: bodies)
        } else if mode == .exploded {
            guard let layout = manifest.explodedView else { throw SketchError.invalid("Save an exploded layout first.") }
            offsets = layout.offsets
            camera = lens.framedForExplosion(bodies, offsets: offsets, viewport: CGSize(width: 1920, height: 1080)) ?? lens
        } else if mode.sections {
            offsets = [:]
            camera = motor.flatMap { [bodies] in lens.framedForMotor(bodies, travel: $0.pose(at: 1),
                aspect: 1920.0 / 1080, trackExtrema: $0.trackExtrema) } ?? lens.framedForTurntable(bodies, offsets: [:])
        } else if mode == .turntable || mode == .cinematic {
            offsets = document.studioOffsets(settings)
            camera = lens.framedForTurntable(bodies, offsets: offsets)
        } else if let motor, settings == nil {
            offsets = [:]
            camera = lens.framedForMotor(bodies, travel: motor.pose(at: 1), aspect: 1920.0 / 1080,
                                         trackExtrema: motor.trackExtrema) ?? lens
        } else {
            offsets = document.studioOffsets(settings)
            camera = lens
        }
        let viewport = try ViewportRenderer()
        light = WorkspaceTheme.systemIsLight
        renderer = viewport
        var presets = document.viewportAppearancePresets
        for id in ghosts { presets[id] = .glass }
        try load(bodies, presets: presets, tangents: document.viewportShowsTangentEdges)
    }

    private func load(_ bodies: [EvaluatedBody], presets: [CADID: BodyAppearancePreset], tangents: Bool) throws {
        let colors = bodies.map { body -> SIMD3<Float>? in
            guard let c = body.rgba, c.count >= 3 else { return nil }
            return SIMD3(Float(c[0]), Float(c[1]), Float(c[2]))
        }
        try renderer.setMeshes(bodies.map(\.scene.mesh), colors: colors, light: light)
        renderer.bodyAppearance = .init(increasedContrast: false, light: light, showsTangentEdges: tangents,
            presets: Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.offset, presets[$0.element.id] ?? .default) }),
            sources: bodies.map { ($0.id, $0.scene.mesh) })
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

    private func caps(_ plane: ViewportSection, motions: [CADID: MotorDrive.Motion]) async throws -> ViewportSectionGeometry {
        var slices: [ViewportSectionGeometry.Slice] = []
        for body in bodies {
            try Task.checkCancellation()
            var solid = body.scene.solid
            var bounds = body.scene.properties
            if let pose = motions[body.id], pose.angle != 0 || pose.translation != .zero {
                solid = try await geometry.transform(solid, by: pose.transform)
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

    func image(at frame: Int) async throws -> CGImage {
        let position = Double(frame) / Double(frameCount - 1)
        let step = removal?.frame(at: position)
        let visible = step.map { current in bodies.filter { !current.absent.contains($0.id) } } ?? bodies
        if let removal, renderer.bodyAppearance.sources.count != visible.count {
            try load(visible, presets: removal.records.mapValues(\.appearance), tangents: false)
        }
        let motions = drive?.pose(at: position) ?? [:]
        let spread = mode == .exploded ? 0.5 - 0.5 * cos(position * 2 * .pi) : 1.0
        var rotations: [Int: ViewportRenderer.BodyRotation] = [:]
        var translations = [SIMD3<Double>]()
        for (index, body) in visible.enumerated() {
            if let step {
                translations.append(step.moving.contains(body.id) ? step.travel : .zero)
                continue
            }
            let pose = motions[body.id]
            translations.append((offsets[body.id] ?? .zero) * spread + (pose?.translation ?? .zero))
            if let pose, pose.angle != 0 { rotations[index] = .init(pivot: pose.pivot, axis: pose.axis, angle: pose.angle) }
        }
        var view = camera
        var lighting = studio
        if mode == .cinematic || mode == .cinematicCutaway { (view, lighting) = cinematicPose(position) }
        let plane = mode.sections ? sweepPlane(position) : nil
        if let plane {
            try renderer.setSection(try await caps(plane, motions: motions))
        } else if mode.sections {
            try renderer.setSection(nil)
        }
        if mode == .turntable { view.angles.x += Float(frame) * 2 * .pi / Float(frameCount) }
        renderer.setBodyTransforms(offsets: translations, rotations: rotations)
        let background = StudioSettings.clearColor(lighting, light: light, increasedContrast: false, forPNG: false)
        let image = try await renderer.captureViewport(width: 1920, height: 1080, camera: view, framing: nil,
            blueprintSplit: nil, section: plane, clearColor: background, contourWidth: 1, studio: lighting)
        if let removal, let step { return try removal.caption(image, frame: step) }
        return image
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
        guard writer.startWriting() else { throw writer.error ?? MovieFailure() }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adaptor.pixelBufferPool else { throw MovieFailure() }
        for i in 0..<frameCount {
            try Task.checkCancellation()
            try ticket.validate()
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? MovieFailure() }
                try await Task.sleep(for: .milliseconds(5))
            }
            let image = try await image(at: i)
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
        let panel = NSSavePanel()
        let manifest = part.package.manifest
        let evaluation = part.evaluationID
        let modes = MotionMovie.Mode.allCases.filter { mode in
            if !installation.isEmpty { return mode == .removal }
            return switch mode {
            case .motor: manifest.motorDrive != nil
            case .turntable, .cinematic, .cutaway, .cinematicCutaway: true
            case .removal: false
            case .exploded: manifest.explodedView != nil
            }
        }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        picker.addItems(withTitles: modes.map(\.title))
        let ghostID = selectedBody.flatMap { id in visibleGeometry.contains(where: { $0.id == id }) ? id : nil }
        let ghost = NSButton(checkboxWithTitle: "Ghost selected body", target: nil, action: nil)
        if installation.isEmpty {
            if ghostID != nil {
                let stack = NSStackView(views: [picker, ghost])
                stack.orientation = .vertical
                stack.frame.size = NSSize(width: 255, height: 62)
                panel.accessoryView = stack
            } else { panel.accessoryView = picker }
        }
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.title = "Export Animation"
        panel.message = "Full HD · 24 fps · Motor speed or six seconds for camera and layout moves"
        panel.nameFieldStringValue = "MacCad Animation.mp4"
        if !installation.isEmpty {
            panel.message = "Verified installation · 1080p · 24 fps · Two seconds per step"
            panel.nameFieldStringValue = "Installation.mp4"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let mode = modes[picker.indexOfSelectedItem]
        movieTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.movieTask = nil }
            do {
                guard self.part.evaluationID == evaluation else { throw SketchError.invalid("The model changed. Review the route again.") }
                let route = installation.isEmpty ? nil : RemovalMovie(steps: installation, sequence: .install,
                    records: Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) }))
                let movie = try MotionMovie(document: self, mode: mode, seconds: nil, fps: 24, removal: route,
                                            ghostBodyIDs: ghost.state == .on ? [ghostID].compactMap { $0 } : [])
                try await self.writeMovie(movie, to: url, overwrite: true, ticket: ShopDrawingExportTicket())
            } catch is CancellationError {} catch { self.report(error) }
        }
    }
}
