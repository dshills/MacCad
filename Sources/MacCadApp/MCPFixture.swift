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
    static func checkFixture(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                             inspect: ((PinDetail) -> Void)? = nil) async throws -> (Object, [String]) {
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
            let gap = try await geometry.clearance(between: cylinder, and: body.scene.solid, includeOverlapMesh: inspect != nil)
            let missing = try await geometry.materialDifference(land, minus: body.scene.solid, includeMesh: inspect != nil)
            inspect?(PinDetail(cylinder: cylinder, land: land, pin: pin, inside: inside, width: width,
                               axis: axis, transverse: u, gap: gap, missing: missing))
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

    static var inspectFixtureTool: Tool {
        tool("inspect_fixture", "Inspect one 1-based pin in a fixture returned by capture_fixture. Give the fixture object from its requirement. Shows the nominal pin and surrounding land alongside any obstructing or missing solid volumes. Accepts fixtureInspection fields from verify_design and optional configuration, tolerance variation, study or ready plan. No edits.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "configurationID": string, "variation": variationSchema, "fixture": fixtureSchema, "pin": integer],
             requiring: ["revision", "fixture", "pin"], readOnly: true)
    }

    func inspectFixture(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let source = try await variedInspection(args, in: doc)
        let fixture = Arguments(values: try args.object("fixture"))
        let index: Int = try args.required("pin")
        let pins = try fixture.array("pins")
        guard index > 0, index <= pins.count else { throw MCPFailure("Choose a pin in this fixture starting at 1.") }
        var request = fixture.values
        request["pins"] = [pins[index - 1]]
        var detail: PinDetail?
        let (_, problems) = try await Self.checkFixture(.init(values: request), source: source, geometry: doc.geometry) {
            detail = $0
        }
        guard let detail else { throw MCPFailure("This pin could not be measured.") }
        var result = source.details
        result["body"] = request["body"]
        result["pin"] = index
        result["passed"] = problems.isEmpty
        result["gapMM"] = detail.gap.distance
        result["overlapMM3"] = detail.gap.overlapVolume
        result["missingLandMM3"] = detail.missing.volume
        result["position"] = pins[index - 1]
        do {
            let png = try await detail.sheet(index: index, geometry: doc.geometry)
            try source.validate()
            result["imageKind"] = "fixture"
            return (result, [png])
        } catch is CancellationError { throw CancellationError() }
        catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
    }

    struct PinDetail {
        let cylinder, land: Solid
        let pin, inside, width: Double
        let axis, transverse: SIMD3<Double>
        let gap: BodyClearance
        let missing: MaterialDifference

        @MainActor func sheet(index: Int, geometry: GeometryService) async throws -> Data {
            let side = simd_normalize(transverse + simd_cross(axis, transverse))
            let eye = simd_normalize(side - axis * 0.68)
            var camera = Camera()
            camera.angles = SIMD2(Float(atan2(eye.y, eye.x)), Float(asin(eye.z)))
            let pinMesh = try await geometry.scene(for: cylinder).mesh
            let landMesh = try await geometry.scene(for: land).mesh
            let n = StudySheet.number
            var panels: [StudySheet.Panel] = [
                .init(bodies: [.init(mesh: pinMesh, preset: .brass)], label: "Pin \(index)    /    Keep clear",
                      dimensions: "Ø \(n(pin)) mm", measurement: "\(n(gap.distance)) mm gap", flagged: false),
                .init(bodies: [.init(mesh: landMesh, preset: .anodizedBlue)], label: "Required land",
                      dimensions: "Ø \(n(inside)) to Ø \(n(inside + 2 * width)) mm", measurement: "Keep solid", flagged: false)
            ]
            if gap.overlapVolume > 0 {
                guard let mesh = gap.overlapMesh else { throw MCPFailure("The pin obstruction could not be meshed.") }
                panels.append(.init(bodies: [.init(mesh: mesh, preset: .anodizedRed)], label: "Obstruction",
                                    dimensions: "Material inside pin", measurement: "\(n(gap.overlapVolume)) mm³", flagged: true))
            }
            if missing.properties != nil {
                guard let mesh = missing.mesh else { throw MCPFailure("The missing land could not be meshed.") }
                panels.append(.init(bodies: [.init(mesh: mesh, preset: .copper)], label: "Missing stock",
                                    dimensions: "Material missing from land", measurement: "\(n(missing.volume)) mm³", flagged: true))
            }
            return try await StudySheet.render(panels, view: camera, preset: .gallery)
        }
    }
}
