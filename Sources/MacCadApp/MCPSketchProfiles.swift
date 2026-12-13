import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var precisionProfileDefinition: Object {
        let dimension: Object = ["type": ["number", "string"]]
        let teeth = SketchDraft.splinedShaftTeethRange
        return modelingObject([
            "id": string, "shape": choice(["rectangle", "circle", "arc", "slot", "belt", "keyhole", "arcSlot", "shaft", "keyway",
                                            "splinedShaft", "roundedRectangle", "dogboneRectangle", "tBoneRectangle", "regularPolygon"]),
            "x": dimension, "y": dimension, "width": dimension, "height": dimension, "radius": dimension,
            "anchor": choice(["lowerLeft", "center"]), "centerDistance": dimension, "cutterDiameter": dimension,
            "firstRadius": dimension, "secondRadius": dimension,
            "axis": choice(["horizontal", "vertical"]), "angleDegrees": dimension,
            "pathRadius": dimension, "startAngleDegrees": dimension, "sweepDegrees": dimension,
            "flat": choice(SketchDraft.ShaftFlat.allCases.map(\.rawValue)), "flatOffset": dimension, "doubleFlat": boolean,
            "side": choice(SketchDraft.ShaftFlat.allCases.map(\.rawValue)), "offset": dimension,
            "rootRadius": dimension, "tipRadius": dimension,
            "teeth": ["type": "integer", "minimum": teeth.lowerBound, "maximum": teeth.upperBound] as Object,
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
        func circularRadius() throws -> SketchDimensionInput {
            let diameter = args.values["diameter"] != nil
            guard diameter != (args.values["radius"] != nil) else {
                throw MCPFailure("Supply exactly one \(shape) radius or diameter.")
            }
            return try diameter ? dimension("diameter").asRadius() : dimension("radius")
        }
        func rectanglePlacement() throws -> SketchDraft.RectanglePlacement {
            let placement: String = try args.optional("anchor") ?? "lowerLeft"
            guard ["center", "lowerLeft"].contains(placement) else { throw MCPFailure("Choose the center or lowerLeft anchor.") }
            return placement == "center" ? .center : .lowerLeft
        }
        func profileAxis() throws -> SketchDraft.SlotAxis {
            let axis: String = try args.optional("axis") ?? "horizontal"
            switch axis {
            case "horizontal": return .horizontal
            case "vertical": return .vertical
            default: throw MCPFailure("Choose a horizontal or vertical axis.")
            }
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
        var arcID: CADID?
        var toothCount: Int?
        var pathLength: Double?
        var reliefAxis: SketchDraft.SlotAxis?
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
                dimensions = try draft.positionedSlot(firstCenter: origin, centerDistance: span.value, radius: radius.value,
                                                       axis: profileAxis())
            }
            anchor = dimensions.anchor
            bind("centerDistance", dimensions.centerDistance, span)
            bind("radius", dimensions.radius, radius)
        case "belt":
            try checkFields(["firstRadius", "secondRadius", "centerDistance", "side"])
            let first = try dimension("firstRadius"), second = try dimension("secondRadius")
            let span = try dimension("centerDistance")
            let side = try args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .right
            let dimensions = try draft.positionedBelt(center: origin, firstRadius: first.value, secondRadius: second.value,
                                                       centerDistance: span.value, side: side)
            pathLength = try SketchDraft.beltPathLength(firstRadius: first.value, secondRadius: second.value,
                                                        centerDistance: span.value)
            anchor = dimensions.anchor
            bind("firstRadius", dimensions.firstRadius, first)
            bind("secondRadius", dimensions.secondRadius, second)
            bind("centerDistance", dimensions.centerDistance, span)
        case "keyhole":
            try checkFields(["radius", "diameter", "width", "centerDistance", "side"])
            let radius = try circularRadius(), width = try dimension("width"), span = try dimension("centerDistance")
            let side = try args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .top
            let dimensions = try draft.positionedKeyhole(center: origin, radius: radius.value, width: width.value,
                                                          centerDistance: span.value, side: side)
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
            bind("width", dimensions.width, width)
            bind("centerDistance", dimensions.centerDistance, span)
        case "arc":
            try checkFields(["radius", "diameter", "startAngleDegrees", "sweepDegrees"])
            let radius = try circularRadius()
            let start = try dimension("startAngleDegrees", .angle), sweep = try dimension("sweepDegrees", .angle)
            let dimensions = try draft.positionedArc(center: origin, radius: radius.value, startAngle: start.value, sweep: sweep.value)
            arcID = dimensions.arc
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
            bind("startAngle", dimensions.startAngle, start)
            bind("sweep", dimensions.sweep, sweep)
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
        case "shaft":
            try checkFields(["radius", "diameter", "flatOffset", "flat", "doubleFlat"])
            let radius = try circularRadius(), offset = try dimension("flatOffset")
            let flat = try args.choice("flat", as: SketchDraft.ShaftFlat.self) ?? .top
            let dimensions = try draft.positionedShaft(center: origin, radius: radius.value, flatOffset: offset.value,
                                                        flat: flat, doubleFlat: args.optional("doubleFlat") ?? false)
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
            bind("flatOffset", dimensions.flatOffset, offset)
        case "keyway":
            try checkFields(["radius", "diameter", "width", "offset", "side", "angleDegrees"])
            let radius = try circularRadius(), width = try dimension("width"), offset = try dimension("offset")
            let dimensions: SketchDraft.KeywayDimensions
            if args.values["angleDegrees"] != nil {
                guard args.values["side"] == nil else { throw MCPFailure("Choose either side or angleDegrees for the keyway.") }
                let angle = try dimension("angleDegrees", .angle)
                dimensions = try draft.positionedKeyway(center: origin, radius: radius.value, width: width.value,
                                                        offset: offset.value, angle: angle.value)
                if let id = dimensions.angle { bind("angle", id, angle) }
            } else {
                let side = try args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .top
                dimensions = try draft.positionedKeyway(center: origin, radius: radius.value, width: width.value,
                                                        offset: offset.value, side: side)
            }
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
            bind("width", dimensions.width, width)
            bind("offset", dimensions.offset, offset)
        case "splinedShaft":
            try checkFields(["rootRadius", "tipRadius", "width", "teeth", "angleDegrees"])
            let root = try dimension("rootRadius"), tip = try dimension("tipRadius"), width = try dimension("width")
            let angle = args.values["angleDegrees"] == nil ? nil : try dimension("angleDegrees", .angle)
            let dimensions = try draft.positionedSplinedShaft(center: origin, rootRadius: root.value, tipRadius: tip.value,
                                                              width: width.value, teeth: args.required("teeth"), angle: angle?.value)
            anchor = dimensions.anchor
            toothCount = dimensions.teeth
            bind("rootRadius", dimensions.rootRadius, root)
            bind("tipRadius", dimensions.tipRadius, tip)
            bind("width", dimensions.width, width)
            if let angle, let id = dimensions.angle { bind("angle", id, angle) }
        case "circle":
            try checkFields(["radius", "diameter"])
            let radius = try circularRadius()
            let start = draft.constraints.count
            try draft.positionedCircle(center: origin, radius: radius.value)
            let circleConstraints = draft.constraints.dropFirst(start)
            guard let position = circleConstraints.first(where: { $0.kind == .fixPoint }),
                  let size = circleConstraints.first(where: { $0.kind == .radius }) else {
                throw MCPFailure("The circle is missing its position or radius constraint.")
            }
            anchor = position.id
            bind("radius", size.id, radius)
        case "dogboneRectangle", "tBoneRectangle":
            let fields: Set<String> = ["anchor", "width", "height", "cutterDiameter"]
            try checkFields(shape == "tBoneRectangle" ? fields.union(["axis"]) : fields)
            let width = try dimension("width"), height = try dimension("height")
            let radius = try dimension("cutterDiameter").asRadius()
            let dimensions: SketchDraft.RoundedRectangleDimensions
            if shape == "tBoneRectangle" {
                let axis = try profileAxis()
                reliefAxis = axis
                dimensions = try draft.positionedTBoneRectangle(anchor: origin, placement: rectanglePlacement(),
                                                                 width: width.value, height: height.value, radius: radius.value, axis: axis)
            } else {
                dimensions = try draft.positionedDogboneRectangle(anchor: origin, placement: rectanglePlacement(),
                                                                   width: width.value, height: height.value, radius: radius.value)
            }
            anchor = dimensions.anchor
            bind("width", dimensions.width, width)
            bind("height", dimensions.height, height)
            bind("radius", dimensions.radius, radius)
        case "rectangle", "roundedRectangle":
            let rounded = shape == "roundedRectangle"
            let fields: Set<String> = ["anchor", "width", "height", "angleDegrees"]
            try checkFields(rounded ? fields.union(["radius"]) : fields)
            let width = try dimension("width"), height = try dimension("height")
            let bearing = args.values["angleDegrees"] == nil ? nil : try dimension("angleDegrees", .angle)
            let angleID: CADID?
            let location = try rectanglePlacement()
            if rounded {
                let radius = try dimension("radius")
                let dimensions = try draft.positionedRoundedRectangle(anchor: origin, placement: location,
                                                                       width: width.value, height: height.value,
                                                                       radius: radius.value, angle: bearing?.value)
                anchor = dimensions.anchor
                angleID = dimensions.angle
                bind("width", dimensions.width, width)
                bind("height", dimensions.height, height)
                bind("radius", dimensions.radius, radius)
            } else {
                let dimensions = try draft.positionedRectangle(anchor: origin, placement: location,
                                                                width: width.value, height: height.value, angle: bearing?.value)
                anchor = dimensions.anchor
                angleID = dimensions.angle
                bind("width", dimensions.width, width)
                bind("height", dimensions.height, height)
            }
            if let bearing, let angleID { bind("angle", angleID, bearing) }
        case "regularPolygon":
            try checkFields(["sides", "orientation", "angleDegrees", "diameter", "inscribedDiameter"])
            let sides: Int = try args.required("sides")
            guard SketchDraft.polygonSideRange.contains(sides) else { throw MCPFailure("Choose 3 to 16 polygon sides.") }
            let flats = args.values["inscribedDiameter"] != nil
            guard flats != (args.values["diameter"] != nil) else {
                throw MCPFailure("Supply only one polygon size, diameter or inscribedDiameter.")
            }
            let radius = try dimension(flats ? "inscribedDiameter" : "diameter").divided(by: flats ? 2 * cos(.pi / Double(sides)) : 2)
            let dimensions: SketchDraft.PolygonDimensions
            if args.values["angleDegrees"] != nil {
                guard args.values["orientation"] == nil else { throw MCPFailure("Choose either orientation or angleDegrees for the polygon.") }
                let angle = try dimension("angleDegrees", .angle)
                dimensions = try draft.positionedRegularPolygon(center: origin, radius: radius.value, sides: sides, angle: angle.value)
                if let id = dimensions.angle { bind("angle", id, angle) }
            } else {
                let orientation: String = try args.optional("orientation") ?? "flatBottom"
                guard ["vertexRight", "flatBottom"].contains(orientation) else { throw MCPFailure("Choose flatBottom or vertexRight.") }
                dimensions = try draft.positionedRegularPolygon(center: origin, radius: radius.value, sides: sides,
                                                                orientation: orientation == "vertexRight" ? .vertexRight : .flatBottom)
            }
            anchor = dimensions.anchor
            bind("radius", dimensions.radius, radius)
        default: throw MCPFailure("Choose rectangle, circle, arc, slot, belt, keyhole, arcSlot, shaft, keyway, splinedShaft, roundedRectangle, dogboneRectangle, tBoneRectangle or regularPolygon.")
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
        if let arcID { profiles[alias]?["arc"] = arcID.description }
        if let toothCount { profiles[alias]?["teeth"] = toothCount }
        if let pathLength { profiles[alias]?["pathLengthMM"] = pathLength }
        if let reliefAxis { profiles[alias]?["axis"] = reliefAxis.rawValue.lowercased() }
        return expressions
    }
}
