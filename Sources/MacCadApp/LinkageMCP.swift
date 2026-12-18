import Foundation
import MacCadCore

extension MacCadMCP {
    static let linkageSchema: Object = {
        let cam = modelingObject([
            "startDegrees": ["type":"number", "minimum":0, "exclusiveMaximum":360],
            "durationDegrees": range(1...360), "liftDegrees": range(-180...180)
        ], requiring: ["startDegrees", "durationDegrees", "liftDegrees"])
        let motor = modelingObject(["constraint": integer, "ratio": number, "cam": cam],
                                   requiring: ["constraint","ratio"])
        let trace = modelingObject(["body": string, "point": spatialPoint], requiring: ["body","point"])
        let load = modelingObject(["body": string, "center": spatialPoint, "massKG": number,
                                   "inertiaKGMM2": spatialPoint, "forceN": spatialPoint, "point": spatialPoint],
                                  requiring: ["body","center","massKG"])
        return modelingObject([
            "drivers": ["type":"array","items":motor,"minItems":1,"maxItems":32],
            "sweepDegrees":number, "steps":integer, "rpm":number, "inputRadiusMM":number,
            "tracer":trace, "gravity":spatialPoint, "loads":["type":"array","items":load,"maxItems":128]
        ], requiring:["drivers"])
    }()

    static let linkageTool = tool("linkage", """
        Solve a motor-driven assembly_mechanism through a full or partial cycle. Supply study or use its
        saved settings. For each independent hinge, choose a one-based constraint number and signed ratio.
        Positive rotates B relative to A about A's axis from the current pose. Optional driver.cam uses
        ratio × input as cam phase. After startDegrees each turn, the hinge rises and returns over
        durationDegrees following liftDegrees × sin⁴(π × fraction), holding outside that interval.
        Motion is relative to the initial phase. With cams, frames include driverDegrees in driver order.
        Defaults 360 degrees, 72 steps,
        30 RPM, 25 mm input radius, Earth gravity along -Z. Tracer, mass center and force point are authored
        mm on a member body. Loads sum. Unspecified links are massless. Gravity in m/s², forceN in fixed world
        coordinates at point (default center), principal inertiaKGMM2 along authored XYZ at center. Constant
        speed inverse dynamics with ideal joints. Reactions on B use minimum-norm sharing. Pass includePoses
        or includeReactions for all steps. If stop is present, only the returned frames are valid. Use
        previewStep for a zero-based transient pose (-1 closes it), play:true to start or play:false to pause,
        applyStep to commit one, saveStudy to
        store inputs, clearStudy to detach them. By default the document stays unchanged.
        """, ["revision":integer, "study":linkageSchema, "includePoses":boolean, "includeReactions":boolean,
              "saveStudy":boolean, "clearStudy":boolean, "applyStep":integer,
              "play":boolean, "previewStep":["type":"integer","minimum":-1]], requiring:["revision"])

    func linkage(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let manifest = doc.part.package.manifest
        let supplied: LinkageStudy? = try args.optional("study")
        let preview: Int? = try args.optional("previewStep")
        let play: Bool? = try args.optional("play")
        let apply: Int? = try args.optional("applyStep")
        let save = try args.optional("saveStudy") ?? false
        let clear = try args.optional("clearStudy") ?? false
        let poses = try args.optional("includePoses") ?? false
        let reactions = try args.optional("includeReactions") ?? false
        let revision: UInt64 = try args.required("revision")
        func checkRevision() throws {
            if save || clear || apply != nil || doc.linkageState == nil {
                try requireRevision(args, in: doc)
            } else if revision != doc.part.package.manifest.revision || doc.saving {
                throw MCPFailure("Finish saving and read the current revision.")
            }
        }
        try checkRevision()
        guard (preview == nil && play == nil) || (!save && !clear && apply == nil) else {
            throw MCPFailure("Preview the linkage separately from applying a pose or editing the saved study.")
        }
        if preview == -1 {
            guard play != true else { throw MCPFailure("Close playback separately.") }
            doc.closeLinkage()
            return ["revision":manifest.revision, "previewStep":-1]
        }
        guard var graph = manifest.mechanism else { throw MCPFailure("Define an assembly mechanism first.") }
        if clear {
            guard supplied == nil, !save, apply == nil else { throw MCPFailure("Clear the saved study separately.") }
            if graph.study != nil {
                graph.study = nil
                try await doc.setMechanism(graph, at: manifest.revision, preview:false)
            }
            return ["revision":doc.part.package.manifest.revision, "configured":false]
        }
        let state = doc.linkageState
        let live = state?.graph == graph ? state : nil
        let updating = play != nil || preview != nil
        guard let study = supplied ?? (updating ? live?.study : nil) ?? graph.study else {
            throw MCPFailure("Supply a study with one driven hinge per independent motion.")
        }
        let report: LinkageStudy.Report
        if let live, live.study == study {
            report = live.report
        } else {
            let work = Task.detached(priority: .userInitiated) { [graph] in try graph.run(study) }
            report = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        }
        try Task.checkCancellation()
        try checkRevision()
        if let step = preview ?? apply, !report.frames.indices.contains(step) {
            throw MCPFailure("Use a solved step in 0–\(report.frames.count-1). \(report.stop ?? "")")
        }
        let hasCam = study.drivers.contains { $0.cam != nil }
        var frames = [Object]()
        for (step,frame) in report.frames.enumerated() {
            var row: Object = ["step":step, "degrees":frame.degrees]
            if hasCam { row["driverDegrees"] = study.drivers.map { $0.angleDegrees(at: frame.degrees) } }
            if let p = frame.trace { row["trace"] = vector(p) }
            if poses || step == preview || step == apply { row["poses"] = try json(frame.poses) }
            if let d = frame.dynamics {
                var data: Object = ["torqueNM":d.torqueNM,"kineticJ":d.kineticJ,"potentialJ":d.potentialJ,
                                    "equivalentInertiaKGM2":d.equivalentInertiaKGM2,"driverTorquesNM":d.driverTorquesNM]
                data["mechanicalAdvantage"] = d.mechanicalAdvantage
                if reactions || step == preview || step == apply { data["reactions"] = try json(d.reactions) }
                row["dynamics"] = data
            }
            frames.append(row)
        }
        if updating {
            if let active = doc.linkageState, active.graph == graph, active.study == study {
                doc.seekLinkage(preview ?? active.step)
            } else {
                try doc.showLinkage(graph: graph, study: study, report: report, step: preview ?? 0)
            }
            if play == true { doc.playLinkage() }
        }
        if save || apply != nil {
            if save { graph.study = study }
            if let apply { graph = graph.at(report.frames[apply], drivenBy: study) }
            try await doc.setMechanism(graph, at:manifest.revision, preview:false)
        }
        var response: Object = ["revision":doc.part.package.manifest.revision, "configured":graph.study != nil,
                                "study":try json(study), "frames":frames, "complete":report.stop == nil]
        response["stop"] = report.stop
        if updating {
            response["previewStep"] = doc.linkageState?.step
            response["playing"] = doc.linkageState?.playing
        }
        response["appliedStep"] = apply
        return response
    }
}
