import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An application preference. Model colors, drawing sheets and Studio materials
/// belong to the document and deliberately don't use these palettes.
enum WorkspaceTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    case graphite, midnight, titanium, carbon, blueprint, nord, copper, alabaster, parchment, highContrast

    static let defaultsKey = "workspaceTheme"
    static var current: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    var id: Self { self }
    var title: String { self == .highContrast ? "High Contrast" : rawValue.capitalized }

    fileprivate var fixedLight: Bool? {
        switch self {
        case .system: nil
        case .light, .alabaster, .parchment: true
        default: false
        }
    }

    /// Keep the macOS scheme available for export and the System swatch even
    /// while AppKit is displaying an explicit local override.
    @MainActor static var systemIsLight: Bool {
        if NSApp.appearance == nil {
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") != "Dark"
    }

    @MainActor func applyAppearance() {
        let name: NSAppearance.Name?
        switch self {
        case .system: name = nil
        case .highContrast: name = .accessibilityHighContrastDarkAqua
        default: name = fixedLight == true ? .aqua : .darkAqua
        }
        NSApp.appearance = name.flatMap { NSAppearance(named: $0) }
    }
}

/// Each SwiftUI host, including floating panels, observes the preference even
/// when two palettes share the same system color scheme.
@propertyWrapper
struct CurrentWorkspaceStyle: DynamicProperty {
    @AppStorage(WorkspaceTheme.defaultsKey) private var theme: WorkspaceTheme = .system
    @Environment(\.colorScheme) private var scheme

    var wrappedValue: WorkspaceStyle { WorkspaceStyle(theme: theme, light: scheme == .light) }
}

struct WorkspaceStyle: Equatable, Sendable {
    let theme: WorkspaceTheme
    let light: Bool
    private let palette: Palette

    init(theme: WorkspaceTheme = .system, light: Bool) {
        self.theme = theme
        self.light = theme.fixedLight ?? light
        palette = Palette.resolve(theme, light: self.light)
    }

    /// System, Light and Dark retain the user's macOS control accent.
    var controlTint: Color? {
        switch theme {
        case .system, .light, .dark: nil
        default: linear
        }
    }

    var window: Color { color(palette.window) }
    var ledger: Color { color(palette.ledger) }
    var paper: Color { color(palette.paper) }
    var ink: Color { color(palette.ink) }
    var secondary: Color { color(palette.secondary) }
    var linear: Color { color(palette.linear) }
    var count: Color { color(palette.count) }
    var valid: Color { color(palette.valid) }
    var invalid: Color { color(palette.invalid) }

    // Share sRGB components with Metal without resolving SwiftUI colors on the GPU path.
    var windowRGB: SIMD3<Float> { rgb(palette.window) }
    var ledgerRGB: SIMD3<Float> { rgb(palette.ledger) }
    var paperRGB: SIMD3<Float> { rgb(palette.paper) }
    var inkRGB: SIMD3<Float> { rgb(palette.ink) }
    var secondaryRGB: SIMD3<Float> { rgb(palette.secondary) }
    var linearRGB: SIMD3<Float> { rgb(palette.linear) }
    var countRGB: SIMD3<Float> { rgb(palette.count) }

    private func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float(hex >> 16), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }

    private func color(_ hex: UInt32) -> Color {
        let value = rgb(hex)
        return Color(red: Double(value.x), green: Double(value.y), blue: Double(value.z))
    }

    private struct Palette: Equatable, Sendable {
        let window, ledger, paper, ink, secondary: UInt32
        let linear, count, valid, invalid: UInt32

        static func resolve(_ theme: WorkspaceTheme, light: Bool) -> Self {
            switch theme {
            case .system, .light, .dark:
                if light {
                    return Self(window: 0xF6F7F9, ledger: 0xF2F4F7, paper: 0xFAFBFD, ink: 0x0F172A, secondary: 0x5B677A,
                                linear: 0x2563EB, count: 0xA65305, valid: 0x15803D, invalid: 0xBE123C)
                }
                return Self(window: 0x16191F, ledger: 0x1B1F27, paper: 0x12151B, ink: 0xF1F5F9, secondary: 0x8B97AA,
                            linear: 0x38BDF8, count: 0xF59E0B, valid: 0x22C55E, invalid: 0xF43F5E)
            case .graphite:
                return Self(window: 0x14171C, ledger: 0x20242C, paper: 0x101319, ink: 0xF0F5FA, secondary: 0xA6B0C1,
                            linear: 0x58C7FF, count: 0xFFC46A, valid: 0x4ADE92, invalid: 0xFF7787)
            case .midnight:
                return Self(window: 0x090E1A, ledger: 0x111C30, paper: 0x060C19, ink: 0xE6EFFF, secondary: 0xA1B4D4,
                            linear: 0x6DABFF, count: 0xFFBF70, valid: 0x52E7BA, invalid: 0xFF829E)
            case .titanium:
                return Self(window: 0x292D32, ledger: 0x363B41, paper: 0x22262B, ink: 0xF4F5F6, secondary: 0xB9C2CB,
                            linear: 0xFFB84D, count: 0x80DAFF, valid: 0x72E7A4, invalid: 0xFF9295)
            case .carbon:
                return Self(window: 0x0C0C0E, ledger: 0x19191C, paper: 0x09090B, ink: 0xF3F5EF, secondary: 0xACB3A4,
                            linear: 0xBAF649, count: 0x89C6FF, valid: 0x44E3C8, invalid: 0xFF747D)
            case .blueprint:
                return Self(window: 0x102C4C, ledger: 0x183C63, paper: 0x0C2642, ink: 0xF1FBFF, secondary: 0xAFCEE8,
                            linear: 0x64E8FF, count: 0xFFCF77, valid: 0x70F2BE, invalid: 0xFFA299)
            case .nord:
                return Self(window: 0x2E3440, ledger: 0x3B4252, paper: 0x272E39, ink: 0xECEFF4, secondary: 0xC1CDDF,
                            linear: 0x94D5E5, count: 0xF6CB77, valid: 0xABE4AA, invalid: 0xFFA4AD)
            case .copper:
                return Self(window: 0x211C19, ledger: 0x302824, paper: 0x1C1613, ink: 0xFFF1E5, secondary: 0xCAB5A6,
                            linear: 0xFFA975, count: 0x68DFDC, valid: 0xA2DE8D, invalid: 0xFF869D)
            case .alabaster:
                return Self(window: 0xF5F5F2, ledger: 0xE9EAE7, paper: 0xFEFEFB, ink: 0x1C2736, secondary: 0x566272,
                            linear: 0x164EC0, count: 0x904601, valid: 0x106C48, invalid: 0xAF2140)
            case .parchment:
                return Self(window: 0xF4EFE4, ledger: 0xE8E1D3, paper: 0xFFF9EE, ink: 0x35291D, secondary: 0x6A5947,
                            linear: 0x85470D, count: 0x165876, valid: 0x326432, invalid: 0xA22135)
            case .highContrast:
                return Self(window: 0x000000, ledger: 0x171717, paper: 0x000000, ink: 0xFFFFFF, secondary: 0xE1E1E1,
                            linear: 0xFFED00, count: 0x5FFFFF, valid: 0x73FF98, invalid: 0xFF9CB0)
            }
        }
    }
}

@MainActor enum MacCadSavePanel {
    private static func make(name: String, types: [UTType], title: String?, prompt: String? = nil,
                             message: String? = nil, allowsOther: Bool? = nil, accessory: NSView? = nil) -> NSSavePanel {
        let panel = NSSavePanel()
        if let title { panel.title = title }
        if let prompt { panel.prompt = prompt }
        if let message { panel.message = message }
        panel.allowedContentTypes = types
        if let allowsOther { panel.allowsOtherFileTypes = allowsOther }
        if let accessory { panel.accessoryView = accessory }
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        return panel
    }

    static func choose(name: String, types: [UTType], title: String? = nil, allowsOther: Bool? = nil) -> URL? {
        let panel = make(name: name, types: types, title: title, allowsOther: allowsOther)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func choose(name: String, extension ext: String, conformingTo base: UTType = .data,
                       title: String? = nil, allowsOther: Bool? = nil) -> URL? {
        let type = UTType(filenameExtension: ext, conformingTo: base) ?? base
        return choose(name: name, types: [type], title: title, allowsOther: allowsOther)
    }

    static func beginSheet(for window: NSWindow, name: String, types: [UTType], title: String? = nil,
                           prompt: String? = nil, message: String? = nil, allowsOther: Bool? = nil,
                           accessory: NSView? = nil, completion: @escaping (URL) -> Void) {
        let panel = make(name: name, types: types, title: title, prompt: prompt, message: message,
                         allowsOther: allowsOther, accessory: accessory)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            completion(url)
        }
    }

    static func save(name: String, types: [UTType], title: String? = nil, write: (URL) throws -> Void) -> Result<URL, Error>? {
        guard let url = choose(name: name, types: types, title: title) else { return nil }
        return Result { try write(url); return url }
    }
}

@MainActor enum MacCadOpenPanel {
    private static func make(types: [UTType], title: String? = nil, prompt: String? = nil,
                             message: String? = nil, directories: Bool = false, multiple: Bool = false) -> NSOpenPanel {
        let panel = NSOpenPanel()
        if let title { panel.title = title }
        if let prompt { panel.prompt = prompt }
        if let message { panel.message = message }
        panel.allowedContentTypes = types
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = multiple
        return panel
    }

    static func choose(types: [UTType], title: String? = nil, prompt: String? = nil,
                       message: String? = nil, directories: Bool = false) -> URL? {
        let panel = make(types: types, title: title, prompt: prompt, message: message, directories: directories)
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func beginSheet(for window: NSWindow, types: [UTType], title: String? = nil,
                           prompt: String? = nil, message: String? = nil,
                           completion: @escaping (URL) -> Void) {
        let panel = make(types: types, title: title, prompt: prompt, message: message)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            completion(url)
        }
    }
}

struct ValidationBanner: View {
    let message: String?
    var body: some View {
        if let message, !message.isEmpty {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.red)
        }
    }
}

struct ModalActionFooter: View {
    let cancelTitle: String
    let confirmTitle: String
    let confirmDisabled: Bool
    let prominent: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    init(cancelTitle: String = "Cancel", confirmTitle: String = "Apply",
         confirmDisabled: Bool = false, prominent: Bool = true,
         onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) {
        self.cancelTitle = cancelTitle
        self.confirmTitle = confirmTitle
        self.confirmDisabled = confirmDisabled
        self.prominent = prominent
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        HStack {
            Spacer()
            Button(cancelTitle, action: onCancel).keyboardShortcut(.cancelAction)
            if prominent {
                Button(confirmTitle, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(confirmDisabled)
            } else {
                Button(confirmTitle, action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(confirmDisabled)
            }
        }
    }
}

extension Binding where Value == Bool {
    static func isPresent<T>(_ optional: Binding<T?>) -> Binding<Bool> {
        Binding(get: { optional.wrappedValue != nil }, set: { if !$0 { optional.wrappedValue = nil } })
    }

    static func toggle<T>(_ optional: Binding<T?>, default value: @escaping @autoclosure () -> T) -> Binding<Bool> {
        Binding(get: { optional.wrappedValue != nil }, set: { optional.wrappedValue = $0 ? value() : nil })
    }

    static func contains<T: Hashable>(_ element: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(element) }, set: {
            if $0 { set.wrappedValue.insert(element) } else { set.wrappedValue.remove(element) }
        })
    }
}

extension Binding {
    static func optional(_ source: Binding<Value?>, default fallback: @escaping @autoclosure () -> Value) -> Binding<Value> {
        Binding(get: { source.wrappedValue ?? fallback() }, set: { source.wrappedValue = $0 })
    }

    static func map<Source>(_ source: Binding<Source>, get: @escaping (Source) -> Value,
                            set: @escaping (inout Source, Value) -> Void) -> Binding<Value> {
        Binding(get: { get(source.wrappedValue) }, set: { set(&source.wrappedValue, $0) })
    }
}

extension Binding where Value == Double {
    static func scaled(_ source: Binding<Double>, by factor: Double) -> Binding<Double> {
        Binding(get: { source.wrappedValue / factor }, set: { source.wrappedValue = $0 * factor })
    }
}

struct CasePicker<Selection: CaseIterable & Hashable, Label: View>: View {
    let title: String
    @Binding var selection: Selection
    let itemLabel: (Selection) -> Label

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder label: @escaping (Selection) -> Label) {
        self.title = title; _selection = selection; self.itemLabel = label
    }

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Array(Selection.allCases), id: \.self) { item in itemLabel(item).tag(item) }
        }
    }
}

extension CasePicker where Label == Text {
    init(_ title: String, selection: Binding<Selection>, label: @escaping (Selection) -> String) {
        self.init(title, selection: selection) { Text(label($0)) }
    }
}

struct NumField: View {
    let title: String
    @Binding var value: Double
    let decimals: Int
    let width: CGFloat?

    init(_ title: String = "", value: Binding<Double>, decimals: Int = 2, width: CGFloat? = nil) {
        self.title = title; _value = value; self.decimals = decimals; self.width = width
    }

    var body: some View {
        TextField(title, value: $value, format: .number.precision(.fractionLength(0...decimals)))
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
    }
}

struct EditorStatusFooter: View {
    let busy: Bool
    let status: String
    let confirmTitle: String
    let confirmDisabled: Bool
    let previewTitle: String?
    let previewDisabled: Bool
    let onCancel: () -> Void
    let onPreview: (() -> Void)?
    let onConfirm: () -> Void

    init(busy: Bool, status: String = "", confirmTitle: String = "Apply", confirmDisabled: Bool = false,
         previewTitle: String? = "Preview", previewDisabled: Bool = false,
         onCancel: @escaping () -> Void, onPreview: (() -> Void)? = nil, onConfirm: @escaping () -> Void) {
        self.busy = busy; self.status = status; self.confirmTitle = confirmTitle
        self.confirmDisabled = confirmDisabled; self.previewTitle = previewTitle
        self.previewDisabled = previewDisabled; self.onCancel = onCancel
        self.onPreview = onPreview; self.onConfirm = onConfirm
    }

    var body: some View {
        HStack {
            if busy { ProgressView().controlSize(.small) }
            if !status.isEmpty { Text(status).font(.callout).lineLimit(3).foregroundStyle(.secondary) }
            Spacer()
            Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            if let previewTitle, let onPreview {
                Button(previewTitle, action: onPreview).disabled(busy || previewDisabled)
            }
            Button(confirmTitle, action: onConfirm).keyboardShortcut(.defaultAction).disabled(busy || confirmDisabled)
        }
    }
}

struct LabeledNumRow: View {
    let label: String
    @Binding var value: Double
    let unit: String?
    let decimals: Int
    let width: CGFloat?

    init(_ label: String, value: Binding<Double>, unit: String? = nil, decimals: Int = 2, width: CGFloat? = 76) {
        self.label = label; _value = value; self.unit = unit; self.decimals = decimals; self.width = width
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            NumField(value: $value, decimals: decimals, width: width)
            if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct OrbitProjection {
    var yaw: Double
    var pitch: Double
    var center: SIMD3<Double>
    var scale: Double

    func rotate(_ point: SIMD3<Double>) -> SIMD3<Double> {
        let p = point - center
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch)
        let x1 = p.x * cy - p.z * sy
        let z1 = p.x * sy + p.z * cy
        return SIMD3(x1, p.y * cp - z1 * sp, p.y * sp + z1 * cp)
    }

    func project(_ point: SIMD3<Double>, in size: CGSize) -> CGPoint {
        let r = rotate(point)
        return CGPoint(x: size.width * 0.5 + r.x * scale, y: size.height * 0.5 - r.y * scale)
    }
}

extension View {
    func drawingWindowBackground(_ style: WorkspaceStyle) -> some View {
        self.background(style.window).tint(style.controlTint)
    }

    func cardBox<F: ShapeStyle, S: ShapeStyle>(radius: CGFloat = 8, fill: F, stroke: S, lineWidth: CGFloat = 1) -> some View {
        background(RoundedRectangle(cornerRadius: radius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(stroke, lineWidth: lineWidth))
    }

    @MainActor func renderPNG(width: CGFloat, height: CGFloat, scale: CGFloat = 2, error: String) throws -> Data {
        let renderer = ImageRenderer(content: self.frame(width: width, height: height))
        renderer.scale = scale
        guard let cg = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw MCPFailure(error)
        }
        return data
    }
}

@MainActor extension NSWindow {
    func presentModalPanel<Content: View>(title: String, size: NSSize, minSize: NSSize? = nil,
                                          @ViewBuilder content: @escaping (@escaping () -> Void) -> Content) {
        guard attachedSheet == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.title = title
        panel.contentView = NSHostingView(rootView: content { [weak panel] in
            guard let panel else { return }
            panel.sheetParent?.endSheet(panel)
        })
        panel.setContentSize(size)
        if let minSize { panel.contentMinSize = minSize }
        beginSheet(panel) { _ in panel.contentView = nil }
    }
}
