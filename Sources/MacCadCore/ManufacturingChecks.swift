import Foundation
import MacCadSketch
import simd

/// Screens a frozen native evaluation against editable fabrication thresholds.
public enum ManufacturingChecks {
    public enum Process: String, CaseIterable, Hashable, Sendable {
        case fdm, cnc, laser
        public var title: String {
            switch self { case .fdm: "FDM 3D Printing"; case .cnc: "CNC Machining"; case .laser: "Laser Cutting" }
        }
    }

    public struct Settings: Equatable, Sendable {
        public static let maximumThreshold = 1_000_000.0, overhangAngleRange = 1.0...89.0
        public var process: Process
        /// Dimensions in mm; `overhangAngle` in degrees above the horizontal build plane.
        public var minimumWall, minimumClearance, toolDiameter, overhangAngle: Double

        public init(process: Process, minimumWall: Double, minimumClearance: Double, toolDiameter: Double, overhangAngle: Double) {
            self.process = process; self.minimumWall = minimumWall; self.minimumClearance = minimumClearance
            self.toolDiameter = toolDiameter; self.overhangAngle = overhangAngle
        }

        public static func defaults(for process: Process) -> Self {
            switch process {
            case .fdm: .init(process: process, minimumWall: 1.2, minimumClearance: 0.3, toolDiameter: 2, overhangAngle: 45)
            case .cnc: .init(process: process, minimumWall: 1, minimumClearance: 0.1, toolDiameter: 2, overhangAngle: 45)
            case .laser: .init(process: process, minimumWall: 1, minimumClearance: 0.1, toolDiameter: 1, overhangAngle: 45)
            }
        }

        public func validate() throws {
            guard minimumWall > 0, minimumWall <= Self.maximumThreshold,
                  toolDiameter > 0, toolDiameter <= Self.maximumThreshold,
                  (0...Self.maximumThreshold).contains(minimumClearance),
                  Self.overhangAngleRange.contains(overhangAngle) else {
                throw SketchError.invalid("Use positive wall and tool sizes, nonnegative fit clearance up to 1,000,000 mm, and an overhang angle from 1° to 89°.")
            }
        }
    }

    public struct Correction: Equatable, Sendable {
        public enum Kind: String, Sendable { case fittedWall, fittedClearance, extrusionThickness, holeDiameter }
        public let kind: Kind, featureID: CADID, value: Double
        public var field: ModelInputError.Field {
            switch kind { case .fittedWall, .extrusionThickness: .amount; case .fittedClearance: .fitClearance; case .holeDiameter: .diameter }
        }
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            case fittedWall, fittedClearance, extrusionThickness, holeDiameter, holeReach, holeReachUnverified
            case fdmOverhang, laserProfileUnverified, interference
            case thinWall, thinFloor, obstructedEntry, missingFastener
        }
        public let id: String, kind: Kind, title, message: String, bodyIDs: [CADID], featureID: CADID?, correction: Correction?
        /// Length, depth-to-diameter ratio, facet area, or common volume, according to the finding kind.
        public let measuredValue, threshold: Double?

        /// One-based positions retain the original pattern order, including omitted instances.
        public let positions: [Int], pointsMM: [SIMD3<Double>]
        public var nextStep: String {
            switch kind {
            case .thinWall: "Increase the smallest authored wall or choose a process with a smaller minimum wall."
            case .thinFloor: "Reduce blind depth, shorten the drill tip or add stock below the floor."
            case .obstructedEntry: "Machine the hole before assembly, remove the blocking part or plan a different entry."
            case .missingFastener: "Check which seats need hardware. Use Place Fasteners at the empty rims and verify the grip."
            case .fittedWall, .extrusionThickness: "Preview the thicker section and check mating dimensions."
            case .fittedClearance: "Preview extra clearance and recheck the fit."
            case .holeDiameter: "Select a smaller cutter or preview a larger bore."
            case .holeReach, .holeReachUnverified: "Check flute length, holder clearance and chip evacuation in the planned setup."
            case .fdmOverhang: "Try a new build orientation in Print Studio or plan supports."
            case .laserProfileUnverified: "Check for tapered walls, blind pockets and features outside the sheet axis."
            case .interference: "Inspect a section through the two parts and verify any intended press fit."
            }
        }

        fileprivate init(_ kind: Kind, _ title: String, _ message: String, bodies: [CADID], feature: CADID? = nil,
                         correction: Correction? = nil, measurement: Double? = nil, threshold: Double? = nil,
                         sites: [(index: Int, point: SIMD3<Double>)] = []) {
            let identities = feature.map { [$0] } ?? bodies.sorted()
            id = (identities.map(\.description) + [kind.rawValue]).joined(separator: ":")
            self.kind = kind; self.title = title; self.message = message; bodyIDs = bodies
            positions = sites.map(\.index); pointsMM = sites.map(\.point)
            featureID = feature; self.correction = correction; measuredValue = measurement; self.threshold = threshold
        }
    }

    public struct Report: Sendable {
        public let id = UUID()
        public let evaluationID: UUID, documentID: CADID, revision: UInt64, settings: Settings
        public fileprivate(set) var findings: [Finding] = [], incompleteReasons: [String] = []
        public fileprivate(set) var trianglesChecked = 0, laserVerifiedBodyIDs: Set<CADID> = []

        public var isComplete: Bool { incompleteReasons.isEmpty }
        public var scope: [String] {
            let processScope = switch settings.process {
            case .fdm: "Facet slopes use world +Z and each part’s own build plane. Review supports, bridge spans and strength separately."
            case .cnc: "Retained circular entries on single stock use the current assembly, a straight cutter approach and axial blind-floor samples. Review holders, fixtures, grouped cuts and general pockets separately."
            case .laser: "Sheet screening uses retained axial extrusions and axial through-cuts. Review kerf, stock choice and local web width separately."
            }
            return ["Wall and fit thresholds use authored dimensions, including shells, thin profiles, coils and unmodified stock. Later cuts can change these walls.",
                    processScope, "Single-stock clearance presets look for native socket-head shafts at the entry. Review custom hardware separately.", "Interference uses shared solid volume at the current pose."]
        }
    }

    public static let maximumTriangles = 250_000
    public static let maximumInterferenceBodies = 512
    public static let maximumLaserBodies = 256
    private static let linearTolerance = SketchSolver.linearTolerance

    public static func evaluate(_ model: PartEvaluation, settings: Settings, using geometry: GeometryService) async throws -> Report {
        try settings.validate()
        try Task.checkCancellation()
        let manifest = model.package.manifest
        let allBodies = model.assembledBodies
        guard !allBodies.isEmpty else { throw SketchError.invalid("Build a native solid before running Manufacturing Checks.") }
        var result = Report(evaluationID: model.evaluationID, documentID: manifest.documentId, revision: manifest.revision, settings: settings)
        let bodies = allBodies.filter { body in
            let bounds = body.scene.properties
            return bounds.solidCount == 1 && bounds.volume.isFinite && bounds.volume > 0 &&
                (0..<3).allSatisfy { bounds.minimum[$0].isFinite && bounds.maximum[$0].isFinite && bounds.minimum[$0] < bounds.maximum[$0] }
        }
        let bodyIDs = Set(bodies.map(\.id))
        if !Set(model.active.keys).isSubset(of: bodyIDs) {
            result.incompleteReasons.append("One or more active bodies lack valid native geometry at the current pose.")
        }
        result.incompleteReasons += model.rebuildIssues
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.name) })
        for feature in manifest.features where feature.enabled && model.states[feature.id] == .valid {
            try Task.checkCancellation()
            result.findings += authoredFindings(for: feature, in: model, live: bodyIDs, settings: settings)
        }
        try await screenHoleSites(bodies, in: model, names: names, using: geometry, report: &result)
        switch settings.process {
        case .fdm: try screenFacets(bodies, names: names, report: &result)
        case .cnc: break
        case .laser: try await screenLaser(bodies, in: model, names: names, using: geometry, report: &result)
        }
        try await screenInterference(bodies, names: names, using: geometry, report: &result)
        try Task.checkCancellation()
        return result
    }

    /// Screen authored dimensions without launching full pairwise interference or projection work.
    public static func authoredScreen(_ model: PartEvaluation, minimumWall: Double) throws -> [Finding] {
        var settings = Settings.defaults(for: .cnc)
        settings.minimumWall = minimumWall
        try settings.validate()
        let live = Set(model.active.keys)
        var found = [Finding]()
        for feature in model.package.manifest.features where feature.enabled && model.states[feature.id] == .valid {
            try Task.checkCancellation()
            switch feature.parameters {
            case .fittedPart, .extrude, .shell, .sweep, .loftOnBody, .hollowLoft, .revolve, .helicalCoil:
                found += authoredFindings(for: feature, in: model, live: live, settings: settings)
            default: break
            }
        }
        return found
    }

    private static func authoredFindings(for feature: Feature, in model: PartEvaluation, live: Set<CADID>, settings: Settings) -> [Finding] {
        let created = feature.outputs.filter { $0.disposition == .create && live.contains($0.bodyId) }.map(\.bodyId)
        switch feature.parameters {
        case .fittedPart(let fit) where !created.isEmpty:
            return [belowMinimum(fit.thickness, settings.minimumWall, subject: "wall thickness", kind: .fittedWall,
                                 title: "Fitted wall below threshold", feature: feature, bodies: created,
                                 correction: .fittedWall, validRange: FittedPartParameters.thicknessRange),
                    belowMinimum(fit.clearance, settings.minimumClearance, subject: "fit clearance", kind: .fittedClearance,
                                 title: "Fit clearance below threshold", feature: feature, bodies: created,
                                 correction: .fittedClearance, validRange: FittedPartParameters.clearanceRange)].compactMap { $0 }
        case .extrude(let extrusion) where simpleStock(extrusion):
            let unmodified = created.filter { model.active[$0]?.featureId == feature.id }
            return [belowMinimum(extrusion.distance + (extrusion.reverseDistance ?? 0), settings.minimumWall, subject: "extrusion thickness", kind: .extrusionThickness,
                                 title: "Extrusion thickness below threshold", feature: feature, bodies: unmodified,
                                 correction: extrusion.direction == .twoSides ? nil : .extrusionThickness, validRange: ModelLimits.positiveLength)].compactMap { $0 }
        case .hole(let hole) where settings.process == .cnc:
            let targets = feature.holeTargets.map(\.bodyId).filter { id in
                live.contains(id) && model.versions[BodyVersion(id, feature.id)] != nil
            }
            guard !targets.isEmpty else { return [] }
            return holeFindings(hole, on: targets, feature: feature, toolDiameter: settings.toolDiameter)
        default:
            let wall: Double?
            switch feature.parameters {
            case .shell(let p):
                let base = p.thickness + (p.outwardThickness ?? 0)
                wall = ([base] + (p.wallThicknesses ?? []) + [p.floorThickness].compactMap { $0 }).min()
            case .sweep(let p): wall = p.mode == .cut ? nil : p.wallThickness
            case .hollowLoft(let thickness): wall = thickness
            case .loftOnBody(let p): wall = p.mode == .cut ? nil : p.wallThickness
            case .revolve(let p): wall = p.mode == .cut ? nil : p.thinWallThickness
            case .extrude(let p): wall = p.mode == .cut ? nil : p.thinWallThickness
            case .helicalCoil(let p): wall = p.wallThickness ?? p.stripThickness
            default: return []
            }
            let affected = feature.outputs.map(\.bodyId).filter(live.contains)
            guard let wall, wall < settings.minimumWall, !affected.isEmpty else { return [] }
            return [Finding(.thinWall, "Thin authored section",
                "\(feature.name) has a minimum authored section of \(millimeters(wall)) against \(millimeters(settings.minimumWall)).",
                bodies: affected, feature: feature.id, measurement: wall, threshold: settings.minimumWall)]
        }
    }

    private static func belowMinimum(_ value: Double, _ minimum: Double, subject: String, kind: Finding.Kind,
                                     title: String, feature: Feature, bodies: [CADID], correction: Correction.Kind?,
                                     validRange: ClosedRange<Double>) -> Finding? {
        guard value < minimum, !bodies.isEmpty else { return nil }
        let change = validRange.contains(minimum) ? correction.map { Correction(kind: $0, featureID: feature.id, value: minimum) } : nil
        let message = "\(feature.name) has an authored \(subject) of \(millimeters(value)) against a \(millimeters(minimum)) threshold."
        return Finding(kind, title, message, bodies: bodies, feature: feature.id,
                       correction: change, measurement: value, threshold: minimum)
    }

    private static func holeFindings(_ hole: HoleParameters, on targets: [CADID], feature: Feature, toolDiameter: Double) -> [Finding] {
        var findings = [belowMinimum(hole.diameter, toolDiameter, subject: "shaft diameter", kind: .holeDiameter,
                                     title: "Hole smaller than selected tool", feature: feature, bodies: targets,
                                     correction: .holeDiameter, validRange: ModelLimits.positiveDiameter)].compactMap { $0 }
        if case .blind(let depth) = hole.depth {
            let ratio = depth / hole.diameter
            if ratio > 4 {
                let reach = hole.multipleTargets ? "drill reach from the entry face" : "cylindrical depth"
                findings.append(Finding(.holeReach, "Deep hole needs tool reach review",
                    "\(feature.name) has a \(reach) of \(format(ratio, digits: 1))× its shaft diameter. Check the drill and setup against the 4× screening threshold.",
                    bodies: targets, feature: feature.id, measurement: ratio, threshold: 4))
            }
        } else {
            findings.append(Finding(.holeReachUnverified, "Review hole reach",
                "\(feature.name) uses model geometry to terminate the hole. Check reach and access in the planned setup.",
                bodies: targets, feature: feature.id))
        }
        return findings
    }

    private typealias Site = (index: Int, point: SIMD3<Double>)

    /// Reuse the evaluated layout and pattern addresses. Only surviving circular entries
    /// are eligible, so a removed corner or a subsequently filled hole cannot request a bolt.
    private static func sites(_ hole: HoleParameters, feature: Feature, body: EvaluatedBody,
                              in model: PartEvaluation) -> (outward: SIMD3<Double>, sites: [Site])? {
        guard let layout = model.holeLayoutFrames[feature.id], let normal = model.holeOutwardNormals[feature.id] else { return nil }
        var locations: [GeometryService.HoleSketchLocation]?
        if let centers = hole.sketchCenters {
            guard case .profile(let id)? = feature.inputs.last, let sketch = model.sketches[id] else { return nil }
            let points = Dictionary(uniqueKeysWithValues: sketch.solution.sketch.entities.compactMap { entity in
                HoleParameters.sketchCenter(in: entity.curve).map { (entity.id, $0) }
            })
            locations = centers.compactMap { id in
                points[id].map { (id, HoleParameters.projectSketchCenter($0, from: sketch.frame, onto: layout)) }
            }
            guard locations?.count == centers.count else { return nil }
        }
        let frame = SketchFrame(origin: layout.world(hole.center), xDirection: layout.xDirection, yDirection: layout.yDirection)
        let positions = PartEvaluator.groupedHolePositions(hole, layout: layout, cutterFrame: frame,
                                                           sketchLocations: locations, id: feature.id)
        let placement = model.resolvedPlacement(for: body.version)
            .composed(with: model.authoredPlacement(for: BodyVersion(body.id, feature.id)).inverse)
        let outward = placement.rotation.act(normal)
        let mesh = body.scene.mesh, diameter = hole.seat?.diameter ?? hole.diameter
        let rings = mesh.circularEdges.filter { abs(2 * $0.radius - diameter) < 1e-5 && abs(simd_dot($0.normal, outward)) > 0.999999 }
        let diagnostics = model.patternCutDiagnostics[feature.id]
        let excluded = Set((diagnostics?.positionsWithoutMaterial ?? []) + (diagnostics?.coincidentPositions ?? []))
        let entries: [Site] = positions.compactMap { item in
            let point = placement.point(item.location.center)
            guard !excluded.contains(item.offset + 1),
                  rings.contains(where: { simd_distance(mesh.worldPoint($0.center), point) < 1e-5 }) else { return nil }
            return (item.offset + 1, point)
        }
        return (outward, entries)
    }

    private struct Shaft {
        let bodyID: CADID, size: HolePreset.Size, pose: AssemblyRigidPose, length: Double

        func occupies(_ point: SIMD3<Double>, normal: SIMD3<Double>, preset: HolePreset) -> Bool {
            guard size == preset.size, abs(simd_dot(normal, pose.rotation.act(SIMD3(0, 0, 1)))) > 0.999999 else { return false }
            let local = pose.inverse.point(point)
            return hypot(local.x, local.y) <= (preset.diameter - size.nominalDiameter) / 2 + linearTolerance
                && local.z <= linearTolerance && local.z >= -length - linearTolerance
        }
    }

    private static func screenHoleSites(_ bodies: [EvaluatedBody], in model: PartEvaluation, names: [CADID: String],
                                        using geometry: GeometryService, report: inout Report) async throws {
        let cnc = report.settings.process == .cnc
        let features = model.package.manifest.features
        let byID = Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) })
        let shafts: [Shaft] = features.compactMap { feature in
            guard case .socketHeadFastener(let bolt) = feature.parameters, feature.enabled,
                  model.states[feature.id] == .valid, let id = feature.outputs.first?.bodyId, let body = byID[id] else { return nil }
            return Shaft(bodyID: id, size: bolt.size, pose: model.resolvedPlacement(for: body.version), length: bolt.length)
        }
        var remaining = 512, probes = 1024
        for feature in features where feature.enabled && model.states[feature.id] == .valid {
            guard case .hole(let hole) = feature.parameters, !hole.multipleTargets,
                  let id = feature.holeTargets.first?.bodyId, let body = byID[id] else { continue }
            let preset = hole.preset.flatMap { $0.kind == .tapDrill ? nil : $0 }
            guard cnc || preset != nil else { continue }
            try Task.checkCancellation()
            guard let (outward, entries) = sites(hole, feature: feature, body: body, in: model) else {
                report.incompleteReasons.append("Could not resolve the hole layout for \(feature.name).")
                continue
            }
            guard entries.count <= remaining else {
                report.incompleteReasons.append("Hole inspection reached the 512 entry limit.")
                return
            }
            remaining -= entries.count
            let radius = report.settings.toolDiameter / 2
            var missing = [Site](), blocked = [Site](), thin = [Site](), blockers = Set<CADID>()
            var closest = Double.infinity, minimumFloor = Double.infinity
            let stock = body.scene.properties
            let extent = simd_distance(stock.maximum, stock.minimum) + 1
            for site in entries {
                try Task.checkCancellation()
                let seat = site.point - outward * (hole.seatDepth ?? 0)
                let installed = preset.flatMap { catalog in shafts.first { $0.occupies(seat, normal: outward, preset: catalog) } }
                if preset != nil && installed == nil { missing.append(site) }
                guard cnc else { continue }
                do {
                    if let depth = hole.totalBlindDepth {
                        // Probe across the actual floor, including the conical drill tip.
                        let spans = try await geometry.lineSpans(of: body.scene.solid, from: site.point, to: site.point - outward * extent)
                        if let floor = spans.first(where: { abs($0.lowerBound - depth) < 1e-5 }) {
                            let thickness = floor.upperBound - floor.lowerBound
                            if thickness + linearTolerance < report.settings.minimumWall {
                                thin.append(site)
                                minimumFloor = min(minimumFloor, thickness)
                            }
                        }
                    }
                    // Bound the approach segment separately for each solid. Reject empty
                    // envelopes before asking the kernel for the true radial clearance.
                    for candidate in bodies where candidate.id != installed?.bodyID {
                        let bounds = candidate.scene.properties
                        let center = (bounds.minimum + bounds.maximum) * 0.5
                        let far = simd_dot(center - site.point, outward) + simd_dot(simd_abs(outward), bounds.maximum - center)
                        guard far > 1e-5 else { continue }
                        let end = site.point + outward * (far + radius)
                        let low = simd_min(site.point, end) - radius, high = simd_max(site.point, end) + radius
                        guard (0..<3).allSatisfy({ low[$0] < bounds.maximum[$0] && high[$0] > bounds.minimum[$0] }) else { continue }
                        guard probes > 0 else {
                            report.incompleteReasons.append("Tool access reached the 1,024 solid probe limit.")
                            return
                        }
                        probes -= 1
                        try Task.checkCancellation()
                        let gap = try await geometry.segmentClearance(of: candidate.scene.solid, from: site.point, to: end)
                        if gap.distance + linearTolerance < radius {
                            if blocked.last?.index != site.index { blocked.append(site) }
                            blockers.insert(candidate.id)
                            closest = min(closest, gap.distance)
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { report.incompleteReasons.append("Could not verify \(feature.name) at entry \(site.index).") }
            }
            if !missing.isEmpty, let preset {
                report.findings.append(Finding(.missingFastener, "Check unused \(preset.size.label) seats",
                    "\(feature.name) has \(missing.count) of \(entries.count) clearance entries without a matching native socket-head shaft.",
                    bodies: [id], feature: feature.id, measurement: Double(missing.count), sites: missing))
            }
            if !thin.isEmpty {
                report.findings.append(Finding(.thinFloor, "Thin blind-hole floor",
                    "\(feature.name) leaves as little as \(millimeters(minimumFloor)) along the drill axis.",
                    bodies: [id], feature: feature.id, measurement: minimumFloor, threshold: report.settings.minimumWall, sites: thin))
            }
            if !blocked.isEmpty {
                let labels = blockers.sorted().prefix(3).map { names[$0] ?? "body" }.joined(separator: ", ")
                report.findings.append(Finding(.obstructedEntry, "Cutter approach obstructed",
                    "\(feature.name) has \(blocked.count) blocked approaches at the current pose. \(labels) leaves as little as \(millimeters(closest)) from the axis for a \(millimeters(radius)) tool radius.",
                    bodies: [id] + blockers.subtracting([id]).sorted(), feature: feature.id, measurement: closest, threshold: radius, sites: blocked))
            }
        }
    }

    private static func screenFacets(_ bodies: [EvaluatedBody], names: [CADID: String], report: inout Report) throws {
        let angle = report.settings.overhangAngle
        let overhangNormal = -cos(angle * .pi / 180)
        for body in bodies {
            try Task.checkCancellation()
            let scan = try supportFacets(in: body.scene.mesh, minimumZ: body.scene.properties.minimum.z,
                                         overhangNormal: overhangNormal, budget: maximumTriangles - report.trianglesChecked)
            report.trianglesChecked += scan.trianglesChecked
            if scan.area > 1e-5 {
                let label = names[body.id] ?? "Body"
                let coverage = scan.isComplete ? "" : "the checked portion of "
                let message = "\(format(scan.area, digits: 2)) mm² of \(coverage)\(label) exceeds the \(format(angle, digits: 1))° downward facet threshold above its world-Z build plane."
                report.findings.append(Finding(.fdmOverhang, "Downward facets need support review", message,
                                               bodies: [body.id], measurement: scan.area, threshold: angle))
            }
            if !scan.isComplete {
                report.incompleteReasons.append("FDM screening reached the \(maximumTriangles.formatted()) triangle limit.")
                return
            }
        }
    }

    static func supportFacets(in mesh: DisplayMesh, minimumZ: Double, overhangNormal: Double, budget: Int) throws
        -> (area: Double, trianglesChecked: Int, isComplete: Bool) {
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3), minimumZ.isFinite, budget >= 0 else {
            throw SketchError.invalid("FDM screening needs complete native display triangles and finite coordinates.")
        }
        let count = mesh.indices.count / 3
        let checked = min(count, budget)
        let base = minimumZ - mesh.origin.z
        guard base.isFinite else { throw SketchError.invalid("The native mesh has an invalid build-plane coordinate.") }
        var area = 0.0
        for triangle in 0..<checked {
            if triangle.isMultiple(of: 2048) { try Task.checkCancellation() }
            let slot = triangle * 3
            let a = Int(mesh.indices[slot]), b = Int(mesh.indices[slot + 1]), c = Int(mesh.indices[slot + 2])
            guard a < mesh.vertices.count, b < mesh.vertices.count, c < mesh.vertices.count else {
                throw SketchError.invalid("A native triangle has an invalid vertex reference.")
            }
            let p = mesh.vertices[a].position, q = mesh.vertices[b].position, r = mesh.vertices[c].position
            let normal = simd_cross(q - p, r - p)
            let length = simd_length(normal)
            let height = max(p.z, q.z, r.z)
            guard length.isFinite, height.isFinite else { throw SketchError.invalid("A native triangle has an invalid position.") }
            if length > 1e-12 && normal.z / length < overhangNormal && height > base + 1e-5 { area += length / 2 }
        }
        return (area, checked, checked == count)
    }

    private static func simpleStock(_ extrusion: ExtrudeParameters) -> Bool {
        extrusion.mode == .newBody && extrusion.extent == .distance && extrusion.thinWallThickness == nil && (extrusion.draftAngle ?? 0) == 0
    }

    private static func screenLaser(_ bodies: [EvaluatedBody], in model: PartEvaluation, names: [CADID: String],
                                    using geometry: GeometryService, report: inout Report) async throws {
        if bodies.count > maximumLaserBodies {
            report.incompleteReasons.append("Laser screening reached the \(maximumLaserBodies) body limit.")
        }
        let features = Dictionary(uniqueKeysWithValues: model.package.manifest.features.map { ($0.id, $0) })
        for body in bodies.prefix(maximumLaserBodies) {
            try Task.checkCancellation()
            do {
                if try await hasRetainedSheet(body, in: model, features: features, using: geometry) {
                    report.laserVerifiedBodyIDs.insert(body.id)
                    continue
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let label = names[body.id] ?? "Body"
                report.incompleteReasons.append("\(label): OCCT could not complete the sheet cap comparison.")
            }
            let label = names[body.id] ?? "Body"
            report.findings.append(Finding(.laserProfileUnverified, "Sheet profile unverified",
                "Review \(label) for flat stock, matching end profiles and through-cuts along world Z.", bodies: [body.id]))
        }
    }

    private struct SheetStep {
        enum Effect { case cut(axis: SIMD3<Double>, start: SIMD3<Double>?), move(AssemblyRigidPose) }
        let solid: Solid
        let effect: Effect
    }

    private static func hasRetainedSheet(_ body: EvaluatedBody, in model: PartEvaluation, features: [CADID: Feature],
                                         using geometry: GeometryService) async throws -> Bool {
        var earlier = body.version
        var seen: Set<BodyVersion> = []
        var steps: [SheetStep] = []
        while seen.insert(earlier).inserted, let current = model.versions[earlier], let row = features[earlier.featureId],
              row.enabled, model.states[row.id] == .valid {
            try Task.checkCancellation()
            if case .extrude(let p) = row.parameters, simpleStock(p) {
                guard case .profile(let id)? = row.inputs.first, let profile = model.sketches[id] else { return false }
                return try await verifySheetCaps(body, source: earlier, axis: profile.frame.normal,
                                                 steps: steps.reversed(), in: model, using: geometry)
            }
            guard let effect = sheetEffect(of: row, in: model),
                  let previous = row.inputs.compactMap({ input -> BodyVersion? in
                      if case .target(let target) = input, target.bodyId == body.id { return target }
                      return nil
                  }).first else { return false }
            steps.append(SheetStep(solid: current.scene.solid, effect: effect))
            earlier = previous
        }
        return false
    }

    private static func verifySheetCaps(_ body: EvaluatedBody, source: BodyVersion, axis: SIMD3<Double>,
                                        steps: some Sequence<SheetStep>, in model: PartEvaluation,
                                        using geometry: GeometryService) async throws -> Bool {
        let z = SIMD3<Double>(0, 0, 1)
        let caps = model.shellOpenings(for: source)
        guard let first = caps.start, let second = caps.end, first != second,
              let originalSolid = model.versions[source]?.scene.solid else { return false }
        var firstPlane = try await geometry.plane(ofFace: first, on: originalSolid).origin
        var secondPlane = try await geometry.plane(ofFace: second, on: originalSolid).origin
        var currentAxis = axis
        var consecutiveSolids: [Solid] = []
        for step in steps {
            try Task.checkCancellation()
            switch step.effect {
            case .cut(let direction, let start):
                guard axial(direction, to: currentAxis) else { return false }
                if let start {
                    // A one-sided Through All cut can start inside stock. Two
                    // opposing partial cuts could match both caps and leave a web.
                    let near = min(simd_dot(firstPlane - start, direction), simd_dot(secondPlane - start, direction))
                    guard near >= -linearTolerance else { return false }
                }
            case .move(let pose):
                currentAxis = pose.rotation.act(currentAxis)
                firstPlane = pose.point(firstPlane)
                secondPlane = pose.point(secondPlane)
            }
            consecutiveSolids.append(step.solid)
        }
        if let authored = model.versions[body.version], authored.scene.solid !== body.scene.solid {
            consecutiveSolids.append(body.scene.solid)
        }
        guard let retainedFirst = try await geometry.survivingFaceKeys([first], through: consecutiveSolids).first,
              let retainedSecond = try await geometry.survivingFaceKeys([second], through: consecutiveSolids).first,
              retainedFirst != retainedSecond else { return false }
        return try await geometry.laserCapEvidence(body.scene.solid, firstCap: retainedFirst, secondCap: retainedSecond, axis: z) != nil
    }

    private static func sheetEffect(of feature: Feature, in model: PartEvaluation) -> SheetStep.Effect? {
        switch feature.parameters {
        case .transform:
            if let move = model.resolvedFaceMoves[feature.id] {
                return .move(.init(rotation: move.rotation, translation: move.translation))
            }
            return model.resolvedAxisMoves[feature.id].map { .move(.init(rotation: $0.rotation, translation: $0.translation)) }
        case .hole(let p):
            guard p.depth == .throughAll, p.entrance == .standard,
                  let layout = model.holeLayoutFrames[feature.id], let outward = model.holeOutwardNormals[feature.id] else { return nil }
            return .cut(axis: -outward, start: layout.origin)
        case .extrude(let p):
            guard p.mode == .cut, p.extent == .throughAll, (p.draftAngle ?? 0) == 0,
                  case .profile(let id)? = feature.inputs.first, let profile = model.sketches[id],
                  let start = try? ExtrudeParameters.startFrame(from: profile.frame, offset: p.startOffset) else { return nil }
            if p.direction == .symmetric { return .cut(axis: start.normal, start: nil) }
            return .cut(axis: p.direction == .reverse ? -start.normal : start.normal, start: start.origin)
        default: return nil
        }
    }

    private static func axial(_ vector: SIMD3<Double>, to axis: SIMD3<Double>) -> Bool {
        abs(simd_dot(vector, axis)) >= 1 - 1e-8
    }

    private static func screenInterference(_ bodies: [EvaluatedBody], names: [CADID: String], using geometry: GeometryService,
                                           report: inout Report) async throws {
        if bodies.count > maximumInterferenceBodies {
            report.incompleteReasons.append("Interference screening reached the \(maximumInterferenceBodies) body limit.")
        }
        let screened = Array(bodies.prefix(maximumInterferenceBodies))
        let interference = try await AssemblyInterference.check(bodies: screened, moving: Set(screened.map(\.id)), using: geometry)
        for overlap in interference.overlaps {
            let first = names[overlap.firstBodyID] ?? "Body", second = names[overlap.secondBodyID] ?? "Body"
            report.findings.append(Finding(.interference, "Native solid interference",
                "\(first) and \(second) share \(format(overlap.volume, digits: 6)) mm³ of material.",
                bodies: [overlap.firstBodyID, overlap.secondBodyID], measurement: overlap.volume))
        }
        for issue in interference.issues {
            switch issue {
            case .unavailableBody(let id):
                report.incompleteReasons.append("\(names[id] ?? "Body") was unavailable for interference screening.")
            case .pairUnverified(let first, let second, _):
                report.incompleteReasons.append("Interference between \(names[first] ?? "Body") and \(names[second] ?? "Body") could not be verified.")
            case .probeLimit:
                report.incompleteReasons.append("Interference screening reached the \(AssemblyInterference.maximumPairProbes) native pair comparison limit.")
            case .poseUnavailable(let reason):
                report.incompleteReasons.append(reason)
            }
        }
    }

    private static func millimeters(_ value: Double) -> String { "\(format(value, digits: 3)) mm" }

    private static func format(_ value: Double, digits: Int) -> String {
        Dimensions.formatMeasurement(value, fractionDigits: digits, grouped: false)
    }
}
