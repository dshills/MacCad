import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct SheetMetalDraft: Equatable {
    struct Bend: Equatable, Identifiable {
        let id = UUID()
        var angle, run: String
        enum Method: String, CaseIterable { case factor = "K", allowance = "BA", deduction = "BD" }
        var method: Method = .factor
        var radius = "", kFactor = "", allowance = "", deduction = ""
        let degrees, length: Double
        var savedIndex: Int?
        var unfolded = false

        init(degrees: Double, length: Double, unit: LengthUnit) {
            self.degrees = degrees
            self.length = length
            angle = Dimensions.formatAngle(degrees * .pi / 180)
            run = Dimensions.format(length, unit: unit)
        }
    }

    struct Punch: Equatable, Identifiable {
        let source: SheetMetalParameters.Punch
        var id: CADID { source.id }
        var run: Int
        var alongFrom: SheetMetalParameters.Punch.AlongReference
        var acrossFrom: SheetMetalParameters.Punch.AcrossReference
        var along, across, diameter, span, windowLength, windowWidth: String
        // Window width and neck width share a saved field, but have distinct defaults and formulas.
        private var alternateWidth: String
        var kind: SheetMetalParameters.Punch.Kind {
            didSet {
                if (kind == .keyhole) != (oldValue == .keyhole) {
                    swap(&windowWidth, &alternateWidth)
                }
            }
        }
        var skipped: Set<Int>
        var columns: Int {
            didSet {
                guard !circular else { return }
                // Preserve the same physical cells as column counts change.
                skipped = Set(skipped.compactMap { position in
                    let column = (position - 1) % oldValue
                    return column < columns ? (position - 1) / oldValue * columns + column + 1 : nil
                })
            }
        }
        var rows: Int {
            didSet { if !circular { skipped = skipped.filter { $0 <= count } } }
        }
        var alongPitch, acrossPitch, rowOffset, gridAngle: String
        var circular, rotateCopies: Bool
        var instances: Int {
            didSet { if circular { skipped = skipped.filter { $0 <= count } } }
        }
        var centerAlong, centerAcross, sweep, rotation: String
        var count: Int { circular ? instances : columns * rows }
        var patternLabel: String {
            if circular { return "Ring \(instances)" }
            return count == 1 ? "Repeat…" : "\(columns) × \(rows)"
        }

        init(_ source: SheetMetalParameters.Punch, unit: LengthUnit) {
            func fmt(_ v: Double) -> String { Dimensions.format(v, unit: unit) }
            self.source = source; run = source.run; alongFrom = source.alongReference; acrossFrom = source.acrossReference
            along = fmt(source.along); across = fmt(source.across); diameter = fmt(source.diameter)
            kind = source.kind; skipped = Set(source.skippedPositions)
            circular = source.ring != nil; rotateCopies = source.ring?.rotateCopies == true
            rotation = Dimensions.formatAngle(source.rotation); instances = source.ring?.count ?? 4
            sweep = Dimensions.formatAngle((source.ring?.sweep ?? 360) * .pi / 180)
            centerAlong = source.ring.map { fmt($0.centerAlong) } ?? ""
            centerAcross = source.ring.map { fmt($0.centerAcross) } ?? ""
            columns = source.grid?.columns ?? 1; rows = source.grid?.rows ?? 1
            gridAngle = Dimensions.formatAngle((source.grid?.angle ?? 0) * .pi / 180)
            rowOffset = source.grid?.rowOffset.map(fmt) ?? ""
            let spacing = source.diameter == 0 ? 1 : source.diameter
            alongPitch = fmt(source.grid?.alongPitch ?? 2 * (source.halfSpan.x + spacing))
            acrossPitch = fmt(source.grid?.acrossPitch ?? 2 * (source.halfSpan.y + spacing))
            windowLength = fmt(source.windowLength ?? source.diameter * 3)
            windowWidth = fmt(source.windowWidth ?? source.diameter * 2)
            alternateWidth = fmt(source.kind == .keyhole ? source.diameter * 2 : source.diameter / 2)
            span = fmt(source.centerDistance ?? source.diameter)
        }
    }

    var punches: [Punch]
    private let original: SheetMetalParameters?
    var width, radius, kFactor, firstRun: String
    var flat: Bool
    var runBasis: SheetMetalParameters.RunBasis
    var bends: [Bend]
    var tray: Bool
    var flanges: [SheetMetalParameters.Flange]
    var flangeInputs: [Field: String] = [:]
    var unfoldedEdges = Set<SheetMetalParameters.Edge>()

    init(_ source: SheetMetalParameters? = nil, unit: LengthUnit = .mm) {
        tray = source?.flanges != nil
        unfoldedEdges = Set(source?.unfoldedEdges ?? [])
        flanges = source?.flanges ?? SheetMetalParameters.Edge.allCases.map { .init(edge: $0, height: 16, relief: 1.5) }
        original = source
        punches = (source?.punchSeeds ?? []).map { Punch($0, unit: unit) }
        func text(_ length: Double) -> String { Dimensions.format(length, unit: unit) }
        width = text(source?.width ?? 60)
        radius = text(source?.insideRadius ?? 2)
        kFactor = Dimensions.format(source?.kFactor ?? 0.42, unit: .mm)
        flat = source?.flat ?? false
        runBasis = source?.runBasis ?? .tangent
        let runs = source?.runDimensions ?? [20, 50, 20]
        firstRun = text(runs[0])
        bends = zip(source?.bendDegrees ?? [90, 90], runs.dropFirst()).enumerated().map { index, pair in
            var bend = Bend(degrees: pair.0, length: pair.1, unit: unit)
            if let radius = source?.bendRadii[index] { bend.radius = text(radius) }
            if let factor = source?.bendKFactors[index] { bend.kFactor = Dimensions.format(factor, unit: .mm) }
            if let allowance = source?.bendAllowances[index] { bend.method = .allowance; bend.allowance = text(allowance) }
            if let deduction = source?.bendDeductions[index] { bend.method = .deduction; bend.deduction = text(deduction) }
            bend.savedIndex = index
            bend.unfolded = source?.unfoldedBends.contains(index + 1) ?? false
            return bend
        }
    }

    func canRemoveBend(_ id: UUID) -> Bool {
        guard let index = bends.firstIndex(where: { $0.id == id }) else { return false }
        return !punches.contains { $0.run == index + 2 }
    }

    mutating func removeBend(_ id: UUID) {
        guard canRemoveBend(id), let index = bends.firstIndex(where: { $0.id == id }) else { return }
        bends.remove(at: index)
        for i in punches.indices where punches[i].run > index + 2 { punches[i].run -= 1 }
    }

    typealias Field = ModelInputError.Field

    mutating func restore(_ expressions: [FeatureExpression]) {
        func setPunch(_ id: CADID, _ key: WritableKeyPath<Punch, String>, _ text: String) {
            if let i = punches.firstIndex(where: { $0.id == id }) { punches[i][keyPath: key] = text }
        }
        for expression in expressions {
            let text = expression.formula.localized()
            switch expression.field {
            case .punchAlongPitch(let id): setPunch(id, \.alongPitch, text)
            case .punchRotation(let id): setPunch(id, \.rotation, text)
            case .punchSweep(let id): setPunch(id, \.sweep, text)
            case .punchCenterAlong(let id): setPunch(id, \.centerAlong, text)
            case .punchCenterAcross(let id): setPunch(id, \.centerAcross, text)
            case .punchGridAngle(let id): setPunch(id, \.gridAngle, text)
            case .punchRowOffset(let id): setPunch(id, \.rowOffset, text)
            case .punchAcrossPitch(let id): setPunch(id, \.acrossPitch, text)
            case .punchAlong(let id): setPunch(id, \.along, text)
            case .punchAcross(let id): setPunch(id, \.across, text)
            case .punchLength(let id): setPunch(id, \.windowLength, text)
            case .punchWidth(let id): setPunch(id, \.windowWidth, text)
            case .punchSpan(let id): setPunch(id, \.span, text)
            case .punchDiameter(let id): setPunch(id, \.diameter, text)
            case .flange: flangeInputs[expression.field] = text
            case .sheetWidth: width = text; case .sheetRadius: radius = text
            case .sheetKFactor: kFactor = text; case .sheetRun(0): firstRun = text
            case .sheetRun(let i) where i > 0 && i <= bends.count: bends[i - 1].run = text
            case .sheetBendKFactor(let i) where bends.indices.contains(i): bends[i].kFactor = text
            case .sheetBendDeduction(let i) where bends.indices.contains(i): bends[i].deduction = text
            case .sheetBendAllowance(let i) where bends.indices.contains(i): bends[i].allowance = text
            case .sheetBendRadius(let i) where bends.indices.contains(i): bends[i].radius = text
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
            case .sheetBend, .sheetBendRadius, .sheetBendKFactor, .sheetBendAllowance, .sheetBendDeduction, .sheetRun:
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
        func optionalBend(_ active: Bool, _ text: String, _ field: (Int) -> Field, _ kind: ParameterKind,
                          savedIndex: Int?, saved: [Double?]?, fallback: Double, at i: Int) throws -> Double? {
            guard active, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let prior = savedIndex.flatMap { saved?[$0] } ?? fallback
            return try read(text, field(i), kind, prior, originalField: savedIndex.map(field))
        }
        var runs = [try read(firstRun, .sheetRun(0), .length, original?.runDimensions.first ?? 20)]
        var angles = [Double](), radii = [Double?](), factors = [Double?](), allowances = [Double?](), deductions = [Double?]()
        for (i, bend) in (tray ? [] : bends).enumerated() {
            radii.append(try optionalBend(true, bend.radius, Field.sheetBendRadius, .length,
                                          savedIndex: bend.savedIndex, saved: original?.bendRadii, fallback: r, at: i))
            factors.append(try optionalBend(bend.method == .factor, bend.kFactor, Field.sheetBendKFactor, .number,
                                            savedIndex: bend.savedIndex, saved: original?.bendKFactors, fallback: k, at: i))
            allowances.append(try optionalBend(bend.method == .allowance, bend.allowance, Field.sheetBendAllowance, .length,
                                               savedIndex: bend.savedIndex, saved: original?.bendAllowances, fallback: 0, at: i))
            deductions.append(try optionalBend(bend.method == .deduction, bend.deduction, Field.sheetBendDeduction, .length,
                                               savedIndex: bend.savedIndex, saved: original?.bendDeductions, fallback: 0, at: i))
            angles.append(try read(bend.angle, .sheetBend(i), .angle, bend.degrees, originalField: bend.savedIndex.map { .sheetBend($0) }))
            runs.append(try read(bend.run, .sheetRun(i + 1), .length, bend.length, originalField: bend.savedIndex.map { .sheetRun($0 + 1) }))
        }
        let cuts = try punches.map { p in
            let ring: SheetMetalParameters.Punch.Ring? = !p.circular ? nil : try .init(
                count: p.instances,
                centerAlong: read(p.centerAlong, .punchCenterAlong(p.id), .length, p.source.ring?.centerAlong ?? 0),
                centerAcross: read(p.centerAcross, .punchCenterAcross(p.id), .length, p.source.ring?.centerAcross ?? 0),
                sweepDegrees: read(p.sweep, .punchSweep(p.id), .angle, p.source.ring?.sweep ?? 360),
                rotateCopies: p.rotateCopies && p.kind != .round)
            let grid: SheetMetalParameters.Punch.Grid? = p.circular || p.count == 1 ? nil : try .init(
                columns: p.columns, rows: p.rows,
                alongPitch: p.columns > 1 ? read(p.alongPitch, .punchAlongPitch(p.id), .length, p.source.grid?.alongPitch ?? 0) : nil,
                acrossPitch: p.rows > 1 ? read(p.acrossPitch, .punchAcrossPitch(p.id), .length, p.source.grid?.acrossPitch ?? 0) : nil,
                rowOffset: p.rows > 1 && !p.rowOffset.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? read(p.rowOffset, .punchRowOffset(p.id), .length, p.source.grid?.rowOffset ?? 0) : nil,
                angleDegrees: read(p.gridAngle, .punchGridAngle(p.id), .angle, p.source.grid?.angle ?? 0))
            return try SheetMetalParameters.Punch(id: p.id, run: p.run,
                along: p.kind.isEndNotch ? 0 : read(p.along, .punchAlong(p.id), .length, p.source.along),
                across: p.kind == .cornerClip || (p.kind.isNotch && !p.kind.isEndNotch) ? 0 : read(p.across, .punchAcross(p.id), .length, p.source.across),
                diameter: p.kind.usesDiamond ? 0 : read(p.diameter, .punchDiameter(p.id), .length, p.source.diameter), kind: p.kind,
                centerDistance: p.kind == .slotAlong || p.kind == .slotAcross || p.kind == .keyhole
                    ? read(p.span, .punchSpan(p.id), .length, p.source.centerDistance ?? p.source.diameter) : nil,
                windowLength: p.kind == .window || p.kind.isNotch
                    ? read(p.windowLength, .punchLength(p.id), .length, p.source.windowLength ?? p.source.diameter * 3) : nil,
                windowWidth: p.kind == .window || p.kind.isNotch || p.kind == .keyhole
                    ? read(p.windowWidth, .punchWidth(p.id), .length, p.source.windowWidth ?? p.source.diameter * (p.kind == .keyhole ? 0.5 : 2)) : nil, grid: grid, ring: ring,
                rotationDegrees: p.kind == .round || p.kind.isNotch ? 0 : read(p.rotation, .punchRotation(p.id), .angle, p.source.degrees),
                skippedPositions: Array(p.skipped), alongFrom: p.alongFrom, acrossFrom: p.acrossFrom)
        }
        let sides = try (tray ? flanges : []).map { side in
            try side.resolving { key, prior in
                let field = Field.flange(side.edge, key)
                guard let text = flangeInputs[field] else { return prior }
                return try read(text, field, key.kind, prior)
            }
        }
        return (try SheetMetalParameters(width: w, thickness: thickness, insideRadius: r, kFactor: k,
                                         runs: runs, bendDegrees: angles, flat: flat, punches: cuts, bendRadii: radii,
                                         bendKFactors: factors, bendAllowances: allowances, bendDeductions: deductions, runBasis: tray ? .tangent : runBasis,
                                         flanges: tray ? sides : nil,
                                         unfoldedBends: tray ? [] : bends.indices.filter { bends[$0].unfolded }.map { $0 + 1 },
                                         unfoldedEdges: sides.map(\.edge).filter(unfoldedEdges.contains)), expressions)
    }
}

private struct PunchReferences: View {
    @Binding var punch: SheetMetalDraft.Punch
    private var reference: String {
        switch punch.alongFrom {
        case .start: "Start"
        case .end: "End"
        case .outsideStart: "Outer start"
        case .outsideEnd: "Outer end"
        }
    }

    var body: some View {
        Menu("\(reference) · \(punch.acrossFrom == .near ? "Near" : "Far")") {
            Picker("Along from", selection: $punch.alongFrom) {
                Text("Start tangent").tag(SheetMetalParameters.Punch.AlongReference.start)
                Text("End tangent").tag(SheetMetalParameters.Punch.AlongReference.end)
                Text("Outside start corner").tag(SheetMetalParameters.Punch.AlongReference.outsideStart)
                Text("Outside end corner").tag(SheetMetalParameters.Punch.AlongReference.outsideEnd)
            }.pickerStyle(.inline)
            Divider()
            Picker("Across from", selection: $punch.acrossFrom) {
                Text("Near edge (Y = 0)").tag(SheetMetalParameters.Punch.AcrossReference.near)
                Text("Far edge (Y = width)").tag(SheetMetalParameters.Punch.AcrossReference.far)
            }.pickerStyle(.inline)
        }.frame(width: 148)
            .help("Change the reference edges for this opening and its ring center. Entered dimensions stay the same.")
    }
}

private struct PunchOmissions: View {
    @Binding var punch: SheetMetalDraft.Punch
    @State private var showing = false

    var body: some View {
        Button("Skip Positions (\(punch.skipped.count))…") { showing = true }
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Choose positions to leave solid").font(.headline)
                    Text(punch.circular ? "Count from 1 in the sweep direction." : "Count along each row, starting at 1.")
                        .foregroundStyle(.secondary)
                    let width = punch.circular || punch.columns > 10 ? 8 : punch.columns
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34)), count: width)) {
                            ForEach(1...punch.count, id: \.self) { position in
                                let omitted = punch.skipped.contains(position)
                                Toggle(isOn: .contains(position, in: $punch.skipped)) {
                                    Text("\(position)").monospacedDigit().strikethrough(omitted).frame(width: 24)
                                }
                                .toggleStyle(.button).disabled(position == 1)
                                .accessibilityLabel("Skip position \(position)")
                                .help(position == 1 ? "The first punch defines the pattern." :
                                    (omitted ? "Restore opening \(position)" : "Leave position \(position) solid"))
                            }
                        }
                    }
                    .frame(width: max(290, CGFloat(width) * 43),
                           height: min(258, CGFloat((punch.count + width - 1) / width) * 33))
                    HStack {
                        Button("Restore All") { punch.skipped.removeAll() }.disabled(punch.skipped.isEmpty)
                        Spacer()
                        Button("Done") { showing = false }
                    }
                }.padding()
            }
    }
}

struct SheetMetalEditor: View {
    @Binding var draft: SheetMetalDraft
    let unit: LengthUnit
    let resolution: Result<SheetMetalParameters, Error>
    private var sheet: SheetMetalParameters? { try? resolution.get() }
    @State private var exportError: String?
    @State private var showsTable = false
    @State private var showsPunches = false
    @State private var patternID: CADID?
    private var openingCount: Int { draft.punches.reduce(0) { $0 + $1.count - $1.skipped.count } }
    private var totalOpenings: Int {
        guard draft.tray else { return openingCount }
        return draft.flanges.reduce(openingCount) { $0 + ($1.holes?.count ?? 0) + ($1.windows?.count ?? 0) }
    }
    @State private var showsFlanges = false
    @State private var showsLayout = false
    @State private var showsNest = false
    @State private var nestOptions = SheetNestOptions()

    private static let punchKinds: [(SheetMetalParameters.Punch.Kind, String)] = [
        (.slotAlong, "Slot along"), (.slotAcross, "Slot across"), (.keyhole, "Keyhole"), (.window, "Window"),
        (.hexagon, "Hexagon"), (.notch, "Edge notch"), (.vNotch, "V-notch"), (.endNotch, "End notch"),
        (.endVNotch, "End V-notch"), (.cornerClip, "Corner clip")
    ]

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func placeholderCell(_ text: String = "—") -> some View {
        Text(text).frame(maxWidth: .infinity).foregroundStyle(.secondary)
    }

    private func sheetEntry(_ title: String, _ text: Binding<String>, help: String) -> some View {
        TextField(title, text: text, prompt: Text("Sheet"))
            .labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 130).help(help)
    }

    var body: some View {
        Picker("Stock", selection: $draft.tray) { Text("Strip").tag(false); Text("Edge Flanges").tag(true) }
            .pickerStyle(.segmented)
            .disabled(!draft.tray && draft.punches.contains { $0.run != 1 || $0.kind != .round })
            .help("Edge Flanges accepts round base punches on the first run.")
        Picker("Form", selection: $draft.flat) {
            Text(openCount > 0 ? "Staged" : "Folded").tag(false)
            Text("Flat").tag(true)
        }.pickerStyle(.segmented)
        if draft.tray || !draft.bends.isEmpty { unfoldMenu }
        HStack {
            if draft.tray {
                Button("Edges (\(draft.flanges.count))…", systemImage: "square.dashed") { showsFlanges = true }
                    .popover(isPresented: $showsFlanges, arrowEdge: .leading) {
                        FlangeEditor(flanges: $draft.flanges, inputs: $draft.flangeInputs, unfolded: $draft.unfoldedEdges, unit: unit, sheet: sheet)
                    }
            } else if !draft.bends.isEmpty {
                Button("Bend Table…", systemImage: "tablecells") { showsTable = true }
                    .disabled(sheet == nil)
                    .popover(isPresented: $showsTable, arrowEdge: .leading) { if let sheet { bendTable(sheet) } }
            }
            Button("Punches (\(openingCount))…", systemImage: "circle.dashed") { showsPunches = true }
                .popover(isPresented: $showsPunches, arrowEdge: .leading) { punchEditor }
        }
        Button("Blank Layout…", systemImage: "rectangle.dashed") { showsLayout = true }
            .disabled(sheet == nil)
            .popover(isPresented: $showsLayout, arrowEdge: .leading) {
                if let sheet {
                    SheetBlankLayout(sheet: sheet, unit: unit) { includeBends in
                        showsLayout = false; save("Sheet Metal", extension: "svg") { sheet.flatSVG(includeBends: includeBends) }
                    } exportPunches: {
                        showsLayout = false; save("Sheet Metal Punches", extension: "csv") { sheet.punchCSV() }
                    }
                }
            }
        Button("Nest Blanks…", systemImage: "rectangle.split.3x3") { showsNest = true }
            .disabled(sheet == nil)
            .popover(isPresented: $showsNest, arrowEdge: .leading) {
                if let sheet {
                    SheetNestView(sheet: sheet, options: $nestOptions) { nest, bends in
                        showsNest = false; save("Nested Blanks", extension: "dxf") { try nest.dxf(includeBends: bends) }
                    }
                }
            }
        LabeledContent("Width") { entry("Width", $draft.width) }
        LabeledContent("Inside radius") { entry("Inside radius", $draft.radius) }
        LabeledContent("K-factor") { entry("K-factor", $draft.kFactor) }
        if draft.tray {
            LabeledContent("Base length") { entry("Base length", $draft.firstRun) }
            caption("Measure the base between tangencies. Use Edges for the walls and their holes. Punches cut the base.")
            if let sheet {
                Button("Export Bend CSV…") { save("Sheet Metal Bends", extension: "csv") { sheet.bendCSV() } }
            }
        } else { stripEditor }
        if let sheet {
            LabeledContent("Flat blank", value: "\(unit.formatEditableLength(sheet.flatLength)) × \(unit.formatEditableLength(sheet.blankWidth))").monospacedDigit()
            let centers = sheet.bendCenters.map { unit.formatEditableLength($0) }
            if !centers.isEmpty, centers.count <= 3 {
                caption("Bend centers from start · " + centers.joined(separator: ", "))
            }
            Menu("Export Flat DXF…") {
                Button("Outline Only…") { export(sheet, bends: false) }
                Button("Outline and Bend Lines…") { export(sheet, bends: true) }
            }.help("Export this sheet blank in millimeters, before downstream operations.")
        }
        if let exportError { Text(exportError).foregroundStyle(.red) }
    }

    @ViewBuilder private var stripEditor: some View {
        Picker("Measure runs", selection: $draft.runBasis) {
            Text("Tangent").tag(SheetMetalParameters.RunBasis.tangent)
            Text("Outside").tag(SheetMetalParameters.RunBasis.outside)
        }.pickerStyle(.segmented).help("Switching changes how entered lengths and formulas are interpreted.")
        caption(draft.runBasis == .outside
                ? "Measure legs to the outside corners. Choose punch references in Punches…"
                : "Measure straight runs between bend tangencies.")
        caption("Use ±180° for an open hem or turn farther, up to ±359°, for a curl. Keep the return leg short enough to clear the sheet. Outside legs reach the nose of the bend.")
        caption("Choose K, bend allowance (BA) or bend deduction (BD). A blank value uses the sheet K-factor.")
        LabeledContent(draft.runBasis == .outside ? "First leg" : "First run") { entry("First run", $draft.firstRun) }
        if !draft.bends.isEmpty {
            HStack(spacing: 4) {
                Text("Bend (°)").frame(maxWidth: .infinity); Text("Radius").frame(maxWidth: .infinity)
                Text("Use").frame(width: 58); Text("Value").frame(maxWidth: .infinity)
                Text(draft.runBasis == .outside ? "Next leg" : "Next run").frame(maxWidth: .infinity)
                Spacer().frame(width: 24)
            }.font(.caption)
        }
        ForEach($draft.bends) { $bend in
            HStack(spacing: 4) {
                entry("Bend angle", $bend.angle)
                sheetEntry("Bend radius", $bend.radius,
                           help: bend.radius.isEmpty ? "Use the sheet radius or enter a radius for this bend." : "Inside radius: \(bend.radius)")
                CasePicker("Bend calculation", selection: $bend.method, label: \.rawValue)
                    .labelsHidden().controlSize(.small).frame(width: 58)
                switch bend.method {
                case .factor: sheetEntry("Bend K-factor", $bend.kFactor, help: "Override the sheet K-factor with a number from 0 to 1.")
                case .allowance: sheetEntry("Bend allowance", $bend.allowance, help: "Enter the developed length between bend tangencies.")
                case .deduction: sheetEntry("Bend deduction", $bend.deduction, help: "Enter the sum of the two outside leg lengths minus the flat length.")
                }
                entry("Next straight run", $bend.run)
                Button("Remove bend", systemImage: "minus.circle") { draft.removeBend(bend.id) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!draft.canRemoveBend(bend.id))
                    .help(draft.canRemoveBend(bend.id) ? "Remove bend and next run" : "Move or remove punches on the next run first.")
            }
        }
        Button("Add Bend", systemImage: "plus") { draft.bends.append(.init(degrees: 90, length: 20, unit: unit)) }
            .disabled(draft.bends.count >= SheetMetalParameters.maxBends)
    }

    private var openCount: Int {
        draft.tray ? draft.unfoldedEdges.count : draft.bends.filter(\.unfolded).count
    }

    private var unfoldMenu: some View {
        HStack {
            Menu {
                if draft.tray {
                    ForEach(draft.flanges) { side in
                        Toggle(side.edge.rawValue.capitalized, isOn: .contains(side.edge, in: $draft.unfoldedEdges))
                    }
                } else {
                    ForEach($draft.bends) { $bend in
                        let position = draft.bends.firstIndex { $0.id == bend.id } ?? 0
                        Toggle("Bend \(position + 1)   ·   \(bend.angle)", isOn: $bend.unfolded)
                    }
                }
            } label: {
                Label(openCount == 0 ? "Unfold…" : "\(openCount) unfolded", systemImage: "rectangle.expand.vertical")
            }
            .help("Open individual bends while keeping the base or first run fixed. Flat always shows the full blank.")
            if openCount > 0 {
                Button("Refold All") {
                    if draft.tray { draft.unfoldedEdges.removeAll() }
                    else { for i in draft.bends.indices { draft.bends[i].unfolded = false } }
                }
            }
        }.disabled(draft.flat)
    }

    private var punchHelp: String {
        let kinds = Set(draft.punches.map(\.kind))
        var tips: [String] = []
        if kinds.contains(.keyhole) {
            tips.append("For keyholes, Along and Across locate the head center. Diameter sizes the head, Span measures between centers and Width sets the neck. Turn 0° points along the run, 90° across the sheet.")
        }
        if kinds.contains(.slotAlong) || kinds.contains(.slotAcross) {
            tips.append("For slots, diameter is the width and span is the distance between end centers.")
        }
        if kinds.contains(.window) {
            tips.append("For windows, enter the corner diameter, length and width. Use zero diameter for square corners.")
        }
        if kinds.contains(.hexagon) { tips.append("For hexagons, diameter is the distance across flats.") }
        if kinds.contains(.cornerClip) {
            tips.append("For corner clips, select Start or End and Near or Far. Length runs across the sheet and Width runs along the leg.")
        }
        if kinds.contains(.notch) || kinds.contains(.vNotch) { tips.append("For edge notches, choose Near or Far under From.") }
        if kinds.contains(.endNotch) || kinds.contains(.endVNotch) { tips.append("For end notches choose the first run and Start or the last run and End.") }
        if kinds.contains(where: { $0.isNotch && $0 != .cornerClip }) { tips.append("Length follows the edge and Width sets the depth.") }
        if kinds.contains(.notch) || kinds.contains(.endNotch) { tips.append("Match the diameter to the notch length for a U-slot.") }
        if kinds.contains(where: \.isVNotch) { tips.append("For a 90° V-notch, use a depth of half the length.") }
        return tips.joined(separator: " ")
    }

    private var punchEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.tray ? "Base Punches" : "Punches and Edge Notches").font(.headline)
            Text("Choose where to measure Along and Across under From. Ring centers use the same references. Pitch and turn directions stay fixed. Enter lengths in \(unit.rawValue) or use parameter names.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            let help = punchHelp
            if !help.isEmpty {
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !draft.punches.isEmpty {
                HStack {
                    Text("#").frame(width: 22)
                    Text("Run").frame(width: 66)
                    Text("Shape").frame(width: 125)
                    Text("From").frame(width: 148)
                    ForEach(["Along", "Across", "Diameter", "Span / Length", "Width", "Turn (°)"], id: \.self) { Text($0).frame(maxWidth: .infinity) }
                    Text("Pattern").frame(width: 74)
                    Spacer().frame(width: 24)
                }.font(.caption)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack {
                            ForEach($draft.punches) { $punch in
                                HStack {
                                    let number = (draft.punches.firstIndex { $0.id == punch.id } ?? 0) + 1
                                    Text("\(number)").foregroundStyle(.secondary).frame(width: 22)
                                    Picker("Run", selection: $punch.run) {
                                        ForEach(1...(draft.tray ? 1 : draft.bends.count + 1), id: \.self) { Text("\($0)").tag($0) }
                                    }.labelsHidden().frame(width: 66)
                                    Picker("Shape", selection: $punch.kind) {
                                        Text("Round").tag(SheetMetalParameters.Punch.Kind.round)
                                        if !draft.tray {
                                            ForEach(Self.punchKinds, id: \.0) { kind, label in Text(label).tag(kind) }
                                        }
                                    }.labelsHidden().frame(width: 125)
                                    PunchReferences(punch: $punch)
                                    if punch.kind.isEndNotch {
                                        Text(punch.alongFrom == .start || punch.alongFrom == .outsideStart ? "Start edge" : "End edge")
                                    } else {
                                        entry(punch.kind == .keyhole ? "Head center along run" : "Along run", $punch.along)
                                    }
                                    if punch.kind.isNotch {
                                        if punch.kind.isEndNotch && punch.kind != .cornerClip { entry("Across sheet", $punch.across) }
                                        else { Text(punch.acrossFrom == .near ? "Near edge" : "Far edge") }
                                        if punch.kind == .cornerClip { placeholderCell("Diagonal") }
                                        else if punch.kind.isVNotch { placeholderCell("Sharp tip") }
                                        else { entry("Notch corner diameter", $punch.diameter) }
                                    } else if punch.kind == .keyhole {
                                        entry("Head center across sheet", $punch.across)
                                        entry("Head diameter", $punch.diameter).help("Diameter of the round opening for the fastener head.")
                                    } else {
                                        entry("Across sheet", $punch.across)
                                        entry(punch.kind == .hexagon ? "Across flats" : (punch.kind == .window ? "Corner diameter" : "Punch diameter"), $punch.diameter)
                                    }
                                    if punch.kind == .keyhole {
                                        entry("Center distance", $punch.span).help("Distance from the head center to the center of the rounded neck end.")
                                        entry("Neck width", $punch.windowWidth).help("Width of the narrow slot for the fastener shank.")
                                    } else if punch.kind == .window || punch.kind.isNotch {
                                        entry(punch.kind == .cornerClip ? "Across setback" : punch.kind.isNotch ? "Notch length" : "Window length", $punch.windowLength)
                                        entry(punch.kind == .cornerClip ? "Along setback" : punch.kind.isNotch ? "Notch depth" : "Window width", $punch.windowWidth)
                                    } else {
                                        if punch.kind == .round || punch.kind == .hexagon { placeholderCell() }
                                        else { entry("Distance between slot centers", $punch.span) }
                                        placeholderCell()
                                    }
                                    if punch.kind == .round || punch.kind.isNotch { placeholderCell() }
                                    else { entry("Punch rotation", $punch.rotation) }
                                    Button(punch.patternLabel) {
                                        patternID = patternID == punch.id ? nil : punch.id
                                    }.frame(width: 74).accessibilityLabel("Punch \(number) pattern")
                                    Button("Remove punch", systemImage: "minus.circle") {
                                        let id = punch.id
                                        if id == patternID { patternID = nil }
                                        draft.punches.removeAll { $0.id == id }
                                    }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 24)
                                }.id(punch.id)
                            }
                        }.padding(.vertical, 3)
                    }.frame(height: min(250, CGFloat(draft.punches.count) * 33 + 8))
                        .onChange(of: draft.punches.count) { old, new in
                            if new > old, let last = draft.punches.last { reader.scrollTo(last.id) }
                        }
                }
                if let patternID, let index = draft.punches.firstIndex(where: { $0.id == patternID }) {
                    patternEditor($draft.punches[index], number: index + 1)
                }
            }
            if case .failure(let error) = resolution {
                Text(error.localizedDescription)
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Add Punch", systemImage: "plus") { addPunch() }
                    .disabled(sheet == nil || totalOpenings >= SheetMetalParameters.maxPunches)
                Text("\(totalOpenings) of \(SheetMetalParameters.maxPunches) openings").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showsPunches = false }
            }
        }.padding(16).frame(width: 1006)
    }

    private func patternEditor(_ punch: Binding<SheetMetalDraft.Punch>, number: Int) -> some View {
        let p = punch.wrappedValue
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Punch \(number)").font(.headline)
                    Picker("Pattern", selection: Binding(get: { p.circular }, set: { circular in
                        var updated = p
                        if circular, let sheet, sheet.runs.indices.contains(p.run - 1) {
                            if p.centerAlong.isEmpty {
                                var distance = sheet.runs[p.run - 1] / 2
                                if p.alongFrom == .outsideStart && p.run > 1 {
                                    distance += sheet.bendStations[p.run - 2].outsideSetback
                                } else if p.alongFrom == .outsideEnd && p.run <= sheet.bendDegrees.count {
                                    distance += sheet.bendStations[p.run - 1].outsideSetback
                                }
                                updated.centerAlong = Dimensions.format(distance, unit: unit)
                            }
                            if p.centerAcross.isEmpty { updated.centerAcross = Dimensions.format(sheet.width / 2, unit: unit) }
                        }
                        if updated.circular != circular { updated.skipped.removeAll() }
                        updated.circular = circular
                        punch.wrappedValue = updated
                    })) {
                        Text("Grid").tag(false); Text("Ring").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 180).disabled(p.kind.isNotch && !p.circular)
                    Spacer()
                    if (2...SheetMetalParameters.maxPunches).contains(p.count) { PunchOmissions(punch: punch) }
                    Button("Single") {
                        var single = p; single.skipped.removeAll(); single.circular = false; single.columns = 1; single.rows = 1
                        punch.wrappedValue = single
                    }.disabled(p.count == 1)
                }
                if p.circular {
                    HStack {
                        caption("The first punch sets the start and radius.")
                        Spacer()
                        if p.kind != .round {
                            Toggle("Rotate copies", isOn: punch.rotateCopies)
                                .help("Turn each copy through its angle around the ring. Clear to keep all openings parallel.")
                        }
                    }
                    HStack {
                        Stepper("Positions  \(p.instances)", value: punch.instances, in: 2...SheetMetalParameters.maxPunches)
                        Spacer()
                        Text("Center along"); entry("Center along", punch.centerAlong)
                        Text("Center across"); entry("Center across", punch.centerAcross)
                    }
                    HStack {
                        Text("Sweep (°)"); entry("Punch sweep", punch.sweep).frame(width: 104)
                        caption("Use 360° for a ring. Shorter arcs include both ends. Negative angles run clockwise.")
                    }
                } else {
                    caption("Counts include the first opening. Use a signed center spacing in \(unit.rawValue) or a length parameter.")
                    HStack {
                        Stepper("Columns along run  \(p.columns)", value: punch.columns, in: 1...SheetMetalParameters.maxPunches)
                            .disabled(p.kind.isEndNotch && p.columns == 1)
                        entry("Along pitch", punch.alongPitch).disabled(p.columns == 1)
                            .help("Negative pitch places columns toward the start of the run.")
                        Spacer()
                        Stepper("Rows across  \(p.rows)", value: punch.rows, in: 1...SheetMetalParameters.maxPunches)
                            .disabled((p.kind == .cornerClip || (p.kind.isNotch && !p.kind.isEndNotch)) && p.rows == 1)
                        entry("Across pitch", punch.acrossPitch).disabled(p.rows == 1)
                            .help("Negative pitch places rows toward the Y = 0 edge.")
                    }
                    caption("A negative pitch reverses columns toward the run start or rows toward Y = 0.")
                    HStack {
                        Text("Grid angle (°)"); entry("Grid angle", punch.gridAngle).frame(width: 104)
                        caption(p.kind == .cornerClip ? "Choose a single corner under From."
                                : p.kind.isEndNotch ? "End notches use one column at zero degrees without an offset."
                                : p.kind.isNotch ? "Edge notches use one row at zero degrees."
                                : "Turn the grid around the first center. Set the punch angle separately.")
                    }
                    if p.rows > 1 {
                        HStack {
                            Text("Row offset"); entry("Row offset", punch.rowOffset).frame(width: 104)
                            caption("Shift rows 2, 4, … along the run. Use a negative value to go back or leave blank to align.")
                        }
                    }
                }
            }.padding(4)
        }
    }

    private func addPunch() {
        guard let sheet else { return }
        patternID = nil
        draft.punches.append(.init(sheet.suggestedPunch(), unit: unit))
    }

    private func bendTable(_ sheet: SheetMetalParameters) -> some View {
        let stations = sheet.bendStations
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Bend Table").font(.headline)
                Spacer()
                Text("\(unit.formatEditableLength(sheet.flatLength)) × \(unit.formatEditableLength(sheet.blankWidth))")
                    .monospacedDigit()
            }
            Text("Stations from the start of the blank (\(unit.rawValue)). Centers match the DXF bend lines.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
                    GridRow {
                        Text("#"); Text("Turn").gridColumnAlignment(.leading); Text("Angle"); Text("Radius"); Text("K")
                        Text("Start"); Text("Center"); Text("End"); Text("Allowance"); Text("Setback"); Text("Deduction")
                    }.fontWeight(.semibold)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(stations, id: \.number) { bend in
                        let fmt = { Dimensions.format($0, unit: unit) }
                        GridRow {
                            Text("\(bend.number)").foregroundStyle(.secondary)
                            Label(bend.direction, systemImage: bend.degrees > 0 ? "arrow.up" : "arrow.down")
                                .help(bend.openHemGap.map { "Open hem gap " + unit.formatEditableLength($0) } ?? bend.direction)
                            Text(Dimensions.formatAngle(bend.degrees * .pi / 180) + "°")
                            Text(fmt(bend.insideRadius)); Text(Dimensions.format(bend.kFactor, unit: .mm))
                            Text(fmt(bend.start))
                            Text(fmt(bend.center)).fontWeight(.semibold)
                                .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 3).inset(by: -2))
                            Text(fmt(bend.end)); Text(fmt(bend.allowance)); Text(fmt(bend.outsideSetback)); Text(fmt(bend.deduction))
                        }.accessibilityElement(children: .combine)
                    }
                }.monospacedDigit().textSelection(.enabled).padding(.bottom, 8)
            }.frame(height: 46 + CGFloat(stations.count) * 23)
            HStack {
                Button("Export Bend CSV…", systemImage: "square.and.arrow.up") {
                    showsTable = false
                    save("Sheet Metal Bends", extension: "csv") { sheet.bendCSV() }
                }
                Text("CSV uses mm and degrees.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { showsTable = false }
            }
        }.padding(16).frame(width: 820)
    }

    private func entry(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 130)
    }

    private func export(_ sheet: SheetMetalParameters, bends: Bool) {
        save("Sheet Metal", extension: "dxf") { try sheet.flatDXF(includeBends: bends) }
    }

    private func save(_ name: String, extension ext: String, data: @escaping () throws -> Data) {
        exportError = nil
        guard let url = MacCadSavePanel.choose(name: "\(name).\(ext)", extension: ext) else { return }
        do { try data().write(to: url, options: .atomic) }
        catch { exportError = error.localizedDescription }
    }
}

extension SheetMetalParameters {
    /// Continue the previous row if possible, otherwise try open positions on the same run.
    func suggestedPunch() -> Punch {
        let previous = cutouts.last
        let run = previous?.run ?? 1
        let length = runs[run - 1]
        let defaultDiameter = max(0.02, min(4, min(length, width) / 3))
        let diameter = previous?.diameter ?? defaultDiameter
        let gap = diameter == 0 ? defaultDiameter : diameter
        let along = previous?.along ?? length / 2
        var candidates = [Point2(along, previous.map { $0.across + 2 * gap } ?? width / 2)]
        let existing = cutouts.filter { $0.run == run }
        let rows = existing.map(\.across).sorted()
        let gaps = zip(rows, rows.dropFirst()).map { ($0 + $1) / 2 }
        let across = [0.5, 0.25, 0.75, 0.125, 0.375, 0.625, 0.875].map { $0 * width } + gaps
        for x in [along, length / 2, length / 4, length * 0.75] {
            candidates += across.map { Point2(x, $0) }
        }
        if let previous, let width = previous.windowWidth, let length = previous.windowLength {
            candidates.insert(Point2(along + length + gap, previous.across), at: 0)
            candidates.insert(Point2(along, previous.across + width + gap), at: 0)
        }
        if let previous, previous.kind == .slotAcross {
            candidates.insert(Point2(along + 2 * diameter, previous.across), at: 0)
        }
        let id = CADID()
        // Continue an existing row first. Offer a round hole if there is only a short gap.
        let preferred: Punch.Kind = previous?.kind.isNotch == true ? .round : (previous?.kind ?? .round)
        for kind in preferred == .round ? [.round] : [preferred, .round] {
            for point in candidates {
                let cut = Punch(id: id, run: run, along: point.x, across: point.y, diameter: kind == .round ? gap : diameter,
                                kind: kind, centerDistance: kind == .round ? nil : previous?.centerDistance,
                                windowLength: kind == .window ? previous?.windowLength : nil,
                                windowWidth: kind == .window || kind == .keyhole ? previous?.windowWidth : nil,
                                rotationDegrees: kind == .round ? 0 : previous?.degrees.truncatingRemainder(dividingBy: 360) ?? 0)
                if cut.fits(runLength: length, sheetWidth: width) &&
                    existing.allSatisfy({ cut.edgeGap(to: $0) >= 0.01 }) { return cut }
            }
        }
        return Punch(id: id, run: run, along: length / 2, across: width / 2, diameter: gap)
    }
}

private struct FlangeEditor: View {
    typealias Flange = SheetMetalParameters.Flange
    @Binding var flanges: [Flange]
    @Binding var inputs: [ModelInputError.Field: String]
    @Binding var unfolded: Set<SheetMetalParameters.Edge>
    let unit: LengthUnit
    let sheet: SheetMetalParameters?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Edge Flanges").font(.headline)
                Spacer()
                Text("+ Up   /   − Down   ·   \(unit.rawValue)").foregroundStyle(.secondary)
            }
            HStack {
                ForEach(SheetMetalParameters.Edge.allCases, id: \.self) { edge in
                    let selected = flanges.contains { $0.edge == edge }
                    Button {
                        if selected {
                            flanges.removeAll { $0.edge == edge }
                            unfolded.remove(edge)
                            for key in Flange.Dimension.allCases { inputs[.flange(edge, key)] = nil }
                        }
                        else { flanges.append(.init(edge: edge, height: 16, relief: 1.5)) }
                    } label: {
                        Label(edge.rawValue.capitalized, systemImage: selected ? "checkmark.square.fill" : "square")
                    }
                    .disabled(selected && flanges.count == 1)
                    .help(selected ? "Remove this wall and its openings" : "Fold this edge up")
                }
            }
            Text("Bend 1°–179° from flat. Use negative angles to fold down. Measure Height and Rise along the straight leg. Measure Along counterclockwise from the base corner. Use formulas for angle, height, reliefs, radius and K-factor. Unchecked fields follow the start relief and sheet defaults.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach($flanges) { $side in
                        let current = sheet?.flanges?.first { $0.edge == side.edge } ?? side
                        Divider()
                        HStack {
                            Text(side.edge.rawValue.capitalized).bold().frame(width: 48, alignment: .leading)
                            expression("Angle °", side, .degrees)
                            expression("Height", side, .height)
                            expression("Start relief", side, .relief)
                            Spacer()
                            Button("Hole", systemImage: "plus") {
                                let horizontal = side.edge == .front || side.edge == .back
                                let span = horizontal ? sheet?.runs.first : sheet?.width
                                let d = min(4, current.height / 3)
                                let along = side.holes?.last.map { $0.along + 2 * d } ?? (span ?? 20) / 2
                                side.holes = (side.holes ?? []) + [.init(along: along, rise: current.height / 2, diameter: d)]
                            }.disabled(sheet == nil || (sheet?.punchCount ?? 0) >= SheetMetalParameters.maxPunches)
                        }
                        HStack(spacing: 14) {
                            expression("End relief", side, .endRelief, $side.endRelief, fallback: current.relief)
                            expression("Radius", side, .insideRadius, $side.insideRadius, fallback: sheet?.insideRadius ?? 2)
                            expression("K-factor", side, .kFactor, $side.kFactor, fallback: sheet?.kFactor ?? 0.42)
                        }.padding(.leading, 12)
                        windowEditor($side, current: current)
                        ForEach((side.holes ?? []).indices, id: \.self) { index in
                            HStack {
                                field("Along", coordinate($side, index, \.along))
                                field("Rise", coordinate($side, index, \.rise))
                                field("Ø", coordinate($side, index, \.diameter))
                                Spacer()
                                Button("Remove hole", systemImage: "minus.circle") {
                                    side.holes?.remove(at: index)
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }.padding(.leading, 12)
                        }
                    }
                }.padding(.trailing, 8)
            }.frame(height: 340)
            HStack {
                if sheet == nil { Text("Check the dimensions in the inspector.").foregroundStyle(.orange) }
                Spacer()
                Button("Done") { dismiss() }
            }
        }.padding(16).frame(width: 617)
    }

    private func windowEditor(_ binding: Binding<Flange>, current: Flange) -> some View {
        let side = binding.wrappedValue
        func coordinate(_ i: Int, _ key: WritableKeyPath<Flange.Window, Double>) -> Binding<Double> {
            .map(binding, get: { $0.windows?.indices.contains(i) == true ? $0.windows?[i][keyPath: key] ?? 0 : 0 },
                 set: { if $0.windows?.indices.contains(i) == true { $0.windows?[i][keyPath: key] = $1 } })
        }
        return VStack(alignment: .leading, spacing: 6) {
            Button("Bend Window", systemImage: "rectangle.split.2x1") {
                guard let sheet else { return }
                let horizontal = current.edge == .front || current.edge == .back
                let span = (horizontal ? sheet.runs[0] : sheet.width) - current.relief - current.trailingRelief
                let width = min(16, span / 3)
                let center = side.windows?.last.map { $0.along + $0.width / 2 + width / 2 + 2 } ?? (current.relief + span / 2)
                let base = min(6, (horizontal ? sheet.width : sheet.runs[0]) / 3)
                let window = Flange.Window(along: center, width: width, baseDepth: base, rise: min(8, current.height / 2))
                binding.wrappedValue.windows = (side.windows ?? []) + [window]
            }.disabled(sheet == nil || (sheet?.punchCount ?? 0) >= SheetMetalParameters.maxPunches)
                .help("Cut across the curved bend. Base and Rise extend onto each straight face from its tangent.")
            ForEach((side.windows ?? []).indices, id: \.self) { index in
                HStack {
                    field("Along", coordinate(index, \.along))
                    field("Width", coordinate(index, \.width))
                    field("Base", coordinate(index, \.baseDepth))
                    field("Rise", coordinate(index, \.rise))
                    Spacer()
                    Button("Remove bend window", systemImage: "minus.circle") {
                        guard var list = binding.wrappedValue.windows, list.indices.contains(index) else { return }
                        list.remove(at: index)
                        binding.wrappedValue.windows = list.isEmpty ? nil : list
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }.padding(.leading, 12)
    }

    private func coordinate(_ side: Binding<Flange>, _ i: Int, _ key: WritableKeyPath<Flange.Hole, Double>) -> Binding<Double> {
        .map(side, get: { $0.holes?.indices.contains(i) == true ? $0.holes?[i][keyPath: key] ?? 0 : 0 },
             set: { if $0.holes?.indices.contains(i) == true { $0.holes?[i][keyPath: key] = $1 } })
    }

    private func expression(_ label: String, _ side: Flange, _ key: Flange.Dimension,
                            _ override: Binding<Double?>? = nil, fallback: Double = 0) -> some View {
        let id = ModelInputError.Field.flange(side.edge, key)
        let value = side.value(key) ?? fallback
        let formatted = key == .degrees ? Dimensions.formatAngle(value * .pi / 180)
            : Dimensions.format(value, unit: key.kind == .length ? unit : .mm)
        let text = Binding<String>(get: { inputs[id] ?? formatted }, set: { inputs[id] = $0 })
        return HStack(spacing: 4) {
            if let override {
                Toggle(label, isOn: Binding(get: { override.wrappedValue != nil }, set: { enabled in
                    inputs[id] = nil
                    override.wrappedValue = enabled ? fallback : nil
                })).labelsHidden().accessibilityLabel("Override " + label)
            }
            Text(label).font(.caption)
            TextField(label, text: text).labelsHidden().multilineTextAlignment(.trailing).frame(width: 78)
                .disabled(side.value(key) == nil).help(text.wrappedValue)
        }
    }

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption)
            TextField(label, value: .scaled(value, by: unit.multiplier), format: .number.precision(.fractionLength(0...6)))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 66)
        }
    }
}
