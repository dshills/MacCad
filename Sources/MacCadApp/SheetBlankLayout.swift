import MacCadCore
import MacCadSketch
import SwiftUI

/// Inspect the current draft without changing the sheet's folded state or replaying downstream features.
struct SheetBlankLayout: View {
    let sheet: SheetMetalParameters
    let unit: LengthUnit
    let export: (Bool) -> Void
    let exportPunches: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Item = .blank

    private enum Item: Hashable {
        case blank, bend(Int), punch(Int), flange(Int), wallHole(Int, Int), window(Int, Int)
    }

    private var summary: String {
        switch selection {
        case .flange(let i) where sheet.flangeLayout.indices.contains(i):
            let f = sheet.flangeLayout[i].flange
            return "\(f.edge.rawValue.capitalized) \(f.up ? "↑" : "↓")\(abs(f.degrees).formatted())°   ·   Leg \(length(f.height))   ·   Relief \(length(f.relief)) / \(length(f.trailingRelief))   ·   BA \(length(sheet.flangeAllowance(f)))"
        case .window(let i, let j) where sheet.flangeLayout.indices.contains(i):
            let row = sheet.flangeLayout[i]
            guard row.windows.indices.contains(j) else { return "" }
            let window = row.windows[j]
            return "\(row.flange.edge.rawValue.capitalized) window   ·   \(length(window.half.x * 2)) × \(length(window.half.y * 2))   ·   X \(length(window.center.x))   ·   Y \(length(window.center.y))"
        case .wallHole(let i, let j) where sheet.flangeLayout.indices.contains(i):
            let row = sheet.flangeLayout[i]
            guard row.holes.indices.contains(j), let hole = row.flange.holes?[j] else { return "" }
            return "\(row.flange.edge.rawValue.capitalized)   ·   Ø\(length(hole.diameter))   ·   X \(length(row.holes[j].x))   ·   Y \(length(row.holes[j].y))"
        case .bend(let i) where sheet.bendDegrees.indices.contains(i):
            let bend = sheet.bendStations[i]
            if let opening = bend.curlOpeningDegrees {
                return "Curl · " + bend.direction + " · Open arc " + Dimensions.formatAngle(opening * .pi / 180)
                    + "° · Inside Ø" + length(2 * bend.insideRadius) + " · Center " + length(bend.center)
                    + " · Allowance " + length(bend.allowance)
            }
            if let gap = bend.openHemGap {
                return "Open hem · " + bend.direction + " · Gap " + length(gap) + " · R" + length(bend.insideRadius)
                    + " · Center " + length(bend.center) + " · Allowance " + length(bend.allowance)
            }
            return "\(bend.direction) \(Dimensions.formatAngle(bend.degrees * .pi / 180))°   ·   R\(length(bend.insideRadius))   ·   K \(Dimensions.format(bend.kFactor, unit: .mm))   ·   Center \(length(bend.center))   ·   Allowance \(length(bend.allowance))"
        case .punch(let i) where sheet.cutouts.indices.contains(i):
            let punch = sheet.cutouts[i], center = sheet.flatPunchCenters[i]
            let shape: String
            if punch.kind == .hexagon {
                shape = "Hexagon · \(length(punch.diameter)) across flats"
            } else if punch.kind == .keyhole, let distance = punch.centerDistance, let width = punch.windowWidth {
                shape = "Keyhole · Head Ø\(length(punch.diameter)) · Neck \(length(width)) · Centers \(length(distance))"
            } else if let l = punch.windowLength, let w = punch.windowWidth {
                shape = punch.kind == .cornerClip ? "Corner clip · \(length(l)) across × \(length(w)) along"
                    : punch.kind.isVNotch ? "V-notch · \(length(l)) × \(length(w)) deep · \(Dimensions.formatAngle(2 * atan2(l / 2, w)))°"
                    : punch.kind.isNotch ? "Edge notch · \(length(l)) × \(length(w)) deep · R\(length(punch.cornerRadius))"
                    : "\(length(l)) × \(length(w))" + (punch.diameter == 0 ? " · Square corners" : " R\(length(punch.diameter / 2))")
            } else {
                shape = punch.centerDistance.map { "\(length(punch.diameter)) × \(length($0 + punch.diameter))" } ?? "Ø\(length(punch.diameter))"
            }
            let turn = punch.degrees == 0 ? "" : "  ·  \(Dimensions.formatAngle(punch.rotation))°"
            return "Run \(punch.run)   ·   \(shape)   ·   X \(length(center.x))   ·   Y \(length(center.y))\(turn)"
        default:
            return "\(sheet.bendCount) bends   ·   \(sheet.punchCount) punches   ·   Stock \(length(sheet.thickness))"
        }
    }

    private func length(_ value: Double) -> String { unit.formatEditableLength(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Blank Layout").font(.headline)
                Spacer()
                Text("\(length(sheet.flatLength)) × \(length(sheet.blankWidth))").monospacedDigit()
            }
            GeometryReader { proxy in
                let layout = Map(size: proxy.size, sheet: sheet)
                Canvas { context, _ in draw(&context, layout) }
                    .background(Self.paper, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                    .onTapGesture { point in selection = pick(point, in: layout) }
                    .accessibilityLabel("Flat blank with origin at the lower left. Use Inspect to select a bend or punch.")
            }.frame(height: 300)
            HStack(spacing: 12) {
                Picker("Inspect", selection: $selection) {
                    Text("Blank").tag(Item.blank)
                    ForEach(sheet.bendDegrees.indices, id: \.self) { i in Text("Bend \(i + 1)").tag(Item.bend(i)) }
                    ForEach(sheet.flangeLayout.indices, id: \.self) { i in
                        let row = sheet.flangeLayout[i]
                        Text(row.flange.edge.rawValue.capitalized).tag(Item.flange(i))
                        ForEach(row.windows.indices, id: \.self) { j in
                            Text("\(row.flange.edge.rawValue.capitalized) window \(j + 1)").tag(Item.window(i, j))
                        }
                        ForEach(row.holes.indices, id: \.self) { j in
                            Text("\(row.flange.edge.rawValue.capitalized) hole \(j + 1)").tag(Item.wallHole(i, j))
                        }
                    }
                    ForEach(sheet.cutouts.indices, id: \.self) { i in Text("Punch \(i + 1)").tag(Item.punch(i)) }
                }.frame(width: 158)
                Text(summary).monospacedDigit().font(.callout).textSelection(.enabled)
            }
            HStack {
                Text("Select a punch or bend. X and Y start at the lower left.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Punch CSV…", action: exportPunches)
                    .disabled(sheet.punchCount == 0)
                    .help("Export the position, size and orientation of every punch in millimeters and degrees.")
                Menu("Export SVG…") {
                    Button("Cuts Only…") { export(false) }
                    Button("Cuts and Bend Lines…") { export(true) }.disabled(sheet.bendCount == 0)
                }.fixedSize()
                Button("Done") { dismiss() }
            }
        }.padding(16).frame(width: 620)
    }

    private static let paper = Color(red: 0.055, green: 0.093, blue: 0.15)
    private static let up = Color(red: 0.27, green: 0.88, blue: 0.98)
    private static let down = Color(red: 1, green: 0.67, blue: 0.30)

    private struct Map {
        let rect: CGRect
        let scale: Double
        init(size: CGSize, sheet: SheetMetalParameters) {
            let ratio = max(0, min((size.width - 60) / sheet.flatLength, (size.height - 64) / sheet.blankWidth))
            scale = ratio
            let w = ratio * sheet.flatLength, h = ratio * sheet.blankWidth
            rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        }
        func point(_ p: Point2) -> CGPoint { CGPoint(x: rect.minX + scale * p.x, y: rect.maxY - scale * p.y) }
    }

    private func pick(_ point: CGPoint, in map: Map) -> Item {
        var best = Double.infinity, result = Item.blank
        for (i, center) in sheet.flatPunchCenters.enumerated() {
            let p = map.point(center), cut = sheet.cutouts[i]
            if cut.kind.isNotch && !map.rect.insetBy(dx: -6, dy: -6).contains(point) { continue }
            let d = cut.coreDistance(fromOffset: Point2(point.x - p.x, p.y - point.y) / map.scale) * map.scale
            if d <= max(6, cut.cornerRadius * map.scale), d < best { best = d; result = .punch(i) }
        }
        for (i, row) in sheet.flangeLayout.enumerated() {
            for (j, window) in row.windows.enumerated() {
                let p = map.point(window.center)
                if abs(point.x - p.x) <= window.half.x * map.scale, abs(point.y - p.y) <= window.half.y * map.scale {
                    return .window(i, j)
                }
            }
            for (j, hole) in row.holes.enumerated() {
                let p = map.point(hole), d = hypot(point.x - p.x, point.y - p.y)
                if d <= max(6, (row.flange.holes?[j].diameter ?? 0) * map.scale / 2), d < best { best = d; result = .wallHole(i, j) }
            }
            let line = CGRect(origin: map.point(row.start), size: .zero).union(CGRect(origin: map.point(row.end), size: .zero))
            if result == .blank && line.insetBy(dx: -5, dy: -5).contains(point) { result = .flange(i) }
        }
        guard result == .blank, map.rect.insetBy(dx: -8, dy: -24).contains(point) else { return result }
        for (i, center) in sheet.bendCenters.enumerated() {
            let d = abs(point.x - map.point(Point2(center, 0)).x)
            if d < min(8, best) { best = d; result = .bend(i) }
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, _ map: Map) {
        func outline(_ edges: [Curve]) -> Path {
            var path = Path()
            if let start = edges.first?.point(.start) { path.move(to: map.point(start)) }
            for edge in edges {
                switch edge {
                case .line(_, let end): path.addLine(to: map.point(end))
                case let .arc(center, radius, start, sweep):
                    path.addRelativeArc(center: map.point(center), radius: radius * map.scale,
                                        startAngle: .radians(-start), delta: .radians(-sweep))
                default: break
                }
            }
            return path
        }
        var blank = outline(sheet.blankPerimeter)
        blank.closeSubpath()
        context.fill(blank, with: .color(.blue.opacity(0.19)))
        context.stroke(blank, with: .color(.white.opacity(0.88)), lineWidth: 1.3)
        for (i, row) in sheet.flangeLayout.enumerated() {
            var line = Path()
            line.move(to: map.point(row.start))
            line.addLine(to: map.point(row.end))
            let selected = selection == .flange(i)
            context.stroke(line, with: .color(selected ? .yellow : (row.flange.up ? Self.up : Self.down)),
                           style: StrokeStyle(lineWidth: selected ? 2.4 : 1.3, dash: [6, 3]))
            for (j, window) in row.windows.enumerated() {
                let rect = CGRect(origin: map.point(window.center + Point2(-window.half.x, window.half.y)),
                                  size: CGSize(width: 2 * window.half.x * map.scale, height: 2 * window.half.y * map.scale))
                let path = Path(rect)
                context.fill(path, with: .color(Self.paper))
                context.stroke(path, with: .color(selection == .window(i, j) ? .yellow : .white), lineWidth: 1.3)
            }
            for (j, center) in row.holes.enumerated() {
                let p = map.point(center)
                let r = (row.flange.holes?[j].diameter ?? 0) * map.scale / 2
                let hole = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                context.fill(hole, with: .color(Self.paper))
                context.stroke(hole, with: .color(selection == .wallHole(i, j) ? .yellow : .white), lineWidth: 1.3)
            }
        }
        var lastLabel = -Double.infinity
        for (i, bend) in sheet.bendStations.enumerated() {
            let x = map.point(Point2(bend.center, 0)).x
            let color = bend.degrees > 0 ? Self.up : Self.down
            let selected = selection == .bend(i)
            let band = CGRect(x: map.point(Point2(bend.start, 0)).x, y: map.rect.minY,
                              width: map.scale * bend.allowance, height: map.rect.height)
            context.fill(Path(band), with: .color(color.opacity(selected ? 0.52 : 0.12)))
            var line = Path()
            line.move(to: CGPoint(x: x, y: map.rect.minY))
            line.addLine(to: CGPoint(x: x, y: map.rect.maxY))
            context.stroke(line, with: .color(selected ? .white : color), style: StrokeStyle(lineWidth: selected ? 2 : 1.2,
                                                                                          dash: bend.degrees > 0 ? [6, 3] : [2, 3]))
            if x - lastLabel > 31 {
                let label = (bend.degrees > 0 ? "↑" : "↓") + String(bend.number)
                context.draw(Text(label).font(.caption.bold()).foregroundColor(color), at: CGPoint(x: x, y: map.rect.minY - 14))
                lastLabel = x
            }
        }
        for (i, center) in sheet.flatPunchCenters.enumerated() {
            let p = map.point(center)
            let cut = sheet.cutouts[i]
            let ring: Path
            if cut.kind.isNotch {
                ring = outline(cut.notchEdges(at: center))
            } else if cut.kind == .keyhole {
                var keyhole = outline(cut.boundary(at: center))
                keyhole.closeSubpath()
                ring = keyhole
            } else if cut.kind == .hexagon {
                var polygon = Path()
                polygon.addLines(cut.hexagonOffsets.map { map.point(center + $0) })
                polygon.closeSubpath()
                ring = polygon
            } else {
                let r = cut.cornerRadius * map.scale
                let span = cut.halfSpan * map.scale
                let bounds = CGRect(x: p.x - r - span.x, y: p.y - r - span.y, width: 2 * (r + span.x), height: 2 * (r + span.y))
                let rotation = CGAffineTransform(translationX: p.x, y: p.y)
                    .rotated(by: -cut.rotation).translatedBy(x: -p.x, y: -p.y)
                ring = Path(roundedRect: bounds, cornerRadius: r).applying(rotation)
            }
            if !cut.kind.isNotch { context.fill(ring, with: .color(Self.paper)) }
            let selected = selection == .punch(i)
            context.stroke(ring, with: .color(selected ? .yellow : .white.opacity(0.90)), lineWidth: selected ? 2.5 : 1)
            if selected {
                let guide = Path(CGRect(x: map.rect.minX, y: p.y, width: p.x - map.rect.minX, height: map.rect.maxY - p.y))
                context.stroke(guide, with: .color(.yellow.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        context.draw(Text("0, 0").font(.caption.monospacedDigit()).foregroundColor(.white.opacity(0.8)),
                     at: CGPoint(x: map.rect.minX, y: map.rect.maxY + 15))
    }
}
