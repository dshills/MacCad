import SwiftUI
import MacCadCore
import MacCadSketch

private func workshopNumber(_ value: Double?) -> String {
    guard let value else { return "" }
    return value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
}

private func workshopValue(_ text: String) throws -> Double? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), value.isFinite else {
        throw SketchError.invalid("Enter a number without thousands separators, or leave the field empty.")
    }
    return value
}

private struct WorkshopSize {
    var x = "", y = "", z = ""
    init(_ size: SIMD3<Double>?) {
        x = workshopNumber(size?.x); y = workshopNumber(size?.y); z = workshopNumber(size?.z)
    }

    func parsed() throws -> SIMD3<Double>? {
        if x.isEmpty && y.isEmpty && z.isEmpty { return nil }
        guard let a = try workshopValue(x), let b = try workshopValue(y), let c = try workshopValue(z) else {
            throw SketchError.invalid("Complete all three dimensions or clear them together.")
        }
        return SIMD3(a,b,c)
    }
}

private struct SupplyDraft: Identifiable {
    let id = UUID()
    var code: String, count: String, box: WorkshopSize
    init(_ item: WorkshopProfile.Supply = .init(code: "", quantity: 1)) {
        code = item.code; count = String(item.quantity); box = WorkshopSize(item.sizeMM)
    }
    func parsed() throws -> WorkshopProfile.Supply {
        guard let quantity = Int(count) else { throw SketchError.invalid("Enter a whole quantity for \(code).") }
        return try .init(code: code, quantity: quantity, sizeMM: box.parsed())
    }
}

private struct WorkshopDraft {
    var title: String, mass: String, price: String, precision: String, requires: String
    var envelope: WorkshopSize
    var printing: Bool
    var attach = false
    var name = "", tools = "", materials = "", accuracy = "", flow = "", kerf = ""
    var bed = WorkshopSize(nil)
    var matchMaterials = false, matchBuy = false, matchCut = false
    var hardware = [SupplyDraft](), stock = [SupplyDraft]()

    init(_ brief: WorkshopBrief?) {
        title = brief?.title ?? "New project"
        mass = workshopNumber(brief?.maxMassGrams); price = workshopNumber(brief?.budgetUSD)
        precision = workshopNumber(brief?.toleranceMM); envelope = WorkshopSize(brief?.envelopeMM)
        requires = brief?.requiredTools.joined(separator: "\n") ?? ""
        printing = brief?.printMadeParts ?? false
        load(brief?.profile ?? WorkshopProfile(name: "Home shop"))
        attach = brief?.profile != nil
    }

    mutating func load(_ profile: WorkshopProfile) {
        attach = true; name = profile.name
        tools = profile.tools.joined(separator: "\n"); materials = profile.materials?.joined(separator: "\n") ?? ""
        accuracy = workshopNumber(profile.toleranceMM); flow = workshopNumber(profile.flowMM3S)
        bed = WorkshopSize(profile.printerMM); kerf = workshopNumber(profile.kerfMM)
        matchMaterials = profile.materials != nil; matchBuy = profile.hardware != nil; matchCut = profile.stock != nil
        hardware = (profile.hardware ?? []).map(SupplyDraft.init); stock = (profile.stock ?? []).map(SupplyDraft.init)
    }

    func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func profile() throws -> WorkshopProfile {
        var p = WorkshopProfile(name: name)
        p.tools = lines(tools); p.materials = matchMaterials ? lines(materials) : nil
        p.printerMM = try bed.parsed(); p.flowMM3S = try workshopValue(flow)
        p.toleranceMM = try workshopValue(accuracy); p.kerfMM = try workshopValue(kerf) ?? 0
        if matchBuy { p.hardware = try hardware.map { try $0.parsed() } }
        if matchCut { p.stock = try stock.map { try $0.parsed() } }
        try p.validate()
        return p
    }

    func brief() throws -> WorkshopBrief {
        var result = WorkshopBrief(title: title)
        result.requiredTools = lines(requires)
        result.maxMassGrams = try workshopValue(mass)
        result.budgetUSD = try workshopValue(price)
        result.toleranceMM = try workshopValue(precision)
        result.envelopeMM = try envelope.parsed()
        result.printMadeParts = printing
        result.profile = attach ? try profile() : nil
        try result.validate()
        return result
    }
}

private extension WorkshopReport.State {
    var symbol: String {
        switch self { case .pass: "checkmark.circle.fill"; case .review: "questionmark.circle"; case .fail: "exclamationmark.triangle.fill" }
    }
    var label: String {
        switch self { case .pass: "Within limits"; case .review: "Needs review"; case .fail: "Outside limits" }
    }
    func color(_ style: WorkspaceStyle) -> Color {
        switch self { case .pass: style.valid; case .review: style.count; case .fail: style.invalid }
    }
}

private struct WorkshopTarget: Equatable {
    let revision: UInt64, evaluation: UUID, brief: WorkshopBrief
    init(_ part: PartEvaluation, _ brief: WorkshopBrief) {
        revision = part.package.manifest.revision; evaluation = part.evaluationID; self.brief = brief
    }
}

private struct WorkshopReading<Content: View>: View {
    let part: PartEvaluation
    let brief: WorkshopBrief
    @ViewBuilder let content: (WorkshopReport?) -> Content
    @State private var reading: (WorkshopTarget, WorkshopReport)?

    var body: some View {
        let target = WorkshopTarget(part, brief)
        content(reading?.0 == target ? reading?.1 : nil)
            .task(id: target, priority: .utility) {
                do {
                    try await Task.sleep(for: .milliseconds(170))
                    let report = try await MacCadMCP.runDetached { [part, brief] in WorkshopReport(part: part, brief: brief) }
                    try Task.checkCancellation()
                    reading = (target, report)
                } catch { return }
            }
    }
}

private struct WorkshopResults: View {
    @CurrentWorkspaceStyle private var style
    let report: WorkshopReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(report.state.label, systemImage: report.state.symbol)
                .font(.title2.bold()).foregroundStyle(report.state.color(style))
            HStack(spacing: 8) {
                metric("Mass", report.massGrams, "g")
                metric("Parts", report.costUSD, "USD")
                metric("Extrusion", report.printHours, "h")
            }
            Text("All active parts, including hidden ones. Extrusion uses solid volume at the stated flow. A dash means there isn’t enough data.")
                .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            let indices = [WorkshopReport.State.fail, .review, .pass].flatMap { state in
                report.checks.indices.filter { report.checks[$0].state == state }
            }
            ForEach(indices, id: \.self) { index in
                let check = report.checks[index]
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: check.state.symbol).foregroundStyle(check.state.color(style)).accessibilityLabel(check.state.label)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(check.title).font(.headline)
                        Text(check.detail).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.padding(12).background(style.window, in: RoundedRectangle(cornerRadius: 10))
            }
        }.textSelection(.enabled)
    }

    private func metric(_ name: String, _ value: Double?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(style.secondary)
            Text(value.map { $0.formatted(.number.precision(.significantDigits(1...4))) + " " + unit } ?? "—")
                .font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
            .background(style.linear.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Visible in the model inspector. The review below is tied to a revision even for metadata-only edits.
struct LiveWorkshopCheck: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var show = false
    var body: some View {
        if let brief = document.part.package.manifest.workshop {
            WorkshopReading(part: document.part, brief: brief) { report in
                if let report {
                    Button { show = true } label: {
                        Label("Workshop · \(report.state.label)", systemImage: report.state.symbol)
                            .foregroundStyle(report.state.color(style)).lineLimit(1)
                    }
                    .buttonStyle(.plain).help("Inspect workshop limits. Use Model → My Workshop to edit them.")
                    .popover(isPresented: $show) {
                        ScrollView { WorkshopResults(report: report).padding() }
                            .frame(width: 360, height: 420).drawingWindowBackground(style)
                    }
                } else { Text("Checking workshop…").foregroundStyle(.secondary) }
            }
        }
    }
}

struct WorkshopSheet: View {
    @ObservedObject private var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var draft: WorkshopDraft
    @State private var section = 0
    @State private var profiles: [WorkshopProfile] = []
    @State private var confirmSave = false
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var message: String?
    private let close: () -> Void
    private let library = WorkshopLibrary()

    init(document: SceneDocument, close: @escaping () -> Void) {
        self.document = document; self.close = close
        _draft = State(initialValue: WorkshopDraft(document.part.package.manifest.workshop))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "wrench.and.screwdriver.fill").font(.title2).foregroundStyle(style.linear)
                    .padding(10).background(style.linear.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("My Workshop").font(.title2.bold())
                    Text("Test the design against the tools and supplies on hand.").foregroundStyle(style.secondary)
                }
                Spacer()
                profileMenu
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Picker("Workshop page", selection: $section) {
                        Text("Design brief").tag(0); Text("Equipment").tag(1); Text("Inventory").tag(2)
                    }.pickerStyle(.segmented).labelsHidden().padding(16)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if section == 0 { requirements }
                            else if section == 1 { equipment }
                            else { inventory }
                        }.padding(.horizontal, 18).padding(.bottom, 16)
                    }
                }.frame(maxWidth: .infinity)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("BUILDABILITY   /   REV \(document.part.package.manifest.revision)")
                            .font(.caption.monospaced().bold()).tracking(1.5).foregroundStyle(style.secondary)
                        if let brief = try? draft.brief() {
                            WorkshopReading(part: document.part, brief: brief) { report in
                                if let report { WorkshopResults(report: report) }
                                else { ProgressView("Rechecking limits…").controlSize(.small) }
                            }
                        } else { ErrorBanner(message: draftError) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }.frame(minWidth: 330, maxWidth: .infinity).background(style.ledger)
            }
            Divider()
            HStack {
                if document.part.package.manifest.workshop != nil {
                    Button("Clear Brief", role: .destructive) { update { try document.saveWorkshop(nil); close() } }
                }
                if let error { Text(error).foregroundStyle(style.invalid) }
                else if let message { Text(message).foregroundStyle(style.valid) }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Apply Brief") { update { try document.saveWorkshop(draft.brief()); close() } }
                    .keyboardShortcut(.defaultAction).disabled((try? draft.brief()) == nil)
            }.padding(14)
        }.drawingWindowBackground(style)
            .onAppear { update {} }
            .confirmationDialog("Replace the local preset “\(draft.name)”?", isPresented: $confirmSave) {
                Button("Replace") { savePreset(true) }
            }
            .confirmationDialog("Remove “\(draft.name)” from this Mac?", isPresented: $confirmDelete) {
                Button("Remove", role: .destructive) { update { try library.remove(draft.name); message = "Removed local preset." } }
            }
    }

    private var draftError: String {
        do { _ = try draft.brief(); return "" } catch { return error.localizedDescription }
    }

    private func update(_ perform: () throws -> Void) {
        error = nil; message = nil
        do { try perform(); profiles = try library.profiles() }
        catch { self.error = error.localizedDescription }
    }

    private func savePreset(_ overwrite: Bool) {
        update { try library.save(draft.profile(), overwrite: overwrite); message = "Preset saved on this Mac." }
    }

    private var profileMenu: some View {
        let exists = profiles.contains { $0.name.lowercased() == draft.name.lowercased() }
        return Menu("Local Presets") {
            ForEach(profiles, id: \.name) { profile in
                Button(profile.name) { draft.load(profile); section = 1; message = nil; error = nil }
            }
            Divider()
            Button("Save Equipment & Inventory…") {
                if exists { confirmSave = true } else { savePreset(false) }
            }.disabled(!draft.attach)
            if exists { Button("Remove “\(draft.name)”…", role: .destructive) { confirmDelete = true } }
        }.fixedSize()
    }

    @ViewBuilder private var requirements: some View {
        field("Project goal", "What should this design do?", $draft.title)
        Text("Leave a limit blank to skip its check. Use Purchasing & Cut List for part prices and sourcing.")
            .font(.callout).foregroundStyle(style.secondary)
        dimensions("Maximum assembled size · X, Y, Z in mm", $draft.envelope)
        HStack {
            field("Mass · g", "500", $draft.mass)
            field("Budget · USD", "150", $draft.price)
            field("Tolerance · ± mm", "0.1", $draft.precision)
        }
        list("Required tools", $draft.requires)
        Toggle("Check individual made parts against the printer", isOn: $draft.printing)
        attachment
    }

    private var attachment: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Attach \(draft.name) to this project", isOn: $draft.attach).font(.headline)
            Text("Apply Brief saves a copy of the attached equipment and inventory in this document. Local presets stay independent.")
                .foregroundStyle(style.secondary).font(.caption)
        }.padding(12).background(style.linear.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private var equipment: some View {
        attachment
        field("Workshop name", "Home shop", $draft.name)
        list("Available tools", $draft.tools)
        dimensions("Usable printer volume · X, Y, Z in mm", $draft.bed)
        HStack {
            field("Flow · mm³/s", "8", $draft.flow)
            field("Tolerance · ± mm", "0.05", $draft.accuracy)
            field("Saw kerf · mm", "2", $draft.kerf)
        }
        Text("Use measured average flow for a rough solid extrusion time. Supports, infill and travel are excluded.")
            .font(.callout).foregroundStyle(style.secondary)
    }

    @ViewBuilder private var inventory: some View {
        attachment
        Text("Match purchasing codes for bought items and cut bars. Uncheck a category to skip it. A checked, empty list means none on hand.")
            .font(.callout).foregroundStyle(style.secondary)
        Toggle("Check materials", isOn: $draft.matchMaterials)
        if draft.matchMaterials { list("Available materials", $draft.materials) }
        Toggle("Check hardware", isOn: $draft.matchBuy)
        if draft.matchBuy { supplies($draft.hardware, bars: false) }
        Toggle("Check bar stock", isOn: $draft.matchCut)
        if draft.matchCut { supplies($draft.stock, bars: true) }
    }

    private func supplies(_ rows: Binding<[SupplyDraft]>, bars: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { $row in
                let id = row.id
                VStack {
                    HStack {
                        TextField("Purchasing code", text: $row.code)
                        TextField("Qty", text: $row.count).frame(width: 65)
                        Button("Remove", systemImage: "minus.circle") {
                            rows.wrappedValue.removeAll { $0.id == id }
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    if bars { dimensions("Length, width, thickness in mm", $row.box) }
                }
            }
            Button(bars ? "Add stock" : "Add hardware", systemImage: "plus") { rows.wrappedValue.append(.init()) }
                .disabled(rows.wrappedValue.count >= 256)
        }
    }

    private func field(_ label: String, _ prompt: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium))
            TextField(prompt, text: value).accessibilityLabel(label)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dimensions(_ label: String, _ size: Binding<WorkshopSize>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout.weight(.medium))
            HStack {
                TextField("X", text: size.x).accessibilityLabel("\(label) first")
                Text("×").foregroundStyle(style.secondary)
                TextField("Y", text: size.y).accessibilityLabel("\(label) second")
                Text("×").foregroundStyle(style.secondary)
                TextField("Z", text: size.z).accessibilityLabel("\(label) third")
            }
        }
    }

    private func list(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(label) · one per line").font(.callout.weight(.medium))
            TextEditor(text: text).accessibilityLabel(label).frame(height: 58)
                .padding(4).background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        }
    }
}
