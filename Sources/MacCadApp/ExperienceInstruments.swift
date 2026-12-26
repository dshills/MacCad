import SwiftUI
import simd
import MacCadCore

// MOD-155. Samples for each line carry their actual timestamp so measured
// traces and simulations share a time axis even with an irregular CSV.
struct ExperiencePlot: View {
    struct Series {
        let label: String
        let points: [CGPoint]
        let dashed: Bool
        let color: Color
    }
    let lines: [Series]
    let duration: Double
    var unsigned = false
    var fraction: Double?
    var scrub: ((Double) -> Void)?
    @CurrentWorkspaceStyle private var style

    var body: some View {
        let range = lines.reduce(0.0) { high,line in
            line.points.reduce(high) { max($0,abs($1.y)) }
        }
        let bound = range == 0 ? 1 : range * 1.08
        return HStack(spacing:6) {
            VStack(alignment:.trailing,spacing:0) {
                Text(String(format:"+%.3g",bound))
                Spacer()
                Text(unsigned ? String(format:"%.3g",bound/2) : "0")
                Spacer()
                Text(unsigned ? "0" : String(format:"−%.3g",bound))
            }.font(.caption2.monospacedDigit()).foregroundStyle(style.secondary)
            Canvas { context,size in
                let zero = unsigned ? size.height - 2 : size.height / 2
                func point(_ sample: CGPoint) -> CGPoint {
                    .init(x: size.width * sample.x / duration, y:zero * (1 - sample.y / bound))
                }
                var grid = Path()
                for column in 1..<10 {
                    let x = size.width * Double(column) / 10
                    grid.move(to: .init(x:x,y:0))
                    grid.addLine(to: .init(x:x,y:size.height))
                }
                for row in 1...3 {
                    let y = size.height * Double(row) / 4
                    grid.move(to: .init(x:0,y:y))
                    grid.addLine(to: .init(x:size.width,y:y))
                }
                context.stroke(grid,with:.color(style.secondary.opacity(0.18)),lineWidth:0.7)
                context.fill(Path(CGRect(x:0,y:zero,width:size.width,height:1)),with:.color(style.secondary.opacity(0.24)))
                for line in lines {
                    var path = Path()
                    for (i,p) in line.points.enumerated() {
                        if i == 0 { path.move(to:point(p)) } else { path.addLine(to:point(p)) }
                    }
                    context.stroke(path,with:.color(line.color),style:.init(lineWidth:line.dashed ? 1.5 : 1.8,
                                                                         lineJoin:.round,dash:line.dashed ? [5,3] : []))
                }
                if let fraction {
                    let x = size.width * fraction
                    context.fill(Path(CGRect(x:x,y:0,width:1,height:size.height)),with:.color(style.ink.opacity(0.8)))
                    if let line = lines.last, !line.points.isEmpty {
                        let i = Int((fraction * Double(line.points.count - 1)).rounded())
                        let y = point(line.points[i]).y
                        let dot = Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6))
                        context.fill(dot,with:.color(line.color))
                        context.stroke(dot,with:.color(style.ink),lineWidth:1)
                    }
                }
            }
            .background(style.paper,in:.rect(cornerRadius:5))
            .overlay {
                if let scrub {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {
                            scrub(min(max(0,$0.location.x / max(1,geo.size.width)),1))
                        })
                    }.help("Drag across the trace to pause and inspect a sample.")
                }
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(lines.map(\.label).joined(separator:", ") + " over " + String(format:"%.2f seconds",duration))
    }
}

private enum ExperienceChannel: String, CaseIterable {
    case position = "Position", speed = "Speed", error = "Error", base = "Base"
    case encoder = "Encoder", acceleration = "Acceleration", force = "Load"
    case current = "Current", voltage = "Voltage", rpm = "Motor rpm", mount = "Mount angle"

    func name(_ linear: Bool) -> String {
        switch self {
        case .speed: return linear ? "Speed" : "Gyroscope"
        case .force: return linear ? "Force" : "Torque"
        default: return rawValue
        }
    }

    func units(_ linear: Bool, velocity: Bool) -> String {
        let u = linear ? "mm" : "°"
        switch self {
        case .speed: return u + "/s"
        case .acceleration: return u + "/s²"
        case .force: return linear ? "N" : "N·m"
        case .current: return "A"
        case .voltage: return "V"
        case .rpm: return "rpm"
        case .mount: return "°"
        case .error where velocity: return u + "/s"
        default: return u
        }
    }

    func value(_ frame: Experience.Frame, axis: Int) -> Double {
        let s = frame.states[axis]
        let f = s.feedback
        switch self {
        case .position: return f?.position ?? s.position
        case .speed: return f?.velocity ?? s.velocity
        case .error: return f?.error ?? 0
        case .base: return f?.base ?? 0
        case .encoder: return f?.encoder ?? s.position
        case .acceleration: return f?.acceleration ?? 0
        case .force: return f?.force ?? 0
        case .current: return s.currentA
        case .voltage: return s.volts
        case .rpm: return s.motorRPM
        case .mount: return frame.mountDegrees ?? 0
        }
    }
}

struct ExperienceInstruments: View {
    @CurrentWorkspaceStyle private var style
    let session: ExperienceSession
    let axis: Int
    let linear: Bool
    let projectedAxis: SIMD3<Float>?
    let scrub: (Double) -> Void
    @State private var preferred: ExperienceChannel?
    @State private var overlay = true
    private var frame: Experience.Frame { session.run.at(session.fraction) }
    private var reading: Experience.State { frame.states[axis] }
    private var drive: Experience.Axis { session.program.axes[axis] }
    private var velocity: Bool { drive.control?.mode == "velocity" }
    private var available: [ExperienceChannel] {
        ExperienceChannel.allCases.filter {
            switch $0 {
            case .mount: return frame.mountDegrees != nil
            case .error: return drive.control != nil
            case .base: return drive.disturbance != nil
            case .acceleration, .force: return reading.feedback != nil
            case .current, .voltage, .rpm: return drive.motor != nil
            default: return true
            }
        }
    }
    private var channel: ExperienceChannel {
        if let preferred, available.contains(preferred) { return preferred }
        if drive.control != nil { return frame.mountDegrees != nil ? .mount : velocity ? .speed : .position }
        return drive.motor != nil ? .current : .position
    }
    private var status: (String,Color) {
        if reading.tripped { return ("Cutoff",style.invalid) }
        if reading.stopped || reading.feedback?.limit == true { return ("At stop",style.invalid) }
        if reading.feedback?.saturated == true { return ("Voltage limit",style.count) }
        if reading.feedback?.near == true { return ("Near stop",style.count) }
        if session.uncontrolled && drive.control != nil { return ("Control off",style.count) }
        if drive.locked == true { return ("Locked",style.secondary) }
        return (drive.control != nil ? "Tracking" : session.playing ? "Running" : "Paused",style.valid)
    }

    private var lines: [ExperiencePlot.Series] {
        let c = channel
        var result = [ExperiencePlot.Series]()
        func series(_ run: Experience.Run, _ name: String, _ color: Color, dashed: Bool, target: Bool = false) {
            let points = run.frames.map { frame in
                let state = frame.states[axis]
                return CGPoint(x:frame.time,y:target ? (state.feedback?.target ?? 0) : c.value(frame,axis:axis))
            }
            result.append(.init(label:name,points:points,dashed:dashed,color:color))
        }
        if drive.control != nil && c == (velocity ? .speed : .position) {
            series(session.controlled,"Target",style.valid,dashed:true,target:true)
        }
        if drive.control != nil, overlay, let baseline = session.baseline {
            series(session.uncontrolled ? session.controlled : baseline, session.uncontrolled ? "On" : "Off",
                   session.uncontrolled ? style.linear : style.count,dashed:true)
        }
        series(session.run,drive.control == nil ? c.name(linear) : session.uncontrolled ? "Off" : "On",
               session.uncontrolled ? style.count : style.linear,dashed:false)
        return result
    }

    private func value(_ c: ExperienceChannel) -> String {
        let n = c.value(frame,axis:axis)
        let text = abs(n) >= 10000 || (n != 0 && abs(n) < 0.001)
            ? String(format:"%.3g",n) : String(format:"%.*f",abs(n) < 1 ? 3 : 2,n)
        return text + " " + c.units(linear,velocity:velocity)
    }

    private func metric(_ c: ExperienceChannel) -> some View {
        Button { preferred = c } label: {
            VStack(alignment:.leading,spacing:3) {
                Text(c.name(linear)).font(.caption).foregroundStyle(style.secondary)
                Text(value(c)).font(.callout.monospacedDigit().weight(.medium))
                    .foregroundStyle(c == channel ? style.linear : style.ink)
            }.lineLimit(1).minimumScaleFactor(0.75).frame(width:100,alignment:.leading)
        }.buttonStyle(.plain).help("Plot " + c.name(linear).lowercased())
    }

    private var mount: some View {
        Button { preferred = .mount } label: {
            VStack(alignment:.leading,spacing:3) {
                Text("Mount RMS").font(.caption).foregroundStyle(style.secondary)
                Text(String(format:"%.3g°",session.run.mountRMS ?? 0)).font(.callout.monospacedDigit().weight(.medium))
            }.frame(width:84,alignment:.leading)
        }.buttonStyle(.plain).help("RMS orientation change of the camera mount from rest over the full run.")
    }

    var body: some View {
        GeometryReader { geometry in
            instruments(width:geometry.size.width)
        }.frame(height:69)
    }

    private func instruments(width: CGFloat) -> some View {
        let traces = lines
        return HStack(spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Picker("Trace", selection:Binding(get:{channel},set:{preferred = $0})) {
                    ForEach(available,id:\.self) { c in Text(c.name(linear)).tag(c) }
                }.labelsHidden()
                Text(value(channel)).font(.headline.monospacedDigit()).minimumScaleFactor(0.7)
                let flag = status
                Label(flag.0,systemImage:"circle.fill").font(.caption).foregroundStyle(flag.1)
            }.frame(width:116,alignment:.leading).lineLimit(1)
            VStack(alignment:.leading,spacing:3) {
                ExperiencePlot(lines:traces,duration:session.program.seconds,unsigned:channel == .mount,
                               fraction:frame.time/session.program.seconds,scrub:scrub)
                HStack(spacing:9) {
                    ForEach(traces.indices,id:\.self) { i in
                        let t = traces[i]
                        Text((t.dashed ? "╌ " : "━ ") + t.label).foregroundStyle(t.color)
                    }
                    Spacer(minLength:0)
                    if drive.control != nil && session.baseline != nil {
                        Toggle("Compare",isOn:$overlay).controlSize(.mini)
                    }
                }.lineLimit(1).font(.caption2)
            }.frame(minWidth:180)
            if let direction = projectedAxis, let feedback = reading.feedback {
                Button { preferred = .force } label: {
                    HStack(spacing:5) {
                        ExperienceLoadDial(direction:direction, magnitude:feedback.force,
                          peak:session.run.frames.reduce(0) { max($0,abs($1.states[axis].feedback?.force ?? 0)) })
                        VStack(alignment:.leading,spacing:3) {
                            Text(ExperienceChannel.force.name(linear)).font(.caption).foregroundStyle(style.secondary)
                            Text(value(.force)).monospacedDigit()
                        }.frame(width:88,alignment:.leading).lineLimit(1).minimumScaleFactor(0.75)
                    }
                }.buttonStyle(.plain)
                .help("Direction in the current view. Dot faces you, cross faces away. The arc shows magnitude relative to peak. Select to plot.")
            }
            // Reserve room for the chart before adding live readouts.
            // A flexible chart otherwise takes the full width on large screens.
            HStack(spacing:8) {
                if width > 1150 {
                    metric(.position)
                    metric(.speed)
                    if drive.motor != nil { metric(.voltage) }
                }
                if width > 870 {
                    if drive.control != nil { metric(.error) }
                    else if drive.disturbance != nil || width <= 1150 { metric(.encoder) }
                    if drive.motor != nil { metric(.current) }
                }
                if frame.mountDegrees != nil {
                    mount
                } else if width <= 870 {
                    metric(drive.control != nil ? .error : .speed)
                }
            }
        }.frame(height:69)
    }
}

private struct ExperienceLoadDial: View {
    let direction: SIMD3<Float>
    let magnitude, peak: Double
    @CurrentWorkspaceStyle private var style

    var body: some View {
        let color = magnitude < 0 ? style.count : style.linear
        let axis = magnitude < 0 ? -direction : direction
        Canvas { context,size in
            let center = CGPoint(x:size.width / 2,y:size.height / 2)
            var ticks = Path()
            for i in 0..<24 {
                let angle = Double(i) * .pi / 12
                let radius = i % 6 == 0 ? 19.0 : 21.0
                ticks.move(to:.init(x:center.x + radius * cos(angle),y:center.y + radius * sin(angle)))
                ticks.addLine(to:.init(x:center.x + 23 * cos(angle),y:center.y + 23 * sin(angle)))
            }
            context.stroke(ticks,with:.color(style.secondary.opacity(0.6)),lineWidth:1.4)
            var arc = Path()
            arc.addArc(center:center,radius:24,startAngle:.degrees(-90),
                       endAngle:.degrees(-90 + 359.9 * abs(magnitude) / max(1e-12,peak)),clockwise:false)
            context.stroke(arc,with:.color(color),lineWidth:2.5)
            if abs(magnitude) < 1e-12 {
                context.fill(Path(ellipseIn:.init(x:center.x-2,y:center.y-2,width:4,height:4)),with:.color(style.secondary))
            } else if abs(axis.z) > 0.98 {
                context.stroke(Path(ellipseIn:.init(x:center.x-10,y:center.y-10,width:20,height:20)),with:.color(color),lineWidth:1.5)
                if axis.z > 0 {
                    context.fill(Path(ellipseIn:.init(x:center.x-3,y:center.y-3,width:6,height:6)),with:.color(color))
                } else {
                    for sign in [-1.0,1.0] {
                        var cross = Path()
                        cross.move(to:.init(x:center.x-4,y:center.y-4*sign))
                        cross.addLine(to:.init(x:center.x+4,y:center.y+4*sign))
                        context.stroke(cross,with:.color(color),lineWidth:2)
                    }
                }
            } else {
                context.translateBy(x:center.x,y:center.y)
                context.rotate(by:.radians(atan2(Double(axis.y),Double(axis.x))))
                var arrow = Path()
                arrow.move(to:.init(x:-12,y:0)); arrow.addLine(to:.init(x:12,y:0))
                arrow.move(to:.init(x:4,y:-6)); arrow.addLine(to:.init(x:12,y:0)); arrow.addLine(to:.init(x:4,y:6))
                context.stroke(arrow,with:.color(color),style:.init(lineWidth:2,lineCap:.round,lineJoin:.round))
            }
        }.frame(width:52,height:52).background(style.paper,in:Circle())
    }
}
