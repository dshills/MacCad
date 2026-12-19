import MacCadCore
import MacCadSketch
import SwiftUI

struct SheetNestOptions {
    var width = "600", height = "350", margin = "10", gap = "4", quantity = ""
    var allowRotation = false
    var includeBends = false

    func layout(_ sheet: SheetMetalParameters) throws -> SheetNest {
        func mm(_ text: String) throws -> Double {
            guard let value = Double(text.trimmingCharacters(in: .whitespaces)) else {
                throw SketchError.invalid("Enter all four dimensions in millimeters.")
            }
            return value
        }
        let count = quantity.trimmingCharacters(in: .whitespaces)
        return try SheetNest(sheet: sheet, stock: Point2(mm(width), mm(height)), margin: mm(margin), gap: mm(gap),
                             allowRotation: allowRotation, quantity: count.isEmpty ? nil : (Int(count) ?? 0))
    }
}

struct SheetNestView: View {
    let sheet: SheetMetalParameters
    @Binding var options: SheetNestOptions
    let export: (SheetNest, Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let result = Result { try options.layout(sheet) }
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Nest Blanks", systemImage: "rectangle.split.3x3").font(.title3.bold())
                Spacer()
                Text("Blank  \(number(sheet.flatLength)) × \(number(sheet.blankWidth)) mm")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 12) {
                field("Width (mm)", $options.width)
                field("Height (mm)", $options.height)
                field("Margin (mm)", $options.margin)
                field("Gap (mm)", $options.gap)
                field("Copies", $options.quantity, placeholder: "Fill · max 64")
                Toggle("Allow 90° turns", isOn: $options.allowRotation).toggleStyle(.switch).controlSize(.small).fixedSize()
                    .help("Leave off to keep every blank in its original direction.")
            }
            switch result {
            case .success(let nest):
                canvas(nest)
                HStack(spacing: 16) {
                    let turns = nest.placements.filter(\.quarterTurn).count
                    Text("\(nest.placements.count) \(nest.placements.count == 1 ? "blank" : "blanks")").fontWeight(.semibold)
                    Label("\(turns) turned", systemImage: "rotate.left")
                    Spacer()
                    Text("\(nest.utilization, format: .percent.precision(.fractionLength(1))) net area")
                        .help("Developed material area after punches and reliefs divided by the entire stock area.")
                }.monospacedDigit()
            case .failure(let error):
                ContentUnavailableView("Check the stock layout", systemImage: "rectangle.dashed",
                                       description: Text(error.localizedDescription))
                    .frame(height: 300)
            }
            Divider()
            HStack {
                Toggle("Include bend lines", isOn: $options.includeBends).disabled(sheet.bendCount == 0)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export Nested DXF…") {
                    if let nest = try? result.get() { export(nest, options.includeBends && sheet.bendCount > 0) }
                }.buttonStyle(.borderedProminent).disabled((try? result.get()) == nil)
            }
            Text("One sheet · Based on rectangular blank bounds before later features. Stock border and margins are guides only.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(width: 720).background(Color(nsColor: .windowBackgroundColor))
    }

    private func field(_ title: String, _ value: Binding<String>, placeholder: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: value).textFieldStyle(.roundedBorder)
                .accessibilityLabel(title).monospacedDigit()
        }
    }

    nonisolated private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...3))) }

    private func canvas(_ nest: SheetNest) -> some View {
        let perimeter = sheet.blankPerimeter
        let holes = sheet.blankCutouts
        let bends = sheet.flangeLayout.map { ($0.start, $0.end, $0.flange.up) }
            + zip(sheet.bendCenters, sheet.bendDegrees).map { (Point2($0, 0), Point2($0, sheet.width), $1 > 0) }
        return Canvas { context, size in
            let scale = min((size.width - 76) / nest.stock.x, (size.height - 58) / nest.stock.y)
            let w = nest.stock.x * scale, h = nest.stock.y * scale
            let stock = CGRect(x: (size.width - w) / 2 + 10, y: (size.height - h) / 2 + 6, width: w, height: h)
            let ink = Color(red: 0.74, green: 0.85, blue: 0.98)
            let paper = Color(red: 0.07, green: 0.13, blue: 0.21)
            context.fill(Path(stock), with: .color(paper))
            context.stroke(Path(stock), with: .color(ink.opacity(0.8)), lineWidth: 1)
            let border = nest.margin * scale
            if border > 1 {
                context.stroke(Path(stock.insetBy(dx: border, dy: border)), with: .color(ink.opacity(0.43)),
                               style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))
            }
            func dimension(_ value: Double) -> Text {
                Text(number(value) + " mm").font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundColor(ink)
            }
            context.draw(dimension(nest.stock.x), at: CGPoint(x: stock.midX, y: stock.minY - 17))
            var vertical = context
            vertical.translateBy(x: stock.minX - 17, y: stock.midY)
            vertical.rotate(by: .degrees(-90))
            vertical.draw(dimension(nest.stock.y), at: .zero)
            for item in nest.placements {
                func point(_ p: Point2) -> CGPoint {
                    let q = item.point(p)
                    return CGPoint(x: stock.minX + q.x * scale, y: stock.maxY - q.y * scale)
                }
                var shape = Path()
                func contour(_ edges: [Curve]) {
                    if let start = edges.first?.point(.start) { shape.move(to: point(start)) }
                    for edge in edges {
                        switch edge {
                        case .line(_, let end): shape.addLine(to: point(end))
                        case .arc(let center, let r, let start, let sweep):
                            let angle = start + (item.quarterTurn ? .pi / 2 : 0)
                            shape.addRelativeArc(center: point(center), radius: r * scale,
                                                 startAngle: .radians(-angle), delta: .radians(-sweep))
                        case .circle(let center, let r):
                            let c = point(center), radius = r * scale
                            shape.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
                        default: break
                        }
                    }
                    shape.closeSubpath()
                }
                contour(perimeter)
                for hole in holes { contour(hole) }
                let color = item.quarterTurn ? Color(red: 1, green: 0.73, blue: 0.35) : Color(red: 0.27, green: 0.81, blue: 1)
                context.fill(shape, with: .color(color.opacity(0.32)), style: FillStyle(eoFill: true))
                context.stroke(shape, with: .color(color), lineWidth: 1)
                if options.includeBends {
                    for (start, end, up) in bends {
                        var line = Path()
                        line.move(to: point(start))
                        line.addLine(to: point(end))
                        context.stroke(line, with: .color(up ? .white : .pink), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
            }
        }.frame(height: 300)
            .background(LinearGradient(colors: [Color(red: 0.035, green: 0.064, blue: 0.12), Color(red: 0.08, green: 0.15, blue: 0.23)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel("Sheet with \(nest.placements.count) blanks. Amber blanks are turned 90 degrees.")
    }
}
