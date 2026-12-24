import MacCadSketch
import MacCadCore
import SwiftUI

struct ManufacturingChecksEditor: View {
    private struct Thresholds: Equatable {
        var wall, clearance, tool, overhang: String

        init(_ settings: ManufacturingChecks.Settings, unit: LengthUnit) {
            wall = Dimensions.format(settings.minimumWall, unit: unit)
            clearance = Dimensions.format(settings.minimumClearance, unit: unit)
            tool = Dimensions.format(settings.toolDiameter, unit: unit)
            overhang = Dimensions.formatAngle(settings.overhangAngle * .pi / 180)
        }

        func parsed(for process: ManufacturingChecks.Process, unit: LengthUnit,
                    preserving original: ManufacturingChecks.Settings? = nil) throws -> ManufacturingChecks.Settings {
            var settings = original.flatMap { $0.process == process ? $0 : nil } ?? .defaults(for: process)
            let defaults = Self(settings, unit: unit)
            // Preserve exact thresholds when a document unit requires rounding for display.
            if wall != defaults.wall { settings.minimumWall = try Dimensions.length(wall, unit: unit) }
            if clearance != defaults.clearance { settings.minimumClearance = try Dimensions.length(clearance, unit: unit) }
            if process == .cnc, tool != defaults.tool { settings.toolDiameter = try Dimensions.length(tool, unit: unit) }
            if process == .fdm, overhang != defaults.overhang { settings.overhangAngle = try Dimensions.angle(overhang) / .pi * 180 }
            try settings.validate()
            return settings
        }
    }

    @ObservedObject var document: SceneDocument
    @State private var process = ManufacturingChecks.Process.fdm
    @State private var thresholds: Thresholds
    @State private var inputError: String?

    init(document: SceneDocument) {
        self.document = document
        let settings = document.initialManufacturingSettings
        _process = State(initialValue: settings.process)
        _thresholds = State(initialValue: Thresholds(settings, unit: document.unit))
    }

    private var report: ManufacturingChecks.Report? {
        guard let report = document.manufacturingChecksReport,
              (try? thresholds.parsed(for: process, unit: document.unit, preserving: document.initialManufacturingSettings)) == report.settings else { return nil }
        return report
    }

    private var isBusy: Bool { document.isWorking || document.saving || document.fileFinalizing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manufacturing Checks").font(.headline).accessibilityAddTraits(.isHeader)
            controls
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if process == .cnc {
                        JournalFitPanel(document:document).id(document.part.evaluationID)
                        Divider()
                    }
                    if let report {
                        reportSummary(report)
                        ForEach(report.findings) { finding in
                            findingRow(finding)
                            if finding.id == document.selectedManufacturingFindingID { findingDetail(finding) }
                        }
                    } else if !isBusy {
                        Text("Choose a process and check the current solids, including hidden bodies.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if document.isPreviewing {
                ProgressView(report == nil ? "Checking native geometry…" : "Rebuilding correction…")
                    .font(.caption).controlSize(.small)
            }
            if let error = inputError ?? document.error { ErrorBanner(message: error) }
            HStack {
                Button("Cancel", action: document.cancelManufacturingChecks).keyboardShortcut(.cancelAction)
                Spacer()
                if document.manufacturingCorrectionReport != nil {
                    Button("Apply Correction", action: document.applyManufacturingCorrection)
                        .buttonStyle(.borderedProminent).disabled(report == nil || !document.canApplyManufacturingCorrection)
                }
            }.controlSize(.small)
        }
        .padding(14)
        .onChange(of: process) { _, process in
            thresholds = Thresholds(.defaults(for: process), unit: document.unit); resetResults()
        }
        .onChange(of: thresholds) { _, _ in resetResults() }
        .onChange(of: document.unit) { _, unit in
            thresholds = Thresholds(document.manufacturingChecksReport?.settings ?? .defaults(for: process), unit: unit)
            resetResults()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            CasePicker("Process", selection: $process, label: \.title).pickerStyle(.segmented).labelsHidden()
            Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                threshold("Minimum Wall", text: $thresholds.wall, unit: document.unit.rawValue)
                threshold("Minimum Clearance", text: $thresholds.clearance, unit: document.unit.rawValue)
                if process == .cnc { threshold("Tool Diameter", text: $thresholds.tool, unit: document.unit.rawValue) }
                if process == .fdm { threshold("Overhang Angle", text: $thresholds.overhang, unit: "°") }
            }
            HStack {
                Text(processScope).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(report == nil ? "Check" : "Recheck", action: check).disabled(isBusy)
            }
        }.controlSize(.small).fixedSize(horizontal: false, vertical: true).disabled(isBusy)
    }

    private var processScope: String {
        switch process {
        case .fdm: "Overhang angles are measured from the horizontal build plane."
        case .cnc: "Check authored bores against the tool diameter."
        case .laser: "Check for constant thickness and straight through-cuts."
        }
    }

    private func threshold(_ title: String, text: Binding<String>, unit: String) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            TextField(title, text: text).labelsHidden().frame(width: 76).onSubmit(check)
            Text(unit).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.leading)
        }
    }

    private func reportSummary(_ report: ManufacturingChecks.Report) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if report.isComplete {
                Label(report.findings.isEmpty ? "No Findings" : "Findings · \(report.findings.count)",
                      systemImage: report.findings.isEmpty ? "checkmark.circle" : "list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold))
            } else {
                Label("Check Incomplete · \(report.findings.count) Findings", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                ForEach(Array(report.incompleteReasons.enumerated()), id: \.offset) { _, reason in
                    Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if process == .fdm, report.trianglesChecked > 0 {
                Text("\(report.trianglesChecked.formatted()) mesh triangles checked")
                    .font(.caption).foregroundStyle(.secondary)
            } else if process == .laser, !report.laserVerifiedBodyIDs.isEmpty {
                Text("Sheet geometry verified · \(report.laserVerifiedBodyIDs.count) solids")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Checks Included") {
                ForEach(report.scope, id: \.self) { scope in
                    Text(scope).fixedSize(horizontal: false, vertical: true)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func findingRow(_ finding: ManufacturingChecks.Finding) -> some View {
        let selected = document.selectedManufacturingFindingID == finding.id
        return Button {
            document.selectManufacturingFinding(selected ? nil : finding.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(finding.title).font(.callout.weight(.semibold))
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "eye.fill" : "eye").foregroundStyle(.secondary)
                }
                Text(finding.bodyIDs.map { document.bodyDisplayNames.label(for: $0, includingVisibility: true) }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.17) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(selected ? "Clear finding highlight" : "Show finding and highlight its solids")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func findingDetail(_ finding: ManufacturingChecks.Finding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(finding.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !finding.positions.isEmpty {
                Text("Hole positions · " + finding.positions.map(String.init).joined(separator: ", "))
                    .font(.caption.monospacedDigit()).textSelection(.enabled)
            }
            Label(finding.nextStep, systemImage: "lightbulb")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Fit Finding", systemImage: "viewfinder", action: document.fitManufacturingFinding)
                    .disabled(finding.bodyIDs.isEmpty)
                if finding.featureID != nil {
                    Button("Show Feature", action: document.openManufacturingFindingFeature).disabled(isBusy)
                }
            }
            if let correction = finding.correction {
                let feature = document.part.package.manifest.features.first { $0.id == correction.featureID }
                LabeledContent(correctionLabel(correction.kind), value: document.unit.formatEditableLength(correction.value))
                if feature?.expressions.contains(where: { $0.field == correction.field }) == true {
                    Text("Applying this correction replaces the feature’s parameter expression with the value above.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if document.manufacturingCorrectionReport != nil {
                    Label("Finding cleared in preview", systemImage: "checkmark.circle").font(.caption)
                    if document.showsManufacturingCorrection {
                        Button("Show Current", action: document.showCurrentManufacturingGeometry).disabled(isBusy)
                    } else {
                        Button("Show Preview", action: document.showManufacturingCorrectionPreview).disabled(isBusy)
                    }
                } else {
                    Button("Preview Correction", systemImage: "eye") { document.previewManufacturingCorrection() }
                        .disabled(isBusy || report == nil)
                }
            }
        }.controlSize(.small).padding(.horizontal, 4).padding(.bottom, 6)
    }

    private func correctionLabel(_ kind: ManufacturingChecks.Correction.Kind) -> String {
        switch kind {
        case .fittedWall: "Proposed Wall Thickness"
        case .fittedClearance: "Proposed Fit Clearance"
        case .extrusionThickness: "Proposed Extrusion Thickness"
        case .holeDiameter: "Proposed Hole Diameter"
        }
    }

    private func check() {
        guard !isBusy else { return }
        do {
            let settings = try thresholds.parsed(for: process, unit: document.unit, preserving: document.initialManufacturingSettings)
            inputError = nil; document.runManufacturingChecks(settings)
        } catch { inputError = error.localizedDescription }
    }

    private func resetResults() { inputError = nil; document.invalidateManufacturingChecks() }
}

private struct JournalFitPanel: View {
    @ObservedObject var document: SceneDocument
    @State private var expanded: Bool
    @State private var pin: CADID?
    @State private var sleeve: CADID?
    @State private var pinLimit = 0.01
    @State private var boreLimit = 0.01
    @State private var position = 0.01
    @State private var engagement = 1.0
    @State private var play = 0.06
    @State private var answer: JournalReview.Result?
    @State private var error: String?

    init(document: SceneDocument) {
        self.document = document
        let definitions = document.part.package.manifest.manufacturingDefinitions
        let pins = definitions.filter { $0.condition == .shaft }
        let holes = definitions.filter { $0.condition == .hole }
        let pair = pins.count == 1 && holes.count == 1 && pins[0].bodyID != holes[0].bodyID
        _expanded = State(initialValue:pair)
        if pair {
            _pin = State(initialValue:pins[0].bodyID)
            _sleeve = State(initialValue:holes[0].bodyID)
            _pinLimit = State(initialValue:max(-pins[0].deviationsMM.x,pins[0].deviationsMM.y))
            _boreLimit = State(initialValue:max(-holes[0].deviationsMM.x,holes[0].deviationsMM.y))
        }
    }

    private func pick(_ title: String, _ selection: Binding<CADID?>) -> some View {
        Picker(title, selection:selection) {
            Text("Choose a body").tag(nil as CADID?)
            ForEach(document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }) {
                Text($0.name).tag(Optional($0.id))
            }
        }
    }

    private func value(_ title: String, _ binding: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title,value:binding,format:.number.precision(.fractionLength(0...6)))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width:74)
        }
    }

    var body: some View {
        DisclosureGroup("Pin and sleeve fit",isExpanded:$expanded) {
            VStack(alignment:.leading,spacing:7) {
                Text("Longest engaged cylindrical lands · mm").foregroundStyle(.secondary)
                pick("Pin", $pin)
                pick("Sleeve", $sleeve)
                value("Pin Ø ±", $pinLimit)
                value("Bore Ø ±", $boreLimit)
                value("Radial position ±", $position)
                value("Minimum engagement", $engagement)
                value("Maximum radial play", $play)
                Button("Measure assembled fit") {
                    guard let pin, let sleeve else { return }
                    do {
                        answer = try JournalReview.inspect(.init(pin:pin,sleeve:sleeve,
                            pinToleranceMM:pinLimit,boreToleranceMM:boreLimit,positionMM:position,
                            minimumEngagementMM:engagement,maximumPlayMM:play), bodies:document.part.assembledBodies)
                        error = nil
                    } catch { self.error = error.localizedDescription; answer = nil }
                }.disabled(pin == nil || sleeve == nil || pin == sleeve || document.isWorking)
                if let error { Text(error).foregroundStyle(.orange) }
                if let r = answer {
                    Label(r.issues.isEmpty ? "Within limits" : "Review fit",
                          systemImage:r.issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.issues.isEmpty ? Color.green : Color.orange)
                    Text(String(format:"Ø %.4f into Ø %.4f\nEngaged %.4f   ·   Offset %.4f\nRadial clearance %.4f to %.4f",
                                r.pinMM,r.boreMM,r.engagementMM,r.offsetMM,r.minimumRadialMM,r.maximumRadialMM))
                        .monospacedDigit().textSelection(.enabled)
                    ForEach(r.issues,id:\.self) { Text($0) }
                    if let bore = r.suggestedBoreMM {
                        Text(String(format:"Try a bore of Ø %.4f mm and recheck.",bore)).bold()
                    }
                }
            }.font(.caption).controlSize(.small).padding(.top,6)
        }
        .onChange(of:[pin,sleeve]) { answer = nil; error = nil }
        .onChange(of:[pinLimit,boreLimit,position,engagement,play]) { answer = nil; error = nil }
    }
}
