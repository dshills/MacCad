import SwiftUI
import MacCadPersistence

extension PrintReliability.Candidate {
    var signal: Color {
        guard fits else { return .red }
        switch risk {
        case .unknown: return .cyan
        case .favorable: return .mint
        case .marginal: return .orange
        case .likelyFailure: return Color(red:1,green:0.36,blue:0.35)
        }
    }
    var label: String {
        guard fits else { return "Too large" }
        switch risk {
        case .unknown: return "Need readings"
        case .favorable: return "Favorable"
        case .marginal: return "Review fit"
        case .likelyFailure: return "Likely failure"
        }
    }
}

/// Shared by the native sheet and MCP. The cross section is a per-side
/// diagram, so that small changes stay visible even on a large assembly.
struct ReliabilityCard: View {
    let report: PrintReliability.Report
    let candidate: PrintReliability.Candidate

    private var q: PrintReliability.Request { report.request }
    private var tint: Color { candidate.signal }
    private func mm(_ x: Double) -> String { String(format:"%.3f mm",x) }

    private func plot(_ lot: PrintReliability.Lot) -> some View {
        Canvas { context, size in
            let lo = min(q.minimumMM,lot.lowMM), hi = max(q.maximumMM,lot.highMM)
            func x(_ v: Double) -> CGFloat { 1 + (size.width-2)*(v-lo)/(hi-lo) }
            let h = size.height, peak = Double(lot.bins.max() ?? 1)
            let band = CGRect(x:x(q.minimumMM),y:0,width:x(q.maximumMM)-x(q.minimumMM),height:h)
            context.fill(Path(band),with:.color(.mint.opacity(0.10)))
            let dx = (lot.highMM-lot.lowMM)/Double(lot.bins.count)
            let width = max(2, x(lo+dx)-x(lo)-1)
            for (i,count) in lot.bins.enumerated() where count > 0 {
                let g = lot.lowMM + (Double(i)+0.5)*dx
                let bar = max(1,(h-4)*Double(count)/peak)
                let bounds = CGRect(x:x(g)-width/2,y:h-bar,width:width,height:bar)
                let ok = g > 0 && (q.minimumMM...q.maximumMM).contains(g)
                context.fill(Path(roundedRect:bounds,cornerRadius:1),with:.color(ok ? .mint : .orange))
            }
            for n in [q.minimumMM,q.maximumMM,lot.selected.gapMM] {
                context.fill(Path(CGRect(x:x(n)-0.6,y:0,width:1.2,height:h)),with:.color(.white.opacity(n == lot.selected.gapMM ? 1 : 0.36)))
            }
        }.frame(height:56)
    }

    private func diagram(_ draw: PrintReliability.Draw) -> some View {
        Canvas { context,size in
            let center = CGPoint(x:size.width/2,y:size.height/2)
            let r = min(size.width,size.height)*0.47
            func ring(_ radius: CGFloat) -> Path {
                Path(ellipseIn:CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2))
            }
            let scale = r*0.26 / max(0.01,report.nominalGapMM,abs(draw.gapMM))
            let opening = r*0.69
            let ink = Color(red:0.045,green:0.095,blue:0.155)
            let accent: Color = draw.outcome == "pass" ? .mint : .orange
            context.fill(ring(r),with:.color(.cyan.opacity(0.22)))
            context.fill(ring(opening),with:.color(ink))
            context.fill(ring(opening-draw.gapMM*scale),with:.color(accent.opacity(0.44)))
            context.stroke(ring(opening),with:.color(.cyan),lineWidth:1.3)
            context.stroke(ring(opening-report.nominalGapMM*scale),with:.color(.white),style:StrokeStyle(lineWidth:1.1,dash:[3,3]))
            context.draw(Text(draw.outcome.uppercased()).font(.caption.bold()).foregroundColor(.white),at:center)
        }.frame(width:126,height:126).accessibilityLabel("Per-side gap diagram, \(draw.outcome)")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(report.demonstration ? "PRACTICE   /   SYNTHETIC DATA" : "PRINT RELIABILITY   /   " + q.kind.rawValue.uppercased())
                    .tracking(1.1).font(.caption.bold()).foregroundStyle(report.demonstration ? Color.orange : .cyan)
                Spacer()
                Text(candidate.orientation.label).font(.callout.bold())
            }
            Text(report.names.joined(separator:"   ×   ")).font(.title3.weight(.medium)).lineLimit(1)
            if let lot = candidate.lot {
                let unit = lot.selected
                HStack(alignment:.firstTextBaseline) {
                    Text(String(format:"%.2f%%",lot.yieldPercent)).font(.system(size:32,weight:.semibold,design:.rounded)).foregroundStyle(tint)
                    Text(candidate.label).foregroundStyle(tint).bold()
                    Spacer()
                    Text("\(lot.passed) of \(lot.count) in range").font(.headline)
                }
                HStack(spacing:24) {
                    diagram(unit)
                    VStack(alignment:.leading,spacing:6) {
                        HStack {
                            Text("\(lot.tight) tight").foregroundStyle(.orange)
                            Spacer()
                            Text("\(lot.loose) loose").foregroundStyle(.orange)
                        }
                        plot(lot)
                        Text("Allowed   \(mm(q.minimumMM)) – \(mm(q.maximumMM))").foregroundStyle(.secondary)
                        Text(String(format:"95%% simulation bounds   %.2f – %.2f%%",lot.simulation95Percent.x,lot.simulation95Percent.y))
                    }.font(.callout)
                }
                Divider()
                HStack {
                    Text("Print \(unit.index)   ·   \(unit.source) \(unit.row)").bold()
                    Spacer()
                    Text("Gap   \(mm(report.nominalGapMM)) → \(mm(unit.gapMM))").bold()
                }
                Text(String(format:"Scale %+.3f    Feature %+.3f    First layer %+.3f mm",unit.scaleMM,unit.featureMM,-unit.spreadMM))
                    .font(.callout)
                Text("Exaggerated gap diagram  ·  Dashed line shows nominal size").font(.caption).foregroundStyle(.secondary)
            } else {
                Label(candidate.label,systemImage:candidate.fits ? "touchid" : "exclamationmark.triangle")
                    .font(.title2.bold()).foregroundStyle(tint)
                Text(candidate.fits ? "Record at least five coupon or matching fit observations for this direction. Use Practice to explore a synthetic lot without saving data." : "Choose a larger printer or a direction that fits the bed.")
                    .fixedSize(horizontal:false,vertical:true)
                Text("Design gap   \(mm(report.nominalGapMM))").bold()
            }
            Text("\(candidate.coupons) coupons   ·   \(candidate.successfulTrials) of \(candidate.trials) physical fit trials passed")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth:.infinity,alignment:.leading)
        .monospacedDigit().foregroundStyle(.white)
        .background(LinearGradient(colors:[Color(red:0.075,green:0.16,blue:0.235),Color(red:0.035,green:0.065,blue:0.11)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .environment(\.colorScheme,.dark)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width:730,height:candidate.lot == nil ? 280 : 420,error:"Could not render print reliability.")
    }
}
