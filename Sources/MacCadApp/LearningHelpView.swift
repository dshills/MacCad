import SwiftUI

struct LearningHelpView: View {
    @Binding var query: String
    @Binding var selection: String?
    let openExample: (Int) -> Void
    @FocusState private var searching: Bool

    /// Menu lookup works even when the Help window is frontmost and there is no
    /// active document. Never dispatch an edit to a window behind Help.
    private var route: String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let app = NSApp.delegate as? Application else { return nil }
        let matches = app.centerTitles.filter { name in
            name.localizedCaseInsensitiveContains(text) ||
                CommandSearch.Command.aliases[name]?.localizedCaseInsensitiveContains(text) == true
        }
        guard let title = matches.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame })
                ?? (matches.count == 1 ? matches.first : nil),
              let path = app.centerPath(title) else { return nil }
        return path + " → " + title
    }

    var body: some View {
        let results = LearningHelp.search(query)
        let current = results.first { $0.id == selection } ?? results.first
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Try “hollow a solid”", text: $query)
                        .textFieldStyle(.plain).focused($searching).accessibilityLabel("Search Help")
                    if !query.isEmpty {
                        Button { query = ""; searching = true } label: {
                            Image(systemName: "xmark.circle.fill")
                        }.buttonStyle(.plain).accessibilityLabel("Clear help search")
                    }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8)).padding(12)
                ScrollViewReader { reader in
                    List(results, selection: Binding(get: { current?.id }, set: { selection = $0 })) { article in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(article.title).fontWeight(.medium)
                            Text(article.category).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).tag(article.id).id(article.id)
                    }
                    .listStyle(.sidebar)
                    .onChange(of: current?.id, initial: true) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }.frame(width: 263)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if let route {
                    Label(route, systemImage: "menubar.rectangle").font(.headline)
                        .textSelection(.enabled).padding(14)
                    Divider()
                }
                if let current {
                    LearningArticleView(article: current, openExample: openExample).id(current.id)
                } else if route != nil {
                    ContentUnavailableView("Open from the menu", systemImage: "command",
                        description: Text("Use the menu path above or press ⌘K in a design to check what this command needs."))
                } else {
                    ContentUnavailableView {
                        Label("No topics found", systemImage: "magnifyingglass")
                    } description: {
                        Text("Try a shorter phrase like “gear”, “bolt circle” or “play a drive”.")
                    } actions: {
                        Button("Show All Topics") { query = "" }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onChange(of: query) { _, _ in
            if !query.isEmpty { selection = results.first?.id }
        }
    }
}

private struct LearningArticleView: View {
    let article: LearningHelpArticle
    let openExample: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var paused: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(article.category.uppercased()).font(.caption.bold()).tracking(1).foregroundStyle(.tint)
                Text(article.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(article.summary).font(.title3).foregroundStyle(.secondary)
                let animate = !(paused ?? reduceMotion)
                LearningMedia(file: article.illustration, animates: animate)
                    .frame(maxWidth: .infinity).frame(height: 215)
                    .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(article.title)
                    .overlay(alignment: .bottomTrailing) {
                        if article.illustration.hasSuffix(".gif") {
                            Button { paused = animate } label: {
                                Image(systemName: animate ? "pause.fill" : "play.fill")
                                    .frame(width: 28, height: 28).background(.regularMaterial, in: Circle())
                            }.buttonStyle(.plain).padding(8)
                                .accessibilityLabel(animate ? "Pause animation" : "Play animation")
                        }
                    }
                if let number = article.example, let example = LearningGallery.shared.example(number) {
                    Button { openExample(number) } label: {
                        Label("Find \(example.title) in the gallery", systemImage: "square.grid.2x2")
                    }.buttonStyle(.link)
                }
                ForEach(Array(article.steps.enumerated()), id: \.offset) { offset, instruction in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(offset + 1)").font(.callout.bold()).foregroundStyle(.tint)
                            .frame(width: 23, height: 23).background(.tint.opacity(0.12), in: Circle())
                        Text(instruction).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !article.shortcuts.isEmpty {
                    Divider()
                    Label("Shortcuts", systemImage: "keyboard").font(.headline)
                    ForEach(article.shortcuts, id: \.self) { Text($0) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("If you get stuck", systemImage: "lightbulb").font(.headline)
                    ForEach(article.recovery, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
            .textSelection(.enabled)
            .frame(maxWidth: 690, alignment: .leading).padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Hover previews never take keyboard focus from an active dimension or swallow the click.
struct LearningHelpButton: View {
    let topic: String
    init(_ topic: String) { self.topic = topic }

    var body: some View {
        if let article = LearningHelp.article(topic) {
            Button {
                NotificationCenter.default.post(name: .learningHelpRequested, object: topic)
            } label: {
                Image(systemName: "questionmark.circle").font(.system(size: 15, weight: .medium))
                    .frame(width: 21, height: 21).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .background(HelpHoverAnchor(article: article))
            .accessibilityLabel("Help with \(article.title)")
            .accessibilityHint(article.summary)
        }
    }
}

private struct HelpHoverAnchor: NSViewRepresentable {
    let article: LearningHelpArticle

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        if view.article?.id != article.id { view.hide(); view.article = article }
    }

    final class Anchor: NSView {
        var article: LearningHelpArticle?
        private var panel: NSPanel?
        private var timer: Task<Void, Never>?
        private var area: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let next = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(next)
            area = next
        }

        override func mouseEntered(with event: NSEvent) {
            hide()
            timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                self?.show()
            }
        }

        override func mouseExited(with event: NSEvent) { hide() }
        override func viewWillMove(toWindow newWindow: NSWindow?) { hide(); super.viewWillMove(toWindow: newWindow) }

        func hide() {
            timer?.cancel()
            if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil); self.panel = nil }
        }

        private func show() {
            guard let article, let window, window.isKeyWindow, let frame = window.screen?.visibleFrame,
                  visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
            let tip = NSHostingView(rootView: VStack(alignment: .leading, spacing: 7) {
                LearningMedia(file: article.illustration, animates: false).frame(width: 228, height: 112)
                Text(article.title).font(.headline)
                Text(article.summary).fixedSize(horizontal: false, vertical: true)
                Text("Click ? for the steps").font(.caption).foregroundStyle(.secondary)
            }.frame(width: 228, alignment: .leading).padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)))
            let size = tip.fittingSize, anchor = window.convertToScreen(convert(bounds, to: nil))
            let x = anchor.maxX + 8 + size.width < frame.maxX ? anchor.maxX + 8 : anchor.minX - 8 - size.width
            let y = max(frame.minY, min(anchor.maxY - size.height, frame.maxY - size.height))
            let preview = NSPanel(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            preview.ignoresMouseEvents = true; preview.isOpaque = false; preview.backgroundColor = .clear
            preview.hasShadow = true; preview.contentView = tip
            window.addChildWindow(preview, ordered: .above); panel = preview
        }
    }
}
