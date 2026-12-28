import SwiftUI
import UniformTypeIdentifiers

/// SCR-02. The editor works in UTF-16 offsets to agree with AppKit. Only the
/// text crosses into the compiler. Styling and breakpoints never enter Python.
enum ScriptVocabulary {
    static let signatures: [String: String] = [
        "Box": "Box(width, depth, height, radius=0, center=(0, 0, 0))",
        "Cylinder": "Cylinder(diameter, height, bore=0, axis=Z)",
        "Gear": "Gear(teeth, module, width, bore=0)",
        "LeadScrew": "LeadScrew(diameter, pitch, length, starts=1)",
        "BoltCircle": "BoltCircle(count=8, diameter=72)",
        "Grid": "Grid(columns, rows, dx, dy)",
        "hole": "part.hole(diameter, at=(0, 0))",
        "holes": "part.holes(pattern=BoltCircle(…), diameter=6.5)",
        "cut": "part.cut(*tools)",
        "join": "part.join(*tools)",
        "intersect": "part.intersect(tool)",
        "move": "part.move((dx, dy, dz))",
        "feature": "@feature('Tool name') above a function with numeric defaults",
        "parameter": "parameter(name, default, minimum, maximum, step, label=…)",
        "choice": "choice(name, options, selectedIndex)",
        "show": "show(part)",
        "title": "title('Model name')",
        "color": "color('#1677BC', metallic=0.6, roughness=0.2)",
        "view": "view('Hero', center, halfSize, yaw, pitch)",
        "group": "group('Component name')",
        "joint": "joint(name, axis=X, pivot=(0, 0, 0), ratios=(1, 0, 0))",
        "fixed": "fixed()",
        "command": "command(name, arguments, alias=None)",
        "finish_body": "finish_body('Body name', 'turnedSteel')",
        "model_edit": "model_edit('parameter_name', value)",
        "print": "print(value) writes to the Studio log",
        "range": "range(start, stop, step) excludes the final value",
        "radians": "radians(degrees)",
        "sin": "sin(radians)",
        "cos": "cos(radians)"
    ]
    static let keywords = ["from", "import", "for", "in", "def", "return", "if", "elif", "else", "and", "or", "not"]
    static let words = Array(signatures.keys) + keywords + [
        "X", "Y", "Z", "pi", "tau", "maccad", "material", "center", "diameter", "counterbore",
        "tan", "atan2", "degrees", "abs", "floor", "ceil", "sqrt", "int", "float", "enumerate",
        "len", "min", "max", "sum", "str", "round", "Aluminum", "Steel"
    ]
    static let tokens = try! NSRegularExpression(pattern:
        #"#.*|"(?:[^"\\\n]|\\.)*"?|'(?:[^'\\\n]|\\.)*'?|[A-Za-z_]\w*|\d+(?:\.\d+)?"#,
        options: [.anchorsMatchLines])
    static func suggestions(_ prefix: String) -> [String] {
        words.filter { $0.lowercased().hasPrefix(prefix.lowercased()) }.sorted()
    }

    static let gear = """
    from maccad import *

    @feature("Drive gear")
    def wheel(teeth=32, bore=12):
        return Gear(teeth, 2, 10,
                    bore=bore,
                    material="turnedBrass")

    show(wheel())
    """
    static let spacer = """
    from maccad import *

    title("Spacer")
    diameter = parameter("diameter", 42, 32, 60, 1)
    height = parameter("height", 15, 6, 40, 1)
    metal = choice("metal", ["turnedSteel", "turnedBrass"], 0)

    show(Cylinder(diameter, height,
                  bore=18, material=metal))
    """
}

private final class PythonText: NSTextView {
    var selectedLine = 1
    var marker: Int?
    var stop: Int?
    var fault: Int?
    var toggle: ((Int) -> Void)?
    var style = WorkspaceStyle(light: false)
    private var starts = [0]

    func highlight() {
        let content = string as NSString
        starts = [0]
        var pos = 0
        while pos < content.length {
            let range = content.lineRange(for: NSRange(location: pos, length: 0))
            pos = NSMaxRange(range)
            if pos < content.length || [10, 13].contains(content.character(at: pos - 1)) { starts.append(pos) }
        }
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        guard let manager = layoutManager else { return }
        let range = NSRange(location: 0, length: content.length)
        manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        let keywords = NSColor(style.light ? .purple : .init(red: 0.80, green: 0.66, blue: 1.0))
        let numbers = NSColor(style.count), calls = NSColor(style.linear)
        let literals = NSColor(style.valid), comments = NSColor(style.secondary)
        ScriptVocabulary.tokens.enumerateMatches(in: string, range: range) { match, _, _ in
            guard let match else { return }
            let token = content.substring(with: match.range)
            let color: NSColor
            switch token.first {
            case "#": color = comments
            case "'", "\"": color = literals
            case let first? where first.isNumber: color = numbers
            case _ where ScriptVocabulary.keywords.contains(token): color = keywords
            case _ where ScriptVocabulary.signatures[token] != nil: color = calls
            default: return
            }
            manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range)
        }
        if let line = fault ?? stop, let target = lineRange(line) {
            let color = NSColor(fault == nil ? style.count : style.invalid).withAlphaComponent(0.18)
            manager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: target)
        }
    }

    func line(at location: Int) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= location { low = middle + 1 }
            else { high = middle }
        }
        return max(low, 1)
    }

    func lineRange(_ number: Int) -> NSRange? {
        let length = (string as NSString).length
        guard starts.indices.contains(number - 1), starts[number - 1] <= length else { return nil }
        return (string as NSString).lineRange(for: NSRange(location: starts[number - 1], length: 0))
    }

    func number(at point: NSPoint) -> Int {
        guard let manager = layoutManager, let container = textContainer else { return 1 }
        let local = NSPoint(x: 1, y: point.y - textContainerOrigin.y)
        return line(at: manager.characterIndex(for: local, in: container, fractionOfDistanceBetweenInsertionPoints: nil))
    }

    func drawNumbers(in ruler: NSRulerView) {
        guard let manager = layoutManager else { return }
        let first = number(at: visibleRect.origin)
        let last = max(first, number(at: NSPoint(x: 0, y: visibleRect.maxY)))
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)]
        for number in first...last {
            guard let r = lineRange(number) else { continue }
            let fragment: CGRect
            if r.length == 0 { fragment = manager.extraLineFragmentRect }
            else { fragment = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: r.location), effectiveRange: nil) }
            let y = ruler.convert(NSPoint(x: 0, y: fragment.midY + textContainerOrigin.y), from: self).y
            let text = String(number) as NSString
            let size = text.size(withAttributes: attributes)
            let point = NSPoint(x: 39 - size.width, y: round(y - size.height / 2))
            var attrs = attributes
            attrs[.foregroundColor] = NSColor(number == selectedLine ? style.linear : style.secondary)
            text.draw(at: point, withAttributes: attrs)
            if number == marker || number == stop || number == fault {
                NSColor(number == stop ? style.count : style.invalid).setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: y - 4, width: 8, height: 8)).fill()
            }
        }
    }

    override func completions(forPartialWordRange range: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String]? {
        index?.pointee = 0
        return ScriptVocabulary.suggestions((string as NSString).substring(with: range))
    }

    override func insertTab(_ sender: Any?) { insertText("    ", replacementRange: selectedRange()) }

    override func insertNewline(_ sender: Any?) {
        let selection = selectedRange()
        guard let r = lineRange(line(at: selection.location)) else { return super.insertNewline(sender) }
        let before = (string as NSString).substring(with: NSRange(location: r.location, length: selection.location - r.location))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        let extra = before.trimmingCharacters(in: .whitespaces).hasSuffix(":") ? "    " : ""
        insertText("\n" + indent + extra, replacementRange: selection)
    }
}

/// A separate ruler keeps breakpoints visible during horizontal scrolling.
private final class ScriptRuler: NSRulerView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let editor = clientView as? PythonText else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor(editor.style.paper).setFill()
        bounds.fill()
        editor.drawNumbers(in: self)
    }
    override func mouseDown(with event: NSEvent) {
        guard let editor = clientView as? PythonText else { return }
        editor.toggle?(editor.number(at: editor.convert(event.locationInWindow, from: nil)))
    }
}

/// Keep the NSTextView and its own Undo stack alive while the preview updates.
@MainActor private final class ScriptEditor: NSObject, ObservableObject, NSTextViewDelegate {
    weak var text: PythonText?
    var change: ((String) -> Void)?
    @Published var marker: Int?
    @Published var line = 1
    @Published var help = "Click a line number to pause before that statement."
    private var replacing = false

    func replace(_ source: String) {
        guard let text, text.string != source else { return }
        replacing = true
        text.string = source
        text.undoManager?.removeAllActions(withTarget: text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.scrollToBeginningOfDocument(nil)
        text.highlight()
        replacing = false
    }

    func textDidChange(_ notification: Notification) {
        guard let text, !replacing else { return }
        text.highlight()
        change?(text.string)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !replacing, let text else { return }
        let pos = text.selectedRange().location
        line = text.line(at: pos)
        text.selectedLine = line
        text.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        text.needsDisplay = true
        if let r = text.lineRange(line) {
            let statement = (text.string as NSString).substring(with: r) as NSString
            let tokens = ScriptVocabulary.tokens.matches(in: statement as String, range: NSRange(location: 0, length: statement.length))
            let calls = tokens.filter { ScriptVocabulary.signatures[statement.substring(with: $0.range)] != nil }
            let match = calls.last { $0.range.location <= pos - r.location } ?? calls.first
            if let match, let caption = ScriptVocabulary.signatures[statement.substring(with: match.range)] {
                help = caption
                return
            }
        }
        help = "Click a line number to pause before that statement."
    }

    func jump(_ number: Int) {
        guard let text, let r = text.lineRange(number) else { return }
        text.window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: r.location, length: 0))
        text.scrollRangeToVisible(r)
    }

    func complete() {
        guard let text else { return }
        text.window?.makeFirstResponder(text)
        text.complete(nil)
    }
}

private struct ScriptTextPane: NSViewRepresentable {
    @ObservedObject var editor: ScriptEditor
    let source: String
    let paused, fault: Int?
    let style: WorkspaceStyle
    let change: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = PythonText(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        view.isRichText = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        view.textContainerInset = NSSize(width: 50, height: 14)
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        view.defaultParagraphStyle = paragraph
        view.drawsBackground = true
        view.backgroundColor = .clear
        view.setAccessibilityLabel("Python script")
        view.toggle = { [weak editor] number in editor?.marker = editor?.marker == number ? nil : number }
        editor.text = view
        editor.replace(source)
        scroll.documentView = view
        let ruler = ScriptRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.ruleThickness = 46
        ruler.clientView = view
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.hasHorizontalRuler = false
        scroll.rulersVisible = true
        view.delegate = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = editor.text else { return }
        editor.change = change
        editor.replace(source)
        if text.style != style || text.textColor != NSColor(style.ink) || text.fault != fault || text.stop != paused {
            text.style = style
            text.textColor = NSColor(style.ink)
            text.insertionPointColor = NSColor(style.linear)
            text.fault = fault
            text.stop = paused
            text.highlight()
        }
        if text.marker != editor.marker {
            text.marker = editor.marker
            text.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            text.needsDisplay = true
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let text = scroll.documentView as? PythonText else { return }
        (text.delegate as? ScriptEditor)?.change = nil
        text.delegate = nil
    }
}

/// SCR-02. Opening source from disk or the tool shelf never runs it. Only
/// edits to a script the user has already previewed can request a live rebuild.
struct ScriptStudioSheet: View {
    @StateObject private var studio: ScriptStudio
    @StateObject private var editor = ScriptEditor()
    @CurrentWorkspaceStyle private var style
    private let close: () -> Void
    @State private var opened = false
    @State private var activated = false
    @State private var live = true
    @State private var pending: Task<Void, Never>?
    @State private var request = UUID()
    @State private var viewMode = 0
    @State private var split = 0.5
    @State private var currentImage: NSImage?
    @State private var proposedImage: NSImage?
    @State private var showingLog = false
    @State private var showingBatch = false
    @State private var showingSave = false
    @State private var proposedName = ""
    @State private var removing: String?
    @State private var error: String?
    @State private var sourceEdited = false
    @State private var replaceAction: (() -> Void)?

    init(document: SceneDocument, close: @escaping () -> Void, studio: ScriptStudio? = nil) {
        _studio = StateObject(wrappedValue: studio ?? ScriptStudio(document: document))
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                sourcePane.frame(minWidth: 390, idealWidth: 485)
                canvas.frame(minWidth: 465, maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 880, idealWidth: 1180, minHeight: 560, idealHeight: 765)
        .background(style.window)
        .tint(style.controlTint)
        .onAppear {
            guard !opened else { return }
            opened = true
            if studio.previewOnOpen { run() }
        }
        .onChange(of: studio.before, initial: true) { _, data in currentImage = data.flatMap { NSImage(data: $0) } }
        .onChange(of: studio.after, initial: true) { _, data in proposedImage = data.flatMap { NSImage(data: $0) } }
        .onDisappear { cancel() }
        .alert("Script Studio", isPresented: present($error)) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .confirmationDialog("Discard changes to this script?", isPresented: present($replaceAction), presenting: replaceAction) { action in
            Button("Discard Changes", role: .destructive) { action() }
            Button("Cancel", role: .cancel) { replaceAction = nil }
        } message: { _ in
            Text("Save a tool or export a Python file to keep the edited source.")
        }
        .confirmationDialog("Remove “\(removing ?? "")” from this Mac?", isPresented: present($removing), presenting: removing) { name in
            Button("Remove Tool", role: .destructive) {
                perform { try studio.remove(name) }
            }
        }
        .sheet(isPresented: $showingBatch) { ScriptBatchPanel(studio: studio) }
    }

    private func present<Value>(_ binding: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.title2.bold()).foregroundStyle(style.linear)
                .frame(width: 36, height: 36).background(style.linear.opacity(0.12), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text("Script Studio").font(.title2.weight(.semibold))
                Menu {
                    ForEach(studio.interpreters, id: \.self) { path in
                        Button {
                            pending?.cancel()
                            perform { try studio.selectPython(path) }
                        } label: {
                            if path == studio.python { Label(path, systemImage: "checkmark") }
                            else { Text(path) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(studio.python.isEmpty ? "Python unavailable" : "Python " + (studio.version ?? "3") + " · Local")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().font(.callout)
                .foregroundStyle(style.secondary).disabled(studio.busy || studio.interpreters.isEmpty)
                .help(studio.python.isEmpty ? ScriptRuntime.missing : studio.python)
            }
            Spacer()
            library
            Button("Save Tool…", systemImage: "square.and.arrow.down") {
                proposedName = studio.title
                showingSave = true
            }
            .disabled(studio.busy || studio.source.isEmpty)
            .popover(isPresented: $showingSave, arrowEdge: .bottom) { saveTool }
            Divider().frame(height: 20)
            Button(studio.recording ? "Stop Recording" : "Record Macro",
                   systemImage: studio.recording ? "stop.circle.fill" : "record.circle") {
                if studio.recording {
                    perform {
                        try studio.stopRecording()
                        reset()
                        sourceEdited = true
                    }
                } else {
                    replaceIfNeeded { perform { try studio.startRecording(); close() } }
                }
            }
            .foregroundStyle(studio.recording ? style.invalid : style.ink)
            .help("Record supported manual edits to the current document. Reopen Script Studio to stop.")
            .disabled(studio.busy)
            Button("Batch…", systemImage: "square.stack.3d.up") { pending?.cancel(); showingBatch = true }
                .disabled(studio.busy || studio.recording)
        }.padding(.horizontal, 18).padding(.vertical, 13)
    }

    private var library: some View {
        Menu("Scripts", systemImage: "books.vertical") {
            Section("Built in") {
                Button("Fabrica") { load("Fabrica") }
                Button("Mounting plate") { load("Mounting plate") }
                Button("Drive gear") { insert(ScriptVocabulary.gear, title: "Drive gear") }
                Button("Spacer") { insert(ScriptVocabulary.spacer, title: "Spacer") }
            }
            let saved = studio.tools.filter { $0 != "Fabrica" && $0 != "Mounting plate" }
            if !saved.isEmpty {
                Section("Saved tools") {
                    ForEach(saved, id: \.self) { name in Button(name) { load(name) } }
                    Menu("Remove Tool") {
                        ForEach(saved, id: \.self) { name in Button(name) { removing = name } }
                    }
                }
            }
            Divider()
            Button("Open Python File…") { replaceIfNeeded(openSource) }
            Button("Export Python File…") { exportSource() }
        }.fixedSize().disabled(studio.busy || studio.recording)
    }

    private var saveTool: some View {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let replace = studio.tools.contains(name)
        let reserved = ["Fabrica", "Mounting plate"].contains(name)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Save to Scripts").font(.headline)
            TextField("Tool name", text: $proposedName)
            Text(reserved ? "Choose a new name for your copy." : replace ? "Saving replaces the existing tool." : "Saved scripts stay on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { showingSave = false }
                Button(replace ? "Replace Tool" : "Save Tool") {
                    showingSave = false
                    perform {
                        try studio.install(name, replace: replace)
                        sourceEdited = false
                    }
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || reserved || name.count > 64)
            }
        }.padding(16).frame(width: 300)
    }

    private var sourcePane: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Python", systemImage: "curlybraces").font(.headline)
                if sourceEdited { Image(systemName: "circle.fill").font(.system(size: 6)).help("Edited source") }
                Spacer()
                Button("Complete", systemImage: "text.cursor") { editor.complete() }
                    .help("Suggest API names for the current word")
                Button(editor.marker.map { "Clear Line \($0)" } ?? "Pause Here",
                       systemImage: editor.marker == nil ? "pause.circle" : "pause.circle.fill") {
                    editor.marker = editor.marker == nil ? editor.line : nil
                }.help("Pause the next preview before this line")
            }.buttonStyle(.borderless).padding(.horizontal, 15).frame(height: 42)
            Divider()
            ScriptTextPane(editor: editor, source: studio.source, paused: studio.stoppedLine, fault: studio.errorLine, style: style) { source in
                studio.source = source
                sourceEdited = true
                studio.values.removeAll()
                studio.controls.removeAll()
                changed()
            }.background(style.paper).disabled(studio.recording)
            Divider()
            HStack(spacing: 10) {
                Text("Ln \(editor.line)").foregroundStyle(style.linear).monospacedDigit()
                Text(editor.help).lineLimit(2).help(editor.help).foregroundStyle(style.secondary)
                Spacer(minLength: 0)
                Button("Log", systemImage: "terminal") { showingLog.toggle() }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showingLog) { logPane }
            }.font(.callout).padding(.horizontal, 14).frame(height: 48)
        }.background(style.ledger)
    }

    private var logPane: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(studio.status).font(.headline)
                if !studio.log.isEmpty {
                    Text(studio.log.joined(separator: "\n")).font(.system(.callout, design: .monospaced))
                }
                if !studio.featureLines.isEmpty {
                    Divider()
                    Text("Generated features").font(.headline)
                    let grouped = Dictionary(grouping: studio.featureLines.values, by: { $0 })
                    let lines = studio.source.components(separatedBy: "\n")
                    ForEach(grouped.keys.sorted(), id: \.self) { line in
                        let code = lines.indices.contains(line - 1) ? lines[line - 1].trimmingCharacters(in: .whitespaces) : ""
                        Button("Line \(line)   \(code)") { showingLog = false; editor.jump(line) }
                            .buttonStyle(.link).lineLimit(1)
                            .help("\(grouped[line]?.count ?? 0) generated here")
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).textSelection(.enabled)
        }.frame(width: 390, height: 250)
    }

    private var canvas: some View {
        VStack(spacing: 0) {
            HStack {
                Text(studio.title.isEmpty ? "Preview" : studio.title).font(.headline).lineLimit(1)
                Spacer()
                if studio.before != nil {
                    Picker("Compare", selection: $viewMode) {
                        Text("Proposed").tag(0)
                        Text("Split").tag(1)
                        Text("Current").tag(2)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Toggle(activated ? "Live" : "Live after preview", isOn: $live).toggleStyle(.switch).controlSize(.small)
                    .help("After a manual preview, rebuild automatically when the source or controls change")
                    .onChange(of: live) { _, enabled in
                        if enabled && activated && !studio.busy { run(to: editor.marker) }
                        if !enabled && !studio.busy { pending?.cancel() }
                    }
            }.padding(.horizontal, 15).frame(height: 42)
            Divider()
            previewPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.paper)
                .overlay(alignment: .bottomLeading) {
                    if studio.busy {
                        HStack { ProgressView().controlSize(.small); Text("Building preview") }
                            .padding(9).background(.regularMaterial, in: Capsule()).padding(12)
                    }
                }
            if !studio.controls.isEmpty {
                Divider()
                HStack {
                    Label("Parameters", systemImage: "slider.horizontal.3").font(.headline)
                    Text("\(studio.controls.count)").foregroundStyle(style.secondary).monospacedDigit()
                    Spacer()
                    Button("Reset") { studio.values.removeAll(); changed() }
                        .buttonStyle(.borderless).disabled(studio.values.isEmpty)
                }.padding(.horizontal, 18).frame(height: 39)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 18, alignment: .top)], spacing: 12) {
                        ForEach(studio.controls) { control in
                            ScriptParameterField(control: control, value: Binding(
                                get: { studio.values[control.name] ?? control.value },
                                set: { value in
                                    guard value.isFinite else { return }
                                    studio.values[control.name] = min(control.max, max(control.min, value))
                                    changed()
                                }))
                        }
                    }.padding(.horizontal, 18).padding(.bottom, 12)
                }.frame(height: studio.controls.count <= 2 ? 76 : 148)
            }
        }
    }

    @ViewBuilder private var previewPane: some View {
        if let image = proposedImage {
            GeometryReader { proxy in
                ZStack {
                    Image(nsImage: image).resizable().scaledToFit()
                    if viewMode != 0, let previous = currentImage {
                        Image(nsImage: previous).resizable().scaledToFit()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .mask(alignment: .leading) { Rectangle().frame(width: viewMode == 2 ? proxy.size.width : proxy.size.width * split) }
                        if viewMode == 1 {
                            Rectangle().fill(.white).frame(width: 1)
                                .overlay { Image(systemName: "arrow.left.and.right").padding(6).background(.regularMaterial, in: Circle()) }
                                .position(x: proxy.size.width * split, y: proxy.size.height * 0.5)
                            VStack {
                                HStack {
                                    Text("Current"); Spacer(); Text("Proposed")
                                }.font(.caption.bold()).foregroundStyle(.white).shadow(radius: 3).padding(12)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    if viewMode == 1 { split = max(0.05, min(0.95, gesture.location.x / max(proxy.size.width, 1))) }
                })
                .accessibilityLabel("Script preview")
                .accessibilityAdjustableAction { direction in
                    split = min(0.95, max(0.05, split + (direction == .increment ? 0.1 : -0.1)))
                }
            }
        } else if let line = studio.stoppedLine, !studio.busy {
            ContentUnavailableView("Paused before line \(line)", systemImage: "pause.circle",
                                   description: Text("Step through the script or choose Continue to build the model."))
        } else if !studio.busy, !studio.recording, studio.errorLine == nil,
                  let kit = ScanStudio.FieldKit(source:studio.source,values:studio.values) {
            VStack(spacing:12) {
                Label("Bronica Field Kit",systemImage:"camera.aperture").font(.title2.weight(.semibold))
                Text("Review the source, then preview to adjust both parts.").foregroundStyle(style.secondary)
                Grid(alignment:.leading,horizontalSpacing:28,verticalSpacing:10) {
                    ForEach(ScanStudio.FieldKit.Key.allCases,id:\.self) { key in
                        GridRow {
                            Text(key.spec.label)
                            Text(String(format:"%.3f mm",kit[key])).monospacedDigit()
                        }.accessibilityElement(children:.combine)
                    }
                }.padding(16).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            }
        } else if !studio.busy {
            ContentUnavailableView(
                studio.recording ? "Recording macro" : studio.errorLine != nil ? "Check your code" : "Ready to preview",
                systemImage: studio.recording ? "record.circle" : "cube.transparent",
                description: Text(studio.recording ? "Stop recording to review the generated script." : "Review the source, then choose Preview to see the model and adjustable parameters."))
        } else {
            Color.clear
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let number = studio.errorLine ?? studio.stoppedLine {
                Button("Line \(number)", systemImage: studio.errorLine != nil ? "exclamationmark.triangle" : "pause.fill") {
                    editor.jump(number)
                }.foregroundStyle(studio.errorLine != nil ? style.invalid : style.count).buttonStyle(.borderless)
            } else if studio.canApply {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(style.valid)
            }
            Text(studio.status).font(.callout).lineLimit(2).help(studio.status).textSelection(.enabled)
            Spacer(minLength: 0)
            if let stopped = studio.stoppedLine {
                Button("Step") { run(to: stopped + 1) }.disabled(studio.busy)
            }
            Button("Close") { replaceIfNeeded(close) }.keyboardShortcut(.cancelAction)
            if studio.busy {
                Button("Stop", action: cancel)
            } else {
                Button(studio.stoppedLine == nil ? "Preview" : "Continue", systemImage: "play.fill") {
                    run(to: studio.stoppedLine == nil ? editor.marker : nil)
                }.keyboardShortcut(.return, modifiers: .command).disabled(studio.recording)
            }
            Button("Apply") { perform { try studio.apply(); close() } }
                .buttonStyle(.borderedProminent)
                .disabled(studio.busy || !studio.canApply || studio.stoppedLine != nil || studio.recording)
                .help("Apply the preview in one undoable step")
        }.padding(.horizontal, 16).frame(height: 56)
    }

    private func run(to line: Int? = nil, debounce: Bool = false) {
        activated = true
        pending?.cancel()
        let ticket = UUID()
        request = ticket
        pending = Task { @MainActor in
            if debounce { try? await Task.sleep(for: .milliseconds(520)) }
            guard !Task.isCancelled, request == ticket, !studio.recording else { return }
            await studio.preview(stopLine: line)
            guard !Task.isCancelled, request == ticket else { return }
            if let fault = studio.errorLine ?? studio.stoppedLine, !debounce { editor.jump(fault) }
        }
    }

    private func cancel() {
        pending?.cancel()
        request = UUID()
        studio.cancel()
    }

    private func changed() {
        pending?.cancel()
        studio.invalidate()
        if live && activated { run(to: editor.marker, debounce: true) }
    }

    private func reset() {
        activated = false
        editor.marker = nil
        viewMode = 0
        sourceEdited = false
    }

    private func replaceIfNeeded(_ action: @escaping () -> Void) {
        if sourceEdited { replaceAction = action }
        else { action() }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() }
        catch { self.error = error.localizedDescription }
    }

    private func load(_ name: String) {
        replaceIfNeeded { perform {
            pending?.cancel()
            try studio.load(name)
            reset()
        } }
    }

    private func insert(_ source: String, title: String) {
        replaceIfNeeded {
            pending?.cancel()
            studio.load(source: source, title: title)
            reset()
        }
    }

    private func openSource() {
        let type = UTType(filenameExtension: "py") ?? .plainText
        guard let url = MacCadOpenPanel.choose(types: [type], title: "Open Python Script") else { return }
        perform {
            let props = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard props.isRegularFile == true, let n = props.fileSize, n <= 131072 else {
                throw CocoaError(.fileReadTooLarge)
            }
            let content = try String(contentsOf: url, encoding: .utf8)
            sourceEdited = false
            insert(content, title: url.deletingPathExtension().lastPathComponent)
        }
    }

    private func exportSource() {
        guard let url = MacCadSavePanel.choose(name: "Script.py", extension: "py", conformingTo: .plainText) else { return }
        perform {
            try studio.source.write(to: url, atomically: true, encoding: .utf8)
            sourceEdited = false
        }
    }
}

private struct ScriptParameterField: View {
    let control: ScriptControl
    @Binding var value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let names = control.choices, !names.isEmpty {
                Text(control.label).font(.callout.weight(.medium))
                Picker(control.label, selection: $value) {
                    ForEach(names.indices, id: \.self) { i in Text(names[i]).tag(Double(i)) }
                }.labelsHidden()
            } else {
                HStack {
                    Text(control.label).font(.callout.weight(.medium)).lineLimit(1).help(control.label)
                    Spacer(minLength: 5)
                    NumField(control.label, value: $value, decimals: 5, width: 78).monospacedDigit()
                }
                // Avoid thousands of tick marks on wide ranges. The numeric
                // field remains available for values between slider steps.
                Slider(value: Binding(get: { value }, set: { next in
                    let interval = ((next - control.min) / control.step).rounded()
                    value = next == control.max ? next : control.min + interval * control.step
                }), in: control.min...control.max)
                    .controlSize(.small).accessibilityLabel(control.label)
                    .accessibilityAdjustableAction { direction in
                        value += direction == .increment ? control.step : -control.step
                    }
            }
        }
    }
}

private struct ScriptBatchPanel: View {
    @ObservedObject var studio: ScriptStudio
    @Environment(\.dismiss) private var dismiss
    @State private var files = [URL]()
    @State private var destination: URL?
    @State private var formats = Set(["report"])
    @State private var task: Task<Void, Never>?
    private let outputs = ["report", "step", "stl", "pdf", "png"]

    var body: some View {
        VStack(spacing: 0) {
            selection.disabled(task != nil)
            results
        }.frame(width: 530).interactiveDismissDisabled(task != nil)
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Batch Automation", systemImage: "square.stack.3d.up").font(.title2.bold())
            Text("Export saved models independently of the script in the editor.").foregroundStyle(.secondary)
            HStack {
                Button("Select Models…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(exportedAs: "org.maccad.part", conformingTo: .package)]
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { files = panel.urls }
                }
                Text("\(files.count) selected")
            }
            List(files, id: \.self) { url in
                Text(url.lastPathComponent).help(url.path)
            }.frame(height: 112)
            Text("Outputs").font(.headline)
            HStack(spacing: 12) {
                ForEach(outputs, id: \.self) { format in
                    Toggle(format == "report" ? "Report" : format.uppercased(),
                           isOn: Binding(get: { formats.contains(format) }, set: { enabled in
                        if enabled { formats.insert(format) } else { formats.remove(format) }
                    }))
                }
            }
            HStack {
                Button("Destination…") {
                    if let dir = MacCadOpenPanel.choose(types: [], title: "Choose Output Folder", directories: true) {
                        destination = dir
                    }
                }
                if let destination { Text(destination.path).truncationMode(.middle).lineLimit(1) }
            }
        }.padding(20)
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            if !studio.automationResult.isEmpty {
                ScrollView {
                    Text(studio.automationResult).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 100)
            }
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Spacer()
                if task != nil {
                    Button("Cancel") { task?.cancel() }
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Run Batch") {
                        guard let destination else { return }
                        task = Task {
                            await studio.batch(files: files, destination: destination, formats: formats.sorted())
                            task = nil
                        }
                    }.disabled(files.isEmpty || formats.isEmpty || destination == nil).buttonStyle(.borderedProminent)
                }
            }
        }.padding(.horizontal, 20).padding(.bottom, 18)
    }
}
