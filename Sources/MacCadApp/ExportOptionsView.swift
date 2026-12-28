import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI

struct SaveOrExportPanel: View {
    let request: SceneDocument.SaveOrExportRequest
    let choose: (SceneDocument.FileOutput?) -> Void
    @State private var drawing: SceneDocument.DrawingDestination
    @State private var imageSource: SceneDocument.ImageExportSubject
    @CurrentWorkspaceStyle private var style

    init(request: SceneDocument.SaveOrExportRequest, choose: @escaping (SceneDocument.FileOutput?) -> Void) {
        self.request = request; self.choose = choose; _imageSource = State(initialValue: request.preferredImage)
        _drawing = State(initialValue: request.drawings.first ?? .shop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save or Export").font(.title2.weight(.semibold))
                Text(request.documentName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Divider()
            outputRow("Editable MacCad Document", icon: "doc.badge.gearshape",
                      detail: "Keep sketches, dimensions, and feature history.") {
                if request.hasSavedLocation { Button("Save a Copy…") { choose(.saveCopy) } }
                Button(request.hasSavedLocation ? "Save" : "Save…") { choose(.save) }.accessibilityIdentifier("file-output-save")
            }
            Divider()
            outputRow("Other CAD", icon: "cube.transparent",
                      detail: request.exchangeUnavailable ?? "Choose bodies and verify the exported solids.") {
                Button("IGES…") { choose(.iges) }.disabled(!request.allows(.iges)).accessibilityIdentifier("file-output-iges")
                Button("STEP…") { choose(.step) }.disabled(!request.allows(.step)).accessibilityIdentifier("file-output-step")
            }
            Divider()
            outputRow("3D Printing", icon: "printer",
                      detail: request.exchangeUnavailable ?? "Plan plates and check fit, or export a mesh.") {
                Button("Print Studio…") { choose(.printStudio) }
                    .disabled(!request.allows(.printStudio)).accessibilityIdentifier("file-output-print-studio")
                    .help("Review the selected solids, check the printer bed and estimate material")
                Button("STL or 3MF…") { choose(.stl) }.disabled(!request.allows(.stl)).accessibilityIdentifier("file-output-stl")
            }
            if request.includesRebuildIssues {
                Label("Export options list the bodies available to export and any rebuild issues.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            outputRow("Drawing PDF", icon: "doc.richtext",
                      detail: request.drawings.isEmpty ? "Create or import a solid first." : drawing.detail) {
                if !request.drawings.isEmpty {
                    Picker("Drawing type", selection: $drawing) {
                        ForEach(request.drawings, id: \.self) { kind in
                            Text(kind == .exploded ? "Exploded" : kind.rawValue).tag(kind)
                        }
                    }.labelsHidden().fixedSize()
                }
                Button("Review…") { choose(.drawing(drawing)) }
                    .disabled(!request.allows(.drawing(drawing))).accessibilityIdentifier("file-output-drawing")
                    .help("Open the drawing editor to review the sheet before exporting a PDF")
            }
            Divider()
            outputRow("Image", icon: "photo.on.rectangle.angled",
                      detail: request.imageOptions.first { $0.id == imageSource }?.detail ?? "") {
                Picker("Image Source", selection: $imageSource) {
                    ForEach(request.imageOptions) { Text($0.title).tag($0.id) }
                }.labelsHidden().fixedSize().accessibilityIdentifier("file-output-image-source")
                Button("PNG…") { choose(.image(imageSource)) }
                    .disabled(!request.allows(.image(imageSource))).accessibilityIdentifier("file-output-png")
            }
            Divider()
            outputRow("Part Library Backup", icon: "books.vertical",
                      detail: "Review and export all saved library parts as a .maccadlib pack.") {
                Button("Open Library") { choose(.library) }.accessibilityIdentifier("file-output-library")
            }
            Divider()
            HStack { Spacer(); Button("Cancel") { choose(nil) }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 590).background(style.window)
    }

    private func outputRow<Actions: View>(_ name: String, icon: String, detail: String,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(style.linear)
                .frame(width: 33, height: 33).background(style.linear.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions()
        }
    }
}

struct ExportBodyChecklist {
    let scope: SceneDocument.ExportScope
    var query = ""
    var selectedOnly = false
    private(set) var selected: Set<CADID>

    init(scope: SceneDocument.ExportScope) { self.scope = scope; selected = scope.initialSelection }

    var matching: [SceneDocument.ExportScope.Body] {
        let filter = NavigatorFilter(query)
        return scope.bodies.filter { body in
            guard !selectedOnly || selected.contains(body.id) else { return false }
            let visibility = body.visible ? "Visible" : "Hidden"
            return body.assemblyPath.isEmpty
                ? filter.matches(body.label, visibility)
                : filter.matchesAssembly(body.assemblyPath + [body.label], visibility: visibility)
        }
    }

    var chosen: [SceneDocument.ExportScope.Body] { scope.selectedBodies(selected) }
    func selectedCountOutside(_ shown: Set<CADID>) -> Int { selected.subtracting(shown).count }
    mutating func reviewSelection() { query = ""; selectedOnly = true }
    mutating func setSelection(_ ids: Set<CADID>, included: Bool) {
        if included { selected.formUnion(ids) } else { selected.subtract(ids) }
    }
}

struct ExportOptionsView: View {
    private enum Mode: Hashable { case visible, isolated, chosen }
    private struct ShellCheck: Hashable { let bodyIDs: [CADID]; let attempt: Int }
    private struct STEPCheck: Hashable { let id = UUID(); let bodyIDs: [CADID]; let asZIP, preserveAssembly: Bool }

    let request: SceneDocument.ExportRequest
    let inspect: ([CADID]) async throws -> SceneDocument.STLShellReview
    let verifySTEP: ([CADID], Bool, Bool) async throws -> SceneDocument.STEPPreparation
    let chooseFile: (SceneDocument.ExchangeSaveJob) -> Void; let cancel: () -> Void
    @CurrentWorkspaceStyle private var style
    @State private var mode: Mode; @State private var checklist: ExportBodyChecklist
    @State private var threeMF = false
    @State private var arrange = false
    @State private var plate = PrintPlateFields()
    @State private var stlMode: PrintingSTLExport.Mode = .perBody; @State private var stlQuality: STLQuality = .standard
    @State private var review: SceneDocument.STLShellReview?; @State private var reviewError: String?
    @State private var acknowledged = false; @State private var attempt = 0; @State private var prefersSTEPSet = false
    @State private var keepTree = false
    @State private var pendingSTEP: STEPCheck?; @State private var verifiedSTEP: SceneDocument.STEPPreparation?; @State private var stepError: String?
    @FocusState private var filtering: Bool

    init(request: SceneDocument.ExportRequest, inspect: @escaping ([CADID]) async throws -> SceneDocument.STLShellReview,
         verifySTEP: @escaping ([CADID], Bool, Bool) async throws -> SceneDocument.STEPPreparation,
         chooseFile: @escaping (SceneDocument.ExchangeSaveJob) -> Void,
         cancel: @escaping () -> Void) {
        self.request = request; self.inspect = inspect; self.verifySTEP = verifySTEP
        self.chooseFile = chooseFile; self.cancel = cancel
        let useChecklist = request.scope.visible.isEmpty || request.format == .stl && !request.scope.initialSelection.isEmpty
        _mode = State(initialValue: useChecklist ? .chosen : .visible)
        _checklist = State(initialValue: ExportBodyChecklist(scope: request.scope))
    }

    var body: some View {
        let scope = request.scope, visible = scope.visibleBodies, isolated = scope.isolatedBodies
        let items = switch mode { case .visible: visible; case .isolated: isolated; case .chosen: checklist.chosen }
        let ids = items.map(\.id)
        let needsZIP = items.count > GeometryService.maximumVerifiedSTEPExchangeBodies
        let stepZIP = request.format == .step && !request.isIGES && (needsZIP || prefersSTEPSet)
        let canGroup = request.format == .step && !request.isIGES && !stepZIP && items.contains { !$0.stepGroups.isEmpty }
        let preserve = canGroup && keepTree
        let arranged = threeMF && arrange
        let layout = arranged && !items.isEmpty ? Result { try plate.layout(items) } : nil
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: ids, stlMode: threeMF ? .threeMF : stlMode, stlQuality: stlQuality,
                                                review: review, acknowledged: acknowledged, stepPreparation: verifiedSTEP, stepZIP: stepZIP, preserveAssembly: preserve,
                                                plate: try? layout?.get())
        let check = request.format == .stl && !arranged && job.stlMode.checksShells && items.count > 1
            ? ShellCheck(bodyIDs: ids, attempt: attempt) : nil
        let unionTooLarge = request.format == .stl && job.stlMode == .nativeUnion
            && items.count > PrintingSTLExport.maximumUnionBodies
        return VStack(alignment: .leading, spacing: 12) {
            Text(request.format == .step ? "Export \(request.exchangeName)" : "Export STL or 3MF").font(.headline)
            if request.format == .stl {
                Picker("Format", selection: $threeMF) {
                    Text("STL").tag(false)
                    Text("3MF").tag(true)
                }.pickerStyle(.segmented).accessibilityIdentifier("print-format")
                if threeMF {
                    Picker("Placement", selection: $arrange) {
                        Text("As assembled").tag(false)
                        Text("Arrange on plate").tag(true)
                    }.pickerStyle(.segmented)
                    Text(arrange ? "Separate objects on one bed. The assembly stays unchanged."
                         : "Keep object names, colors and assembled positions in millimeters.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("STL coordinates are written in millimeters.").font(.callout).foregroundStyle(.secondary)
                }
                meshQuality
                if !threeMF && items.count > 1 { printingModes }
            }
            Picker("Export scope", selection: $mode) {
                Text("All Visible (\(visible.count))").tag(Mode.visible)
                if !isolated.isEmpty { Text("Isolated Bodies (\(isolated.count))").tag(Mode.isolated) }
                Text("Choose Bodies (\(checklist.selected.count))").tag(Mode.chosen)
            }
            .pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if mode == .chosen { bodyList }
                    if items.isEmpty {
                        Text(mode == .visible ? "No bodies are visible." : "Choose at least one body to export.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else { scopeSummary(items) }
                    if unionTooLarge {
                        Text("Choose at most \(PrintingSTLExport.maximumUnionBodies) bodies for a native union.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let check { shellReview(for: check) }
                    if let layout { PrintPlatePreview(fields: $plate, result: layout, items: items) }
                    if request.format == .step, !items.isEmpty {
                        if request.isIGES {
                            Text("Up to 256 assembled solids. IGES omits names, colors and groups.").font(.callout)
                        } else if !needsZIP {
                            Toggle("Include body manifest in a STEP ZIP", isOn: $prefersSTEPSet)
                        }
                        if canGroup {
                            Toggle("Preserve assembly tree", isOn:$keepTree)
                                .help("Keep native components and imported branches with their assembled geometry. Verify the exported product tree.")
                        }
                        if stepZIP { STEPSetSummary(plan: STEPSet(items)) }
                        stepReview(for: job)
                    }
                    if !scope.problems.isEmpty {
                        Label("Some features failed or are blocked.", systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.semibold))
                        ForEach(Array(scope.problems.enumerated()), id: \.offset) { _, problem in
                            Text(problem).font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .frame(maxHeight: 272)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                if request.format == .step, !job.hasPreparedSTEP {
                    if pendingSTEP != nil {
                        Button("Stop Verification") { pendingSTEP = nil }
                    } else {
                        Button(stepZIP ? "Verify STEP Set" : "Verify \(request.exchangeName)") {
                            stepError = nil
                            pendingSTEP = STEPCheck(bodyIDs: ids, asZIP: stepZIP, preserveAssembly: preserve)
                        }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(items.isEmpty)
                    }
                } else {
                    Button(stepZIP && scope.problems.isEmpty ? "Save STEP ZIP…" : saveTitle) { chooseFile(job) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(items.isEmpty || unionTooLarge || !job.hasCurrentShellReview || (arranged && job.plate == nil))
                }
            }
        }
        .padding(18).frame(width: 450)
        .background(style.window)
        .task(id: check) {
            review = nil; reviewError = nil; acknowledged = false
            guard let check else { return }
            do {
                let result = try await inspect(check.bodyIDs)
                try Task.checkCancellation()
                review = result
            } catch is CancellationError {
            } catch { if !Task.isCancelled { reviewError = error.localizedDescription } }
        }
        .onChange(of: stepZIP) { resetSTEP() }
        .onChange(of: preserve) { resetSTEP() }
        .onChange(of: ids) { resetSTEP() }
        .task(id: pendingSTEP) {
            guard let check = pendingSTEP else { return }
            do {
                let result = try await verifySTEP(check.bodyIDs, check.asZIP, check.preserveAssembly)
                try Task.checkCancellation()
                guard pendingSTEP == check else { return }
                verifiedSTEP = result; pendingSTEP = nil
            } catch {
                guard pendingSTEP == check, !Task.isCancelled else { return }
                if !(error is CancellationError) { stepError = error.localizedDescription }
                pendingSTEP = nil
            }
        }
    }

    private func resetSTEP() { pendingSTEP = nil; verifiedSTEP = nil; stepError = nil }

    private var saveTitle: String {
        if !request.scope.problems.isEmpty { return "Export Valid Bodies…" }
        return request.format == .step ? "Save \(request.exchangeName)…" : threeMF ? "Save 3MF…" : "Choose File…"
    }

    @ViewBuilder private func stepReview(for job: SceneDocument.ExchangeSaveJob) -> some View {
        if pendingSTEP != nil {
            ProgressView("Writing and reading back \(request.exchangeName)…").controlSize(.small).font(.caption)
        } else if let stepError {
            Label(stepError, systemImage: "exclamationmark.circle").font(.callout)
        } else if let receipt = verifiedSTEP, job.hasPreparedSTEP {
            let size = ByteCountFormatter.string(fromByteCount: Int64(receipt.byteCount), countStyle: .file)
            VStack(alignment: .leading, spacing: 4) {
                Label("\(request.exchangeName) verified · \(receipt.occurrenceCount) bodies · \(size)", systemImage: "checkmark.circle")
                    .font(.callout.weight(.semibold))
                Text(request.isIGES ? "Read back in millimeters with matching bounds, area and volume." : "Read back as valid millimeter solids with matching bounds, volume, and supported names and colors.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var meshQuality: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Mesh Quality", selection: $stlQuality) {
                Text("Standard").tag(STLQuality.standard); Text("Fine").tag(STLQuality.fine)
            }.pickerStyle(.segmented).accessibilityIdentifier("stl-mesh-quality")
            Text(stlQuality == .standard ? "Fewer triangles for smaller files and everyday prints."
                 : "Smoother curves with more triangles and larger files.").font(.callout)
            Text("Target deflection  ·  \(stlQuality.linearDeflectionMM.formatted()) mm linear  ·  \(stlQuality.angularDeflectionRadians.formatted()) rad angular")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var printingModes: some View {
        let description = switch stlMode {
        case .threeMF: "One 3MF with a separate object for each body."
        case .perBody: "One STL per body in a ZIP archive."
        case .separateShells: "One STL containing all selected bodies as separate shells."
        case .nativeUnion: "One STL after joining connected material. Disconnected solids stay separate."
        }
        return VStack(alignment: .leading, spacing: 5) {
            Picker("Output Files", selection: $stlMode) {
                Text("Per-body ZIP").tag(PrintingSTLExport.Mode.perBody)
                Text("Separate shells").tag(PrintingSTLExport.Mode.separateShells)
                Text("Native union").tag(PrintingSTLExport.Mode.nativeUnion)
            }.pickerStyle(.segmented)
            Text(description).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func shellReview(for check: ShellCheck) -> some View {
        if let review, review.bodyIDs == check.bodyIDs, review.requestID == request.id {
            if review.report.needsAcknowledgment {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Review shell warnings", systemImage: "exclamationmark.triangle")
                        .font(.callout.weight(.semibold))
                    ForEach(Array(review.report.sample.enumerated()), id: \.offset) { _, pair in
                        let relationship = switch pair.finding {
                        case .contact: "Touch or nearly touch"
                        case .overlap: "Overlap"
                        case .containment: "Coincide or contain one another"
                        case .unverified: "Clearance could not be verified"
                        }
                        Text("\(pair.first) / \(pair.second) · \(relationship)").font(.caption)
                    }
                    let remaining = review.report.findingCount - review.report.sample.count
                    if remaining > 0 { Text("\(remaining) additional pairs with warnings").font(.caption) }
                    if review.report.omittedChecks > 0 {
                        Text("\(review.report.omittedChecks) nearby pairs exceed the check limit.").font(.caption)
                    }
                    Toggle("Export these shells together anyway", isOn: $acknowledged).toggleStyle(.checkbox)
                }
            } else {
                Label("No contacting or overlapping shells found", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if let reviewError {
            VStack(alignment: .leading, spacing: 5) {
                Text(reviewError).font(.callout).foregroundStyle(.secondary)
                Button("Retry Shell Check") { attempt += 1 }
            }
        } else {
            ProgressView("Checking shell contact and overlap…").controlSize(.small).font(.caption)
        }
    }

    private var bodyList: some View {
        let matches = checklist.matching, matchingIDs = Set(matches.map(\.id))
        let outside = checklist.selectedCountOutside(matchingIDs)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Filter bodies", text: $checklist.query, prompt: Text("Filter bodies"))
                    .textFieldStyle(.roundedBorder).focused($filtering).onSubmit { filtering = false }
                if !checklist.query.isEmpty {
                    Button { checklist.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear Body Filter")
                }
                Toggle("Selected only", isOn: $checklist.selectedOnly).toggleStyle(.checkbox)
            }
            HStack {
                if !matches.isEmpty {
                    Text("\(matches.count) \(matches.count == 1 ? "body" : "bodies") shown").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select Shown") { checklist.setSelection(matchingIDs, included: true) }
                    .disabled(matchingIDs.isSubset(of: checklist.selected))
                Button("Clear Shown") { checklist.setSelection(matchingIDs, included: false) }
                    .disabled(matchingIDs.isDisjoint(with: checklist.selected))
            }
            .font(.caption)
            if outside > 0 {
                HStack {
                    Text("\(outside) selected outside the filter").foregroundStyle(.secondary)
                    Spacer()
                    Button("Review Selection") { filtering = false; checklist.reviewSelection() }
                }.font(.caption)
            }
            Group {
                if matches.isEmpty {
                    Text(checklist.selectedOnly && checklist.selected.isEmpty ? "No selected bodies." : "No bodies match the filter.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(matches) { body in
                                let breadcrumb = body.assemblyPath.joined(separator: " › ")
                                Toggle(isOn: Binding(get: { checklist.selected.contains(body.id) },
                                                     set: { checklist.setSelection([body.id], included: $0) })) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(body.label).lineLimit(1).truncationMode(.middle)
                                            if !breadcrumb.isEmpty {
                                                Text(breadcrumb)
                                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                            }
                                        }
                                        Spacer()
                                        if !body.visible { Text("Hidden").font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .help(breadcrumb.isEmpty ? body.label : "\(body.label)\n\(breadcrumb)")
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(height: min(224, CGFloat(checklist.scope.bodies.reduce(16) { $0 + ($1.assemblyPath.isEmpty ? 28 : 40) })), alignment: .top)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func scopeSummary(_ bodies: [SceneDocument.ExportScope.Body]) -> some View {
        let hidden = bodies.count { !$0.visible }
        let reading = MeasurementReading(mode: .volume, magnitude: bodies.reduce(0.0) { $0 + $1.properties.volume }).formatted(in: request.displayUnit)
        return HStack {
            Text("\(bodies.count) \(bodies.count == 1 ? "body" : "bodies") to export" + (hidden == 0 ? "" : " · \(hidden) hidden"))
            Spacer()
            Text(bodies.count == 1 ? "Volume \(reading)" : "Volume (sum) \(reading)").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

private struct STEPSetSummary: View {
    let plan: STEPSet

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("STEP ZIP · \(plan.files.count) \(plan.files.count == 1 ? "file" : "files") + manifest.json",
                  systemImage: "archivebox").font(.callout.weight(.semibold))
            ForEach(plan.files, id: \.name) { file in
                HStack {
                    Text(file.name)
                    Spacer()
                    Text("\(file.bodies.count) \(file.bodies.count == 1 ? "body" : "bodies")").foregroundStyle(.secondary)
                }.font(.caption.monospacedDigit())
            }
            Text("Up to \(STEPSet.maximumBodiesPerFile) bodies per file. Import all files at the same origin in millimeters. The manifest maps STEP names to MacCad bodies.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }
}
