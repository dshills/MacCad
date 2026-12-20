import Foundation
import simd

/// Analytic 2D model-space DXF in the sketch's local XY coordinates.
public enum SketchDXF {
    public static let maximumFileSize = 512 * 1024
    public static let maximumCurveCount = 180
    public static let maximumNestedBlanks = 64
    private static let blankCurveLimit = 4 + 8 * 64 + 16

    public enum Unit: String, CaseIterable, Sendable {
        case mm, cm, m, inch = "in", foot = "ft"
        fileprivate var code: Int { switch self { case .inch: 1; case .foot: 2; case .mm: 4; case .cm: 5; case .m: 6 } }
        fileprivate var millimeters: Double { switch self { case .inch: 25.4; case .foot: 304.8; case .mm: 1; case .cm: 10; case .m: 1000 } }
    }

    /// A missing, unitless, unsupported, or repeated $INSUNITS needs an explicit choice.
    public static func declaredUnit(in data: Data) throws -> Unit? { try Document(data).unit }

    public static func decode(_ data: Data, unit override: Unit? = nil) throws -> SketchDraft {
        let document = try Document(data)
        guard let unit = override ?? document.unit else {
            throw SketchError.invalid("The DXF has no unambiguous supported units. Choose the source units.")
        }
        var records = document.entities[...], entities: [SketchEntity] = []
        while let marker = records.popFirst() {
            try Task.checkCancellation()
            guard marker.code == 0, let kind = EntityKind(rawValue: marker.value) else {
                throw SketchError.invalid("Unsupported sketch DXF entity \(marker.value.prefix(40)). Use LINE, ARC, CIRCLE, POLYLINE, or LWPOLYLINE.")
            }
            let fields = records.prefix { $0.code != 0 }
            records = records.dropFirst(fields.count)
            let remaining = maximumCurveCount - entities.count
            guard remaining > 0 else { throw curveLimit }
            let curves = kind == .legacy
                ? try EntityKind.legacyPolyline(fields, records: &records, scale: unit.millimeters, remaining: remaining)
                : try kind.curves(from: fields, scale: unit.millimeters, remaining: remaining)
            for curve in curves {
                try validate(curve)
                entities.append(SketchEntity(curve))
            }
        }
        guard !entities.isEmpty else { throw SketchError.invalid("The DXF has no model-space curves.") }
        return SketchDraft(entities: entities, constraints: joinedEndpoints(in: entities))
    }

    public enum Layer: String, Sendable { case outline = "0", cut = "CUT", up = "BEND_UP", down = "BEND_DOWN" }

    /// Writes the analytic boundary curves of a validated closed profile, including its openings.
    public static func encode(_ curves: [Curve], unit: Unit, layers: [Layer]? = nil) throws -> Data {
        try encode(curves, unit: unit, layers: layers, limit: maximumCurveCount)
    }

    /// A developed blank needs four edges, up to eight curves per punch, and one line per bend.
    public static func encodeFlatBlank(_ curves: [Curve], layers: [Layer]) throws -> Data {
        try encode(curves, unit: .mm, layers: layers, limit: blankCurveLimit)
    }

    /// Repeat one analytic blank at translated origins, optionally rotating counterclockwise.
    public static func encodeSheetNest(_ curves: [Curve], layers: [Layer],
                                       copies: [(offset: Point2, quarterTurn: Bool)]) throws -> Data {
        guard (1...maximumNestedBlanks).contains(copies.count), layers.count == curves.count, curves.count <= blankCurveLimit else {
            throw SketchError.invalid("Choose 1–64 copies of a valid sheet blank.")
        }
        var entities = [Curve](), repeatedLayers = [Layer]()
        for copy in copies {
            try Task.checkCancellation()
            for curve in curves {
                entities.append(copy.quarterTurn
                    ? curve.transformed(point: { SketchGeometry2D.perp($0) + copy.offset }, arcAngle: { $0 + .pi / 2 })
                    : curve.translated(by: copy.offset))
            }
            repeatedLayers += layers
        }
        return try encode(entities, unit: .mm, layers: repeatedLayers, limit: maximumNestedBlanks * blankCurveLimit)
    }

    private static func encode(_ curves: [Curve], unit: Unit, layers: [Layer]?, limit: Int) throws -> Data {
        guard layers == nil || layers?.count == curves.count else { throw SketchError.invalid("Each exported curve needs one layer.") }
        let profile = curves.enumerated().filter { $0.element.isProfileEdge }
        guard !profile.isEmpty else { throw SketchError.invalid("Choose a closed profile to export.") }
        guard profile.count <= limit else {
            if limit == maximumCurveCount { throw curveLimit }
            throw SketchError.invalid("This flat blank exceeds the DXF limit of \(limit) curves.")
        }
        var output = [
            "0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1015",
            "9", "$INSUNITS", "70", String(unit.code), "0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"
        ]
        func coordinate(_ value: Double) -> String { String(value / unit.millimeters) }
        func position(_ point: Point2, fromCode: Int = 10) -> [String] {
            [String(fromCode), coordinate(point.x), String(fromCode + 10), coordinate(point.y), String(fromCode + 20), "0"]
        }
        func entity(_ kind: EntityKind, subclass: String, at point: Point2, layer: Layer) -> [String] {
            ["0", kind.rawValue, "100", "AcDbEntity", "8", layer.rawValue, "100", subclass] + position(point)
        }
        func degrees(_ radians: Double) -> String { String(Curve.positiveAngle(radians) * (180 / .pi)) }
        for (index, curve) in profile {
            let layer = layers?[index] ?? .outline
            try Task.checkCancellation(); try validate(curve)
            switch curve {
            case .point: continue
            case .line(let start, let end):
                output += entity(.line, subclass: "AcDbLine", at: start, layer: layer) + position(end, fromCode: 11)
            case .circle(let center, let radius):
                output += entity(.circle, subclass: "AcDbCircle", at: center, layer: layer) + ["40", coordinate(radius)]
            case .arc(let center, let radius, let start, let sweep):
                let end = start + sweep, angles = sweep > 0 ? (start, end) : (end, start)
                output += entity(.arc, subclass: "AcDbCircle", at: center, layer: layer)
                    + ["40", coordinate(radius), "100", "AcDbArc", "50", degrees(angles.0), "51", degrees(angles.1)]
            case .spline:
                throw SketchError.invalid("Sketch DXF supports only lines, arcs, and circles. The profile contains a spline.")
            }
        }
        output += ["0", "ENDSEC", "0", "EOF", ""]
        return Data(output.joined(separator: "\n").utf8)
    }

    private static var curveLimit: SketchError {
        .invalid("Sketch DXF supports at most \(maximumCurveCount) curves, including polyline segments.")
    }

    private static func validate(_ curve: Curve) throws {
        guard curve.isValid, curve.offsetFits(in: .datum) else {
            throw SketchError.invalid("A sketch DXF curve is degenerate or exceeds the 100,000 mm sketch bounds.")
        }
        if case .arc(_, let radius, _, let sweep) = curve,
           min(abs(sweep), 2 * .pi - abs(sweep)) * radius < SketchConstraint.linearDimensionRange.lowerBound {
            throw SketchError.invalid("A sketch DXF arc is too short or too close to a full turn. Use CIRCLE for a full turn.")
        }
    }

    private static func joinedEndpoints(in entities: [SketchEntity]) -> [SketchConstraint] {
        var junctions: [[(point: Point2, ref: SketchRef)]] = [], constraints: [SketchConstraint] = []
        for entity in entities {
            for role in [SketchRef.Role.start, .end] {
                guard let point = entity.curve.point(role) else { continue }
                let endpoint = (point, entity.ref(role))
                if let index = junctions.firstIndex(where: { $0.allSatisfy { SketchGeometry2D.near($0.point, point) } }) {
                    constraints.append(SketchConstraint(.coincident, [junctions[index][0].ref, endpoint.1]))
                    junctions[index].append(endpoint)
                } else {
                    junctions.append([endpoint])
                }
            }
        }
        return constraints
    }

    private struct Group { let code: Int; let value: String }

    private struct Document {
        let entities: ArraySlice<Group>, unit: Unit?

        init(_ data: Data) throws {
            guard data.count <= maximumFileSize else { throw SketchError.invalid("Sketch DXF exceeds 512 KiB.") }
            guard !data.contains(0), var text = String(data: data, encoding: .utf8) else {
                throw SketchError.invalid("Choose an ASCII DXF file. Binary DXF is unsupported.")
            }
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)[...]
            while lines.last?.isEmpty == true { lines.removeLast() }
            guard !lines.isEmpty, lines.count % 2 == 0 else {
                throw SketchError.invalid("The DXF must contain complete group-code and value pairs.")
            }
            var groups: [Group] = []
            for index in stride(from: lines.startIndex, to: lines.endIndex, by: 2) {
                let literal = lines[index].trimmingCharacters(in: .whitespaces)
                guard literal.utf8.allSatisfy({ (48...57).contains($0) }), let code = Int(literal), (0...1071).contains(code) else {
                    throw SketchError.invalid("Invalid DXF group code on line \(index + 1).")
                }
                if code != 999 { groups.append(Group(code: code, value: lines[index + 1].trimmingCharacters(in: .whitespaces))) }
            }
            var remaining = groups[...], sections: [String: ArraySlice<Group>] = [:]
            let invalid = SketchError.invalid("Sketch DXF requires valid sections, ENTITIES, and a final EOF marker.")
            while let marker = remaining.popFirst(), !(marker.code == 0 && marker.value == "EOF" && remaining.isEmpty) {
                guard marker.code == 0, marker.value == "SECTION", let name = remaining.popFirst(),
                      name.code == 2, !name.value.isEmpty, sections[name.value] == nil,
                      let end = remaining.firstIndex(where: { $0.code == 0 && ["ENDSEC", "SECTION", "EOF"].contains($0.value) }),
                      remaining[end].value == "ENDSEC" else { throw invalid }
                sections[name.value] = remaining[..<end]
                remaining = remaining.dropFirst(end - remaining.startIndex + 1)
            }
            guard groups.last?.code == 0, groups.last?.value == "EOF", let entities = sections["ENTITIES"] else { throw invalid }
            self.entities = entities
            let header = sections["HEADER"] ?? []
            let unitKeys = header.indices.filter { header[$0].code == 9 && header[$0].value == "$INSUNITS" }
            if unitKeys.count == 1, let key = unitKeys.first, key + 1 < header.endIndex, header[key + 1].code == 70 {
                unit = Unit.allCases.first { $0.code == Int(header[key + 1].value) }
            } else { unit = nil }
        }
    }

    private struct Fields {
        let entity: String
        private var groups: [Int: String] = [:]

        init(_ entity: String, groups: ArraySlice<Group> = []) throws {
            self.entity = entity
            for group in groups { try insert(group) }
        }

        mutating func insert(_ group: Group) throws {
            guard groups.updateValue(group.value, forKey: group.code) == nil else {
                throw SketchError.invalid("\(entity) repeats DXF geometry group \(group.code).")
            }
        }

        func number(_ code: Int, default fallback: Double? = nil) throws -> Double {
            if let raw = groups[code], raw.utf8.allSatisfy("0123456789+-.eE".utf8.contains), let value = Double(raw), value.isFinite {
                return value
            }
            if groups[code] == nil, let fallback { return fallback }
            throw SketchError.invalid("\(entity) has a missing or invalid DXF numeric group \(code).")
        }

        func integer(_ code: Int, default fallback: Int? = nil) throws -> Int {
            if let raw = groups[code], let value = Int(raw) { return value }
            if groups[code] == nil, let fallback { return fallback }
            throw SketchError.invalid("\(entity) has a missing or invalid DXF integer group \(code).")
        }

        func modelPlane() throws {
            let inModelLayout = groups[410].map { $0.caseInsensitiveCompare("Model") == .orderedSame } ?? true
            guard try [30, 31, 38, 39, 67, 210, 220].allSatisfy({ try number($0, default: 0) == 0 }),
                  try number(230, default: 1) == 1, inModelLayout else {
                throw SketchError.invalid("Sketch DXF requires XY model-space geometry with zero elevation and +Z orientation.")
            }
        }

        func point(fromCode code: Int = 10, scale: Double) throws -> Point2 {
            try Point2(number(code) * scale, number(code + 10) * scale)
        }
    }

    private enum EntityKind: String {
        case line = "LINE", circle = "CIRCLE", arc = "ARC", polyline = "LWPOLYLINE", legacy = "POLYLINE"
        private static let planarCodes: Set<Int> = [30, 31, 38, 39, 67, 210, 220, 230, 410]
        private static let vertexCodes: Set<Int> = [10, 20, 40, 41, 42]

        func curves(from groups: ArraySlice<Group>, scale: Double, remaining: Int) throws -> [Curve] {
            if self == .polyline { return try polyline(from: groups, scale: scale, remaining: remaining) }
            let keys = Self.planarCodes.union([10, 11, 20, 21, 40, 50, 51])
            let fields = try Fields(rawValue, groups: groups.filter { keys.contains($0.code) }[...])
            try fields.modelPlane()
            let origin = try fields.point(scale: scale)
            if self == .line { return [.line(origin, try fields.point(fromCode: 11, scale: scale))] }
            let radius = try fields.number(40) * scale
            if self == .circle { return [.circle(center: origin, radius: radius)] }
            let start = try fields.number(50).truncatingRemainder(dividingBy: 360)
            let end = try fields.number(51).truncatingRemainder(dividingBy: 360)
            let sweep = Curve.positiveAngle((end - start).truncatingRemainder(dividingBy: 360) * (.pi / 180))
            return [.arc(center: origin, radius: radius, startAngle: Curve.positiveAngle(start * (.pi / 180)), sweep: sweep)]
        }

        // R12 stores each point as a VERTEX record, terminated by SEQEND.
        // Reuse the lightweight path's analytic arc and closure rules.
        static func legacyPolyline(_ groups: ArraySlice<Group>, records: inout ArraySlice<Group>,
                                   scale: Double, remaining: Int) throws -> [Curve] {
            let keys = planarCodes.union([40, 41, 66, 70])
            var header = try Fields("POLYLINE", groups: groups.filter { keys.contains($0.code) }[...])
            guard try header.integer(66, default: 1) == 1, try header.number(40, default: 0) == 0,
                  try header.number(41, default: 0) == 0 else {
                throw SketchError.invalid("Choose a zero-width 2D POLYLINE with vertices.")
            }
            var vertices = [Fields]()
            let vertexKeys = planarCodes.union(vertexCodes).union([70])
            while let marker = records.popFirst() {
                let values = records.prefix { $0.code != 0 }
                records = records.dropFirst(values.count)
                if marker.code == 0, marker.value == "SEQEND" {
                    try header.insert(Group(code: 90, value: String(vertices.count)))
                    return try Self.segments(header, vertices, scale: scale, remaining: remaining)
                }
                guard marker.code == 0, marker.value == "VERTEX" else { break }
                guard vertices.count <= remaining else { throw curveLimit }
                let point = try Fields("VERTEX", groups: values.filter { vertexKeys.contains($0.code) }[...])
                try point.modelPlane()
                guard try point.integer(70, default: 0) == 0 else {
                    throw SketchError.invalid("Choose a simple 2D POLYLINE without mesh, fit or spline vertices.")
                }
                vertices.append(point)
            }
            throw SketchError.invalid("The POLYLINE must end with SEQEND.")
        }

        private func polyline(from groups: ArraySlice<Group>, scale: Double, remaining: Int) throws -> [Curve] {
            let keys = Self.planarCodes.union([43, 70, 90])
            var header = try Fields(rawValue), vertices: [Fields] = []
            for group in groups {
                if group.code == 10 {
                    guard vertices.count <= remaining else { throw curveLimit }
                    vertices.append(try Fields(rawValue))
                }
                if Self.vertexCodes.contains(group.code) {
                    guard let index = vertices.indices.last else {
                        throw SketchError.invalid("An LWPOLYLINE vertex must start with an X coordinate.")
                    }
                    try vertices[index].insert(group)
                } else if keys.contains(group.code) { try header.insert(group) }
            }
            return try Self.segments(header, vertices, scale: scale, remaining: remaining)
        }

        private static func segments(_ header: Fields, _ vertices: [Fields], scale: Double, remaining: Int) throws -> [Curve] {
            try header.modelPlane()
            let flags = try header.integer(70, default: 0), count = try header.integer(90)
            guard count >= 2, count == vertices.count, flags >= 0, flags & ~129 == 0 else {
                throw SketchError.invalid("The LWPOLYLINE has an invalid vertex count or flags.")
            }
            let closed = flags & 1 == 1, segmentCount = closed ? count : count - 1
            guard segmentCount <= remaining else { throw curveLimit }
            guard try header.number(43, default: 0) == 0,
                  try vertices.allSatisfy({ try $0.number(40, default: 0) == 0 && $0.number(41, default: 0) == 0 }) else {
                throw SketchError.invalid("Sketch DXF supports only zero-width LWPOLYLINE paths.")
            }
            let points = try vertices.map { try $0.point(scale: scale) }
            let bulges = try vertices.map { try $0.number(42, default: 0) }
            return (0..<segmentCount).map { index in
                let start = points[index], end = points[(index + 1) % count], bulge = bulges[index]
                guard bulge != 0 else { return .line(start, end) }
                let center = (start + end) / 2 + SketchGeometry2D.perp(end - start) * ((1 / bulge - bulge) / 4)
                return .arc(center: center, radius: simd_distance(start, center),
                            startAngle: atan2(start.y - center.y, start.x - center.x), sweep: 4 * atan(bulge))
            }
        }
    }
}
