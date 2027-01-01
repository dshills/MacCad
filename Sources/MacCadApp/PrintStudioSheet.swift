import SwiftUI
import MacCadCore
import MacCadPersistence
import MacCadSketch
import UniformTypeIdentifiers

extension SceneDocument.ExportScope {
    // nil follows visibility. An empty explicit set must never widen to all solids.
    var initialPrintSelection: Set<CADID>? {
        if !initialSelection.isEmpty {
            return initialSelection.intersection(visibleBodies.lazy.map(\.id))
        }
        return isolatedBodyIDs.isEmpty ? nil : Set(isolatedBodies.map(\.id))
    }

    func printScopeLabel(_ selection: Set<CADID>?) -> String {
        guard let selection else {
            let count = visibleBodies.count
            return count == 1 ? "1 visible solid" : "All \(count) visible solids"
        }
        let items = selectedBodies(selection)
        guard !items.isEmpty else { return "Choose solids" }
        if items.count == 1 { return "\(items[0].label) only" }
        return "\(items.count) selected solids"
    }
}

extension PrintStudio.Report {
    /// Keep unresolved mesh failures in scope even when there is no placement.
    func findingOrder(on page: Int) -> [Int] {
        let here = Set(placements.lazy.filter { $0.plate == page }.map(\.body))
        return findings.indices.filter { here.contains(findings[$0].body) }
             + findings.indices.filter { !here.contains(findings[$0].body) }
    }
}

struct PrintStudioSheet: View {
    @ObservedObject var document:SceneDocument
    @CurrentWorkspaceStyle private var style
    @Environment(\.dismiss) private var dismiss
    @State private var printer = PrinterLibrary.saved.first ?? PrinterProfile.presets[0]
    @State private var mode = PrintStudio.Orientation.automatic
    @State private var overrides = [CADID:PrintStudio.Orientation]()
    @State private var assembled = false
    @State private var quality = STLQuality.standard
    @State private var loadAxis = -1
    @State private var page = 1
    @State private var inspect = false
    @State private var top = false
    @State private var selected: Set<CADID>?
    @State private var focus: CADID?
    @State private var reviewed: (request: Request, snapshot: PrintReviewSnapshot)?
    @State private var notice: String?
    @State private var planning = false
    @State private var reliability = false
    @State private var maker = false
    @State private var settings = false
    @State private var choose = false
    @State private var kit = false
    @State private var confirm: Int?
    @State private var saved = PrinterLibrary.saved
    @State private var retry = UUID()

    init(document: SceneDocument) {
        self.document = document
        _selected = State(initialValue: document.exportScope().initialPrintSelection)
    }

    private struct Request: Equatable {
        let printer:PrinterProfile, mode:PrintStudio.Orientation, assembled:Bool, quality:STLQuality
        let overrides:[CADID:PrintStudio.Orientation], load:Int, selected:Set<CADID>?, kit:Bool, revision:UInt64, evaluation:UUID, retry:UUID
    }
    private var request: Request {
        .init(printer:printer,mode:mode,assembled:assembled,quality:quality,overrides:overrides,load:loadAxis,selected:selected,
              kit:kit,revision:document.part.package.manifest.revision,evaluation:document.part.evaluationID,retry:retry)
    }
    private var busy:Bool { planning || document.isExporting }
    // Hide the previous plan immediately when scope changes, before the next task starts.
    private var review: PrintReviewSnapshot? {
        guard let reviewed, reviewed.request == request else { return nil }
        return reviewed.snapshot
    }
    private var dark:Color { Color(red:0.048,green:0.076,blue:0.118) }
    private var accent:Color { Color(red:0.35,green:0.94,blue:0.79) }
    private var scope:SceneDocument.ExportScope { document.exportScope() }

    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Image(systemName:"printer.fill").font(.title2).foregroundStyle(.teal)
                Text("Print Studio").font(.title2.weight(.semibold))
                Spacer()
                Button("Print Reliability…",systemImage:"touchid") { reliability = true }
                    .help("Record a printer fingerprint and compare virtual prints across six directions.")
                    .disabled(busy || review?.plan.report.placements.isEmpty != false)
                Picker("Project",selection:$kit) {
                    Text("Model").tag(false)
                    Text("Calibration kit").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(document.isExporting)
            }.padding(16)
            Divider()
            HStack(spacing:0) {
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        profileControls
                        Divider()
                        if kit {
                            Text("Find a reliable fit").font(.headline)
                            Text("Print the gauges together. Try the key, shaft, rotors, clips and threads. Record the best clearances in Printer & material.").font(.callout)
                            Text("The gauges intentionally test tight gaps and unsupported spans. Keep their positions together.").foregroundStyle(.secondary)
                        } else { modelControls }
                        if let review {
                            Divider()
                            summary(review.plan.report)
                        }
                    }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(width:262)
                Divider()
                stage
                Divider()
                sidebar.frame(width:225)
            }.disabled(document.isExporting)
            Divider()
            HStack {
                if let notice { Text(notice).lineLimit(3).help(notice).foregroundStyle(.secondary) }
                else { Text("Review supports, adhesion and material in your slicer.").foregroundStyle(.secondary) }
                Spacer()
                if document.isExporting { Button("Cancel export") { document.cancelExport() } }
                else {
                    Button("Save plate…") { export(page) }.disabled(!canExport || page == 0)
                    Button("Export print kit…") { export(-1) }.buttonStyle(.borderedProminent).disabled(!canExport)
                }
            }.font(.callout).padding(14)
        }
        .frame(minWidth:940,idealWidth:1100,minHeight:610,idealHeight:710)
        .drawingWindowBackground(style)
        .onChange(of:document.part.evaluationID) { _,_ in reliability = false; overrides.removeAll() }
        .task(id:request) { await refresh(request) }
        .sheet(isPresented:$reliability) {
            if let review {
                PrintReliabilitySheet(document:document,snapshot:review,focus:focus) { direction in
                    mode = direction
                    overrides.removeAll()
                    reliability = false
                }
            } else {
                Button("Print plan changed · Close") { reliability = false }.padding(32)
            }
        }
        .sheet(isPresented:$maker) {
            MakerToolsSheet(document:document,widthMM:printer.width,depthMM:printer.depth,heightMM:printer.height,
                marginMM:printer.margin,clearanceMM:printer.clearance,holeAllowanceMM:printer.holeAllowance,
                slidingMM:printer.sliding,snapMM:printer.snap,bodyID:focus) { dismiss() }
        }
        .sheet(isPresented:$settings) {
            PrinterSettingsPanel(profile:printer,onSave: { p in
                saved = PrinterLibrary.saved
                printer = p
            })
        }
        .sheet(isPresented:$choose) {
            PrintSelection(scope:scope,selected:selected) { selected = $0 }
        }
        .confirmationDialog("Export with flagged areas?",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm = nil}}),
                            titleVisibility:.visible,presenting:confirm) { n in
            Button("Continue to save") { save(n) }
        } message: { _ in Text("Inspect the warnings on the plate first. Review supports and clearances in your slicer.") }
    }
    private var canExport:Bool { !busy && review?.plan.report.blocked == false }
    private var profileControls: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("PRINTER").font(.caption.bold()).foregroundStyle(.secondary)
            Menu {
                if !saved.isEmpty {
                    Section("Saved") { ForEach(saved.indices,id:\.self) { i in
                        Button(saved[i].name+" · "+saved[i].material) { printer = saved[i] }
                    } }
                }
                Section("Starting profiles") {
                    ForEach(PrinterProfile.presets,id:\.name) { p in Button(p.name) { printer = p } }
                }
            } label: { Text(printer.name) }
            Text("\(mm(printer.width)) × \(mm(printer.depth)) × \(mm(printer.height)) mm").font(.headline.monospacedDigit())
            Text("\(printer.material) · \(mm(printer.nozzle)) mm nozzle · \(mm(printer.layer)) mm layer").foregroundStyle(.secondary)
            Button("Printer & material…",systemImage:"slider.horizontal.3") { settings = true }
        }
    }
    private var modelControls:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("LAYOUT").font(.caption.bold()).foregroundStyle(.secondary)
            scopeControls
            Toggle("Print in place",isOn:$assembled)
                .help("Keep the assembly together and check the gaps. Clear to lay each solid down separately.")
            Picker("Orientation",selection:$mode) {
                ForEach(PrintStudio.Orientation.allCases,id:\.self) { Text($0.label).tag($0) }
            }.pickerStyle(.menu)
            if !assembled && !overrides.isEmpty {
                Button("Clear individual orientations (\(overrides.count))") { overrides.removeAll() }.font(.caption)
            }
            Picker("Mesh",selection:$quality) {
                Text("Standard").tag(STLQuality.standard)
                Text("Fine").tag(STLQuality.fine)
            }
            Picker("Pull axis",selection:$loadAxis) {
                Text("Unspecified").tag(-1)
                ForEach(0..<3,id:\.self) { Text(["X","Y","Z"][$0]).tag($0) }
            }.help("Warn when the nominated tensile load crosses layers.")
            Button("Make It Fit & Maker Tools…",systemImage:"hammer") { maker = true }
                .disabled(document.part.active.isEmpty || busy)
            Button("Manufacturing Checks…") {
                var s = ManufacturingChecks.Settings.defaults(for:.fdm)
                s.minimumWall = 2*printer.nozzle; s.minimumClearance = printer.clearance; s.overhangAngle = printer.overhang
                dismiss(); document.beginManufacturingChecks(settings:s)
            }.help("Check the original model and preview supported feature corrections.").disabled(!document.canBeginManufacturingChecks || busy)
        }
    }
    private var scopeControls: some View {
        let model = scope
        let label = model.printScopeLabel(selected)
        return Menu {
            Button(model.printScopeLabel(nil)) { selected = nil }
            if let initial = model.initialPrintSelection, !initial.isEmpty {
                Button(model.printScopeLabel(initial)) { selected = initial }
            }
            Divider()
            Button("Choose solids…") { choose = true }
        } label: {
            Label(label, systemImage: "cube").lineLimit(1).truncationMode(.middle)
        }
        .help("Print scope · \(label). Choose which solids to place.")
        .accessibilityLabel("Print scope").accessibilityValue(label)
        .accessibilityIdentifier("print-scope")
    }

    private func summary(_ r:PrintStudio.Report) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text("PLAN TOTAL · \(r.plateCount) \(r.plateCount == 1 ? "PLATE" : "PLATES")")
                .font(.caption.bold()).foregroundStyle(.secondary)
            Text(String(format:"%.1f–%.1f g",r.lowGrams,r.highGrams)).font(.title2.monospacedDigit().weight(.medium))
            Text(String(format:"$%.2f–$%.2f at $%.2f/kg",r.lowCost,r.highCost,printer.pricePerKg)).monospacedDigit()
            Text("15–100% core fill. Excludes supports and waste.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var stage:some View {
        ZStack {
            dark
            if let snapshot = review {
                let job = snapshot.plan
                VStack(spacing:0) {
                    HStack {
                        Picker("Plate",selection:$page) {
                            if job.report.placements.contains(where:{$0.plate == 0}) { Text("Oversize").tag(0) }
                            ForEach(0..<job.report.plateCount,id:\.self) { i in Text("Plate \(i+1) / \(job.report.plateCount)").tag(i+1) }
                        }.labelsHidden().fixedSize().onChange(of:page) { _,_ in
                            if job.report.placements.first(where:{$0.body==focus})?.plate != page { focus = nil }
                        }
                        Spacer()
                        Button { top.toggle() } label: { Image(systemName:top ? "cube":"square.grid.3x3") }.help("Top or isometric")
                        Toggle("Inspect",isOn:$inspect).toggleStyle(.button).tint(.teal)
                    }.padding(14)
                    if job.report.placements.contains(where:{$0.plate == page}) {
                        PrintBedPreview(job:job,page:page,inspect:inspect,focus:focus,top:top) { focus = $0 }
                            .id("\(snapshot.id)-\(page)-\(inspect)-\(top)-\(String(describing:focus))")
                            .accessibilityLabel("Plate \(page), drag to orbit, double-click a solid to focus")
                    } else {
                        Spacer()
                        Label("No verified meshes",systemImage:"exclamationmark.triangle")
                        Spacer()
                    }
                    HStack {
                        if let focus {
                            Text(job.report.placements.first(where:{$0.body==focus})?.name ?? "Selected part").lineLimit(1)
                            Spacer()
                            Button("Show plate") { self.focus = nil }
                        } else {
                            Text(inspect ? "Mint · clear    Gold · review    Orange · overhang" : "Drag to orbit  ·  Scroll to zoom  ·  Double-click to isolate")
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(14)
                }.environment(\.colorScheme,.dark)
            } else if planning {
                VStack(spacing:14) { ProgressView(); Text(kit ? "Building fit gauges…" : "Checking solids and comparing orientations…") }
                    .foregroundStyle(.white).environment(\.colorScheme,.dark)
            } else {
                VStack(spacing:16) {
                    Image(systemName:"cube.transparent").font(.largeTitle).foregroundStyle(accent)
                    Text(notice ?? "Select solids to prepare a plate.").multilineTextAlignment(.center).foregroundStyle(.white)
                    Button("Try again") { retry = UUID() }
                }.padding()
            }
        }.frame(minWidth:440)
    }

    private var sidebar:some View {
        VStack(alignment:.leading,spacing:0) {
            if let r = review?.plan.report {
                VStack(alignment:.leading,spacing:6) {
                    Text("WHOLE PLAN").font(.caption.bold()).foregroundStyle(.secondary)
                    Label(r.blocked ? "Needs changes" : r.findings.isEmpty ? "Mesh verified" : "Review before slicing",
                          systemImage:r.blocked ? "exclamationmark.octagon.fill" : r.findings.isEmpty ? "checkmark.seal.fill":"exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(r.blocked ? Color.red : r.findings.isEmpty ? .teal:.orange)
                    Text("\(r.placements.count) \(r.placements.count == 1 ? "solid" : "solids") · \(r.findings.count) \(r.findings.count == 1 ? "finding" : "findings")").foregroundStyle(.secondary)
                }.padding(14)
                Divider()
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:10) {
                        if let focus, let part = r.placements.first(where:{$0.body == focus}) {
                            Text(part.name).font(.headline)
                            Text("\(mm(part.size.x)) × \(mm(part.size.y)) × \(mm(part.size.z)) mm")
                            Text(part.pose.orientation.label+" · \(part.triangleCount) triangles").font(.caption)
                            if !kit {
                                if !assembled {
                                    Picker("This part",selection:Binding(get:{overrides[focus]},set:{overrides[focus] = $0})) {
                                        Text("Use layout").tag(nil as PrintStudio.Orientation?)
                                        ForEach(PrintStudio.Orientation.allCases,id:\.self) { Text($0.label).tag(Optional($0)) }
                                    }
                                }
                                Text(assembled ? "ASSEMBLED OPTIONS" : "ORIENTATION OPTIONS").font(.caption.bold()).foregroundStyle(.secondary)
                                ForEach(part.options,id:\.orientation) { item in
                                    HStack {
                                        Text(item.orientation.label)
                                        Spacer()
                                        Text(item.fits ? "\(mm(item.overhangMM2)) mm²" : "Too large")
                                    }.font(.caption.monospacedDigit())
                                }
                                Text("Downward area by orientation. Choose one on the left.").font(.caption).foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                        ForEach(r.findingOrder(on: page),id:\.self) { i in
                            let finding = r.findings[i]
                            let placement = r.placements.first { $0.body == finding.body }
                            Button {
                                if let placed = placement {
                                    page = placed.plate; focus = placed.body; inspect = true
                                } else if !kit { document.selectBody(finding.body); document.fitSelection(); dismiss() }
                            } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    HStack {
                                        Text(finding.kind.capitalized).bold()
                                        Spacer()
                                        if let v = finding.value {
                                            Text(mm(v)+(finding.kind == "overlap" ? " mm³" : ["overhang","adhesion"].contains(finding.kind) ? " mm²" : " mm"))
                                        }
                                    }.foregroundStyle(["oversize","mesh","overlap"].contains(finding.kind) ? Color.red : Color.orange)
                                    if let placement {
                                        Label(placement.plate == 0 ? "Oversize" : "Plate \(placement.plate)",
                                              systemImage: placement.plate == page ? "scope" : "arrow.up.right")
                                            .font(.caption.bold()).foregroundStyle(.secondary)
                                    }
                                    Text(placement?.name ?? "Inspect model").fontWeight(.medium)
                                    Text(finding.message).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(9)
                                    .background(.quaternary.opacity(finding.body == focus ? 1:0.35),in:RoundedRectangle(cornerRadius:9))
                            }.buttonStyle(.plain).font(.callout)
                                .accessibilityHint(placement == nil ? "Inspect in the model" : "Show the affected part on its plate")
                        }
                        Text("PLATE CONTENTS").font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(r.placements.filter{$0.plate==page},id:\.body) { item in
                            Button { focus = item.body } label: {
                                Label(item.name,systemImage:"cube").frame(maxWidth:.infinity,alignment:.leading)
                            }.buttonStyle(.plain)
                        }
                    }.padding(12)
                }
            } else { Text("Inspection").font(.headline).padding(); Spacer() }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func mm(_ v:Double) -> String { v.formatted(.number.precision(.fractionLength(0...3))) }

    private func refresh(_ query:Request) async {
        reviewed = nil; planning = true; notice = nil; focus = nil; confirm = nil
        defer { if !Task.isCancelled { planning = false } }
        do {
            try await Task.sleep(for:.milliseconds(140))
            let printJob:PrintStudio
            if query.kit { printJob = try await PrintCalibration.plan(query.printer,geometry:document.geometry) }
            else {
                let current = scope
                let parts = query.selected.map { current.selectedBodies($0) } ?? current.visibleBodies
                guard current.problems.isEmpty else { throw SketchError.invalid(current.problems.joined(separator:"\n")) }
                guard !parts.isEmpty, parts.count == (query.selected?.count ?? parts.count) else {
                    throw SketchError.invalid("Check the print scope. Choose solids in Layout to prepare a plate.")
                }
                printJob = try await PrintStudio.plan(parts.map(\.printingBody),printer:query.printer,orientation:query.mode,
                    assembled:query.assembled,quality:query.quality,geometry:document.geometry,loadAxis:query.load < 0 ? nil : query.load,
                    overrides:query.assembled ? [:] : query.overrides.filter { pair in parts.contains(where:{$0.id == pair.key}) })
            }
            try Task.checkCancellation()
            guard query == request else { return }
            let snapshot = PrintReviewSnapshot(printJob,revision:query.revision,evaluationID:query.evaluation,calibration:query.kit)
            try snapshot.validate(document)
            page = printJob.report.placements.contains(where:{$0.plate == 0}) ? 0 : 1
            reviewed = (query, snapshot)
        } catch { if !Task.isCancelled { notice = error.localizedDescription } }
    }
    private func export(_ n:Int) {
        if review?.plan.report.findings.isEmpty == true { save(n) } else { confirm = n }
    }
    private func save(_ n:Int) {
        guard canExport, let review else { return }
        let panel = NSSavePanel(), ext = n < 0 ? "zip" : "3mf"
        panel.nameFieldStringValue = (n < 0 ? "Print kit" : "Plate \(n)")+"."+ext
        panel.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await document.exportPrintStudio(review,to:url,plate:n < 0 ? nil:n,replace:true)
                notice = "Saved \(url.lastPathComponent)"
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct PrintSelection:View {
    let scope:SceneDocument.ExportScope
    @State var selected:Set<CADID>?
    let apply:(Set<CADID>?)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var body:some View {
        let ids = selected ?? Set(scope.visibleBodies.map(\.id))
        VStack {
            HStack {
                Text("Choose solids").font(.headline)
                Spacer()
                Button("Visible") { selected = nil }
                Button("Selection") { selected = scope.initialSelection }.disabled(scope.initialSelection.isEmpty)
                Button("None") { selected = [] }
            }
            TextField("Filter by name",text:$search)
            List(scope.bodies.filter{search.isEmpty || $0.label.localizedCaseInsensitiveContains(search)},id:\.id) { piece in
                Toggle(piece.label,isOn:Binding(get:{ids.contains(piece.id)},set:{ include in
                    var s = selected ?? ids; if include { s.insert(piece.id) } else { s.remove(piece.id) }; selected = s
                }))
            }
            HStack {
                Text("\(ids.count) solids"); Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Plan") { apply(selected);dismiss() }.keyboardShortcut(.defaultAction).disabled(ids.isEmpty)
            }
        }.frame(width:420,height:420).padding()
    }
}

private struct PrinterSettingsPanel:View {
    @State var profile:PrinterProfile
    let onSave:(PrinterProfile)->Void
    @Environment(\.dismiss) private var dismiss
    @State private var error:String?
    @State private var confirm:Bool = false
    @State private var remove:Bool = false
    private func field(_ title:String,_ value:Binding<Double>) -> some View {
        TextField(title,value:value,format:.number.precision(.fractionLength(0...4))).monospacedDigit()
    }
    var body:some View {
        VStack {
            Text("Printer & material").font(.title2.bold())
            Form {
                Section("Build volume · mm") {
                    TextField("Printer",text:$profile.name)
                    field("Width", $profile.width); field("Depth",$profile.depth); field("Height",$profile.height)
                    field("Edge margin",$profile.margin); field("Part spacing",$profile.gap)
                }
                Section("Material") {
                    Picker("Filament",selection:Binding(get:{profile.material},set:{ s in
                        profile.material = s; profile.calibrated = false
                        profile.density = ["PLA":1.24,"PETG":1.27,"ABS":1.04,"TPU":1.21,"ASA":1.07][s] ?? profile.density
                    })) {
                        ForEach(["PLA","PETG","ABS","TPU","ASA","Custom"],id:\.self) { Text($0).tag($0) }
                        if !["PLA","PETG","ABS","TPU","ASA","Custom"].contains(profile.material) {
                            Text(profile.material).tag(profile.material)
                        }
                    }
                    TextField("Material name",text:$profile.material)
                    field("Density · g/cm³",$profile.density);field("Price · $/kg",$profile.pricePerKg)
                    field("Nozzle · mm",$profile.nozzle);field("Layer height · mm",$profile.layer)
                }
                Section("Fit gauges · mm") {
                    Text("Record your best physical samples. Sliding and rotating gaps are per side. Hole allowance is added to the diameter.").font(.callout)
                    field("Sliding gap",$profile.sliding);field("Rotating gap",$profile.clearance)
                    field("Hole allowance",$profile.holeAllowance);field("Snap gap",$profile.snap);field("Thread gap",$profile.thread)
                    field("Max bridge",$profile.bridge);field("Slope limit from horizontal · °",$profile.overhang)
                    Toggle("Measured on this printer",isOn:$profile.calibrated)
                }
            }.formStyle(.grouped)
            .onChange(of:profile.nozzle) { _,_ in profile.calibrated = false }
            .onChange(of:profile.name) { _,_ in profile.calibrated = false }
            .onChange(of:profile.material) { _,_ in profile.calibrated = false }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if PrinterLibrary.saved.contains(profile) {
                    Button("Remove…",role:.destructive) { remove = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use once") { update(false) }
                Button("Save profile") {
                    if PrinterLibrary.saved.contains(where:{$0.name == profile.name && $0.material == profile.material}) { confirm = true }
                    else { update(true) }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding().frame(width:490,height:584)
        .confirmationDialog("Replace saved printer and material?",isPresented:$confirm,titleVisibility:.visible) {
            Button("Replace") { update(true) }
        }
        .confirmationDialog("Remove this profile?",isPresented:$remove,titleVisibility:.visible) {
            Button("Remove",role:.destructive) {
                do { try PrinterLibrary.remove(profile); onSave(PrinterProfile.presets[0]); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }
    }
    private func update(_ save:Bool) {
        do {
            try profile.validate()
            if save { try PrinterLibrary.save(profile,replace:true) }
            onSave(profile); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
