import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var machineInput: Object {
        let keys = ["swingMM","betweenCentersMM","stockDiameterMM","stockLengthMM","toolWidthMM","barDiameterMM","reachMM"]
        return modelingObject(Dictionary(uniqueKeysWithValues: keys.map { ($0,number) }), requiring:keys)
    }

    static var readingInput: Object {
        let item = modelingObject(["dimension":string,"actualMM":number,"lowerMM":number,"upperMM":number],
                                  requiring:["dimension","actualMM","lowerMM","upperMM"])
        return ["type":"array","items":item,"maxItems":256]
    }

    private func setupReport(_ args: Arguments, profile: TurningProfile, volume: Double) throws -> Any? {
        guard args.values["costing"] != nil || args.values["machine"] != nil || args.values["readings"] != nil else { return nil }
        let machine: TurningSetup.Tooling = try args.optional("machine") ?? TurningSetup.sample(profile)
        let readings: [TurningSetup.Reading] = try args.optional("readings") ?? []
        return try json(TurningSetup.plan(profile,volume:volume,tooling:machine,readings:readings).quoted(args.optional("costing") ?? .init()))
    }

    static var recognizeTurningTool: Tool {
        tool("recognize_turning", "Recover a closed straight-sided axial profile from one turned solid, including imported STEP. Cylindrical lands, bores, shoulders, grooves and tapers only. Independently revolves and compares the solid in assembled coordinates. Segment ends are [station, diameter] in mm. Optional includeSteps returns a preview_plan recipe for a NEW EMPTY document, normalized to +X at zero. Each station has one coordinate. Equal outer lands share a diameter by default, separately from bores and corners. Set linkEqualLands false to size each cylindrical run independently. Pass machine or readings for a round-stock and reach screen with inspection results. Reading limits are signed offsets from nominal in mm. Pass readings:[] for tooling suggestions and batch cost. Supply costing to override all illustrative rates in a single currency. No document changes.",
             ["revision": integer, "body": string, "costing":costingInput,"machine":machineInput, "readings":readingInput, "includeSteps": boolean, "linkEqualLands": boolean], requiring: ["revision", "body"], readOnly: true)
    }

    static var recoverTurningTool: Tool {
        let sample = modelingObject(["document": string, "revision": integer, "body": string,
                                     "name": string, "reverseAxis": boolean], requiring: ["document", "revision", "body", "name"])
        let variants: Object = ["type": "array", "items": sample, "minItems": 1, "maxItems": 4]
        return tool("recover_turning", "Verify a straight-sided turning and preview an editable copy along +X in a NEW unsaved document. Use returned id as document for plan_status, apply_plan or cancel_plan. Optionally add 1–4 matching turnings as variants to recover a family of Product Configurations. Give each a distinct name, document, revision and body. The first size is baseName (default Original). reverseAxis mirrors a variant end for end. Equal outer lands or bores share a driver only if equal in every sample. Set linkEqualLands false for independent runs. Set inferOffsets true with variants to derive fixed offsets for adjacent moving stations and taper tips, reported as inferredFormulas. No source edits.",
                    ["revision": integer, "body": string, "linkEqualLands": boolean, "baseName": string, "variants": variants, "inferOffsets": boolean],
                    requiring: ["revision", "body"])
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

    func openRecipePreview(_ plan: MacCadModelingPlan, from doc: SceneDocument, check: RecipeCheck? = nil) throws -> Object {
        guard application.mcpWindows.contains(where: { $0.sceneDocument === doc }) else {
            throw MCPFailure("The source document closed during recovery.")
        }
        let window = try application.mcpNewWindow()
        let copy = window.sceneDocument
        do {
            try beginPlan(plan, in: copy, revision: copy.part.package.manifest.revision, check: check)
        } catch {
            window.window?.close()
            throw error
        }
        var receipt = planStatus(in: copy, compact: true)
        receipt["id"] = window.automationID
        return receipt
    }

    func openTurningPreview(_ inspected: InspectedTurning, linked: Bool, in doc: SceneDocument,
                            family: TurningProfile.Family? = nil) throws -> Object {
        try inspected.source.validate()
        let profile = family?.base ?? inspected.profile(linked: linked)
        let plan = try MacCadModelingPlan(label: family == nil ? "Recover Turning" : "Recover Turning Family",
                                         objects: family?.steps ?? profile.steps)
        var receipt = try openRecipePreview(plan, from: doc)
        receipt["sourceBody"] = inspected.body.id.description
        receipt["sourceRevision"] = inspected.source.part.package.manifest.revision
        receipt["volumeMM3"] = inspected.turning.volume
        receipt["segments"] = profile.points.count
        receipt["parameters"] = profile.stations.count + profile.diameters.count
        receipt["linkEqualLands"] = linked
        receipt["configurations"] = family?.configurations
        receipt["splitDiameters"] = family?.splitDiameters
        receipt["inferredFormulas"] = family?.inferredFormulas
        return receipt
    }

    func recoverTurning(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let linked = try args.optional("linkEqualLands") ?? true
        let baseName: String? = try args.optional("baseName")
        let infer = try args.optional("inferOffsets") ?? false
        guard (baseName == nil && !infer) || args.values["variants"] != nil else {
            throw MCPFailure("Use baseName and inferOffsets with variants.")
        }
        let inspected = try await inspectTurning(args, in: doc)
        guard args.values["variants"] != nil else { return try openTurningPreview(inspected, linked: linked, in: doc) }
        let variants = try args.array("variants")
        guard (1...4).contains(variants.count) else { throw MCPFailure("Choose 1–4 variants.") }
        var samples = [(String, [Point2])]()
        var sources = [(DocumentWindow, InspectionSource)]()
        for input in variants {
            guard let object = input as? Object else { throw MCPFailure("Supply a document, revision, body and name for each variant.") }
            let request = Arguments(values: object)
            let handle: String = try request.required("document")
            let name: String = try request.required("name")
            guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else {
                throw MCPFailure("Choose an open document for \(name).")
            }
            let sample = try await inspectTurning(request, in: window.sceneDocument)
            sources.append((window, sample.source))
            var points = sample.turning.points
            if try request.optional("reverseAxis") == true, let length = points.map(\.x).max() {
                points = points.map { Point2(((length - $0.x) * 1e9).rounded() / 1e9, $0.y) }
            }
            samples.append((name, points))
        }
        for (window, source) in sources {
            try source.validate()
            guard application.mcpWindows.contains(where: { $0 === window }) else {
                throw MCPFailure("A variant document closed during recovery.")
            }
        }
        let family = try TurningProfile.Family(inspected.turning.points, name: baseName ?? "Original",
                                               variants: samples, linked: linked, inferOffsets: infer)
        return try openTurningPreview(inspected, linked: linked, in: doc, family: family)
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
        report["shop"] = try setupReport(args,profile:profile,volume:turning.volume)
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
        self.init(vertices, linkEqualLands: linkEqualLands, matching: [])
    }

    private init(_ vertices: [Point2], linkEqualLands: Bool, matching: [[Point2]]) {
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
        var shared = [String: [[Double]: String]]()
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
            let signature = [radius] + matching.map { $0[i].y }
            if let prior = shared[kind]?[signature] {
                name = prior
            } else {
                counts[kind, default: 0] += 1
                name = "\(kind)_diameter_\(counts[kind] ?? 1)"
                dimensions[name] = radius * 2
                if linkEqualLands && kind != "corner" { shared[kind, default: [:]][signature] = name }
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

    private static func parametersStep(_ values: [String: Double], formulas: [String: String] = [:]) -> Object {
        let parameters = values.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.map { name, mm -> Object in
            return ["name": name, "kind": "length", "formula": ["text": formulas[name] ?? "\(mm) mm", "lengthUnit": "mm"]]
        }
        return ["command": "maccad_set_parameters", "arguments": ["parameters": parameters]]
    }

    /// Generate ordinary MCP steps so clients can inspect and modify every
    /// constraint before asking MacCad to build the new part.
    var steps: [Object] {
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
            Self.parametersStep(stations.merging(diameters) { a, _ in a }),
            ["command": "maccad_create_sketch_geometry", "as": "profile", "arguments": sketch],
            ["command": "maccad_revolve", "as": "turn", "arguments": turn],
            ["command": "maccad_set_body", "arguments": ["body": "$turn.bodyID", "name": "Recovered turning", "appearance": "turnedSteel"]]
        ]
    }
}

extension MacCadMCP {
    static var exportTurningTool: Tool {
        tool("export_turning", "Save an interactive axial section of a verified turning in one offline HTML file. Select recovered dimensions, try a value, see all linked features and copy an edit request. Browser changes are illustrative. Recheck the recovered part in a MacCad preview. Optionally start at a focusParameter from recognize_turning. Pass machine or readings as in recognize_turning for a printable setup sheet. Set setupOnly:true to export a dedicated animated stock removal and inspection sheet instead.",
             ["revision": integer, "body": string, "costing":costingInput,"machine":machineInput, "readings":readingInput, "setupOnly":boolean, "linkEqualLands": boolean, "focusParameter": string,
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
        if try args.optional("setupOnly") == true {
            let report = try TurningSetup.plan(profile,volume:turning.volume,
                tooling:args.optional("machine") ?? TurningSetup.sample(profile),readings:args.optional("readings") ?? []).quoted(args.optional("costing") ?? .init())
            let data = try ShopSheet.encode(report,title:title,reference:"\(id.description) · Rev \(part.package.manifest.revision)")
            try await withModelExportTicket(in:window) { ticket in
                try source.validate()
                try await STEPDestination.write(to:url,replacingExisting:overwrite,beforeReplacement:{ try ticket.validate() }) { staged in
                    try data.write(to:staged)
                }
            }
            return ["path":url.path,"body":id.description,"revision":part.package.manifest.revision,"shop":try json(report)]
        }
        let frame = ViewportPNG.comparisonBodies([body], records)
        var summary: Object = ["title": title, "revision": part.package.manifest.revision, "volumeMM3": turning.volume,
                               "linkEqualLands": linked, "stations": profile.stations, "diameters": profile.diameters,
                               "segments": profile.segments]
        summary["focus"] = focus
        summary["shop"] = try setupReport(args,profile:profile,volume:turning.volume)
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

extension TurningProfile {
    /// Infer only distances demonstrated by motion across samples. Equal
    /// values in a static region are not evidence for a moving group.
    func inferredOffsets(_ samples: [[String: Double]]) -> [String: String] {
        guard let original = samples.first, samples.count >= 2 else { return [:] }
        var formulas = [String: String]()
        func moving(_ name: String) -> Bool {
            samples.dropFirst().contains { $0[name] != original[name] }
        }
        func offset(_ name: String, from driver: String) -> Double? {
            guard let a = original[name], let b = original[driver], moving(driver) else { return nil }
            let delta = ((a - b) * 1e9).rounded() / 1e9
            guard delta != 0, samples.allSatisfy({ row in
                guard let x = row[name], let y = row[driver] else { return false }
                return abs((x - y) - delta) < 5e-10
            }) else { return nil }
            return delta
        }
        func bind(_ name: String, to driver: String, offset: Double) {
            let number = abs(offset).formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
                .grouping(.never).precision(.fractionLength(0...9)))
            formulas[name] = "\(driver) \(offset < 0 ? "-" : "+") \(number) mm"
        }

        // Walk left from each moving right edge. Stop at the first
        // different motion, even if a more distant station moves in sync.
        var anchor: String?
        for station in dimensions(stationsOnly: true).reversed() {
            if let driver = anchor, let delta = offset(station.id, from: driver) {
                bind(station.id, to: driver, offset: delta)
            } else {
                anchor = moving(station.id) ? station.id : nil
            }
        }

        // An endpoint of a taper can follow its adjacent cylindrical run.
        // Avoid tying it to a different surface across a vertical shoulder.
        for i in points.indices {
            guard let name = dNames[i], name.hasPrefix("corner_") else { continue }
            let before = (i + points.count - 1) % points.count, after = (i + 1) % points.count
            let options = [before, after].compactMap { j -> (String, Double)? in
                let dx = j == before ? points[i].x - points[j].x : points[j].x - points[i].x
                guard dx != 0, let driver = dNames[j], driver.hasPrefix(dx > 0 ? "land_" : "bore_"),
                      let delta = offset(name, from: driver) else { return nil }
                return (driver, delta)
            }
            if options.count == 1 { bind(name, to: options[0].0, offset: options[0].1) }
        }
        return formulas
    }

    struct Family {
        let base: TurningProfile
        let steps: [Object]
        let configurations: [Object]
        let splitDiameters: [String: [String]]
        let inferredFormulas: [String: String]

        /// Match topology before using any measurements from another part.
        /// The ordered profile supplies a common vertex index for each run.
        init(_ original: [Point2], name: String, variants: [(String, [Point2])], linked: Bool, inferOffsets: Bool = false) throws {
            let single = TurningProfile(original, linkEqualLands: linked)
            let reference = single.points
            let names = [name] + variants.map(\.0)
            guard (1...4).contains(variants.count), names.allSatisfy({
                (1...ModelConfiguration.maximumNameLength).contains($0.unicodeScalars.count)
                    && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            }), Set(names.map { $0.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }).count == names.count else {
                throw MCPFailure("Give the original and each of 1–4 variants a distinct configuration name of 1–80 characters.")
            }
            func stationRanks(_ points: [Point2]) -> [Int] {
                let xs = Set(points.map(\.x)).sorted()
                return points.map { xs.firstIndex(of: $0.x) ?? -1 }
            }
            let ranks = stationRanks(reference)
            let aligned = try variants.map { label, points in
                let other = TurningProfile(points).points
                guard other.count == reference.count, stationRanks(other) == ranks else {
                    throw MCPFailure("\(label) has a different section or station order. Check the solid and the direction of its axis.")
                }
                for i in reference.indices {
                    let j = (i + 1) % reference.count
                    let dy = reference[j].y - reference[i].y, delta = other[j].y - other[i].y
                    guard (reference[i].y == 0) == (other[i].y == 0), (dy > 0) == (delta > 0), (dy < 0) == (delta < 0) else {
                        throw MCPFailure("\(label) changes the type or slope direction of edge \(i + 1). Choose matching lands, bores and tapers.")
                    }
                }
                return other
            }
            let profile = TurningProfile(reference, linkEqualLands: linked, matching: aligned)
            base = profile
            var groups = [String: [String]]()
            for i in reference.indices {
                if let before = single.dNames[i], let after = profile.dNames[i], groups[before]?.contains(after) != true {
                    groups[before, default: []].append(after)
                }
            }
            splitDiameters = groups.filter { $0.value.count > 1 }

            // Each configuration is rebuilt by the native modeling plan and
            // captured with the same parameter identities. Finish at the base.
            let originalValues = profile.stations.merging(profile.diameters) { a, _ in a }
            var seen = [[String: Double]](), configs = [Object]()
            for (label, points) in zip(names, [reference] + aligned) {
                var values = [String: Double]()
                for i in points.indices {
                    if let x = profile.xNames[reference[i].x] { values[x] = points[i].x }
                    if let d = profile.dNames[i] { values[d] = points[i].y * 2 }
                }
                guard !seen.contains(values) else {
                    throw MCPFailure("\(label) repeats a shape already in the family. Choose distinct sizes.")
                }
                seen.append(values)
                configs.append(["name": label, "changesMM": values.filter { originalValues[$0.key] != $0.value }])
            }
            let formulas = inferOffsets ? profile.inferredOffsets(seen) : [:]
            inferredFormulas = formulas
            var steps = profile.steps
            let initial = TurningProfile.parametersStep(originalValues, formulas: formulas)
            steps[0] = initial
            for (index, label) in names.enumerated() {
                if index != 0 { steps.append(TurningProfile.parametersStep(seen[index], formulas: formulas)) }
                steps.append(["command": "maccad_capture_configuration", "arguments": ["name": ["$literal": label]]])
            }
            steps.append(initial)
            self.steps = steps
            configurations = configs
        }
    }
}

/// Axial reach screening for a straight boring bar and a rectangular OD insert.
/// All positions use the recovered profile datum, independent of assembly pose.
struct TurningSetup {
    struct Tooling: Codable {
        var swingMM, betweenCentersMM, stockDiameterMM, stockLengthMM: Double
        var toolWidthMM, barDiameterMM, reachMM: Double
        var valid: Bool {
            [swingMM,betweenCentersMM,stockDiameterMM,stockLengthMM,toolWidthMM,barDiameterMM,reachMM]
                .allSatisfy { $0.isFinite && (0.001...1e6).contains($0) }
        }
    }

    struct Reading: Codable {
        let dimension: String
        let actualMM, lowerMM, upperMM: Double
    }

    struct Operation: Codable, Identifiable {
        let id: Int
        let operation: String
        let startMM, endMM, firstDiameterMM, lastDiameterMM: Double
        let side: String
        let issue: String?
    }

    struct Inspection: Codable {
        let reading: Reading
        let nominalMM, deviationMM: Double
        let passed: Bool
    }

    struct Report: Codable {
        var estimate: ShopEstimate?
        let machine: Tooling
        let stockVolumeMM3, removalMM3: Double
        let warnings: [String]
        let operations: [Operation]
        var dimensions: [String:Double] = [:]
        let inspection: [Inspection]
        let scope: String
    }

    static func sample(_ profile: TurningProfile) -> Tooling {
        let diameter = ceil((profile.points.map(\.y).max() ?? 0)*2 + 2)
        let length = ceil((profile.points.map(\.x).max() ?? 0) + 4)
        return .init(swingMM:250,betweenCentersMM:500,stockDiameterMM:diameter,stockLengthMM:length,
                     toolWidthMM:3,barDiameterMM:12,reachMM:80)
    }

    static func plan(_ profile: TurningProfile, volume: Double, tooling t: Tooling,
                     readings: [Reading] = []) throws -> Report {
        let points = profile.points
        guard t.valid, let length = points.map(\.x).max(), let radius = points.map(\.y).max(),
              volume > 0, volume.isFinite, t.stockDiameterMM >= radius*2 - 1e-7,
              t.stockLengthMM >= length - 1e-7 else {
            throw MCPFailure("Use positive machine and tool dimensions and a round blank enclosing the entire profile.")
        }
        let stock = Double.pi/4 * t.stockDiameterMM * t.stockDiameterMM * t.stockLengthMM
        var warnings = [String]()
        if t.stockDiameterMM > t.swingMM { warnings.append("Stock exceeds machine swing.") }
        if t.stockLengthMM > t.betweenCentersMM { warnings.append("Stock exceeds the distance between centers.") }
        var operations = [Operation]()
        let bore = points.indices.filter { points[$0].x > points[($0+1)%points.count].x }
        for i in points.indices {
            let p = points[i], q = points[(i+1)%points.count]
            guard p.x != q.x, p.y != 0 || q.y != 0 else { continue }
            let outer = p.x < q.x
            let a = outer ? p : q, b = outer ? q : p
            let shoulder = points[(i+points.count-1)%points.count].y > p.y &&
                points[(i+2)%points.count].y > q.y
            let groove = outer && shoulder && p.y == q.y
            let kind = groove ? "Groove" : (outer ? "Turn" : "Bore") + (p.y == q.y ? " land" : " taper")
            var issue: String?
            var left = b.x <= t.reachMM, right = length-a.x <= t.reachMM
            if !outer {
                for index in bore {
                    let start = points[index], end = points[(index+1)%points.count]
                    if min(start.y,end.y)*2 <= t.barDiameterMM {
                        if end.x < b.x { left = false }
                        if start.x > a.x { right = false }
                    }
                }
                if !left && !right { issue = "Check bar diameter, approach and depth" }
            } else if groove && b.x-a.x < t.toolWidthMM {
                issue = "Insert wider than groove"
            } else if !left && !right {
                issue = "Split the cut or review reach"
            }
            let side = !left && !right ? "Review" : (left && (!right || b.x <= length-a.x) ? "Left" : "Right")
            let op = Operation(id:i+1,operation:kind,startMM:a.x,endMM:b.x,firstDiameterMM:a.y*2,
                               lastDiameterMM:b.y*2,side:side,issue:issue)
            operations.append(op)
            if let issue { warnings.append("Edge \(i+1) · " + issue) }
        }
        let dimensions = profile.diameters.merging(profile.stations) { value, _ in value }
        let inspection = try inspect(readings, dimensions: dimensions)
        return Report(machine:t,stockVolumeMM3:stock,removalMM3:max(0,stock-volume),warnings:warnings,
                      operations:operations,dimensions:dimensions,inspection:inspection,
                      scope:"Round stock and axial reach only. Review facing, chuck grip, holder collisions, tool clearance and setups separately. No machine code.")
    }
    static func inspect(_ readings: [Reading], dimensions: [String:Double]) throws -> [Inspection] {
        guard readings.count <= 256 else { throw MCPFailure("Use up to 256 readings.") }
        return try readings.map { sample -> Inspection in
            guard let value = dimensions[sample.dimension],
                  sample.actualMM >= 0, sample.lowerMM <= sample.upperMM,
                  [sample.actualMM,sample.lowerMM,sample.upperMM].allSatisfy(\.isFinite) else {
                throw MCPFailure("Use a recovered dimension, a nonnegative reading and ordered signed limits.")
            }
            return Inspection(reading:sample, nominalMM:value, deviationMM:sample.actualMM-value,
                              passed:sample.actualMM >= value+sample.lowerMM-1e-9 &&
                                     sample.actualMM <= value+sample.upperMM+1e-9)
        }
    }
}
