import Foundation
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static let machineLoadTools: [Tool] = {
        let v = array(number, min: 3, max: 3)
        let mat = modelingObject(
            ["name": string, "density": number, "youngMPa": number, "yieldMPa": number],
            requiring: ["name", "density", "youngMPa", "yieldMPa"])
        let beam = modelingObject(
            [
                "lengthMM": number, "widthMM": number, "heightMM": number, "wallMM": number,
                "maxDeflectionMM": number, "direction": v,
            ],
            requiring: ["lengthMM", "widthMM", "heightMM", "wallMM", "maxDeflectionMM", "direction"])
        let axis = modelingObject(
            [
                "start": number, "end": number, "maxEffort": number, "maxBearingN": number,
                "maxPowerW": number, "material": mat, "beam": beam, "payloadKg": number, "payloadAt": v,
                "springRate": number, "neutral": number,
            ], requiring: ["start", "end"])
        let base = modelingObject(
            ["center": v, "widthMM": number, "depthMM": number, "marginMM": number],
            requiring: ["center", "widthMM", "depthMM", "marginMM"])
        let index = intRange(0...31)
        let search = modelingObject(
            [
                "slide": index, "drive": index, "steps": intRange(2...101), "lowMM": number,
                "highMM": number, "ballastKg": array(number, min: 1, max: 32),
                "pivotOffsetsMM": array(number, min: 1, max: 32),
                "pivotDirection": v, "minimizeBearing": boolean,
            ], requiring: ["slide", "drive", "lowMM", "highMM", "steps"])
        let plan = modelingObject(
            [
                "seconds": number, "gravity": number, "axes": array(axis, min: 1, max: 32), "fallback": mat,
                "footprint": base, "search": search, "pivotJoint": index, "pivotShiftMM": v,
            ], requiring: ["seconds", "axes", "fallback"])
        return [
            tool(
                "machine_loads",
                """
                Inspect joints and material presets, simulate prescribed inverse dynamics or balance a counterweight.
                Uses supplied plan, live draft or saved settings, in that order. Zero-based parent-first joints.
                World rest points in mm, start/end/neutral in degrees or mm, springRate in Nm/rad or N/m.
                Density kg/m³, effort Nm or N. Material overrides body densities. Payload is added to geometry.
                Balance tests up to 256 combinations, ranking by added mass then peak effort or peak force if minimizeBearing. Show the returned best plan to preview before saving.
                Show, play, scrub, pause and close affect preview only. Save persists the plan, clear removes it.
                Results are sampled engineering estimates, with weak-axis rectangular cantilever estimates where supplied.
                """,
                [
                    "revision": integer,
                    "action": choice([
                        "inspect", "simulate", "balance", "show", "play", "scrub", "pause", "close", "save", "clear",
                    ]),
                    "plan": plan, "fraction": number, "samples": intRange(3...601),
                ], requiring: ["revision", "action"])
        ]
    }()

    func machineLoads(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        let action: String = try args.required("action")
        guard revision == doc.part.package.manifest.revision, !doc.saving,
            let rig = doc.part.package.manifest.compoundMotion
        else { throw MCPFailure("Use the latest revision of a compound assembly.") }
        let supplied: RigDynamics? = try args.optional("plan")
        let session = doc.dynamicsSession
        let plan = supplied ?? session?.plan ?? rig.dynamics ?? RigDynamics(joints: rig.joints.count)
        let count: Int = try args.optional("samples") ?? 121
        let fraction: Double = try args.optional("fraction") ?? session?.fraction ?? 0
        guard (0...1).contains(fraction), (3...601).contains(count) else {
            throw MCPFailure("Check fraction and sample count.")
        }
        var result: Object = [:]
        switch action {
        case "inspect":
            result["materials"] = try json(RigDynamics.Material.library)
            result["joints"] = try json(rig.joints)
            result["plan"] = try json(plan)
        case "simulate", "balance", "show", "play":
            let existing = session?.id
            if action == "play", supplied == nil, session != nil {
                doc.scrubLoads(fraction)
                doc.playLoads(true)
                break
            }
            let (preview, search) = try await doc.analyzeLoads(plan, samples: count, balance: action == "balance")
            if action == "simulate" || action == "balance" {
                let bytes = try await Self.runDetached { try JSONEncoder().encode(preview.report) }
                guard doc.part.package.manifest.revision == revision else { throw MCPFailure("Assembly changed. Try again.") }
                result["report"] = MCPServer.EncodedMember(bytes: bytes)
                if let search { result["balance"] = try json(search) }
            } else {
                guard doc.dynamicsSession?.id == existing else { throw MCPFailure("Load preview changed.") }
                try doc.presentLoads(preview, fraction: fraction)
                if action == "play" { doc.playLoads(true) }
            }
        case "pause", "scrub":
            guard session != nil else { throw MCPFailure("Show Machine Loads first.") }
            doc.playLoads(false)
            if action == "scrub" { doc.scrubLoads(try args.required("fraction")) }
        case "close": if session != nil { doc.closeCompound() }
        case "save", "clear": try await doc.saveLoads(action == "clear" ? nil : plan, at: revision)
        default: throw MCPFailure("Unknown Machine Loads operation.")
        }
        result["revision"] = doc.part.package.manifest.revision
        result["active"] = doc.dynamicsSession != nil
        if let saved = doc.part.package.manifest.compoundMotion?.dynamics { result["savedPlan"] = try json(saved) }
        if let s = doc.dynamicsSession {
            result["activePlan"] = try json(s.plan)
            result["playing"] = s.playing
            result["frame"] = try json(s.frame)
            result["fraction"] = s.fraction
        }
        return result
    }
}
