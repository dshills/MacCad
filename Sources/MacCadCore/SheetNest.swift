import Foundation
import MacCadSketch

/// One stock sheet, one developed feature. Use the full rectangular envelope
/// even for a notched outline. This keeps the gap independent of the tooling.
public struct SheetNest: Sendable {
    public struct Placement: Equatable, Sendable {
        public let origin: Point2
        public let size: Point2
        public let quarterTurn: Bool

        /// The lower-left corner of the envelope and the transformed blank
        /// origin differ after a quarter turn.
        public var offset: Point2 { quarterTurn ? origin + Point2(size.x, 0) : origin }
        public func point(_ p: Point2) -> Point2 {
            offset + (quarterTurn ? Point2(-p.y, p.x) : p)
        }
    }

    public static let limit = SketchDXF.maximumNestedBlanks
    public let sheet: SheetMetalParameters
    public let stock: Point2
    public let margin: Double
    public let gap: Double
    public let allowRotation: Bool
    public let placements: [Placement]
    public let blankArea: Double
    public var utilization: Double { blankArea * Double(placements.count) / (stock.x * stock.y) }

    public init(sheet: SheetMetalParameters, stock: Point2, margin: Double, gap: Double,
                allowRotation: Bool, quantity: Int? = nil) throws {
        guard (0.01...100_000).contains(stock.x), (0.01...100_000).contains(stock.y) else {
            throw SketchError.invalid("Stock dimensions must be between 0.01 and 100,000 mm.")
        }
        guard margin >= 0, margin * 2 < min(stock.x, stock.y) else {
            throw SketchError.invalid("Choose a nonnegative edge margin that leaves usable stock.")
        }
        guard (0.01...100_000).contains(gap) else {
            throw SketchError.invalid("Leave at least 0.01 mm between blanks and no more than 100,000 mm.")
        }
        if let quantity, !(1...Self.limit).contains(quantity) {
            throw SketchError.invalid("Choose 1–64 blanks or fill the sheet.")
        }
        let usable = stock - Point2(repeating: 2 * margin)
        let blank = Point2(sheet.flatLength, sheet.blankWidth)
        let target = quantity ?? Self.limit
        func fit(_ length: Double, _ span: Double) -> Int {
            let ratio = (length + gap) / (span + gap)
            // At a nominal exact fit, a rounded quotient can be one ulp low.
            return max(0, min(target, Int(floor(ratio + 8 * ratio.ulp))))
        }
        var best = [Placement]()
        var bestTurns = Int.max
        // Enumerate the number of unturned rows, then fill the remainder
        // with turned rows. Repeat along the other axis for mixed columns.
        for columns in [false, true] {
            func axes(_ point: Point2) -> Point2 { columns ? Point2(point.y, point.x) : point }
            let available = axes(usable), plain = axes(blank), turned = Point2(plain.y, plain.x)
            let regularCount = fit(available.x, plain.x)
            let rotatedCount = allowRotation ? fit(available.x, turned.x) : 0
            for rows in 0...fit(available.y, plain.y) {
                let start = Double(rows) * (plain.y + gap)
                let more = rotatedCount == 0 ? 0 : fit(available.y - start, turned.y)
                let normal = min(target, rows * regularCount)
                let turns = min(target - normal, more * rotatedCount)
                guard normal + turns > best.count || (normal + turns == best.count && turns < bestTurns) else { continue }
                best.removeAll(keepingCapacity: true)
                bestTurns = turns
                for rotated in [false, true] {
                    let size = rotated ? turned : plain
                    let count = rotated ? rotatedCount : regularCount
                    for index in 0..<(rotated ? turns : normal) {
                        let x = Double(index % count) * (size.x + gap)
                        let y = (rotated ? start : 0) + Double(index / count) * (size.y + gap)
                        best.append(.init(origin: axes(Point2(x + margin, y + margin)),
                                          size: axes(size), quarterTurn: rotated))
                    }
                }
            }
        }
        guard !best.isEmpty else { throw SketchError.invalid("No blank fits. Increase the stock or reduce the margin.") }
        if let quantity, best.count < quantity {
            throw SketchError.invalid("This layout fits \(best.count) of \(quantity) blanks. Reduce the quantity or increase the stock.")
        }
        let net = Curve.enclosedArea(sheet.blankPerimeter) - sheet.blankCutouts.reduce(0) { $0 + Curve.enclosedArea($1) }
        guard net > 0, net.isFinite else { throw SketchError.invalid("Check the developed outline and openings.") }
        self.sheet = sheet
        self.stock = stock
        self.margin = margin
        self.gap = gap
        self.allowRotation = allowRotation
        self.placements = best
        self.blankArea = net
    }

    public func dxf(includeBends: Bool) throws -> Data {
        let geometry = sheet.flatGeometry(includeBends: includeBends)
        return try SketchDXF.encodeSheetNest(geometry.curves, layers: geometry.layers,
                                            copies: placements.map { ($0.offset, $0.quarterTurn) })
    }
}
