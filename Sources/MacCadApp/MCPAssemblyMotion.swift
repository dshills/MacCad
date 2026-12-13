import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func motionList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        var motions: [Object] = []
        for joint in manifest.assemblyJoints where joint.kind != .fixed {
            var item: Object = [
                "motionID": joint.id.description, "name": joint.name, "kind": joint.kind.rawValue,
                "position": joint.position, "unit": joint.kind == .slider ? "mm" : "rad",
                "minimum": joint.minimum, "maximum": joint.maximum,
                "parentBodyID": joint.parent.bodyID.description, "childBodyID": joint.child.bodyID.description
            ]
            item["diagnostic"] = part.assembly.diagnostics[joint.id]
            if let lead = joint.leadMMPerTurn {
                item["leadMMPerTurn"] = lead
                item["axialOffsetMM"] = joint.axialOffset(at: joint.position)
            }
            motions.append(item)
        }
        for drive in manifest.screwDrives {
            var item = screwDriveSummary(drive, in: part)
            item["motionID"] = item.removeValue(forKey: "id")
            item["position"] = item.removeValue(forKey: "angle")
            item["kind"] = "screwDrive"
            motions.append(item)
        }
        return ["revision": manifest.revision, "motions": motions]
    }

    struct MotionChange {
        let id: CADID
        let unit: String
        let configuration: AssemblyConfiguration
        let movingBodyIDs: Set<CADID>
        let receipt: Object
    }

    // Both travel checks and previews resolve the same absolute target against their own evaluation.
    func motionChange(_ args: Arguments, in part: PartEvaluation) throws -> MotionChange {
        let id: CADID = try args.required("motionID")
        let target: Double = try args.required("target")
        let manifest = part.package.manifest
        var configuration = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        var receipt: Object = ["motionID": id.description, "position": target]
        let unit: String
        let moving: Set<CADID>
        if let index = configuration.drives.firstIndex(where: { $0.id == id }) {
            let drive = configuration.drives[index]
            configuration.drives[index] = try drive.withAngle(target)
            receipt["previousPosition"] = drive.angle
            receipt["nutPositionMM"] = try drive.travel(in: part).nutPosition(for: target)
            moving = AssemblyJoint.movingBodies(for: drive, with: configuration, in: part)
            unit = "rad"
        } else if let index = configuration.joints.firstIndex(where: { $0.id == id && $0.kind != .fixed }) {
            let joint = configuration.joints[index]
            configuration.joints[index] = try joint.withPosition(target)
            receipt["previousPosition"] = joint.position
            if let lead = joint.leadMMPerTurn {
                receipt["leadMMPerTurn"] = lead
                receipt["axialOffsetMM"] = joint.axialOffset(at: target)
            }
            moving = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: configuration, in: part)
            unit = joint.kind == .slider ? "mm" : "rad"
        } else {
            throw MCPFailure("Choose the ID of a saved hinge, slider, helical joint or screw drive from maccad_list_motions.")
        }
        receipt["unit"] = unit
        return MotionChange(id: id, unit: unit, configuration: configuration, movingBodyIDs: moving, receipt: receipt)
    }
}

extension MacCadMCP {
    private static var jointFace: Object {
        modelingObject(["body": string, "featureID": string, "reference": string], requiring: ["body", "featureID", "reference"])
    }

    static var jointEdgesTool: Tool {
        tool("get_joint_edges", "List usable orientation edges of an authored planar face. Directions are unit vectors in authored coordinates. The first option is automatic. Use reference for parentEdge or childEdge.",
             ["face": jointFace], requiring: ["face"], readOnly: true)
    }

    func jointEdges(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let face = try planarFace(Arguments(values: args.object("face")), in: part)
        let anchor = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key)
        let choices = try await anchor.clockingChoices(for: face.body, using: geometry)
        let items: [Object] = choices.map {
            ["reference": $0.id, "ordinal": Int($0.ordinal), "direction": [$0.direction.x, $0.direction.y, $0.direction.z]]
        }
        return ["revision": part.package.manifest.revision, "items": items]
    }

    private static var jointArguments: Object {
        return ["revision": integer, "name": string, "kind": choice(AssemblyJoint.Kind.allCases.map(\.rawValue)),
                "parent": jointFace, "child": jointFace, "parentEdge": string, "childEdge": string, "position": number,
                "minimum": number, "maximum": number, "leadMMPerTurn": number]
    }

    static var createJointTool: Tool {
        tool("create_joint", "Preview a fixed, hinge, slider or helical joint. Choose parent and child planar face selectors from maccad_get_topology in authored space. Optionally choose parentEdge and childEdge from maccad_get_joint_edges. Position and limits use radians for hinge and helical, mm for slider. Helical requires signed leadMMPerTurn along the parent normal. Defaults to 0 through 2π radians. Apply or cancel the plan.",
             jointArguments, requiring: ["revision", "name", "kind", "parent", "child"])
    }

    static var editJointTool: Tool {
        tool("edit_joint", "Preview changes to a saved joint by ID. Supply only changed fields. Anchor selectors use authored space. Set parentEdge or childEdge to an outer edge reference or auto to recalculate. A new kind resets position and limits to its defaults unless explicitly supplied. Switching to helical requires signed leadMMPerTurn. Apply or cancel the plan.",
             jointArguments.merging(["jointID": string]) { _, value in value }, requiring: ["revision", "jointID"])
    }

    private func jointSummary(_ joint: AssemblyJoint, in part: PartEvaluation) -> Object {
        func anchor(_ value: AssemblyJoint.Anchor) -> Object {
            var selector: Object = ["body": value.bodyID.description, "reference": value.faceKey]
            selector["featureID"] = part.active[value.bodyID]?.featureId.description
            return selector
        }
        var item: Object = ["id": joint.id.description, "name": joint.name, "kind": joint.kind.rawValue,
                            "parent": anchor(joint.parent), "child": anchor(joint.child)]
        item["parentEdge"] = joint.parent.clockingEdgeKey
        item["childEdge"] = joint.child.clockingEdgeKey
        if joint.kind != .fixed {
            item["unit"] = joint.kind.isAngular ? "rad" : "mm"
            item["position"] = joint.position
            item["minimum"] = joint.minimum
            item["maximum"] = joint.maximum
            if let lead = joint.leadMMPerTurn {
                item["leadMMPerTurn"] = lead
                item["axialOffsetMM"] = joint.axialOffset(at: joint.position)
            }
        }
        item["diagnostic"] = part.assembly.diagnostics[joint.id]
        return item
    }

    func jointList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        return ["revision": manifest.revision, "joints": manifest.assemblyJoints.map { jointSummary($0, in: part) }]
    }

    private func jointDefinition(_ args: Arguments, replacing prior: AssemblyJoint?,
                                 in part: PartEvaluation, geometry: GeometryService) async throws -> AssemblyJoint {
        func anchor(_ role: String, prior: AssemblyJoint.Anchor?) async throws -> AssemblyJoint.Anchor {
            let edge: String? = try args.optional(role + "Edge")
            let face: ResolvedFace
            if let prior, args.values[role] == nil {
                guard edge != nil else { return prior }
                face = ResolvedFace(body: try activeBody(prior.bodyID, in: part, authored: true), key: prior.faceKey)
            } else {
                face = try planarFace(Arguments(values: args.object(role)), in: part)
                if edge == nil, let prior, prior.bodyID == face.body.id, prior.faceKey == face.key { return prior }
            }
            let value = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key,
                                                 clockingEdgeKey: edge == "auto" ? nil : edge)
            return try await value.capturingClocking(for: face.body, using: geometry)
        }
        guard let kind: AssemblyJoint.Kind = try args.optional("kind") ?? prior?.kind,
              let name: String = try args.optional("name") ?? prior?.name else {
            throw MCPFailure("Choose a joint type and name.")
        }
        let existing = kind == prior?.kind ? prior : nil
        let defaults = kind.defaultTravelRange
        let parent = try await anchor("parent", prior: prior?.parent)
        let child = try await anchor("child", prior: prior?.child)
        return try AssemblyJoint(id: prior?.id ?? CADID(), name: name, kind: kind, parent: parent, child: child,
                                 position: args.optional("position") ?? existing?.position ?? 0,
                                 minimum: args.optional("minimum") ?? existing?.minimum ?? defaults.lowerBound,
                                 maximum: args.optional("maximum") ?? existing?.maximum ?? defaults.upperBound,
                                 leadMMPerTurn: args.optional("leadMMPerTurn") ?? existing?.leadMMPerTurn)
    }

    func jointStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory,
                   geometry: GeometryService) async throws -> Object {
        let before = history.current
        let manifest = before.package.manifest
        var joints = manifest.assemblyJoints
        let index: Int?
        if command == .createJoint {
            index = nil
        } else {
            let id: CADID = try args.required("jointID")
            guard let match = joints.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Choose a saved joint from maccad_list_joints.")
            }
            index = match
        }
        let prior = index.map { joints[$0] }
        let candidate: PartHistory.Candidate
        var affected = Set<CADID>()
        if let prior {
            affected = AssemblyJoint.movingBodies(from: prior.child.bodyID, with: joints, in: before)
        }
        var result: Object
        if command == .removeJoint, let prior, let index {
            let keep: Bool = try args.required("keepPose")
            joints.remove(at: index)
            candidate = keep ? try await history.prepareAssemblyDetach(prior.id) : try await history.prepareAssemblyJoints(joints)
            result = ["id": prior.id.description, "keepPose": keep]
            if keep { result["featureID"] = candidate.result.active[prior.child.bodyID]?.featureId.description }
        } else {
            let joint = try await jointDefinition(args, replacing: prior, in: before, geometry: geometry)
            guard joint != prior else { throw MCPFailure("Change a joint setting before previewing.") }
            if let index { joints[index] = joint } else { joints.append(joint) }
            candidate = try await history.prepareAssemblyJoints(joints)
            affected.formUnion(AssemblyJoint.movingBodies(from: joint.child.bodyID, with: joints, in: candidate.result))
            result = jointSummary(joint, in: candidate.result)
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        result["bodies"] = history.current.assembledBodies.filter { affected.contains($0.id) }.map(Self.bodySummary)
        return result
    }
}
