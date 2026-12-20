import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let fiveAxisTool: Tool = {
        let fields = ["x","y","z","a","c"]
        let pos = modelingObject(Dictionary(uniqueKeysWithValues: fields.map { ($0,number) }), requiring: fields)
        let stop = modelingObject(["phase": range(0...360),"position":pos],requiring:["phase","position"])
        let setup = modelingObject(["axes":array(integer,min:5,max:5,unique:true),"toolTip":coordinates,
                                    "lower":pos,"upper":pos,"path":array(stop,min:2,max:256),"payload":strings],
                                   requiring:["axes","toolTip","lower","upper","path"])
        return tool("five_axis", """
            XYZ head over A (X tilt) and C (local Z table). Save setup on an existing compound_motion rig.
            axes are zero-based joint indices X,Y,Z,A,C. Distances in mm, angles in degrees. toolTip is at home.
            Path runs home to home over 0…360°. Optional payload IDs ride XYZ after a separate tool exchange.
            Forward or show uses position. Inverse uses workPoint and workDirection toward the spindle in untilted
            coordinates, returning alternatives near seed. Search tests straight joint moves from seed (default home)
            to those alternatives. Sweep checks positions (one for static) or the saved axis path, with other
            channels parked at zero. Checks moving versus against or all differently driven groups including
            fixed obstacles, ignoring rigid pairs. Envelope gives conservative swept-volume coverage over
            the same path for moving bodies on a 64³ grid. Hex columns are X-fast XY order, low bit at low Z.
            Use image:true for plan and elevation. Touch counts as blocked. An inconclusive result is not a pass.
            """,["revision":integer,"action":choice(["inspect","save","clear","forward","inverse","show","sweep","search","envelope"]),
                 "setup":setup,"preview":boolean,"position":pos,"seed":pos,"workPoint":coordinates,"workDirection":coordinates,
                 "image":boolean,"positions":array(pos,min:1,max:256),"moving":strings,"against":strings,"gapMM":range(0...100000)],
                 requiring:["revision","action"])
    }()

    func fiveAxis(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        let revision: UInt64 = try args.required("revision"), action: String = try args.required("action")
        var package = doc.part.package
        guard revision == package.manifest.revision, !doc.saving, var rig = package.manifest.compoundMotion else {
            throw MCPFailure("Use a saved compound motion study and the current revision.")
        }
        var reply: Object = [:]
        let saving = action == "save" || action == "clear"
        let solving = action == "inverse" || action == "search"
        guard !args.has("setup") || action == "save", !args.has("preview") || saving,
              !args.has("position") || ["forward","show"].contains(action),
              !args.has("positions") || ["sweep","envelope"].contains(action),
              !args.has("image") || action == "envelope",
              !args.has("moving") || ["sweep","search","envelope"].contains(action),
              !args.hasAny(["seed","workPoint","workDirection"]) || solving,
              !args.hasAny(["against","gapMM"]) || ["search","sweep"].contains(action) else {
            throw MCPFailure("Check five-axis arguments for this action.")
        }
        if saving {
            try requireRevision(args,in:doc)
            let preview = try args.optional("preview") ?? false
            rig.machine = action == "save" ? try args.required("setup") : nil
            try rig.validate(members:Set(doc.part.assembledBodies.map(\.id)))
            if rig != package.manifest.compoundMotion {
                package.manifest.compoundMotion = rig
                _ = try await doc.evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
            }
            reply["preview"] = preview
        }
        reply["revision"] = doc.part.package.manifest.revision
        reply["configured"] = rig.machine != nil
        guard let machine = rig.machine else {
            if action == "inspect" || saving { return reply }
            throw MCPFailure("Save a five-axis setup first.")
        }
        if action == "inspect" || saving {
            reply["setup"] = try json(machine)
            let state = doc.compoundState ?? .init()
            reply["solution"] = try json(machine.forward(state.axes ?? machine.programmed(state.angle),rig:rig))
            reply["auxiliaryDriveDegrees"] = state.angle
            return reply
        }
        if action == "show" || action == "forward" {
            let p: FiveAxisMachine.Position = try args.required("position")
            guard p.values.allSatisfy({ abs($0) < 1e8 }) else { throw MCPFailure("Use finite coordinates.") }
            let result = machine.forward(p,rig:rig)
            if action == "show" {
                guard result.overtravel.isEmpty, doc.compoundState != nil || doc.canOpenCompound else {
                    throw MCPFailure("Check axis limits and close other editors.")
                }
                doc.showCompound(.init(axes:p))
            }
            reply["solution"] = try json(result)
            return reply
        }
        let bodies = doc.part.assembledBodies
        let moving: [CADID]? = try args.optional("moving"), against: [CADID]? = try args.optional("against")
        let gap: Double = try args.optional("gapMM") ?? 0
        func check(_ positions: [FiveAxisMachine.Position]) async throws -> FiveAxisMachine.Clearance {
            let result = try await machine.sweep(positions,rig:rig,bodies:bodies,moving:moving.map(Set.init),
                against:against.map(Set.init),gap:gap,geometry:doc.geometry,envelopeOnly:action == "envelope")
            guard revision == doc.part.package.manifest.revision else { throw MCPFailure("Model changed. Repeat the clearance check.") }
            return result
        }
        if action == "sweep" || action == "envelope" {
            let positions = try args.optional("positions") ?? machine.path.map(\.position)
            let report = try await check(positions)
            if let map = report.envelope {
                reply["envelope"] = try json(map)
                if try args.optional("image") == true { pngs.append(try MachineMap(map:map).png()) }
            } else { reply["clearance"] = try json(report) }
        } else if solving {
            let seed: FiveAxisMachine.Position = try args.optional("seed") ?? .init()
            let candidates = try machine.inverse(point:args.required("workPoint"),direction:args.required("workDirection"),seed:seed,rig:rig)
            reply["solutions"] = try json(candidates)
            if action == "search" {
                var trials = [Object]()
                for (i,option) in candidates.enumerated() where option.overtravel.isEmpty {
                    let report = try await check([seed,option.position])
                    trials.append(["index":i,"clearance":try json(report)])
                    if report.status == "clear" {
                        reply["selected"] = try json(option)
                        break
                    }
                }
                reply["trials"] = trials
                reply["found"] = reply["selected"] != nil
            }
        } else { throw MCPFailure("Unknown five-axis action.") }
        return reply
    }
}
