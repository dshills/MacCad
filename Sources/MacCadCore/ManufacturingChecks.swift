import Foundation
import MacCadSketch
import simd

/// Screens a frozen native evaluation against editable fabrication thresholds.
public enum ManufacturingChecks {
    public enum Process: String, CaseIterable, Hashable, Sendable {
        case fdm, cnc, laser

        public var title: String {
            switch self {
            case .fdm: "FDM 3D Printing"
            case .cnc: "CNC Machining"
            case .laser: "Laser Cutting"
            }
        }
    }

    public struct Settings: Equatable, Sendable {
        public static let maximumThreshold = 1_000_000.0
        public static let overhangAngleRange = 1.0...89.0

        public var process: Process
        public var minimumWall: Double
        public var minimumClearance: Double
        public var toolDiameter: Double
        /// Angle in degrees above the horizontal build plane.
        public var overhangAngle: Double

        public init(process: Process, minimumWall: Double, minimumClearance: Double, toolDiameter: Double, overhangAngle: Double) {
            self.process = process
            self.minimumWall = minimumWall
            self.minimumClearance = minimumClearance
            self.toolDiameter = toolDiameter
            self.overhangAngle = overhangAngle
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
        public enum Kind: String, Sendable {
            case fittedWall, fittedClearance, extrusionThickness, holeDiameter
        }

        public let kind: Kind
        public let featureID: CADID
        public let value: Double

        public var field: ModelInputError.Field {
            switch kind {
            case .fittedWall, .extrusionThickness: .amount
            case .fittedClearance: .fitClearance
            case .holeDiameter: .diameter
            }
        }
    }

    public struct Finding: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            case fittedWall, fittedClearance, extrusionThickness, holeDiameter, holeReach, holeReachUnverified
            case fdmOverhang, laserProfileUnverified, interference
        }

        public let id: String
        public let kind: Kind
        public let title: String
        public let message: String
        public let bodyIDs: [CADID]
        public let featureID: CADID?
        public let correction: Correction?
        /// Length, depth-to-diameter ratio, facet area, or common volume, according to the finding kind.
        public let measuredValue: Double?
        public let threshold: Double?

        fileprivate init(_ kind: Kind, _ title: String, _ message: String, bodies: [CADID], feature: CADID? = nil,
                         correction: Correction? = nil, measurement: Double? = nil, threshold: Double? = nil) {
            let identities = feature.map { [$0] } ?? bodies.sorted()
            id = (identities.map(\.description) + [kind.rawValue]).joined(separator: ":")
            self.kind = kind
            self.title = title
            self.message = message
            bodyIDs = bodies
            featureID = feature
            self.correction = correction
            measuredValue = measurement
            self.threshold = threshold
        }
    }

    public struct Report: Sendable {
        public let id = UUID()
        public let evaluationID: UUID
        public let documentID: CADID
        public let revision: UInt64
        public let settings: Settings
        public fileprivate(set) var findings: [Finding] = []
        public fileprivate(set) var incompleteReasons: [String] = []
        public fileprivate(set) var trianglesChecked = 0
        public fileprivate(set) var laserVerifiedBodyIDs: Set<CADID> = []

        public var isComplete: Bool { incompleteReasons.isEmpty }
        public var scope: [String] {
            let processScope = switch settings.process {
            case .fdm: "Facet slopes use world +Z and each part’s own build plane. Review supports, bridge spans and strength separately."
            case .cnc: "Tool screening uses authored Hole shaft diameters and blind cylindrical depths. Review access, tool reach, pockets and setups separately."
            case .laser: "Sheet screening uses retained axial extrusions and axial through-cuts. Review kerf, stock choice and local web width separately."
            }
            return ["Wall and fit thresholds use authored Fitted Part values and unmodified extrusion thicknesses.",
                    processScope, "Interference uses shared solid volume at the current pose."]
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
            case .fittedPart, .extrude:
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
        case .extrude(let extrusion) where simpleStock(extrusion) && (extrusion.direction == .normal || extrusion.direction == .reverse):
            let unmodified = created.filter { model.active[$0]?.featureId == feature.id }
            return [belowMinimum(extrusion.distance, settings.minimumWall, subject: "extrusion thickness", kind: .extrusionThickness,
                                 title: "Extrusion thickness below threshold", feature: feature, bodies: unmodified,
                                 correction: .extrusionThickness, validRange: ModelLimits.positiveLength)].compactMap { $0 }
        case .hole(let hole) where settings.process == .cnc:
            let targets = feature.holeTargets.map(\.bodyId).filter { id in
                live.contains(id) && model.versions[BodyVersion(id, feature.id)] != nil
            }
            guard !targets.isEmpty else { return [] }
            return holeFindings(hole, on: targets, feature: feature, toolDiameter: settings.toolDiameter)
        default: return []
        }
    }

    private static func belowMinimum(_ value: Double, _ minimum: Double, subject: String, kind: Finding.Kind,
                                     title: String, feature: Feature, bodies: [CADID], correction: Correction.Kind,
                                     validRange: ClosedRange<Double>) -> Finding? {
        guard value < minimum, !bodies.isEmpty else { return nil }
        let change = validRange.contains(minimum) ? Correction(kind: correction, featureID: feature.id, value: minimum) : nil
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

    private static func screenFacets(_ bodies: [EvaluatedBody], names: [CADID: String], report: inout Report) throws {
        let angle = report.settings.overhangAngle
        let overhangNormal = -sin(angle * .pi / 180)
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
