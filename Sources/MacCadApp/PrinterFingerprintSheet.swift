import MacCadPersistence
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// MOD-173. This sheet records physical evidence. The design dimensions are
/// labels, never initial values for the printer's measured dimensions.
struct PrinterFingerprintSheet: View {
    let profile: PrinterProfile
    let direction: PrintStudio.Orientation
    let kind: String
    let context: String
    let nominalGapMM: Double?
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var saved: PrinterFingerprint?
    @State private var summary: PrinterFingerprint.Summary?
    @State private var tab = Tab.gauge
    @State private var measured = [String](repeating: "", count: 6)
    @State private var gap = ""
    @State private var passed: Bool?
    @State private var picking = false
    @State private var clearing = false
    @State private var pending = [PrinterFingerprint.Reading]()
    @State private var failure: String?
    @State private var notice: String?

    private enum Tab: String, CaseIterable { case gauge = "Gauge", fit = "Fit result", csv = "CSV" }
    private var identity: PrinterFingerprint { .init(profile: profile, orientation: direction) }
    private var tint: Color { Color(red: 0.38, green: 0.93, blue: 0.81) }
    private var setup: String {
        "\(profile.name)  ·  \(profile.material)  ·  \(number(profile.nozzle)) mm nozzle  ·  \(number(profile.layer)) mm layer"
    }
    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)).grouping(.never))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "touchid").font(.system(size: 33, weight: .light)).foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Printer fingerprint").font(.title2.weight(.semibold))
                    Text(setup).font(.callout).lineLimit(1).help(setup).foregroundStyle(.white.opacity(0.82))
                }
                Spacer()
                Label(direction.label, systemImage: "move.3d").font(.callout.bold()).fixedSize()
                    .foregroundStyle(tint).padding(9).background(tint.opacity(0.11), in: Capsule())
            }
            .foregroundStyle(.white).padding(20)
            .background(LinearGradient(colors: [Color(red: 0.06, green: 0.12, blue: 0.20),
                                                Color(red: 0.08, green: 0.24, blue: 0.29)],
                                       startPoint: .leading, endPoint: .trailing))
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Picker("Record", selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        switch tab {
                        case .gauge: gauge
                        case .fit:
                            if let nominalGapMM, (0...10).contains(nominalGapMM) {
                                fit(nominalGapMM)
                            } else {
                                Label("Design gap required", systemImage: "ruler").font(.headline)
                                Text("Close this sheet and run virtual prints to measure the selected solids, or specify the design gap per side. Then return to record the actual fit.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        case .csv: csv
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 384).disabled(saved == nil)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Label("On this Mac", systemImage: "desktopcomputer").font(.headline)
                            Spacer()
                            Button("Reload", systemImage: "arrow.clockwise") { reload() }
                                .controlSize(.small).help("Read the latest measurements for this setup.")
                        }
                        if let summary { history(summary) }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }.background(.quaternary.opacity(0.3))
            }
            Divider()
            HStack(spacing: 12) {
                Button("Clear history…", role: .destructive) { clearing = true }
                    .disabled(summary.map { $0.count + $0.feedbackCount == 0 } ?? true)
                if let failure {
                    Text(failure).foregroundStyle(.red).lineLimit(3).help(failure)
                } else if let notice {
                    Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                } else {
                    Text("Results apply only to the setup shown above.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.font(.callout).padding(14)
        }
        .frame(width: 744, height: 608)
        .drawingWindowBackground(style)
        .onChange(of: identity, initial: true) {
            resetInputs()
            reload()
        }
        .onChange(of: tab) { notice = nil; if saved != nil { failure = nil } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText]) { result in
            do { try readCSV(result.get()) }
            catch { failure = error.localizedDescription }
        }
        .confirmationDialog("Clear all measurements and fit results for this setup?", isPresented: $clearing,
                            titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                update("Cleared this setup’s history.", resetAll: true) { try $0.clear() }
            }
        } message: {
            Text("\(setup) · \(direction.label)\nThis also clears results for other projects using this setup. This cannot be undone.")
        }
    }

    private var gauge: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("387  ·  Intelligent Calibration Plate").font(.headline)
            Text("Use the original plate. Measure the green frame along the printer axes above the first layer. Measure the pin and center bore across X.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text("Feature").gridColumnAlignment(.leading)
                    Text("CAD · mm").gridColumnAlignment(.trailing)
                    Text("Actual · mm").gridColumnAlignment(.trailing)
                }.foregroundStyle(.secondary).font(.caption.bold())
                gaugeField(0, "Frame X", 40, .teal)
                gaugeField(1, "Frame Y", 40, .teal)
                gaugeField(2, "Frame Z", 20, .teal)
                gaugeField(3, "Pin Ø", 10, .orange)
                gaugeField(4, "Bore Ø · 3 marks", 10.3, .blue)
                gaugeField(5, "First layer", nil, .secondary)
            }
            Text("First layer = extra width per side. Subtract the width above the flare from the base width and divide by two.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Record gauge") {
                do {
                    let values = try measured.map(parse)
                    let row = try PrinterFingerprint.calibrated(nominalOutside: 10, measuredOutside: values[3],
                        nominalHole: 10.3, measuredHole: values[4], footMM: values[5],
                        nominalAxes: [40,40,20], measuredAxes: [values[0],values[1],values[2]])
                    update("Saved one gauge reading.") { try $0.append(readings: [row]) }
                } catch { failure = error.localizedDescription }
            }.buttonStyle(.borderedProminent).disabled(measured.contains(""))
        }
    }

    private func gaugeField(_ index: Int, _ label: String, _ nominal: Double?, _ color: Color) -> some View {
        GridRow {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.callout)
            }
            Text(nominal.map(number) ?? "Per side").monospacedDigit().foregroundStyle(.secondary)
            TextField("Measured \(label) in mm", text: $measured[index], prompt: Text("—"))
                .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 92)
        }
    }

    private func fit(_ nominalGapMM: Double) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.capitalized + " fit").font(.headline)
            if !context.isEmpty { Text(context).fixedSize(horizontal: false, vertical: true) }
            LabeledContent("Design gap per side", value: "\(number(nominalGapMM)) mm").monospacedDigit()
            HStack {
                Text("Measured gap per side")
                Spacer()
                TextField("Measured gap", text: $gap, prompt: Text("mm"))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 94)
            }
            Text("For a round pin, subtract the printed pin diameter from the measured bore and divide by two. Enter a negative value for interference.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Did the printed fit work as intended?").font(.headline)
            Picker("Observed result", selection: $passed) {
                Text("Not tested").tag(Bool?.none)
                Text("Passed").tag(Optional(true))
                Text("Failed").tag(Optional(false))
            }.pickerStyle(.segmented).labelsHidden()
            Button("Record fit result") {
                guard let passed else { return }
                do {
                    let result = try PrinterFingerprint.Feedback(kind: kind, nominalGapMM: nominalGapMM,
                        measuredGapMM: parse(gap), passed: passed, context: context.isEmpty ? nil : context)
                    update("Saved one printed fit result.") { try $0.append(feedback: [result]) }
                } catch { failure = error.localizedDescription }
            }.buttonStyle(.borderedProminent).disabled(gap.isEmpty || passed == nil)
        }
    }

    private var csv: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Import paired measurements").font(.headline)
            Text("One row per print, 2–10,000 rows. Use a UTF-8 file up to 2 MiB with decimal points and the following header.")
            Text(PrinterFingerprint.csvHeader).font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("Use the remaining pin and bore errors in mm after removing X scale. Record first-layer spread per side and signed axis changes in percent. Shrinkage is negative.")
                .foregroundStyle(.secondary)
            Button("Choose CSV…", systemImage: "doc.badge.plus") { picking = true }
            if let first = pending.first {
                Text("First row · \(pending.count) ready").font(.headline)
                Text("Pin \(number(first.outsideMM)) mm  ·  Bore \(number(first.holeMM)) mm  ·  Flare \(number(first.footMM)) mm")
                    .font(.caption).monospacedDigit()
                Button("Append \(pending.count) readings") {
                    update("Added \(pending.count) gauge readings.") { try $0.append(readings: pending) }
                }.buttonStyle(.borderedProminent)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func history(_ data: PrinterFingerprint.Summary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gauge readings · \(data.count)").font(.headline)
            Grid(horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Feature").gridColumnAlignment(.leading)
                    Text("Median").gridColumnAlignment(.trailing)
                    Text("Sample σ").gridColumnAlignment(.trailing)
                }.font(.caption.bold()).foregroundStyle(.secondary)
                stat("Pin Ø · mm", data.outsideMM)
                stat("Bore Ø · mm", data.holeMM)
                stat("First layer · mm", data.footMM)
                stat("X · %", data.xPercent)
                stat("Y · %", data.yPercent)
                stat("Z · %", data.zPercent)
            }.font(.callout).monospacedDigit()
            Text("Pin and bore show errors after removing X scale. Sample deviation needs at least two prints.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Fit results · \(data.passed) of \(data.feedbackCount) passed").font(.headline)
            if let saved {
                if saved.feedback.isEmpty {
                    Text("Use Fit result after trying your printed parts.").foregroundStyle(.secondary)
                }
                ForEach(saved.feedback.indices.suffix(3).reversed(), id: \.self) { index in
                    let trial = saved.feedback[index]
                    HStack {
                        Image(systemName: trial.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(trial.passed ? Color.teal : .orange)
                            .accessibilityLabel(trial.passed ? "Passed" : "Failed")
                        Text(trial.context ?? trial.kind.capitalized).lineLimit(1)
                        Spacer()
                        Text("\(number(trial.nominalGapMM)) → \(number(trial.measuredGapMM)) mm").monospacedDigit()
                    }.help("\(trial.kind.capitalized) · \(trial.context ?? "Design gap → measured gap")")
                }
            }
        }
    }

    private func stat(_ name: String, _ stats: PrinterFingerprint.Stats?) -> some View {
        GridRow {
            Text(name)
            Text(stats.map { number($0.median) } ?? "—")
            Text(stats?.sigma.map(number) ?? "—")
        }
    }

    private func parse(_ text: String) throws -> Double {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard raw.allSatisfy({ "0123456789.+-".contains($0) }), let value = Double(raw), value.isFinite else {
            throw MCPFailure("Enter measured numbers in millimeters without units or thousands separators.")
        }
        return value
    }

    private func readCSV(_ url: URL) throws {
        notice = nil
        failure = nil
        pending = []
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = ProductionMeasurements.byteLimit
        guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
              let text = String(data: data, encoding: .utf8) else { throw MCPFailure("Choose a UTF-8 CSV up to 2 MiB.") }
        pending = try PrinterFingerprint.readings(csv: text)
    }

    private func reload() {
        notice = nil
        failure = nil
        do {
            let record = try PrinterFingerprint.load(profile: profile, orientation: direction)
            saved = record
            summary = record.summary
        } catch {
            saved = nil
            summary = nil
            failure = error.localizedDescription
        }
    }

    private func resetInputs(all: Bool = true) {
        if all || tab == .gauge { measured = Array(repeating: "", count: 6) }
        if all || tab == .fit {
            passed = nil
            gap = ""
        }
        if all || tab == .csv { pending = [] }
    }

    private func update(_ message: String, resetAll: Bool = false, using change: (inout PrinterFingerprint) throws -> Void) {
        guard var current = saved else { return }
        do {
            try change(&current)
            saved = current
            summary = current.summary
            resetInputs(all: resetAll)
            failure = nil
            notice = message
            changed()
        } catch { failure = error.localizedDescription }
    }
}
