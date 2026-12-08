import OSLog
import Foundation
import MacCadSketch

public enum ModelDiagnostics {
    public enum Command: String { case sketch, extrude, revolve, cut, boolean, fillet, chamfer, transform, stepImport, open, save }
    public enum Phase: String { case solve, evaluate, read, write }
    public enum Code: String { case badInput, missingReference, kernel, file, solver }
    private static let log = Logger(subsystem: "org.maccad.app", category: "commands")
    public static func failure(_ command: Command, _ phase: Phase, _ code: Code) {
        log.error("command=\(command.rawValue, privacy: .public) phase=\(phase.rawValue, privacy: .public) code=\(code.rawValue, privacy: .public)")
    }
}

public enum FeatureState: Equatable, Sendable {
    case valid, suppressed, failed(String), blocked(String)
    public var message: String? {
        switch self {
        case .failed(let message), .blocked(let message): return message
        default: return nil
        }
    }
    public var title: String {
        switch self {
        case .valid: return "Valid"
        case .suppressed: return "Suppressed"
        case .failed: return "Failed"
        case .blocked: return "Blocked"
        }
    }
}

public struct EvaluatedBody: Identifiable, Sendable {
    public let version: BodyVersion
    public let scene: SolidScene
    public let rgba: [Double]?
    public init(version: BodyVersion, scene: SolidScene, rgba: [Double]? = nil) {
        self.version = version
        self.scene = scene
        self.rgba = rgba
    }
    public var id: CADID { version.bodyId }
}

public struct EvaluatedSketch: Sendable {
    public let frame: SketchFrame
    public let solution: SketchSolution
}

public struct PartEvaluation: Sendable {
    public fileprivate(set) var package: PartPackage
    public fileprivate(set) var states: [CADID: FeatureState] = [:]
    public fileprivate(set) var sketches: [CADID: EvaluatedSketch] = [:]
    public fileprivate(set) var active: [CADID: BodyVersion] = [:]
    public fileprivate(set) var versions: [BodyVersion: EvaluatedBody] = [:]
    private var consumers: [BodyVersion: CADID] = [:]

    public init(package: PartPackage) { self.package = package }
    mutating func reidentify(_ id: CADID) { package.manifest.reidentify(id) }
    mutating func setRevision(_ revision: UInt64) { package.manifest.revision = revision }

    public var bodies: [EvaluatedBody] {
        package.manifest.bodies.compactMap { active[$0.id].flatMap { versions[$0] } }
    }
    public var visibleBodies: [EvaluatedBody] {
        package.manifest.bodies.filter(\.visible).compactMap { active[$0.id].flatMap { versions[$0] } }
    }
    public func sketchVisible(_ id: CADID) -> Bool {
        if let preference = package.manifest.sketchVisibility[id.description] { return preference }
        return !package.manifest.features.contains { states[$0.id] == .valid && $0.inputs.contains(.profile(id)) }
    }

    fileprivate func target(_ version: BodyVersion) throws -> Solid {
        guard active[version.bodyId] == version, let body = versions[version] else {
            if let consumed = consumers[version], let feature = package.manifest.features.first(where: { $0.id == consumed }) {
                throw GeometryFailure(.reference, "\(feature.name) already consumed the target body version.")
            }
            throw GeometryFailure(.reference, "The target body version is unavailable.")
        }
        return body.scene.solid
    }

    fileprivate mutating func publish(_ produced: [EvaluatedBody], replacing target: BodyVersion?, consuming tool: BodyVersion? = nil, by feature: CADID) {
        for version in [target, tool].compactMap({ $0 }) {
            active[version.bodyId] = nil
            consumers[version] = feature
        }
        for body in produced {
            versions[body.version] = body
            active[body.id] = body.version
        }
    }
}

public struct PartEvaluator: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public let geometry: GeometryService
    public init(geometry: GeometryService) { self.geometry = geometry }

    public func evaluate(_ package: PartPackage) async throws -> PartEvaluation {
        let span = Self.performance.beginInterval("Part recompute", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Part recompute", span) }
        var result = PartEvaluation(package: package)
        for index in package.manifest.features.indices {
            try Task.checkCancellation()
            let feature = result.package.manifest.features[index]
            guard feature.enabled else { result.states[feature.id] = .suppressed; continue }
            do {
                try await evaluate(feature, index: index, result: &result)
                result.states[feature.id] = .valid
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as GeometryFailure where failure.kind == .reference {
                ModelDiagnostics.failure(feature.command, .evaluate, .missingReference)
                result.states[feature.id] = .blocked(failure.message)
            } catch {
                ModelDiagnostics.failure(feature.command, .evaluate, .kernel)
                result.states[feature.id] = .failed(error.localizedDescription)
            }
        }
        return result
    }

    private func evaluate(_ feature: Feature, index: Int, result: inout PartEvaluation) async throws {
        switch feature.parameters {
        case .sketch(let sketch):
            let frame: SketchFrame
            switch feature.inputs.first {
            case .datum(let plane): frame = SketchFrame(plane)
            case .face(let version, let key):
                guard let support = result.versions[version] else {
                    throw GeometryFailure(.reference, "The support body is unavailable.")
                }
                frame = try await geometry.frame(of: key, on: support.scene.solid, preserving: sketch.frame)
            default: throw GeometryFailure(.invalidInput, "Select a sketch plane.")
            }
            let solution = try SketchSolver().solve(sketch.draft)
            guard solution.status.accepted else {
                ModelDiagnostics.failure(.sketch, .solve, .solver)
                throw SketchError.invalid(solution.status.rawValue)
            }
            result.sketches[feature.id] = EvaluatedSketch(frame: frame, solution: solution)
        case .extrude(let parameters):
            let sketch = try profile(feature, in: result)
            let start = parameters.direction == .symmetric ? -parameters.distance / 2 : 0
            let length = parameters.direction == .reverse ? -parameters.distance : parameters.distance
            let solids = try await geometry.extrude(sketch.solution.sketch, frame: sketch.frame, start: start, distance: length)
            try await publishSweep(solids, mode: parameters.mode, feature: feature, index: index, result: &result)
        case .revolve(let parameters):
            let sketch = try profile(feature, in: result)
            let solids = try await geometry.revolve(sketch.solution.sketch, frame: sketch.frame,
                                                    axis: parameters.axisEntityId, angle: parameters.angle)
            try await publishSweep(solids, mode: parameters.mode, feature: feature, index: index, result: &result)
        case .boolean(let operation):
            guard case .target(let version) = feature.inputs.first,
                  case .tool(let tool) = feature.inputs.dropFirst().first, tool.bodyId != version.bodyId else {
                throw GeometryFailure(.invalidInput, "Select distinct target and tool bodies.")
            }
            let solid = try await geometry.cut(result.target(version), with: [result.target(tool)], joining: operation == .union)
            try await publishUpdate(solid, of: version, feature, index, &result, tool: tool)
        case .transform(let transform):
            guard case .target(let version) = feature.inputs.first else {
                throw GeometryFailure(.invalidInput, "Select the body to move.")
            }
            let solid = try await geometry.transform(result.target(version), by: transform)
            try await publishUpdate(solid, of: version, feature, index, &result)
        case .fillet(let radius), .chamfer(let radius):
            guard case .target(let version) = feature.inputs.first else {
                throw GeometryFailure(.invalidInput, "Select the body whose edges you want to modify.")
            }
            let solid = try result.target(version)
            let keys = try feature.inputs.dropFirst().map { input in
                guard case .edge(let owner, let key) = input, owner == version else {
                    throw GeometryFailure(.reference, "The selected edge belongs to a different body version.")
                }
                return key
            }
            let chamfer = if case .chamfer = feature.parameters { true } else { false }
            let rounded = try await geometry.fillet(solid, edges: keys, radius: radius, chamfer: chamfer)
            try await publishUpdate(rounded, of: version, feature, index, &result)
        case .importSTEP(_, let parts):
            var produced: [EvaluatedBody] = []
            for part in parts {
                guard let data = result.package.geometry[part.payloadPath] else {
                    throw GeometryFailure(.file, "An imported shape payload is missing.")
                }
                let solid = try await geometry.decodeBRep(data)
                let scene = try await geometry.scene(for: solid)
                produced.append(EvaluatedBody(version: BodyVersion(part.bodyId, feature.id), scene: scene, rgba: part.rgba))
            }
            result.publish(produced, replacing: nil, by: feature.id)
        }
    }

    private func profile(_ feature: Feature, in result: PartEvaluation) throws -> EvaluatedSketch {
        guard case .profile(let profile) = feature.inputs.first, let sketch = result.sketches[profile] else {
            throw GeometryFailure(.reference, "The profile sketch is unavailable.")
        }
        return sketch
    }

    private func publishSweep(_ solids: [GeometryService.ExtrudedBody], mode: ExtrudeParameters.Mode,
                              feature: Feature, index: Int, result: inout PartEvaluation) async throws {
        if mode != .newBody {
            guard case .target(let version) = feature.inputs.dropFirst().first else {
                throw GeometryFailure(.invalidInput, "Select a target body.")
            }
            let solid = try await geometry.cut(result.target(version), with: solids.map(\.solid), joining: mode == .join)
            try await publishUpdate(solid, of: version, feature, index, &result)
        } else {
            var outputs = feature.outputs
            var newRecords: [BodyRecord] = []
            var produced: [EvaluatedBody] = []
            for item in solids {
                let output: FeatureOutput
                if let prior = outputs.first(where: { $0.provenanceKey == item.profileKey }) { output = prior }
                else {
                    output = FeatureOutput(CADID(), .create, item.profileKey)
                    outputs.append(output)
                    newRecords.append(BodyRecord(id: output.bodyId,
                                                 name: "Body \(result.package.manifest.bodies.count + newRecords.count + 1)"))
                }
                let scene = try await geometry.scene(for: item.solid)
                produced.append(EvaluatedBody(version: BodyVersion(output.bodyId, feature.id), scene: scene))
            }
            result.package.manifest.bodies += newRecords
            result.package.manifest.features[index].outputs = outputs
            result.publish(produced, replacing: nil, by: feature.id)
        }
    }

    private func publishUpdate(_ solid: Solid, of target: BodyVersion, _ feature: Feature,
                               _ index: Int, _ result: inout PartEvaluation, tool: BodyVersion? = nil) async throws {
        let scene = try await geometry.scene(for: solid)
        let updated = EvaluatedBody(version: BodyVersion(target.bodyId, feature.id), scene: scene, rgba: result.versions[target]?.rgba)
        result.package.manifest.features[index].outputs = [FeatureOutput(target.bodyId, .update, "target/\(target.bodyId)")]
        result.publish([updated], replacing: target, consuming: tool, by: feature.id)
    }
}

private extension Feature {
    var command: ModelDiagnostics.Command {
        switch parameters {
        case .sketch: return .sketch
        case .extrude(let p): return p.mode == .cut ? .cut : .extrude
        case .revolve: return .revolve
        case .boolean: return .boolean
        case .chamfer: return .chamfer
        case .transform: return .transform
        case .fillet: return .fillet
        case .importSTEP: return .stepImport
        }
    }
}
