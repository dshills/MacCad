import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func jointPlayback(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action"), revision = doc.part.package.manifest.revision
        let speed: Double? = try args.optional("speed"), contact: Bool? = try args.optional("stopAtContact")
        guard (action == "open") == args.has("motionID"), action == "open" || (contact == nil && !args.has("axis")),
              (action == "show") == args.has("target"), action == "cycle" || speed == nil,
              speed.map({ [0.25, 0.5, 1, 2].contains($0) }) ?? true else {
            throw MCPFailure("Use motionID for open, target for show and a supported speed for cycle.")
        }
        if action != "status" || args.has("revision") {
            guard try (args.required("revision") as UInt64) == revision else { throw MCPFailure("Read the current revision before moving a joint.") }
        }
        if action == "open" {
            guard doc.canMoveJoint, !args.has("sessionID") else { throw MCPFailure("Finish any active edit before opening Move Joint.") }
            let motion = try InteractiveMotion(id: args.required("motionID"), in: doc.part, coordinate: args.optional("axis"))
            guard !motion.members.isDisjoint(with: doc.visibleBodyIDs) else { throw MCPFailure("Show a moving body first.") }
            var playback = JointPlayback(motion, bodies: doc.part.assembledBodies); playback.stopAtContact = contact ?? false
            doc.openJointPlayback(playback, automated: true)
        } else if action != "status" || args.has("sessionID") {
            guard try doc.automatedJointSession == (args.required("sessionID") as UUID), let playback = doc.jointPlayback, playback.physics == nil else {
                throw MCPFailure("This playback session is no longer active.")
            }
            switch action {
            case "status": break
            case "show":
                let target: Double = try args.required("target")
                guard playback.motion.limits.contains(target) else { throw MCPFailure("The target is outside the motion limits.") }
                doc.scrubJoint(to: target, finish: true)
            case "cycle":
                guard playback.pendingContact == nil else { throw MCPFailure("Wait for the contact check before cycling.") }
                if let speed { doc.setJointSpeed(speed) }; if !playback.playing { doc.toggleJointCycle() }
            case "pause": if playback.playing { doc.settleJoint() }
            case "close": doc.cancelAssemblyMotion()
            default: throw MCPFailure("Unknown joint playback action.")
            }
        }
        guard let playback = doc.jointPlayback, playback.physics == nil else { return ["revision": revision, "active": false] }
        let m = playback.motion, limit = playback.contact, report = doc.assemblyMotionInterference
        return Self.compact([
            "revision": revision, "active": true, "sessionID": doc.automatedJointSession?.uuidString.lowercased(),
            "motionID": m.id.description, "axis": m.coordinate?.rawValue ?? "primary", "minimum": m.limits.lowerBound,
            "maximum": m.limits.upperBound, "position": playback.position, "camDegrees": playback.camDegrees,
            "springForceN": m.spring?.force(at: playback.position), "springEnergyJ": m.spring?.energyJ(at: playback.position),
            "unit": m.angular ? "rad" : "mm", "axialPositionMM": m.axialPosition(playback.position),
            "movingBodyIDs": m.members.sorted().map(\.description), "playing": playback.playing, "speed": playback.speed,
            "atLimit": playback.atStop, "stopAtContact": playback.stopAtContact, "checkingPath": playback.pendingContact != nil,
            "stoppedBy": limit?.status.rawValue, "limitingBodyIDs": limit?.pair.map(\.description), "gapAtStopMM": limit?.gapMM,
            "checking": doc.isWorking, "complete": report?.isComplete, "overlaps": report?.overlaps.count, "issue": doc.error
        ])
    }

    func motionList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        let joints: [Object] = manifest.assemblyJoints.filter(\.kind.hasTravel).map { j in
            jointExtraFields(j, in: part, base: [
                "motionID": j.id.description, "name": j.name, "kind": j.kind.rawValue, "position": j.position,
                "unit": j.kind.isAngular ? "rad" : "mm", "minimum": j.minimum, "maximum": j.maximum,
                "parentBodyID": j.parent.bodyID.description, "childBodyID": j.child.bodyID.description
            ])
        }
        let drives: [Object] = manifest.screwDrives.map { drive in
            var item = screwDriveSummary(drive, in: part)
            item["motionID"] = item.removeValue(forKey: "id"); item["position"] = item.removeValue(forKey: "angle"); item["kind"] = "screwDrive"
            return item
        }
        return ["revision": manifest.revision, "motions": joints + drives]
    }

    struct MotionChange {
        let id: CADID; let unit: String; let coordinate: AssemblyJoint.Axis?
        let configuration: AssemblyConfiguration; let movingBodyIDs: Set<CADID>; let receipt: Object
    }

    // Both travel checks and previews resolve the same absolute target against their own evaluation.
    static func motionChange(_ args: Arguments, in part: PartEvaluation) throws -> MotionChange {
        let id: CADID = try args.required("motionID"), target: Double = try args.required("target")
        let manifest = part.package.manifest, coordinate: AssemblyJoint.Axis? = try args.optional("axis")
        var configuration = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        var receipt: Object = ["motionID": id.description, "position": target, "axis": coordinate?.rawValue ?? "primary"]
        let unit: String, moving: Set<CADID>
        if let i = configuration.drives.firstIndex(where: { $0.id == id }) {
            guard coordinate == nil else { throw MCPFailure("A screw drive has only one coordinate.") }
            let drive = configuration.drives[i]
            configuration.drives[i] = try drive.withAngle(target)
            receipt["previousPosition"] = drive.angle; receipt["nutPositionMM"] = try drive.travel(in: part).nutPosition(for: target)
            moving = AssemblyJoint.movingBodies(for: drive, with: configuration, in: part); unit = "rad"
        } else if let i = configuration.joints.firstIndex(where: { $0.id == id && $0.kind.hasTravel }) {
            let joint = configuration.joints[i]
            configuration.joints[i] = try joint.withPosition(target, on: coordinate)
            if coordinate == nil { receipt["springForceN"] = joint.spring?.force(at: target); receipt["springEnergyJ"] = joint.spring?.energyJ(at: target) }
            receipt["previousPosition"] = try joint.coordinate(coordinate).position
            if let lead = joint.leadMMPerTurn { receipt["leadMMPerTurn"] = lead; receipt["axialOffsetMM"] = joint.axialOffset(at: target) }
            moving = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: configuration, in: part)
            unit = (coordinate?.isAngular ?? joint.kind.isAngular) ? "rad" : "mm"
        } else { throw MCPFailure("Choose the ID of a saved moving joint or screw drive from maccad_list_motions.") }
        if let requested: String = try args.optional("unit"), requested != unit {
            throw MCPFailure("This axis uses \(unit). Check list_motions before testing travel.")
        }
        receipt["unit"] = unit
        return MotionChange(id: id, unit: unit, coordinate: coordinate, configuration: configuration, movingBodyIDs: moving, receipt: receipt)
    }

    static var suggestJointsTool: Tool {
        tool("suggest_joints", "Suggest gear meshes, fastener seats, circular fits, external tangencies and opposing planes for two body IDs. Each proposal includes arguments for create_joint. Add name and revision, then preview and review interference. Radial clearance describes only the two rims.",
             ["parentBody": string, "childBody": string], requiring: ["parentBody", "childBody"], readOnly: true)
    }

    private func jointAnchor(_ value: AssemblyJoint.Anchor, in part: PartEvaluation) -> Object {
        Self.compact(["body": value.bodyID.description, "reference": value.faceKey, "featureID": part.active[value.bodyID]?.featureId.description,
                      "rim": value.rim.map { ["edgeKey": $0.edgeKey, "inner": $0.inner, "offsetMM": $0.offsetMM, "phase": $0.phase] as Object }])
    }

    func suggestJoints(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let matches = try await AssemblyJoint.suggestions(parent: args.required("parentBody"), child: args.required("childBody"), in: part, using: geometry)
        return ["revision": part.package.manifest.revision, "items": matches.map { m in
            Self.compact([
                "arguments": ["kind": m.kind.rawValue, "parent": jointAnchor(m.parent, in: part), "child": jointAnchor(m.child, in: part)] as Object,
                "travelMM": m.travelMM, "parentFace": Int(m.parentFace), "childFace": Int(m.childFace), "freeMotions": m.kind.freedoms,
                "pitchDistanceMM": m.pitchDistance, "seatCenterMM": m.seatCenter.map(vector),
                "radialClearanceMM": m.radialClearance, "shaftRadiusMM": m.shaftRadius, "boreRadiusMM": m.boreRadius
            ])
        }]
    }

    static var jointEdgesTool: Tool {
        tool("get_joint_edges", "List usable orientation edges of an authored planar face. Directions are unit vectors in authored coordinates. The first option is automatic. Use reference for parentEdge or childEdge.",
             ["face": topologySelector], requiring: ["face"], readOnly: true)
    }

    func jointEdges(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let face = try planarFace(args.sub("face"), in: part)
        let choices = try await AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key).clockingChoices(for: face.body, using: geometry)
        return ["revision": part.package.manifest.revision, "items": choices.map { ["reference": $0.id, "ordinal": Int($0.ordinal), "direction": vector($0.direction)] as Object }]
    }

    private static var jointArguments: Object {
        let rim = modelingObject(["edgeKey": string, "inner": boolean, "offsetMM": number, "phase": number], requiring: ["edgeKey", "inner", "offsetMM", "phase"])
        let anchor = modelingObject(["body": string, "featureID": string, "reference": string, "rim": rim], requiring: ["body", "featureID", "reference"])
        let axes = uniformObject(AssemblyJoint.Axis.allCases.map(\.rawValue), type: uniformObject(["position", "minimum", "maximum"], requiring: []), requiring: [])
        return ["axes": axes, "cam": uniformObject(["riseDegrees", "highDwellDegrees", "returnDegrees"]),
                "spring": uniformObject(["rateNPerMM", "neutralMM"]), "camDegrees": number, "loadN": number, "revision": integer, "name": string,
                "kind": choice(AssemblyJoint.Kind.self), "parent": anchor, "child": anchor, "parentEdge": string, "childEdge": string,
                "position": number, "minimum": number, "maximum": number, "leadMMPerTurn": number]
    }

    private static let followerHelp = " Slider, cylindrical and pinSlot accept a harmonic cam (rise, high dwell and return totaling at most 360 degrees, remaining low dwell) and linear spring on the primary slide. Cycle in joint_playback spans both stops. Instead of position, supply camDegrees for lift or loadN for frictionless spring equilibrium with cam released and signed stop reaction."

    static var createJointTool: Tool {
        tool("create_joint", "Preview a motion joint or geometric constraint. For distance, position is the signed face separation in mm. Use matched circular anchors for concentric, tangent and fastener. Gear Mesh derives spacing and tooth phase from two native gears. Use the paired anchors from maccad_suggest_joints or choose planar face selectors from maccad_get_topology in authored space. Rim offsets use mm and phases use radians. Optionally choose parentEdge and childEdge from maccad_get_joint_edges. Position and limits use radians for hinge, ball yaw and helical, mm for slider, cylindrical slide and pinSlot or planar U (along parentEdge). Set axes with independent position, minimum, maximum. Use spin (rad) for cylindrical, pinSlot and planar, v (mm) for planar, pitch and roll (rad) for ball. V is normal cross U. Ball uses intrinsic yaw, pitch, roll. Helical requires signed leadMMPerTurn along the parent normal. Defaults to 0 through 2π radians. Apply or cancel the plan." + followerHelp,
             jointArguments, requiring: ["revision", "name", "kind", "parent", "child"])
    }

    static var editJointTool: Tool {
        tool("edit_joint", "Preview changes to a saved joint by ID. Supply only changed fields. Anchor selectors use authored space. Set parentEdge or childEdge to an outer edge reference or auto to recalculate. A new kind resets position and limits to its defaults unless explicitly supplied. Change secondary axes independently using axes with spin, v, pitch or roll and position, minimum or maximum as in create_joint. Switching to helical requires signed leadMMPerTurn. Apply or cancel the plan. Use removeCam or removeSpring to clear the saved profile." + followerHelp,
             jointArguments.merging(["jointID": string, "removeCam": boolean, "removeSpring": boolean]) { _, v in v }, requiring: ["revision", "jointID"])
    }

    private func jointExtraFields(_ joint: AssemblyJoint, in part: PartEvaluation, base: Object) -> Object {
        base.merging(Self.compact([
            "leadMMPerTurn": joint.kind.hasTravel ? joint.leadMMPerTurn : nil,
            "axialOffsetMM": joint.kind.hasTravel && joint.leadMMPerTurn != nil ? joint.axialOffset(at: joint.position) : nil,
            "cam": joint.cam.map { ["riseDegrees": $0.riseDegrees, "highDwellDegrees": $0.highDwellDegrees, "returnDegrees": $0.returnDegrees] as Object },
            "spring": joint.spring.map { ["rateNPerMM": $0.rateNPerMM, "neutralMM": $0.neutralMM] as Object },
            "springForceN": joint.spring?.force(at: joint.position), "springEnergyJ": joint.spring?.energyJ(at: joint.position),
            "atStop": joint.kind.acceptsFollower ? (joint.position == joint.minimum || joint.position == joint.maximum) : nil,
            "axes": joint.axes?.mapValues { ["position": $0.position, "minimum": $0.minimum, "maximum": $0.maximum] as Object },
            "primaryAxis": joint.axes != nil ? joint.kind.freedoms.first?.lowercased() : nil,
            "axisUnits": joint.axes != nil ? Dictionary(uniqueKeysWithValues: joint.kind.secondaryAxes.map { ($0.rawValue, $0.isAngular ? "rad" : "mm") }) : nil,
            "diagnostic": part.assembly.diagnostics[joint.id]
        ])) { _, v in v }
    }

    private func jointSummary(_ joint: AssemblyJoint, in part: PartEvaluation) -> Object {
        jointExtraFields(joint, in: part, base: Self.compact([
            "id": joint.id.description, "name": joint.name, "kind": joint.kind.rawValue,
            "parent": jointAnchor(joint.parent, in: part), "child": jointAnchor(joint.child, in: part),
            "freeMotions": joint.kind.freedoms, "degreesOfFreedom": joint.kind.freedoms.count,
            "parentEdge": joint.parent.clockingEdgeKey, "childEdge": joint.child.clockingEdgeKey,
            "unit": joint.kind.hasTravel ? (joint.kind.isAngular ? "rad" : "mm") : (joint.kind == .distance ? "mm" : nil),
            "position": (joint.kind.hasTravel || joint.kind == .distance) ? joint.position : nil,
            "minimum": joint.kind.hasTravel ? joint.minimum : nil, "maximum": joint.kind.hasTravel ? joint.maximum : nil
        ]))
    }

    func jointList(in part: PartEvaluation) -> Object {
        ["revision": part.package.manifest.revision, "joints": part.package.manifest.assemblyJoints.map { jointSummary($0, in: part) }]
    }

    private func jointDefinition(_ args: Arguments, replacing prior: AssemblyJoint?, in part: PartEvaluation, geometry: GeometryService) async throws -> AssemblyJoint {
        guard let kind: AssemblyJoint.Kind = try args.optional("kind") ?? prior?.kind,
              let name: String = try args.optional("name") ?? prior?.name else { throw MCPFailure("Choose a joint type and name.") }
        func anchor(_ role: String, prior: AssemblyJoint.Anchor?) async throws -> AssemblyJoint.Anchor {
            let edge: String? = try args.optional(role + "Edge"), face: ResolvedFace
            if let prior, !args.has(role) {
                if edge == nil { return (kind.usesPlanes || kind == .gearMesh) ? try .init(bodyID: prior.bodyID, faceKey: prior.faceKey) : prior }
                face = ResolvedFace(body: try activeBody(prior.bodyID, in: part, authored: true), key: prior.faceKey)
            } else {
                let selector = try args.sub(role); face = try planarFace(selector, in: part)
                if let rim: AssemblyJoint.Anchor.Rim = try selector.optional("rim") {
                    guard edge == nil else { throw MCPFailure("A circular rim defines its own clocking.") }
                    return try await AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key, rim: rim).capturingClocking(for: face.body, using: geometry)
                }
                if edge == nil, let prior, prior.rim == nil, prior.bodyID == face.body.id, prior.faceKey == face.key { return prior }
            }
            let value = try AssemblyJoint.Anchor(bodyID: face.body.id, faceKey: face.key, clockingEdgeKey: edge == "auto" ? nil : edge)
            return kind.isConstraint ? value : try await value.capturingClocking(for: face.body, using: geometry)
        }
        let existing = kind == prior?.kind ? prior : nil
        var axes = existing?.axes ?? [:]
        if args.has("axes") {
            let changes = try args.sub("axes")
            for key in changes.values.keys {
                guard let axis = kind.secondaryAxes.first(where: { $0.rawValue == key }) else { throw MCPFailure("Unsupported axis \(key) for \(kind.rawValue).") }
                let f = try changes.sub(key)
                guard !f.values.isEmpty, Set(f.values.keys).isSubset(of: ["position", "minimum", "maximum"]) else {
                    throw MCPFailure("Set position, minimum or maximum for \(key).")
                }
                let saved = axes[key] ?? axis.initial
                axes[key] = try .init(position: f.optional("position") ?? saved.position, minimum: f.optional("minimum") ?? saved.minimum, maximum: f.optional("maximum") ?? saved.maximum)
            }
        }
        let defaults = kind.defaultTravelRange, parent = try await anchor("parent", prior: prior?.parent), child = try await anchor("child", prior: prior?.child)
        let minimum: Double = try args.optional("minimum") ?? existing?.minimum ?? defaults.lowerBound
        let maximum: Double = try args.optional("maximum") ?? existing?.maximum ?? defaults.upperBound
        guard minimum <= maximum else { throw MCPFailure("Order the joint travel stops before previewing.") }
        let dropCam = try args.optional("removeCam") ?? false, dropSpring = try args.optional("removeSpring") ?? false
        guard !(dropCam && args.has("cam")), !(dropSpring && args.has("spring")), ["position", "camDegrees", "loadN"].filter(args.has).count <= 1 else {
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
        } else { position = try args.optional("position") ?? existing?.position ?? 0 }
        return try AssemblyJoint(id: prior?.id ?? CADID(), name: name, kind: kind, parent: parent, child: child, position: position, minimum: minimum,
                                 maximum: maximum, leadMMPerTurn: args.optional("leadMMPerTurn") ?? existing?.leadMMPerTurn, axes: axes, cam: cam, spring: spring)
    }

    func jointStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory, geometry: GeometryService) async throws -> Object {
        let before = history.current
        var joints = before.package.manifest.assemblyJoints
        var index: Int?
        if command != .createJoint {
            let id: CADID = try args.required("jointID")
            guard let match = joints.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Choose a saved joint from maccad_list_joints.") }
            index = match
        }
        let prior = index.map { joints[$0] }
        var affected = prior.map { AssemblyJoint.movingBodies(from: $0.child.bodyID, with: joints, in: before) } ?? []
        let candidate: PartHistory.Candidate
        var result: Object
        if command == .removeJoint, let prior, let index {
            let keep: Bool = try args.required("keepPose"); joints.remove(at: index)
            candidate = keep ? try await history.prepareAssemblyDetach(prior.id) : try await history.prepareAssemblyJoints(joints)
            result = Self.compact(["id": prior.id.description, "keepPose": keep,
                                   "featureID": keep ? candidate.result.active[prior.child.bodyID]?.featureId.description : nil])
        } else {
            let joint = try await jointDefinition(args, replacing: prior, in: before, geometry: geometry)
            guard joint != prior else { throw MCPFailure("Change a joint setting before previewing.") }
            if let index { joints[index] = joint } else { joints.append(joint) }
            candidate = try await history.prepareAssemblyJoints(joints)
            affected.formUnion(AssemblyJoint.movingBodies(from: joint.child.bodyID, with: joints, in: candidate.result))
            result = jointSummary(joint, in: candidate.result)
            result["camDegrees"] = args.values["camDegrees"]
            if let load: Double = try args.optional("loadN"), let spring = joint.spring {
                result["loadN"] = load; result["stopReactionN"] = try spring.equilibrium(loadN: load, limits: joint.minimum...joint.maximum).reactionN
            }
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        result["bodies"] = history.current.assembledBodies.filter { affected.contains($0.id) }.map(Self.bodySummary)
        return result
    }

    static var travelProperties: Object {
        ["motionID": string, "axis": choice(AssemblyJoint.Axis.self), "start": number, "target": number,
         "unit": choice(["mm", "rad"]), "minimumClearanceMM": number, "clearanceBodyID": string]
    }

    static var checkTravelTool: Tool {
        inspectTool("check_travel", "Check a saved motion from start (default saved pose) to absolute target on the current model, a ready planId or a studyID with index and optional cornerIndex. Optional variation sets 1–5 unlocked drivers in mm, degrees or numbers for inspection. Optional unit guards against changes to the axis units. Other axes stay fixed. minimumClearanceMM defaults to zero for overlap only. clearanceBodyID restricts positive gap checks to pairs involving that body. All moving pairs still check overlap. smallestSampledShortfall supplies bodyIDs and pose for inspect_clearance. Only clear verifies every interval. Unresolved or sampledOnly can miss collisions.",
                    travelProperties.merging(["adaptive": boolean]) { _, v in v }, requiring: ["motionID", "target", "revision"])
    }

    static func travelReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> Object {
        let part = source.part, move = try motionChange(args, in: part), manifest = part.package.manifest
        let baseline = try (args.optional("start") as Double?).map {
            try motionChange(.init(values: args.values.merging(["target": $0]) { _, v in v }), in: part).configuration
        } ?? AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        let adaptive = try args.optional("adaptive") ?? true, minimum: Double = try args.optional("minimumClearanceMM") ?? 0
        let clearanceBodyID: CADID? = try args.optional("clearanceBodyID")
        let samples = try await AssemblyInterference.checkTravel(move.id, in: part, baseline: baseline, configuration: move.configuration,
            adaptive: adaptive, minimumClearance: minimum, clearanceBodyID: clearanceBodyID, coordinate: move.coordinate, using: geometry)
        try source.validate()
        let helical = move.configuration.joints.first { $0.id == move.id && $0.kind == .helical }, coverage = AssemblyInterference.travelCoverage(samples)
        let results: [Object] = samples.map { s in
            compact(["position": s.value, "axialOffsetMM": helical?.axialOffset(at: s.value), "issues": s.report.issues.map(assemblyIssue),
                     "overlaps": s.report.overlaps.map { ["firstBody": $0.firstBodyID.description, "secondBody": $0.secondBodyID.description, "volumeMM3": $0.volume] as Object },
                     "shortfalls": s.report.shortfalls.map { ["firstBody": $0.firstBodyID.description, "secondBody": $0.secondBodyID.description, "distanceMM": $0.distance] as Object }])
        }
        // Keep the first observed violation separate from the tightest measured shortfall.
        let smallest = samples.flatMap { s in s.report.shortfalls.map { (s.value, $0) } }.min { $0.1.distance < $1.1.distance }.map { pos, gap -> Object in
            ["position": pos, "distanceMM": gap.distance, "bodyIDs": [gap.firstBodyID.description, gap.secondBodyID.description],
             "pose": compact(["motionID": move.id.description, "target": pos, "unit": move.unit, "axis": move.coordinate?.rawValue])]
        }
        return source.details.merging(compact([
            "motionID": move.id.description, "axis": move.coordinate?.rawValue ?? "primary", "unit": move.unit,
            "adaptive": adaptive, "samples": results, "sampledOnly": coverage == nil, "travelStatus": coverage?.rawValue ?? "sampledOnly",
            "intervals": zip(samples, samples.dropFirst()).compactMap { a, b in a.toNext.map { ["from": a.value, "to": b.value, "status": $0.rawValue] as Object } },
            "samplesComplete": samples.count >= AssemblyInterference.travelSampleCount && samples.allSatisfy(\.report.isComplete),
            "minimumClearanceMM": minimum, "clearanceBodyID": clearanceBodyID.map { $0.description as Any } ?? NSNull(),
            "firstSampledViolation": samples.first(where: \.report.hasViolation).map { $0.value as Any } ?? NSNull(),
            "firstSampledOverlap": samples.first(where: { !$0.report.overlaps.isEmpty }).map { $0.value as Any } ?? NSNull(),
            "start": samples.first?.value, "target": samples.last?.value, "smallestSampledShortfall": smallest
        ])) { _, v in v }
    }
}
