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
    @State private var seed: ConceptStudio.Option?
    @State private var review: DesignOptionReview?
    @State private var rows: [Row] = []
    @State private var baseline = Row()
    @State private var photos: [String: CGImage] = [:]
    @State private var selected = ""
    @State private var goal: ConceptStudio.Goal = .volume
    @State private var preset: StudioSettings.Preset = .cinema
    @State private var first = ""
    @State private var second = ""
    @State private var spread = 15.0
    @State private var palettes = true
    @State private var issue: String?
    @State private var pending = true
    @State private var generation = UUID()

    private var chosen: Row { rows.first { $0["name"] as? String == selected } ?? [:] }
    private var eligible: Bool { !pending && review != nil && chosen["eligible"] as? Bool == true }
    private var drivers: [ConceptStudio.Driver] { studio?.drivers ?? [] }
    private var axes: [String]? { first.isEmpty ? nil : [first, second].filter { !$0.isEmpty } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill").font(.title).foregroundStyle(Color.accentColor.gradient)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Concept Studio").font(.title2.weight(.semibold))
                    Text("Four directions  ·  Same camera and scale").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Rank by", selection: $goal) {
                    ForEach(ConceptStudio.Goal.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
                Picker("Lighting", selection: $preset) {
                    ForEach(StudioSettings.Preset.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize().onChange(of: preset) { refresh() }
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                gallery.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.045))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let original = photos["Original"] {
                            Image(decorative: original, scale: 1).resizable().scaledToFit().clipShape(.rect(cornerRadius: 9))
                            measure("Original", goal.display(baseline))
                            Divider()
                        }
                        if !chosen.isEmpty { selectionInfo }
                        if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                        if studio != nil { controls }
                    }.padding(16)
                }.frame(width: 254)
            }
            Divider()
            HStack {
                Button("Start Over") {
                    seed = nil
                    first = ""
                    second = ""
                    spread = 15
                    palettes = true
                    refresh()
                }
                Spacer()
                Text("Preview first. Apply in one undoable step.").font(.callout).foregroundStyle(.secondary)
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
    }

    @ViewBuilder private var gallery: some View {
        if pending {
            ProgressView("Rebuilding and lighting concepts…")
        } else if rows.count == 4 {
            let leader = goal.leader(rows)
            VStack(spacing: 12) {
                ForEach(0..<2, id: \.self) { line in
                    HStack(spacing: 12) {
                        ForEach(0..<2, id: \.self) { column in
                            card(rows[2 * line + column], leader: leader)
                        }
                    }
                }
            }.padding(16)
        } else {
            ContentUnavailableView("Adjust the comparison", systemImage: "slider.horizontal.3",
                                   description: Text(issue ?? "Choose a different driving dimension."))
        }
    }

    private func card(_ row: Row, leader: String?) -> some View {
        let name = row["name"] as? String ?? ""
        let active = selected == name
        let passed = row["eligible"] as? Bool == true
        return Button { selected = name } label: {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.opacity(0.16)
                    if let photo = photos[name] {
                        Image(decorative: photo, scale: 1).resizable().scaledToFit()
                    } else {
                        Label("Couldn’t rebuild", systemImage: "exclamationmark.triangle")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(name).font(.headline).lineLimit(1)
                        Spacer()
                        if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    }
                    HStack {
                        Text(goal.display(row)).monospacedDigit()
                        Spacer()
                        if !passed { Text("Blocked").foregroundStyle(.orange) }
                        else if name == leader { Text(goal.title).foregroundStyle(Color.accentColor) }
                    }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }.padding(12).background(.background)
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
                active ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: active ? 2.5 : 1))
            .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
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
            Text(selected).font(.headline)
            if let delta = goal.delta(chosen, from: baseline) {
                measure("vs. original", delta)
            } else if goal == .mass, let metrics = chosen["metrics"] as? Row,
                      let missing = metrics["missingDensityCount"] as? Int, missing > 0 {
                Text("Assign physical density to all bodies to compare mass.").foregroundStyle(.secondary)
            }
            ForEach(drivers.filter { dims[$0.name] != nil }, id: \.name) { d in
                measure(d.name, StudySheet.number(dims[d.name] ?? d.value) + " " + d.unit)
            }
            if let count = chosen["recoloredBodies"] as? Int, count > 0 {
                measure("New finish", count == 1 ? "1 body" : "\(count) bodies")
            }
            if let error = chosen["error"] as? String { Text(error).foregroundStyle(.orange) }
            if !failed.isEmpty { Text(failed.joined(separator: " · ")).foregroundStyle(.orange) }
            if !drivers.isEmpty {
                Button("Refine Selection") {
                    guard let review else { return }
                    do {
                        seed = try ConceptStudio.seed(selected, from: review, in: document.part)
                        spread = 5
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
            if let seed { Text("Around \(seed.name)").font(.headline) }
            let sizes = seed == nil && studio?.configurations.isEmpty == false
            Picker("Vary", selection: $first) {
                Text(sizes ? "Saved sizes" : "Automatic").tag("")
                ForEach(drivers, id: \.name) { Text($0.name).tag($0.name) }
            }.onChange(of: first) {
                if first == second || first.isEmpty { second = "" }
                refresh()
            }
            if !first.isEmpty && drivers.count > 1 {
                Picker("And", selection: $second) {
                    Text("None").tag("")
                    ForEach(drivers.filter { $0.name != first }, id: \.name) { Text($0.name).tag($0.name) }
                }.onChange(of: second) { refresh() }
            }
            if !sizes || !first.isEmpty {
                Stepper("Spread   ±\(Int(spread))%", value: $spread, in: 1...50).onChange(of: spread) { refresh() }
            }
            Toggle(seed == nil ? "Vary finishes" : "Keep selected finish", isOn: $palettes)
                .onChange(of: palettes) { refresh() }
        }
    }

    private func refresh() {
        pending = true
        generation = UUID()
    }

    private func compare(_ token: UUID) async {
        guard token == generation else { return }
        review = nil
        rows = []
        photos = [:]
        issue = nil
        defer { if token == generation { pending = false } }
        do {
            let model = try ConceptStudio(document.part.package.manifest)
            studio = model
            let recipe = try model.generate(document.part, axes: axes, spread: spread, palettes: palettes, seed: seed)
            let run = try DesignOptionReview(document.part, additional: [])
            var images: [String: CGImage] = [:]
            let (result, _) = try await run.compare(recipe.options, in: document, preset: preset, image: true,
                                                    photoSink: { images[$0] = $1 })
            guard token == generation else { return }
            let options = result["alternatives"] as? [Row] ?? []
            review = run
            baseline = result["original"] as? Row ?? [:]
            rows = options
            photos = images
            selected = goal.ranking(options).first ?? options.first?["name"] as? String ?? ""
            onComparisonReady?(Array(images.keys))
        } catch {
            if token == generation && !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
