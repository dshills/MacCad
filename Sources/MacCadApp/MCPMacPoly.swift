import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var macPolyTool: Tool {
        tool("macpoly", """
        Link the open assembly to MacPoly. status lists eligible sculpt surfaces. All other actions require the current model revision. connect publishes visible parts to an absolute .cadlink path and keeps updating until disconnect or close. resume reconnects an existing link from this same CAD document with newly chosen access and motion settings. Optional sculptBody is one eligible body ID. Set motion to sample the saved mechanism with optional seconds, fps (12/24/30) and turns (compound only). refresh republishes. Open the file with MacPoly cad_link_load and export edits with cad_link_return. review takes an absolute .cadreturn path and optional toleranceMM (0.25 default), previews a rebuild and returns a reviewToken. apply takes that token and commits the reviewed changes in one undo step. discard forgets the review. disconnect leaves files alone.
        """, ["action":choice(["status","connect","resume","refresh","review","apply","discard","disconnect"]), "revision":integer,
              "path":string, "overwrite":boolean, "sculptBody":string, "motion":boolean, "seconds":range(0.25...60),
              "fps":integer, "turns":range(-20...20), "toleranceMM":range(0.0001...1), "reviewToken":string],
             requiring:["action"])
    }

    func macPoly(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action")
        let session = doc.macPoly
        if action != "status" {
            let revision: UInt64 = try args.required("revision")
            guard revision == doc.part.package.manifest.revision else { throw MCPFailure("Read the current revision before changing the link.") }
        }
        switch action {
        case "status": break
        case "connect", "resume":
            let settings = MacPolySession.Settings(url: try args.path(extensions: ["cadlink"]),
                 target: try args.optional("sculptBody"), motion: try args.optional("motion") ?? false,
                 seconds: try args.optional("seconds"), fps: try args.optional("fps") ?? 24, turns: try args.optional("turns") ?? 1)
            guard settings.motion || !args.hasAny(["seconds","fps","turns"]) else { throw MCPFailure("Enable motion before choosing clip settings.") }
            try await session.start(settings, document: doc, overwrite: args.overwrite(), resume: action == "resume")
        case "refresh": try await session.publish(doc)
        case "disconnect": session.stop()
        case "discard": session.discardReview()
        case "review":
            _ = try await session.inspect(args.path(extensions: ["cadreturn"]), document: doc,
                                          tolerance: args.optional("toleranceMM") ?? 0.25)
        case "apply": try await session.apply(args.required("reviewToken"), document: doc)
        default: throw MCPFailure("Choose a MacPoly link action.")
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "connected": session.settings != nil,
                              "publishing":session.busy, "current":session.published?.snapshot.evaluation == doc.part.evaluationID]
        if action == "status" {
            result["sculptBodies"] = doc.exportScope().visibleBodies.filter { MacPolySculpt.supports(body:$0.id, in:doc.part) }
                .map { ["id":$0.id.description, "name":$0.label] }
        }
        result["path"] = session.settings?.url.path
        result["issue"] = session.issue
        if let publication = session.published {
            let snapshot = publication.snapshot
            result["linkID"] = snapshot.linkID.uuidString
            result["linkRevision"] = snapshot.revision.uuidString
            result["publishedRevision"] = publication.modelRevision
            result["parts"] = snapshot.inputs.count
            result["frames"] = snapshot.frames.count
            result["sculptBody"] = snapshot.target?.description
        }
        if let review = session.review {
            result["reviewToken"] = review.token.uuidString
            result["changedParts"] = review.names
            result["finishCount"] = review.appearances.count
            if let fit = review.fit { result["fit"] = try json(fit.report) }
        }
        return result
    }
}
