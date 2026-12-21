import Foundation
import MacCadCore
import MacCadSketch

struct WorkflowRecording {
    typealias Object = ModelingWorkflow.Object
    private(set) var steps: [Object] = []
    private var bindings: [String: Object] = [:]

    /// Captures a committed native edit. Geometry registered by another command remains an external reference.
    mutating func capture(from previous: PartEvaluation, to current: PartEvaluation, authoredFeature: CADID?) throws -> String? {
        let before = previous.package.manifest, after = current.package.manifest
        let oldIDs = before.features.map(\.id), newIDs = after.features.map(\.id)
        var edited = self
        var skipped: String?
        if before.parameters != after.parameters {
            let parameters = try Self.json(after.parameters ?? [])
            try edited.add(.setParameters, ["parameters": parameters])
        } else if oldIDs != newIDs {
            skipped = try edited.captureHistoryChange(before: before.features, after: after.features, in: current)
        } else {
            let changes = zip(before.features, after.features).filter { !Self.sameAuthoredFeature($0, $1) }
            let authored = changes.first(where: { $1.id == authoredFeature }) ?? (changes.count == 1 ? changes.first : nil)
            if let (old, updated) = authored {
                if !updated.isRecordable || (updated.enabled && current.states[updated.id] != .valid) {
                    skipped = "A feature change could not be recorded."
                } else if old.enabled != updated.enabled && Self.sameAuthoredFeature(old, updated, comparingEnabled: false) {
                    try edited.add(.editFeature, ["action": updated.enabled ? "restore" : "suppress", "featureID": updated.id.description])
                } else {
                    try edited.add(.editFeature, ["action": "replace", "featureID": updated.id.description,
                                                   "feature": Self.template(for: updated)])
                    edited.bindCreatedOutputs(updated.outputs.filter { output in !old.outputs.contains { $0.bodyId == output.bodyId } })
                }
            } else if !changes.isEmpty {
                skipped = "This combined feature edit was outside the recorded command set."
            }
        }

        if before.displayLengthUnit != after.displayLengthUnit {
            try edited.add(.setUnits, ["unit": after.displayLengthUnit.rawValue])
        }
        let oldBodies = Dictionary(uniqueKeysWithValues: before.bodies.map { ($0.id, $0) })
        func setFinish(_ preset: BodyAppearancePreset, in args: inout Object) {
            if case .custom(let f) = preset {
                var custom: Object = ["hex": f.hex, "metallic": f.metallic, "roughness": f.roughness]
                custom["texture"] = f.texture?.rawValue; custom["grainScale"] = f.grainScale; custom["grainAngleDegrees"] = f.grainAngleDegrees
                custom["opacity"] = f.opacity; custom["reflectivity"] = f.reflectivity
                args["customFinish"] = custom
            } else { args["appearance"] = preset.rawValue }
        }
        // Record a finish sweep as one command per color and set of targets.
        var finishOrder: [BodyAppearancePreset] = []
        var byFinish: [BodyAppearancePreset: [String]] = [:]
        for body in after.bodies where current.active[body.id] != nil {
            guard let prior = oldBodies[body.id], prior != body else { continue }
            if body.faceFinishes != prior.faceFinishes {
                for key in Set(body.faceFinishes.keys).union(prior.faceFinishes.keys).sorted()
                    where body.faceFinishes[key] != prior.faceFinishes[key] {
                    var change: Object = ["body": body.id.description, "faceReference": key]
                    if let coating = body.faceFinishes[key] { setFinish(coating, in: &change) }
                    else { change["clearFaceFinish"] = true }
                    try edited.add(.setBody, change)
                }
                if body.name == prior.name && body.visible == prior.visible && body.appearance == prior.appearance { continue }
            }
            var args: Object = ["body": body.id.description]
            if body.name != prior.name { args["name"] = body.name }
            if body.visible != prior.visible { args["visible"] = body.visible }
            if body.appearance != prior.appearance {
                if body.name == prior.name && body.visible == prior.visible {
                    if byFinish[body.appearance] == nil { finishOrder.append(body.appearance) }
                    byFinish[body.appearance, default: []].append(body.id.description)
                    continue
                }
                setFinish(body.appearance, in: &args)
            }
            try edited.add(.setBody, args)
        }
        for preset in finishOrder {
            var targets = (byFinish[preset] ?? [])[...]
            while let first = targets.popFirst() {
                var args: Object = ["body": first]
                let rest = targets.prefix(255)
                if !rest.isEmpty { args["additionalBodies"] = Array(rest) }
                targets = targets.dropFirst(rest.count)
                setFinish(preset, in: &args)
                try edited.add(.setBody, args)
            }
        }
        for feature in after.features where before.sketchVisibility[feature.id.description] != after.sketchVisibility[feature.id.description] {
            guard case .sketch = feature.parameters else { continue }
            try edited.add(.setSketchVisibility, ["sketch": feature.id.description,
                                                  "visible": current.sketchVisible(feature.id)])
        }
        if before.assemblyConfiguration != after.assemblyConfiguration || before.configurations != after.configurations {
            skipped = "Assembly joints and configuration settings are outside the recorded command set."
        }
        self = edited
        return skipped
    }

    private mutating func captureHistoryChange(before: [Feature], after: [Feature], in current: PartEvaluation) throws -> String? {
        let oldIDs = before.map(\.id), newIDs = after.map(\.id)
        if after.count == before.count + 1, Array(newIDs.dropLast()) == oldIDs, let feature = after.last {
            guard feature.isRecordable, current.states[feature.id] == .valid else { return "An unavailable or imported feature was skipped." }
            try add(.editFeature, ["action": "append", "feature": Self.template(for: feature)])
            let step = steps.count - 1
            bindings[feature.id.description] = Self.reference(step, path: ["featureID"])
            bindCreatedOutputs(feature.outputs)
            return nil
        }
        if before.count == after.count + 1,
           let firstDifference = oldIDs.indices.first(where: { !newIDs.indices.contains($0) || newIDs[$0] != oldIDs[$0] }),
           oldIDs.enumerated().filter({ $0.offset != firstDifference }).map(\.element) == newIDs,
           before[firstDifference].isRecordable {
            try add(.editFeature, ["action": "delete", "featureID": oldIDs[firstDifference].description])
            return nil
        }
        if let old = zip(oldIDs, newIDs).first(where: { $0 != $1 }), oldIDs.count == newIDs.count {
            // At the first mismatch, either the earlier feature moved down or the later feature moved up.
            for candidate in [old.0, old.1] {
                guard let source = oldIDs.firstIndex(of: candidate), let destination = newIDs.firstIndex(of: candidate),
                      before[source].isRecordable else { continue }
                var rebuilt = oldIDs
                rebuilt.insert(rebuilt.remove(at: source), at: destination)
                if rebuilt == newIDs {
                    try add(.editFeature, ["action": "move", "featureID": candidate.description, "index": destination])
                    return nil
                }
            }
        }
        return "This history change was outside the recorded command set."
    }

    private static func sameAuthoredFeature(_ old: Feature, _ new: Feature, comparingEnabled: Bool = true) -> Bool {
        old.id == new.id && old.name == new.name && (!comparingEnabled || old.enabled == new.enabled)
            && old.inputs == new.inputs && old.parameters == new.parameters && old.expressions == new.expressions
    }

    private static func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    private static func template(for feature: Feature) throws -> Object {
        guard var payload = try json(feature) as? Object else { throw MCPFailure("The recorded feature is unavailable.") }
        payload.removeValue(forKey: "id"); payload.removeValue(forKey: "outputs")
        return payload
    }

    private mutating func add(_ command: MacCadModelingPlan.Command, _ arguments: Object) throws {
        steps.append(["command": command.rawValue, "arguments": substitute(arguments, authoredText: false)])
        guard steps.count <= MacCadModelingPlan.maximumSteps,
              try JSONSerialization.data(withJSONObject: steps).count <= MacCadModelingPlan.maximumBytes else {
            throw MCPFailure("The recording reached its size limit. Save these steps and start a shorter recording.")
        }
    }

    private static func reference(_ step: Int, path: [Any]) -> Object { ["$result": ["step": step, "path": path]] }

    private mutating func bindCreatedOutputs(_ outputs: [FeatureOutput]) {
        for output in outputs where output.disposition == .create {
            let key = substitute(output.provenanceKey, authoredText: false)
            bindings[output.bodyId.description] = Self.reference(steps.count - 1, path: ["outputIDs", key])
        }
    }

    private func substitute(_ value: Any, authoredText: Bool) -> Any {
        if let object = value as? Object {
            return object.reduce(into: Object()) { output, field in
                let (key, value) = field
                output[key] = substitute(value, authoredText: authoredText || ["name", "formula", "text", "expression"].contains(key))
            }
        }
        if let array = value as? [Any] { return array.map { substitute($0, authoredText: authoredText) } }
        guard let text = value as? String else { return value }
        if !authoredText {
            if let direct = bindings[text.lowercased()] { return direct }
            var segments: [Any] = []
            var cursor = text.startIndex
            for match in text.matches(of: #/[A-Fa-f0-9]{8}-(?:[A-Fa-f0-9]{4}-){3}[A-Fa-f0-9]{12}/#) {
                guard let reference = bindings[match.output.lowercased()] else { continue }
                if cursor != match.range.lowerBound { segments.append(Self.literal(String(text[cursor..<match.range.lowerBound]))) }
                segments.append(reference)
                cursor = match.range.upperBound
            }
            if !segments.isEmpty {
                if cursor != text.endIndex { segments.append(Self.literal(String(text[cursor...]))) }
                return ["$join": segments]
            }
        }
        return Self.literal(text)
    }

    private static func literal(_ text: String) -> Any { text.hasPrefix("$") ? ["$literal": text] : text }
}

private extension Feature {
    var isRecordable: Bool { if case .importSTEP = parameters { false } else { true } }
}
