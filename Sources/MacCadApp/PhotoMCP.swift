import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var photoReferenceTool: Tool {
        let pixel = array(number,min:2,max:2)
        let pick = modelingObject(["referenceID":string,"pixel":pixel], requiring:["referenceID","pixel"])
        return tool("photo_reference", """
        Manage calibrated photos and measurements. status lists references, observations and conflicts. inspect an absolute PNG, JPEG or HEIC path before import for oriented pixel dimensions. includeImage returns a PNG for inspect or a specific reference. For import supply path, plane XY/XZ/YZ, points in stored pixels (top-left, y down), widthMM and optional originMM [x,y,z] at first pin. Pick two pins along positive U or four corners TL TR BR BL and heightMM. update by referenceID, align pixel to world originMM, remove after deleting linked measurements. map converts points to mm. measure adds name, source photo (two points and referenceID), caliper or known (valueMM), and uncertaintyMM; removeMeasurement by measurementID. landmark triangulates samples from perpendicular views. wire takes stations (arrays of samples), closed, preview (default true), maximumErrorMM (default 0.5). Mutations require current revision.
        """, ["action":choice(["status","inspect","import","update","align","remove","map","measure","removeMeasurement","landmark","wire"]),
              "revision":integer,"referenceID":string,"path":string,"includeImage":boolean,"name":string,
              "plane":choice(PhotoPlane.self),"widthMM":number,"heightMM":number,"originMM":spatialPoint,
              "points":array(pixel,min:1,max:256),"pixel":pixel,"opacity":number,"visible":boolean,
              "measurementID":string,"source":choice(PhotoMeasurement.Source.self),"valueMM":number,"uncertaintyMM":number,
              "samples":array(pick,min:2,max:3),"stations":array(array(pick,min:2,max:3),min:2,max:256),
              "closed":boolean,"preview":boolean,"maximumErrorMM":number],requiring:["action"])
    }

    static var photoTraceTool: Tool {
        let pixel = array(number,min:2,max:2)
        return tool("photo_trace", """
        Trace a stored planar reference. analyze returns ranked contour indices, fitted sizes, kinds and errors in plane mm. Use includePoints for vertices. dark defaults true, threshold automatic or 0–1. Crop by minimumPixel and maximumPixel. toleranceMM controls fit. create uses selected indices, mode sketch, plate, ring, caseShell, pocket or adapter. clearanceMM adjusts fit, wallMM is border, depthMM is plate thickness or cavity depth, floorMM is extra. Preview by default; pass preview:false to commit. compare projects visible assembled bodyIDs over selected contours, reports approximate symmetric boundary errors and overlap. Use includeImage or overlay to write PNG, template to write 1:1 tiled A4 PDF. resolution 128–2400, edgeToleranceMM defaults to 0.3. Projection is a silhouette check, not proof of physical fit.
        """, ["action":choice(["analyze","create","compare","overlay","template"]),"referenceID":string,"revision":integer,
              "threshold":number,"dark":boolean,"minimumAreaMM2":number,"toleranceMM":number,"smooth":boolean,
              "minimumPixel":pixel,"maximumPixel":pixel,"includePoints":boolean,"indices":array(integer,min:1,unique:true),
              "mode":choice(PhotoTrace.Mode.self),"clearanceMM":number,"wallMM":number,"depthMM":number,"floorMM":number,
              "bodyIDs":array(string,min:1,unique:true),"resolution":integer,"edgeToleranceMM":number,
              "includeImage":boolean,"path":string,"overwrite":boolean,"preview":boolean],requiring:["action","referenceID","revision"])
    }

    private struct PhotoPick: Decodable {
        let referenceID: CADID
        let pixel: Point2
    }

    func photoReference(_ a: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        let action: String = try a.required("action")
        let include = try a.optional("includeImage") ?? false
        let manifest = doc.part.package.manifest
        var refs = manifest.photoReferences, readings = manifest.photoMeasurements
        var focus: CADID? = try a.optional("referenceID")
        func index(_ id: CADID?) throws -> Int {
            guard let i = refs.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Choose a saved referenceID.") }
            return i
        }
        func point(_ samples: [PhotoPick]) throws -> PhotoLandmark {
            try PhotoLandmark.fit(samples.map { (refs[try index($0.referenceID)],$0.pixel) })
        }
        func image(_ value: PhotoImage) async throws -> Data {
            try await Task.detached(priority:.userInitiated) { try PhotoVerification.png(value.cgImage()) }.value
        }
        var result: Object = [:]
        let read = ["status","inspect","landmark","map"].contains(action)
        if !read { try requireRevision(a,in:doc) }
        switch action {
        case "status": break
        case "inspect","import","update":
            let old = action == "update" ? refs[try index(focus)] : nil
            let photo: PhotoImage
            let name: String
            if let old {
                photo = old.image; name = old.name
            } else {
                let url = try a.path(extensions:["png","jpg","jpeg","heic","heif"])
                photo = try await Task.detached(priority:.userInitiated) { try PhotoImage(contentsOf:url) }.value
                name = url.deletingPathExtension().lastPathComponent
            }
            if action == "inspect" {
                if include { pngs.append(try await image(photo)) }
                return ["width":photo.width,"height":photo.height]
            }
            let points: [Point2]? = try a.optional("points")
            guard let pins = points ?? old?.calibration.points,
                  let width: Double = try a.optional("widthMM") ?? old?.calibration.widthMM else {
                throw MCPFailure("Supply scale pins and widthMM.")
            }
            let h: Double? = try a.optional("heightMM") ?? (pins.count == 4 ? old?.calibration.heightMM : nil)
            let calibration = PhotoCalibration(points:pins,widthMM:width,heightMM:h,
                origin:try a.optional("originMM") ?? old?.calibration.origin ?? .zero)
            let ref = PhotoReference(id:old?.id ?? CADID(),name:try a.optional("name") ?? name,image:photo,
                plane:try a.choice("plane",as:PhotoPlane.self) ?? old?.plane ?? .xy,calibration:calibration,
                opacity:try a.optional("opacity") ?? old?.opacity ?? 0.55,visible:try a.optional("visible") ?? old?.visible ?? true)
            if let old { let i = try index(old.id); refs[i] = ref } else { refs.append(ref) }
            focus = ref.id
        case "align":
            let i = try index(focus)
            try refs[i].align(pixel:a.required("pixel"),to:a.required("originMM"))
        case "remove":
            refs.remove(at:try index(focus)); focus = nil
        case "map":
            let ref = refs[try index(focus)], mapping = try ref.mapping()
            let points: [Point2] = try a.required("points")
            guard points.allSatisfy(ref.image.contains) else { throw MCPFailure("Pick points on the image.") }
            result["worldMM"] = try json(points.map(mapping.world))
        case "measure":
            let m = PhotoMeasurement(name:try a.required("name"),source:try a.required("source"),
                valueMM:try a.optional("valueMM"),uncertaintyMM:try a.required("uncertaintyMM"),
                referenceID:focus,points:try a.optional("points") ?? [])
            readings.append(m); result["measurementID"] = m.id.description
        case "removeMeasurement":
            let id: CADID = try a.required("measurementID")
            guard let i = readings.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Unknown measurementID.") }
            readings.remove(at:i)
        case "landmark":
            result["landmark"] = try json(point(a.required("samples")))
        case "wire":
            guard focus == nil else { throw MCPFailure("Supply referenceID on each station sample, not on the wire.") }
            let stations: [[PhotoPick]] = try a.required("stations")
            let fits = try stations.map(point)
            let maximum: Double = try a.optional("maximumErrorMM") ?? 0.5
            let preview: Bool = try a.optional("preview") ?? true
            guard fits.allSatisfy({ $0.maxErrorMM <= maximum }) else { throw MCPFailure("The registered views disagree. Inspect each landmark before creating the wire.") }
            let id = try await PhotoWire.create(fits.map(\.point),closed:a.optional("closed") ?? false,
                in:doc,revision:manifest.revision,preview:preview)
            result["landmarks"] = try json(fits); result["preview"] = preview
            if !preview { result["featureID"] = id.description }
        default: throw MCPFailure("Unknown photo reference action.")
        }
        if let focus {
            let ref = refs[try index(focus)]
            result["referenceID"] = focus.description
            if include { pngs.append(try await image(ref.image)) }
        }
        if action != "wire" {
            let current = doc.part.package.manifest
            guard current.documentId == manifest.documentId, current.revision == manifest.revision,
                  current.photoReferences == manifest.photoReferences, current.photoMeasurements == manifest.photoMeasurements else {
                throw MCPFailure("The document changed. Read the photo status and try again.")
            }
        }
        if !read && action != "wire" {
            try requireRevision(a,in:doc)
            try Task.checkCancellation()
            try doc.savePhotos(refs,readings)
        }
        result["revision"] = doc.part.package.manifest.revision
        result["references"] = try refs.map { r -> Object in
            ["id":r.id.description,"name":r.name,"plane":r.plane.rawValue,"width":r.image.width,"height":r.image.height,
             "calibration":try json(r.calibration),"visible":r.visible,"opacity":r.opacity]
        }
        result["measurements"] = try json(readings)
        result["resolved"] = try json(PhotoMeasurement.resolve(readings,references:refs))
        return result
    }
}

extension MacCadMCP {
    func photoTrace(_ a: Arguments, in window: DocumentWindow, pngs: inout [Data]) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(a,in:doc)
        let manifest = doc.part.package.manifest
        let id: CADID = try a.required("referenceID")
        let action: String = try a.required("action")
        guard let reference = manifest.photoReferences.first(where:{ $0.id == id }) else {
            throw MCPFailure("Choose a saved referenceID.")
        }
        let options = PhotoTrace.Options(threshold:try a.optional("threshold"),dark:try a.optional("dark") ?? true,
            minimumAreaMM2:try a.optional("minimumAreaMM2") ?? 1,toleranceMM:try a.optional("toleranceMM") ?? 0.3,
            smooth:try a.optional("smooth") ?? false,minimumPixel:try a.optional("minimumPixel"),maximumPixel:try a.optional("maximumPixel"))
        let owner = doc.activeComponentID
        let analysis = doc.photoAnalysis
        let trace = try await analysis.trace(reference, options: options)
        let loops = trace.loops
        try Task.checkCancellation()
        try requireRevision(a,in:doc)
        guard owner == doc.activeComponentID, analysis === doc.photoAnalysis else {
            throw MCPFailure("The document, active component or reference changed.")
        }
        let selected: [Int]? = try a.optional("indices")
        let ids = Set(selected ?? loops.map(\.index))
        let contours = loops.filter { ids.contains($0.index) }
        guard ids.count == contours.count, selected == nil || ids.count == selected?.count && !ids.isEmpty else {
            throw MCPFailure("Use distinct contour indices from analyze.")
        }
        let includePoints: Bool = try a.optional("includePoints") ?? false
        var result: Object = ["revision":manifest.revision,"referenceID":id.description,"count":loops.count]
        if action == "analyze" {
            result["loops"] = try contours.map { c -> Object in
                var r: Object = ["index":c.index,"kind":c.kind,"hole":c.hole,"areaMM2":c.areaMM2,
                    "centerMM":try json(c.center),"sizeMM":try json(c.sizeMM),"angleDegrees":c.angleDegrees,
                    "errorMM":c.errorMM,"arcs":c.arcCount,"splines":c.splineCount]
                if let radius = c.radiusMM { r["radiusMM"] = radius }
                if includePoints { r["pointsMM"] = try json(c.points) }
                return r
            }
            return result
        }
        if action == "create" {
            let design = PhotoTrace.Design(mode:try a.choice("mode",as:PhotoTrace.Mode.self) ?? .sketch,
                clearanceMM:try a.optional("clearanceMM") ?? 0,wallMM:try a.optional("wallMM") ?? 2,
                depthMM:try a.optional("depthMM") ?? 8,floorMM:try a.optional("floorMM") ?? 2)
            let preview: Bool = try a.optional("preview") ?? true
            let features = try await PhotoTrace.create(contours,reference:reference,design:design,in:doc,
                                                       revision:manifest.revision,preview:preview)
            result["preview"] = preview
            result["featureNames"] = features.map(\.name)
            if !preview { result["featureIDs"] = features.map { $0.id.description } }
            result["revision"] = doc.part.package.manifest.revision
            return result
        }
        guard ["compare","overlay","template"].contains(action) else { throw MCPFailure("Unknown trace action.") }
        let selection: [CADID]? = try a.optional("bodyIDs")
        let meshes = try PhotoVerification.meshes(doc,selection:selection)
        let resolution: Int = try a.optional("resolution") ?? 1200
        let tolerance: Double = try a.optional("edgeToleranceMM") ?? 0.3
        let requested: Bool = try a.optional("includeImage") ?? false
        guard tolerance.isFinite, tolerance >= 0 else { throw MCPFailure("Use a nonnegative edge tolerance.") }
        let comparison = try await analysis.compare(trace, indices:ids, meshes:meshes, resolution:resolution)
        let png: Data?
        if requested || action == "overlay" {
            png = try await Task.detached(priority:.userInitiated) {
                try PhotoVerification.png(comparison.overlay(reference,loops:contours,tolerance:tolerance))
            }.value
        } else { png = nil }
        @MainActor func checkProjection() throws {
            guard analysis === doc.photoAnalysis,
                  try PhotoVerification.meshes(doc,selection:selection).map(\.id) == meshes.map(\.id) else {
                throw MCPFailure("The model or visible bodies changed. Compare again.")
            }
        }
        try requireRevision(a,in:doc)
        try Task.checkCancellation()
        try checkProjection()
        result["comparison"] = try json(comparison.summary)
        if action != "compare" {
            let url = try a.path(extensions:[action == "template" ? "pdf" : "png"])
            try await writeExport(to:url,overwrite:a.overwrite(),in:window,beforeWrite:checkProjection) {
                if action == "overlay", let png { return png }
                return try await Task.detached { try comparison.template() }.value
            }
            result["path"] = url.path
        }
        if requested, let png { pngs.append(png) }
        return result
    }
}
