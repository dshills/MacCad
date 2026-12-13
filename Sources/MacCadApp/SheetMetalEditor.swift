import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct SheetMetalDraft: Equatable {
    struct Bend: Equatable, Identifiable {
        let id = UUID()
        var angle, run: String
        let degrees, length: Double
        var savedIndex: Int?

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
        bends = zip(source?.bendDegrees ?? [90, 90], runs.dropFirst()).enumerated().map { index, pair in
            var bend = Bend(degrees: pair.0, length: pair.1, unit: unit)
            bend.savedIndex = index
            return bend
        }
    }

    typealias Field = ModelInputError.Field

    mutating func restore(_ expressions: [FeatureExpression]) {
        for expression in expressions {
            let text = expression.formula.localized()
            switch expression.field {
            case .sheetWidth: width = text
            case .sheetRadius: radius = text
            case .sheetKFactor: kFactor = text
            case .sheetRun(0): firstRun = text
            case .sheetRun(let i) where i > 0 && i <= bends.count: bends[i - 1].run = text
            case .sheetBend(let i) where bends.indices.contains(i): bends[i].angle = text
            default: break
            }
        }
    }

    func parameters(thickness: Double, unit: LengthUnit) throws -> SheetMetalParameters {
        try resolve(thickness: thickness, unit: unit, fields: NumericFieldStore([:])).sheet
    }

    func resolve(thickness: Double, unit: LengthUnit, fields: NumericFieldStore) throws
        -> (sheet: SheetMetalParameters, expressions: [FeatureExpression]) {
        var expressions = [FeatureExpression]()
        func read(_ text: String, _ field: Field, _ kind: ParameterKind, _ saved: Double,
                  originalField: Field? = nil) throws -> Double {
            // Retrieve bindings by original row, then save under the current index after deletions.
            var store = fields
            switch field {
            case .sheetRun(0): break
            case .sheetBend, .sheetRun:
                if originalField != field { store.formulas[field] = originalField.flatMap { fields.formulas[$0] } }
            default: break
            }
            let retained = store.formula(for: text, field: field)
            let display = kind == .angle ? Dimensions.formatAngle(saved * .pi / 180)
                : Dimensions.format(saved, unit: kind == .length ? unit : .mm)
            if retained == nil, text == display { return saved }
            let result = try store.evaluate(text, field: field, kind: kind, unit: unit)
            if let retained { expressions.append(.init(field: field, formula: retained)) }
            else if result.usesParameters {
                expressions.append(.init(field: field, formula: try ParameterFormula(text, unit: unit)))
            }
            return kind == .angle ? result.value * (180 / .pi) : result.value
        }
        let w = try read(width, .sheetWidth, .length, original?.width ?? 60)
        let r = try read(radius, .sheetRadius, .length, original?.insideRadius ?? 2)
        let k = try read(kFactor, .sheetKFactor, .number, original?.kFactor ?? 0.42)
        var runs = [try read(firstRun, .sheetRun(0), .length, original?.runs.first ?? 20)]
        var angles = [Double]()
        for (i, bend) in bends.enumerated() {
            angles.append(try read(bend.angle, .sheetBend(i), .angle, bend.degrees,
                                   originalField: bend.savedIndex.map { .sheetBend($0) }))
            runs.append(try read(bend.run, .sheetRun(i + 1), .length, bend.length,
                                 originalField: bend.savedIndex.map { .sheetRun($0 + 1) }))
        }
        return (try SheetMetalParameters(width: w, thickness: thickness, insideRadius: r, kFactor: k,
                                         runs: runs, bendDegrees: angles, flat: flat), expressions)
    }
}

struct SheetMetalEditor: View {
    @Binding var draft: SheetMetalDraft
    let unit: LengthUnit
    let sheet: SheetMetalParameters?
    @State private var exportError: String?

    var body: some View {
        Picker("Form", selection: $draft.flat) {
            Text("Folded").tag(false)
            Text("Flat").tag(true)
        }.pickerStyle(.segmented)
        LabeledContent("Width") { entry("Width", $draft.width) }
        LabeledContent("Inside radius") { entry("Inside radius", $draft.radius) }
        LabeledContent("K-factor") { entry("K-factor", $draft.kFactor) }
        Text("Enter values or parameter names. Measure runs between tangencies. Negative angles reverse the bend.")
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
        if let sheet {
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
