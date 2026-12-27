import SwiftUI
import MacCadCore
import MacCadSketch

/// HIST-26. All four cards use the same camera as the original. Changing the
/// ranking never reruns geometry or changes the user's selection.
struct ConceptStudioSheet: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    var onComparisonReady: (([String]) -> Void)? = nil

    private typealias Row = MacCadMCP.Object
    @State private var studio: ConceptStudio?
    private struct Step {
        var seed: ConceptStudio.Option?
        var first = ""
        var second = ""
        var spread = 15.0
        var palettes = true
    }
    private struct ViewRequest: Equatable {
        let review: UUID?
        let preset: StudioSettings.Preset
        let orbit: SIMD2<Double>
    }
    @State private var step = Step()
    @State private var history: [(Step, String)] = []
    @State private var orbit = SIMD2<Double>.zero
    @State private var rendering = false
    @State private var imageIssue: String?
    @State private var review: DesignOptionReview?
    @State private var rows: [Row] = []
    @State private var baseline = Row()
    @State private var varied: [ConceptStudio.Driver] = []
    @State private var photos: [String: CGImage] = [:]
    @State private var selected = ""
    @State private var goal: ConceptStudio.Goal = .volume
    @State private var preset: StudioSettings.Preset = .cinema
    @State private var issue: String?
    @State private var pending = true
    @State private var generation = UUID()

    private var chosen: Row { rows.first { $0["name"] as? String == selected } ?? [:] }
    private var eligible: Bool { !pending && review != nil && chosen["eligible"] as? Bool == true }
    private var drivers: [ConceptStudio.Driver] { studio?.drivers ?? [] }
    private var axes: [String]? { step.first.isEmpty ? nil : [step.first, step.second].filter { !$0.isEmpty } }
    private var viewRequest: ViewRequest { .init(review: review?.id, preset: preset, orbit: orbit) }
    private var ready: Int { rows.filter { $0["eligible"] as? Bool == true }.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill").font(.title).foregroundStyle(Color.accentColor.gradient)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Concept Studio").font(.title2.weight(.semibold))
                    Text(pending ? "Comparing designs…" : "\(ready) of 4 ready to preview").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text("Orbit").foregroundStyle(.secondary)
                        ControlGroup { orbitButtons }
                    }.fixedSize()
                    Menu("Orbit") { orbitButtons }.fixedSize()
                }
                .disabled(review == nil || photos.isEmpty)
                Picker("Rank by", selection: $goal) {
                    ForEach(ConceptStudio.Goal.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
                Picker("Lighting", selection: $preset) {
                    ForEach(StudioSettings.Preset.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                gallery.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.045))
                Divider()
                GeometryReader { bounds in
                    inspector(compact: bounds.size.height < 550)
                }.frame(width: 265)
            }
            Divider()
            HStack {
                if !history.isEmpty {
                    Button("Back", systemImage: "chevron.backward") {
                        guard let previous = history.popLast() else { return }
                        step = previous.0
                        selected = previous.1
                        refresh()
                    }.keyboardShortcut("[", modifiers: .command)
                }
                Button("Start Over") {
                    step = Step()
                    history = []
                    selected = ""
                    refresh()
                }
                Spacer()
                if rendering { ProgressView().controlSize(.small) }
                Text("Apply as one undoable edit.").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Preview Concept") {
                    guard let review else { return }
                    do { try review.preview(selected, in: document); close() }
                    catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!eligible)
            }.padding(14)
        }
        .frame(minWidth: 810, idealWidth: 1080, minHeight: 570, idealHeight: 760)
        .task(id: generation) { await compare(generation) }
        .task(id: viewRequest) { await render(viewRequest) }
        .onChange(of: document.part.evaluationID) {
            step = Step()
            history = []
            selected = ""
            refresh()
        }
    }

    private func inspector(compact: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 8 : 12) {
                if let original = photos["Original"] {
                    Image(decorative: original, scale: 1).resizable().scaledToFit()
                        .clipShape(.rect(cornerRadius: 9))
                        .frame(maxWidth: .infinity, maxHeight: compact ? 90 : nil)
                } else if review != nil && imageIssue == nil && rows.contains(where: { $0["panel"] != nil }) {
                    Color.clear.aspectRatio(16.0 / 9, contentMode: .fit).frame(maxHeight: compact ? 90 : nil)
                }
                if !baseline.isEmpty {
                    measure("Original", goal.display(baseline))
                    Divider()
                }
                if let imageIssue { Text(imageIssue).font(.callout).foregroundStyle(.secondary) }
                if !chosen.isEmpty { selectionInfo }
                if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                if studio != nil { controls }
            }.padding(compact ? 12 : 16)
        }
    }

    @ViewBuilder private var orbitButtons: some View {
        turn("Orbit left", "arrow.left", [-30, 0])
        turn("Orbit right", "arrow.right", [30, 0])
        turn("Tilt up", "arrow.up", [0, 15])
        turn("Tilt down", "arrow.down", [0, -15])
        Button("Reset view", systemImage: "arrow.counterclockwise") { orbit = .zero }
            .labelStyle(.iconOnly).help("Restore the original view").disabled(orbit == .zero)
    }

    private func turn(_ label: String, _ icon: String, _ change: SIMD2<Double>) -> some View {
        Button(label, systemImage: icon) {
            orbit.x = (orbit.x + change.x).truncatingRemainder(dividingBy: 360)
            let pitch = document.camera.orbitDegrees.y
            orbit.y = min(90 - pitch, max(-90 - pitch, orbit.y + change.y))
        }.labelStyle(.iconOnly).help(label + " in all five views")
    }

    @ViewBuilder private var gallery: some View {
        if rows.count == 4 {
            let leader = goal.leader(rows)
            VStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { line in
                    HStack(spacing: 12) {
                        ForEach(0..<2, id: \.self) { column in
                            card(rows[2 * line + column], leader: leader)
                        }
                    }
                }
            }.padding(16).disabled(pending).opacity(pending ? 0.45 : 1)
                .overlay { if pending { ProgressView() } }
        } else if pending {
            ProgressView("Rebuilding concepts and checking limits…")
        } else {
            ContentUnavailableView("Adjust the comparison", systemImage: "slider.horizontal.3",
                                   description: Text(issue ?? "Choose a different driving dimension."))
        }
    }

    private func card(_ row: Row, leader: String?) -> some View {
        let name = row["name"] as? String ?? ""
        let active = selected == name
        let passed = row["eligible"] as? Bool == true
        let failures = row["failed"] as? [String] ?? []
        let dims = row["dimensions"] as? [String: Double] ?? [:]
        let values = varied.compactMap { driver -> String? in
            guard let value = dims[driver.name] else { return nil }
            let key = driver.name.replacingOccurrences(of: "_", with: " ")
            return key + " " + StudySheet.number(value) + (driver.unit.isEmpty ? "" : " " + driver.unit)
        }.joined(separator: "  ·  ")
        let reason = failures.first ?? "Rebuild failed"
        let badge = passed ? (leader == name ? goal.title : "Ready") : reason
        let tint = passed ? (leader == name ? Color.accentColor : Color.secondary) : Color.orange
        return Button { selected = name } label: {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.opacity(0.16)
                    if let photo = photos[name] {
                        Image(decorative: photo, scale: 1).resizable().scaledToFit()
                    } else if row["error"] != nil {
                        Label("Couldn’t rebuild", systemImage: "exclamationmark.triangle")
                    } else if imageIssue != nil {
                        Label("Measurements only", systemImage: "ruler")
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        Text(name).font(.headline).lineLimit(1).help(name)
                        Spacer(minLength: 4)
                        Label(badge, systemImage: passed ? (leader == name ? "star.fill" : "checkmark") : "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(tint)
                            .help(passed ? badge : "Blocked · " + reason)
                    }
                    if !values.isEmpty {
                        Text(values).font(.caption).lineLimit(1).minimumScaleFactor(0.85).help(values)
                    }
                    HStack {
                        Text(goal.display(row))
                        Spacer(minLength: 2)
                        if let delta = goal.delta(row, from: baseline) {
                            Text(delta).help("Compared with the original")
                        }
                    }.font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }.padding(.horizontal, 12).padding(.vertical, values.isEmpty ? 12 : 8).background(.background)
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
                active ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: active ? 2.5 : 1))
            .contentShape(.rect)
        }.buttonStyle(.plain)
        .accessibilityValue(passed ? badge : "Blocked · " + reason)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func measure(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).lineLimit(1).help(name)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary).fixedSize()
        }
    }

    private var selectionInfo: some View {
        let dims = chosen["dimensions"] as? [String: Double] ?? [:]
        let failed = chosen["failed"] as? [String] ?? []
        return VStack(alignment: .leading, spacing: 7) {
            measure(selected, goal.display(chosen)).font(.headline)
            if goal == .mass, chosen["metrics"] != nil, goal.score(chosen) == nil {
                Text("Assign a density to every visible body to rank by mass.").foregroundStyle(.secondary)
            }
            if !dims.isEmpty {
                Text("Original → selected").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            ForEach(drivers.filter { dims[$0.name] != nil }, id: \.name) { d in
                let from = StudySheet.number(d.value)
                let to = StudySheet.number(dims[d.name] ?? d.value)
                let values = (from == to ? to : from + " → " + to) + (d.unit.isEmpty ? "" : " " + d.unit)
                measure(d.name.replacingOccurrences(of: "_", with: " "), values)
            }
            if let count = chosen["recoloredBodies"] as? Int, count > 0 {
                measure("New finish", count == 1 ? "1 body" : "\(count) bodies")
            }
            if let error = chosen["error"] as? String { Text(error).foregroundStyle(.orange) }
            if !failed.isEmpty { Text("Blocked by " + failed.joined(separator: " · ")).foregroundStyle(.orange) }
            if !drivers.isEmpty {
                Button("Refine Selection") {
                    guard let review else { return }
                    do {
                        let next = try ConceptStudio.seed(selected, from: review, in: document.part)
                        history.append((step, selected))
                        step.seed = next
                        step.spread = 5
                        selected = ""
                        refresh()
                    } catch { issue = error.localizedDescription }
                }.disabled(!eligible)
                .help("Keep this finish and dimensions, then explore nearby sizes.")
            }
        }.font(.callout)
    }

    @ViewBuilder private var controls: some View {
        Divider()
        if drivers.isEmpty {
            Text("Add an unlocked numeric parameter to vary geometry. For now you can compare finishes.").foregroundStyle(.secondary)
        } else {
            if let seed = step.seed { Text("Around \(seed.name)").font(.headline) }
            let sizes = step.seed == nil && studio?.configurations.isEmpty == false
            Picker("Vary", selection: setting(\.first)) {
                Text(sizes ? "Saved sizes" : "Automatic").tag("")
                ForEach(drivers, id: \.name) { Text($0.name).tag($0.name) }
            }
            if !step.first.isEmpty && drivers.count > 1 {
                Picker("And", selection: setting(\.second)) {
                    Text("None").tag("")
                    ForEach(drivers.filter { $0.name != step.first }, id: \.name) { Text($0.name).tag($0.name) }
                }
            }
            if !sizes || !step.first.isEmpty {
                Stepper("Spread   ±\(Int(step.spread))%", value: setting(\.spread), in: 1...50)
            }
            if step.seed == nil || step.seed?.finishes?.isEmpty == false {
                Toggle(step.seed == nil ? "Vary finishes" : "Keep selected finish", isOn: setting(\.palettes))
            }
        }
    }

    private func setting<T>(_ key: WritableKeyPath<Step, T>) -> Binding<T> {
        Binding(get: { step[keyPath: key] }, set: { value in
            step[keyPath: key] = value
            if step.first.isEmpty || step.second == step.first { step.second = "" }
            refresh()
        })
    }

    private func render(_ request: ViewRequest) async {
        guard let review, review.id == request.review else { return }
        rendering = true
        defer { if viewRequest == request { rendering = false } }
        do {
            if !photos.isEmpty { try await Task.sleep(for: .milliseconds(90)) }
            let images = try await review.conceptPhotos(orbit: request.orbit, preset: request.preset)
            try Task.checkCancellation()
            guard viewRequest == request, !images.isEmpty else { return }
            photos = images
            imageIssue = nil
            onComparisonReady?(Array(images.keys))
        } catch {
            if viewRequest == request && !Task.isCancelled {
                photos = [:]
                imageIssue = error.localizedDescription
            }
        }
    }

    private func refresh() {
        pending = true
        rendering = false
        generation = UUID()
    }

    private func compare(_ token: UUID) async {
        guard token == generation else { return }
        review = nil
        issue = nil
        defer { if token == generation { pending = false } }
        do {
            if studio != nil { try await Task.sleep(for: .milliseconds(135)) }
            let model = try ConceptStudio(document.part.package.manifest)
            studio = model
            let recipe = try model.generate(document.part, axes: axes, spread: step.spread, palettes: step.palettes, seed: step.seed)
            let run = try DesignOptionReview(document.part, additional: [])
            let (result, _) = try await run.compare(recipe.options, in: document, preset: preset, image: true,
                                                    presentation: .conceptCards)
            guard token == generation else { return }
            let options = result["alternatives"] as? [Row] ?? []
            // Toggling palettes changes the generated names but keeps the
            // four dimension combinations in the same order.
            if recipe.source == "dimensions", !varied.isEmpty,
               let slot = rows.firstIndex(where: { $0["name"] as? String == selected }),
               options.indices.contains(slot), let name = options[slot]["name"] as? String {
                selected = name
            }
            photos = [:]
            review = run
            varied = recipe.axes.compactMap { key in model.drivers.first { $0.name == key } }
            baseline = result["original"] as? Row ?? [:]
            rows = options
            imageIssue = result["imageIssue"] as? String
            if !options.contains(where: { $0["name"] as? String == selected }) {
                let passing = options.first { $0["eligible"] as? Bool == true }
                selected = goal.ranking(options).first ?? (passing ?? options.first)?["name"] as? String ?? ""
            }
        } catch {
            guard token == generation && !Task.isCancelled else { return }
            rows = []
            photos = [:]
            baseline = [:]
            imageIssue = nil
            issue = error.localizedDescription
        }
    }
}
