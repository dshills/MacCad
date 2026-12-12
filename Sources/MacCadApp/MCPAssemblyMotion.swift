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
