import Foundation
import MacCadCore
import MacCadSketch

enum PartTemplate: String, CaseIterable, Decodable {
    case parametricBox = "Parametric Box"
    case mountingPlate = "Mounting Plate"
    case steppedShaft = "Stepped Shaft"
    case bearingCartridge = "Bearing Cartridge"
    case shaftHardware = "Shaft Hardware"
    case changeGearTrain = "Change Gear Train"

    case precisionShaft = "Precision Shaft"
    case straightKnurl = "Straight Knurl"
    case diamondKnurl = "Diamond Knurl"

    private static let formulaLocale = Locale(identifier: "en_US_POSIX")

    func makePackage(using geometry: GeometryService) async throws -> PartPackage {
        switch self {
        case .steppedShaft, .bearingCartridge, .shaftHardware: return try await shaftPackage(using: geometry)
        case .changeGearTrain: return try await changeGearPackage(using: geometry)
        case .precisionShaft: return try await precisionShaftPackage(using: geometry)
        case .straightKnurl, .diamondKnurl: return try await knurlPackage(using: geometry)
        case .parametricBox, .mountingPlate: break
        }
        let isPlate = self == .mountingPlate
        let width = isPlate ? "plate_width" : "width"
        let height = isPlate ? "plate_height" : "height"
        let depth = isPlate ? "plate_thickness" : "depth"
        let thickness: Double = isPlate ? 5 : 20
        let frame = SketchFrame(.xy)

        var draft = SketchDraft()
        let dimensions = try draft.positionedRectangle(anchor: .zero, placement: .center, width: 80, height: 50)
        let base = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)],
                           name: isPlate ? "Plate Outline" : "Box Base", expressions: [
            try Self.binding(.sketchDimension(.scalar(dimensions.width)), width),
            try Self.binding(.sketchDimension(.scalar(dimensions.height)), height)
        ])
        let extrusion = Feature(.extrude(.init(distance: thickness)), inputs: [.profile(base.id)],
                                name: isPlate ? "Plate Extrude" : "Box Extrude",
                                expressions: [try Self.binding(.amount, depth)])
        var parameterDefaults = [(width, "80 mm"), (height, "50 mm"), (depth, isPlate ? "5 mm" : "20 mm")]
        if isPlate {
            parameterDefaults += [("hole_diameter", "3.2 mm"), ("hole_offset_x", "10 mm"), ("hole_offset_y", "10 mm")]
        }
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [base, extrusion]
        manifest.setParameters(try parameterDefaults.map { name, source in
            DocumentParameter(name: name, kind: .length, formula: try Self.formula(source))
        })

        // Get the kernel's profile provenance and reserve its native body identity before referencing it from Hole.
        let stock = try await PartEvaluator(geometry: geometry).evaluate(PartPackage(manifest: manifest))
        guard stock.bodies.count == 1, let body = stock.bodies.first else {
            throw SketchError.invalid(stock.states[extrusion.id]?.message ?? "The template did not produce one solid.")
        }
        manifest = stock.package.manifest
        manifest.bodies = [BodyRecord(id: body.id, name: rawValue)]
        if isPlate {
            manifest.features += try Self.mountingHoles(on: body.version, frame: frame, thickness: thickness)
        }
        return PartPackage(manifest: manifest)
    }

    private static func mountingHoles(on body: BodyVersion, frame: SketchFrame, thickness: Double) throws -> [Feature] {
        let left = "-plate_width / 2 + hole_offset_x", right = "plate_width / 2 - hole_offset_x"
        let bottom = "-plate_height / 2 + hole_offset_y", top = "plate_height / 2 - hole_offset_y"
        let corners = [(-30.0, -15.0, left, bottom), (30, -15, right, bottom),
                       (30, 15, right, top), (-30, 15, left, top)]
        var draft = SketchDraft()
        var expressions = [try binding(.planeOffset, "plate_thickness")]
        var centers: [CADID] = []
        for (x, y, xSource, ySource) in corners {
            let point = Point2(x, y)
            let id = try draft.addPoint(point)
            let fixed = SketchConstraint(.fixPoint, [SketchRef(id, .point)], .point(point))
            draft.constraints.append(fixed)
            centers.append(id)
            expressions += [try binding(.sketchDimension(.coordinate(fixed.id, 0)), xSource),
                            try binding(.sketchDimension(.coordinate(fixed.id, 1)), ySource)]
        }
        let layout = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: thickness)), inputs: [.datum(.xy)],
                             name: "Mounting Hole Centers", expressions: expressions)
        let drill = try HoleParameters(frame: frame, center: .zero, diameter: 3.2, depth: .throughAll,
                                      sketchCenters: centers, sketchDirection: .reverse)
        let holes = Feature(.hole(drill), inputs: [.target(body), .profile(layout.id)], name: "Mounting Holes",
                            expressions: [try binding(.diameter, "hole_diameter")])
        return [layout, holes]
    }

    private static func binding(_ field: ModelInputError.Field, _ source: String) throws -> FeatureExpression {
        FeatureExpression(field: field, formula: try formula(source))
    }

    private static func formula(_ source: String) throws -> ParameterFormula {
        try ParameterFormula(source, unit: .mm, locale: formulaLocale)
    }
}

private extension PartTemplate {
    func changeGearPackage(using geometry: GeometryService) async throws -> PartPackage {
        var manifest = PartManifest(occt: geometry.version)
        let parameters: [(String, ParameterKind, String)] = [
            ("input_angle", .angle, "0 deg"), ("gear_module", .length, "2 mm"), ("face_width", .length, "10 mm"),
            ("input_teeth", .number, "20"), ("idler_teeth", .number, "30"), ("output_teeth", .number, "40")
        ]
        manifest.setParameters(try parameters.map { name, kind, text in
            DocumentParameter(name: name, kind: kind, formula: try Self.formula(text))
        })
        let values = try manifest.parameterValues()
        func value(_ source: String, _ kind: ParameterKind = .length) throws -> Double {
            try Self.formula(source).evaluate(as: kind, parameters: values, namesByID: [:])
        }
        // Centers are spaced by the sum of neighboring pitch radii. At zero
        // input the idler presents a space to the left, then the output wheel
        // compensates for the idler's (possibly odd) tooth count to its right.
        let center = "-5 * gear_module"
        let stations: [(label: String, teeth: String, x: String, phase: String, rotation: String, finish: BodyAppearancePreset)] = [
            ("Input", "input_teeth", center + " - (input_teeth + idler_teeth) * gear_module / 2",
             "0 deg", "input_angle", .turnedBrass),
            ("Idler", "idler_teeth", center,
             "180 deg - 180 deg / idler_teeth", "-input_angle * input_teeth / idler_teeth", .turnedSteel),
            // Add 15 whole output pitches so the starting phase stays within
            // ±360° even with a 60-tooth idler and an 18-tooth output.
            ("Output", "output_teeth", center + " + (idler_teeth + output_teeth) * gear_module / 2",
             "180 deg * (1 + (30 - idler_teeth) / output_teeth)", "input_angle * input_teeth / output_teeth", .satinBronze)
        ]

        // Every gear, shaft and clock mark starts with an editable native feature.
        var finishes: [CADID: BodyAppearancePreset] = [:]
        func circle(_ name: String, x: String, y: String, radius: String, offset: String) throws -> Feature {
            let point = try Point2(value(x), value(y))
            let entity = SketchEntity(.circle(center: point, radius: try value(radius)))
            let fixed = SketchConstraint(.fixPoint, [SketchRef(entity.id, .center)], .point(point))
            let size = SketchConstraint(.radius, [SketchRef(entity.id, .entity)], .scalar(try value(radius)))
            let draft = SketchDraft(entities: [entity], constraints: [fixed, size])
            let section = try SketchParameters(frame: SketchFrame(.xy), draft: draft, planeOffset: value(offset))
            return Feature(.sketch(section), inputs: [.datum(.xy)], name: name, expressions: [
                try Self.binding(.planeOffset, offset),
                try Self.binding(.sketchDimension(.coordinate(fixed.id, 0)), x),
                try Self.binding(.sketchDimension(.coordinate(fixed.id, 1)), y),
                try Self.binding(.sketchDimension(.scalar(size.id)), radius)
            ])
        }
        func disc(_ name: String, _ finish: BodyAppearancePreset, x: String, y: String, radius: String,
                  offset: String, thickness: String) throws {
            let profile = try circle(name + " section", x: x, y: y, radius: radius, offset: offset)
            let body = Feature(.extrude(.init(distance: try value(thickness))), inputs: [.profile(profile.id)],
                               name: name, expressions: [try Self.binding(.amount, thickness)])
            manifest.features += [profile, body]
            finishes[body.id] = finish
        }
        var wheels: [CADID] = []
        for station in stations {
            let gear = try SpurGearParameters(teeth: Int(value(station.teeth, .number)), module: value("gear_module"),
                                             faceWidth: value("face_width"), boreDiameter: value("gear_module * 5.6"),
                                             toothThinning: value("gear_module * 0.05"), phase: value(station.phase, .angle))
            let wheel = Feature(.spurGear(gear), inputs: [], name: station.label + " gear", expressions: [
                try Self.binding(.gearTeeth, station.teeth), try Self.binding(.gearModule, "gear_module"),
                try Self.binding(.amount, "face_width"), try Self.binding(.gearBore, "gear_module * 5.6"),
                try Self.binding(.gearThinning, "gear_module * 0.05"), try Self.binding(.gearPhase, station.phase)
            ])
            manifest.features.append(wheel)
            finishes[wheel.id] = station.finish
            wheels.append(wheel.id)
            try disc(station.label + " shaft", .anodizedBlack, x: station.x, y: "0 mm", radius: "2.75 * gear_module",
                     offset: "-3 mm", thickness: "face_width + 3.2 mm")
            try disc(station.label + " cap", .polishedSteel, x: station.x, y: "0 mm", radius: "3.5 * gear_module",
                     offset: "face_width + 0.2 mm", thickness: "1.6 mm")
            let orbit = "0.32 * \(station.teeth) * gear_module"
            try disc(station.label + " timing mark", .garnetMetallic,
                     x: station.x + " - \(orbit) * sin(\(station.rotation))",
                     y: "\(orbit) * cos(\(station.rotation))", radius: "0.8 * gear_module",
                     offset: "face_width", thickness: "0.6 mm")
        }

        let result = try await PartEvaluator(geometry: geometry).evaluate(PartPackage(manifest: manifest))
        guard result.bodies.count == finishes.count else { throw SketchError.invalid("Could not create the change gear blanks.") }
        manifest = result.package.manifest
        let names = Dictionary(uniqueKeysWithValues: manifest.features.map { ($0.id, $0.name) })
        manifest.bodies = result.bodies.map { body in
            let id = body.version.featureId
            return BodyRecord(id: body.id, name: names[id] ?? rawValue, appearance: finishes[id] ?? .default)
        }
        let holes = try CircularCutPattern(count: 6, center: .zero, sweep: 2 * .pi)
        for (station, wheel) in zip(stations, wheels) {
            guard let seed = result.bodies.first(where: { $0.version.featureId == wheel }) else {
                throw SketchError.invalid("A change gear is missing.")
            }
            let size = "\(station.teeth) * gear_module"
            let web = try circle(station.label + " web", x: size + " * 0.32", y: "0 mm",
                                 radius: size + " * 0.08", offset: "-1 mm")
            let cut = Feature(.extrude(.init(distance: try value("face_width + 2 mm"), mode: .cut, pattern: .circular(holes))),
                              inputs: [.profile(web.id), .target(seed.version)], name: station.label + " web holes",
                              expressions: [try Self.binding(.amount, "face_width + 2 mm")])
            // Rotate the machined wheel as one piece. Input changes can reuse
            // the generated involutes and the cuts in each wheel's local frame.
            let placement = try RigidTransform(rotation: SIMD3(0, 0, value(station.rotation, .angle)),
                                               translation: SIMD3(value(station.x), 0, 0))
            let place = Feature(.transform(placement), inputs: [.target(BodyVersion(seed.id, cut.id))],
                                name: station.label + " rotation", expressions: [
                try Self.binding(.rotation(2), station.rotation), try Self.binding(.translation(0), station.x)
            ])
            manifest.features += [web, cut, place]
        }
        return PartPackage(manifest: manifest)
    }
}

private extension PartTemplate {
    // All three templates use the same shaft, with the journal shoulder at X = 0.
    func shaftPackage(using geometry: GeometryService) async throws -> PartPackage {
        var manifest = PartManifest(occt: geometry.version)
        var dimensions = [
            ("journal_diameter", "40 mm"), ("journal_length", "40 mm"), ("bore_diameter", "16 mm"),
            ("taper_length", "16 mm"), ("relief_depth", "1 mm"), ("drive_length", "40 mm")
        ]
        if self == .bearingCartridge {
            dimensions += [("seat_clearance", "0.04 mm"), ("roller_diameter", "8 mm"),
                           ("running_gap", "0.06 mm")]
        } else if self == .shaftHardware {
            dimensions += [("seal_clearance", "0.08 mm"), ("ring_clearance", "0.06 mm"),
                           ("nut_clearance", "0.10 mm"), ("slot_width", "6 mm")]
        }
        var parameters = try dimensions.map { name, value in
            DocumentParameter(name: name, kind: .length, formula: try Self.formula(value))
        }
        if self == .bearingCartridge {
            parameters.append(.init(name: "coverage", kind: .angle, formula: try Self.formula("240 deg")))
        } else if self == .shaftHardware {
            parameters.append(.init(name: "ring_gap", kind: .angle, formula: try Self.formula("32 deg")))
        }
        manifest.setParameters(parameters)
        let values = try manifest.parameterValues()
        func length(_ source: String) throws -> Double {
            try Self.formula(source).evaluate(as: .length, parameters: values, namesByID: [:])
        }

        // Resolve each axial station and radius from its actual driving formula.
        // Pin each corner just once, joining the incoming edge to the outgoing one.
        var finishes: [CADID: BodyAppearancePreset] = [:]
        func turn(_ name: String, _ finish: BodyAppearancePreset, _ stations: [(String, String)], sweep: String? = nil) throws {
            let sketch = try Self.profile(name + " profile", on: .xz, stations, values: values)
            let angle = try sweep.map { try Self.formula($0).evaluate(as: .angle, parameters: values, namesByID: [:]) } ?? 2 * .pi
            let angularDrive = try sweep.map { [try Self.binding(.amount, $0)] } ?? []
            let revolve = Feature(.revolve(.init(angle: angle, axis: .sketchX)), inputs: [.profile(sketch.id)],
                                  name: name, expressions: angularDrive)
            manifest.features += [sketch, revolve]
            finishes[revolve.id] = finish
        }

        let r = "journal_diameter / 2", end = "journal_length + drive_length"
        let drive = r + " - 3 mm", bore = "bore_diameter / 2"
        try turn("Stepped shaft", .turnedSteel, [
            ("-48 mm", bore + " + 1 mm"), ("-48 mm", r), ("-48 mm + taper_length", r + " + 3 mm"),
            ("-15 mm", r + " + 3 mm"), ("-15 mm", r + " + 12 mm"), ("-13 mm", r + " + 14 mm"),
            ("-7 mm", r + " + 14 mm"), ("-5 mm", r + " + 12 mm"), ("-5 mm", r + " + 4 mm"),
            ("-2 mm", r + " + 4 mm"), ("-2 mm", r + " - relief_depth"), ("0 mm", r + " - relief_depth"),
            ("0 mm", r), ("journal_length", r), ("journal_length", drive),
            (end + " - 9 mm", drive), (end + " - 9 mm", drive + " - relief_depth"),
            (end + " - 7 mm", drive + " - relief_depth"), (end + " - 7 mm", drive),
            (end + " - 1 mm", drive), (end, drive + " - 1 mm"), (end, bore + " + 1 mm"),
            (end + " - 1 mm", bore), ("-47 mm", bore)
        ])
        var arraySeeds: [CADID] = []
        if self == .bearingCartridge {
            let seat = r + " + seat_clearance"
            let inner = seat + " + 4.5 mm"
            let pitch = inner + " + running_gap + roller_diameter / 2"
            let outer = pitch + " + roller_diameter / 2 + running_gap"
            let shell = outer + " + 5 mm"
            let far = "journal_length"
            try turn("Inner race", .brushedTitanium, [
                ("0 mm", seat), ("0 mm", inner + " - 1 mm"), ("1 mm", inner),
                (far + " - 1 mm", inner), (far, inner + " - 1 mm"), (far, seat)
            ])
            try turn("Outer race", .turnedSteel, [
                ("0 mm", outer), ("0 mm", shell + " - 1 mm"), ("1 mm", shell),
                (far + " - 1 mm", shell), (far, shell + " - 1 mm"), (far, outer)
            ], sweep: "-coverage")
            try turn("Bearing housing", .cobaltMetallic, [
                ("0 mm", shell), ("0 mm", shell + " + 6 mm"), ("2 mm", shell + " + 8 mm"),
                ("6 mm", shell + " + 8 mm"), ("6 mm", shell + " + 6 mm"),
                (far + " - 6 mm", shell + " + 6 mm"), (far + " - 6 mm", shell + " + 8 mm"),
                (far + " - 2 mm", shell + " + 8 mm"), (far, shell + " + 6 mm"), (far, shell)
            ], sweep: "-coverage")
            for (name, x) in [("Front cage", "2 mm"), ("Rear cage", far + " - 5 mm")] {
                let low = inner + " + 0.6 mm", high = outer + " - 0.6 mm"
                try turn(name, .turnedBrass, [(x, low), (x, high), (x + " + 3 mm", high), (x + " + 3 mm", low)])
            }

            // The roller and cage pin share the same pitch circle. The pin is
            // halfway between two rollers on the 16-position circular pattern.
            func cylinder(_ name: String, _ finish: BodyAppearancePreset, angle: Double, radius: String,
                          start: Double, span: String) throws {
                let y = "(\(pitch)) * \(cos(angle))", z = "(\(pitch)) * \(sin(angle))"
                let center = try Point2(length(y), length(z))
                let circle = SketchEntity(.circle(center: center, radius: try length(radius)))
                let fixed = SketchConstraint(.fixPoint, [SketchRef(circle.id, .center)], .point(center))
                let size = SketchConstraint(.radius, [SketchRef(circle.id, .entity)], .scalar(try length(radius)))
                let draft = SketchDraft(entities: [circle], constraints: [fixed, size])
                let sketch = Feature(.sketch(.init(frame: SketchFrame(.yz), draft: draft, planeOffset: start)),
                                     inputs: [.datum(.yz)], name: name + " section", expressions: [
                    try Self.binding(.sketchDimension(.coordinate(fixed.id, 0)), y),
                    try Self.binding(.sketchDimension(.coordinate(fixed.id, 1)), z),
                    try Self.binding(.sketchDimension(.scalar(size.id)), radius)
                ])
                let body = Feature(.extrude(.init(distance: try length(span))), inputs: [.profile(sketch.id)],
                                   name: name, expressions: [try Self.binding(.amount, span)])
                manifest.features += [sketch, body]
                finishes[body.id] = finish
                arraySeeds.append(body.id)
            }
            try cylinder("Roller", .polishedSteel, angle: 0, radius: "roller_diameter / 2", start: 5.2, span: far + " - 10.4 mm")
            try cylinder("Cage pin", .satinBronze, angle: .pi / 16, radius: "1 mm", start: 5, span: far + " - 10 mm")
        } else if self == .shaftHardware {
            // The seal follows the journal shoulder. The ring and locknut are
            // referenced to the free end so changes in drive length move both.
            let seat = "journal_length", contact = drive + " + seal_clearance"
            try turn("Lip seal", .rubber, [
                (seat + " + 2 mm", contact), (seat + " + 2 mm", drive + " + 2 mm"),
                (seat + " + 5 mm", drive + " + 2.7 mm"), (seat + " + 5 mm", drive + " + 2.5 mm"),
                (seat + " + 7 mm", drive + " + 2.5 mm"), (seat + " + 7 mm", drive + " + 5 mm"),
                (seat + " + 2 mm", drive + " + 7 mm"), (seat + " + 2 mm", drive + " + 11 mm"),
                (seat + " + 14 mm", drive + " + 11 mm"), (seat + " + 14 mm", drive + " + 7 mm"),
                (seat + " + 9 mm", drive + " + 6 mm"), (seat + " + 9 mm", drive + " + 3 mm"),
                (seat + " + 11 mm", drive + " + 0.8 mm"), (seat + " + 9 mm", contact),
                (seat + " + 7 mm", drive + " + 1 mm"), (seat + " + 5 mm", drive + " + 0.8 mm")
            ])
            let casing = drive + " + 11 mm"
            try turn("Seal carrier", .satinBronze, [
                (seat, casing), (seat, casing + " + 3 mm"), (seat + " + 1 mm", casing + " + 4 mm"),
                (seat + " + 4 mm", casing + " + 4 mm"), (seat + " + 4 mm", casing + " + 2 mm"),
                (seat + " + 14 mm", casing + " + 2 mm"), (seat + " + 15 mm", casing + " + 1 mm"),
                (seat + " + 15 mm", casing)
            ])
            // A circular wire envelope keeps the spring seat visible in section.
            let x = seat + " + 6 mm", y = drive + " + 3.3 mm"
            let center = try Point2(length(x), length(y))
            let wire = SketchEntity(.circle(center: center, radius: 0.8))
            let fixed = SketchConstraint(.fixPoint, [SketchRef(wire.id, .center)], .point(center))
            let springProfile = Feature(.sketch(.init(frame: SketchFrame(.xz),
                                                      draft: SketchDraft(entities: [wire], constraints: [fixed]))),
                                        inputs: [.datum(.xz)], name: "Spring section", expressions: [
                try Self.binding(.sketchDimension(.coordinate(fixed.id, 0)), x),
                try Self.binding(.sketchDimension(.coordinate(fixed.id, 1)), y)
            ])
            let spring = Feature(.revolve(.init(angle: 2 * .pi, axis: .sketchX)), inputs: [.profile(springProfile.id)],
                                 name: "Garter spring envelope")
            manifest.features += [springProfile, spring]
            finishes[spring.id] = .polishedSteel

            let root = drive + " - relief_depth + ring_clearance", ring = drive + " + 3.5 mm"
            try turn("Retaining ring", .anodizedRed, [
                (end + " - 8.8 mm", root), (end + " - 8.8 mm", ring), (end + " - 7.2 mm", ring),
                (end + " - 7.2 mm", root)
            ], sweep: "ring_gap - 360 deg")
            let nut = drive + " + nut_clearance", rim = drive + " + 9 mm"
            try turn("Locknut blank", .turnedBrass, [
                (end + " - 6.8 mm", nut), (end + " - 6.8 mm", rim + " - 1 mm"),
                (end + " - 5.8 mm", rim), (end + " - 1.5 mm", rim),
                (end + " - 0.5 mm", rim + " - 1 mm"), (end + " - 0.5 mm", nut)
            ])
        }
        let evaluator = PartEvaluator(geometry: geometry)
        let result = try await evaluator.evaluate(PartPackage(manifest: manifest))
        for feature in manifest.features where result.states[feature.id] != .valid {
            throw SketchError.invalid(result.states[feature.id]?.message ?? "Could not create \(feature.name).")
        }
        guard result.bodies.count == finishes.count else { throw SketchError.invalid("A turned profile failed to form one solid.") }
        manifest = result.package.manifest
        let names = Dictionary(uniqueKeysWithValues: manifest.features.map { ($0.id, $0.name) })
        manifest.bodies = result.bodies.map { body in
            let id = body.version.featureId
            return BodyRecord(id: body.id, name: names[id] ?? rawValue, appearance: finishes[id] ?? .default)
        }
        if self == .bearingCartridge {
            let pattern = try CircularCutPattern(count: 16, center: .zero, sweep: 2 * .pi)
            var arrayNames: [CADID: String] = [:]
            for seed in result.bodies where arraySeeds.contains(seed.version.featureId) {
                let params = try BodyPatternParameters(plane: .yz, pattern: .circular(pattern))
                let name = names[seed.version.featureId] ?? "Bearing"
                let array = Feature(.bodyPattern(params), inputs: [.target(seed.version)], name: name + " array")
                manifest.features.append(array)
                arrayNames[array.id] = name
            }
            // Let the kernel reserve stable pattern output IDs before naming copies.
            manifest = try await evaluator.evaluate(PartPackage(manifest: manifest)).package.manifest
            var labels: [CADID: String] = [:]
            for feature in manifest.features {
                guard let name = arrayNames[feature.id] else { continue }
                for (index, output) in feature.outputs.enumerated() {
                    labels[output.bodyId] = "\(name) \(index + 2)"
                }
            }
            for index in manifest.bodies.indices {
                if let label = labels[manifest.bodies[index].id] { manifest.bodies[index].name = label }
            }
        } else if self == .shaftHardware {
            guard let blank = result.bodies.last else { throw SketchError.invalid("The locknut blank is missing.") }
            let station = end + " - 7 mm", offset = drive + " + 8 mm"
            var slot = SketchDraft()
            let dims = try slot.positionedRectangle(anchor: Point2(length(offset), 0), placement: .center,
                                                    width: 6, height: length("slot_width"))
            let layout = Feature(.sketch(.init(frame: SketchFrame(.yz), draft: slot, planeOffset: try length(station))),
                                 inputs: [.datum(.yz)], name: "Spanner slot", expressions: [
                try Self.binding(.planeOffset, station),
                try Self.binding(.sketchDimension(.coordinate(dims.anchor, 0)), offset),
                try Self.binding(.sketchDimension(.scalar(dims.height)), "slot_width")
            ])
            let slots = try CircularCutPattern(count: 6, center: .zero, sweep: 2 * .pi)
            let cut = Feature(.extrude(.init(distance: 8, mode: .cut, pattern: .circular(slots))),
                              inputs: [.profile(layout.id), .target(blank.version)], name: "Six spanner slots")
            manifest.features += [layout, cut]
        }
        return PartPackage(manifest: manifest)
    }
}

private extension PartTemplate {
    /// Keep each polygon closed and parameter-driven, including the seed of a cut or array.
    static func profile(_ name: String, on plane: DatumPlane, _ stations: [(String, String)],
                        offset: String? = nil, values: [String: ParameterValue]) throws -> Feature {
        func value(_ source: String) throws -> Double {
            try formula(source).evaluate(as: .length, parameters: values, namesByID: [:])
        }
        let points = try stations.map { try Point2(value($0.0), value($0.1)) }
        var draft = SketchDraft()
        for index in points.indices {
            draft.entities.append(SketchEntity(.line(points[index], points[(index + 1) % points.count])))
        }
        var expressions: [FeatureExpression] = []
        for index in points.indices {
            let corner = SketchRef(draft.entities[index].id, .start)
            let incoming = draft.entities[(index + points.count - 1) % points.count]
            let fixed = SketchConstraint(.fixPoint, [corner], .point(points[index]))
            draft.constraints += [fixed, SketchConstraint(.coincident, [SketchRef(incoming.id, .end), corner])]
            for (axis, source) in [stations[index].0, stations[index].1].enumerated() {
                let formula = try Self.formula(source)
                if try !formula.references().isEmpty {
                    expressions.append(.init(field: .sketchDimension(.coordinate(fixed.id, axis)), formula: formula))
                }
            }
        }
        if let offset { expressions.append(try binding(.planeOffset, offset)) }
        let section = try SketchParameters(frame: SketchFrame(plane), draft: draft, planeOffset: offset.map(value) ?? 0)
        return Feature(.sketch(section), inputs: [.datum(plane)], name: name, expressions: expressions)
    }

    func precisionShaftPackage(using geometry: GeometryService) async throws -> PartPackage {
        var manifest = PartManifest(occt: geometry.version)
        // Capture only the taper so applying another ratio preserves later edits to the bearing seat and grooves.
        let ratio = DocumentParameter(name: "taper_ratio", kind: .number, formula: try Self.formula("1 / 10"))
        manifest.setParameters([ratio])
        for (label, source) in [("1:10", "1 / 10"), ("1:20", "1 / 20"), ("1:50", "1 / 50"), ("7:24", "7 / 24")] {
            let preset = try manifest.captureConfiguration(name: "Taper " + label)
            guard let id = manifest.parameterIdentity(named: ratio.name) else { throw SketchError.invalid("Missing taper ratio.") }
            try manifest.editConfiguration(preset.id, name: preset.name, overriding: [id: Self.formula(source)])
        }
        let lengths = [
            ("taper_length", "40 mm"), ("taper_diameter", "46 mm"), ("bore_diameter", "16 mm"),
            ("seat_diameter", "40 mm"), ("seat_length", "24 mm"), ("seat_relief", "0.8 mm"),
            ("groove_width", "2.2 mm"), ("groove_depth", "1.6 mm"), ("ring_clearance", "0.1 mm"),
            ("thread_diameter", "32 mm"), ("thread_length", "22 mm"), ("thread_pitch", "2 mm"),
            ("runout_width", "3 mm"), ("runout_depth", "1.5 mm")
        ]
        manifest.setParameters([ratio] + (try lengths.map {
            DocumentParameter(name: $0.0, kind: .length, formula: try Self.formula($0.1))
        }))
        let values = try manifest.parameterValues()
        let nose = "-16 mm - taper_length", large = "taper_diameter / 2", bore = "bore_diameter / 2"
        let seat = "seat_diameter / 2", root = seat + " - groove_depth", far = "seat_length + groove_width"
        let neck = far + " + 6 mm", thread = "thread_diameter / 2", relief = thread + " - runout_depth"
        let shoulder = neck + " + runout_width", end = shoulder + " + thread_length"
        let shaft = try Self.profile("Seat, snap groove and thread relief", on: .xz, [
            (nose, bore + " + 1 mm"), (nose, large + " - taper_length * taper_ratio / 2"),
            ("-16 mm", large), ("-12 mm", large), ("-12 mm", seat + " + 10 mm"), ("-10 mm", seat + " + 12 mm"),
            ("-4 mm", seat + " + 12 mm"), ("-2 mm", seat + " + 10 mm"), ("-2 mm", seat + " + 5 mm"),
            ("0 mm", seat + " + 5 mm"), ("0 mm", seat + " - seat_relief"), ("1 mm", seat + " - seat_relief"),
            ("1 mm", seat), ("seat_length", seat), ("seat_length", root), (far, root),
            (far, seat), (neck + " - 1 mm", seat), (neck, seat + " - 1 mm"), (neck, relief),
            (shoulder, relief), (shoulder, thread), (end, thread),
            (end, bore + " + 1 mm"), (end + " - 1 mm", bore), (nose + " + 1 mm", bore)
        ], values: values)
        let a = "seat_length + ring_clearance", b = far + " - ring_clearance"
        let inside = root + " + ring_clearance", outside = seat + " + 2.5 mm"
        let ring = try Self.profile("Snap ring cross section", on: .xz, [
            (a, inside), (a, outside), (b, outside), (b, inside)
        ], values: values)
        for (profile, angle, name) in [(shaft, 2 * Double.pi, "Precision shaft"), (ring, -1.8 * Double.pi, "Snap ring")] {
            let turn = Feature(.revolve(.init(angle: angle, axis: .sketchX)), inputs: [.profile(profile.id)], name: name)
            manifest.features += [profile, turn]
        }
        let result = try await PartEvaluator(geometry: geometry).evaluate(PartPackage(manifest: manifest))
        guard result.bodies.count == 2 else { throw SketchError.invalid("Could not turn the shaft and snap ring.") }
        manifest = result.package.manifest
        manifest.bodies = [BodyRecord(id: result.bodies[0].id, name: "Precision shaft", appearance: .turnedSteel),
                           BodyRecord(id: result.bodies[1].id, name: "Snap ring", appearance: .turnedBrass)]
        // Resolve the exposed drive-end cylinder and rim once. Their native provenance
        // follows profile edits, including changes to the thread diameter and relief.
        let body = result.bodies[0], mesh = body.scene.mesh
        let diameter = try Self.formula("thread_diameter").evaluate(as: .length, parameters: values, namesByID: [:])
        for key in mesh.cylindricalFaceKeys {
            guard let wall = mesh.faceReferences[key] else { continue }
            let size = try await geometry.diameter(of: body.scene.solid, key: wall, source: .face)
            guard abs(size - diameter) < 1e-6 else { continue }
            let rims = try await geometry.threadRims(body.scene.solid, wall: wall)
            guard let edge = mesh.circularEdges.first(where: {
                rims.contains($0.key) && abs(mesh.worldPoint($0.center).x - body.scene.properties.maximum.x) < 1e-6
            }), let rim = mesh.edgeReferences[edge.key] else { continue }
            let spec = try ThreadParameters(nominalDiameter: diameter, pitch: 2, length: 18, startOffset: 0)
            let version = body.version
            let cut = Feature(.thread(spec), inputs: [.target(version), .face(version, wall), .edge(version, rim)],
                              name: "Drive thread", expressions: [
                try Self.binding(.threadDiameter, "thread_diameter"), try Self.binding(.threadPitch, "thread_pitch"),
                try Self.binding(.threadLength, "thread_length - 2 * thread_pitch")
            ])
            manifest.features.append(cut)
            return PartPackage(manifest: manifest)
        }
        throw SketchError.invalid("Could not locate the drive-end rim.")
    }
}

private extension PartTemplate {
    func knurlPackage(using geometry: GeometryService) async throws -> PartPackage {
        let straight = self == .straightKnurl
        var manifest = PartManifest(occt: geometry.version)
        let dimensions = [
            ("root_diameter", "30 mm"), ("bore_diameter", "12 mm"), ("grip_length", "20 mm"),
            ("knurl_height", straight ? "1 mm" : "2.4 mm")
        ]
        var parameters = try dimensions.map {
            DocumentParameter(name: $0.0, kind: .length, formula: try Self.formula($0.1))
        }
        if straight {
            parameters.append(.init(name: "flutes", kind: .number, formula: try Self.formula("48")))
        } else {
            parameters.append(.init(name: "flank_draft", kind: .angle, formula: try Self.formula("29 deg")))
        }
        manifest.setParameters(parameters)
        let values = try manifest.parameterValues()
        let root = "root_diameter / 2", peak = root + " + knurl_height", grip = straight ? peak : root
        let neck = root + " - 1 mm", bore = "bore_diameter / 2", end = "grip_length"
        let section = try Self.profile("Turned grip and bore", on: .xz, [
            (bore + " + 0.8 mm", "-4 mm"), (peak + " - 1 mm", "-4 mm"), (peak, "-3 mm"),
            (peak, "-1.5 mm"), (neck, "-1.5 mm"), (neck, "0 mm"), (grip, "0 mm"),
            (grip, end), (neck, end), (neck, end + " + 1.5 mm"), (peak, end + " + 1.5 mm"),
            (peak, end + " + 3 mm"), (peak + " - 1 mm", end + " + 4 mm"), (bore + " + 4 mm", end + " + 4 mm"),
            (bore + " + 4 mm", end + " + 6 mm"), (bore + " + 3 mm", end + " + 7 mm"),
            (bore + " + 0.8 mm", end + " + 7 mm"), (bore, end + " + 6.2 mm"), (bore, "-3.2 mm")
        ], values: values)
        let blank = Feature(.revolve(.init(angle: 2 * .pi, axis: .sketchY)), inputs: [.profile(section.id)], name: "Grip blank")
        manifest.features += [section, blank]
        let evaluator = PartEvaluator(geometry: geometry)
        let turned = try await evaluator.evaluate(PartPackage(manifest: manifest))
        guard let stock = turned.bodies.first else { throw SketchError.invalid("Could not turn the grip.") }
        manifest = turned.package.manifest
        manifest.bodies = [BodyRecord(id: stock.id, name: rawValue, appearance: straight ? .turnedBrass : .turnedSteel)]
        if straight {
            // Set groove width at the crest from circular pitch. Slightly overrun the stock at each end.
            let outside = peak + " + 0.25 mm"
            let half = "(\(peak)) * 2.95 / flutes * (knurl_height + 0.25 mm) / knurl_height"
            let tool = try Self.profile("V groove", on: .xy, [
                (root, "0 mm"), (outside, "-1 * " + half), (outside, half)
            ], offset: "-0.5 mm", values: values)
            let pattern = try CircularCutPattern(count: 48, center: .zero, sweep: 2 * .pi)
            let cut = Feature(.extrude(.init(distance: 21, mode: .cut, pattern: .circular(pattern))),
                              inputs: [.profile(tool.id), .target(stock.version)], name: "Straight knurl", expressions: [
                try Self.binding(.instances, "flutes"), try Self.binding(.amount, "grip_length + 1 mm")
            ])
            manifest.features += [tool, cut]
            return PartPackage(manifest: manifest)
        }

        // The alternating half-pitch phase interleaves the drafted diamond rows.
        // Sink each seed below the cylinder by more than the chord sagitta so its entire foot joins.
        let rows = 5, count = 20
        let halfWidth = "root_diameter * 0.076", halfHeight = "grip_length * 0.158"
        let pattern = try CircularCutPattern(count: count, center: .zero, sweep: 2 * .pi)
        let copies = try BodyPatternParameters(plane: .xy, pattern: .circular(pattern))
        var seeds: [CADID] = []
        for row in 0..<rows {
            let z = "grip_length * \(row + 1) / 6"
            let profile = try Self.profile("Diamond \(row + 1)", on: .yz, [
                ("0 mm", z + " - " + halfHeight), (halfWidth, z), ("0 mm", z + " + " + halfHeight), ("-" + halfWidth, z)
            ], offset: root + " - root_diameter * 0.01", values: values)
            let tooth = Feature(.extrude(.init(distance: 2.7, draftAngle: 29 * .pi / 180)), inputs: [.profile(profile.id)],
                                name: "Drafted tooth \(row + 1)", expressions: [
                try Self.binding(.amount, "knurl_height + root_diameter * 0.01"),
                try Self.binding(.extrudeDraftAngle, "flank_draft")
            ])
            seeds.append(tooth.id)
            manifest.features += [profile, tooth]
        }
        let teeth = try await evaluator.evaluate(PartPackage(manifest: manifest))
        manifest = teeth.package.manifest
        var arrays: [(BodyVersion, CADID)] = []
        for (row, seed) in seeds.enumerated() {
            guard var tooth = teeth.bodies.first(where: { $0.version.featureId == seed })?.version else {
                throw SketchError.invalid(teeth.states[seed]?.message ?? "Missing diamond seed.")
            }
            if !row.isMultiple(of: 2) {
                let rotate = RigidTransform(rotation: SIMD3(0, 0, .pi / Double(count)), translation: .zero)
                let shift = Feature(.transform(rotate), inputs: [.target(tooth)], name: "Half pitch \(row + 1)")
                manifest.features.append(shift)
                tooth = BodyVersion(tooth.bodyId, shift.id)
            }
            let array = Feature(.bodyPattern(copies), inputs: [.target(tooth)], name: "Diamond row \(row + 1)")
            manifest.features.append(array)
            arrays.append((tooth, array.id))
        }
        let repeated = try await evaluator.evaluate(PartPackage(manifest: manifest))
        manifest = repeated.package.manifest
        var target = stock.version
        for (index, pair) in arrays.enumerated() {
            let tools = [pair.0] + repeated.bodies.filter { $0.version.featureId == pair.1 }.map(\.version)
            guard tools.count == count else { throw SketchError.invalid("Could not repeat the diamond row.") }
            let join = Feature(.boolean(.union), inputs: [.target(target)] + tools.map { .tool($0) },
                               name: "Join diamond row \(index + 1)")
            manifest.features.append(join)
            target = BodyVersion(stock.id, join.id)
        }
        return PartPackage(manifest: manifest)
    }
}
