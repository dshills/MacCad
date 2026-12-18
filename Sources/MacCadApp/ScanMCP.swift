import MacCadSketch
import MacCadCore
import Foundation

extension MacCadMCP {
    static let scanTool = tool("reverse_engineer", """
        Fit an STL in active-component mm. Supply path, positive mmPerUnit, revision, action. For section choose axis x/y/z (default z), offsetMM, one-based contour in descending length, 3–64 stations and smooth. For patch, sample the high side along axis on a 25 × 25 grid and fit a rectangular bicubic Surface of depthMM (default 3). Section and patch preview by default. Set preview:false to add an editable 3D Sketch or Surface. Compare a matching Surface featureID using action compare. Grid values are model minus mesh along axis, U fastest, null where unsampled. Action recognize reports ranked primitive fits. To isolate part of the scan pass regionMinMM and regionMaxMM [x,y,z] after scale and translation. Only triangles entirely within the box are fitted. Read-only for recognize and compare.
        """, ["path":string,"mmPerUnit":number,"translationMM":spatialPoint,"action":choice(["section","recognize","patch","compare"]),
              "axis":choice(["x","y","z"]),"revision":integer,"offsetMM":number,"contour":integer,"stations":integer,"smooth":boolean,
              "regionMinMM":spatialPoint,"regionMaxMM":spatialPoint,"depthMM":number,"preview":boolean,"featureID":string],requiring:["revision","path","mmPerUnit","action"])

    func reverseEngineer(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let revision = doc.part.package.manifest.revision
        let owner = doc.activeComponentID
        let a: String = try args.required("action")
        let direction: String = try args.optional("axis") ?? "z"
        guard let action = ScanModeling.Action(rawValue:a), let axis = ScanModeling.Axis(rawValue:direction) else {
            throw MCPFailure("Use section, recognize, patch or compare with axis x, y or z.")
        }
        let preview: Bool = try args.optional("preview") ?? true
        let shift: SIMD3<Double> = try args.optional("translationMM") ?? .zero
        var request = ScanModeling.Request(action:action,axis:axis)
        if args.values["regionMinMM"] != nil || args.values["regionMaxMM"] != nil {
            guard action == .recognize else { throw MCPFailure("Use region bounds with recognize only.") }
            request.region = try .init(minimum:args.required("regionMinMM"),maximum:args.required("regionMaxMM"))
        }
        if action == .section {
            request.offset = try args.required("offsetMM")
            request.stations = try args.optional("stations") ?? 16
            request.smooth = try args.optional("smooth") ?? true
            request.contour = try args.optional("contour") ?? 1
        } else if action == .patch {
            request.depth = try args.optional("depthMM") ?? 3
        } else if action == .compare {
            let id: CADID = try args.required("featureID")
            let manifest = doc.part.package.manifest
            let active = owner ?? manifest.components.first?.id
            guard let f = manifest.features.first(where:{ $0.id == id }), doc.part.states[id] == .valid,
                  (f.componentID ?? manifest.components.first?.id) == active else {
                throw MCPFailure("Compare a valid Surface in the active component.")
            }
            request.comparison = SurfaceEdit.existing(id,in:doc.part)?.design
        }
        let mesh = try await MeshReference.load(args.path(extensions:["stl"]),scale:args.required("mmPerUnit"),offset:shift)
        let output = try await request.analyze(mesh)
        try Task.checkCancellation()
        try requireRevision(args,in:doc)
        guard owner == doc.activeComponentID else { throw MCPFailure("The active component changed. Try again.") }
        var result: Object = ["revision":revision, "action":a, "vertices":mesh.points.count]
        switch output {
        case .primitives(let scan):
            result["fits"] = try json(scan.fits)
            result["fittedVertices"] = scan.vertices
            result["fittedFacets"] = scan.facets
        case .section(let path, let count, let sketch, let samples):
            result["contours"] = count
            result["lengthMM"] = path.length
            result["sketch"] = try json(sketch)
            result["samplesMM"] = try json(samples)
        case .patch(let fit, _):
            result["design"] = try json(fit.design)
            result["deviation"] = try json(fit.deviation)
            result["gridSize"] = fit.resolution
            result["gridMM"] = try json(fit.cells)
        }
        if action == .section || action == .patch {
            let (id, volume) = try await output.create(in:doc,revision:revision,preview:preview)
            result["revision"] = doc.part.package.manifest.revision
            result["preview"] = preview
            if !preview { result["featureID"] = id }
            if let volume { result["volumeMM3"] = volume }
        }
        return result
    }
}
