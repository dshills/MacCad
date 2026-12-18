import SwiftUI
import MacCadCore
import MacCadSketch

/// Inspections are transient. Only a deliberate Create operation touches history.
struct ScanPanel: View {
    let mesh: MeshReference
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @State private var request = ScanModeling.Request()
    @State private var compare: CADID?
    @State private var isolate = false
    @State private var region = ScanModeling.Region(minimum:.zero,maximum:.zero)
    @State private var report: ScanModeling.Output?
    @State private var revision: UInt64?
    @State private var error = ""
    @State private var job: Task<Void,Never>?

    private var candidates: [Feature] {
        let m = document.part.package.manifest
        let root = m.components.first?.id
        return m.features.filter {
            if case .spatial(.surface) = $0.parameters {
                return ($0.componentID ?? root) == (document.activeComponentID ?? root) && document.part.states[$0.id] == .valid
            }
            return false
        }
    }
    private var range: ClosedRange<Double> {
        let i = request.axis.index
        return mesh.minimum[i]...mesh.maximum[i]
    }
    private func reset() { report = nil; error = "" }
    private func center() { request.offset = (range.lowerBound + range.upperBound)/2; reset() }
    private func mm(_ x: Double) -> String {
        x.formatted(.number.precision(.fractionLength(0...4)))
    }

    @ViewBuilder private var controls: some View {
        Picker("Reconstruct",selection:$request.action) {
            ForEach(ScanModeling.Action.allCases,id:\.self) { action in
                Text(action.rawValue.capitalized).tag(action)
            }
        }
        .pickerStyle(.segmented).labelsHidden()
        .onChange(of:request.action) { reset() }
        HStack {
            if request.action != .recognize {
                Picker(request.action == .section ? "Normal" : "View from +",selection:$request.axis) {
                    ForEach(ScanModeling.Axis.allCases,id:\.self) { Text($0.rawValue.uppercased()).tag($0) }
                }.frame(width:147).onChange(of:request.axis) { center() }
            }
            switch request.action {
            case .section:
                if range.upperBound > range.lowerBound {
                    Slider(value:$request.offset,in:range).accessibilityLabel("Section plane")
                }
                TextField("Cut",value:$request.offset,format:.number).frame(width:74)
                Text("mm")
            case .patch:
                Text("Wall")
                TextField("Depth",value:$request.depth,format:.number).frame(width:74)
                Text("mm")
            case .compare:
                Picker("Surface",selection:$compare) {
                    Text("Select…").tag(Optional<CADID>.none)
                    ForEach(candidates) { f in Text(f.name).tag(Optional(f.id)) }
                }.onChange(of:compare) { reset() }
            case .recognize:
                Toggle("Isolate a region",isOn:$isolate)
                if isolate {
                    Button("Full bounds") { fullBounds() }
                } else {
                    Text("Whole scan · check errors before using a dimension.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Analyze") { analyze() }.buttonStyle(.borderedProminent)
                .disabled(request.action == .compare && compare == nil)
        }
        if request.action == .recognize && isolate {
            HStack {
                ForEach(ScanModeling.Axis.allCases,id:\.self) { axis in
                    let key = axis.rawValue.uppercased()
                    let i = axis.index
                    Text(key).bold()
                    TextField("Min",value:$region.minimum[i],format:.number)
                        .accessibilityLabel("Minimum \(key)")
                    Text("to").foregroundStyle(.secondary)
                    TextField("Max",value:$region.maximum[i],format:.number)
                        .accessibilityLabel("Maximum \(key)")
                }
                Text("mm")
            }.monospacedDigit()
        }
        if request.action == .section {
            HStack {
                Stepper("Contour \(request.contour)",value:$request.contour,in:1...100_000)
                Spacer()
                Stepper("\(request.stations) stations",value:$request.stations,in:3...64)
                Spacer()
                Toggle("Smooth spline",isOn:$request.smooth)
            }.monospacedDigit()
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Group { controls }.disabled(job != nil)
            Group {
                if let report, revision == document.part.package.manifest.revision {
                    result(report)
                } else {
                    if request.action == .recognize && isolate {
                        ReferencePlot(lines:mesh.outlines, overlay:region.outline)
                        Text("Only complete facets inside the gold box contribute to the fit.").foregroundStyle(.secondary)
                    } else {
                        ReferencePlot(lines:mesh.outlines)
                        Text("Analyze the scaled STL first. Create adds an editable copy to the active component.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3) }
            HStack {
                if job != nil { ProgressView().controlSize(.small) }
                Spacer()
                if let report, let revision, revision == document.part.package.manifest.revision,
                   request.action == .section || request.action == .patch {
                    Button(request.action == .section ? "Create 3D Sketch" : "Create Surface") {
                        create(report,revision:revision)
                    }.disabled(job != nil)
                }
                Button(job == nil ? "Back" : "Cancel") {
                    if let job { job.cancel() } else { close() }
                }.keyboardShortcut(.cancelAction)
            }
        }
        .frame(height:422)
        .onAppear { center(); fullBounds() }
        .onChange(of:region) { reset() }
        .onChange(of:isolate) { reset() }
        .onDisappear { job?.cancel() }
        .onChange(of:request.offset) { reset() }
        .onChange(of:request.depth) { reset() }
        .onChange(of:request.contour) { reset() }
        .onChange(of:request.stations) { reset() }
        .onChange(of:request.smooth) { reset() }
        .onChange(of:document.activeComponentID) { job?.cancel(); reset() }
    }

    @ViewBuilder private func result(_ report: ScanModeling.Output) -> some View {
        switch report {
        case .section(let path,let count,_,let samples):
            ReferencePlot(lines:edges(path.points), overlay:edges(samples),top:true)
            Text("Gold is the fitted path. Cyan is the mesh cut. \(count) contours · selected length \(mm(path.length)) mm · \(path.closed ? "closed" : "open")")
                .font(.callout)
        case .primitives(let scan):
            let fits = scan.fits
            Text("Fitting \(scan.facets) of \(mesh.triangles.count) facets · \(scan.vertices) vertices")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    ForEach(fits.indices,id:\.self) { i in
                        let fit = fits[i]
                        HStack {
                            Text(fit.kind.capitalized).bold()
                            if let r = fit.radiusMM { Text("R \(mm(r)) mm") }
                            if let angle = fit.halfAngleDegrees { Text("Half-angle \(mm(angle))°") }
                            Spacer()
                            Text("RMS \(mm(fit.deviation.rmsMM)) · max \(mm(fit.deviation.maxAbsMM)) mm")
                        }
                        Text("Origin \(xyz(fit.originMM)) mm" + (fit.direction.map { "     Axis " + xyz($0) } ?? ""))
                            .font(.callout).foregroundStyle(.secondary)
                        Divider()
                    }
                }.monospacedDigit().textSelection(.enabled)
            }
        case .patch(let fit,_):
            HStack(spacing:20) {
                ScanHeatmap(fit:fit).aspectRatio(1,contentMode:.fit)
                VStack(alignment:.leading,spacing:10) {
                    Text("Surface − scan").font(.headline)
                    Text("RMS   \(mm(fit.deviation.rmsMM)) mm")
                    Text("Peak   \(mm(fit.deviation.maxAbsMM)) mm")
                    Text("\(fit.deviation.samples) of \(fit.cells.count) rays hit")
                    LinearGradient(colors:[.blue, .mint, .orange],startPoint:.leading,endPoint:.trailing).frame(height:8).clipShape(Capsule())
                    HStack { Text("Below"); Spacer(); Text("Zero"); Spacer(); Text("Above") }
                    Text("U →   V ↑    Dark cells are missing data. The rectangular patch spans gaps and follows the highest surface along +\(request.axis.rawValue.uppercased()).")
                        .font(.callout).foregroundStyle(.secondary)
                }.monospacedDigit()
            }
        }
    }

    private func xyz(_ p: SIMD3<Double>) -> String { "(\(mm(p.x)), \(mm(p.y)), \(mm(p.z)))" }
    private func edges(_ points: [SIMD3<Double>]) -> [InspectionLine] {
        let axis = request.axis
        let flat = points.map { SIMD3($0[axis.u],$0[axis.v],0) }
        return zip(flat,flat.dropFirst()).map { InspectionLine($0,$1) }
    }
    private func fullBounds() {
        region = ScanModeling.Region(minimum:mesh.minimum, maximum:mesh.maximum)
    }

    private func analyze() {
        reset()
        var input = request
        if input.action == .recognize && isolate { input.region = region }
        if input.action == .compare, let compare { input.comparison = SurfaceEdit.existing(compare,in:document.part)?.design }
        revision = document.part.package.manifest.revision
        job = Task {
            defer { job = nil }
            do {
                let result = try await input.analyze(mesh)
                try Task.checkCancellation()
                report = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func create(_ report: ScanModeling.Output, revision: UInt64) {
        job = Task {
            defer { job = nil }
            do {
                _ = try await report.create(in:document,revision:revision,preview:false)
                document.meshInspection = nil
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct ScanHeatmap: View {
    let fit: ScanModeling.Patch

    var body: some View {
        Canvas { ctx,size in
            let step = min(size.width,size.height)/CGFloat(fit.resolution)
            for (i,value) in fit.cells.enumerated() {
                guard let value else { continue }
                let t = value / max(0.000001,fit.deviation.maxAbsMM)
                let color = Color(hue:0.446-t*0.24-max(t,0)*0.13,saturation:0.64+0.3*abs(t),brightness:0.94)
                let rect = CGRect(x:CGFloat(i%fit.resolution)*step,y:CGFloat(fit.resolution-1-i/fit.resolution)*step,
                                  width:step,height:step)
                ctx.fill(Path(rect),with:.color(color))
            }
        }.background(Color(red:0.04,green:0.08,blue:0.12)).clipShape(RoundedRectangle(cornerRadius:9))
    }
}
