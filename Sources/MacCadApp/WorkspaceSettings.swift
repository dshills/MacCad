import AppKit
import SwiftUI

@MainActor
final class WorkspaceSettingsController: NSWindowController {
    let options: WorkspaceWindowOptions

    init(agentHome: URL = FileManager.default.homeDirectoryForCurrentUser, defaults: UserDefaults = .standard,
         modelWindow: @escaping () -> NSWindow?) {
        options = WorkspaceWindowOptions(modelWindow: modelWindow)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"; window.tabbingMode = .disallowed; window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = WorkspaceSettingsView(options: options, agentHome: agentHome) { [weak window] in window?.performClose(nil) }
        let content = NSHostingController(rootView: view.defaultAppStorage(defaults))
        window.contentViewController = content; window.setContentSize(content.view.fittingSize); window.center()
    }

    required init?(coder: NSCoder) { nil }
}

@MainActor
final class WorkspaceWindowOptions: ObservableObject {
    @Published var showsAgents = false
    @Published private(set) var systemPreference = NSWindow.userTabbingPreference
    @Published private(set) var canMerge = false
    private let modelWindow: () -> NSWindow?
    private let mergeItem = NSMenuItem(title: "Merge All Windows", action: #selector(NSWindow.mergeAllWindows(_:)),
                                       keyEquivalent: "")

    init(modelWindow: @escaping () -> NSWindow?) { self.modelWindow = modelWindow; refresh() }

    // Ask the model window to validate the same action used by the Window menu.
    // The key window here is usually Settings, which cannot itself become a tab.
    private var mergeTarget: NSWindow? {
        guard let window = modelWindow(), window.attachedSheet == nil, window.validateUserInterfaceItem(mergeItem) else { return nil }
        return window
    }

    func refresh() { systemPreference = NSWindow.userTabbingPreference; canMerge = mergeTarget != nil }
    func merge() { mergeTarget?.mergeAllWindows(nil); refresh() }
}

private struct WorkspaceSettingsView: View {
    @AppStorage(DocumentOpeningMode.defaultsKey) private var openingMode: DocumentOpeningMode = .system
    @AppStorage(WorkspaceTheme.defaultsKey) private var theme: WorkspaceTheme = .system
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var options: WorkspaceWindowOptions
    let agentHome: URL
    let close: () -> Void

    private static let standard: [WorkspaceTheme] = [.system, .light, .dark]
    private static let palettes = WorkspaceTheme.allCases.filter { !standard.contains($0) }
    private var style: WorkspaceStyle { WorkspaceStyle(theme: theme, light: colorScheme == .light) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Settings", selection: $options.showsAgents) {
                Label("Workspace", systemImage: "macwindow").tag(false)
                Label("Agents", systemImage: "point.3.connected.trianglepath.dotted").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 300).frame(maxWidth: .infinity)
            Group {
                if options.showsAgents {
                    AgentSettingsView(home: agentHome, style: style)
                } else {
                    workspace
                }
            }
            .frame(minHeight: 526, alignment: .top)
            Divider()
            HStack {
                if !options.showsAgents {
                    Button("Restore Defaults") { openingMode = .system; select(.system) }
                        .disabled(theme == .system && openingMode == .system)
                }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 718).padding(22).foregroundStyle(style.ink).background(style.window).tint(style.linear)
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Workspace").font(.title3.bold())
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("When creating or opening a model").font(.headline)
                        CasePicker("When creating or opening a model", selection: $openingMode) { mode in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title)
                                Text(mode.explanation(for: options.systemPreference)).font(.callout).foregroundStyle(style.secondary)
                            }.padding(.vertical, 2)
                        }.pickerStyle(.radioGroup).labelsHidden()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Current windows").font(.headline)
                        Text("Changing the default leaves open models in place. Merging them keeps your default.")
                            .font(.callout).foregroundStyle(style.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Merge Open Windows into Tabs", action: options.merge)
                            .disabled(!options.canMerge)
                        if !options.canMerge {
                            Text("Requires two or more separate model windows.")
                                .font(.caption).foregroundStyle(style.secondary)
                        }
                    }
                    .frame(width: 296, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .onAppear { options.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in options.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in options.refresh() }
            Divider()
            HStack {
                Text("Appearance").font(.title3.bold())
                Spacer()
                ForEach(Self.standard) { option in
                    Button { select(option) } label: {
                        Label(option.title, systemImage: symbol(option))
                            .fontWeight(option == theme ? .semibold : .regular)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .foregroundStyle(option == theme ? style.linear : style.ink)
                            .cardBox(radius: 7, fill: option == theme ? style.linear.opacity(0.12) : style.ledger,
                                     stroke: option == theme ? style.linear : style.secondary.opacity(0.35))
                    }.buttonStyle(.plain).accessibilityAddTraits(option == theme ? .isSelected : [])
                }
            }
            Grid(horizontalSpacing: 12, verticalSpacing: 14) {
                ForEach(Self.palettes.indices.filter { $0.isMultiple(of: 5) }, id: \.self) { start in
                    GridRow {
                        ForEach(Self.palettes[start...].prefix(5)) { option in
                            ThemeTile(option: option, selected: theme == option, style: style) { select(option) }
                        }
                    }
                }
            }
            Text("Themes update all open workspaces. Materials, Studio lighting and exported images stay the same.")
                .font(.callout).foregroundStyle(style.secondary)
        }
    }

    private func select(_ choice: WorkspaceTheme) { theme = choice; choice.applyAppearance() }
    private func symbol(_ choice: WorkspaceTheme) -> String {
        switch choice { case .light: "sun.max"; case .dark: "moon"; default: "circle.lefthalf.filled" }
    }
}

private struct ThemeTile: View {
    let option: WorkspaceTheme
    let selected: Bool
    let style: WorkspaceStyle
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let sample = WorkspaceStyle(theme: option, light: style.light)
        Button(action: action) {
            VStack(spacing: 7) {
                Canvas { context, size in
                    WorkspaceMiniature.draw(in: &context, size: size, palette: sample)
                }
                .frame(width: 134, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style.secondary.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 11)
                    .inset(by: -3)
                    .stroke(selected ? style.linear : style.secondary.opacity(hovered ? 0.7 : 0),
                            lineWidth: selected ? 2 : 1))
                HStack(spacing: 5) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(style.linear)
                    }
                    Text(option.title).fontWeight(selected ? .semibold : .medium)
                }
                .font(.callout)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// A common model and scale make the color relationships comparable across the gallery.
private enum WorkspaceMiniature {
    static func draw(in context: inout GraphicsContext, size: CGSize, palette p: WorkspaceStyle) {
        context.scaleBy(x: size.width / 134, y: size.height / 86)
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
            context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
        }
        box(0, 0, 134, 86, p.paper)
        for i in 0..<10 {
            box(26 + CGFloat(i) * 10, 12, 0.5, 74, p.secondary.opacity(0.16))
            box(24, 14 + CGFloat(i) * 10, 90, 0.5, p.secondary.opacity(0.16))
        }
        box(0, 0, 134, 12, p.window)
        box(0, 12, 24, 74, p.ledger)
        box(114, 12, 20, 74, p.ledger)
        box(0, 11, 134, 0.6, p.secondary.opacity(0.45))
        box(5, 5, 14, 2, p.ink.opacity(0.7))
        for i in 0..<6 {
            box(34 + CGFloat(i) * 12, 4, 6, 4, i == 1 ? p.linear : p.secondary.opacity(0.55))
            let y: CGFloat = 19 + CGFloat(i) * 8
            if i == 2 { box(1, y - 2, 22, 7, p.linear.opacity(0.2)) }
            box(4, y, 3, 3, i == 2 ? p.linear : p.secondary.opacity(0.75))
            box(9, y + 0.5, i == 0 ? 8 : 11, 2, i == 2 ? p.linear : p.ink.opacity(0.48))
        }
        for i in 0..<3 {
            let y: CGFloat = 19 + CGFloat(i) * 14
            box(117, y, 9, 1.5, p.secondary)
            box(117, y + 4, 14, 5, p.paper)
            box(119, y + 5.5, 8, 2, i == 1 ? p.count : p.linear)
        }
        box(117, 64, 14, 6, p.linear)
        context.translateBy(x: 69, y: 47)
        context.rotate(by: .degrees(-14))
        func ellipse(_ radius: CGFloat, _ y: CGFloat, _ x: CGFloat = 0) -> Path {
            Path(ellipseIn: CGRect(x: x - radius, y: y - radius * 0.55,
                                   width: radius * 2, height: radius * 1.1))
        }
        func cylinder(radius: CGFloat, top: CGFloat, height: CGFloat) {
            let side = CGRect(x: -radius, y: top, width: radius * 2, height: height)
            let wall = Path(side).union(ellipse(radius, top + height))
            let shading = Gradient(colors: [p.linear.opacity(0.35), p.linear.opacity(0.9), p.linear.opacity(0.26)])
            context.fill(wall, with: .color(p.paper))
            context.fill(wall, with: .linearGradient(shading, startPoint: .init(x: -radius, y: 0),
                                                    endPoint: .init(x: radius, y: 0)))
            context.stroke(wall, with: .color(p.linear), lineWidth: 0.9)
            let face = ellipse(radius, top)
            context.fill(face, with: .color(p.paper))
            context.fill(face, with: .color(p.linear.opacity(0.18)))
            context.stroke(face, with: .color(p.linear), lineWidth: 1.2)
        }
        cylinder(radius: 31, top: 3, height: 7)
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4
            let hole = ellipse(2.8, 3 + 13.2 * sin(angle), 24 * cos(angle))
            context.fill(hole, with: .color(p.paper))
            context.stroke(hole, with: .color(p.linear), lineWidth: 0.8)
        }
        cylinder(radius: 16, top: -11, height: 14)
        context.fill(ellipse(9, -11), with: .color(p.paper))
        context.stroke(ellipse(9, -11), with: .color(p.ink), lineWidth: 1)
    }
}
