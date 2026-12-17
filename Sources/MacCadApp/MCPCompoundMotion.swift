import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let compoundMotionTool: Tool = {
        let joint = modelingObject(["name": string, "parent": integer, "axis": coordinates, "pivot": coordinates,
                                    "ratios": coordinates, "linear": boolean, "bodies": ["type":"array","items":string] as Object],
                                   requiring: ["name","axis","pivot","ratios","linear","bodies"])
        return tool("compound_motion", """
            Inspect, author or run an articulated assembly. Save joints in parent-first order, omitting parent for roots.
            Parent is a zero-based joint index. Axis and pivot (mm) use assembled coordinates. Ratios multiply the three
            degree inputs [drive, steering, pitch] to give degrees or linear mm. Assign each body ID only once.
            Save and clear accept preview. Show and play set controls. Pause freezes the current preview. Close restores
            assembly. Inspect with detail returns world transforms for the current pose. RPM controls the drive input.
            """, ["revision":integer,"action":choice(["inspect","save","clear","show","play","pause","close"]),
                  "joints":["type":"array","items":joint,"minItems":1,"maxItems":256] as Object,
                  "angleDegrees":number,"steeringDegrees":range(-180...180),"pitchDegrees":range(-65...45),
                  "rpm":range(-30...30),"preview":boolean,"detail":boolean], requiring:["revision","action"])
    }()

    func compoundMotion(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        let action: String = try args.required("action")
        guard revision == doc.part.package.manifest.revision, !doc.saving else {
            throw MCPFailure("Finish saving and read the current revision.")
        }
        guard args.values["joints"] == nil || action == "save",
              args.values["preview"] == nil || ["clear","save"].contains(action),
              ["play","show"].contains(action) || ["angleDegrees","steeringDegrees","pitchDegrees","rpm"].allSatisfy({ args.values[$0] == nil }) else {
            throw MCPFailure("Use joints with save, preview with save or clear, and controls with show or play.")
        }
        var reply: Object = [:]
        switch action {
        case "save","clear":
            try requireRevision(args, in: doc)
            var package = doc.part.package
            let preview: Bool = try args.optional("preview") ?? false
            let rig: CompoundMotion? = action == "clear" ? nil : CompoundMotion(joints: try args.required("joints"))
            try rig?.validate(members: Set(doc.part.assembledBodies.map(\.id)))
            if rig != package.manifest.compoundMotion {
                package.manifest.compoundMotion = rig
                _ = try await doc.evaluateMCPModel(at: revision, preview: preview) { try await $0.prepare(package) }
            }
            reply["preview"] = preview
        case "play","show","pause":
            guard doc.compoundState != nil || (action != "pause" && doc.canOpenCompound) else {
                throw MCPFailure("Check the saved joints, active bodies and current editor before starting playback.")
            }
            var state = doc.compoundState ?? CompoundControls()
            state.angle = try args.optional("angleDegrees") ?? state.angle
            state.pitch = try args.optional("pitchDegrees") ?? state.pitch
            state.steering = try args.optional("steeringDegrees") ?? state.steering
            state.rpm = try args.optional("rpm") ?? state.rpm
            guard abs(state.angle) <= 1e9, (-65...45).contains(state.pitch), abs(state.steering) <= 180, abs(state.rpm) <= 30 else {
                throw MCPFailure("Use ±180° steering, −65° to +45° pitch, ±30 rpm and up to one billion degrees of drive travel.")
            }
            state.playing = action == "play"
            doc.showCompound(state)
        case "close": doc.closeCompound()
        case "inspect": break
        default: throw MCPFailure("Unknown compound motion action.")
        }
        let manifest = doc.part.package.manifest
        reply["revision"] = manifest.revision
        reply["configured"] = manifest.compoundMotion != nil
        reply["active"] = doc.compoundState != nil
        reply["playing"] = doc.compoundState?.playing ?? false
        if action == "inspect", let rig = manifest.compoundMotion { reply["joints"] = try json(rig.joints) }
        if let state = doc.compoundState {
            reply["angleDegrees"] = state.angle
            reply["steeringDegrees"] = state.steering
            reply["pitchDegrees"] = state.pitch
            reply["rpm"] = state.rpm
            reply["movingBodies"] = doc.compoundPose.count
            if try args.optional("detail") == true {
                reply["transforms"] = try doc.compoundPose.keys.sorted().map { id -> Object in
                    ["body": id.description, "transform": try json(doc.compoundPose[id]!.transform)]
                }
            }
        }
        return reply
    }
}
