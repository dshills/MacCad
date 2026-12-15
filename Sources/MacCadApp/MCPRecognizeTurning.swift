import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var recognizeTurningTool: Tool {
        tool("recognize_turning", "Recover a closed straight-sided axial profile from one turned solid, including imported STEP. Cylindrical lands, bores, shoulders, grooves and tapers only. Independently revolves and compares the solid in assembled coordinates. Segment ends are [station, diameter] in mm. Optional includeSteps returns a preview_plan recipe for a NEW EMPTY document, normalized to +X at zero. Each station has one coordinate. Equal outer lands share a diameter by default, separately from bores and corners. Set linkEqualLands false to size each cylindrical run independently. No document changes.",
             ["revision": integer, "body": string, "includeSteps": boolean, "linkEqualLands": boolean], requiring: ["revision", "body"], readOnly: true)
    }

    static var recoverTurningTool: Tool {
        tool("recover_turning", "Verify a straight-sided turning as in recognize_turning, then preview an editable copy normalized to +X in a NEW unsaved document. Leaves the source unchanged. Use the returned id as document for plan_status, apply_plan or cancel_plan. Equal outer lands share a diameter by default, separately from bores and corners. Set linkEqualLands false for independent cylindrical runs.",
             ["revision": integer, "body": string, "linkEqualLands": boolean], requiring: ["revision", "body"])
    }

    struct InspectedTurning {
        let source: InspectionSource
        let body: EvaluatedBody
        let turning: GeometryService.Turning

        func profile(linked: Bool) -> TurningProfile {
            TurningProfile(turning.points, linkEqualLands: linked)
        }
    }

    func inspectTurning(_ args: Arguments, in doc: SceneDocument) async throws -> InspectedTurning {
        let source = try await inspectionSource(args, in: doc)
        let id: CADID = try args.required("body")
        guard let body = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose one current solid from design_brief.")
        }
        let turning = try await doc.geometry.recognizeTurning(body.scene.solid)
        try source.validate()
        return InspectedTurning(source: source, body: body, turning: turning)
    }

    func openTurningPreview(_ inspected: InspectedTurning, linked: Bool, in doc: SceneDocument) throws -> Object {
        try inspected.source.validate()
        guard application.mcpWindows.contains(where: { $0.sceneDocument === doc }) else {
            throw MCPFailure("The source document closed during recovery.")
        }
        let profile = inspected.profile(linked: linked)
        let plan = try MacCadModelingPlan(label: "Recover Turning", objects: profile.steps)
        let window = try application.mcpNewWindow()
        let copy = window.sceneDocument
        do {
            try beginPlan(plan, in: copy, revision: copy.part.package.manifest.revision)
        } catch {
            window.window?.close()
            throw error
        }
        var receipt = planStatus(in: copy, compact: true)
        receipt["id"] = window.automationID
        receipt["sourceBody"] = inspected.body.id.description
        receipt["sourceRevision"] = inspected.source.part.package.manifest.revision
        receipt["volumeMM3"] = inspected.turning.volume
        receipt["segments"] = profile.points.count
        receipt["parameters"] = profile.stations.count + profile.diameters.count
        receipt["linkEqualLands"] = linked
        return receipt
    }

    func recoverTurning(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let linked = try args.optional("linkEqualLands") ?? true
        let inspected = try await inspectTurning(args, in: doc)
        return try openTurningPreview(inspected, linked: linked, in: doc)
    }

    func recognizeTurning(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let inspected = try await inspectTurning(args, in: doc)
        let turning = inspected.turning
        let profile = try inspected.profile(linked: args.optional("linkEqualLands") ?? true)
        var report = inspected.source.details
        report["body"] = inspected.body.id.description
        report["originMM"] = vector(turning.frame.origin)
        report["axis"] = vector(turning.frame.xDirection)
        report["volumeMM3"] = turning.volume
        report["verified"] = true
        report["stationsMM"] = profile.stations
        report["diametersMM"] = profile.diameters
        report["segments"] = profile.segments
        if try args.optional("includeSteps") == true {
            report["destination"] = "newEmptyDocument"
            report["steps"] = profile.steps
        }
        return report
    }
}

/// Place the leftmost outside corner first, then follow the exterior to
/// the right. A return along positive radius describes the internal bore.
struct TurningProfile {
    typealias Object = MacCadMCP.Object
    let points: [Point2]
    let stations: [String: Double]
    let diameters: [String: Double]
    private let xNames: [Double: String]
    private let dNames: [String?]

    init(_ vertices: [Point2], linkEqualLands: Bool = true) {
        var loop = vertices
        var area = 0.0
        for i in vertices.indices {
            let a = vertices[i], b = vertices[(i + 1) % vertices.count]
            area += a.x * b.y - a.y * b.x
        }
        if area > 0 { loop.reverse() }
        let start = loop.indices.min { (loop[$0].x, -loop[$0].y) < (loop[$1].x, -loop[$1].y) } ?? 0
        points = Array(loop.dropFirst(start)) + Array(loop.prefix(start))
        let xs = Set(vertices.map(\.x)).filter { $0 > 0 }.sorted()
        xNames = Dictionary(uniqueKeysWithValues: xs.enumerated().map { ($1, "station_\($0 + 1)") })
        stations = Dictionary(uniqueKeysWithValues: xNames.map { ($1, $0) })

        // Never infer a relationship between a chamfer tip and a bearing
        // seat from size alone. Each connected cylindrical run has one
        // driver, optionally shared with other lands on the same side.
        var drivers = [String?](repeating: nil, count: points.count)
        var dimensions = [String: Double](), counts = [String: Int]()
        var shared = [String: [Double: String]]()
        for i in points.indices where drivers[i] == nil && points[i].y > 0 {
            let radius = points[i].y
            var start = i
            for _ in points.indices {
                let previous = (start + points.count - 1) % points.count
                if points[previous].y != radius { break }
                start = previous
            }
            var run = [start]
            while run.count < points.count, let tail = run.last {
                let next = (tail + 1) % points.count
                guard points[next].y == radius else { break }
                run.append(next)
            }
            let kind = run.count == 1 ? "corner" : points[start].x < points[run[1]].x ? "land" : "bore"
            let name: String
            if let prior = shared[kind]?[radius] {
                name = prior
            } else {
                counts[kind, default: 0] += 1
                name = "\(kind)_diameter_\(counts[kind] ?? 1)"
                dimensions[name] = radius * 2
                if linkEqualLands && kind != "corner" { shared[kind, default: [:]][radius] = name }
            }
            for j in run { drivers[j] = name }
        }
        dNames = drivers
        diameters = dimensions
    }

    struct Dimension: Identifiable {
        let id: String
        let value: Double
        let indices: [Int]
        var isStation: Bool { id.hasPrefix("station_") }
        var title: String {
            let number = id.split(separator: "_").last ?? ""
            let kind = isStation ? "Station" : id.hasPrefix("land") ? "Outer land" : id.hasPrefix("bore") ? "Bore" : "Corner"
            return "\(kind) \(number)"
        }
    }

    /// Index the vertices directly, so changing the linkage can keep the
    /// same physical location selected even when the parameters renumber.
    func dimensions(stationsOnly: Bool) -> [Dimension] {
        let names = stationsOnly ? points.map { xNames[$0.x] } : dNames
        let values = stationsOnly ? stations : diameters
        var groups = [String: [Int]]()
        for (i, name) in names.enumerated() {
            if let name { groups[name, default: []].append(i) }
        }
        return values.map { Dimension(id: $0.key, value: $0.value, indices: groups[$0.key] ?? []) }
            .sorted { a, b in
                if stationsOnly { return a.value < b.value }
                return a.indices[0] < b.indices[0]
            }
    }

    var segments: [Object] {
        points.indices.map { i in
            let p = points[i], q = points[(i + 1) % points.count]
            let kind: String
            if p.x == q.x { kind = "shoulder" }
            else if p.y == 0 && q.y == 0 { kind = "axis" }
            else if p.x < q.x { kind = p.y == q.y ? "land" : "outerTaper" }
            else { kind = p.y == q.y ? "bore" : "innerTaper" }
            var row: Object = ["kind": kind, "fromMM": [p.x, p.y * 2], "toMM": [q.x, q.y * 2]]
            row["fromDiameter"] = dNames[i]
            row["toDiameter"] = dNames[(i + 1) % points.count]
            row["fromStation"] = xNames[p.x]
            row["toStation"] = xNames[q.x]
            return row
        }
    }

    /// Generate ordinary MCP steps so clients can inspect and modify every
    /// constraint before asking MacCad to build the new part.
    var steps: [Object] {
        var parameters = [Object]()
        for group in [stations, diameters] {
            for (name, value) in group.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
                parameters.append(["name": name, "kind": "length", "formula": ["text": "\(value) mm", "lengthUnit": "mm"]])
            }
        }
        var entities = [Object](), constraints = [Object]()
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let current = "edge\(i)", prior = "edge\((i + points.count - 1) % points.count)"
            entities.append(["id": current, "type": "line", "start": [a.x, a.y], "end": [b.x, b.y]])
            let vertex = ["entity": current, "role": "start"]
            var anchor: Object = ["id": "anchor\(i)", "type": "fixPoint", "references": [vertex]]
            anchor["xFormula"] = xNames[a.x]
            anchor["yFormula"] = dNames[i].map { $0 + " / 2" }
            constraints.append(anchor)
            constraints.append(["id": "join\(i)", "type": "coincident",
                                "references": [["entity": prior, "role": "end"], vertex]])
        }
        let sketch: Object = ["plane": "XZ", "name": "Recovered profile", "entities": entities, "constraints": constraints]
        let turn: Object = ["sketch": "$profile", "axis": ["type": "sketchX"], "angleDegrees": 360]
        return [
            ["command": "maccad_set_parameters", "arguments": ["parameters": parameters]],
            ["command": "maccad_create_sketch_geometry", "as": "profile", "arguments": sketch],
            ["command": "maccad_revolve", "as": "turn", "arguments": turn],
            ["command": "maccad_set_body", "arguments": ["body": "$turn.bodyID", "name": "Recovered turning", "appearance": "turnedSteel"]]
        ]
    }
}

extension MacCadMCP {
    static var exportTurningTool: Tool {
        tool("export_turning", "Save an interactive axial section of a verified turning in one offline HTML file. Select recovered dimensions, try a value, see all linked features and copy an edit request. Browser changes are illustrative. Recheck the recovered part in a MacCad preview. Optionally start at a focusParameter from recognize_turning.",
             ["revision": integer, "body": string, "linkEqualLands": boolean, "focusParameter": string,
              "title": string, "path": string, "overwrite": boolean], requiring: ["revision", "body", "path"])
    }

    func exportTurning(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let url = try args.path(extensions: ["html"])
        let overwrite = try args.optional("overwrite") ?? false
        let view = doc.camera
        let linked: Bool = try args.optional("linkEqualLands") ?? true
        let inspected = try await inspectTurning(args, in: doc)
        let source = inspected.source, body = inspected.body, turning = inspected.turning
        let id = body.id, part = source.part
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let title = try args.optional("title") ?? records[id]?.name ?? "Recovered turning"
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 240 else {
            throw MCPFailure("Use a nonempty title up to 240 UTF-8 bytes.")
        }
        let profile = inspected.profile(linked: linked)
        let focus: String? = try args.optional("focusParameter")
        if let focus, profile.stations[focus] == nil && profile.diameters[focus] == nil {
            throw MCPFailure("Choose a station or diameter from recognize_turning with the same linkEqualLands setting.")
        }
        let frame = ViewportPNG.comparisonBodies([body], records)
        var summary: Object = ["title": title, "revision": part.package.manifest.revision, "volumeMM3": turning.volume,
                               "linkEqualLands": linked, "stations": profile.stations, "diameters": profile.diameters,
                               "segments": profile.segments]
        summary["focus"] = focus
        try await withModelExportTicket(in: window) { ticket in
            let html = try await StudySheet.offlineReport("TurningExplorer", frames: [frame], entries: [[:]],
                                                         summary: summary, view: view, preset: .gallery)
            try source.validate()
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                try html.write(to: staged)
            }
        }
        return ["path": url.path, "body": id.description, "revision": part.package.manifest.revision,
                "segments": turning.points.count, "parameters": profile.stations.count + profile.diameters.count]
    }
}
