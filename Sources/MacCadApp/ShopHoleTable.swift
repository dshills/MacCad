import Foundation
import MacCadCore
import simd
import SwiftUI

extension ShopDrawingSettings.HoleTable.Datum {
    var title: String {
        switch self {
        case .lowerLeft: "Lower left"
        case .lowerRight: "Lower right"
        case .upperLeft: "Upper left"
        case .upperRight: "Upper right"
        case .center: "Bounds center"
        case .hole: "Hole center"
        }
    }
}

struct ShopHoleTable: Sendable {
    typealias Layout = ShopDrawingSettings.HoleTable

    // Entry is always verified. A stacked body can have a different mouth than the
    // source cut. Never infer a bore, depth or treatment from that mouth alone.
    struct Cut: Sendable, Encodable {
        let diameterMM: Double
        let termination: String
        var depthMM: Double?
        var offsetMM: Double?
        var pointDegrees: Double?
        var counterboreDepthMM: Double?
        var countersinkDegrees: Double?

        init(_ hole: HoleParameters, scale: Double) {
            diameterMM = hole.diameter * scale
            switch hole.depth {
            case .throughAll: termination = "THRU"
            case .blind(let depth):
                termination = "BLIND"
                depthMM = depth * scale
                pointDegrees = hole.drillPointAngle.map { $0 * 180 / .pi }
            case .toFace:
                termination = "TO FACE"
                offsetMM = hole.endOffset.map { $0 * scale }
            }
            switch hole.entrance {
            case .counterbore(_, let depth): counterboreDepthMM = depth * scale
            case .countersink(_, let angle): countersinkDegrees = angle * 180 / .pi
            case .standard: break
            }
        }
    }

    struct Row: Encodable, Sendable {
        let tag: String
        let center: ShopDrawingHoleCenter
        let xMM: Double, yMM: Double, entryMM: Double
        let cut: Cut?

        func detail(unit: LengthUnit) -> String {
            guard let cut else { return "Entry only" }
            func n(_ mm: Double) -> String { ShopHoleTable.number(mm, unit) }
            func angle(_ degrees: Double) -> String { ShopHoleTable.number(degrees, .mm) + "°" }
            var tokens = [cut.depthMM.map { n($0) + " deep" } ?? cut.termination]
            if let offset = cut.offsetMM, offset != 0 { tokens.append("offset " + n(offset)) }
            if let depth = cut.counterboreDepthMM { tokens.append("⌴ Ø\(n(entryMM)) × \(n(depth))") }
            if let degrees = cut.countersinkDegrees { tokens.append("⌵ Ø\(n(entryMM)) × \(angle(degrees))") }
            if let degrees = cut.pointDegrees { tokens.append("point " + angle(degrees)) }
            return tokens.joined(separator: "  ·  ")
        }
    }

    static func number(_ mm: Double, _ unit: LengthUnit) -> String {
        let digits = unit == .mm ? 3 : unit == .m ? 6 : 5
        let result = String(format: "%.*f", digits, mm / unit.multiplier)
        return result == "-0." + String(repeating: "0", count: digits) ? String(result.dropFirst()) : result
    }

    let layout: Layout
    let offset: SIMD2<Double>
    let datumTitle: String
    let rows: [Row]
    let missing: [String]
    var view: ShopDrawingSheet.View { .init(dimensionView: layout.view) }

    init(_ request: Layout, sheet: ShopDrawingSheet) throws {
        let projection = ShopDrawingSheet.View(dimensionView: request.view)
        let half = projection.extents(of: sheet.size) / 2
        let entries = sheet.visibleEntries[projection] ?? [:]
        var anchors = request.anchors
        var slots = Dictionary(uniqueKeysWithValues: anchors.enumerated().map { ($1, $0 + 1) })
        var used = Set<Int>()
        var points: [(Int, ShopDrawingCenter, ShopDrawingHole)] = []
        for hole in sheet.holes where hole.isEndOn(in: projection) {
            for center in hole.centers where entries[center.id] != nil {
                let matches = center.aliasIDs.union([center.id]).compactMap { slots[$0] }
                let index = matches.first ?? (anchors.count + 1)
                guard matches.count <= 1, used.insert(index).inserted else {
                    throw ShopDrawingError.message("Several holes share a saved tag. Reset the hole table tags and review the map.")
                }
                if matches.isEmpty {
                    slots[center.id] = index
                    anchors.append(center.id)
                }
                points.append((index, center, hole))
            }
        }
        guard !points.isEmpty else {
            throw ShopDrawingError.message("No visible end-on hole entries in \(projection.title). Choose a different view or turn off Hole Table.")
        }
        layout = try Layout(view: request.view, datum: request.datum, reference: request.reference,
                            order: request.order, anchors: anchors, ordinates: request.ordinates)
        func tag(_ i: Int) -> String { String(format: "H%02d", i) }
        missing = (1...anchors.count).filter { !used.contains($0) }.map(tag)
        let origin: SIMD2<Double>
        var title = request.datum.title
        switch request.datum {
        case .lowerLeft: origin = -half
        case .lowerRight: origin = SIMD2(half.x, -half.y)
        case .upperLeft: origin = SIMD2(-half.x, half.y)
        case .upperRight: origin = half
        case .center: origin = .zero
        case .hole:
            guard let id = request.reference, let datum = points.first(where: { $0.1.represents(id) }) else {
                throw ShopDrawingError.message("The datum hole is no longer visible in \(projection.title). Choose another datum in Hole Table.")
            }
            origin = projection.project(datum.1.world - sheet.origin)
            title = "Center of " + tag(datum.0)
        }
        offset = origin
        datumTitle = title
        // A few ulps of transform noise should not reorder aligned rows.
        func key(_ value: Double) -> Double { (value * 1e7).rounded() }
        let ordered = points.map { index, center, hole in
            let xy = projection.project(center.world - sheet.origin) - origin
            return (index, Row(tag: tag(index), center: center.id, xMM: xy.x, yMM: xy.y,
                               entryMM: 2 * hole.entranceRadius, cut: hole.tableCut))
        }.sorted { a, b in
            let p = a.1, q = b.1
            switch request.order {
            case .tag: return a.0 < b.0
            case .xThenY: return (key(p.xMM), key(p.yMM), a.0) < (key(q.xMM), key(q.yMM), b.0)
            case .yThenX: return (key(p.yMM), key(p.xMM), a.0) < (key(q.yMM), key(q.xMM), b.0)
            case .diameter: return (key(p.cut?.diameterMM ?? p.entryMM), a.0) < (key(q.cut?.diameterMM ?? q.entryMM), b.0)
            }
        }
        rows = ordered.map { $0.1 }
    }

    var csv: String {
        var lines = ["Tag,View,Datum,X_mm,Y_mm,Entry_mm,Bore_mm,Termination,Depth_mm,End_offset_mm,Point_deg,Counterbore_depth_mm,Countersink_deg"]
        func field(_ n: Double?) -> String {
            guard let n else { return "" }
            return String(format: "%.9f", abs(n) < 0.5e-9 ? 0 : n)
        }
        // Fields are controlled labels or fixed decimal numbers, never user-entered text.
        for row in rows {
            let cut = row.cut
            let values = [row.tag, view.title, datumTitle, field(row.xMM), field(row.yMM),
                          field(row.entryMM), field(cut?.diameterMM), cut?.termination ?? "ENTRY ONLY",
                          field(cut?.depthMM), field(cut?.offsetMM), field(cut?.pointDegrees),
                          field(cut?.counterboreDepthMM), field(cut?.countersinkDegrees)]
            lines.append(values.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    func ranges(on paper: ShopDrawingSettings.PaperSize) -> [Range<Int>] {
        let count = (paper == .letter || paper == .a4) ? 10 : 14
        return stride(from: 0, to: rows.count, by: count).map { $0..<min(rows.count, $0 + count) }
    }
}

struct ShopHoleTableEditor: View {
    typealias Layout = ShopHoleTable.Layout
    @Environment(\.dismiss) private var dismiss
    let sheet: ShopDrawingSheet
    @Binding var layout: Layout?
    @State private var view: ShopDrawingDimension.View
    @State private var datum: Layout.Datum
    @State private var reference: ShopDrawingHoleCenter?
    @State private var order: Layout.Order
    @State private var ordinates: Layout.Ordinates?
    @State private var reset = false

    init(sheet: ShopDrawingSheet, layout: Binding<Layout?>) {
        self.sheet = sheet
        _layout = layout
        let value = layout.wrappedValue
        let first = ShopDrawingDimension.View.allCases.first { !sheet.centers(for: $0).isEmpty }
        _view = State(initialValue: value?.view ?? first ?? .top)
        _datum = State(initialValue: value?.datum ?? .lowerLeft)
        _reference = State(initialValue: value?.reference)
        _order = State(initialValue: value?.order ?? .tag)
        _ordinates = State(initialValue: value?.ordinates)
    }

    private var result: Result<ShopHoleTable, Error> {
        Result {
            let layout = try Layout(view: view, datum: datum, reference: datum == .hole ? reference : nil,
                                    order: order, anchors: reset ? [] : layout?.anchors ?? [], ordinates: ordinates)
            return try ShopHoleTable(layout, sheet: sheet)
        }
    }

    var body: some View {
        let resolved = result
        let table = try? resolved.get()
        VStack(alignment: .leading, spacing: 15) {
            Label("Hole Table", systemImage: "tablecells").font(.title2.bold())
            Text("Append a tagged map and X/Y coordinates to the PDF. Positive X runs right and positive Y runs up.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("View", selection: $view) {
                ForEach(ShopDrawingDimension.View.allCases, id: \.self) { v in
                    Text("\(ShopDrawingSheet.View(dimensionView: v).title) · \(sheet.centers(for: v).count)").tag(v)
                }
            }.pickerStyle(.segmented)
            HStack {
                Picker("Origin", selection: $datum) {
                    ForEach(Layout.Datum.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Sort", selection: $order) {
                    Text("Tag").tag(Layout.Order.tag)
                    Text("X then Y").tag(Layout.Order.xThenY)
                    Text("Y then X").tag(Layout.Order.yThenX)
                    Text("Bore diameter").tag(Layout.Order.diameter)
                }
            }
            Picker("Ordinate sheets", selection: $ordinates) {
                Text("Off").tag(Layout.Ordinates?.none)
                Text("X").tag(Optional(Layout.Ordinates.x))
                Text("Y").tag(Optional(Layout.Ordinates.y))
                Text("X and Y").tag(Optional(Layout.Ordinates.both))
            }.pickerStyle(.segmented)
                .help("Add PDF sheets with dimensions from the same origin. Aligned holes share an ordinate.")
            if datum == .hole {
                let centers = sheet.centers(for: view)
                Picker("Reference", selection: $reference) {
                    Text("Choose a visible center").tag(ShopDrawingHoleCenter?.none)
                    if let reference, !centers.contains(where: { $0.id == reference }) {
                        Text(centers.first(where: { $0.represents(reference) })?.label ?? "Missing reference").tag(Optional(reference))
                    }
                    ForEach(centers) { Text($0.label).tag(Optional($0.id)) }
                }
            }
            if let table {
                sample(table)
                if !table.missing.isEmpty {
                    Text("Reserved tags outside this view   " + table.missing.prefix(8).joined(separator: ", "))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            } else if case .failure(let error) = resolved {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, minHeight: 92)
            }
            if layout?.anchors.isEmpty == false {
                Toggle("Renumber all tags and release reserved numbers", isOn: $reset)
            }
            Divider()
            HStack {
                if layout != nil { Button("Remove Table") { layout = nil; dismiss() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(layout == nil ? "Add Table" : "Apply") {
                    if let table { layout = table.layout; dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(table == nil)
            }
        }.padding(22).frame(width: 555)
    }

    private func sample(_ table: ShopHoleTable) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(table.rows.count) entries   /   \(table.datumTitle)   /   \(sheet.unit.rawValue)").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    ForEach(table.rows, id: \.tag) { row in
                        HStack {
                            Text(row.tag).bold().foregroundStyle(Color.accentColor).frame(width: 42, alignment: .leading)
                            Text("X " + ShopHoleTable.number(row.xMM, sheet.unit)).frame(width: 100, alignment: .trailing)
                            Text("Y " + ShopHoleTable.number(row.yMM, sheet.unit)).frame(width: 100, alignment: .trailing)
                            Text("Ø " + ShopHoleTable.number(row.cut?.diameterMM ?? row.entryMM, sheet.unit))
                            Text(row.detail(unit: sheet.unit)).foregroundStyle(.secondary)
                        }.font(.callout.monospacedDigit())
                    }
                }
            }.frame(height: 154)
        }.padding(10).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

// Route the short diagonal near the tag's own center, then run horizontally
// to the margin. Prefer open lanes over a straight line through another bore.
extension ShopHoleTable {
    struct Leader {
        let tag: String
        let path: [CGPoint]
        var point: CGPoint { path[0] }
        var y: Double { path[2].y }
    }

    func leaders(in frame: CGRect, scale: Double, zero: CGPoint, rows range: Range<Int>,
                 left: Double, right: Double) -> [Leader] {
        typealias Point = SIMD2<Double>
        let locations = rows.map { row in
            Point(zero.x + scale * row.xMM, zero.y + scale * row.yMM)
        }
        func distance(_ p: Point, to a: Point, _ b: Point) -> Double {
            let ab = b - a
            let u = simd_dot(p - a, ab) / max(1e-12, simd_length_squared(ab))
            return simd_distance(p, a + max(0, min(1, u)) * ab)
        }
        var result: [Leader] = []
        for isLeft in [true, false] {
            let edge = isLeft ? left : right
            let side = range.filter { (locations[$0].x < frame.midX) == isLeft }.sorted {
                let a = locations[$0], b = locations[$1]
                return (a.y.rounded(), abs(a.x - edge), $0) < (b.y.rounded(), abs(b.x - edge), $1)
            }
            var last = frame.minY - 21
            for (index, i) in side.enumerated() {
                let p = locations[i]
                let ceiling = frame.maxY - Double(side.count - index - 1) * 21
                let floor = last + 21
                let ideal = min(ceiling, max(floor, p.y))
                var best = Double.infinity
                var path: [CGPoint] = []
                let neighbors = locations.indices.filter { abs(locations[$0].y - p.y) < 145 && $0 != i }
                for step in -32...32 {
                    let y = min(ceiling, max(floor, ideal + Double(step) * 3))
                    var cost = abs(p.y - y)
                    if cost >= best { continue }
                    let dx = min(abs(p.y - y), max(0, abs(edge - p.x) - 8))
                    let bend = Point(p.x + (isLeft ? -dx : dx), y), end = Point(edge, y)
                    for j in neighbors {
                        let d = min(distance(locations[j], to: p, bend), distance(locations[j], to: bend, end))
                        let space = rows[j].entryMM * scale / 2 + 3
                        if d < space { cost += 36 + (space - d) * 6 }
                        if cost >= best { break }
                    }
                    if cost < best {
                        path = [p, bend, end].map { CGPoint(x: $0.x, y: $0.y) }
                        best = cost
                    }
                }
                let leader = Leader(tag: rows[i].tag, path: path)
                result.append(leader)
                last = leader.y
            }
        }
        return result
    }
}

extension ShopHoleTable {
    struct Station: Encodable, Sendable {
        let valueMM: Double
        var tags: [String]
        var isDatum: Bool { valueMM == 0 }
    }

    struct OrdinateSheet: Encodable, Sendable {
        let x, y: [Station]
    }

    /// One extension line per distinct projected coordinate. Include a zero
    /// even when the chosen datum is not itself a hole center.
    func ordinateSheets(on paper: ShopDrawingSettings.PaperSize) -> [OrdinateSheet] {
        guard let option = layout.ordinates else { return [] }
        let capacity = (paper == .letter || paper == .a4) ? 17 : 26
        func group(_ value: (Row) -> Double) -> [[Station]] {
            var zero = Station(valueMM: 0, tags: []), values: [Station] = []
            for row in rows.sorted(by: { value($0) < value($1) }) {
                let mm = value(row)
                if abs(mm) < 1e-7 { zero.tags.append(row.tag) }
                else if let last = values.last, abs(mm - last.valueMM) < 1e-7 {
                    values[values.count - 1].tags.append(row.tag)
                } else { values.append(Station(valueMM: mm, tags: [row.tag])) }
            }
            if values.isEmpty { return [[zero]] }
            return stride(from: 0, to: values.count, by: capacity).map { start in
                var stations = Array(values[start..<min(start + capacity, values.count)])
                stations.insert(zero, at: stations.firstIndex { $0.valueMM > 0 } ?? stations.endIndex)
                return stations
            }
        }
        let xs = option == .y ? [] : group { $0.xMM }
        let ys = option == .x ? [] : group { $0.yMM }
        return (0..<max(xs.count, ys.count)).map { index in
            OrdinateSheet(x: index < xs.count ? xs[index] : [], y: index < ys.count ? ys[index] : [])
        }
    }

    /// Project the sorted label positions onto a minimum-spacing constraint.
    /// Pool adjacent collisions so the jogs fan out around each dense cluster.
    static func spread(_ anchors: [Double], in range: ClosedRange<Double>, spacing: Double = 17) -> [Double] {
        guard anchors.count > 1 else { return anchors }
        let gap = min(spacing, (range.upperBound - range.lowerBound) / Double(anchors.count - 1))
        let upper = range.upperBound - gap * Double(anchors.count - 1)
        var blocks = [(mean: Double, count: Int)]()
        for (i, anchor) in anchors.enumerated() {
            var mean = anchor - Double(i) * gap, count = 1
            while let last = blocks.last, last.mean > mean {
                mean = (last.mean * Double(last.count) + mean * Double(count)) / Double(last.count + count)
                count += last.count
                blocks.removeLast()
            }
            blocks.append((mean, count))
        }
        var labels = [Double]()
        for block in blocks {
            let start = min(upper, max(range.lowerBound, block.mean))
            for _ in 0..<block.count { labels.append(start + Double(labels.count) * gap) }
        }
        return labels
    }
}
