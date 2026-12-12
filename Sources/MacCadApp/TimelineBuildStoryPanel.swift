import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI

@MainActor final class TimelineBuildStoryController: ObservableObject {
    struct Request: Equatable {
        let key: TimelineBuildStory.Key
        let name: String
        let operation: String
        let pinned: Bool
    }

    enum Content {
        case loading
        case ready(TimelineBuildStory.Story)
        case issue(String)
    }

    struct Presentation {
        let request: Request
        let content: Content
    }

    @Published private(set) var presentation: Presentation?
    private var request: Request?
    private var work: Task<Void, Never>?
    private var recent: [(TimelineBuildStory.Key, TimelineBuildStory.Story)] = []

    func hover(_ feature: Feature, in document: SceneDocument, entered: Bool) {
        if entered {
            guard request?.pinned != true else { return }
            show(feature, in: document, pinned: false)
        } else if request?.pinned == false, request?.key.featureID == feature.id {
            dismiss()
        }
    }

    func pin(_ feature: Feature, in document: SceneDocument) {
        show(feature, in: document, pinned: true)
    }

    @discardableResult
    func dismiss() -> Bool {
        let wasActive = request != nil
        request = nil
        work?.cancel()
        work = nil
        if presentation != nil { presentation = nil }
        return wasActive
    }

    func reset() {
        dismiss()
        recent.removeAll()
    }

    private func show(_ feature: Feature, in document: SceneDocument, pinned: Bool) {
        guard document.canInspectTimelineChange, !feature.outputs.isEmpty else { return }
        let part = document.part
        let key = TimelineBuildStory.Key(part: part, featureID: feature.id)
        let next = Request(key: key, name: feature.name, operation: feature.parameters.title, pinned: pinned)
        if request == next { return }
        dismiss()
        request = next
        if pinned { presentation = Presentation(request: next, content: .loading) }
        work = Task { [weak self, weak document] in
            do {
                if !pinned { try await Task.sleep(for: .milliseconds(350)) }
                try Task.checkCancellation()
                guard let self, let document, self.isCurrent(next, in: document) else { return }
                if let index = self.recent.firstIndex(where: { $0.0 == key }) {
                    let hit = self.recent.remove(at: index)
                    self.recent.append(hit)
                    self.presentation = Presentation(request: next, content: .ready(hit.1))
                    return
                }
                self.presentation = Presentation(request: next, content: .loading)
                let story = try await TimelineBuildStory.build(part: part, featureID: feature.id)
                try Task.checkCancellation()
                guard self.isCurrent(next, in: document) else { return }
                self.recent.append((key, story))
                if self.recent.count > 4 { self.recent.removeFirst() }
                self.presentation = Presentation(request: next, content: .ready(story))
            } catch is CancellationError {
                return
            } catch {
                guard let self, let document, !Task.isCancelled, self.isCurrent(next, in: document) else { return }
                self.presentation = Presentation(request: next, content: .issue(error.localizedDescription))
            }
        }
    }

    private func isCurrent(_ expected: Request, in document: SceneDocument) -> Bool {
        request == expected && document.canInspectTimelineChange
            && expected.key == TimelineBuildStory.Key(part: document.part, featureID: expected.key.featureID)
    }
}

struct TimelineBuildStoryOverlay: View {
    @ObservedObject var controller: TimelineBuildStoryController
    let evaluationID: UUID
    let available: Bool
    let unit: LengthUnit
    let style: WorkspaceStyle

    var body: some View {
        Group {
            if let story = controller.presentation, available, story.request.key.evaluationID == evaluationID {
                panel(story)
                    .allowsHitTesting(story.request.pinned)
            }
        }
        .onChange(of: evaluationID) { controller.reset() }
        .onChange(of: available) { _, isAvailable in if !isAvailable { controller.dismiss() } }
        .onDisappear { controller.dismiss() }
    }

    private func panel(_ story: TimelineBuildStoryController.Presentation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(story.request.name).font(.headline).lineLimit(1)
                    Text(story.request.operation).font(.caption).foregroundStyle(style.secondary)
                }
                Spacer(minLength: 10)
                if story.request.pinned {
                    Button { controller.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close Feature Comparison")
                }
            }
            switch story.content {
            case .loading:
                ProgressView("Loading feature comparison…")
                    .controlSize(.small).frame(maxWidth: .infinity, minHeight: 156)
            case .issue(let reason):
                Label(reason, systemImage: "info.circle").font(.callout)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            case .ready(let result):
                HStack(spacing: 8) {
                    frame("Before", summary: result.before, image: result.beforeImage)
                    frame("After", summary: result.after, image: result.afterImage)
                }
                resultSummary(result)
            }
        }
        .padding(12)
        .frame(maxWidth: 356, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style.ink.opacity(0.12)))
        .foregroundStyle(style.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Feature Comparison")
    }

    private func frame(_ title: String, summary: TimelineBuildStory.Summary, image: Data?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold))
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(style.paper)
                if let image, let rendered = NSImage(data: image) {
                    Image(nsImage: rendered).resizable().scaledToFit()
                        .accessibilityHidden(true)
                } else {
                    Text("No solids").font(.caption).foregroundStyle(style.secondary)
                }
            }
            .frame(height: 135)
            Text(summary.solidCount == 1 ? "1 solid" : "\(summary.solidCount) solids")
                .font(.caption2).foregroundStyle(style.secondary)
            Text(unit.formatVolume(summary.volume)).font(.caption.monospacedDigit()).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultSummary(_ result: TimelineBuildStory.Story) -> some View {
        let delta = result.volumeChange
        let sign = delta == 0 ? "" : delta < 0 ? "−" : "+"
        let changes = [(result.addedCount, "added"), (result.changedCount, "updated"), (result.removedCount, "removed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Volume \(sign)\(unit.formatVolume(abs(delta)))").monospacedDigit()
            Spacer(minLength: 4)
            if !changes.isEmpty { Text(changes).foregroundStyle(style.secondary) }
        }
        .font(.caption.weight(.medium))
    }
}
