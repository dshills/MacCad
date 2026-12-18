import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var fixtureSchema: Object {
        modelingObject(["body": string, "pins": array(uniformObject(["startMM", "endMM"], type: xyz), min: 1, max: 64),
                        "pinDiameterMM": number, "landInsideDiameterMM": number, "landWidthMM": number, "entryReliefMM": number],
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
        let recovered = try await verifiedPlate(args, in: doc), plate = recovered.plate
        guard (1...plate.holeGroups.count).contains(number) else { throw MCPFailure("Choose a hole group from recognize_plate.") }
        let group = plate.holeGroups[number - 1], drill = group.drill
        let z = drill.top ? plate.size.z : 0, depth = drill.blind ?? plate.size.z, end = z + (drill.top ? -depth : depth)
        var fixture = args.values.filter { ["body", "pinDiameterMM", "landInsideDiameterMM", "landWidthMM"].contains($0.key) }
        fixture["pins"] = group.cuts.map { c -> Object in
            ["startMM": vector(plate.pose.point(SIMD3(c.center.x, c.center.y, z))),
             "endMM": vector(plate.pose.point(SIMD3(c.center.x, c.center.y, end)))]
        }
        if let depth = drill.depth { fixture["entryReliefMM"] = depth }
        else if let angle = drill.angle, let diameter = drill.recess {
            fixture["entryReliefMM"] = (diameter - drill.diameter) / (2 * tan(angle * .pi / 360))
        }
        let (reading, problems) = try await Self.checkFixture(.init(values: fixture), source: recovered.source, geometry: doc.geometry)
        try recovered.source.validate()
        return reading.merging(["passed": problems.isEmpty, "revision": recovered.source.part.package.manifest.revision,
                                "requirement": ["name": name, "fixture": fixture] as Object]) { _, v in v }
    }

    /// The fixed pins must remain empty and the lands must remain full. Both
    /// checks reference assembled coordinates and work even after topology edits.
    static func checkFixture(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                             inspect: ((PinDetail) -> Void)? = nil) async throws -> (Object, [String]) {
        let id: CADID = try args.required("body")
        guard let body = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("The fixture needs its original body. Check the body ID and current configuration.")
        }
        let pin: Double = try args.required("pinDiameterMM"), inside: Double = try args.required("landInsideDiameterMM")
        let width: Double = try args.required("landWidthMM"), relief: Double = try args.optional("entryReliefMM") ?? 0
        let pins = try args.array("pins")
        guard (1...64).contains(pins.count), pin > 0, inside >= pin, width > 0, relief >= 0, (inside + 2 * width).isFinite else {
            throw MCPFailure("Supply 1–64 pins, positive diameters and land width, a land inside diameter at least as large as the pin, and nonnegative entry relief.")
        }
        var failures: [Object] = [], problems: [String] = [], minimum = Double.infinity
        for (i, value) in pins.enumerated() {
            try source.validate()
            guard let record = value as? Object else { throw MCPFailure("Supply startMM and endMM for each pin.") }
            let input = Arguments(values: record)
            let start: SIMD3<Double> = try input.required("startMM"), end: SIMD3<Double> = try input.required("endMM")
            let length = simd_distance(start, end)
            guard length.isFinite, length - relief > 1e-6 else {
                throw MCPFailure("Pin \(i + 1) needs positive length beyond the entrance relief.")
            }
            let axis = (end - start) / length
            let u = simd_normalize(simd_cross(abs(axis.x) < 0.8 ? SIMD3(1.0, 0, 0) : SIMD3(0.0, 1, 0), axis))
            let frame = SketchFrame(origin: start, xDirection: u, yDirection: simd_cross(axis, u))
            func tool(_ diameters: [Double], from offset: Double) async throws -> Solid {
                let tools = try await geometry.extrude(
                    SketchDraft(entities: diameters.map { SketchEntity(.circle(center: .zero, radius: $0 / 2)) }),
                    frame: frame, start: offset, distance: length - offset)
                guard tools.count == 1, let tool = tools.first else { throw MCPFailure("Cannot build the fixture gauge.") }
                return tool.solid
            }
            let cylinder = try await tool([pin], from: 0), land = try await tool([inside + 2 * width, inside], from: relief)
            let gap = try await geometry.clearance(between: cylinder, and: body.scene.solid, includeOverlapMesh: inspect != nil)
            let missing = try await geometry.materialDifference(land, minus: body.scene.solid, includeMesh: inspect != nil)
            inspect?(PinDetail(cylinder: cylinder, land: land, pin: pin, inside: inside, width: width,
                               axis: axis, transverse: u, gap: gap, missing: missing))
            minimum = min(minimum, gap.distance)
            guard gap.overlapVolume > 0 || missing.properties != nil else { continue }
            failures.append(record.merging(["pin": i + 1, "overlapMM3": gap.overlapVolume, "missingLandMM3": missing.volume]) { _, v in v })
            if failures.count <= 3 {
                let cause = (gap.overlapVolume > 0 ? ["\(StudySheet.number(gap.overlapVolume)) mm³ obstructed"] : [])
                    + (missing.properties != nil ? ["\(StudySheet.number(missing.volume)) mm³ missing from the land"] : [])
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
        let source = try await variedInspection(args, in: doc), fixture = try args.sub("fixture")
        let index: Int = try args.required("pin"), pins = try fixture.array("pins")
        guard (1...pins.count).contains(index) else { throw MCPFailure("Choose a pin in this fixture starting at 1.") }
        var request = fixture.values; request["pins"] = [pins[index - 1]]
        var detail: PinDetail?
        let (_, problems) = try await Self.checkFixture(.init(values: request), source: source, geometry: doc.geometry) { detail = $0 }
        guard let detail else { throw MCPFailure("This pin could not be measured.") }
        var result = source.details.merging(
            ["pin": index, "passed": problems.isEmpty, "gapMM": detail.gap.distance,
             "overlapMM3": detail.gap.overlapVolume, "missingLandMM3": detail.missing.volume, "position": pins[index - 1]]) { _, v in v }
        result["body"] = request["body"]
        do {
            let png = try await detail.sheet(index: index, geometry: doc.geometry)
            try source.validate(); result["imageKind"] = "fixture"; return (result, [png])
        } catch is CancellationError { throw CancellationError() }
        catch { try source.validate(); result["imageUnavailable"] = error.localizedDescription; return (result, []) }
    }

    struct PinDetail {
        let cylinder, land: Solid; let pin, inside, width: Double; let axis, transverse: SIMD3<Double>
        let gap: BodyClearance; let missing: MaterialDifference

        @MainActor func sheet(index: Int, geometry: GeometryService) async throws -> Data {
            let eye = simd_normalize(simd_normalize(transverse + simd_cross(axis, transverse)) - axis * 0.68)
            var camera = Camera(); camera.angles = SIMD2(Float(atan2(eye.y, eye.x)), Float(asin(eye.z)))
            let n = StudySheet.number
            func panel(_ mesh: DisplayMesh, _ preset: BodyAppearancePreset, _ label: String, _ dim: String, _ meas: String, flagged: Bool = false) -> StudySheet.Panel {
                .init(bodies: [.init(mesh: mesh, preset: preset)], label: label, dimensions: dim, measurement: meas, flagged: flagged)
            }
            var panels = [
                panel(try await geometry.scene(for: cylinder).mesh, .brass, "Pin \(index)    /    Keep clear", "Ø \(n(pin)) mm", "\(n(gap.distance)) mm gap"),
                panel(try await geometry.scene(for: land).mesh, .anodizedBlue, "Required land", "Ø \(n(inside)) to Ø \(n(inside + 2 * width)) mm", "Keep solid")
            ]
            if gap.overlapVolume > 0 {
                guard let mesh = gap.overlapMesh else { throw MCPFailure("The pin obstruction could not be meshed.") }
                panels.append(panel(mesh, .anodizedRed, "Obstruction", "Material inside pin", "\(n(gap.overlapVolume)) mm³", flagged: true))
            }
            if missing.properties != nil {
                guard let mesh = missing.mesh else { throw MCPFailure("The missing land could not be meshed.") }
                panels.append(panel(mesh, .copper, "Missing stock", "Material missing from land", "\(n(missing.volume)) mm³", flagged: true))
            }
            return try await StudySheet.render(panels, view: camera, preset: .gallery)
        }
    }
}
