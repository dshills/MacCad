import Foundation
import MacCadCore
import MacCadSketch

enum PartTemplate: String, CaseIterable {
    case parametricBox = "Parametric Box"
    case mountingPlate = "Mounting Plate"

    private static let formulaLocale = Locale(identifier: "en_US_POSIX")

    func makePackage(using geometry: GeometryService) async throws -> PartPackage {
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
