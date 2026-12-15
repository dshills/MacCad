import SwiftUI

/// Keep the recovered XY frame fixed. Dashes mark recesses drilled from below.
struct PlatePlot {
    let plate: PlateRecipe
    let stock: CGRect
    let scale: CGFloat

    init(plate: PlateRecipe, size: CGSize) {
        self.plate = plate
        scale = max(0, min((size.width - 36) / plate.size.x, (size.height - 36) / plate.size.y))
        let w = plate.size.x * scale, h = plate.size.y * scale
        stock = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    func point(_ position: PlateRecipe.Center) -> CGPoint {
        CGPoint(x: stock.minX + scale * position.x, y: stock.maxY - scale * position.y)
    }

    func pick(_ p: CGPoint) -> Int? {
        guard scale > 0, stock.contains(p) else { return nil }
        var nearest: Int?, distance = CGFloat.infinity
        for (i, group) in plate.holeGroups.enumerated() {
            for cut in group.cuts {
                let q = point(cut.center), d = hypot(p.x - q.x, p.y - q.y)
                if d <= max(8, cut.radius * scale + 3), d < distance {
                    nearest = i
                    distance = d
                }
            }
        }
        return nearest
    }
}

struct PlateLayoutView: View {
    let plate: PlateRecipe
    @State private var selected: Int?
    private static let gold = Color(red: 1, green: 0.76, blue: 0.38)
    private static let ice = Color(red: 0.52, green: 0.88, blue: 0.99)
    private static let steel = Color(red: 0.57, green: 0.70, blue: 0.83)
    private var index: Int? {
        selected ?? plate.holeGroups.firstIndex { $0.cuts.first?.ring != nil } ?? plate.holeGroups.indices.first
    }

    private func mm(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...5)))
    }

    private func name(_ group: PlateRecipe.HoleGroup) -> String {
        if group.drill.depth != nil { return "Counterbore" }
        if group.drill.angle != nil { return "Countersink" }
        return group.drill.blind == nil ? "Through hole" : "Blind hole"
    }

    private func detail(_ group: PlateRecipe.HoleGroup) -> String {
        let d = group.drill
        var text = "Ø \(mm(d.diameter)) mm   ·   " + (d.blind.map { "\(mm($0)) mm deep" } ?? "Through")
        if let diameter = d.recess { text += "   ·   Ø \(mm(diameter))" }
        if let depth = d.depth { text += " × \(mm(depth)) mm" }
        if let angle = d.angle { text += " × \(mm(angle))°" }
        return text
    }

    var body: some View {
        HStack(spacing: 0) {
            if !plate.holeGroups.isEmpty {
                ScrollViewReader { proxy in
                    List(selection: Binding<Int?>(get: { index }, set: { selected = $0 })) {
                        ForEach([true, false], id: \.self) { top in
                            let rows = plate.holeGroups.indices.filter { plate.holeGroups[$0].drill.top == top }
                            if !rows.isEmpty {
                                Section(top ? "Top" : "Underside") {
                                    ForEach(rows, id: \.self) { i in
                                        row(plate.holeGroups[i]).tag(i).id(i)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: index, initial: true) { _, i in
                        if let i { proxy.scrollTo(i) }
                    }
                }.frame(width: 238)
                Divider()
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Verified plate", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(Self.ice).font(.headline)
                    Spacer()
                    Text("\(plate.holeCount) holes   /   \(plate.parameters.count) parameters")
                        .foregroundStyle(.white.opacity(0.75))
                }
                GeometryReader { geo in
                    let plot = PlatePlot(plate: plate, size: geo.size)
                    diagram(plot)
                        .contentShape(Rectangle())
                        .onTapGesture { p in if let i = plot.pick(p) { selected = i } }
                        .help("Click a bore to select its entire group. Dashed circles open on the underside.")
                }
                if let index {
                    info(plate.holeGroups[index], index: index)
                }
                Divider().overlay(.white.opacity(0.15))
                Text("Blank   \(mm(plate.size.x)) × \(mm(plate.size.y)) × \(mm(plate.size.z)) mm")
                    .monospacedDigit().foregroundStyle(.white.opacity(0.8))
            }
            .padding(20)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.06, green: 0.13, blue: 0.21),
                                                 Color(red: 0.03, green: 0.07, blue: 0.12)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }

    private func row(_ group: PlateRecipe.HoleGroup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name(group)).font(.body.weight(.medium))
                Text("Ø \(mm(group.drill.diameter)) mm" + (group.cuts.first?.ring == nil ? "" : "   ·   Bolt circle"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text("× \(group.cuts.count)").monospacedDigit()
        }.padding(.vertical, 3)
    }

    private func info(_ group: PlateRecipe.HoleGroup, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(group.cuts.count) × \(name(group))").font(.title3.weight(.semibold)).foregroundStyle(Self.gold)
                Spacer()
                Text(group.drill.top ? "Top face" : "Underside").foregroundStyle(Self.ice)
            }
            Text(detail(group)).monospacedDigit()
            if let id = group.cuts.first?.ring {
                let ring = plate.rings[id - 1]
                Text("Ø \(mm(ring.diameter)) mm at \(mm(ring.phase))°   ·   \(ring.pitchName)   /   \(ring.phaseName)")
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(Self.ice).textSelection(.enabled)
            } else {
                Text("hole_\(index + 1)_diameter").font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Self.ice).textSelection(.enabled)
            }
        }
    }

    private func diagram(_ plot: PlatePlot) -> some View {
        let focus = index
        return Canvas { context, size in
            guard plot.scale > 0 else { return }
            let stock = plot.stock
            var grid = Path()
            for x in stride(from: 0.0, to: size.width, by: 20.0) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: 0.0, to: size.height, by: 20.0) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.06)), lineWidth: 0.7)
            context.fill(Path(stock), with: .color(Self.ice.opacity(0.13)))
            context.stroke(Path(stock), with: .color(Self.steel), lineWidth: 1.4)
            func circle(_ p: CGPoint, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            }
            var axes = Path()
            axes.move(to: CGPoint(x: stock.minX - 8, y: stock.midY))
            axes.addLine(to: CGPoint(x: stock.maxX + 8, y: stock.midY))
            axes.move(to: CGPoint(x: stock.midX, y: stock.minY - 8))
            axes.addLine(to: CGPoint(x: stock.midX, y: stock.maxY + 8))
            context.stroke(axes, with: .color(Self.ice.opacity(0.44)), style: .init(lineWidth: 0.9, dash: [12, 4, 3, 4]))
            if let focus, let id = plate.holeGroups[focus].cuts.first?.ring {
                let pitch = plate.rings[id - 1].diameter * plot.scale / 2
                context.stroke(circle(CGPoint(x: stock.midX, y: stock.midY), pitch), with: .color(Self.gold),
                               style: .init(lineWidth: 1.1, dash: [6, 4]))
            }
            for (i, group) in plate.holeGroups.enumerated() {
                let lit = focus == i
                let color = lit ? Self.gold : group.drill.top ? Self.steel : Self.ice
                let outline = StrokeStyle(lineWidth: lit ? 2.1 : 1.2, dash: group.drill.top ? [] : [4, 3])
                for cut in group.cuts {
                    let p = plot.point(cut.center)
                    let outer = circle(p, max(1, cut.radius * plot.scale))
                    context.fill(outer, with: .color(color.opacity(lit ? 0.42 : 0.17)))
                    let inner = circle(p, max(1, group.drill.diameter * plot.scale / 2))
                    context.fill(inner, with: .color(.black.opacity(0.65)))
                    if group.drill.recess != nil {
                        context.stroke(inner, with: .color(color.opacity(0.8)), lineWidth: 0.9)
                    }
                    context.stroke(outer, with: .color(color), style: outline)
                    if lit { context.fill(circle(p, 1.7), with: .color(Self.gold)) }
                }
            }
        }
    }
}
