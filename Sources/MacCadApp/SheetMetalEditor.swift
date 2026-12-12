import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct SheetMetalDraft: Equatable {
    struct Bend: Equatable, Identifiable {
        let id = UUID()
        var angle, run: String
        let degrees, length: Double

        init(degrees: Double, length: Double, unit: LengthUnit) {
            self.degrees = degrees
            self.length = length
            angle = Dimensions.formatAngle(degrees * .pi / 180)
            run = Dimensions.format(length, unit: unit)
        }
    }

    private let original: SheetMetalParameters?
    var width, radius, kFactor, firstRun: String
    var flat: Bool
    var bends: [Bend]

    init(_ source: SheetMetalParameters? = nil, unit: LengthUnit = .mm) {
        original = source
        func text(_ length: Double) -> String { Dimensions.format(length, unit: unit) }
        width = text(source?.width ?? 60)
        radius = text(source?.insideRadius ?? 2)
        kFactor = Dimensions.format(source?.kFactor ?? 0.42, unit: .mm)
        flat = source?.flat ?? false
        let runs = source?.runs ?? [20, 50, 20]
        firstRun = text(runs[0])
        bends = zip(source?.bendDegrees ?? [90, 90], runs.dropFirst()).map {
            Bend(degrees: $0, length: $1, unit: unit)
        }
    }

    func parameters(thickness: Double, unit: LengthUnit) throws -> SheetMetalParameters {
        let factor = kFactor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let k = Double(factor.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")) else {
            throw ModelInputError("Enter a numeric K-factor from 0 to 1.", fields: .profile)
        }
        // Preserve the exact saved dimensions when only the form changes, even in inches.
        func length(_ text: String, _ saved: Double) throws -> Double {
            if text == Dimensions.format(saved, unit: unit) { return saved }
            return try Dimensions.length(text, unit: unit)
        }
        let angles = try bends.map { bend -> Double in
            if bend.angle == Dimensions.formatAngle(bend.degrees * .pi / 180) { return bend.degrees }
            return try Dimensions.angle(bend.angle) * 180 / .pi
        }
        let first = try length(firstRun, original?.runs.first ?? 20)
        let savedK = original?.kFactor ?? 0.42
        return try SheetMetalParameters(width: length(width, original?.width ?? 60), thickness: thickness,
                                         insideRadius: length(radius, original?.insideRadius ?? 2),
                                         kFactor: factor == Dimensions.format(savedK, unit: .mm) ? savedK : k,
                                         runs: [first] + bends.map { try length($0.run, $0.length) },
                                         bendDegrees: angles, flat: flat)
    }
}

struct SheetMetalEditor: View {
    @Binding var draft: SheetMetalDraft
    let unit: LengthUnit
    let thickness: Double?
    @State private var exportError: String?

    var body: some View {
        Picker("Form", selection: $draft.flat) {
            Text("Folded").tag(false)
            Text("Flat").tag(true)
        }.pickerStyle(.segmented)
        LabeledContent("Width") { entry("Width", $draft.width) }
        LabeledContent("Inside radius") { entry("Inside radius", $draft.radius) }
        LabeledContent("K-factor") { entry("K-factor", $draft.kFactor) }
        Text("Measure straight runs between bend tangencies. Use a negative angle to bend the other way.")
            .font(.caption).foregroundStyle(.secondary)
        LabeledContent("First run") { entry("First run", $draft.firstRun) }
        if !draft.bends.isEmpty {
            HStack {
                Text("Bend (°)").frame(maxWidth: .infinity)
                Text("Next run").frame(maxWidth: .infinity)
                Spacer().frame(width: 24)
            }.font(.caption)
        }
        ForEach($draft.bends) { $bend in
            HStack {
                entry("Bend angle", $bend.angle)
                entry("Next straight run", $bend.run)
                Button("Remove bend", systemImage: "minus.circle") {
                    let id = bend.id
                    draft.bends.removeAll { $0.id == id }
                }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
        Button("Add Bend", systemImage: "plus") {
            draft.bends.append(.init(degrees: 90, length: 20, unit: unit))
        }.disabled(draft.bends.count >= SheetMetalParameters.maxBends)
        if let thickness, let sheet = try? draft.parameters(thickness: thickness, unit: unit) {
            let blank = "\(unit.formatEditableLength(sheet.flatLength)) × \(unit.formatEditableLength(sheet.width))"
            LabeledContent("Flat blank", value: blank).monospacedDigit()
            let centers = sheet.bendCenters.map { unit.formatEditableLength($0) }
            if !centers.isEmpty {
                Text("Bend centers from start · " + centers.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
            Menu("Export Flat DXF…") {
                Button("Outline Only…") { export(sheet, bends: false) }
                Button("Outline and Bend Lines…") { export(sheet, bends: true) }
            }.help("Export this sheet blank in millimeters, before downstream operations.")
        }
        if let exportError { Text(exportError).foregroundStyle(.red) }
    }

    private func entry(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 130)
    }

    private func export(_ sheet: SheetMetalParameters, bends: Bool) {
        exportError = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Sheet Metal.dxf"
        if let type = UTType(filenameExtension: "dxf") { panel.allowedContentTypes = [type] }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try sheet.flatDXF(includeBends: bends).write(to: url, options: .atomic) }
            catch { exportError = error.localizedDescription }
        }
    }
}
