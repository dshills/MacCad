import SwiftUI
import MacCadCore
import MacCadPersistence

struct LearningExample: Identifiable, Codable, Hashable, Sendable {
    let id: Int; let title, difficulty, fileName, collection: String; let tags: [String]
    let keywords: [String]?
    let projectFiles: [String]?
    let exercise: String; let bodyCount, featureCount: Int; let linkedIDs: [Int]

    var exerciseTool: String? {
        ["Script Studio", "Concept Studio", "Scan Studio"].first {
            tags.contains($0) && exercise.prefix(48).contains($0)
        }
    }
}

struct LearningGallery: Sendable {
    static let shared = LearningGallery()
    struct CollectionInfo: Identifiable, Codable, Sendable {
        let id, title, description: String
    }

    private struct Navigation: Decodable {
        let featured: [Int]
        let collections: [CollectionInfo]
    }

    let featured: [Int]
    let collections: [CollectionInfo]
    static let difficulties = ["Beginner", "Intermediate", "Advanced"]

    private let root: URL; let examples: [LearningExample]; let tags: [String]

    private let searchText: [Data]

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private init() {
        root = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("LearningGallery")
        examples = (try? JSONDecoder().decode([LearningExample].self, from: Data(contentsOf: root.appendingPathComponent("index.json")))) ?? []
        let navigation = try? JSONDecoder().decode(Navigation.self, from: Data(contentsOf: root.appendingPathComponent("collections.json")))
        featured = navigation?.featured ?? []
        collections = navigation?.collections ?? []
        tags = Set(examples.flatMap(\.tags)).sorted()
        let titles = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0.title) })
        searchText = examples.map { item in
            let words = [item.fileName, titles[item.collection] ?? ""] + item.tags + (item.keywords ?? [])
            return Data(Self.normalized(words.joined(separator: " ")).utf8)
        }
    }

    func example(_ id: Int) -> LearningExample? { examples.first { $0.id == id } }

    func search(_ query: String, difficulty: String? = nil, tag: String? = nil, collection: String? = nil) -> [LearningExample] {
        let terms = Self.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
        // Match the number printed on a card, including the website's padded form.
        let number = terms.count == 1 ? Int(terms[0].dropFirst(terms[0].hasPrefix("#") ? 1 : 0)) : nil
        if terms.isEmpty, collection == nil, difficulty == nil, tag == nil { return examples }
        let needles = terms.map { Data($0.utf8) }
        var matches: [LearningExample] = []
        for (index, item) in examples.enumerated() {
            if let number, number != item.id { continue }
            if let collection, item.collection != collection { continue }
            if let difficulty, item.difficulty.caseInsensitiveCompare(difficulty) != .orderedSame { continue }
            if let tag, !item.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { continue }
            if number != nil || needles.allSatisfy({ searchText[index].range(of: $0) != nil }) { matches.append(item) }
        }
        return matches
    }

    func thumbnailURL(_ example: LearningExample) -> URL { root.appendingPathComponent("\(example.id).jpg") }
    private func modelURL(_ example: LearningExample) -> URL { root.appendingPathComponent(String(example.id), isDirectory: true) }

    func manifestData(_ example: LearningExample) throws -> Data {
        let data = try NSData(contentsOf: modelURL(example).appendingPathComponent("manifest.deflate"), options: .mappedIfSafe)
        return try data.decompressed(using: .zlib) as Data
    }

    @concurrent func load(_ example: LearningExample) async throws -> PartPackage {
        try NativePackage.bundledExample(at: modelURL(example), manifestData: manifestData(example))
    }

    @concurrent func finishedCount(_ item: LearningExample) async throws -> Int? {
        try JSONDecoder().decode(PartManifest.self, from: manifestData(item)).plannedBodyCount
    }

    /// Each session gets its own folder, including the whole chain of upstream models.
    /// Source document IDs are preserved so a linked assembly can refresh from those copies.
    func makeCopy(_ item: LearningExample, in directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let original = example(item.id) else { throw CocoaError(.fileNoSuchFile) }
        let session = directory.appendingPathComponent("\(original.title) – \(UUID().uuidString.prefix(8))", isDirectory: true)
        try manager.createDirectory(at: session, withIntermediateDirectories: false)
        var copied = Set<Int>()
        func copy(_ id: Int) throws -> URL {
            guard let model = example(id) else { throw CocoaError(.fileNoSuchFile) }
            let target = session.appendingPathComponent(model.fileName, isDirectory: true)
            if copied.insert(id).inserted {
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
                try manifestData(model).write(to: target.appendingPathComponent("manifest.json"))
                let geometry = modelURL(model).appendingPathComponent("geometry")
                if manager.fileExists(atPath: geometry.path) {
                    try manager.copyItem(at: geometry, to: target.appendingPathComponent("geometry"))
                }
                for link in model.linkedIDs { _ = try copy(link) }
            }
            return target
        }
        do {
            let saved = try copy(item.id)
            if let files = original.projectFiles {
                let folder = modelURL(original).appendingPathComponent("Resources", isDirectory: true)
                for name in files {
                    guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { throw CocoaError(.fileReadInvalidFileName) }
                    try manager.copyItem(at: folder.appendingPathComponent(name), to: session.appendingPathComponent(name))
                }
            }
            return saved
        } catch {
            try? manager.removeItem(at: session)
            throw error
        }
    }
}

struct LearningGalleryView: View {
    @CurrentWorkspaceStyle private var style
    @State private var selection: Int?
    @State private var query = ""
    @State private var difficulty = ""
    @State private var tag = ""
    @State private var collection = ""
    @State private var visibleID: Int?
    @State private var finished: (id: Int, count: Int)?
    var startExercise: ((LearningExample, String) -> Void)?

    private let gallery = LearningGallery.shared
    private let open, teach: (LearningExample) -> Void
    private let saveProject: ((LearningExample) -> Void)?

    init(initialID: Int? = nil, open: @escaping (LearningExample) -> Void, teach: @escaping (LearningExample) -> Void,
         saveProject: ((LearningExample) -> Void)? = nil,
         startExercise: ((LearningExample, String) -> Void)? = nil) {
        self.startExercise = startExercise
        _selection = State(initialValue: initialID); self.open = open; self.teach = teach; self.saveProject = saveProject
    }

    var body: some View {
        if gallery.examples.isEmpty {
            ContentUnavailableView("Examples unavailable", systemImage: "folder.badge.questionmark",
                                   description: Text("The example catalog is missing from this copy of MacCad."))
        } else if let selection, let item = gallery.example(selection) {
            detail(item)
                .task(id: item.id) {
                    if let count = try? await gallery.finishedCount(item), !Task.isCancelled {
                        finished = (item.id, count)
                    }
                }
        } else {
            let matches = gallery.search(query, difficulty: difficulty.isEmpty ? nil : difficulty, tag: tag.isEmpty ? nil : tag,
                                         collection: collection.isEmpty ? nil : collection)
            VStack(spacing: 0) {
                filters(matches.count)
                if matches.isEmpty {
                    ContentUnavailableView {
                        Label("No matching examples", systemImage: "magnifyingglass")
                    } actions: {
                        Button("Clear Filters") { query = ""; difficulty = ""; tag = ""; collection = "" }
                    }
                } else {
                    ScrollView {
                        if matches.count == gallery.examples.count {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                                ForEach(gallery.featured.compactMap(gallery.example)) { item in
                                    Button { selection = item.id } label: {
                                        VStack(alignment: .leading, spacing: 8) {
                                            preview(item).frame(height: 135)
                                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                            Label(item.title, systemImage: "arrow.up.right.circle")
                                                .lineLimit(1).font(.headline).minimumScaleFactor(0.75)
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help("Explore \(item.title)")
                                }
                            }.padding(.horizontal, 22).padding(.bottom, 12)
                            Divider().padding(.horizontal, 22).padding(.bottom, 8)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                            ForEach(matches) { item in
                                Button { selection = item.id } label: { card(item) }
                                    .buttonStyle(.plain)
                                    .help("View \(item.title) and its practice exercise")
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 22).padding(.bottom, 20)
                    }.scrollPosition(id: $visibleID)
                }
            }
        }
    }

    private func filters(_ count: Int) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(style.secondary)
                    TextField("Search by name, number or feature", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }.padding(8).background(style.paper, in: RoundedRectangle(cornerRadius: 8))
                Text(count == 1 ? "1 model" : "\(count) models")
                    .monospacedDigit().foregroundStyle(style.secondary).frame(width: 80, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Picker("Collection", selection: $collection) {
                    Text("All collections").tag("")
                    ForEach(gallery.collections) { Text($0.title).tag($0.id) }
                }.labelsHidden().frame(width: 254)
                Picker("Difficulty", selection: $difficulty) {
                    Text("All levels").tag("")
                    ForEach(LearningGallery.difficulties, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 135)
                Picker("Feature", selection: $tag) {
                    Text("All features").tag("")
                    ForEach(gallery.tags, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 170)
                Spacer(minLength: 0)
                if !collection.isEmpty || !difficulty.isEmpty || !tag.isEmpty {
                    Button("Reset") { collection = ""; difficulty = ""; tag = "" }.buttonStyle(.link)
                }
            }
        }.padding(.horizontal, 22).padding(.vertical, 16)
    }

    // Avoid reopening and decoding the same JPEG on each filter or scroll update.
    private static let previews: NSCache<NSNumber, NSImage> = {
        let cache = NSCache<NSNumber, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    private func thumbnail(_ item: LearningExample) -> NSImage? {
        let key = NSNumber(value: item.id)
        if let image = Self.previews.object(forKey: key) { return image }
        guard let image = NSImage(contentsOf: gallery.thumbnailURL(item)) else { return nil }
        Self.previews.setObject(image, forKey: key)
        return image
    }

    private func preview(_ item: LearningExample) -> some View {
        ZStack {
            Color(red: 0.06, green: 0.08, blue: 0.10)
            if let image = thumbnail(item) {
                Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
            } else {
                Image(systemName: "cube").font(.largeTitle).foregroundStyle(.white)
            }
        }
    }

    private func card(_ item: LearningExample) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            preview(item).frame(height: 142)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                HStack {
                    Text(item.difficulty)
                    Spacer()
                    Text("#\(item.id)").monospacedDigit()
                }.font(.callout).foregroundStyle(style.secondary)
            }.padding(12)
        }.background(style.paper).clipShape(RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
    }

    private func detail(_ item: LearningExample) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { selection = nil } label: {
                Label("Back to Examples", systemImage: "chevron.left")
            }.buttonStyle(.link).keyboardShortcut("[", modifiers: .command)
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    preview(item).aspectRatio(1.6, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    Text(item.tags.joined(separator: "  ·  "))
                        .foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                    if let saveProject {
                        Button("Save Project…") { saveProject(item) }
                            .help("Save the editable model and any linked sources in a new folder.")
                    }
                    if let files = item.projectFiles, saveProject != nil {
                        Text("Save Project includes " + files.joined(separator: " and ") + ".")
                            .font(.callout).foregroundStyle(style.secondary)
                    }
                    if !item.linkedIDs.isEmpty {
                        Text("Save the project to include linked source models.")
                            .font(.callout).foregroundStyle(style.secondary)
                    }
                }.frame(minWidth: 290, maxWidth: 400)
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title).font(.title.bold())
                    HStack {
                        Text(item.difficulty)
                        if let finished, finished.id == item.id {
                            Text("·")
                            Text(finished.count == 1 ? "1 finished body" : "\(finished.count) finished bodies")
                                .help("\(item.bodyCount) body records in history, including consumed tools")
                        }
                        Text("·")
                        Text(item.featureCount == 1 ? "1 feature" : "\(item.featureCount) features")
                    }.foregroundStyle(style.secondary)
                    Divider()
                    Label("Try it yourself", systemImage: "pencil.and.ruler").font(.headline)
                    ScrollView {
                        Text(item.exercise).lineSpacing(3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let tool = item.exerciseTool, let startExercise {
                        Button("Open copy in \(tool)", systemImage: "arrow.up.right.square") {
                            startExercise(item, tool)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    HStack {
                        Button { teach(item) } label: { Label("Teach Me", systemImage: "graduationcap") }
                        Button("Open a Copy") { open(item) }
                    }.controlSize(.large)
                    Text("Each option opens an editable copy. The original stays in the gallery.")
                        .font(.callout).foregroundStyle(style.secondary)
                }.frame(minWidth: 315, maxWidth: .infinity, alignment: .leading)
            }
        }.padding(22)
    }
}
