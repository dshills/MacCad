import MacCadCore
import MacCadSketch
import SwiftUI

/// A repair changes saved formulas. The active viewport intentionally stays
/// put, so show the exact saved size and the two rebuilt shapes separately.
struct ConfigurationRepairSummary: View {
    @ObservedObject var document: SceneDocument
    let plan: SceneDocument.ModelingPlanStatus
    @State private var comparing = false

    var body: some View {
        if let size = ConfigurationRepairReview.size(plan, in: document) {
            VStack(alignment: .leading, spacing: 8) {
                Label(size.name, systemImage: "square.stack.3d.up").font(.headline).lineLimit(2)
                Text("Only this saved configuration will change.").font(.callout).foregroundStyle(.secondary)
                RepairDimensions(plan: plan, manifest: document.part.package.manifest)
                Button("Compare Size…", systemImage: "rectangle.split.2x1") { comparing = true }
                    .sheet(isPresented: $comparing) {
                        ConfigurationRepairReview(document: document, plan: plan, size: size)
                    }
            }
        }
    }
}

private struct RepairDimensions: View {
    let plan: SceneDocument.ModelingPlanStatus
    let manifest: PartManifest

    private func value(_ value: Double, name: String) -> String {
        let kind = manifest.parameters?.first(where: { $0.name == name })?.kind
        let suffix = kind == .length ? " mm" : kind == .angle ? "°" : ""
        return value.formatted(.number.precision(.fractionLength(0...9))) + suffix
    }

    var body: some View {
        let edits = plan.results.first?["edits"] as? [MacCadMCP.Object] ?? []
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(edits.indices, id: \.self) { index in
                if let name = edits[index]["name"] as? String, let from = edits[index]["from"] as? Double,
                   let to = edits[index]["to"] as? Double {
                    GridRow {
                        Text(name).fontDesign(.monospaced).lineLimit(1).truncationMode(.middle).help(name)
                        Text(value(from, name: name)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(value(to, name: name)).fontWeight(.semibold)
                    }
                }
            }
        }.font(.callout).monospacedDigit().textSelection(.enabled)
    }
}

struct ConfigurationRepairReview: View {
    @ObservedObject var document: SceneDocument
    let plan: SceneDocument.ModelingPlanStatus
    let size: ModelConfiguration
    @Environment(\.dismiss) private var dismiss
    @State private var images = [CGImage]()
    @State private var wipe = true
    @State private var split = 0.64
    @State private var error: String?
    @State private var delta: Double?

    static func size(_ plan: SceneDocument.ModelingPlanStatus, in document: SceneDocument) -> ModelConfiguration? {
        guard let id = plan.repairConfigurationID, plan.phase == .ready else { return nil }
        return document.part.package.manifest.configurations.first { $0.id == id }
    }

    private var current: Bool {
        document.modelingPlan?.id == plan.id && document.modelingPlan?.phase == .ready && document.confirmation != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.split.2x1").font(.title).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(size.name).font(.title2.weight(.semibold)).lineLimit(1)
                    Text("Saved configuration  ·  Current model stays unchanged").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Comparison", selection: $wipe) {
                    Text("Side by Side").tag(false)
                    Text("Split").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 166)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if !current {
                ContentUnavailableView("Review ended", systemImage: "checkmark.circle",
                                       description: Text("The plan was applied, canceled or replaced."))
            } else if let error {
                ContentUnavailableView("Comparison unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if images.count == 2 {
                HStack {
                    Label("Saved", systemImage: "square.stack.3d.up")
                    Spacer()
                    Label("Proposed", systemImage: "pencil")
                }.font(.headline)
                MatchedImages(images: images, wipe: wipe, split: $split,
                              sliderLabel: "Saved configuration on the left, proposal on the right")
                HStack(alignment: .center) {
                    RepairDimensions(plan: plan, manifest: document.part.package.manifest)
                    Spacer()
                    if let delta {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("Volume change").font(.caption).foregroundStyle(.secondary)
                            Text((delta > 0 ? "+" : "") + delta.formatted(.number.precision(.fractionLength(3))) + " mm³")
                                .font(.title3.weight(.medium)).monospacedDigit()
                        }.help("Change in total solid volume including hidden bodies")
                    }
                }
            } else {
                ProgressView("Rebuilding saved and proposed sizes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(minWidth: 680, idealWidth: 850, minHeight: 500, idealHeight: 690)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: current) { if current { await compare() } }
    }

    private func compare() async {
        guard let candidate = document.confirmation?.result else { return }
        do {
            let before = try await PartHistory.evaluateConfiguration(size.id, from: document.part, geometry: document.geometry)
            let after = try await PartHistory.evaluateConfiguration(size.id, from: candidate, geometry: document.geometry)
            let comparison = try await DesignComparison.build(before, after, true)
            let frames = try await comparison.images()
            try Task.checkCancellation()
            guard current else { return }
            guard frames.count == 2 else { throw MCPFailure("Both versions need visible solids for comparison.") }
            let difference = comparison.report.current.volumeMM3 - comparison.report.snapshot.volumeMM3
            delta = abs(difference) < 0.0005 ? 0 : difference
            images = frames
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
