import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var precisionProfileDefinition: Object {
        let dimension: Object = ["type": ["number", "string"]]
        return modelingObject([
            "id": string, "shape": choice(["rectangle", "circle", "slot", "arcSlot", "roundedRectangle", "regularPolygon"]),
            "x": dimension, "y": dimension, "width": dimension, "height": dimension, "radius": dimension,
            "anchor": choice(["lowerLeft", "center"]), "centerDistance": dimension,
            "axis": choice(["horizontal", "vertical"]), "angleDegrees": dimension,
            "pathRadius": dimension, "startAngleDegrees": dimension, "sweepDegrees": dimension,
            "sides": integer, "orientation": choice(["flatBottom", "vertexRight"]),
            "inscribedDiameter": dimension, "diameter": dimension
        ], requiring: ["id", "shape", "x", "y"])
    }

    /// Use the desktop precision tools' native constraints and parameter bindings.
    func addPrecisionProfile(_ args: Arguments, in manifest: PartManifest, to draft: inout SketchDraft,
                             profiles: inout [String: Object]) throws -> [FeatureExpression] {
        let alias = try sketchAlias(args, availableIn: profiles, subject: "profile")
        let shape: String = try args.required("shape")
        let parameters = try manifest.parameterResolution().values
        func checkFields(_ keys: Set<String>) throws {
            guard Set(args.values.keys).isSubset(of: keys.union(["id", "shape", "x", "y"])) else {
                throw MCPFailure("Unexpected fields for \(shape).")
            }
        }
        func dimension(_ key: String, _ kind: ParameterKind = .length) throws -> SketchDimensionInput {
            if let text = args.values[key] as? String {
                let formula = try sketchFormula(text)
                let value = try formula.evaluate(as: kind, parameters: parameters, namesByID: manifest.parameterNamesByID)
                return .init(value: value, formula: formula)
            }
            let value: Double = try args.required(key)
            return .init(value: kind == .angle ? value * (.pi / 180) : value)
        }
        let x = try dimension("x"), y = try dimension("y"), origin = Point2(x.value, y.value)
        let count = draft.entities.count
        var drivers: [String: CADID] = [:], expressions: [FeatureExpression] = []
        func bind(_ name: String, _ id: CADID, _ input: SketchDimensionInput) {
            drivers[name] = id
            if let formula = input.formula {
                expressions.append(.init(field: .sketchDimension(.scalar(id)), formula: formula))
            }
        }
        let anchor: CADID
        switch shape {
        case "slot":
            try checkFields(["width", "centerDistance", "axis", "angleDegrees"])
            let span = try dimension("centerDistance"), radius = try dimension("width").asRadius()
            let dimensions: SketchDraft.SlotDimensions
            if args.values["angleDegrees"] != nil {
                guard args.values["axis"] == nil else { throw MCPFailure("Choose an axis or an angle for the slot.") }
                let angle = try dimension("angleDegrees", .angle)
                dimensions = try draft.positionedSlot(firstCenter: origin, centerDistance: span.value, radius: radius.value,
                                                       angle: angle.value)
                if let id = dimensions.angle { bind("angle", id, angle) }
            } else {
                let axis: String = try args.optional("axis") ?? "horizontal"
                guard ["horizontal", "vertical"].contains(axis) else { throw MCPFailure("Choose a horizontal or vertical slot axis.") }
                dimensions = try draft.positionedSlot(firstCenter: origin, centerDistance: span.value, radius: radius.value,
                                                       axis: axis == "vertical" ? .vertical : .horizontal)
            }
            anchor = dimensions.anchor
            bind("centerDistance", dimensions.centerDistance, span)
            bind("radius", dimensions.radius, radius)
        case "arcSlot":
            try checkFields(["pathRadius", "radius", "width", "startAngleDegrees", "sweepDegrees"])
            let width = args.values["width"] != nil
            guard width != (args.values["radius"] != nil) else {
                throw MCPFailure("Supply exactly one arc slot width or cap radius.")
            }
            let radius = try width ? dimension("width").asRadius() : dimension("radius")
            let pathRadius = try dimension("pathRadius")
            let start = try dimension("startAngleDegrees", .angle), sweep = try dimension("sweepDegrees", .angle)
            let dimensions = try draft.positionedArcSlot(center: origin, pathRadius: pathRadius.value, radius: radius.value,
                                                          startAngle: start.value, sweep: sweep.value)
            anchor = dimensions.anchor
            bind("pathRadius", dimensions.pathRadius, pathRadius)
            bind("radius", dimensions.radius, radius)
            bind("startAngle", dimensions.startAngle, start)
            bind("sweep", dimensions.sweep, sweep)
        case "circle":
            try checkFields(["radius", "diameter"])
            let diameter = args.values["diameter"] != nil
            guard diameter != (args.values["radius"] != nil) else { throw MCPFailure("Supply exactly one circle radius or diameter.") }
            let radius = try diameter ? dimension("diameter").asRadius() : dimension("radius")
            let start = draft.constraints.count
            try draft.positionedCircle(center: origin, radius: radius.value)
            let circleConstraints = draft.constraints.dropFirst(start)
            guard let position = circleConstraints.first(where: { $0.kind == .fixPoint }),
                  let size = circleConstraints.first(where: { $0.kind == .radius }) else {
                throw MCPFailure("The circle is missing its position or radius constraint.")
            }
            anchor = position.id
            bind("radius", size.id, radius)
        case "rectangle", "roundedRectangle":
            let rounded = shape == "roundedRectangle"
            try checkFields(rounded ? ["anchor", "width", "height", "radius"] : ["anchor", "width", "height"])
            let width = try dimension("width"), height = try dimension("height")
            let placement: String = try args.optional("anchor") ?? "lowerLeft"
            guard ["center", "lowerLeft"].contains(placement) else { throw MCPFailure("Choose the center or lowerLeft anchor.") }
            let location: SketchDraft.RectanglePlacement = placement == "center" ? .center : .lowerLeft
            if rounded {
                let radius = try dimension("radius")
                let dimensions = try draft.positionedRoundedRectangle(anchor: origin, placement: location,
                                                                       width: width.value, height: height.value, radius: radius.value)
                anchor = dimensions.anchor
                bind("width", dimensions.width, width)
                bind("height", dimensions.height, height)
                bind("radius", dimensions.radius, radius)
            } else {
                let dimensions = try draft.positionedRectangle(anchor: origin, placement: location,
                                                                width: width.value, height: height.value)
                anchor = dimensions.anchor
                bind("width", dimensions.width, width)
                bind("height", dimensions.height, height)
            }
        case "regularPolygon":
            try checkFields(["sides", "orientation", "diameter", "inscribedDiameter"])
            let sides: Int = try args.required("sides")
            guard SketchDraft.polygonSideRange.contains(sides) else { throw MCPFailure("Choose 3 to 16 polygon sides.") }
            let flats = args.values["inscribedDiameter"] != nil
            guard flats != (args.values["diameter"] != nil) else {
                throw MCPFailure("Supply only one polygon size, diameter or inscribedDiameter.")
            }
            let radius = try dimension(flats ? "inscribedDiameter" : "diameter").divided(by: flats ? 2 * cos(.pi / Double(sides)) : 2)
            let orientation: String = try args.optional("orientation") ?? "flatBottom"
            guard ["vertexRight", "flatBottom"].contains(orientation) else { throw MCPFailure("Choose flatBottom or vertexRight.") }
            let dimensions = try draft.positionedRegularPolygon(center: origin, radius: radius.value, sides: sides,
                                                                orientation: orientation == "vertexRight" ? .vertexRight : .flatBottom)
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
        default: throw MCPFailure("Choose rectangle, circle, slot, arcSlot, roundedRectangle or regularPolygon.")
        }
        drivers["anchor"] = anchor
        for (index, input) in [x, y].enumerated() {
            if let formula = input.formula {
                expressions.append(.init(field: .sketchDimension(.coordinate(anchor, index)), formula: formula))
            }
        }
        let added = draft.entities.dropFirst(count)
        profiles[alias] = ["shape": shape, "constraintIDs": drivers.mapValues(\.description),
                           "edgeIDs": added.filter(\.contributesToProfile).map { $0.id.description },
                           "constructionIDs": added.filter(\.construction).map { $0.id.description }]
        return expressions
    }
}
