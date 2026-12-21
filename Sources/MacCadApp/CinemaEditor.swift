import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

/// JSON sidecars contain the same options as export_animation. The editor never changes the workspace.
struct CinemaRecipe: Equatable, Codable {
    var timeline: CinemaTimeline
    var seconds = 12.0
    var fps = 24
    var driveTurns: Double?
    var ghostBodyIDs: [CADID]?

    @MainActor func movie(_ doc: SceneDocument) throws -> MotionMovie {
        try MotionMovie(document: doc, mode: .timeline, seconds: seconds, fps: fps,
                        ghostBodyIDs: ghostBodyIDs ?? [], driveTurns: driveTurns, timeline: timeline)
    }
}

@MainActor
struct CinemaEditor: View {
    @ObservedObject var document: SceneDocument
    let close: () -> NSWindow?
    let views: [SavedCameraView]
    let bodies: [BodyRecord]
    let hasMotor, hasRig, hasExplosion: Bool
    let evaluation: UUID

    @State private var recipe: CinemaRecipe
    @State private var selection = 0
    @State private var frame = 0
    @State private var image: CGImage?
    @State private var movie: MotionMovie?
    @State private var playing = false
    @State private var error: String?
    @State private var rendering = true
    @State private var sourceFilter = ""

    init(document: SceneDocument, close: @escaping () -> NSWindow?) {
        self.document = document
        self.close = close
        let manifest = document.part.package.manifest
        evaluation = document.part.evaluationID
        let ids = Set(document.visibleGeometry.map(\.id))
        bodies = manifest.bodies.filter { ids.contains($0.id) }
        hasRig = manifest.compoundMotion != nil
        hasMotor = manifest.motorDrive != nil
        hasExplosion = manifest.explodedView != nil
        let saved = manifest.savedCameraViews.filter { $0.pose.studio != nil }
        views = saved
        var keys: [CinemaTimeline.Key] = saved.enumerated().map { i, view in
            .init(fraction: Double(i) / Double(max(1, saved.count - 1)), viewID: view.id)
        }
        if keys.isEmpty { keys = [.init(fraction: 0)] }
        if keys.count == 1 { keys.append(.init(fraction: 1, lightRotation: 75)) }
        _recipe = State(initialValue: CinemaRecipe(timeline: .init(keys: keys)))
    }

    private var keys: [CinemaTimeline.Key] { recipe.timeline.keys }
    private var key: Binding<CinemaTimeline.Key> {
        Binding(get: { keys[min(selection, keys.count - 1)] }, set: { value in
            guard keys.indices.contains(selection) else { return }
            recipe.timeline.keys[selection] = value
            select(selection)
        })
    }
    private var count: Int { Int((recipe.seconds * Double(recipe.fps)).rounded()) }
    private var peak: Int { recipe.timeline.returnLoop == true ? count / 2 : count - 1 }
    private var time: Double { Double(frame) / Double(recipe.fps) }
    private var progress: Double { recipe.timeline.position(frame: min(frame, count - 1), count: count) }

    private func select(_ i: Int) {
        playing = false
        selection = i
        frame = Int((keys[i].fraction * Double(peak)).rounded())
    }

    private func addKey() {
        guard let i = keys.firstIndex(where: { $0.fraction > progress }), i > 0 else { return }
        let gap = 1 / Double(peak) - 1e-8
        guard progress - keys[i-1].fraction >= gap, keys[i].fraction - progress >= gap else { return }
        var inserted = keys[i - 1]
        inserted.fraction = progress
        recipe.timeline.keys.insert(inserted, at: i)
        select(i)
    }

    private func value<T>(_ optional: Binding<T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { optional.wrappedValue ?? fallback }, set: { optional.wrappedValue = $0 })
    }

    private func field(_ title: String, _ binding: Binding<Double?>, default initial: Double,
                       limits: ClosedRange<Double>, step: Double = 1, travel: Double? = nil) -> some View {
        let number = value(binding, initial)
        let radius = min(limits.upperBound, max(abs(number.wrappedValue), travel ?? limits.upperBound))
        let track = travel == nil ? limits : -radius...radius
        return VStack(spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                TextField(title, value: Binding(get: { number.wrappedValue }, set: {
                    number.wrappedValue = min(limits.upperBound, max(limits.lowerBound, $0))
                }), format: .number.precision(.fractionLength(0...4)))
                .multilineTextAlignment(.trailing).frame(width: 74).monospacedDigit()
                Button { binding.wrappedValue = nil } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.plain).disabled(binding.wrappedValue == nil)
                    .accessibilityLabel("Restore " + title)
            }
            Slider(value: number, in: track, step: step).accessibilityLabel(title)
        }.controlSize(.small)
    }

    private var keyPanel: some View {
        let source = views.first(where: { $0.id == key.wrappedValue.viewID })?.pose.studio
        let rig = source.map { StudioSettings(saved: $0) } ?? document.effectiveStudioSettings ?? StudioSettings.Preset.gallery.settings
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Key", selection: Binding(get: { selection }, set: { select($0) })) {
                    ForEach(keys.indices, id: \.self) { i in
                        Text("\(i + 1)   ·   \(keys[i].fraction * Double(peak) / Double(recipe.fps), specifier: "%.2f") s").tag(i)
                    }
                }
                Button(role: .destructive) {
                    recipe.timeline.keys.remove(at: selection)
                    select(selection - 1)
                } label: { Image(systemName: "trash") }
                .disabled(selection == 0 || selection >= keys.count - 1)
                .accessibilityLabel("Delete key")
            }
            if selection > 0 && selection + 1 < keys.count {
                let gap = 1 / Double(peak)
                let low = keys[selection - 1].fraction + gap, high = keys[selection + 1].fraction - gap
                if high > low {
                    Slider(value: key.fraction, in: low...high) { Text("Time") }.accessibilityLabel("Key time")
                }
            }
            Picker("Camera", selection: key.viewID) {
                Text("Current view").tag(CADID?.none)
                ForEach(views) { Text($0.name).tag(Optional($0.id)) }
            }
            if views.isEmpty {
                Text("Save views in Photo Studio to travel between cameras.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("To next", selection: key.curve) {
                Text("Auto").tag(CinemaTimeline.Curve?.none)
                ForEach(CinemaTimeline.Curve.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }.disabled(selection == keys.count - 1)
            if hasRig || hasMotor {
                field("Drive cycle", key.driveFraction, default: key.wrappedValue.fraction, limits: 0...1, step: 0.001)
            }
            Divider()
            field("Focus offset · mm", key.focusOffsetMM, default: rig.focusOffsetMM,
                  limits: SavedCameraView.Studio.focusRange, step: 0.1, travel: max(10, Double(document.camera.radius)))
            field("Aperture · ƒ", key.aperture, default: rig.aperture, limits: SavedCameraView.Studio.apertureRange, step: 0.1)
            field("Light · °", key.lightRotation, default: rig.lightRotation, limits: -180...180)
            field("Exposure · EV", key.exposure, default: rig.exposure, limits: -2...2, step: 0.05)
            Divider()
            field("Section · %", key.sectionPercent, default: 0, limits: 0...100)
            HStack {
                Picker("Axis", selection: value($recipe.timeline.sectionAxis, .y)) {
                    ForEach(CinemaTimeline.Axis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                Toggle("Keep +", isOn: value($recipe.timeline.keepPositive, true))
            }
            if hasExplosion {
                field("Explode · %", key.explodedPercent, default: rig.explodedPercent, limits: 0...100)
            }
            if bodies.count > 1 {
                field("Build · %", key.buildPercent, default: 100, limits: 0...100)
                order
            }
            if hasRig {
                field("Compound turns", $recipe.driveTurns, default: 1, limits: -20...20, step: 0.05)
            }
        }
    }

    private var order: some View {
        let ids = recipe.timeline.buildOrder ?? []
        let ghosts = recipe.ghostBodyIDs ?? []
        let placed = Set(ids)
        return DisclosureGroup("Parts · whole movie") {
            VStack(alignment: .leading) {
                Text("Add parts in reveal order. The rest follow in assembly order.").font(.caption)
                TextField("Find a part", text: $sourceFilter)
                ForEach(bodies.lazy.filter { sourceFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(sourceFilter) }.prefix(12)) { part in
                    HStack {
                        Text(part.name).lineLimit(1).truncationMode(.middle).help(part.name)
                        Spacer()
                        Button {
                            let list = ghosts.contains(part.id) ? ghosts.filter { $0 != part.id } : ghosts + [part.id]
                            recipe.ghostBodyIDs = list.isEmpty ? nil : list
                        } label: { Image(systemName: ghosts.contains(part.id) ? "eye.slash.fill" : "eye") }
                            .help("Toggle glass").accessibilityLabel("Ghost " + part.name)
                        Button {
                            let list = placed.contains(part.id) ? ids.filter { $0 != part.id } : ids + [part.id]
                            recipe.timeline.buildOrder = list.isEmpty ? nil : list
                        } label: {
                            if let index = ids.firstIndex(of: part.id) { Text("\(index + 1)") }
                            else { Image(systemName: "plus") }
                        }.accessibilityLabel("Toggle order for " + part.name)
                    }
                }
                Button("Reset parts") { recipe.timeline.buildOrder = nil; recipe.ghostBodyIDs = nil }
            }.controlSize(.small)
        }
    }

    private var timeline: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(playing ? "Pause" : "Play").keyboardShortcut(.space, modifiers: [])
                Text("\(time, specifier: "%.2f") s").monospacedDigit().frame(width: 66)
                Slider(value: Binding(get: { Double(min(frame, count - 1)) }, set: { playing = false; frame = Int($0) }),
                       in: 0...Double(count - 1), step: 1).accessibilityLabel("Scrub movie")
                Button("Add key", systemImage: "plus.diamond", action: addKey)
                    .disabled(keys.count >= 64 || keys.contains { abs($0.fraction - progress) < 1 / Double(peak) - 1e-8 })
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("CAMERA")
                    Text("DRIVE").foregroundStyle(.cyan)
                    Text("BUILD").foregroundStyle(.orange)
                    Text("SECTION").foregroundStyle(.mint)
                }.font(.caption2.weight(.semibold)).frame(width: 64)
                GeometryReader { area in
                    let width = max(1, area.size.width - 24)
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.7))
                        Canvas { context, size in
                            for i in 0..<3 {
                                let base = size.height * CGFloat(i + 2) / 4 - 3
                                let tint: Color = [.cyan, .orange, .mint][i]
                                context.fill(Path(CGRect(x: 12, y: base, width: width, height: 1)), with: .color(tint.opacity(0.2)))
                                var line = Path()
                                for step in 0...240 {
                                    let t = Double(step) / 240
                                    let s = recipe.timeline.sample(at: t)
                                    let value = [hasMotor || hasRig ? s.drive : 0, s.build / 100, s.section / 100][i]
                                    let point = CGPoint(x: 12 + width * t, y: base - value * (size.height / 4 - 6))
                                    if step == 0 { line.move(to: point) } else { line.addLine(to: point) }
                                }
                                context.stroke(line, with: .color(tint), lineWidth: 1.5)
                            }
                            context.fill(Path(CGRect(x: 12 + progress * width, y: 0, width: 1, height: size.height)),
                                         with: .color(.white.opacity(0.7)))
                        }
                        ForEach(keys.indices, id: \.self) { i in
                            Button { select(i) } label: {
                                Image(systemName: "diamond.fill").foregroundStyle(i == selection ? .orange : .white)
                            }.buttonStyle(.plain).position(x: 12 + keys[i].fraction * width, y: 12)
                            .accessibilityLabel("Select key \(i + 1)")
                        }
                    }
                }
            }.frame(height: 88)
        }
    }

    private var monitor: some View {
        ZStack {
            Color.black
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
            if rendering && !playing { ProgressView().controlSize(.small).padding(9).background(.regularMaterial, in: Circle()) }
        }.clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private struct Request: Equatable {
        let recipe: CinemaRecipe
        let evaluation: UUID
        let frame: Int
        let playing: Bool
    }
    @State private var built: CinemaRecipe?
    private func update() async {
        do {
            guard document.part.evaluationID == evaluation else { throw SketchError.invalid("The model changed. Reopen Cinema Timeline.") }
            rendering = true
            if recipe != built || movie == nil {
                try await Task.sleep(for: .milliseconds(120))
                movie = try recipe.movie(document)
                built = recipe
            }
            guard let movie else { return }
            let begin = ContinuousClock.now
            let picture = try await movie.image(at: min(frame, count - 1))
            try Task.checkCancellation()
            image = picture; rendering = false; error = nil
            if playing {
                try await Task.sleep(until: begin.advanced(by: .seconds(1.0 / Double(recipe.fps))), clock: .continuous)
                if frame + 1 == count && recipe.timeline.returnLoop != true { playing = false }
                else { frame = (frame + 1) % count }
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription; rendering = false; playing = false
        }
    }

    private func save(_ format: UTType) {
        playing = false
        do {
            let frozen = try recipe.movie(document)
            let ext = format.preferredFilenameExtension ?? "mp4"
            guard let url = MacCadSavePanel.choose(name: "Cinema.\(ext)", types: [format]) else { return }
            guard document.part.evaluationID == evaluation else { throw SketchError.invalid("The model changed. Reopen Cinema Timeline.") }
            if format == .json {
                let coder = JSONEncoder(); coder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try coder.encode(recipe).write(to: url, options: .atomic)
            } else if format == .png {
                let index = min(frame, count - 1)
                Task {
                    do { try await frozen.png(at: index).write(to: url, options: .atomic) }
                    catch { self.error = error.localizedDescription }
                }
            } else if close() != nil {
                document.movieTask = Task { @MainActor [document] in
                    defer { document.movieTask = nil }
                    do { try await document.writeMovie(frozen, to: url, overwrite: true, ticket: ShopDrawingExportTicket()) }
                    catch is CancellationError {} catch { document.report(error) }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    private func open() {
        playing = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let next = try JSONDecoder().decode(CinemaRecipe.self, from: Data(contentsOf: url))
            _ = try next.movie(document)
            selection = 0; frame = 0; recipe = next
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("Cinema Timeline", systemImage: "film.stack").font(.headline)
                Spacer()
                Stepper("\(recipe.seconds, specifier: "%.2f") s", value: $recipe.seconds, in: 0.25...60, step: 0.25)
                    .monospacedDigit().fixedSize()
                Picker("Frames per second", selection: $recipe.fps) {
                    ForEach([12, 24, 30], id: \.self) { Text("\($0) fps").tag($0) }
                }.labelsHidden().frame(width: 85)
                Toggle("Return loop", isOn: value($recipe.timeline.returnLoop, false))
            }
            HStack(spacing: 16) {
                VStack(spacing: 16) {
                    monitor
                    timeline
                }
                Divider()
                ScrollView { keyPanel.padding(.trailing, 12) }.frame(width: 245)
            }
            if let error { Text(error).foregroundStyle(.red).lineLimit(2) }
            HStack {
                Button("Close") { _ = close() }.keyboardShortcut(.cancelAction)
                Menu("Timeline") {
                    Button("Open JSON…", action: open)
                    Button("Save JSON…") { save(.json) }
                }.fixedSize()
                Spacer()
                Text("\(count) frames  ·  1080p").foregroundStyle(.secondary).font(.caption)
                Button("Save Frame…") { save(.png) }
                Button("Export Movie…") { save(.mpeg4Movie) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: count) { frame = min(frame, count - 1) }
        .task(id: Request(recipe: recipe, evaluation: document.part.evaluationID, frame: frame, playing: playing)) {
            await update()
        }
    }
}
