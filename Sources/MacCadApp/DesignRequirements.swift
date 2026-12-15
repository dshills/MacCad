import Foundation
import MacCadCore
import MacCadSketch

/// A reusable set of checks. Keep the input independent of the window, plan
/// and revision so a client can run the same tests again after reopening.
@MainActor struct DesignRequirements {
    typealias Object = MacCadMCP.Object
    private let groups: [(name: String, args: MacCadMCP.Arguments)]

    let cornerCount: Int
    let travelCount: Int
    let probeCount: Int
    let pinCount: Int
    let driveSamples: Int
    let assemblyCount: Int
    var names: [String] { groups.map(\.name) }

    init(_ args: MacCadMCP.Arguments) throws {
        let entries = try args.array("requirements")
        guard (1...16).contains(entries.count) else { throw MCPFailure("Use 1–16 named requirements.") }
        var names = Set<String>(), corners = 0, travels = 0, paths = 0, probes = 0, pins = 0, samples = 0, assemblies = 0
        groups = try entries.map { entry in
            guard let object = entry as? Object else { throw MCPFailure("Supply a named requirement.") }
            let item = MacCadMCP.Arguments(values: object)
            let rawName: String = try item.required("name")
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(name.count), names.insert(name.lowercased()).inserted else {
                throw MCPFailure("Use distinct requirement names of 1–100 characters.")
            }
            var endpoints = 0
            if object["deviations"] != nil {
                let count = try item.array("deviations").count
                guard (1...5).contains(count) else { throw MCPFailure("Use 1–5 toleranced inputs per requirement.") }
                endpoints = 1 << count
                corners += endpoints
                guard corners <= 32 else { throw MCPFailure("Check at most 32 tolerance corners across all requirements.") }
            }
            if object["travel"] != nil || object["envelope"] != nil || object["driveEnvelope"] != nil {
                paths += 1
                travels += 1 + endpoints
                guard paths <= 4, travels <= 8 else {
                    throw MCPFailure("Use at most four motion ranges and eight motion checks including tolerance corners.")
                }
            }
            if object["assembly"] != nil || object["removal"] != nil {
                assemblies += 1 + endpoints
                guard assemblies <= 8 else { throw MCPFailure("Use up to eight assembly or removal checks including tolerance corners.") }
            }
            if object["drive"] != nil {
                let scan = MacCadMCP.Arguments(values: try item.object("drive"))
                let n: Int = try scan.optional("samples") ?? 9
                guard (2...61).contains(n) else { throw MCPFailure("Choose 2–61 drive positions.") }
                samples += n * (1 + endpoints)
                guard samples <= 64 else { throw MCPFailure("Use at most 64 drive positions including tolerance corners.") }
            }
            if object["fixture"] != nil {
                let fixture = MacCadMCP.Arguments(values: try item.object("fixture"))
                pins += try fixture.array("pins").count * (1 + endpoints)
                guard pins <= 128 else { throw MCPFailure("Use at most 128 fixture pins including corners.") }
            }
            if object["stack"] != nil { probes += 1 + endpoints }
            return (name, item)
        }
        cornerCount = corners
        guard probes <= 32 else { throw MCPFailure("Use at most 32 line probes including corners.") }
        travelCount = travels
        probeCount = probes
        pinCount = pins
        driveSamples = samples
        assemblyCount = assemblies
    }

    func verify(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool,
                includeSamples: Bool = true) async throws -> Object {
        let checks = try await evaluate(source, geometry: geometry, requirePass: requirePass, detail: includeSamples ? .full : .summary)
        var report = source.details
        report["passed"] = checks.failed.isEmpty
        report["failed"] = checks.failed
        report["results"] = checks.rows
        return report
    }

    enum Detail { case full, summary, study }

    func evaluate(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool,
                  detail: Detail = .full) async throws -> (rows: [Object], failed: [String]) {
        let part = source.part
        var results = [Object](), failed = [String]()
        for (name, input) in groups {
            try source.validate()
            var row: Object
            do {
                if let key = ["travel", "envelope", "driveEnvelope", "stack", "fixture", "drive", "assembly", "removal"].first(where: { input.values[$0] != nil }) {
                    row = try await checkPath(input, key: key, source: source, geometry: geometry, requirePass: requirePass, detail: detail)
                    if row["passed"] as? Bool != true { failed.append(name) }
                } else {
                    let checks = try DesignChecks(input, in: part)
                    let result = try await checks.assess(source, geometry: geometry, requirePass: requirePass)
                    if detail == .study {
                        row = ["passed": result.passed, "problems": result.nominal.problems]
                        if !result.corners.isEmpty {
                            row["failedCorners"] = result.corners.indices.filter { result.corners[$0]["passed"] as? Bool != true }
                        }
                    } else {
                        row = result.object
                    }
                    if !result.passed { failed.append(name) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try source.validate()
                let message = String(error.localizedDescription.prefix(512))
                if requirePass { throw MCPFailure("\(name) — \(message)") }
                row = ["passed": false, "error": message]
                failed.append(name)
            }
            if !requirePass, row["passed"] as? Bool == false { Self.attachInspections(to: &row, input: input) }
            row["name"] = name
            results.append(row)
        }
        try source.validate()
        return (results, failed)
    }

    static let inspectionKeys = ["inspection", "fixtureInspection", "envelopeInspection",
                                 "driveEnvelopeInspection", "stackInspection", "pullInspection"]

    private static func attachInspections(to row: inout Object, input: MacCadMCP.Arguments) {
        func request(_ reading: Object) -> Object? {
            if let scan = reading["assembly"] as? Object, let hits = scan["overlaps"] as? [Object] {
                return hits.first?["inspection"] as? Object
            }
            if let scan = reading["drive"] as? Object, scan["samplesPassed"] as? Bool == false {
                return scan["inspection"] as? Object
            }
            let path = reading["travel"] as? Object ?? reading
            if let gap = path["smallestSampledShortfall"] as? Object, let mm = gap["distanceMM"] as? Double, mm > 0 {
                var result = gap.filter { ["pose", "bodyIDs"].contains($0.key) }
                result["minimumClearanceMM"] = path["minimumClearanceMM"]
                return result
            }
            guard let ids = input.values["clearancePair"],
                  let limits = input.values["constraints"] as? [Object],
                  let gap = limits.first(where: { $0["metric"] as? String == "gapMM" }) else { return nil }
            guard let metrics = reading["metrics"] as? Object, let distance = metrics["gapMM"] as? Double,
                  distance > 0, let status = metrics["clearance"] as? String,
                  status == "belowMinimum" || status == "aboveMaximum" else { return nil }
            var result: Object = ["bodyIDs": ids]
            if let minimum = gap["minimum"] as? NSNumber, minimum.doubleValue >= 0 { result["minimumClearanceMM"] = minimum }
            if let maximum = gap["maximum"] as? NSNumber {
                guard maximum.doubleValue >= 0 else { return nil }
                result["maximumClearanceMM"] = maximum
            }
            return result
        }
        row["inspection"] = request(row)
        if let names = row["axes"] as? [String], var corners = row["corners"] as? [Object] {
            for i in corners.indices {
                guard let values = corners[i]["values"] as? [Double] else { continue }
                let variation = zip(names, values).map { ["name": $0, "value": $1] as Object }
                if var inspection = request(corners[i]) {
                    inspection["variation"] = variation
                    corners[i]["inspection"] = inspection
                }
                for key in Self.inspectionKeys where key != "inspection" {
                    if var replay = corners[i][key] as? Object {
                        replay["variation"] = variation
                        corners[i][key] = replay
                    }
                }
            }
            row["corners"] = corners
        }
    }

    private func checkPath(_ input: MacCadMCP.Arguments, key: String, source: MacCadMCP.InspectionSource, geometry: GeometryService,
                             requirePass: Bool, detail: Detail) async throws -> Object {
        let args = MacCadMCP.Arguments(values: try input.object(key))
        var nominalPulls: [RemovalPlanner.Pull]?
        func run(_ part: PartEvaluation) async throws -> (Object, [String]) {
            try source.validate()
            guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the rebuild before checking the path.") }
            let posed = MacCadMCP.InspectionSource(part: part, details: source.details, validate: source.validate)
            if key == "removal" {
                let plan = try await MacCadMCP.removalPlan(args, source: posed, geometry: geometry)
                let report = MacCadMCP.removalReport(plan, in: part, detailed: detail == .full)
                var problems = [String]()
                switch plan.status {
                case .blocked: problems.append("No straight removal sequence with the allowed parts and directions.")
                case .unresolved: problems.append("A possible removal sequence could not be verified.")
                case .clear: break
                }
                var reading: Object = ["removal": report]
                if let nominal = nominalPulls, plan.status != .clear {
                    // Trace the first step of the original route that the
                    // new geometry obstructs, with earlier parts set aside.
                    var gone = Set<CADID>()
                    let names = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.name) })
                    for step in nominal {
                        guard step.bodies.count == 1, let id = step.bodies.first,
                              let path = plan.paths.first(where: { $0.first?.bodies == step.bodies })?
                                .first(where: { $0.direction == step.direction }) else { break }
                        let blockers = path.blocked.subtracting(gone).sorted()
                        if !blockers.isEmpty {
                            let counts = Dictionary(grouping: blockers, by: { names[$0] ?? $0.description }).mapValues(\.count)
                            var labels = counts.keys.sorted().prefix(3).map { label in
                                let n = counts[label] ?? 1
                                return n > 1 ? "\(n) × \(label)" : label
                            }
                            if counts.count > 3 { labels.append("other parts") }
                            let reason = "\(names[id] ?? id.description) is blocked toward \(path.direction.rawValue.uppercased()) by \(labels.joined(separator: ", "))."
                            problems.insert(reason, at: 0)
                            reading["pullInspection"] = ["bodyID": id.description, "direction": path.direction.rawValue,
                                                         "setAsideBodyIDs": gone.sorted().map(\.description), "includeImage": true] as Object
                            break
                        }
                        guard path.unknown.isSubset(of: gone) else { break }
                        gone.insert(id)
                    }
                } else if nominalPulls == nil {
                    nominalPulls = plan.steps
                }
                reading["problems"] = problems
                return (reading, problems)
            }
            if key == "assembly" {
                let scan = try await MacCadMCP.assemblyReport(args, source: posed, geometry: geometry,
                                                             limit: detail == .full ? 12 : 1)
                var problems = [String]()
                if let hits = scan["overlaps"] as? [Object], let first = hits.first,
                   let pair = first["names"] as? [String], let volume = first["volumeMM3"] as? Double {
                    problems.append("\(pair.joined(separator: " and ")) overlap by \(StudySheet.number(volume)) mm³.")
                }
                if scan["complete"] as? Bool != true { problems.append("Assembly interference check incomplete.") }
                if problems.isEmpty && scan["passed"] as? Bool != true { problems.append("Assembly failed interference check.") }
                return (["assembly": scan, "problems": problems], problems)
            }
            if key == "drive" {
                let scan = try await MacCadMCP.driveReport(args, source: posed, geometry: geometry,
                                                          includeSamples: detail == .full)
                let passed = scan["passed"] as? Bool == true
                let problem = scan["problem"] as? String ?? "Drive sample failed."
                return (["drive": scan], passed ? [] : [problem])
            }
            if key == "fixture" {
                var (reading, problems) = try await MacCadMCP.checkFixture(args, source: posed, geometry: geometry)
                if detail != .study, let summary = reading["fixture"] as? Object,
                   let pins = summary["failures"] as? [Object], let index = pins.first?["pin"] as? Int {
                    reading["fixtureInspection"] = ["fixture": args.values, "pin": index] as Object
                }
                return (reading, problems)
            }
            if key == "stack" {
                return try await MacCadMCP.checkStack(args, source: posed, geometry: geometry, includeReplay: detail != .study)
            }
            if key == "envelope" || key == "driveEnvelope" {
                let (info, map) = if key == "driveEnvelope" {
                    try await MacCadMCP.measureDriveEnvelope(args, source: posed, geometry: geometry)
                } else {
                    try await MacCadMCP.measureEnvelope(args, source: posed, geometry: geometry)
                }
                guard let fit = map.fit, let data = info["fit"] as? Object else {
                    throw MCPFailure("An envelope check requires the allocated space in inside.")
                }
                let problems = fit.status == "contained" ? [] :
                    ["Envelope \(fit.status) at \(fit.face) with \(StudySheet.number(fit.slack)) mm margin."]
                var record: Object = ["fit": data]
                if detail != .study {
                    record["guardInterior"] = info["guardInterior"]
                    record["enclosure"] = info["enclosure"]
                    record["interferenceChecked"] = false
                    if !problems.isEmpty { record[key + "Inspection"] = args.values }
                }
                return (record, problems)
            }
            var travel = try await MacCadMCP.travelReport(args, source: posed, geometry: geometry)
            let status = travel["travelStatus"] as? String ?? "unresolved"
            let passed = status == "clear" && travel["samplesComplete"] as? Bool == true
            let at = (travel["firstSampledViolation"] as? Double).map { " at " + StudySheet.number($0) } ?? ""
            let problems = passed ? [] : ["Travel " + status + at + ". Inspect the path with check_travel."]
            if detail == .summary {
                travel["sampleCount"] = (travel.removeValue(forKey: "samples") as? [Object])?.count
                travel["intervalCount"] = (travel.removeValue(forKey: "intervals") as? [Object])?.count
            }
            if detail != .study { return (["travel": travel], problems) }
            var summary: Object = ["travelStatus": status]
            summary["minimumClearanceMM"] = travel["minimumClearanceMM"]
            summary["firstSampledViolation"] = travel["firstSampledViolation"]
            summary["smallestSampledShortfall"] = travel["smallestSampledShortfall"]
            return (summary, problems)
        }
        let (nominal, problems) = try await run(source.part)
        var result = nominal
        if requirePass, let problem = problems.first { throw MCPFailure(problem) }
        result["passed"] = problems.isEmpty
        if let bands: [DesignStudy.Deviation] = try input.optional("deviations") {
            let corners = try await DesignStudy.evaluateCorners(bands, in: source.part, requirePass: requirePass, rebuild: { manifest in
                try source.validate()
                return try await PartHistory.evaluateParameters(manifest, from: source.part, geometry: geometry)
            }, evaluate: run)
            try source.validate()
            result["nominalPassed"] = problems.isEmpty
            result["axes"] = bands.map(\.name)
            result["corners"] = corners
            result["passed"] = problems.isEmpty && corners.allSatisfy { $0["passed"] as? Bool == true }
        }
        return result
    }
}

extension DesignChecks {
    func assess(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool) async throws -> Assessment {
        let result = try await assess(in: source.part, geometry: geometry, requirePass: requirePass) { manifest in
            try source.validate()
            return try await PartHistory.evaluateParameters(manifest, from: source.part, geometry: geometry)
        }
        try source.validate()
        return result
    }
}

extension MacCadMCP {
    static var deviationSchema: Object {
        modelingObject(["name": string, "lower": number, "upper": number], requiring: ["name", "lower", "upper"])
    }

    static var checkProperties: Object {
        let interval = modelingObject(["metric": choice(DesignChecks.Metric.allCases.filter { !$0.transmission }.map(\.rawValue)),
                                       "minimum": number, "maximum": number], requiring: ["metric"])
        return ["bodyIDs": strings,
                "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 5] as Object,
                "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                "constraints": ["type": "array", "items": interval, "minItems": 1, "maxItems": 6] as Object]
    }

    static var requirementList: Object {
        var properties = checkProperties
        properties["name"] = string
        func motion(_ key: String, _ fields: Object, _ extra: [String] = []) -> Object {
            let path = modelingObject(fields, requiring: ["motionID", "start", "target", "unit"] + extra)
            return modelingObject(["name": string, key: path,
                                   "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                                  requiring: ["name", key])
        }
        let item: Object = ["anyOf": [
            modelingObject(properties, requiring: ["name", "constraints"]),
            modelingObject(["name": string, "fixture": fixtureSchema,
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                           requiring: ["name", "fixture"]),
            modelingObject(["name": string, "stack": stackRequirement,
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 4] as Object],
                           requiring: ["name", "stack"]),
            modelingObject(["name": string, "removal": modelingObject(removalProperties, requiring: ["bodyIDs"]),
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                           requiring: ["name", "removal"]),
            modelingObject(["name": string, "assembly": modelingObject(assemblyProperties, requiring: []),
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                           requiring: ["name", "assembly"]),
            modelingObject(["name": string, "driveEnvelope": modelingObject(driveEnvelopeProperties, requiring: ["inside"]),
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                           requiring: ["name", "driveEnvelope"]),
            modelingObject(["name": string, "drive": modelingObject(driveProperties, requiring: ["bodyIDs"]),
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object],
                           requiring: ["name", "drive"]),
            motion("travel", travelProperties),
            motion("envelope", envelopeProperties, ["inside"])
        ]]
        return ["type": "array", "items": item, "minItems": 1, "maxItems": 16]
    }

    static var configurationSelection: Object {
        let identifiers: Object = ["type": "array", "items": string, "minItems": 1, "maxItems": ModelConfiguration.maximumCount]
        return ["anyOf": [choice(["all"]), identifiers]]
    }

    static func inspecting(_ configuration: ModelConfiguration, from source: InspectionSource,
                           geometry: GeometryService) async throws -> InspectionSource {
        try source.validate()
        let result = try await PartHistory.evaluateConfiguration(configuration.id, from: source.part, geometry: geometry)
        try source.validate()
        var details = source.details
        details["configurationID"] = configuration.id.description
        details["configurationName"] = configuration.name
        return InspectionSource(part: result, details: details, validate: source.validate)
    }

    /// Always check the candidate itself, even if none of the saved sizes
    /// describes its current values. Keep at most one extra rebuild alive.
    static func verifySizes(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                            requirePass: Bool, scopeBase: PartEvaluation? = nil, repair: CADID? = nil) async throws -> Object {
        let manifest = source.part.package.manifest
        let tests: DesignRequirements?
        if requirePass, args.values["requirements"] == nil {
            guard scopeBase != nil, args.values["configurations"] == nil else {
                throw MCPFailure("Supply requirements to check saved configurations.")
            }
            tests = nil
        } else {
            tests = try requirements(args, in: manifest)
        }
        let samples = try args.optional("includeSamples") ?? true
        var selected = [ModelConfiguration]()
        if args.values["configurations"] as? String == "all" {
            selected = manifest.configurations
            guard !selected.isEmpty else { throw MCPFailure("The candidate has no saved product configurations.") }
        } else if args.values["configurations"] != nil {
            let ids: [CADID] = try args.required("configurations")
            guard !ids.isEmpty, Set(ids).count == ids.count else { throw MCPFailure("Choose distinct configuration IDs.") }
            selected = try ids.map { id in
                guard let size = manifest.configurations.first(where: { $0.id == id }) else {
                    throw MCPFailure("A selected configuration is missing. Check the candidate's saved sizes.")
                }
                return size
            }
        }
        if let repair, !selected.contains(where: { $0.id == repair }) {
            guard let target = manifest.configurations.first(where: { $0.id == repair }) else {
                throw MCPFailure("Missing repaired configuration.")
            }
            selected.append(target)
        }
        if let scopeBase { try await verifyPlanScope(args, before: scopeBase, source: source, geometry: geometry) }
        var report = try await tests?.verify(source, geometry: geometry, requirePass: requirePass, includeSamples: samples) ?? [:]
        guard !selected.isEmpty else { return report }
        var failures = report["failed"] as? [String] ?? []
        report["primaryPassed"] = failures.isEmpty
        var sizes = [Object]()
        for size in selected {
            try source.validate()
            var row: Object = ["configurationID": size.id.description, "name": size.name]
            do {
                let sample = try await inspecting(size, from: source, geometry: geometry)
                if let scopeBase {
                    let original = try await PartHistory.evaluateConfiguration(size.id, from: scopeBase, geometry: geometry)
                    try source.validate()
                    try await verifyPlanScope(args, before: original, source: sample, geometry: geometry)
                }
                guard let tests else { continue }
                let result = try await tests.evaluate(sample, geometry: geometry, requirePass: requirePass, detail: .summary)
                row["passed"] = result.failed.isEmpty
                row["failed"] = result.failed
                if !result.failed.isEmpty {
                    failures += result.failed.map { "\(size.name) / \($0)" }
                    row["results"] = result.rows.filter { $0["passed"] as? Bool != true }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try source.validate()
                let message = String(error.localizedDescription.prefix(512))
                if requirePass { throw MCPFailure("\(size.name) / \(message)") }
                row["passed"] = false
                row["error"] = message
                failures.append("\(size.name) / Rebuild")
            }
            sizes.append(row)
        }
        try source.validate()
        if requirePass, let first = failures.first { throw MCPFailure("Failed design check: \(first)") }
        report["configurations"] = sizes
        report["failed"] = failures
        report["passed"] = failures.isEmpty
        return report
    }

    func verifyDesign(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let source = try await inspectionSource(args, in: doc)
        let image = try args.optional("includeFailureImage") ?? false
        let repair = args.values["planId"] == nil ? nil : doc.modelingPlan?.repairConfigurationID
        var report = try await Self.verifySizes(args, source: source, geometry: doc.geometry, requirePass: false, repair: repair)
        guard image, report["passed"] as? Bool == false else { return (report, []) }
        // Inspect in input order. An unavailable section must not hide the
        // original numerical failure or turn it into a transport error.
        let reports = [report] + (report["configurations"] as? [Object] ?? [])
        let rows = reports.flatMap { entry in
            (entry["results"] as? [Object] ?? []).map { (entry["configurationID"] as? String, $0) }
        }
        for (configuration, row) in rows {
            for check in [row] + (row["corners"] as? [Object] ?? []) {
                guard let key = DesignRequirements.inspectionKeys.first(where: { check[$0] != nil }),
                      let inspection = check[key] as? Object else { continue }
                var selected: Object = [key: inspection]
                selected["configurationID"] = configuration
                selected["configurationName"] = (report["configurations"] as? [Object])?.first {
                    $0["configurationID"] as? String == configuration
                }?["name"]
                selected["requirement"] = row["name"]
                selected["cornerIndex"] = check["index"]
                report["failureImage"] = selected
                do {
                    try source.validate()
                    var inputs = source.details.merging(inspection) { old, _ in old }
                    inputs["configurationID"] = configuration
                    if key == "driveEnvelopeInspection" { inputs["includeImage"] = true }
                    let request = Arguments(values: inputs)
                    let (detail, frames) = switch key {
                    case "fixtureInspection": try await inspectFixture(request, in: doc)
                    case "pullInspection": try await inspectPull(request, in: doc)
                    case "stackInspection": try await probeStack(request, in: doc)
                    case "driveEnvelopeInspection": try await motionEnvelope(request, in: doc, motor: true)
                    case "envelopeInspection": try await motionEnvelope(request, in: doc)
                    default: try await inspectClearance(request, in: doc)
                    }
                    try source.validate()
                    if key == "pullInspection" { report["pullTrace"] = detail }
                    report["imageUnavailable"] = detail["imageUnavailable"]
                    return (report, frames)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try source.validate()
                    report["imageUnavailable"] = String(error.localizedDescription.prefix(512))
                    return (report, [])
                }
            }
        }
        report["imageUnavailable"] = "No failed gap, overlap, fixture, line probe, removal or motion envelope was available to illustrate."
        return (report, [])
    }

    static var verifyDesignTool: Tool {
        tool("verify_design", "Run 1–16 named requirements (or the string saved for document checks) on the current assembly, ready planId or studyID with index and optional cornerIndex. Use check_design limits with optional deviations, a stack from probe_stack to preserve material boundaries, a fixture from capture_fixture to keep pins clear and lands solid, travel for interference or envelope for reserved space. Use assembly to reject positive overlaps or removal to require a verified pull sequence (up to eight combined checks with corners). Use drive to test a pair at saved motor samples (up to 64 poses across all checks and corners). Set adaptive true inside drive to require bounded clear travel between samples. Unresolved intervals fail. Travel and envelope require start, target and unit and accept deviations for 1–2 parameters. Use driveEnvelope for a full saved motor. Both envelope types require inside with XYZ corners or enclosureBodyID and pass only if contained. All adaptive intervals must clear at nominal and every corner. Up to 32 corners, 4 ranges and 8 total motion checks. Set includeSamples false to omit per-pose traces or includeFailureImage true for a section, pin fixture, material stack or motion map of the first illustrated failure. Add configurations as all or a list of IDs to check saved sizes too. A plan repairing one size always checks that size as well. Failed sizes include details. Repeat requirements and configurations on apply_plan to enforce them.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "requirements": requirementSource, "configurations": configurationSelection, "includeSamples": boolean, "includeFailureImage": boolean], requiring: ["revision", "requirements"], readOnly: true)
    }
}
