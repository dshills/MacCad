import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func jointPlayback(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action")
        let revision = doc.part.package.manifest.revision
        let speed: Double? = try args.optional("speed")
        let contact: Bool? = try args.optional("stopAtContact")
        guard (action == "open") == (args.values["motionID"] != nil),
              action == "open" || (contact == nil && args.values["axis"] == nil),
              (action == "show") == (args.values["target"] != nil),
              action == "cycle" || speed == nil,
              speed.map({ [0.25, 0.5, 1, 2].contains($0) }) ?? true else {
            throw MCPFailure("Use motionID for open, target for show and a supported speed for cycle.")
        }
        if action != "status" || args.values["revision"] != nil {
            let expected: UInt64 = try args.required("revision")
            guard expected == revision else { throw MCPFailure("Read the current revision before moving a joint.") }
        }
        if action == "open" {
            guard doc.canMoveJoint, args.values["sessionID"] == nil else { throw MCPFailure("Finish any active edit before opening Move Joint.") }
            let motion = try InteractiveMotion(id: args.required("motionID"), in: doc.part, coordinate: args.optional("axis"))
            guard !motion.members.isDisjoint(with: doc.visibleBodyIDs) else { throw MCPFailure("Show a moving body first.") }
            var playback = JointPlayback(motion, bodies: doc.part.assembledBodies)
            playback.stopAtContact = contact ?? false
            doc.openJointPlayback(playback, automated: true)
        } else if action != "status" || args.values["sessionID"] != nil {
            let id: UUID = try args.required("sessionID")
            guard doc.automatedJointSession == id, let playback = doc.jointPlayback else { throw MCPFailure("This playback session is no longer active.") }
            switch action {
            case "status": break
            case "show":
                let target: Double = try args.required("target")
                guard playback.motion.limits.contains(target) else { throw MCPFailure("The target is outside the motion limits.") }
                doc.scrubJoint(to: target, finish: true)
            case "cycle":
                guard playback.pendingContact == nil else { throw MCPFailure("Wait for the contact check before cycling.") }
                if let speed { doc.setJointSpeed(speed) }
                if !playback.playing { doc.toggleJointCycle() }
            case "pause":
                if playback.playing { doc.settleJoint() }
            case "close": doc.cancelAssemblyMotion()
            default: throw MCPFailure("Unknown joint playback action.")
            }
        }
        var result: Object = ["revision": revision, "active": doc.jointPlayback != nil]
        if let playback = doc.jointPlayback {
            let motion = playback.motion
            result["sessionID"] = doc.automatedJointSession?.uuidString.lowercased()
            result["motionID"] = motion.id.description
            result["axis"] = motion.coordinate?.rawValue ?? "primary"
            result["minimum"] = motion.limits.lowerBound
            result["maximum"] = motion.limits.upperBound
            result["position"] = playback.position
            result["camDegrees"] = playback.camDegrees
            result["springForceN"] = motion.spring?.force(at: playback.position)
            result["springEnergyJ"] = motion.spring?.energyJ(at: playback.position)
            result["unit"] = motion.angular ? "rad" : "mm"
            result["axialPositionMM"] = motion.axialPosition(playback.position)
            result["movingBodyIDs"] = motion.members.sorted().map(\.description)
            result["playing"] = playback.playing
            result["speed"] = playback.speed
            result["atLimit"] = playback.atStop
            result["stopAtContact"] = playback.stopAtContact
            result["checkingPath"] = playback.pendingContact != nil
            if let limit = playback.contact {
                result["stoppedBy"] = limit.status.rawValue
                result["limitingBodyIDs"] = limit.pair.map(\.description)
                result["gapAtStopMM"] = limit.gapMM
            }
            result["checking"] = doc.isWorking
            if let report = doc.assemblyMotionInterference {
                result["complete"] = report.isComplete
                result["overlaps"] = report.overlaps.count
            }
            result["issue"] = doc.error
        }
        return result
    }

    func motionList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        var motions: [Object] = []
        for joint in manifest.assemblyJoints where joint.kind.hasTravel {
            var item: Object = [
                "motionID": joint.id.description, "name": joint.name, "kind": joint.kind.rawValue,
                "position": joint.position, "unit": joint.kind.isAngular ? "rad" : "mm",
                "minimum": joint.minimum, "maximum": joint.maximum,
                "parentBodyID": joint.parent.bodyID.description, "childBodyID": joint.child.bodyID.description
            ]
            includeAxes(of: joint, in: &item)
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
        let coordinate: AssemblyJoint.Axis?
        let configuration: AssemblyConfiguration
        let movingBodyIDs: Set<CADID>
        let receipt: Object
    }

    // Both travel checks and previews resolve the same absolute target against their own evaluation.
    static func motionChange(_ args: Arguments, in part: PartEvaluation) throws -> MotionChange {
        let id: CADID = try args.required("motionID")
        let target: Double = try args.required("target")
        let manifest = part.package.manifest
        var configuration = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        let coordinate: AssemblyJoint.Axis? = try args.optional("axis")
        var receipt: Object = ["motionID": id.description, "position": target, "axis": coordinate?.rawValue ?? "primary"]
        let unit: String
        let moving: Set<CADID>
        if let index = configuration.drives.firstIndex(where: { $0.id == id }) {
            guard coordinate == nil else { throw MCPFailure("A screw drive has only one coordinate.") }
            let drive = configuration.drives[index]
            configuration.drives[index] = try drive.withAngle(target)
            receipt["previousPosition"] = drive.angle
            receipt["nutPositionMM"] = try drive.travel(in: part).nutPosition(for: target)
            moving = AssemblyJoint.movingBodies(for: drive, with: configuration, in: part)
            unit = "rad"
        } else if let index = configuration.joints.firstIndex(where: { $0.id == id && $0.kind.hasTravel }) {
            let joint = configuration.joints[index]
            configuration.joints[index] = try joint.withPosition(target, on: coordinate)
            if coordinate == nil {
                receipt["springForceN"] = joint.spring?.force(at: target)
                receipt["springEnergyJ"] = joint.spring?.energyJ(at: target)
            }
            receipt["previousPosition"] = try joint.coordinate(coordinate).position
            if let lead = joint.leadMMPerTurn {
                receipt["leadMMPerTurn"] = lead
                receipt["axialOffsetMM"] = joint.axialOffset(at: target)
            }
            moving = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: configuration, in: part)
            unit = (coordinate?.isAngular ?? joint.kind.isAngular) ? "rad" : "mm"
        } else {
            throw MCPFailure("Choose the ID of a saved moving joint or screw drive from maccad_list_motions.")
        }
        if let requested: String = try args.optional("unit"), requested != unit {
            throw MCPFailure("This axis uses \(unit). Check list_motions before testing travel.")
        }
        receipt["unit"] = unit
        return MotionChange(id: id, unit: unit, coordinate: coordinate, configuration: configuration, movingBodyIDs: moving, receipt: receipt)
    }
}

extension MacCadMCP {
    static var suggestJointsTool: Tool {
        tool("suggest_joints", "Suggest gear meshes, fastener seats, circular fits, external tangencies and opposing planes for two body IDs. Each proposal includes arguments for create_joint. Add name and revision, then preview and review interference. Radial clearance describes only the two rims.",
             ["parentBody": string, "childBody": string], requiring: ["parentBody", "childBody"], readOnly: true)
    }

    private func jointAnchor(_ value: AssemblyJoint.Anchor, in part: PartEvaluation) -> Object {
        var selector: Object = ["body": value.bodyID.description, "reference": value.faceKey]
        selector["featureID"] = part.active[value.bodyID]?.featureId.description
        if let rim = value.rim {
            selector["rim"] = ["edgeKey": rim.edgeKey, "inner": rim.inner, "offsetMM": rim.offsetMM, "phase": rim.phase] as Object
        }
        return selector
    }

    func suggestJoints(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let matches = try await AssemblyJoint.suggestions(parent: args.required("parentBody"), child: args.required("childBody"),
                                                          in: part, using: geometry)
        let items = matches.map { match -> Object in
            let proposal: Object = ["kind": match.kind.rawValue, "parent": jointAnchor(match.parent, in: part),
                                    "child": jointAnchor(match.child, in: part)]
            var item: Object = ["arguments": proposal, "travelMM": match.travelMM, "parentFace": Int(match.parentFace),
                                "childFace": Int(match.childFace)]
            item["freeMotions"] = match.kind.freedoms
            item["pitchDistanceMM"] = match.pitchDistance
            if let seat = match.seatCenter { item["seatCenterMM"] = [seat.x, seat.y, seat.z] }
            item["radialClearanceMM"] = match.radialClearance
            item["shaftRadiusMM"] = match.shaftRadius
            item["boreRadiusMM"] = match.boreRadius
            return item
        }
        return ["revision": part.package.manifest.revision, "items": items]
    }

    static var jointEdgesTool: Tool {
        tool("get_joint_edges", "List usable orientation edges of an authored planar face. Directions are unit vectors in authored coordinates. The first option is automatic. Use reference for parentEdge or childEdge.",
             ["face": topologySelector], requiring: ["face"], readOnly: true)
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
        let rim = modelingObject(["edgeKey": string, "inner": boolean, "offsetMM": number, "phase": number],
                                 requiring: ["edgeKey", "inner", "offsetMM", "phase"])
        let anchor = modelingObject(["body": string, "featureID": string, "reference": string, "rim": rim],
                                    requiring: ["body", "featureID", "reference"])
        let coordinate = modelingObject(["position": number, "minimum": number, "maximum": number], requiring: [])
        let axes = modelingObject(Dictionary(uniqueKeysWithValues: AssemblyJoint.Axis.allCases.map { ($0.rawValue, coordinate) }), requiring: [])
        let cam = modelingObject(["riseDegrees": number, "highDwellDegrees": number, "returnDegrees": number],
                                 requiring: ["riseDegrees", "highDwellDegrees", "returnDegrees"])
        let spring = modelingObject(["rateNPerMM": number, "neutralMM": number], requiring: ["rateNPerMM", "neutralMM"])
        return ["axes": axes, "cam": cam, "spring": spring, "camDegrees": number, "loadN": number,
                "revision": integer, "name": string, "kind": choice(AssemblyJoint.Kind.allCases.map(\.rawValue)),
                "parent": anchor, "child": anchor, "parentEdge": string, "childEdge": string, "position": number,
                "minimum": number, "maximum": number, "leadMMPerTurn": number]
    }

    private static let followerHelp = " Slider, cylindrical and pinSlot accept a harmonic cam (rise, high dwell and return totaling at most 360 degrees, remaining low dwell) and linear spring on the primary slide. Cycle in joint_playback spans both stops. Instead of position, supply camDegrees for lift or loadN for frictionless spring equilibrium with cam released and signed stop reaction."

    static var createJointTool: Tool {
        tool("create_joint", "Preview a motion joint or geometric constraint. For distance, position is the signed face separation in mm. Use matched circular anchors for concentric, tangent and fastener. Gear Mesh derives spacing and tooth phase from two native gears. Use the paired anchors from maccad_suggest_joints or choose planar face selectors from maccad_get_topology in authored space. Rim offsets use mm and phases use radians. Optionally choose parentEdge and childEdge from maccad_get_joint_edges. Position and limits use radians for hinge, ball yaw and helical, mm for slider, cylindrical slide and pinSlot or planar U (along parentEdge). Set axes with independent position, minimum, maximum. Use spin (rad) for cylindrical, pinSlot and planar, v (mm) for planar, pitch and roll (rad) for ball. V is normal cross U. Ball uses intrinsic yaw, pitch, roll. Helical requires signed leadMMPerTurn along the parent normal. Defaults to 0 through 2π radians. Apply or cancel the plan." + followerHelp,
             jointArguments, requiring: ["revision", "name", "kind", "parent", "child"])
    }

    static var editJointTool: Tool {
        tool("edit_joint", "Preview changes to a saved joint by ID. Supply only changed fields. Anchor selectors use authored space. Set parentEdge or childEdge to an outer edge reference or auto to recalculate. A new kind resets position and limits to its defaults unless explicitly supplied. Change secondary axes independently using axes with spin, v, pitch or roll and position, minimum or maximum as in create_joint. Switching to helical requires signed leadMMPerTurn. Apply or cancel the plan. Use removeCam or removeSpring to clear the saved profile." + followerHelp,
             jointArguments.merging(["jointID": string, "removeCam": boolean, "removeSpring": boolean]) { _, value in value }, requiring: ["revision", "jointID"])
    }

    private func includeAxes(of joint: AssemblyJoint, in item: inout Object) {
        if let cam = joint.cam {
            item["cam"] = ["riseDegrees": cam.riseDegrees, "highDwellDegrees": cam.highDwellDegrees, "returnDegrees": cam.returnDegrees]
        }
        if let spring = joint.spring {
            item["spring"] = ["rateNPerMM": spring.rateNPerMM, "neutralMM": spring.neutralMM]
            item["springForceN"] = spring.force(at: joint.position)
            item["springEnergyJ"] = spring.energyJ(at: joint.position)
        }
        if joint.kind.acceptsFollower {
            item["atStop"] = joint.position == joint.minimum || joint.position == joint.maximum
        }
        guard let axes = joint.axes else { return }
        item["axes"] = axes.mapValues { value -> Object in
            ["position": value.position, "minimum": value.minimum, "maximum": value.maximum]
        }
        item["primaryAxis"] = joint.kind.freedoms.first?.lowercased()
        item["axisUnits"] = Dictionary(uniqueKeysWithValues: joint.kind.secondaryAxes.map { ($0.rawValue, $0.isAngular ? "rad" : "mm") })
    }

    private func jointSummary(_ joint: AssemblyJoint, in part: PartEvaluation) -> Object {
        var item: Object = ["id": joint.id.description, "name": joint.name, "kind": joint.kind.rawValue,
                            "parent": jointAnchor(joint.parent, in: part), "child": jointAnchor(joint.child, in: part)]
        item["freeMotions"] = joint.kind.freedoms
        item["degreesOfFreedom"] = joint.kind.freedoms.count
        if joint.kind == .distance { item["position"] = joint.position; item["unit"] = "mm" }
        item["parentEdge"] = joint.parent.clockingEdgeKey
        item["childEdge"] = joint.child.clockingEdgeKey
        if joint.kind.hasTravel {
            item["unit"] = joint.kind.isAngular ? "rad" : "mm"
            item["position"] = joint.position
            item["minimum"] = joint.minimum
            item["maximum"] = joint.maximum
            if let lead = joint.leadMMPerTurn {
                item["leadMMPerTurn"] = lead
                item["axialOffsetMM"] = joint.axialOffset(at: joint.position)
            }
        }
        includeAxes(of: joint, in: &item)
        item["diagnostic"] = part.assembly.diagnostics[joint.id]
        return item
    }

    func jointList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        return ["revision": manifest.revision, "joints": manifest.assemblyJoints.map { jointSummary($0, in: part) }]
    }

    private func jointDefinition(_ args: Arguments, replacing prior: AssemblyJoint?,
                                 in part: PartEvaluation, geometry: GeometryService) async throws -> AssemblyJoint {
        guard let kind: AssemblyJoint.Kind = try args.optional("kind") ?? prior?.kind,
              let name: String = try args.optional("name") ?? prior?.name else {
            throw MCPFailure("Choose a joint type and name.")
        }
        func anchor(_ role: String, prior: AssemblyJoint.Anchor?) async throws -> AssemblyJoint.Anchor {
            let edge: String? = try args.optional(role + "Edge")
            let face: ResolvedFace
            if let prior, args.values[role] == nil {
                if edge == nil {
                    if kind.usesPlanes || kind == .gearMesh {
                        return try AssemblyJoint.Anchor(bodyID: prior.bodyID, faceKey: prior.faceKey)
                    }
                    return prior
                }
                face = ResolvedFace(body: try activeBody(prior.bodyID, in: part, authored: true), key: prior.faceKey)
            } else {
                let selector = try Arguments(values: args.object(role))
                face = try planarFace(selector, in: part)
                if let rim: AssemblyJoint.Anchor.Rim = try selector.optional("rim") {
                    guard edge == nil else { throw MCPFailure("A circular rim defines its own clocking.") }
                    let value = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key, rim: rim)
                    return try await value.capturingClocking(for: face.body, using: geometry)
                }
                if edge == nil, let prior, prior.rim == nil, prior.bodyID == face.body.id, prior.faceKey == face.key { return prior }
            }
            let value = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key,
                                                 clockingEdgeKey: edge == "auto" ? nil : edge)
            if kind.isConstraint { return value }
            return try await value.capturingClocking(for: face.body, using: geometry)
        }
        let existing = kind == prior?.kind ? prior : nil
        var axes = existing?.axes ?? [:]
        if args.values["axes"] != nil {
            let changes = try Arguments(values: args.object("axes"))
            for key in changes.values.keys {
                guard let axis = kind.secondaryAxes.first(where: { $0.rawValue == key }) else {
                    throw MCPFailure("Unsupported axis \(key) for \(kind.rawValue).")
                }
                let fields = try Arguments(values: changes.object(key))
                guard !fields.values.isEmpty,
                      Set(fields.values.keys).isSubset(of: ["position", "minimum", "maximum"]) else {
                    throw MCPFailure("Set position, minimum or maximum for \(key).")
                }
                let saved = axes[key] ?? axis.initial
                axes[key] = try .init(position: fields.optional("position") ?? saved.position,
                                      minimum: fields.optional("minimum") ?? saved.minimum,
                                      maximum: fields.optional("maximum") ?? saved.maximum)
            }
        }
        let defaults = kind.defaultTravelRange
        let parent = try await anchor("parent", prior: prior?.parent)
        let child = try await anchor("child", prior: prior?.child)
        let minimum: Double = try args.optional("minimum") ?? existing?.minimum ?? defaults.lowerBound
        let maximum: Double = try args.optional("maximum") ?? existing?.maximum ?? defaults.upperBound
        guard minimum <= maximum else { throw MCPFailure("Order the joint travel stops before previewing.") }
        let dropCam = try args.optional("removeCam") ?? false
        let dropSpring = try args.optional("removeSpring") ?? false
        guard !(dropCam && args.values["cam"] != nil), !(dropSpring && args.values["spring"] != nil),
              ["position", "camDegrees", "loadN"].filter({ args.values[$0] != nil }).count <= 1 else {
            throw MCPFailure("Set or remove each follower option and choose at most one of position, camDegrees or loadN.")
        }
        let cam: AssemblyJoint.Cam? = try dropCam ? nil : args.optional("cam") ?? existing?.cam
        let spring: AssemblyJoint.Spring? = try dropSpring ? nil : args.optional("spring") ?? existing?.spring
        let position: Double
        if let degrees: Double = try args.optional("camDegrees") {
            guard let cam, degrees.isFinite else { throw MCPFailure("Provide a cam profile and a finite cam angle.") }
            position = cam.position(atDegrees: degrees, limits: minimum...maximum)
        } else if let load: Double = try args.optional("loadN") {
            guard let spring else { throw MCPFailure("Provide a return spring before applying an external load.") }
            position = try spring.equilibrium(loadN: load, limits: minimum...maximum).position
        } else {
            position = try args.optional("position") ?? existing?.position ?? 0
        }
        return try AssemblyJoint(id: prior?.id ?? CADID(), name: name, kind: kind, parent: parent, child: child,
                                 position: position, minimum: minimum, maximum: maximum,
                                 leadMMPerTurn: args.optional("leadMMPerTurn") ?? existing?.leadMMPerTurn, axes: axes,
                                 cam: cam, spring: spring)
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
            result["camDegrees"] = args.values["camDegrees"]
            if let load: Double = try args.optional("loadN"), let spring = joint.spring {
                result["loadN"] = load
                result["stopReactionN"] = try spring.equilibrium(loadN: load, limits: joint.minimum...joint.maximum).reactionN
            }
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        result["bodies"] = history.current.assembledBodies.filter { affected.contains($0.id) }.map(Self.bodySummary)
        return result
    }
}

extension MacCadMCP {
    static var travelProperties: Object {
        ["motionID": string, "axis": choice(AssemblyJoint.Axis.allCases.map(\.rawValue)),
         "start": number, "target": number, "unit": choice(["mm", "rad"]),
         "minimumClearanceMM": number, "clearanceBodyID": string]
    }

    static var checkTravelTool: Tool {
        let extra: Object = ["adaptive": boolean, "revision": integer, "planId": string, "studyID": string,
                             "index": integer, "cornerIndex": integer, "configurationID": string, "variation": variationSchema]
        return tool("check_travel", "Check a saved motion from start (default saved pose) to absolute target on the current model, a ready planId or a studyID with index and optional cornerIndex. Optional variation sets 1–5 unlocked drivers in mm, degrees or numbers for inspection. Optional unit guards against changes to the axis units. Other axes stay fixed. minimumClearanceMM defaults to zero for overlap only. clearanceBodyID restricts positive gap checks to pairs involving that body. All moving pairs still check overlap. smallestSampledShortfall supplies bodyIDs and pose for inspect_clearance. Only clear verifies every interval. Unresolved or sampledOnly can miss collisions.",
                    travelProperties.merging(extra) { _, value in value }, requiring: ["motionID", "target", "revision"], readOnly: true)
    }

    static func travelReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> Object {
        let part = source.part
        let move = try motionChange(args, in: part)
        let baseline: AssemblyConfiguration
        if let start: Double = try args.optional("start") {
            var first = args.values
            first["target"] = start
            baseline = try motionChange(.init(values: first), in: part).configuration
        } else {
            let manifest = part.package.manifest
            baseline = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        }
        let adaptive = try args.optional("adaptive") ?? true
        let minimum: Double = try args.optional("minimumClearanceMM") ?? 0
        let clearanceBodyID: CADID? = try args.optional("clearanceBodyID")
        let samples = try await AssemblyInterference.checkTravel(move.id, in: part, baseline: baseline,
            configuration: move.configuration, adaptive: adaptive, minimumClearance: minimum, clearanceBodyID: clearanceBodyID,
            coordinate: move.coordinate, using: geometry)
        try source.validate()
        let helical = move.configuration.joints.first { $0.id == move.id && $0.kind == .helical }
        let results: [Object] = samples.map { sample in
            let overlaps: [Object] = sample.report.overlaps.map {
                ["firstBody": $0.firstBodyID.description, "secondBody": $0.secondBodyID.description, "volumeMM3": $0.volume]
            }
            let issues: [Object] = sample.report.issues.map(assemblyIssue)
            let shortfalls: [Object] = sample.report.shortfalls.map {
                ["firstBody": $0.firstBodyID.description, "secondBody": $0.secondBodyID.description, "distanceMM": $0.distance]
            }
            var result: Object = ["position": sample.value, "overlaps": overlaps, "issues": issues, "shortfalls": shortfalls]
            if let helical { result["axialOffsetMM"] = helical.axialOffset(at: sample.value) }
            return result
        }
        let first = samples.first { !$0.report.overlaps.isEmpty }
        let intervals: [Object] = zip(samples, samples.dropFirst()).compactMap { a, b in
            guard let coverage = a.toNext else { return nil }
            return ["from": a.value, "to": b.value, "status": coverage.rawValue]
        }
        let coverage = AssemblyInterference.travelCoverage(samples)
        var report = source.details
        let summary: Object = ["motionID": move.id.description, "axis": move.coordinate?.rawValue ?? "primary", "unit": move.unit,
                "adaptive": adaptive, "samples": results, "sampledOnly": coverage == nil,
                "travelStatus": coverage?.rawValue ?? "sampledOnly", "intervals": intervals,
                "samplesComplete": samples.count >= AssemblyInterference.travelSampleCount && samples.allSatisfy(\.report.isComplete),
                "minimumClearanceMM": minimum, "clearanceBodyID": clearanceBodyID.map { $0.description as Any } ?? NSNull(),
                "firstSampledViolation": samples.first(where: { $0.report.hasViolation }).map { $0.value as Any } ?? NSNull(),
                "firstSampledOverlap": first.map { $0.value as Any } ?? NSNull()]
        report.merge(summary) { _, value in value }
        report["start"] = samples.first?.value
        report["target"] = samples.last?.value
        // Keep the first observed violation separate from the tightest
        // measured shortfall. A near miss can span many adaptive samples.
        var smallest = Double.infinity
        for sample in samples {
            for gap in sample.report.shortfalls where gap.distance < smallest {
                smallest = gap.distance
                var pose: Object = ["motionID": move.id.description, "target": sample.value, "unit": move.unit]
                pose["axis"] = move.coordinate?.rawValue
                report["smallestSampledShortfall"] = [
                    "position": sample.value, "distanceMM": gap.distance, "pose": pose,
                    "bodyIDs": [gap.firstBodyID.description, gap.secondBodyID.description]
                ] as Object
            }
        }
        return report
    }
}
