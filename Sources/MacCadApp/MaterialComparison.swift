import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var materialDifferenceTool: Tool {
        tool("material_difference", "Compare a body in the current revision with a ready planId or a measured studyID and index (optional cornerIndex). Measure added, removed and retained volumes in assembled coordinates, including placement changes. includeImage defaults to true for a matched Studio sheet. No changes.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "body": string, "includeImage": boolean], requiring: ["revision", "body"], readOnly: true)
    }

    func materialDifference(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        guard args.values["planId"] != nil || args.values["studyID"] != nil else {
            throw MCPFailure("Choose a planId or a studyID with a row index to compare.")
        }
        let id: CADID = try args.required("body")
        let image: Bool = try args.optional("includeImage") ?? true
        let before = doc.part, camera = doc.camera
        let source = try await inspectionSource(args, in: doc)
        guard let old = before.assembledBodies.first(where: { $0.id == id }),
              let new = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose one body present in both designs. Use review_changes for new or deleted bodies.")
        }

        let a = old.scene, b = new.scene
        let removed = try await doc.geometry.materialDifference(a.solid, minus: b.solid, includeMesh: image)
        try source.validate()
        let added = try await doc.geometry.materialDifference(b.solid, minus: a.solid, includeMesh: image)
        try source.validate()
        let retained = try await doc.geometry.clearance(between: a.solid, and: b.solid, includeOverlapMesh: false).overlapVolume
        try source.validate()
        let v1 = a.properties.volume, v2 = b.properties.volume
        func reconciles(_ change: Double, _ volume: Double) -> Bool {
            abs(retained + change - volume) <= max(1e-6, volume * 1e-7)
        }
        guard reconciles(removed.volume, v1), reconciles(added.volume, v2) else {
            throw MCPFailure("The two cuts disagree with the shared volume. MacCad could not verify this comparison.")
        }

        var result = source.details
        result["body"] = id.description
        result["beforeMM3"] = v1
        result["afterMM3"] = v2
        result["netChangeMM3"] = v2 - v1
        result["retainedMM3"] = retained
        for (key, change) in [("removed", removed), ("added", added)] {
            result[key + "MM3"] = change.volume
            result[key + "SolidCount"] = change.properties?.solidCount ?? 0
            if let p = change.properties {
                result[key + "BoundsMM"] = ["minimum": vector(p.minimum), "maximum": vector(p.maximum)]
            }
        }
        guard image else { return (result, []) }
        func panel(_ label: String, _ body: EvaluatedBody, _ part: PartEvaluation) -> StudySheet.Panel {
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            return .init(bodies: ViewportPNG.comparisonBodies([body], records), label: label,
                         dimensions: records[id]?.name ?? "Body", measurement: "\(StudySheet.number(body.scene.properties.volume)) mm³",
                         flagged: false)
        }
        var panels = [panel("Current", old, before), panel("Proposed", new, source.part)]
        for (change, cut) in [(removed, true), (added, false)] {
            guard let p = change.properties else { continue }
            guard let mesh = change.mesh else {
                result["imageUnavailable"] = "The changed material could not be meshed within the display budget."
                return (result, [])
            }
            panels.append(.init(bodies: [.init(mesh: mesh, preset: cut ? .anodizedRed : .cobaltMetallic)],
                                label: p.solidCount == 1 ? "1 solid" : "\(p.solidCount) solids",
                                dimensions: cut ? "Material removed" : "Material added",
                                measurement: "\(StudySheet.number(p.volume)) mm³", flagged: cut))
        }
        do {
            let png = try await StudySheet.render(panels, view: camera, preset: .gallery)
            try source.validate()
            return (result, [png])
        } catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
    }
}
