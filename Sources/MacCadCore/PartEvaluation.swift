import OSLog
import Foundation
import MacCadSketch

public enum ModelDiagnostics {
    public enum Command: String { case sketch, extrude, revolve, cut, hole, boolean, fillet, chamfer, transform, stepImport, open, save }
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
    public fileprivate(set) var holeLayoutFrames: [CADID: SketchFrame] = [:]
    public fileprivate(set) var holeOutwardNormals: [CADID: SIMD3<Double>] = [:]
    public fileprivate(set) var patternCutDiagnostics: [CADID: CutPatternDiagnostics] = [:]
    public fileprivate(set) var active: [CADID: BodyVersion] = [:]
    public fileprivate(set) var versions: [BodyVersion: EvaluatedBody] = [:]
    fileprivate(set) var geometryFailures: [CADID: GeometryFailure] = [:]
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

    public var upstreamFailures: [BodyVersion: [Feature]] {
        guard states.values.contains(where: { $0.message != nil }) else { return [:] }
        let features = package.manifest.features
        let positions = Dictionary(uniqueKeysWithValues: features.enumerated().map { ($0.element.id, $0.offset) })
        var result: [BodyVersion: [Feature]] = [:]
        for (position, feature) in features.enumerated() where states[feature.id]?.message != nil {
            guard let target = feature.inputs.compactMap({ input -> BodyVersion? in
                if case .target(let target) = input { return target }
                return nil
            }).first, let retained = active[target.bodyId] else { continue }

            if retained == target {
                result[retained, default: []].append(feature)
            } else if versions[target] == nil, let producer = positions[retained.featureId],
                      producer < (positions[target.featureId] ?? position) {
                result[retained, default: []].append(feature)
            }
        }
        return result
    }

    /// The editable bodies available to a feature at its place in the history.
    public func bodies(before featureID: CADID) -> [EvaluatedBody] {
        let features = package.manifest.features
        guard let boundary = features.firstIndex(where: { $0.id == featureID }) else { return bodies }
        var available: [CADID: EvaluatedBody] = [:]
        for feature in features[..<boundary] where states[feature.id] == .valid {
            for input in feature.inputs {
                switch input {
                case .target(let version), .tool(let version): available[version.bodyId] = nil
                default: break
                }
            }
            for output in feature.outputs {
                if let body = versions[BodyVersion(output.bodyId, feature.id)] { available[output.bodyId] = body }
            }
        }
        return package.manifest.bodies.compactMap { available[$0.id] }
    }
    public func sketchVisible(_ id: CADID) -> Bool {
        if let preference = package.manifest.sketchVisibility[id.description] { return preference }
        return !package.manifest.features.contains { states[$0.id] == .valid && $0.inputs.contains(.profile(id)) }
    }

    fileprivate func target(_ version: BodyVersion) throws -> Solid {
        try targetBody(version).scene.solid
    }

    fileprivate enum Operand: String {
        case target, tool
        var field: ModelInputError.Field { self == .target ? .target : .tool }
    }

    fileprivate func targetBody(_ version: BodyVersion, role: Operand = .target) throws -> EvaluatedBody {
        guard active[version.bodyId] == version, let body = versions[version] else {
            if let consumed = consumers[version], let feature = package.manifest.features.first(where: { $0.id == consumed }) {
                throw GeometryFailure(.reference, "\(feature.name) already consumed the \(role.rawValue) body version.",
                                      fields: role.field)
            }
            let message = unavailableBodyMessage(version, fallback: "The \(role.rawValue) body version is unavailable.")
            throw GeometryFailure(.reference, message, fields: role.field)
        }
        return body
    }

    fileprivate func unavailableBodyMessage(_ version: BodyVersion, fallback: String) -> String {
        guard states[version.featureId] == .valid,
              let producer = package.manifest.features.first(where: { $0.id == version.featureId }),
              producer.outputs.contains(where: { $0.disposition == .create && $0.bodyId == version.bodyId }) else { return fallback }
        let mode: ExtrudeParameters.Mode? = switch producer.parameters {
        case .extrude(let parameters): parameters.mode
        case .revolve(let parameters): parameters.mode
        default: nil
        }
        guard let mode, mode != .newBody else { return fallback }
        let name = package.manifest.bodies.first(where: { $0.id == version.bodyId })?.name ?? "The created body"
        return "\(name) is unavailable while \(producer.name) uses \(mode.title)."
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

    fileprivate mutating func reuse(_ feature: Feature, from previous: PartEvaluation) -> Bool {
        var target: BodyVersion?
        var tool: BodyVersion?
        for input in feature.inputs {
            switch input {
            case .target(let version):
                guard active[version.bodyId] == version else { return false }
                target = version
            case .tool(let version):
                guard active[version.bodyId] == version else { return false }
                tool = version
            default:
                break
            }
        }
        if case .sketch = feature.parameters {
            guard let solved = previous.sketches[feature.id] else { return false }
            sketches[feature.id] = solved
        } else {
            if case .importSTEP(_, let parts) = feature.parameters {
                guard parts.allSatisfy({ package.geometry[$0.payloadPath] == previous.package.geometry[$0.payloadPath] }) else {
                    return false
                }
            }
            let produced = feature.outputs.compactMap { previous.versions[BodyVersion($0.bodyId, feature.id)] }
            guard !produced.isEmpty else { return false }
            publish(produced, replacing: target, consuming: tool, by: feature.id)
        }
        holeLayoutFrames[feature.id] = previous.holeLayoutFrames[feature.id]
        holeOutwardNormals[feature.id] = previous.holeOutwardNormals[feature.id]
        patternCutDiagnostics[feature.id] = previous.patternCutDiagnostics[feature.id]
        states[feature.id] = .valid
        return true
    }
}

public struct PartEvaluator: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public let geometry: GeometryService
    public init(geometry: GeometryService) { self.geometry = geometry }

    public func evaluate(_ package: PartPackage) async throws -> PartEvaluation {
        try await evaluate(package, reusing: nil)
    }

    func evaluate(_ package: PartPackage, reusing previous: PartEvaluation?,
                  validatingRequiredImports: Bool = false) async throws -> PartEvaluation {
        let span = Self.performance.beginInterval("Part recompute", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Part recompute", span) }
        // Suppressed imports still retain required payloads for future replay.
        let decodedImports: [String: Solid] = if validatingRequiredImports {
            try await decodeRequiredImports(in: package)
        } else {
            [:]
        }
        let cached = Dictionary(uniqueKeysWithValues: (previous?.package.manifest.features ?? []).map { ($0.id, $0) })
        var reused: Set<CADID> = []
        var result = PartEvaluation(package: package)
        for index in package.manifest.features.indices {
            try Task.checkCancellation()
            let feature = result.package.manifest.features[index]
            guard feature.enabled else { result.states[feature.id] = .suppressed; continue }
            // Reuse only geometry whose inputs were also reused. Active targets and
            // consumed tools must still match at this point in the new history.
            if let previous, let old = cached[feature.id], old.enabled,
               previous.states[feature.id] == .valid, old.parameters == feature.parameters,
               old.requiresExplicitTangentEdges == feature.requiresExplicitTangentEdges,
               old.inputs == feature.inputs, old.outputs == feature.outputs,
               feature.inputs.compactMap(\.producer).allSatisfy(reused.contains),
               result.reuse(feature, from: previous) {
                reused.insert(feature.id)
                continue
            }
            do {
                try await evaluate(feature, index: index, result: &result, decodedImports: decodedImports)
                result.states[feature.id] = .valid
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as GeometryFailure {
                result.geometryFailures[feature.id] = failure
                if failure.kind == .reference {
                    ModelDiagnostics.failure(feature.command, .evaluate, .missingReference)
                    result.states[feature.id] = .blocked(failure.message)
                } else {
                    ModelDiagnostics.failure(feature.command, .evaluate, failure.kind == .kernel ? .kernel : .badInput)
                    result.states[feature.id] = .failed(failure.message)
                }
            } catch {
                ModelDiagnostics.failure(feature.command, .evaluate, .kernel)
                result.states[feature.id] = .failed(error.localizedDescription)
            }
        }
        return result
    }

    private func decodeRequiredImports(in package: PartPackage) async throws -> [String: Solid] {
        var decoded: [String: Solid] = [:]
        for payload in package.manifest.payloads where payload.purpose == .importedBRep {
            try Task.checkCancellation()
            guard let data = package.geometry[payload.path] else {
                throw GeometryFailure(.file, "The imported geometry payload \(payload.path) is missing.")
            }
            do {
                decoded[payload.path] = try await geometry.decodeBRep(data, requiringSingleSolid: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw GeometryFailure(.file, "Could not read the imported geometry payload \(payload.path). \(error.localizedDescription)")
            }
        }
        return decoded
    }

    private func evaluate(_ feature: Feature, index: Int, result: inout PartEvaluation,
                          decodedImports: [String: Solid]) async throws {
        switch feature.parameters {
        case .sketch(let sketch):
            let frame: SketchFrame
            var draft = sketch.draft
            switch feature.inputs.first {
            case .datum(let plane): frame = SketchFrame(plane)
            case .face(let version, let key):
                guard let support = result.versions[version] else {
                    let message = result.unavailableBodyMessage(version, fallback: "The support body is unavailable.")
                    throw GeometryFailure(.reference, message, fields: .support)
                }
                frame = try await geometry.frame(of: key, on: support.scene.solid, preserving: sketch.frame)
                draft.coordinateSpace = .planarFace
            default: throw GeometryFailure(.invalidInput, "Select a sketch plane.")
            }
            let solution = try SketchSolver().solve(draft)
            guard solution.status.accepted else {
                ModelDiagnostics.failure(.sketch, .solve, .solver)
                throw SketchError.invalid(solution.status.rawValue)
            }
            result.sketches[feature.id] = EvaluatedSketch(frame: frame, solution: solution)
        case .extrude(let parameters):
            let target = try sweepTarget(feature, mode: parameters.mode, in: result)
            let sketch = try profile(feature, in: result)
            let range = parameters.sweepRange(frame: sketch.frame, target: target?.scene.properties)
            let solids = try await geometry.extrude(sketch.solution.sketch, frame: sketch.frame,
                                                    start: range.start, distance: range.distance,
                                                    mode: parameters.mode, extent: parameters.extent,
                                                    outputs: parameters.mode == .newBody ? feature.outputs : [])
            try await publishSweep(solids, mode: parameters.mode, target: target, feature: feature, index: index, result: &result,
                                   pattern: parameters.pattern.map { ($0, sketch.frame) })
        case .revolve(let parameters):
            let target = try sweepTarget(feature, mode: parameters.mode, in: result)
            let sketch = try profile(feature, in: result)
            let solids = try await geometry.revolve(sketch.solution.sketch, frame: sketch.frame,
                                                    axis: parameters.axisEntityId, angle: parameters.angle,
                                                    mode: parameters.mode,
                                                    outputs: parameters.mode == .newBody ? feature.outputs : [])
            try await publishSweep(solids, mode: parameters.mode, target: target, feature: feature, index: index, result: &result)
        case .hole(let parameters):
            guard case .target(let version) = feature.inputs.first,
                  case .face(let support, let key) = feature.inputs.dropFirst().first,
                  support == version else {
                throw GeometryFailure(.reference, "Select a planar face on the target body.")
            }
            let body = try result.targetBody(version)
            let target = body.scene.solid
            let frames = try await geometry.holeFrames(of: key, on: target, preserving: parameters)
            result.holeLayoutFrames[feature.id] = frames.layout
            result.holeOutwardNormals[feature.id] = frames.cutter.normal
            if parameters.requiresCenterOnFace,
               try await geometry.contains(frames.cutter.origin, onPlanarFace: key, of: target) == false {
                throw GeometryFailure(.invalidInput, "Place the hole center on the selected face.", fields: .centerX, .centerY)
            }
            let length: Double
            switch parameters.depth {
            case .blind(let depth):
                length = depth
            case .throughAll:
                let through = ExtrudeParameters(distance: 1, direction: .reverse, mode: .cut, extent: .throughAll)
                let inward = -through.sweepRange(frame: frames.cutter, target: body.scene.properties).distance
                length = max(inward, (parameters.seat?.depth ?? 0) + 0.01)
            }
            let cutter = try await geometry.holeTool(parameters, frame: frames.cutter, length: length, id: feature.id)
            let solid: Solid
            if let circle = parameters.coincidentCircularPattern {
                solid = try await geometry.cut(target, coincidentHole: cutter, positions: circle.count)
            } else if let pattern = parameters.pattern {
                solid = try await geometry.cut(target, with: [cutter], pattern: pattern, frame: frames.layout)
            } else {
                solid = try await geometry.cut(target, with: [cutter])
            }
            try await publishUpdate(solid, of: version, feature, index, &result)
            if parameters.pattern != nil {
                result.patternCutDiagnostics[feature.id] = geometry.cutPatternDiagnostics(of: solid)
            }
        case .boolean(let operation):
            guard case .target(let version) = feature.inputs.first,
                  case .tool(let tool) = feature.inputs.dropFirst().first, tool.bodyId != version.bodyId else {
                throw GeometryFailure(.invalidInput, "Select distinct target and tool bodies.")
            }
            let target = try result.target(version)
            let toolBody = try result.targetBody(tool, role: .tool)
            let solid = try await geometry.cut(target, with: [toolBody.scene.solid], joining: operation == .union)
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
                    throw GeometryFailure(.reference, "The selected edge belongs to a different body version.", fields: .edges)
                }
                return key
            }
            let chamfer = if case .chamfer = feature.parameters { true } else { false }
            let rounded = try await geometry.fillet(solid, edges: keys, radius: radius, chamfer: chamfer,
                                                    requiresExplicitTangentEdges: feature.requiresExplicitTangentEdges)
            try await publishUpdate(rounded, of: version, feature, index, &result)
        case .importSTEP(_, let parts):
            var produced: [EvaluatedBody] = []
            for part in parts {
                let solid: Solid
                if let decoded = decodedImports[part.payloadPath] {
                    solid = decoded
                } else {
                    guard let data = result.package.geometry[part.payloadPath] else {
                        throw GeometryFailure(.file, "An imported shape payload is missing.")
                    }
                    solid = try await geometry.decodeBRep(data, requiringSingleSolid: true)
                }
                let scene = try await geometry.scene(for: solid)
                produced.append(EvaluatedBody(version: BodyVersion(part.bodyId, feature.id), scene: scene, rgba: part.rgba))
            }
            result.publish(produced, replacing: nil, by: feature.id)
        }
    }

    private func profile(_ feature: Feature, in result: PartEvaluation) throws -> EvaluatedSketch {
        guard case .profile(let profile) = feature.inputs.first, let sketch = result.sketches[profile] else {
            throw GeometryFailure(.reference, "The profile sketch is unavailable.", fields: .profile)
        }
        return sketch
    }

    private func sweepTarget(_ feature: Feature, mode: ExtrudeParameters.Mode, in result: PartEvaluation) throws -> EvaluatedBody? {
        guard mode != .newBody else { return nil }
        guard case .target(let version) = feature.inputs.dropFirst().first else {
            throw GeometryFailure(.reference, "Select a target body.", fields: .target)
        }
        return try result.targetBody(version)
    }

    private func publishSweep(_ solids: [GeometryService.ExtrudedBody], mode: ExtrudeParameters.Mode, target: EvaluatedBody?,
                              feature: Feature, index: Int, result: inout PartEvaluation,
                              pattern: (CutPattern, SketchFrame)? = nil) async throws {
        if let target {
            let tools = solids.map(\.solid)
            let solid: Solid
            if let (grid, frame) = pattern {
                solid = try await geometry.cut(target.scene.solid, with: tools, pattern: grid, frame: frame)
            } else {
                solid = try await geometry.cut(target.scene.solid, with: tools, joining: mode == .join)
            }
            try await publishUpdate(solid, of: target.version, feature, index, &result)
            if pattern != nil {
                result.patternCutDiagnostics[feature.id] = geometry.cutPatternDiagnostics(of: solid)
            }
        } else {
            var outputs = feature.outputs
            var newRecords: [BodyRecord] = []
            var produced: [EvaluatedBody] = []
            for item in solids {
                let priorIndex = outputs.firstIndex { $0.provenanceKey == item.profileKey }
                let prior = priorIndex.map { outputs[$0] }
                let output = FeatureOutput(prior?.bodyId ?? CADID(), .create, item.profileKey,
                                           sweepCaps: prior?.sweepCaps ?? item.sweepCaps)
                if let priorIndex {
                    outputs[priorIndex] = output
                } else {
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
        var outputs = feature.outputs.filter { $0.disposition == .create }
        outputs.append(FeatureOutput(target.bodyId, .update, "target/\(target.bodyId)"))
        result.package.manifest.features[index].outputs = outputs
        result.publish([updated], replacing: target, consuming: tool, by: feature.id)
    }
}

private extension Feature {
    var command: ModelDiagnostics.Command {
        switch parameters {
        case .sketch: return .sketch
        case .extrude(let p): return p.mode == .cut ? .cut : .extrude
        case .revolve: return .revolve
        case .hole: return .hole
        case .boolean: return .boolean
        case .chamfer: return .chamfer
        case .transform: return .transform
        case .fillet: return .fillet
        case .importSTEP: return .stepImport
        }
    }
}
