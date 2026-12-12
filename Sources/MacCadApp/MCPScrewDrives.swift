import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var leadScrewTool: Tool {
        tool("lead_screw", "Preview a native lead screw in the specified or active component. Dimensions are millimeters. Lead equals pitch times starts. Apply or cancel the plan.",
             ["revision": integer, "componentID": string, "name": string,
              "family": choice(LeadScrewFamily.allCases.map(\.rawValue)), "nominalDiameter": number, "pitch": number,
              "starts": integer, "hand": choice(LeadScrewHand.allCases.map(\.rawValue)), "length": number],
             requiring: ["revision", "family", "nominalDiameter", "pitch", "starts", "hand", "length"])
    }

    static var matchingNutTool: Tool {
        tool("matching_nut", "Preview a matching nut in the lead screw's component. Target the original active shaft output. Length and radial clearance are millimeters. Apply or cancel the plan.",
             ["revision": integer, "shaftBodyID": string, "featureID": string, "name": string,
              "length": number, "radialClearance": number], requiring: ["revision", "shaftBodyID", "length", "radialClearance"])
    }

    private static var driveArguments: Object {
        ["revision": integer, "name": string, "shaftBodyID": string, "nutBodyID": string, "angle": number]
    }

    static var createScrewDriveTool: Tool {
        tool("create_screw_drive", "Preview coupling a modeled shaft and matching nut from maccad_list_screw_drives. Angle is absolute in radians and defaults to zero. Apply or cancel the plan.",
             driveArguments, requiring: ["revision", "name", "shaftBodyID", "nutBodyID"])
    }

    static var editScrewDriveTool: Tool {
        tool("edit_screw_drive", "Preview a new name, absolute angle in radians, or replacement shaft and nut for a saved drive. Supply both body IDs together to change the pair. Apply or cancel the plan.",
             driveArguments.merging(["driveID": string]) { _, value in value }, requiring: ["revision", "driveID"])
    }

    func leadScrew(_ args: Arguments, componentID: CADID?) throws -> Feature {
        let screw = try LeadScrewParameters(family: args.required("family"), nominalDiameter: args.required("nominalDiameter"),
                                            pitch: args.required("pitch"), starts: args.required("starts"),
                                            hand: args.required("hand"), length: args.required("length"))
        return try Feature(.leadScrew(screw), inputs: [], name: args.optional("name"), componentID: componentID)
    }

    func matchingNut(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let id: CADID = try args.required("shaftBodyID")
        let producer: CADID? = try args.optional("featureID")
        guard let version = part.active[id], producer == nil || producer == version.featureId,
              let screw = part.leadScrewParameters(for: version) else {
            throw MCPFailure("Choose the current original Lead Screw output before applying other features to the shaft.")
        }
        let nut = try MatchingNutParameters(length: args.required("length"), radialClearance: args.required("radialClearance"))
        try nut.validate(for: screw)
        return try Feature(.matchingNut(nut), inputs: [.target(version)], name: args.optional("name"),
                           componentID: part.package.manifest.componentOwner(ofBody: id))
    }

    private func travelFields(_ travel: ScrewDrive.Travel) -> Object {
        ["unit": "rad", "minimum": max(travel.minimumAngle, ScrewDrive.angleRange.lowerBound),
         "maximum": min(travel.maximumAngle, ScrewDrive.angleRange.upperBound),
         "pitchMM": travel.pitch, "leadMM": travel.lead, "hand": travel.hand.rawValue,
         "neutralPositionMM": travel.neutralPosition, "maximumTravelMM": travel.maximumTravel]
    }

    func screwDriveSummary(_ drive: ScrewDrive, in part: PartEvaluation) -> Object {
        var item: Object = ["id": drive.id.description, "name": drive.name, "angle": drive.angle, "unit": "rad",
                            "shaftBodyID": drive.shaft.bodyID.description, "nutBodyID": drive.nut.bodyID.description]
        do {
            let travel = try drive.travel(in: part)
            item.merge(travelFields(travel)) { _, value in value }
            item["nutPositionMM"] = try travel.nutPosition(for: drive.angle)
        } catch {
            item["diagnostic"] = error.localizedDescription
        }
        if let issue = part.assembly.screwDriveDiagnostics[drive.id] { item["diagnostic"] = issue }
        return item
    }

    private func availableDrivePairs(in part: PartEvaluation, editing id: CADID?) throws -> [ScrewDrive.Pair] {
        let config = part.package.manifest.assemblyConfiguration
        if let id, !config.drives.contains(where: { $0.id == id }) {
            throw MCPFailure("Choose a saved drive from maccad_list_screw_drives.")
        }
        let others = config.drives.filter { $0.id != id }
        guard others.count + config.joints.count < AssemblyJoint.maximumCount else { return [] }
        var reserved = Set(others.flatMap { [$0.shaft.bodyID, $0.nut.bodyID] })
        reserved.formUnion(config.joints.map(\.child.bodyID))
        reserved.formUnion(part.fitFollowLinks.map(\.child.bodyId))
        return ScrewDrive.availablePairs(in: part).filter {
            !reserved.contains($0.shaft.bodyID) && !reserved.contains($0.nut.bodyID)
        }
    }

    func screwDriveList(_ args: Arguments, in part: PartEvaluation) throws -> Object {
        let manifest = part.package.manifest
        let pairs: [Object] = try availableDrivePairs(in: part, editing: args.optional("driveID")).map { pair in
            var item = travelFields(pair.travel)
            item["shaftBodyID"] = pair.shaft.bodyID.description
            item["nutBodyID"] = pair.nut.bodyID.description
            return item
        }
        return ["revision": manifest.revision, "availablePairs": pairs,
                "drives": manifest.screwDrives.map { screwDriveSummary($0, in: part) }]
    }

    private func screwDrive(_ args: Arguments, replacing prior: ScrewDrive?, in part: PartEvaluation) throws -> ScrewDrive {
        let shaft: ScrewDrive.Endpoint, nut: ScrewDrive.Endpoint
        if let prior, args.values["shaftBodyID"] == nil, args.values["nutBodyID"] == nil {
            shaft = prior.shaft
            nut = prior.nut
        } else {
            let shaftID: CADID = try args.required("shaftBodyID")
            let nutID: CADID = try args.required("nutBodyID")
            let available = try availableDrivePairs(in: part, editing: prior?.id)
            guard let pair = available.first(where: { $0.shaft.bodyID == shaftID && $0.nut.bodyID == nutID }) else {
                throw MCPFailure("Choose an available shaft and matching nut together from maccad_list_screw_drives.")
            }
            shaft = pair.shaft
            nut = pair.nut
        }
        let drive = try ScrewDrive(id: prior?.id ?? CADID(), name: args.optional("name") ?? prior?.name ?? "",
                                   shaft: shaft, nut: nut, angle: args.optional("angle") ?? prior?.angle ?? 0)
        guard drive != prior else { throw MCPFailure("Change a drive setting before previewing.") }
        return drive
    }

    func screwDriveStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        let before = history.current
        var config = before.package.manifest.assemblyConfiguration
        var prior: ScrewDrive?
        var affected = Set<CADID>()
        var index = config.drives.endIndex
        if command != .createScrewDrive {
            let id: CADID = try args.required("driveID")
            guard let match = config.drives.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Choose a saved drive from maccad_list_screw_drives.")
            }
            let saved = config.drives[match]
            affected = AssemblyJoint.movingBodies(for: saved, with: config, in: before)
            prior = config.drives.remove(at: match)
            index = match
        }
        let candidate: PartHistory.Candidate
        var result: Object
        if command == .removeScrewDrive, let prior {
            let keep: Bool = try args.required("keepPose")
            candidate = keep ? try await history.prepareAssemblyDetach(prior.id) : try await history.prepareAssemblyConfiguration(config)
            result = ["id": prior.id.description, "keepPose": keep]
            if keep {
                result["shaftMoveID"] = candidate.result.active[prior.shaft.bodyID]?.featureId.description
                result["nutMoveID"] = candidate.result.active[prior.nut.bodyID]?.featureId.description
            }
        } else {
            let drive = try screwDrive(args, replacing: prior, in: before)
            config.drives.insert(drive, at: index)
            candidate = try await history.prepareAssemblyConfiguration(config)
            affected.formUnion(AssemblyJoint.movingBodies(for: drive, with: config, in: candidate.result))
            result = screwDriveSummary(drive, in: candidate.result)
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        result["bodies"] = history.current.assembledBodies.filter { affected.contains($0.id) }.map(Self.bodySummary)
        return result
    }
}
