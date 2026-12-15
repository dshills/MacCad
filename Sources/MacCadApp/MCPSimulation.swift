import MacCadPersistence
import MacCadCore
import SwiftUI

struct IndexAlternative: Sendable {
    let geometry: MotorDrive.IndexGeometry
    let rpm, radius, span, web, lostDegrees: Double
    var d: Double { geometry.centersMM }
    var roller: Double { geometry.rollerRadiusMM }
    var crank: Double { geometry.throwMM }
    var width: Double { geometry.slotWidthMM }

    static func rank(_ intent: MotorDrive.Intent, objective: String) throws -> [Self] {
        let n = intent.positions
        guard (3...16).contains(n), (0.01...60).contains(intent.indexSeconds),
              (20...1000).contains(intent.envelopeMM), (0...10).contains(intent.minimumPlayMM) else {
            throw MCPFailure("Use 3–16 stations, 0.01–60 s, 20–1,000 mm housing span and 0–10 mm play per side.")
        }
        let rpm = 60 * (0.5 - 1 / Double(n)) / intent.indexSeconds
        guard (0.1...3000).contains(rpm) else { throw MCPFailure("Increase index time to stay below 3,000 rpm.") }
        var options = [Self]()
        let pitch = Double.pi / Double(n)
        // Search half-millimeter center distances at five roller sizes.
        // Retain one optimum per roller to avoid several almost identical answers.
        for fraction in [0.012, 0.016, 0.020, 0.024, 0.028] {
            let r = max(0.8, (fraction * intent.envelopeMM * 10).rounded() / 10)
            let c = max(intent.minimumPlayMM, 0.02)
            var best: Self?
            for i in 8...Int(intent.envelopeMM * 2) {
                let d = Double(i) / 2
                let offset = d * sin(pitch)
                let web = 2 * ((d - offset) * sin(pitch) - (r + c))
                let wheel = hypot(d * cos(pitch), r + c) + 0.35
                let span = max(2 * wheel, d + offset + r + 0.5 + wheel)
                guard span <= intent.envelopeMM - 0.1, web >= max(1, 0.9 * r),
                      offset >= 2 * (r + 0.5), d - offset >= 2 * (r + c) + 1 else { continue }
                let g = try MotorDrive.IndexGeometry(slots: n, centersMM: d, rollerRadiusMM: r, slotWidthMM: 2 * (r + c))
                let play = (g.halfPitch + g.angle(at: 0.5)) * 180 / .pi
                guard play < 180 / Double(n) else { continue }
                best = Self(geometry: g, rpm: rpm, radius: wheel, span: span, web: web, lostDegrees: play)
                if objective == "compact" { break }
            }
            if let best, !options.contains(where: { $0.roller == best.roller }) { options.append(best) }
        }
        return options.sorted {
            if objective == "compact" && $0.span != $1.span { return $0.span < $1.span }
            if objective == "roller" && $0.roller != $1.roller { return $0.roller > $1.roller }
            if $0.lostDegrees != $1.lostDegrees { return $0.lostDegrees < $1.lostDegrees }
            return $0.web > $1.web
        }
    }
}

extension MacCadMCP {
    static let indexRequirements = modelingObject(
        ["positions": integer, "indexSeconds": number, "envelopeMM": number, "minimumPlayMM": number],
        requiring: ["positions","indexSeconds","envelopeMM","minimumPlayMM"])
    static var indexTool: Tool {
        Tool("maccad_design_indexer", "Rank editable external Geneva drives for an index window in seconds, overall span in mm and minimum roller side clearance. Choose 3–16 stations. Objective defaults to precision (least half-index lost motion). Returns a bounded search and steps for the selected rank. Preview on an empty part. Check the actual assembly and motor after applying. Optional path exports a comparison PNG.",
             ["intent": indexRequirements, "objective": choice(["precision","compact","roller"]),
              "rank": integer, "path": string, "overwrite": boolean], requiring: ["intent"])
    }

    func designIndexer(_ args: Arguments) async throws -> Object {
        let intent: MotorDrive.Intent = try args.required("intent")
        let objective: String = try args.optional("objective") ?? "precision"
        let rank: Int = try args.optional("rank") ?? 1
        guard ["precision","compact","roller"].contains(objective), (1...5).contains(rank) else {
            throw MCPFailure("Choose precision, compact or roller and rank 1–5.")
        }
        let candidates = try IndexAlternative.rank(intent, objective: objective)
        let rows = candidates.enumerated().map { i, a -> Object in
            ["rank": i + 1, "rpm": a.rpm, "centerDistanceMM": a.d, "throwMM": a.crank, "spanMM": a.span,
             "wheelRadiusMM": a.radius, "rollerRadiusMM": a.roller, "slotWidthMM": a.width, "minimumWebMM": a.web,
             "sidePlayMM": a.geometry.clearanceMM, "halfIndexLagDegrees": a.lostDegrees,
             "angleDegrees": (0...60).map { a.geometry.angle(at: Double($0) / 60) * 180 / .pi }]
        }
        var report: Object = ["alternatives": rows, "objective": objective, "rank": rank, "intent": try json(intent),
                              "scope": "Five roller sizes at 0.5 mm center increments. Geometric timing and slot play only. Verify bearing, load and solid clearances separately."]
        guard rank <= candidates.count else {
            report["status"] = "unavailable"
            report["reason"] = candidates.isEmpty ? "Allow a larger housing or less side play to leave material between adjacent slot roots." : "Select an available rank."
            return report
        }
        report["status"] = "matched"
        let criterion = objective == "compact" ? "smallest assembly span" : objective == "roller" ? "largest roller" : "least angular lag at mid-index"
        report["reason"] = "Ranked by " + criterion + " among feasible geometries. Ties favor more material between adjacent slots."
        report["steps"] = try indexSteps(candidates[rank-1], intent: intent)
        if args.values["path"] != nil {
            report["path"] = try await exportGraph(IndexComparison(options: candidates, rank: rank, objective: objective), args)
        }
        return report
    }

    private func indexSteps(_ a: IndexAlternative, intent: MotorDrive.Intent) throws -> [Object] {
        var steps = [Object]()
        func add(_ command: String, _ arguments: Object, _ alias: String? = nil) {
            var item: Object = ["command": "maccad_" + command, "arguments": arguments]
            item["as"] = alias
            steps.append(item)
        }
        func circle(_ radius: Double, _ x: Double = 0) -> Object {
            ["shape":"circle","radius":radius,"x":x,"y":0]
        }
        func sketch(_ name: String, _ profiles: [Object], _ z: Double) {
            let rows = profiles.enumerated().map { i, p in p.merging(["id":"p" + String(i)]) { x,_ in x } }
            add("create_sketch_geometry", ["name":name,"plane":"XY","offset":z,"entities":[],"profiles":rows], name + "Profile")
        }
        func extrude(_ name: String, _ profiles: [Object], _ z: Double, _ depth: Double, _ material: String) {
            sketch(name, profiles, z)
            add("extrude", ["sketch":"$" + name + "Profile","distance":depth], name)
            add("set_body", ["body":"$" + name + ".bodyID","name":name,"appearance":material])
        }
        let root = a.d - a.crank
        extrude("Wheel",[circle(a.radius),circle(root * 0.32)],1,5,"turnedBrass")
        let slots = (0..<intent.positions).map { i -> Object in
            let angle = Double(2*i + 1) * a.geometry.halfPitch
            return ["shape":"slot","width":a.width,"centerDistance":a.radius - root + a.width,
                    "x":root * cos(angle),"y":root * sin(angle),"angleDegrees":angle * 180 / .pi]
        }
        sketch("Slots", slots, 0)
        add("extrude",["sketch":"$SlotsProfile","distance":7,"mode":"cut","target":"$Wheel.bodyID"])
        let arm: Object = ["shape":"slot", "x":a.d+a.crank,"y":0,"angleDegrees":180,"centerDistance":a.crank,"width":2 * a.roller + 1]
        extrude("Throw",[arm,circle(a.roller * 0.5, a.d)],-3,3,"racingEnamel")
        extrude("Roller",[circle(a.roller, a.d + a.crank)],0,7,"polishedSteel")
        let motor: Object = ["kind":"motor","body":"$Throw.bodyID","followers":["$Roller.bodyID"],"axis":"z","pivot":[a.d,0,0]]
        let contact: Object = ["roller":"$Roller.bodyID","wheel":"$Wheel.bodyID","slots":intent.positions]
        let wheel: Object = ["kind":"rotateTrack","body":"$Wheel.bodyID","axis":"z","pivot":[0,0,0],"contact":contact]
        let drive: Object = ["rpm":a.rpm,"turns":1,"intent":try json(intent),"stages":[motor,wheel]]
        add("motor",["action":"save","drive":drive])
        return steps
    }

    func exportGraph(_ content: some View, _ args: Arguments) async throws -> String {
        let destination = try args.path(extensions: ["png"])
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw MCPFailure("Could not render the simulation sheet.")
        }
        let replace: Bool = try args.optional("overwrite") ?? false
        try await STEPDestination.write(to: destination, replacingExisting: replace) { staged in try data.write(to: staged) }
        return destination.path
    }
}
