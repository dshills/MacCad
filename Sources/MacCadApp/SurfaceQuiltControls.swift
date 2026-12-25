import MacCadCore
import MacCadSketch
import SwiftUI

struct SurfaceQuiltControls: View {
    @Binding var item:SurfaceEdit
    @Binding var message:String
    @Binding var pole:Int
    @Binding var task: Task<Void, Never>?
    let sources:[Feature]
    @State private var strength=0.35
    @State private var selected=Set<CADID>()
    @State private var boundary=false
    @State private var data=""
    @State private var thickness=3.0

    private var sheets:[Feature] {
        sources.filter {
            if case .spatial(.surface(let design))=$0.parameters {return design.depth == 0 && design.sew == nil}
            return false
        }
    }

    var body:some View {
        HStack {
            Toggle("Sheet", isOn:Binding(get:{item.design.depth == 0},set:{ zero in
                if zero {thickness=item.design.depth}
                item.design.depth=zero ? 0:max(0.05,thickness)
            })).toggleStyle(.button)
            if item.design.depth == 0 {
                Text("Zero thickness").foregroundStyle(.secondary)
            } else {
                Text("Depth")
                TextField("Normal depth",value:$item.design.depth, format:.number)
                Text("mm")
            }
        }
        DisclosureGroup("Build & fair") {
            VStack(alignment:.leading,spacing:8) {
                ForEach(item.design.matches, id: \.edge) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("\(rule.continuity.rawValue) · \(rule.edge.title)", systemImage: "link")
                            if let source = sources.first(where: { $0.id == rule.featureID }) {
                                Text("\(source.name) · \(rule.sourceEdge.title)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            } else {
                                Text("Source unavailable").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Button("Detach") { item.design.matches.removeAll { $0.edge == rule.edge } }
                    }
                }
                HStack {
                    Button("Smooth") {
                        do {item.design=try item.design.smoothed(strength:strength)}
                        catch {message=error.localizedDescription}
                    }
                    Slider(value:$strength,in:0...1)
                    Text(strength,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Text("Smooth relaxes interior poles and holds the rim.").font(.caption)
                SurfaceFairControls(design: $item.design, message: $message, task: $task, driven: item.driven)
                Divider()
                Picker("Rebuild",selection:$boundary) {
                    Text("Through points").tag(false)
                    Text("Boundary fill").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Text(boundary ? "Four Bézier rims in order U start, U end, V start, V end. Keep opposite directions aligned." :
                     "One section per line. Type XYZ stations in mm, separated by commas.").font(.caption)
                TextEditor(text:$data).font(.system(.caption,design:.monospaced)).frame(height:86)
                    .accessibilityLabel("XYZ sections")
                HStack {
                    Button("Sample") {
                        data = boundary ?
                        "0 0 0, 0 30 16, 0 60 0\n90 0 5, 90 30 20, 90 60 5\n0 0 0, 45 0 8, 90 0 5\n0 60 0, 45 60 10, 90 60 5" :
                        "0 0 0, 0 25 16, 0 50 0\n50 0 0, 50 30 25, 50 60 0\n90 0 5, 90 25 20, 90 50 5"
                    }
                    Button("Replace cage") { fit() }.disabled(data.isEmpty)
                }
                if !item.editing && sheets.count >= 2 {
                    Divider()
                    Text("Sew to solid").font(.headline)
                    Text("Select every sheet of a closed shell. The originals stay in the model.").font(.caption)
                    ForEach(sheets, id: \.id) { f in
                        Toggle("\(f.name) · \(f.id.description.prefix(6))", isOn: .contains(f.id, in: $selected))
                    }
                    Button("Use \(selected.count) sheets") {
                        let ids = sheets.map(\.id).filter(selected.contains)
                        guard let first = sheets.first(where: { selected.contains($0.id) }),
                              case .spatial(.surface(let seed)) = first.parameters else { return }
                        do { item = SurfaceEdit(design: try seed.sewing(ids)); pole = 0 }
                        catch { message = error.localizedDescription }
                    }.disabled(selected.count < 2)
                }
            }.padding(.top,6)
        }
    }

    private func fit() {
        do {
            let grid=try data.split(whereSeparator:\.isNewline).map { line in
                try line.split(separator:",",omittingEmptySubsequences:false).map { station -> SIMD3<Double> in
                    let fields=station.split(whereSeparator:\.isWhitespace)
                    guard fields.count==3,let x=Double(fields[0]),let y=Double(fields[1]),let z=Double(fields[2])
                    else {throw MCPFailure("Enter three numbers per station.")}
                    return [x,y,z]
                }
            }
            let depth=item.design.depth
            item.design=try boundary ? .boundary(grid,depth:depth) : .network(grid,depth:depth)
            item.mutual=nil
            pole=0
        } catch {message=error.localizedDescription}
    }
}

private struct SurfaceFairControls: View {
    @Binding var design: SurfaceDesign
    @Binding var message: String
    @Binding var task: Task<Void, Never>?
    let driven: [ModelInputError.Field]
    @State private var options = SurfaceDesign.Fairing()
    @State private var comparison: (before: SurfaceDesign, result: SurfaceDesign.FairingResult)?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Curvature fairing", systemImage: "waveform.path").font(.headline)
            if !driven.isEmpty {
                Label("Shape Study coordinates stay fixed.", systemImage: "lock").font(.caption)
            }
            Picker("Hold rim", selection: $options.hold) {
                Text("Position · G0").tag(SurfaceDesign.Continuity.G0)
                Text("Tangent · G1").tag(SurfaceDesign.Continuity.G1)
                Text("Curvature · G2").tag(SurfaceDesign.Continuity.G2)
            }
            Picker("Fair along", selection: $options.direction) {
                Text("Both").tag(SurfaceDesign.FairDirection.both)
                Text("U").tag(SurfaceDesign.FairDirection.U)
                Text("V").tag(SurfaceDesign.FairDirection.V)
            }.pickerStyle(.segmented)
            HStack {
                Stepper("Passes \(options.iterations)", value: $options.iterations, in: 1...32)
                Spacer()
                Text("Limit")
                TextField("Pole travel limit", value: $options.maxDeviationMM, format: .number)
                    .frame(width: 58)
                Text("mm")
            }.monospacedDigit()
            HStack {
                Button("Fair cage", action: fair)
                if let comparison, comparison.result.design == design {
                    Button("Revert fairing") {
                        design = comparison.before
                        self.comparison = nil
                    }
                }
            }
            if let comparison, comparison.result.design == design {
                let r = comparison.result.report
                Group {
                    Text(String(format:"RMS Δκ  %.4g → %.4g /mm", r.beforeRMSPerMM, r.afterRMSPerMM))
                    Text(String(format:"Peak travel  %.4g mm poles · %.4g mm sampled",
                                r.maxPoleMoveMM, r.sampledDeviationMM))
                    Text("\(r.acceptedSteps) passes · \(r.movedPoles) moved · \(r.lockedPoles) locked")
                }.font(.caption.monospacedDigit())
            } else {
                Text("Reduce changes in normal curvature. Linked rims keep their stronger hold. Preview to check the wall.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .onChange(of: design) { _, new in
            if comparison?.result.design != new { comparison = nil }
        }
    }

    private func fair() {
        let before = design, settings = options
        task = Task {
            defer { task = nil }
            do {
                let result = try await before.fairingPreview(settings, driven: driven)
                guard !Task.isCancelled, design == before else { return }
                guard result.report.movedPoles > 0 else {
                    message = "No lower curvature variation found within this hold and travel limit."
                    return
                }
                comparison = (before, result)
                design = result.design
            } catch where !Task.isCancelled {
                message = error.localizedDescription
            } catch {}
        }
    }
}

struct SurfaceRimControls:View {
    @Binding var item:SurfaceEdit
    @Binding var message:String
    let id:CADID
    let target:SurfaceDesign
    let sources: [Feature]
    let edge,sourceEdge:SurfaceDesign.Edge
    let reverse:Bool
    @State private var quality=SurfaceDesign.Continuity.G1
    private var rule:SurfaceDesign.RimMatch {
        .init(featureID:id,edge:edge,sourceEdge:sourceEdge,continuity:quality,reverse:reverse)
    }
    var body:some View {
        HStack {
            CasePicker("Quality", selection: $quality, label: \.rawValue).labelsHidden().pickerStyle(.segmented)
            Button("Match & link") {
                do {
                    var candidate = item.design
                    candidate.matches.removeAll { $0.edge == edge }
                    candidate.matches.append(rule)
                    item.design = try candidate.resolvingSurfaces { key in
                        guard let f = sources.first(where: { $0.id == key }),
                              case .spatial(.surface(let source)) = f.parameters else {
                            throw MCPFailure("Restore the source surface or detach its rim.")
                        }
                        return source
                    }
                    message = ""
                } catch { message = error.localizedDescription }
            }
        }
        if let report=try? item.design.seamReport(to:target,by:rule) {
            Text(String(format:"Gap %.5g mm   ·   %.3g°   ·   Δκ %.4g /mm",report.gapMM,report.normalTurnDegrees,report.curvatureJumpPerMM))
                .font(.caption.monospacedDigit()).foregroundStyle(report.gapMM>0.001 ? Color.orange:.secondary)
        }
        Text("Link up to four edges. Matching an edge again replaces its link. Detach individual links in Build & fair.").font(.caption)
    }
}
