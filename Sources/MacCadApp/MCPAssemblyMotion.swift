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
            motions.append(item)
        }
        for drive in manifest.screwDrives {
            var item: Object = [
                "motionID": drive.id.description, "name": drive.name, "kind": "screwDrive",
                "position": drive.angle, "unit": "rad",
                "shaftBodyID": drive.shaft.bodyID.description, "nutBodyID": drive.nut.bodyID.description
            ]
            do {
                let travel = try drive.travel(in: part)
                item["minimum"] = max(travel.minimumAngle, ScrewDrive.angleRange.lowerBound)
                item["maximum"] = min(travel.maximumAngle, ScrewDrive.angleRange.upperBound)
                item["leadMM"] = travel.lead
                item["hand"] = travel.hand.rawValue
                item["nutPositionMM"] = try travel.nutPosition(for: drive.angle)
            } catch {
                item["diagnostic"] = error.localizedDescription
            }
            if let issue = part.assembly.screwDriveDiagnostics[drive.id] { item["diagnostic"] = issue }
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
            moving = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: configuration, in: part)
            unit = joint.kind == .slider ? "mm" : "rad"
        } else {
            throw MCPFailure("Choose the ID of a saved hinge, slider or screw drive from maccad_list_motions.")
        }
        receipt["unit"] = unit
        return MotionChange(id: id, unit: unit, configuration: configuration, movingBodyIDs: moving, receipt: receipt)
    }
}

extension MacCadMCP {
    private static var jointArguments: Object {
        let face = modelingObject(["body": string, "featureID": string, "reference": string],
                                  requiring: ["body", "featureID", "reference"])
        return ["revision": integer, "name": string, "kind": choice(AssemblyJoint.Kind.allCases.map(\.rawValue)),
                "parent": face, "child": face, "position": number, "minimum": number, "maximum": number]
    }

    static var createJointTool: Tool {
        tool("create_joint", "Preview a fixed joint, hinge or slider. Choose parent and child planar face selectors from maccad_get_topology in authored space. Position and limits use radians for hinges and mm for sliders. Apply or cancel the plan.",
             jointArguments, requiring: ["revision", "name", "kind", "parent", "child"])
    }

    static var editJointTool: Tool {
        tool("edit_joint", "Preview changes to a saved joint by ID. Supply only changed fields. Anchor selectors use authored space. A new kind resets position and limits to its defaults unless explicitly supplied. Apply or cancel the plan.",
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
        if joint.kind != .fixed {
            item["unit"] = joint.kind == .hinge ? "rad" : "mm"
            item["position"] = joint.position
            item["minimum"] = joint.minimum
            item["maximum"] = joint.maximum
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
            if let prior, args.values[role] == nil { return prior }
            let face = try planarFace(Arguments(values: args.object(role)), in: part)
            if let prior, prior.bodyID == face.body.id, prior.faceKey == face.key { return prior }
            let value = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key)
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
                                 maximum: args.optional("maximum") ?? existing?.maximum ?? defaults.upperBound)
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
