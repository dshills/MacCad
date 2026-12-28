import AppKit
import SwiftUI

/// A single nonmodal window shared by the Help menu, inspector and MCP.
@MainActor
final class LearningCenter: NSObject, ObservableObject, NSWindowDelegate {
    enum Page: String, CaseIterable {
        case welcome = "Welcome", tours = "Guided Tours", gallery = "Example Gallery", help = "Help Center"
        var icon: String {
            switch self {
            case .welcome: "house"; case .tours: "point.topleft.down.to.point.bottomright.curvepath"
            case .gallery: "square.grid.2x2"; case .help: "book"
            }
        }
    }

    // CFFIXED_USER_HOME alone does not isolate cfprefsd on a hosted Mac.
    static let preferences: UserDefaults = {
        guard Application.backgroundTests || NSClassFromString("XCTestCase") != nil else { return .standard }
        let name = "org.maccad.learning-tests.\(ProcessInfo.processInfo.processIdentifier)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        return store
    }()

    static let launchKey = "MacCad.showWelcomeOnLaunch"
    static func shouldWelcome(_ preferences: UserDefaults = LearningCenter.preferences) -> Bool {
        preferences.object(forKey: launchKey) == nil || preferences.bool(forKey: launchKey)
    }

    weak var application: Application?
    private(set) var window: NSWindow?
    @Published var page = Page.welcome
    @Published var query = ""
    @Published var article: String?
    @Published var exampleID: Int?
    @Published var opening = false
    @Published var message: String?

    init(application: Application) { self.application = application }

    func show(_ page: Page, query: String = "", article: String? = nil, example: Int? = nil) {
        self.query = query; self.article = article; exampleID = example; self.page = page; message = nil
        if window == nil {
            let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 768)
            let size = CGSize(width: min(980, available.width - 40), height: min(664, available.height - 60))
            let panel = LearningWindow(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                       backing: .buffered, defer: false)
            panel.title = "MacCad"; panel.tabbingMode = .disallowed; panel.isReleasedWhenClosed = false
            panel.delegate = self; panel.contentView = NSHostingView(rootView: LearningCenterView(center: self))
            panel.contentMinSize = NSSize(width: 780, height: 490); panel.setContentSize(size); panel.center()
            Application.prepareBackgroundWindow(panel)
            window = panel
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) { window = nil }

    func saveProject(_ example: LearningExample) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = "Save Project"
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let folder = panel.url else { return }
            Task {
                do {
                    let saved = try await Task.detached { try LearningGallery.shared.makeCopy(example, in: folder) }.value
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                } catch { self?.message = error.localizedDescription }
            }
        }
    }

    func begin(tour: LearningTour? = nil, example: LearningExample? = nil, teach: Bool = false, resume: Bool = false,
               tool: String? = nil) {
        guard !opening, let application else { return }
        opening = true; message = nil
        Task {
            defer { opening = false }
            do {
                let owner = try await application.openLearning(tour: tour, example: example, teach: teach, resume: resume)
                close()
                if let tool, tool == example?.exerciseTool {
                    owner.window?.makeKeyAndOrderFront(nil)
                    owner.sceneDocument.requestCenterRoute(tool)
                }
            }
            catch { message = error.localizedDescription }
        }
    }
}

private final class LearningWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}",
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, attachedSheet == nil {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }
}

struct LearningCenterView: View {
    @ObservedObject var center: LearningCenter
    @CurrentWorkspaceStyle private var style
    @AppStorage(LearningCenter.launchKey, store: LearningCenter.preferences) private var showOnLaunch = false
    @ObservedObject private var tours = LearningTours.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CasePicker("Learn", selection: $center.page) { Label($0.rawValue, systemImage: $0.icon) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if center.opening { ProgressView().controlSize(.small) }
                Button("Done") { center.close() }.help("Close this window (Esc). Reopen it from Help.")
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            if let message = center.message { Label(message, systemImage: "exclamationmark.triangle").padding(8) }
            Group {
                switch center.page {
                case .welcome: welcome
                case .tours: lessons
                case .gallery:
                    LearningGalleryView(initialID: center.exampleID, open: { center.begin(example: $0) },
                                        teach: { center.begin(example: $0, teach: true) },
                                        saveProject: center.saveProject,
                                        startExercise: { center.begin(example: $0, tool: $1) }).id(center.exampleID)
                case .help:
                    LearningHelpView(query: $center.query, selection: $center.article) {
                        center.exampleID = $0; center.page = .gallery
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).disabled(center.opening)
        }.drawingWindowBackground(style)
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            HStack(spacing: 26) {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                        Text("MacCad").font(.title2.bold())
                    }
                    Text("Make Beautiful\nThings").font(.system(size: 38, weight: .bold, design: .rounded))
                        .tracking(-0.7).lineSpacing(-2)
                    VStack(alignment: .leading, spacing: 8) {
                        Button { center.page = .tours } label: {
                            Label("Take a Guided Tour", systemImage: "play.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                        Button { center.begin(tour: .firstPart, resume: true) } label: {
                            Label(tours.savedStep(for: .firstPart) == nil ? "Create Your First Part" : "Resume Your First Part",
                                  systemImage: "cube").frame(maxWidth: .infinity)
                        }
                        Button { center.page = .gallery } label: {
                            Label("Explore Example Models", systemImage: "square.grid.2x2").frame(maxWidth: .infinity)
                        }
                    }.controlSize(.large)
                    Button("Start Designing →") { center.application?.startDesigning() }.buttonStyle(.link)
                }.frame(width: 253, alignment: .leading)
                LearningShowcase { id in
                    center.exampleID = id
                    center.page = .gallery
                }
            }.frame(maxHeight: .infinity)
            HStack {
                Toggle("Show on launch", isOn: $showOnLaunch)
                Spacer()
                Text("Press Esc to close. Return anytime from Help → Welcome to MacCad.")
                    .foregroundStyle(style.secondary)
            }.font(.callout)
        }.padding(.horizontal, 30).padding(.vertical, 22)
    }

    private var lessons: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Guided Tours").font(.largeTitle.bold())
                Text("Try your own approach. Follow a suggestion or stay on your path. Esc hides the tour. Resume here anytime.")
                    .foregroundStyle(style.secondary)
                LazyVGrid(columns: [.init(.adaptive(minimum: 340), spacing: 12)], spacing: 12) {
                    ForEach(LearningTour.allCases, id: \.rawValue) { tour in
                        let saved = tours.savedStep(for: tour)
                        HStack(spacing: 14) {
                            Group {
                                if let example = LearningGallery.shared.example(tour.exampleNumber ?? 1),
                                   let image = NSImage(contentsOf: LearningGallery.shared.thumbnailURL(example)) {
                                    Image(nsImage: image).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "cube").font(.largeTitle)
                                }
                            }.frame(width: 112, height: 88).clipShape(RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 8) {
                                Text(tour.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                                Text(saved.map { "Step \($0 + 1) of \(tour.steps.count)" } ?? "\(tour.steps.count) steps  ·  \(tour.minutes) min")
                                    .font(.callout).foregroundStyle(style.secondary)
                                HStack {
                                    Button(saved == nil ? "Start" : "Resume") { center.begin(tour: tour, resume: saved != nil) }
                                        .buttonStyle(.borderedProminent)
                                    if saved != nil { Button("Start Over") { center.begin(tour: tour) } }
                                }
                            }
                            Spacer(minLength: 0)
                        }.padding(10).background(style.paper, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }.padding(22)
        }
    }
}

private struct LearningShowcase: View {
    let explore: (Int) -> Void
    static let slides = [("273-maranello.webp", "Maranello", "Formula car", 273),
                         ("maccad-imperial.gif", "Imperial", "Indexing turret", 245),
                         ("218-aurelia.gif", "Aurelia", "Chronograph", 218)]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index = 0
    @State private var paused = false

    var body: some View {
        let slide = Self.slides[index]
        ZStack(alignment: .bottom) {
            Color(red: 0.055, green: 0.071, blue: 0.093)
            LearningMedia(file: slide.0, animates: !reduceMotion && !paused)
                .id(index).transition(.opacity).padding(.bottom, 34)
            HStack {
                Button { explore(slide.3) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(slide.1).font(.title2.bold())
                        Text("Explore the \(slide.2.lowercased()) →").foregroundStyle(.white.opacity(0.85))
                    }.contentShape(Rectangle())
                }.help("See the model and its exercise in the gallery")
                Spacer()
                ForEach(Self.slides.indices, id: \.self) { i in
                    Button { index = i } label: {
                        Circle().fill(.white.opacity(index == i ? 1 : 0.38)).frame(width: 8, height: 8)
                            .padding(5).contentShape(Rectangle())
                    }.accessibilityLabel(Self.slides[i].1)
                }
                if !reduceMotion {
                    Button(paused ? "Play" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") { paused.toggle() }
                        .labelStyle(.iconOnly)
                }
            }.buttonStyle(.plain).foregroundStyle(.white).padding(20)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        }.clipShape(RoundedRectangle(cornerRadius: 18))
        .task(id: paused || reduceMotion) {
            guard !paused, !reduceMotion else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(7)) } catch { return }
                withAnimation(.easeInOut(duration: 0.55)) { index = (index + 1) % Self.slides.count }
            }
        }
    }
}

struct LearningMedia: NSViewRepresentable {
    let file: String
    let animates: Bool
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        if let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "HelpMedia") {
            view.image = NSImage(contentsOf: url)
        }
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) { view.animates = animates }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
