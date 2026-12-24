import AppKit
import SwiftUI
import MacCadCore
import simd

enum LibraryShelf: String, CaseIterable {
    case standard = "Standard Parts", saved = "My Parts", favorites = "Favorites", recent = "Recently Used"

    var symbol: String {
        switch self {
        case .standard: "square.grid.2x2"
        case .saved: "tray.full"
        case .favorites: "star"
        case .recent: "clock"
        }
    }
}

/// The application owns the library window, so the browser must not retain it.
@MainActor
struct StandardPartsHost {
    weak var application: Application?
    init(_ application: Application) { self.application = application }
    var client: MacCadMCP? { application.map { MacCadMCP(application: $0) } }

    private static let geometry = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    private static let thumbnails = NSCache<NSString, NSImage>()
    private static var buildingThumbnail = false

    func build(_ part: StandardPart, detail: StandardPart.Detail, inputs: [String:Double], finish: StandardPart.Finish = .standard) async throws -> PartEvaluation {
        guard let client else { throw CancellationError() }
        let recipe = try part.recipe(detail: detail, inputs: inputs, frame: .init(center: .zero, axis: [0,0,1]), prefix: "library", finish: finish)
        let plan = try recipe.plan(in: .init(occt: Self.geometry.version), label: part.description)
        return try await client.evaluateRecipe(plan, geometry: Self.geometry)
    }

    /// Render only visible rows. A scroll cancels pending work, and even a long
    /// list has at most one thumbnail build in flight alongside the selected part.
    func thumbnail(_ part: StandardPart) async throws -> NSImage? {
        let key = part.code as NSString
        if let cached = Self.thumbnails.object(forKey:key) { return cached }
        try await Task.sleep(for: .milliseconds(180))
        while Self.buildingThumbnail { try await Task.sleep(for:.milliseconds(65)) }
        if let cached = Self.thumbnails.object(forKey:key) { return cached }
        Self.buildingThumbnail = true
        defer { Self.buildingThumbnail = false }
        let evaluated = try await build(part, detail: .detailed, inputs: [:])
        let presets = Dictionary(uniqueKeysWithValues: evaluated.package.manifest.bodies.map { ($0.id, $0.appearance) })
        guard let png = try await PartLibraryThumbnail.render(evaluated.visibleAssembledBodies, presets: presets),
              let image = NSImage(data: png) else { return nil }
        Self.thumbnails.countLimit = 96
        Self.thumbnails.setObject(image, forKey: key)
        return image
    }
}

@MainActor
struct StandardPartsBrowser: View {
    let shelf: LibraryShelf
    let host: StandardPartsHost
    let document: SceneDocument?
    let destination: String?
    let enabled: Bool

    @ObservedObject private var store = StandardPartsShelf.shared
    @CurrentWorkspaceStyle private var style
    @State private var selection: String? = "SHCS-M6"
    @State private var query = ""
    @State private var category: StandardPart.Category?
    private static let featuredFirst: [StandardPart] = {
        let codes = ["SHCS-M6", "6205", "CAST100", "T40", "PULL128", "FP8", "NUT-M6", "LR15", "FAN40"]
        let featured = Set(codes)
        return codes.compactMap { StandardPart.byCode[$0] } + StandardPart.all.filter { !featured.contains($0.code) }
    }()

    private var matches: [StandardPart] {
        if shelf == .standard && category == nil && query.isEmpty { return Self.featuredFirst }
        let all = switch shelf {
        case .favorites: store.items("favorites")
        case .recent: store.items("recent")
        default: StandardPart.all
        }
        return StandardPart.matching(all, category: category, query: query)
    }

    var body: some View {
        let rows = matches
        let selected = rows.first { $0.code == selection } ?? rows.first
        HStack(spacing:0) {
            VStack(alignment:.leading, spacing:0) {
                VStack(spacing:9) {
                    TextField("Find a part, size or code", text:$query)
                        .textFieldStyle(.roundedBorder).accessibilityIdentifier("standard-search")
                        .onKeyPress(.upArrow) { move(-1, in:rows); return .handled }
                        .onKeyPress(.downArrow) { move(1, in:rows); return .handled }
                    HStack {
                        Picker("Category", selection:$category) {
                            Text("All categories").tag(StandardPart.Category?.none)
                            ForEach(StandardPart.Category.allCases,id:\.self) { key in
                                Text(key.rawValue).tag(Optional(key))
                            }
                        }.labelsHidden()
                        Text("\(rows.count)").monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        if shelf == .recent {
                            Button("Clear", action: { store.remember(nil) }).disabled(store.recent.isEmpty)
                        }
                    }.controlSize(.small)
                }.padding(12)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(rows) { item in
                                result(item, selected: item.code == selected?.code).id(item.code)
                            }
                        }.padding(6)
                    }
                    .focusable()
                    .onKeyPress(.upArrow) { move(-1, in:rows); return .handled }
                    .onKeyPress(.downArrow) { move(1, in:rows); return .handled }
                    .onChange(of:selection) { _, value in
                        if let value { proxy.scrollTo(value) }
                    }
                }
            }.frame(minWidth:248, idealWidth:288, maxWidth:318).background(style.ledger)
            Divider()
            if let selected {
                StandardPartEditor(item:selected, host:host, document:document, destination:destination, enabled:enabled)
                    .id(selected.code)
            } else {
                VStack(spacing:10) {
                    Image(systemName:shelf.symbol).font(.largeTitle).foregroundStyle(style.secondary)
                    Text(emptyTitle).font(.headline)
                    if category != nil || !query.isEmpty {
                        Button("Clear Filters") { query = ""; category = nil }
                    } else {
                        Text(shelf == .favorites ? "Star a standard part to keep it here." : "Parts you preview in a model will appear here.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth:.infinity, maxHeight:.infinity)
            }
        }
        .onChange(of: shelf) { _, _ in query = ""; category = nil }
        .onChange(of: rows.map(\.code), initial:true) { _, _ in
            if selection != selected?.code { selection = selected?.code }
        }
    }

    private func move(_ delta: Int, in rows: [StandardPart]) {
        guard let index = rows.firstIndex(where: { $0.code == selection }),
              rows.indices.contains(index + delta) else { return }
        selection = rows[index + delta].code
    }

    private func result(_ item: StandardPart, selected: Bool) -> some View {
        let favorite = store.favorites.contains(item.code)
        return Button { selection = item.code } label: {
            StandardPartRow(item:item, host:host, favorite:favorite)
                .padding(.horizontal,7).padding(.vertical,2)
                .background(style.linear.opacity(selected ? 0.14 : 0), in: .rect(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(style.linear.opacity(selected ? 0.42 : 0)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(favorite ? "Remove from Favorites" : "Add to Favorites") {
                store.favorite(item, value: !favorite)
            }
        }
    }

    private var emptyTitle: String {
        if category != nil || !query.isEmpty { return "No matching parts" }
        return shelf == .favorites ? "No favorites yet" : "No recent parts"
    }
}

private struct StandardPartRow: View {
    let item: StandardPart
    let host: StandardPartsHost
    let favorite: Bool
    @State private var preview: NSImage?
    @CurrentWorkspaceStyle private var style

    var body: some View {
        HStack(spacing:10) {
            ZStack {
                RoundedRectangle(cornerRadius:8).fill(LinearGradient(colors:[Color.gray.opacity(0.45),style.paper], startPoint:.topLeading,endPoint:.bottomTrailing))
                if let preview { Image(nsImage: preview).resizable().scaledToFit() }
                else { Image(systemName:"cube").imageScale(.large).foregroundStyle(style.secondary) }
            }
            .frame(width:54, height:49)
            .accessibilityHidden(true)
            .task(id:item.code) { preview = try? await host.thumbnail(item) }
            VStack(alignment:.leading,spacing:4) {
                Text(item.name).font(.callout.weight(.medium)).lineLimit(2)
                Text(item.code).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            if favorite { Image(systemName:"star.fill").foregroundStyle(.orange).accessibilityLabel("Favorite") }
        }.padding(.vertical,3)
    }
}

@MainActor
private struct StandardPartEditor: View {
    let item: StandardPart
    let host: StandardPartsHost
    let document: SceneDocument?
    let destination: String?
    let enabled: Bool

    @ObservedObject private var store = StandardPartsShelf.shared
    @CurrentWorkspaceStyle private var style
    @State private var detail = StandardPart.Detail.detailed
    @State private var finish = StandardPart.Finish.standard
    @State private var axis = "z"
    @State private var center = ["0","0","0"]
    @State private var text = [String:String]()
    @State private var failure: String?
    @State private var previewFailure: String?
    @State private var model: PartEvaluation?

    private struct DesignKey: Equatable {
        let detail: StandardPart.Detail
        let finish: StandardPart.Finish
        let text: [String:String]
    }
    private var key: DesignKey { .init(detail:detail, finish:finish, text:text) }
    private var favorite: Bool { store.favorites.contains(item.code) }
    private var canPreview: Bool { enabled && document?.canStartFeature == true && model != nil }

    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:13) {
                    HStack(spacing:12) {
                        VStack(alignment:.leading,spacing:4) {
                            Text(item.category.rawValue.uppercased() + "  /  " + item.code).font(.caption.weight(.semibold)).foregroundStyle(style.linear)
                            Text(item.name).font(.title2.weight(.semibold)).lineLimit(2)
                        }
                        Spacer()
                        Button { store.favorite(item, value: !favorite) } label: {
                            Image(systemName: favorite ? "star.fill" : "star").font(.title3)
                                .foregroundStyle(favorite ? Color.orange : style.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(favorite ? "Remove from Favorites" : "Add to Favorites")
                        .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
                    }
                    preview
                    Text(item.mounting).font(.callout).foregroundStyle(.secondary)
                    if item.levels.count > 1 {
                        Picker("Detail", selection:$detail) {
                            ForEach(item.levels,id:\.self) { level in Text(level.rawValue.capitalized).tag(level) }
                        }.pickerStyle(.segmented)
                    }
                    if item.finishes.count > 1 {
                        Picker("Finish", selection:$finish) {
                            ForEach(item.finishes, id:\.self) { value in Text(value.title).tag(value) }
                        }
                    }
                    if detail == .manufacturing {
                        Text("Modeled thread with runout, up to 12 pitches. Verify fit and tolerances separately.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !item.fields.isEmpty {
                        Grid(alignment:.leading, verticalSpacing:7) {
                            ForEach(item.fields,id:\.key) { field in
                                GridRow {
                                    Text(field.label).font(.callout)
                                    TextField(field.label, text: Binding(get: {
                                        text[field.key] ?? field.sample.formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
                                    }, set: { text[field.key] = $0 })).labelsHidden().textFieldStyle(.roundedBorder)
                                }
                            }
                        }
                    }
                    Divider()
                    placement
                    Text(item.source + " · Verify supplier dimensions before ordering.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }.padding(18)
            }
            Divider()
            VStack(alignment:.leading, spacing:6) {
                if let failure { ErrorBanner(message:failure) }
                HStack {
                    Text(destination ?? "Open a model to place this part.").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Preview in Model", action:insert)
                        .buttonStyle(.borderedProminent).disabled(!canPreview)
                        .keyboardShortcut(.defaultAction).accessibilityIdentifier("standard-preview")
                }
            }.padding(14)
        }
        .task(id:key) {
            model = nil; previewFailure = nil; failure = nil
            do {
                try await Task.sleep(for:.milliseconds(160))
                let built = try await host.build(item,detail:detail,inputs:text.mapValues(parse),finish:finish)
                try Task.checkCancellation()
                model = built
            } catch {
                if !Task.isCancelled { previewFailure = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius:12).fill(style.ledger)
            if let model {
                StockTurntable(part:model).id(model.evaluationID)
            } else if let previewFailure {
                ErrorBanner(message:previewFailure).padding(16)
            } else { ProgressView("Building preview…").controlSize(.small) }
        }.frame(maxWidth:.infinity).frame(height:236).clipShape(.rect(cornerRadius:12))
    }

    private var placement: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("Placement · mm").font(.headline)
                Spacer()
                Picker("Axis",selection:$axis) {
                    ForEach(["x","y","z"],id:\.self) { value in Text(value.uppercased()).tag(value) }
                }.pickerStyle(.segmented).frame(width:164)
            }
            HStack {
                ForEach(0..<3,id:\.self) { index in
                    let label = ["X","Y","Z"][index]
                    Text(label).font(.callout)
                    TextField(label,text:$center[index]).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func parse(_ string: String) throws -> Double {
        let s = string.trimmingCharacters(in:.whitespacesAndNewlines)
        let normalized = Locale.current.decimalSeparator == "," ? s.replacingOccurrences(of:",",with:".") : s
        guard let number = Double(normalized), number.isFinite else { throw MCPFailure("Enter a finite number.") }
        return number
    }

    private func insert() {
        guard let document, let client = host.client else { return }
        do {
            let args: MacCadMCP.Object = ["code":item.code,"revision":document.part.package.manifest.revision,
                "detail":detail.rawValue,"finish":finish.rawValue,"axis":axis,"centerMM":try center.map(parse),
                "dimensions":try text.mapValues(parse),"preview":true]
            _ = try client.insertStandardPart(.init(values:args),in:document)
            host.application?.mcpWindows.first { $0.sceneDocument === document }?.focusDocument()
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

/// Reuse the native studio renderer and retain the evaluated solid while orbiting.
/// The live document and its camera are never touched by a library preview.
@MainActor
struct StockTurntable: View {
    let part: PartEvaluation
    var productView = false
    @State private var offset = SIMD2<Float>.zero
    @GestureState private var drag = SIMD2<Float>.zero
    @State private var image: CGImage?
    @State private var error: String?
    @State private var renderer: ViewportRenderer?

    var body: some View {
        let angle = offset + drag
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(decorative:image,scale:2).resizable().scaledToFill()
                } else if let error { Text(error).font(.caption).padding() }
                else { ProgressView().controlSize(.small) }
            }
            .frame(width:proxy.size.width,height:proxy.size.height)
            .clipped().contentShape(.rect)
            .gesture(DragGesture().updating($drag) { value, state, _ in
                state = movement(value)
            }.onEnded { value in offset += movement(value) })
            .overlay(alignment:.bottomTrailing) {
                HStack(spacing:8) {
                    Text("Drag to rotate").font(.caption)
                    Button("Reset view", systemImage:"arrow.counterclockwise") { offset = .zero }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }.foregroundStyle(.white).padding(.horizontal,10).padding(.vertical,6)
                    .background(.black.opacity(0.42),in:Capsule()).padding(10)
            }
            .accessibilityLabel("Part preview")
            .accessibilityAdjustableAction { direction in offset.x += direction == .increment ? 0.3 : -0.3 }
            .task(id:FrameKey(angle:angle,size:proxy.size, evaluation:part.evaluationID)) {
                do {
                    let size = CGSize(width:max(32,min(2048,proxy.size.width * 2)),height:max(32,min(2048,proxy.size.height * 2)))
                    if renderer == nil { renderer = try ViewportRenderer() }
                    let result = try await capture(size,angle:angle)
                    try Task.checkCancellation()
                    image = result
                    error = nil
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }

    private struct FrameKey: Equatable { let angle: SIMD2<Float>; let size: CGSize; let evaluation: UUID }

    private func movement(_ value: DragGesture.Value) -> SIMD2<Float> {
        SIMD2(Float(value.translation.width),Float(value.translation.height)) * 0.012
    }

    private func capture(_ size: CGSize, angle: SIMD2<Float>) async throws -> CGImage {
        let bodies = part.visibleAssembledBodies
        guard let bounds = bodies.first?.scene.properties else { throw ViewportPNG.Failure.invalidScene }
        var minimum = bounds.minimum, maximum = bounds.maximum
        let presets = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.appearance) })
        let inputs = bodies.map { body -> ViewportPNG.Body in
            minimum = simd_min(minimum,body.scene.properties.minimum)
            maximum = simd_max(maximum,body.scene.properties.maximum)
            return .init(mesh:body.scene.mesh,preset:presets[body.id] ?? .default,id:body.id)
        }
        var camera = Camera()
        camera.fit(minimum:minimum,maximum:maximum)
        if productView {
            camera.angles = SIMD2(-2.15, 0.32)
            camera.zoom(0.16, anchoredAt:CGPoint(x:size.width / 2, y:size.height / 2), in:size)
        }
        // Drag and accessibility offsets are radians, whereas Camera.orbit takes pixels.
        camera.angles.x -= angle.x
        camera.angles.y = min(.pi / 2, max(-.pi / 2, camera.angles.y + angle.y))
        let snapshot = ViewportPNG.Snapshot(bodies:inputs, camera:camera, viewportSize:size, studio:StudioSettings.Preset.gallery.settings)
        return try await ViewportPNG.image(snapshot,resolution:.viewport,renderer:renderer)
    }
}
