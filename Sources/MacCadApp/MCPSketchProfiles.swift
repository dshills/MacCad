import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var precisionProfileDefinition: Object {
        let side = choice(SketchDraft.ShaftFlat.self)
        return modelingObject([
            "id": string, "shape": choice(["rectangle", "circle", "arc", "slot", "belt", "keyhole", "arcSlot", "shaft", "keyway",
                                            "splinedShaft", "roundedRectangle", "dogboneRectangle", "tBoneRectangle", "regularPolygon"]),
            "x": modelDimension, "y": modelDimension, "width": modelDimension, "height": modelDimension, "radius": modelDimension,
            "anchor": choice(["lowerLeft", "center"]), "centerDistance": modelDimension, "cutterDiameter": modelDimension,
            "firstRadius": modelDimension, "secondRadius": modelDimension, "axis": choice(["horizontal", "vertical"]),
            "angleDegrees": modelDimension, "pathRadius": modelDimension, "startAngleDegrees": modelDimension,
            "sweepDegrees": modelDimension, "flat": side, "flatOffset": modelDimension, "doubleFlat": boolean,
            "side": side, "offset": modelDimension, "rootRadius": modelDimension, "tipRadius": modelDimension,
            "teeth": intRange(SketchDraft.splinedShaftTeethRange), "sides": integer,
            "orientation": choice(["flatBottom", "vertexRight"]), "inscribedDiameter": modelDimension, "diameter": modelDimension
        ], requiring: ["id", "shape", "x", "y"])
    }

    /// Use the desktop precision tools' native constraints and parameter bindings.
    func addPrecisionProfile(_ args: Arguments, in manifest: PartManifest, to draft: inout SketchDraft,
                             profiles: inout [String: Object]) throws -> [FeatureExpression] {
        let alias = try sketchAlias(args, availableIn: profiles, subject: "profile"), shape: String = try args.required("shape")
        let parameters = try manifest.parameterResolution().values
        func checkFields(_ keys: Set<String>) throws { try args.requireKeys(keys.union(["id", "shape", "x", "y"]), "Unexpected fields for \(shape).") }
        func dimension(_ key: String, _ kind: ParameterKind = .length) throws -> SketchDimensionInput {
            try sketchDimensionInput(args, key, kind, in: manifest, parameters: parameters)
        }
        func circularRadius() throws -> SketchDimensionInput {
            let diameter = args.has("diameter")
            guard diameter != args.has("radius") else { throw MCPFailure("Supply exactly one \(shape) radius or diameter.") }
            return try diameter ? dimension("diameter").asRadius() : dimension("radius")
        }
        func rectanglePlacement() throws -> SketchDraft.RectanglePlacement {
            switch try args.optional("anchor") ?? "lowerLeft" {
            case "center": return .center
            case "lowerLeft": return .lowerLeft
            default: throw MCPFailure("Choose the center or lowerLeft anchor.")
            }
        }
        func profileAxis() throws -> SketchDraft.SlotAxis {
            switch try args.optional("axis") ?? "horizontal" {
            case "horizontal": return .horizontal
            case "vertical": return .vertical
            default: throw MCPFailure("Choose a horizontal or vertical axis.")
            }
        }
        let x = try dimension("x"), y = try dimension("y"), origin = Point2(x.value, y.value), count = draft.entities.count
        var drivers: [String: CADID] = [:], expressions: [FeatureExpression] = []
        func bind(_ pairs: (String, CADID, SketchDimensionInput)...) {
            for (name, id, input) in pairs {
                drivers[name] = id
                if let formula = input.formula { expressions.append(.init(field: .sketchDimension(.scalar(id)), formula: formula)) }
            }
        }
        let anchor: CADID
        var arcID: CADID?, toothCount: Int?, pathLength: Double?, reliefAxis: SketchDraft.SlotAxis?
        switch shape {
        case "slot":
            try checkFields(["width", "centerDistance", "axis", "angleDegrees"])
            let span = try dimension("centerDistance"), radius = try dimension("width").asRadius(), d: SketchDraft.SlotDimensions
            if args.has("angleDegrees") {
                guard !args.has("axis") else { throw MCPFailure("Choose an axis or an angle for the slot.") }
                let angle = try dimension("angleDegrees", .angle)
                d = try draft.positionedSlot(firstCenter: origin, centerDistance: span.value, radius: radius.value, angle: angle.value)
                if let id = d.angle { bind(("angle", id, angle)) }
            } else { d = try draft.positionedSlot(firstCenter: origin, centerDistance: span.value, radius: radius.value, axis: profileAxis()) }
            anchor = d.anchor; bind(("centerDistance", d.centerDistance, span), ("radius", d.radius, radius))
        case "belt":
            try checkFields(["firstRadius", "secondRadius", "centerDistance", "side"])
            let first = try dimension("firstRadius"), second = try dimension("secondRadius"), span = try dimension("centerDistance")
            let d = try draft.positionedBelt(center: origin, firstRadius: first.value, secondRadius: second.value,
                                             centerDistance: span.value, side: args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .right)
            pathLength = try SketchDraft.beltPathLength(firstRadius: first.value, secondRadius: second.value, centerDistance: span.value)
            anchor = d.anchor; bind(("firstRadius", d.firstRadius, first), ("secondRadius", d.secondRadius, second), ("centerDistance", d.centerDistance, span))
        case "keyhole":
            try checkFields(["radius", "diameter", "width", "centerDistance", "side"])
            let radius = try circularRadius(), width = try dimension("width"), span = try dimension("centerDistance")
            let d = try draft.positionedKeyhole(center: origin, radius: radius.value, width: width.value, centerDistance: span.value,
                                                side: args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .top)
            anchor = d.anchor; bind(("radius", d.radius, radius), ("width", d.width, width), ("centerDistance", d.centerDistance, span))
        case "arc":
            try checkFields(["radius", "diameter", "startAngleDegrees", "sweepDegrees"])
            let radius = try circularRadius(), start = try dimension("startAngleDegrees", .angle), sweep = try dimension("sweepDegrees", .angle)
            let d = try draft.positionedArc(center: origin, radius: radius.value, startAngle: start.value, sweep: sweep.value)
            arcID = d.arc; anchor = d.anchor; bind(("radius", d.radius, radius), ("startAngle", d.startAngle, start), ("sweep", d.sweep, sweep))
        case "arcSlot":
            try checkFields(["pathRadius", "radius", "width", "startAngleDegrees", "sweepDegrees"])
            let width = args.has("width")
            guard width != args.has("radius") else { throw MCPFailure("Supply exactly one arc slot width or cap radius.") }
            let radius = try width ? dimension("width").asRadius() : dimension("radius"), pathRadius = try dimension("pathRadius")
            let start = try dimension("startAngleDegrees", .angle), sweep = try dimension("sweepDegrees", .angle)
            let d = try draft.positionedArcSlot(center: origin, pathRadius: pathRadius.value, radius: radius.value, startAngle: start.value, sweep: sweep.value)
            anchor = d.anchor; bind(("pathRadius", d.pathRadius, pathRadius), ("radius", d.radius, radius), ("startAngle", d.startAngle, start), ("sweep", d.sweep, sweep))
        case "shaft":
            try checkFields(["radius", "diameter", "flatOffset", "flat", "doubleFlat"])
            let radius = try circularRadius(), offset = try dimension("flatOffset")
            let d = try draft.positionedShaft(center: origin, radius: radius.value, flatOffset: offset.value,
                                              flat: args.choice("flat", as: SketchDraft.ShaftFlat.self) ?? .top, doubleFlat: args.optional("doubleFlat") ?? false)
            anchor = d.anchor; bind(("radius", d.radius, radius), ("flatOffset", d.flatOffset, offset))
        case "keyway":
            try checkFields(["radius", "diameter", "width", "offset", "side", "angleDegrees"])
            let radius = try circularRadius(), width = try dimension("width"), offset = try dimension("offset"), d: SketchDraft.KeywayDimensions
            if args.has("angleDegrees") {
                guard !args.has("side") else { throw MCPFailure("Choose either side or angleDegrees for the keyway.") }
                let angle = try dimension("angleDegrees", .angle)
                d = try draft.positionedKeyway(center: origin, radius: radius.value, width: width.value, offset: offset.value, angle: angle.value)
                if let id = d.angle { bind(("angle", id, angle)) }
            } else {
                d = try draft.positionedKeyway(center: origin, radius: radius.value, width: width.value, offset: offset.value,
                                               side: args.choice("side", as: SketchDraft.ShaftFlat.self) ?? .top)
            }
            anchor = d.anchor; bind(("radius", d.radius, radius), ("width", d.width, width), ("offset", d.offset, offset))
        case "splinedShaft":
            try checkFields(["rootRadius", "tipRadius", "width", "teeth", "angleDegrees"])
            let root = try dimension("rootRadius"), tip = try dimension("tipRadius"), width = try dimension("width")
            let angle = args.has("angleDegrees") ? try dimension("angleDegrees", .angle) : nil
            let d = try draft.positionedSplinedShaft(center: origin, rootRadius: root.value, tipRadius: tip.value,
                                                     width: width.value, teeth: args.required("teeth"), angle: angle?.value)
            anchor = d.anchor; toothCount = d.teeth; bind(("rootRadius", d.rootRadius, root), ("tipRadius", d.tipRadius, tip), ("width", d.width, width))
            if let angle, let id = d.angle { bind(("angle", id, angle)) }
        case "circle":
            try checkFields(["radius", "diameter"])
            let radius = try circularRadius(), start = draft.constraints.count
            try draft.positionedCircle(center: origin, radius: radius.value)
            let added = draft.constraints.dropFirst(start)
            guard let position = added.first(where: { $0.kind == .fixPoint }), let size = added.first(where: { $0.kind == .radius }) else {
                throw MCPFailure("The circle is missing its position or radius constraint.")
            }
            anchor = position.id; bind(("radius", size.id, radius))
        case "dogboneRectangle", "tBoneRectangle":
            let tBone = shape == "tBoneRectangle"
            try checkFields(tBone ? ["anchor", "width", "height", "cutterDiameter", "axis"] : ["anchor", "width", "height", "cutterDiameter"])
            let width = try dimension("width"), height = try dimension("height"), radius = try dimension("cutterDiameter").asRadius()
            let d: SketchDraft.RoundedRectangleDimensions
            if tBone {
                let axis = try profileAxis(); reliefAxis = axis
                d = try draft.positionedTBoneRectangle(anchor: origin, placement: rectanglePlacement(), width: width.value, height: height.value, radius: radius.value, axis: axis)
            } else {
                d = try draft.positionedDogboneRectangle(anchor: origin, placement: rectanglePlacement(), width: width.value, height: height.value, radius: radius.value)
            }
            anchor = d.anchor; bind(("width", d.width, width), ("height", d.height, height), ("radius", d.radius, radius))
        case "rectangle", "roundedRectangle":
            let rounded = shape == "roundedRectangle"
            try checkFields(rounded ? ["anchor", "width", "height", "angleDegrees", "radius"] : ["anchor", "width", "height", "angleDegrees"])
            let width = try dimension("width"), height = try dimension("height"), location = try rectanglePlacement()
            let bearing = args.has("angleDegrees") ? try dimension("angleDegrees", .angle) : nil, angleID: CADID?
            if rounded {
                let radius = try dimension("radius")
                let d = try draft.positionedRoundedRectangle(anchor: origin, placement: location, width: width.value, height: height.value, radius: radius.value, angle: bearing?.value)
                anchor = d.anchor; angleID = d.angle; bind(("width", d.width, width), ("height", d.height, height), ("radius", d.radius, radius))
            } else {
                let d = try draft.positionedRectangle(anchor: origin, placement: location, width: width.value, height: height.value, angle: bearing?.value)
                anchor = d.anchor; angleID = d.angle; bind(("width", d.width, width), ("height", d.height, height))
            }
            if let bearing, let angleID { bind(("angle", angleID, bearing)) }
        case "regularPolygon":
            try checkFields(["sides", "orientation", "angleDegrees", "diameter", "inscribedDiameter"])
            let sides: Int = try args.required("sides")
            guard SketchDraft.polygonSideRange.contains(sides) else { throw MCPFailure("Choose 3 to 16 polygon sides.") }
            let flats = args.has("inscribedDiameter")
            guard flats != args.has("diameter") else { throw MCPFailure("Supply only one polygon size, diameter or inscribedDiameter.") }
            let radius = try dimension(flats ? "inscribedDiameter" : "diameter").divided(by: flats ? 2 * cos(.pi / Double(sides)) : 2)
            let d: SketchDraft.PolygonDimensions
            if args.has("angleDegrees") {
                guard !args.has("orientation") else { throw MCPFailure("Choose either orientation or angleDegrees for the polygon.") }
                let angle = try dimension("angleDegrees", .angle)
                d = try draft.positionedRegularPolygon(center: origin, radius: radius.value, sides: sides, angle: angle.value)
                if let id = d.angle { bind(("angle", id, angle)) }
            } else {
                let orientation: String = try args.optional("orientation") ?? "flatBottom"
                guard ["vertexRight", "flatBottom"].contains(orientation) else { throw MCPFailure("Choose flatBottom or vertexRight.") }
                d = try draft.positionedRegularPolygon(center: origin, radius: radius.value, sides: sides,
                                                       orientation: orientation == "vertexRight" ? .vertexRight : .flatBottom)
            }
            anchor = d.anchor; bind(("radius", d.radius, radius))
        default: throw MCPFailure("Choose rectangle, circle, arc, slot, belt, keyhole, arcSlot, shaft, keyway, splinedShaft, roundedRectangle, dogboneRectangle, tBoneRectangle or regularPolygon.")
        }
        drivers["anchor"] = anchor
        for (i, input) in [x, y].enumerated() where input.formula != nil {
            expressions.append(.init(field: .sketchDimension(.coordinate(anchor, i)), formula: input.formula!))
        }
        let added = draft.entities.dropFirst(count)
        var receipt: Object = ["shape": shape, "constraintIDs": drivers.mapValues(\.description),
                               "edgeIDs": added.filter(\.contributesToProfile).map(\.id.description),
                               "constructionIDs": added.filter(\.construction).map(\.id.description)]
        receipt["arc"] = arcID?.description; receipt["teeth"] = toothCount
        receipt["pathLengthMM"] = pathLength; receipt["axis"] = reliefAxis?.rawValue.lowercased()
        profiles[alias] = receipt
        return expressions
    }
}
