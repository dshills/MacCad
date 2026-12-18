import MacCadCore
import MacCadSketch
import SwiftUI

/// Keep formula bindings when reopening a sketch after a parameter rename.
struct SkeletonCoordinate: Codable {
    var station: Int
    var axis: SpatialSketch.Link.Axis
    var formula: String

    var field: ModelInputError.Field {
        .stationCoordinate(station, axis == .x ? 0 : axis == .y ? 1 : 2)
    }

    static func read(_ expressions: [FeatureExpression]) -> [Self] {
        expressions.compactMap { expression in
            guard case let .stationCoordinate(n,j) = expression.field,
                  SpatialSketch.Link.Axis.allCases.indices.contains(j) else { return nil }
            return Self(station:n, axis:SpatialSketch.Link.Axis.allCases[j], formula:expression.formula.text)
        }
    }

    static func resolve(_ coordinates: [Self], on path: inout SpatialSketch, existing: [FeatureExpression],
                        in manifest: PartManifest) throws -> [FeatureExpression] {
        var used = Set<ModelInputError.Field>()
        return try coordinates.map { c in
            guard c.station > 0, c.station <= path.stations.count, used.insert(c.field).inserted,
                  case let .stationCoordinate(_,j) = c.field else {
                throw SketchError.invalid("Give each existing station coordinate at most one expression.")
            }
            let previous = existing.first { $0.field == c.field && $0.formula.text == c.formula }?.formula
            let formula = try previous ?? ParameterFormula(c.formula, unit:.mm, locale:Locale(identifier:"en_US_POSIX"))
            path.stations[c.station-1].point[j] = try manifest.evaluateParameterFormula(formula, as:.length)
            return FeatureExpression(field:c.field, formula:formula)
        }
    }
}

struct SkeletonCoordinateFields: View {
    @Binding var coordinates: [SkeletonCoordinate]
    let number: Int
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Driving expressions", isExpanded:$expanded) {
            ForEach(SpatialSketch.Link.Axis.allCases, id:\.self) { axis in
                HStack {
                    Text(axis.rawValue.uppercased())
                    TextField("Length or parameter", text:Binding(get:{
                        coordinates.first { $0.station == number && $0.axis == axis }?.formula ?? ""
                    }, set:{ text in
                        coordinates.removeAll { $0.station == number && $0.axis == axis }
                        if !text.isEmpty { coordinates.append(.init(station:number, axis:axis, formula:text)) }
                    }))
                }
            }
            Text("Use a named length or formula such as span / 2. Leave blank to use the coordinate above.")
                .foregroundStyle(.secondary).font(.caption)
        }
        .onAppear { expanded = coordinates.contains { $0.station == number } }
    }
}
