import MacCadCore
import SwiftUI

/// A read-only run of the same checks used to admit a proposed MCP edit.
/// Keep nominal results distinct from a failure at a tolerance corner.
@MainActor
struct DesignChecksSheet: View {
    typealias Object = MacCadMCP.Object
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void

    @State private var rows: [Object] = []
    @State private var rules: [Object] = []
    @State private var selected = 0
    @State private var sample = 0
    @State private var page = 1
    @State private var refresh = 0
    @State private var busy = true
    @State private var optimizing = false
    @State private var error: String?
    @State private var image: NSImage?
    @State private var comparison: NSImage?
    @State private var imageIssue: String?
    @State private var evaluation: UUID?

    private var saved: Bool { document.part.package.manifest.designRequirements != nil }
    private var failed: Int { rows.filter { $0["passed"] as? Bool != true }.count }
    private var current: Bool { evaluation == document.part.evaluationID }
    private var selection: String { "\(evaluation?.uuidString ?? "")/\(selected)/\(sample)/\(page)" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "checklist").font(.title).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Design Checks").font(.title2.weight(.semibold))
                    Text(document.url?.deletingPathExtension().lastPathComponent ?? "Untitled")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !RepairSuggestions.drivers(in: document.part.package.manifest).isEmpty {
                    Button("Optimize…", systemImage: "point.3.connected.trianglepath.dotted") { optimizing = true }.disabled(busy)
                }
                Button("Run Again", systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(busy).keyboardShortcut("r")
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            if busy {
                ProgressView("Checking model…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Checks unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if !current {
                ContentUnavailableView("Model changed", systemImage: "arrow.clockwise",
                                       description: Text("Run the checks again for the current revision."))
            } else if rows.indices.contains(selected) {
                HStack(spacing: 0) {
                    sidebar.frame(width: 235)
                    Divider()
                    if let comparison {
                        VStack {
                            HStack {
                                Text("Repair options").font(.title2.bold())
                                Spacer()
                                Button("Back to checks") { self.comparison = nil }
                            }
                            Image(nsImage: comparison).resizable().scaledToFit()
                            Text("Choose a verified dimension on the left to preview its effect on the model.")
                                .foregroundStyle(.secondary)
                        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        detail(rows[selected]).id(selected).padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: refresh) { await run() }
        .sheet(isPresented: $optimizing) {
            OptimizationSheet(document:document) { optimizing = false; close() }
        }
        .task(id: selection) { await illustrate() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(saved ? "SAVED CHECKS" : "QUICK CHECK").font(.caption.weight(.semibold))
                .tracking(1).foregroundStyle(.secondary)
            Text("\(rows.count - failed) of \(rows.count) passed").font(.headline).monospacedDigit()
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(rows.indices, id: \.self) { i in
                        let row = rows[i]
                        Button {
                            comparison = nil
                            page = 1
                            selected = i
                            sample = Self.initialSample(row)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                mark(row["passed"] as? Bool == true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row["name"] as? String ?? "Check").fontWeight(.medium)
                                        .lineLimit(3).multilineTextAlignment(.leading)
                                    Text(Self.kind(rules[i])).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }.padding(10).contentShape(Rectangle())
                                .background(Color.accentColor.opacity(selected == i ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected == i ? .isSelected : [])
                    }
                }
            }
            if saved && failed > 0 && current {
                RepairSuggestions(document: document, close: close, comparison: $comparison).id(refresh)
            }
            if !saved {
                Text("Test every active body for interference, including hidden parts. Touching is allowed.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Keep Check in Model") { keepCheck() }.disabled(!document.canStartFeature)
            }
            Divider()
            let count = document.part.active.count
            Text("Revision \(document.part.package.manifest.revision) · \(count) \(count == 1 ? "body" : "bodies")")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(15).background(.quaternary.opacity(0.4))
    }

    private func mark(_ pass: Bool) -> some View {
        Image(systemName: pass ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(pass ? Color.green : .orange)
            .accessibilityLabel(pass ? "Passed" : "Failed")
    }

    @ViewBuilder private func detail(_ row: Object) -> some View {
        let samples = Self.samples(row)
        if samples.indices.contains(sample) {
            let reading = samples[sample]
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(row["name"] as? String ?? "Check").font(.title2.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if let route = reading["removal"] as? Object, let steps = route["steps"] as? [Object], steps.count > 3 {
                        let pages = (steps.count + 2) / 3
                        Stepper("Page \(page) of \(pages)", value: $page, in: 1...pages).fixedSize()
                    }
                    if let fixture = reading["fixture"] as? Object, let n = fixture["failedCount"] as? Int, n > 1 {
                        Stepper("Failure \(page) of \(n)", value: $page, in: 1...n).fixedSize()
                    }
                    let ok = Self.passed(reading)
                    mark(ok)
                    Text(ok ? "Pass" : "Fail").font(.headline)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.12))
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .accessibilityLabel("Model at the selected check")
                    } else if let imageIssue {
                        Text(imageIssue).font(.callout).foregroundStyle(.secondary).padding()
                    } else { ProgressView().controlSize(.small) }
                }.clipShape(RoundedRectangle(cornerRadius: 12)).frame(maxWidth: .infinity, maxHeight: .infinity)
                if samples.count > 1 {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(samples.indices, id: \.self) { i in
                                    Button {
                                        page = 1
                                        sample = i
                                    } label: {
                                        HStack(spacing: 6) {
                                            mark(Self.passed(samples[i]))
                                            Text(sampleTitle(i, in: row, reading: samples[i])).font(.callout.weight(.medium))
                                        }.padding(.vertical, 7).padding(.horizontal, 10)
                                            .background(sample == i ? Color.accentColor.opacity(0.17) : .clear,
                                                        in: RoundedRectangle(cornerRadius: 7))
                                            .overlay(RoundedRectangle(cornerRadius: 7)
                                                .strokeBorder(sample == i ? Color.accentColor : Color.secondary.opacity(0.28)))
                                    }.buttonStyle(.plain).id(i).accessibilityAddTraits(sample == i ? .isSelected : [])
                                }
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                            .onAppear { proxy.scrollTo(sample) }
                            .onChange(of: sample) { _, index in proxy.scrollTo(index) }
                    }
                    Text(inputs(row, reading)).font(.callout.weight(.medium)).monospacedDigit()
                        .lineLimit(2).textSelection(.enabled)
                }
                let text = Self.summary(reading, rule: rules[selected], page: page)
                ScrollView {
                    Text(text).font(.body).monospacedDigit().textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 49)
            }
        }
    }

    private static func samples(_ row: Object) -> [Object] { [row] + (row["corners"] as? [Object] ?? []) }
    static func passed(_ row: Object) -> Bool {
        if let metrics = row["metrics"] as? Object, let problems = metrics["problems"] as? [String] {
            return problems.isEmpty
        }
        return (row["nominalPassed"] ?? row["passed"]) as? Bool == true
    }
    private static func initialSample(_ row: Object) -> Int { samples(row).firstIndex { !passed($0) } ?? 0 }
    private static func kind(_ input: Object) -> String {
        if let drive = input["drive"] as? Object, drive["adaptive"] as? Bool == true { return "Motor clearance" }
        for (key, label) in [("assembly", "Assembly interference"), ("removal", "Removal sequence"),
                             ("drive", "Motor samples"), ("driveEnvelope", "Motor envelope"), ("travel", "Travel"), ("envelope", "Motion envelope"),
                             ("fixture", "Pin fixture"), ("stack", "Material stack"), ("clearancePair", "Clearance")] where input[key] != nil { return label }
        return "Design limits"
    }

    private func sampleTitle(_ index: Int, in row: Object, reading: Object) -> String {
        guard index > 0 else { return "Nominal" }
        if let axes = row["axes"] as? [String], axes.count == 1,
           let value = (reading["values"] as? [Double])?.first,
           let parameter = try? document.part.package.manifest.parameterValues()[axes[0]] {
            let unit = parameter.kind == .length ? " mm" : parameter.kind == .angle ? "°" : ""
            return StudySheet.number(value) + unit
        }
        return "Limit \(index)"
    }

    private func inputs(_ row: Object, _ reading: Object) -> String {
        let axes = row["axes"] as? [String] ?? []
        let values = reading["values"] as? [Double]
        let parameters = try? document.part.package.manifest.parameterValues()
        return axes.enumerated().map { index, name in
            let nominal = parameters?[name]
            let value = values?[index] ?? nominal?.studyValue
            let unit = nominal?.kind == .length ? " mm" : nominal?.kind == .angle ? "°" : ""
            return name + "   " + (value.map(StudySheet.number) ?? "—") + unit
        }.joined(separator: "    ·    ")
    }

    static func fixtureFailure(_ reading: Object, page: Int) -> Object? {
        guard let fixture = reading["fixture"] as? Object, let failures = fixture["failures"] as? [Object],
              page > 0, page <= failures.count else { return nil }
        return failures[page - 1]
    }

    static func summary(_ reading: Object, rule: Object = [:], page: Int = 1) -> String {
        if let error = reading["error"] as? String { return error }
        if let pin = fixtureFailure(reading, page: page), let number = pin["pin"] as? Int,
           let overlap = pin["overlapMM3"] as? Double, let missing = pin["missingLandMM3"] as? Double {
            var items = ["Pin \(number)"]
            if let start = pin["startMM"] as? [Double] {
                items.append("Entry XYZ  " + start.map { $0.formatted(.number.precision(.fractionLength(0...3))) }.joined(separator: "   ") + " mm")
            }
            if overlap > 0 { items.append("\(StudySheet.number(overlap)) mm³ obstructed") }
            if missing > 0 { items.append("\(StudySheet.number(missing)) mm³ missing from land") }
            return items.joined(separator: "   ·   ")
        }
        if let problems = reading["problems"] as? [String], !problems.isEmpty { return problems.joined(separator: " ") }
        if let removal = reading["removal"] as? Object, let pulls = removal["steps"] as? [Object] {
            return pulls.compactMap { step -> String? in
                guard let names = step["names"] as? [String], let mm = step["distanceMM"] as? Double,
                      let direction = step["direction"] as? String else { return nil }
                return "\(names.joined(separator: " + "))  \(direction.uppercased())  \(StudySheet.number(mm)) mm"
            }.joined(separator: "    →    ")
        }
        if let scan = reading["assembly"] as? Object, let count = scan["scopePairCount"] as? Int {
            return "\(count.formatted()) pairs checked. No overlapping material."
        }
        if let scan = reading["drive"] as? Object {
            if let issue = scan["problem"] as? String { return issue }
            if let pair = scan["tightest"] as? Object, let mm = pair["distanceMM"] as? Double {
                let prefix = scan["driveStatus"] as? String == "clear" ? "Travel clear. " : ""
                return prefix + "Smallest sampled gap   \(StudySheet.number(mm)) mm"
            }
        }
        if let scan = reading["travel"] as? Object, let status = scan["travelStatus"] as? String {
            if let hit = scan["smallestSampledShortfall"] as? Object, let gap = hit["distanceMM"] as? Double {
                return "Clearance below minimum. Sampled gap   \(StudySheet.number(gap)) mm"
            }
            return "Travel   \(status)"
        }
        if let fit = reading["fit"] as? Object, let slack = fit["slackMM"] as? Double {
            return "Space remaining   \(StudySheet.number(slack)) mm"
        }
        if let fixture = reading["fixture"] as? Object, let n = fixture["pinCount"] as? Int, let gap = fixture["minimumGapMM"] as? Double {
            return "\(n == 1 ? "1 pin fits. Land intact." : "\(n) pins fit. Lands intact.") Minimum gap \(StudySheet.number(gap)) mm."
        }
        if let stack = reading["stack"] as? Object {
            if let gauge = stack["passage"] as? Object, let margin = gauge["radialMarginMM"] as? Double {
                return "Radial margin   \(StudySheet.number(margin)) mm"
            }
            if let count = stack["layerCount"] as? Int { return "\(count) material spans" }
        }
        if let metrics = reading["metrics"] as? Object {
            if let status = metrics["clearance"] as? String, ["overlap", "contact"].contains(status) { return "Clearance pair in " + status + "." }
            let limits = rule["constraints"] as? [Object] ?? []
            let values = limits.compactMap { limit -> String? in
                guard let key = limit["metric"] as? String, let value = metrics[key] as? Double,
                      let metric = DesignChecks.Metric(rawValue: key) else { return nil }
                let low = (limit["minimum"] as? Double).map { "min " + StudySheet.number($0) } ?? ""
                let high = (limit["maximum"] as? Double).map { "max " + StudySheet.number($0) } ?? ""
                return "\(metric.label.name)   \(StudySheet.number(value)) \(metric.label.unit)   \(low) \(high)"
            }
            if !values.isEmpty { return values.joined(separator: "   ·   ") }
            if let issues = metrics["problems"] as? [String], !issues.isEmpty { return issues.joined(separator: " ") }
        }
        return passed(reading) ? "The selected check passed." : "The selected check failed."
    }

    private func run() async {
        comparison = nil
        busy = true
        error = nil
        evaluation = nil
        do {
            let source = try await client.inspectionSource(.init(values: ["revision": document.part.package.manifest.revision]), in: document)
            let inputs: [Object] = saved ? try MacCadMCP.storedChecks(source.part.package.manifest)
                : [["name": "No interference", "assembly": Object()]]
            let checks = try DesignRequirements(.init(values: ["requirements": inputs]))
            let results = try await checks.evaluate(source, geometry: document.geometry, requirePass: false, detail: .summary)
            try source.validate()
            rules = inputs
            rows = results.rows
            page = 1
            selected = rows.firstIndex { $0["passed"] as? Bool != true } ?? 0
            sample = Self.initialSample(rows[selected])
            evaluation = source.part.evaluationID
        } catch is CancellationError { return }
        catch { self.error = error.localizedDescription }
        busy = false
    }

    private func keepCheck() {
        do {
            guard !saved, current else { return }
            let json = try JSONSerialization.data(withJSONObject: rules)
            try document.saveDesignChecks(SavedDesignChecks(json: json, in: document.part.package.manifest))
            refresh += 1
        } catch { self.error = error.localizedDescription }
    }

    private func illustrate() async {
        image = nil
        imageIssue = nil
        guard current, rows.indices.contains(selected) else { return }
        let row = rows[selected]
        let samples = Self.samples(row)
        guard samples.indices.contains(sample) else { return }
        let reading = samples[sample]
        guard reading["error"] == nil else { imageIssue = "This configuration could not be evaluated."; return }
        do {
            var request: Object = ["revision": document.part.package.manifest.revision]
            if let names = row["axes"] as? [String], let values = reading["values"] as? [Double] {
                request["variation"] = zip(names, values).map { ["name": $0, "value": $1] as Object }
            }
            let source = try await client.variedInspection(.init(values: request), in: document)
            let result = try await illustration(reading, request: request, source: source)
            try source.validate()
            try Task.checkCancellation()
            image = result
        } catch is CancellationError { return }
        catch { if !Task.isCancelled { imageIssue = error.localizedDescription } }
    }

    private func illustration(_ reading: Object, request: Object, source: MacCadMCP.InspectionSource) async throws -> NSImage {
        if let key = DesignRequirements.inspectionKeys.first(where: { reading[$0] != nil }),
           var fields = reading[key] as? Object {
            if key == "fixtureInspection", let failure = Self.fixtureFailure(reading, page: page) {
                fields["pin"] = failure["pin"]
            }
            if key == "driveEnvelopeInspection" { fields["includeImage"] = true }
            let args = MacCadMCP.Arguments(values: request.merging(fields) { a, _ in a })
            let (_, images) = switch key {
            case "fixtureInspection": try await client.inspectFixture(args, in: document)
            case "inspection": try await client.inspectClearance(args, in: document)
            case "pullInspection": try await client.inspectPull(args, in: document)
            case "stackInspection": try await client.probeStack(args, in: document)
            default: try await client.motionEnvelope(args, in: document, motor: key == "driveEnvelopeInspection")
            }
            if let png = images.first, let result = NSImage(data: png) { return result }
        }
        if let input = rules[selected]["driveEnvelope"] as? Object, Self.passed(reading) {
            var fields = request.merging(input) { _, b in b }
            fields["includeImage"] = true
            let (_, images) = try await client.motionEnvelope(.init(values: fields), in: document, motor: true)
            if let png = images.first, let result = NSImage(data: png) { return result }
        }
        if let input = rules[selected]["removal"] as? Object, Self.passed(reading) {
            let plan = try await MacCadMCP.removalPlan(.init(values: input), source: source, geometry: document.geometry)
            if plan.status == .clear {
                let png = try await MacCadMCP.removalSheet(plan, in: source.part, page: page, camera: document.camera)
                if let result = NSImage(data: png) { return result }
            }
        }
        let bodies = source.part.assembledBodies
        let records = Dictionary(uniqueKeysWithValues: source.part.package.manifest.bodies.map { ($0.id, $0) })
        guard let camera = document.camera.framedForHD(bodies, offsets: [:], section: nil, fill: 0.86) else {
            throw ViewportPNG.Failure.invalidScene
        }
        let frame = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: camera)
        let cg = try await ViewportPNG.image(frame, resolution: .viewport)
        return NSImage(cgImage: cg, size: .zero)
    }
}

extension SceneDocument {
    var canReviewChecks: Bool {
        canReviewDesign && (part.package.manifest.designRequirements != nil || part.active.count >= 2)
    }
}

/// Advisory findings and saved requirements are independent. A transient preview must never
/// inherit the green light from an earlier evaluation, even after Undo.
@MainActor
struct LiveDesignChecks: View {
    @ObservedObject var document: SceneDocument
    @AppStorage("MacCad.liveDesignChecks") private var enabled = true
    @State private var result: Result?
    @State private var report: DesignDiagnostics?
    @State private var reportID: UUID?
    @State private var reportError: String?
    @State private var showReview = false

    struct Result {
        let evaluation: UUID
        let title: String
        let explanation: String
        let passed: Bool
    }

    static func evaluate(_ document: SceneDocument, expected: UUID) async throws -> Result {
        let source = MacCadMCP.InspectionSource(part: document.part, details: [:]) {
            try Task.checkCancellation()
            guard document.canReviewChecks, document.part.evaluationID == expected else {
                throw CancellationError()
            }
        }
        try source.validate()
        let requirements = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]),
                                                      in: source.part.package.manifest)
        let report = try await requirements.evaluate(source, geometry: document.geometry,
                                                     requirePass: false, detail: .summary)
        try source.validate()
        let passed = report.failed.isEmpty
        return Result(evaluation: expected,
                      title: passed ? "Checks passed · \(report.rows.count)" : "Review checks · \(report.failed.count)",
                      explanation: passed ? "Saved design checks passed. Show details." : report.failed.joined(separator: "\n"),
                      passed: passed)
    }

    var body: some View {
        let target = enabled && document.canReviewDesign ? document.part.evaluationID : nil
        let current = result?.evaluation == target ? result : nil
        let saved = document.part.package.manifest.designRequirements != nil
        let review = reportID == target ? report : nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if saved {
                    Button {
                        (NSApp.delegate as? Application)?.showDesignChecks()
                    } label: {
                        Label(current?.title ?? (target == nil ? "Checks paused" : "Checking design…"),
                              systemImage: current.map { $0.passed ? "checkmark.circle" : "exclamationmark.triangle.fill" } ?? "checklist")
                            .lineLimit(1).foregroundStyle(current?.passed == false ? Color.orange : Color.accentColor)
                    }
                    .buttonStyle(.plain).disabled(!document.canReviewChecks)
                    .help(current?.explanation ?? "Review the saved design checks")
                } else if let review {
                    advisoryButton(review)
                } else {
                    Text(reportError ?? (target == nil ? "Checks paused" : "Scanning design…"))
                        .lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Toggle("Automatic design checks", isOn: $enabled)
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden().help("Check dimensions and saved requirements after edits in all windows")
            }
            if saved {
                if let review, !review.findings.isEmpty || !review.drawingReview.isEmpty {
                    advisoryButton(review)
                } else if let reportError {
                    Text(reportError).foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
        .task(id: target, priority: .utility) {
            result = nil
            showReview = false
            report = nil
            reportError = nil
            reportID = nil
            guard let target else { return }
            do {
                try await Task.sleep(for: .milliseconds(800))
                do {
                    let screen = try await DesignDiagnostics.evaluate(document.part, previous: document.previousEvaluation)
                    try Task.checkCancellation()
                    guard document.part.evaluationID == target else { return }
                    report = screen
                    reportID = target
                } catch is CancellationError { return }
                catch { reportError = "Advisories unavailable" }
                if saved { result = try await Self.evaluate(document, expected: target) }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, document.part.evaluationID == target else { return }
                result = Result(evaluation: target, title: "Checks unavailable",
                                explanation: error.localizedDescription, passed: false)
            }
        }
    }

    private func advisoryButton(_ screen: DesignDiagnostics) -> some View {
        let n = screen.warnings.count
        let count = screen.drawingReview.count
        let label = n > 0 ? "Review design · \(n)" : count > 0 ? "Drawing review · \(count)" :
            screen.stock.isEmpty ? "Design advisories" : "Thin stock · \(screen.stock.count)"
        return Button { showReview = true } label: {
            Label(label, systemImage: n > 0 ? "exclamationmark.triangle.fill" : "doc.text.magnifyingglass")
                .lineLimit(1).foregroundStyle(n > 0 ? Color.orange : Color.accentColor)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showReview) {
            DiagnosticReview(report: screen) { edit in
                guard let app = NSApp.delegate as? Application, reportID == document.part.evaluationID else {
                    throw MCPFailure("Review the current design again.")
                }
                try edit.preview(in:document,using:MacCadMCP(application:app),
                                 tolerance:screen.nominalToleranceMM,minimumWall:screen.minimumWallMM)
                showReview = false
            }
        }
    }
}

struct DiagnosticReview: View {
    let report: DesignDiagnostics
    var preview: ((DesignDiagnostics.JournalEdit) throws -> Void)?
    @State private var issue: String?

    var body: some View {
        let warnings = report.warnings
        let stock = report.stock
        VStack(alignment: .leading, spacing: 10) {
            Label("Design advisories", systemImage: "doc.text.magnifyingglass").font(.title3.bold())
            Text("Wall ≥ 1 mm   ·   Nominal diameter ±0.05 mm").font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Fit & stock").font(.headline)
                    Text("\(report.interfacesChecked) journal interfaces checked").foregroundStyle(.secondary)
                    if report.findings.isEmpty { Text("No warnings in the screened features.") }
                    ForEach(warnings.indices, id: \.self) { i in
                        Label(warnings[i].message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if let preview, !report.journalEdits.isEmpty {
                        Divider()
                        Text("Try a journal diameter").font(.headline)
                        Text("Nominal and clearance trials. Check your application’s fit and tolerance.").font(.caption)
                        ForEach(report.journalEdits.indices,id:\.self) { i in
                            let trial = report.journalEdits[i]
                            Button("Preview \(trial.name) · Ø\(trial.diameterMM.formatted(.number.precision(.fractionLength(0...6)))) mm") {
                                do { try preview(trial) } catch { issue = error.localizedDescription }
                            }
                        }
                        if let issue { Text(issue).foregroundStyle(.orange) }
                    }
                    if !report.drawingReview.isEmpty {
                        Divider()
                        Text("Drawings to review").font(.headline)
                        ForEach(report.drawingReview.indices, id: \.self) { i in
                            Label(report.drawingReview[i], systemImage: "doc.richtext")
                        }
                    }
                    if !stock.isEmpty {
                        DisclosureGroup("Thin stock · \(stock.count)") {
                            ForEach(stock.indices, id: \.self) { i in
                                Text(stock[i].message).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    Divider()
                    Text(report.scope).foregroundStyle(.secondary).font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.body).padding(18).frame(width: 350, height: report.journalEdits.isEmpty ? 420 : 570).background(Color(nsColor: .windowBackgroundColor))
    }

}

/// Use a private study so checking a possible repair never replaces an MCP
/// client's study. The chosen result is rebuilt as a normal preview plan.
@MainActor
struct RepairSuggestions: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @Binding var comparison: NSImage?
    @State private var driver = ""
    @State private var step = 0.1
    @State private var pending: DesignStudy?
    struct Option: Identifiable {
        let id: Int
        let value: Double
    }

    @State private var result: (study: DesignStudy, options: [Option])?
    @State private var rendering = false
    @State private var issue: String?

    static func search(_ document: SceneDocument, driver: String, step: Double) throws -> DesignStudy {
        let input: MacCadMCP.Object = ["name":driver, "step":step, "increase":3, "decrease":3]
        let args: MacCadMCP.Object = ["requirements":"saved","drivers":[input],"maxTrials":7, "maxSolutions":3]
        return try DesignStudy(.init(values:args),part:document.part,repairing:true)
    }

    static func options(_ receipt: MacCadMCP.Object) -> [Option] {
        let solutions = receipt["solutions"] as? [MacCadMCP.Object] ?? []
        return solutions.compactMap { item in
            guard let row = item["index"] as? Int,
                  let edits = item["edits"] as? [MacCadMCP.Object], edits.count == 1,
                  let value = edits.first?["to"] as? Double else { return nil }
            return Option(id: row, value: value)
        }
    }

    static func drivers(in manifest: PartManifest) -> [DocumentParameter] {
        (manifest.parameters ?? []).filter { item in
            !manifest.isParameterLocked(item.name) && (try? item.formula.references().isEmpty) == true
        }
    }

    var body: some View {
        let dimensions = Self.drivers(in: document.part.package.manifest)
        if let first = dimensions.first {
            let current = dimensions.first { $0.name == driver } ?? first
            let selection = Binding(get: { current.name }, set: { driver = $0 })
            VStack(alignment:.leading, spacing:7) {
                Divider()
                Label("Find a repair",systemImage:"wrench.adjustable").font(.headline)
                Picker("Dimension",selection:selection) {
                    ForEach(dimensions,id:\.name) { item in Text(item.name).tag(item.name) }
                }.labelsHidden().disabled(pending != nil)
                HStack {
                    Text(current.kind == .length ? "Step (mm)" : current.kind == .angle ? "Step (°)" : "Step")
                    TextField("Step",value:$step,format:.number).textFieldStyle(.roundedBorder)
                        .disabled(pending != nil)
                }
                if let pending {
                    Button("Stop search") { pending.cancel() }
                } else if let result {
                    ForEach(result.options) { option in
                        Button("Preview \(option.value.formatted(.number.precision(.fractionLength(0...6))))") {
                            do {
                                try result.study.preview(option.id, in: document)
                                close()
                            } catch { issue = error.localizedDescription }
                        }
                    }
                    Button(rendering ? "Rendering…" : "Compare with current") {
                        rendering = true
                        issue = nil
                    }.disabled(rendering)
                    .task(id: rendering) {
                        guard rendering else { return }
                        defer { rendering = false }
                        do {
                            let (_, data) = try await result.study.render(indices: result.options.map(\.id),
                                includeBaseline: true, preset: .gallery, in: document)
                            try Task.checkCancellation()
                            guard self.result?.study === result.study else { return }
                            comparison = NSImage(data: data)
                        } catch is CancellationError {} catch { issue = error.localizedDescription }
                    }
                } else {
                    Button("Try up to ±3 steps") { run(current.name) }.disabled(step <= 0)
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
            }
            .onChange(of:driver) { result = nil; issue = nil; comparison = nil }
            .onChange(of:step) { result = nil; issue = nil; comparison = nil }
            .onDisappear { pending?.cancel() }
        }
    }

    private func run(_ name: String) {
        do {
            issue = nil
            let study = try Self.search(document,driver:name,step:step)
            pending = study
            study.start(in:document)
            Task {
                await study.task?.value
                guard pending === study else { return }
                pending = nil
                let summary = study.receipt(in:document.part)
                guard summary["state"] as? String != "canceled" else { return }
                let choices = Self.options(summary)
                if !choices.isEmpty {
                    result = (study, choices)
                } else {
                    issue = summary["error"] as? String ?? "No passing change found in the tested range."
                }
            }
        } catch { issue = error.localizedDescription }
    }
}

/// A private native search leaves the connected MCP client's study intact.
@MainActor private struct OptimizationSheet: View {
    typealias Object = MacCadMCP.Object
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var lower = 1.0
    @State private var upper = 10.0
    @State private var objective = DesignChecks.Metric.volumeMM3
    @State private var direction = "minimize"
    @State private var target = 0.0
    @State private var trials = 64
    @State private var requireSaved = true
    @State private var running = false
    @State private var progress = 0
    @State private var study: DesignStudy?
    @State private var message = ""
    @State private var winner: Int?

    var body: some View {
        let manifest = document.part.package.manifest
        let drivers = RepairSuggestions.drivers(in: manifest)
        VStack(alignment:.leading, spacing:14) {
            Label("Optimize a dimension",systemImage:"scope").font(.title2.bold())
            Text("Search visible geometry for the best measured result. Preview the winner before applying.").foregroundStyle(.secondary)
            Form {
                Picker("Driver",selection:$name) {
                    ForEach(drivers,id:\.name) { d in
                        Text(d.name + (d.kind == .length ? " · mm" : d.kind == .angle ? " · °" : "")).tag(d.name)
                    }
                }
                HStack {
                    TextField("Lower",value:$lower,format:.number)
                    TextField("Upper",value:$upper,format:.number)
                }
                Picker("Objective",selection:$objective) {
                    ForEach(DesignChecks.Metric.allCases.filter { !$0.transmission && $0 != .gapMM },id:\.self) { metric in
                        Text(metric.label.name + " · " + metric.label.unit).tag(metric)
                    }
                }
                Picker("Goal",selection:$direction) {
                    Text("Minimize").tag("minimize")
                    Text("Maximize").tag("maximize")
                    Text("Target").tag("target")
                }.pickerStyle(.segmented)
                if direction == "target" { TextField("Target",value:$target,format:.number) }
                Picker("Trials",selection:$trials) {
                    ForEach([8,32,64,128,256,512],id:\.self) { Text(String($0)).tag($0) }
                }
                if manifest.designRequirements != nil { Toggle("Enforce saved checks",isOn:$requireSaved) }
            }.disabled(running || winner != nil)
            if running { ProgressView(value:Double(progress),total:Double(trials)) }
            Text(message).textSelection(.enabled).monospacedDigit()
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if running {
                    Button("Stop") { study?.cancel() }
                } else if let winner, let study {
                    Button("Edit search") { self.winner = nil; message = "" }
                    Button("Preview best") {
                        do { try study.preview(winner, in:document); dismiss(); close() }
                        catch { message = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Search") { start() }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(22).frame(width:490)
            .onAppear { name = drivers.first?.name ?? "" }
            .onChange(of:name) { _, key in
                if let value = try? manifest.parameterValues()[key]?.studyValue {
                    let half = max(0.1, abs(value) / 5)
                    lower = value - half; upper = value + half
                }
            }
            .onDisappear { if running { study?.cancel() } }
    }

    private func start() {
        let axis: Object = ["name":name,"values":[lower,upper]]
        var args: Object = ["axes":[axis],"objective":objective.rawValue,"direction":direction,"searchTrials":trials]
        if direction == "target" { args["target"] = target }
        if requireSaved && document.part.package.manifest.designRequirements != nil { args["requirements"] = "saved" }
        do {
            let run = try DesignStudy(.init(values:args),part:document.part)
            study = run; running = true; progress = 0; message = ""
            run.start(in:document)
            Task {
                while run.task != nil {
                    progress = run.receipt(in:document.part)["completed"] as? Int ?? 0
                    message = "Measured \(progress) of \(trials)"
                    try? await Task.sleep(for:.milliseconds(150))
                }
                running = false
                let receipt = run.receipt(in:document.part)
                guard receipt["state"] as? String == "completed", let best = receipt["best"] as? Object,
                      let value = (best["values"] as? [Double])?.first, let metrics = best["metrics"] as? Object,
                      let goal = metrics[objective.rawValue] as? Double else {
                    message = receipt["error"] as? String ?? (receipt["state"] as? String == "canceled" ? "Canceled." : "No feasible candidate.")
                    return
                }
                winner = best["index"] as? Int
                message = "\(name) = \(StudySheet.number(value))    ·    \(objective.label.name)  \(StudySheet.number(goal)) \(objective.label.unit)"
            }
        } catch { message = error.localizedDescription }
    }
}
