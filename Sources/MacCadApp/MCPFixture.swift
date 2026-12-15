import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var fixtureSchema: Object {
        let point: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        let pin = modelingObject(["startMM": point, "endMM": point], requiring: ["startMM", "endMM"])
        let pins: Object = ["type": "array", "items": pin, "minItems": 1, "maxItems": 64]
        return modelingObject(["body": string, "pins": pins, "pinDiameterMM": number, "landInsideDiameterMM": number,
                               "landWidthMM": number, "entryReliefMM": number],
                              requiring: ["body", "pins", "pinDiameterMM", "landInsideDiameterMM", "landWidthMM"])
    }

    static var captureFixtureTool: Tool {
        tool("capture_fixture", "Capture one 1-based hole group from recognize_plate as a fixed world-space pin fixture. Provide pinDiameterMM for the clear cylinder, landInsideDiameterMM for the start of the required surrounding annulus and landWidthMM for its radial width. Recesses automatically relieve the start of the annulus. Tests the fixture and returns a requirement for verify_design, set_requirements, design_study or apply_plan. A capture does not save or modify anything.",
             ["revision": integer, "body": string, "group": integer, "name": string, "pinDiameterMM": number,
              "landInsideDiameterMM": number, "landWidthMM": number],
             requiring: ["revision", "body", "group", "pinDiameterMM", "landInsideDiameterMM", "landWidthMM"], readOnly: true)
    }

    func captureFixture(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let number: Int = try args.required("group")
        let name = (try args.optional("name") ?? "Hole group \(number)").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(name.count) else { throw MCPFailure("Give the fixture a name of 1–100 characters.") }
        let recovered = try await verifiedPlate(args, in: doc)
        let plate = recovered.plate
        guard number >= 1, number <= plate.holeGroups.count else {
            throw MCPFailure("Choose a hole group from recognize_plate.")
        }
        let group = plate.holeGroups[number - 1], drill = group.drill
        let z = drill.top ? plate.size.z : 0
        let depth = drill.blind ?? plate.size.z
        let end = z + (drill.top ? -depth : depth)
        let pins = group.cuts.map { cut -> Object in
            func world(_ height: Double) -> [Double] {
                let p = plate.pose.point(SIMD3(cut.center.x, cut.center.y, height))
                return [p.x, p.y, p.z]
            }
            return ["startMM": world(z), "endMM": world(end)]
        }
        var fixture = args.values.filter { ["body", "pinDiameterMM", "landInsideDiameterMM", "landWidthMM"].contains($0.key) }
        fixture["pins"] = pins
        if let depth = drill.depth {
            fixture["entryReliefMM"] = depth
        } else if let angle = drill.angle, let diameter = drill.recess {
            fixture["entryReliefMM"] = (diameter - drill.diameter) / (2 * tan(angle * .pi / 360))
        }
        let (reading, problems) = try await Self.checkFixture(.init(values: fixture), source: recovered.source, geometry: doc.geometry)
        try recovered.source.validate()
        var result = reading
        result["passed"] = problems.isEmpty
        result["revision"] = recovered.source.part.package.manifest.revision
        result["requirement"] = ["name": name, "fixture": fixture] as Object
        return result
    }

    /// The fixed pins must remain empty and the lands must remain full. Both
    /// checks reference assembled coordinates and work even after topology edits.
    static func checkFixture(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> (Object, [String]) {
        let id: CADID = try args.required("body")
        guard let body = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("The fixture needs its original body. Check the body ID and current configuration.")
        }
        let pin: Double = try args.required("pinDiameterMM")
        let inside: Double = try args.required("landInsideDiameterMM")
        let width: Double = try args.required("landWidthMM")
        let relief: Double = try args.optional("entryReliefMM") ?? 0
        let pins = try args.array("pins")
        guard (1...64).contains(pins.count), pin > 0, inside >= pin, width > 0, relief >= 0,
              (inside + 2 * width).isFinite else {
            throw MCPFailure("Supply 1–64 pins, positive diameters and land width, a land inside diameter at least as large as the pin, and nonnegative entry relief.")
        }
        var failures: [Object] = [], problems: [String] = []
        var minimum = Double.infinity
        for (i, value) in pins.enumerated() {
            try source.validate()
            guard let record = value as? Object else { throw MCPFailure("Supply startMM and endMM for each pin.") }
            let input = Arguments(values: record)
            let start: SIMD3<Double> = try input.required("startMM")
            let end: SIMD3<Double> = try input.required("endMM")
            let length = simd_distance(start, end)
            guard length.isFinite, length - relief > 1e-6 else {
                throw MCPFailure("Pin \(i + 1) needs positive length beyond the entrance relief.")
            }
            let axis = (end - start) / length
            let reference = abs(axis.x) < 0.8 ? SIMD3(1.0, 0, 0) : SIMD3(0.0, 1, 0)
            let u = simd_normalize(simd_cross(reference, axis))
            let frame = SketchFrame(origin: start, xDirection: u, yDirection: simd_cross(axis, u))
            func tool(_ diameters: [Double], from offset: Double) async throws -> Solid {
                let draft = SketchDraft(entities: diameters.map { SketchEntity(.circle(center: .zero, radius: $0 / 2)) })
                let tools = try await geometry.extrude(draft, frame: frame, start: offset, distance: length - offset)
                guard tools.count == 1, let tool = tools.first else { throw MCPFailure("Cannot build the fixture gauge.") }
                return tool.solid
            }
            let cylinder = try await tool([pin], from: 0)
            let land = try await tool([inside + 2 * width, inside], from: relief)
            let gap = try await geometry.clearance(between: cylinder, and: body.scene.solid, includeOverlapMesh: false)
            let missing = try await geometry.materialDifference(land, minus: body.scene.solid, includeMesh: false)
            minimum = min(minimum, gap.distance)
            guard gap.overlapVolume > 0 || missing.properties != nil else { continue }
            var row = record
            row["pin"] = i + 1
            row["overlapMM3"] = gap.overlapVolume
            row["missingLandMM3"] = missing.volume
            failures.append(row)
            if failures.count <= 3 {
                var cause = [String]()
                if gap.overlapVolume > 0 { cause.append("\(StudySheet.number(gap.overlapVolume)) mm³ obstructed") }
                if missing.properties != nil { cause.append("\(StudySheet.number(missing.volume)) mm³ missing from the land") }
                problems.append("Pin \(i + 1) — \(cause.joined(separator: ", ")).")
            }
        }
        try source.validate()
        if failures.count > 3 { problems.append("\(failures.count - 3) other pins failed.") }
        let report: Object = ["body": id.description, "pinCount": pins.count, "minimumGapMM": minimum,
                              "failedCount": failures.count, "failures": failures]
        return (["fixture": report, "problems": problems], problems)
    }
}
