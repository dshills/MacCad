import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var scanStudioTool: Tool {
        let picks = array(spatialPoint,min:3,max:256)
        return tool("scan_studio", """
        Inspect and design around one embedded scan. All edits require revision and default to preview. Repeat with preview:false to apply. status lists scan bounds, links, trials and available bodies. load replaces the observation from absolute path (.obj, .ply, .stl, .xyz), clean processes the current scan, merge aligns another file using 3–256 corresponding sourceMM and fixedMM landmarks after scale (mm/unit). voxelMM and noiseRadiusMM default to zero. remove clears only the scan. recognize reports ranked candidates in regionMinMM…regionMaxMM along axis x/y/z (default z). Repeat settings with candidate (one-based) and reconstruct, cover (axial gap on high side), sleeve, pocket or coupon. Set depthMM (6), clearanceMM per side (0.25), wallMM and floorMM (2), couponFraction (0.25). record targetMM and measuredMM for a single gap. useCorrection adds the last target minus measured gap. resetTrials clears history. link creates or replaces a length parameter with a scan span (axis) or a saved measurementID plus offsetMM. refresh all or a named parameter after recalibration. unlink by parameter or parameterID. fit compares points against one visible bodyID, sampled from insertionMM to zero in steps. toleranceMM defaults to 0.2 and uncertaintyMM 0.05. Contact and clearance are sampled, not collision certification. includeSamples adds per-point data, includeImage returns a projected inspection PNG.
        photos accepts an absolute folder path of 6–200 overlapping images, masking defaults true. For a photo cloud first calibrate with spanMM for the full axis, or picks of two zero-based points plus an optional third to align XY. status with startPoint and pointCount returns up to 1000 point coordinates. measureRim uses an optional region on an XY rim, high Z face. widthMM/heightMM override observed spans. rim.clearance checks the proposed CAD opening against samples within depthMM. Negative minimumMM indicates overlap at pointMM. wallPointMM is its nearest point on the inside edge. maxRadiusForGapMM is omitted if even square corners cannot meet clearanceMM. The last print verdict covers spans only. fieldGauge and fieldCap use clearanceMM per side, cornerMM inside radius, depthMM, wallMM, floorMM and couponFraction for the gauge. recordRim takes profile, designedMM and actualMM [width,height] of a printed opening. Use a separate profile per interface, material, printer and orientation. useCorrection applies median XY bias. toleranceMM and uncertaintyMM are per-side gap limits. clearRim clears one profile.
        On the original Bronica Field Kit recipe, measureRim with useKitValues:true starts from the saved script values. Explicit dimensions override them. Median correction replaces any recipe correction. rim.clearance.sampledDepthMM gives the depth spanned by in-band points. Zero means only one plane, even if the sampled gap is clear. To review the proposal load script_studio document, then preview with scriptValues as values. No script runs during measurement.
        """,["action":choice(ScanStudio.Action.self),"revision":integer,"preview":boolean,"useKitValues":boolean,
              "masking":boolean,"picks":array(integer,min:2,max:3,unique:true),"spanMM":number,
              "startPoint":integer,"pointCount":integer,"widthMM":number,"heightMM":number,"cornerMM":number,
              "profile":string,"designedMM":array(number,min:2,max:2),"actualMM":array(number,min:2,max:2),
              "path":string,"scale":number,"voxelMM":number,"noiseRadiusMM":number,"minNeighbors":integer,
              "sourceMM":picks,"fixedMM":picks,"regionMinMM":spatialPoint,"regionMaxMM":spatialPoint,
              "axis":choice(ScanModeling.Axis.self),"toleranceMM":number,"candidate":integer,
              "depthMM":number,"clearanceMM":number,"wallMM":number,"floorMM":number,
              "couponFraction":number,"useCorrection":boolean,"parameter":string,"parameterID":string,
              "offsetMM":number,"measurementID":string,"targetMM":number,"measuredMM":number,
              "bodyID":string,"uncertaintyMM":number,"insertionMM":spatialPoint,"steps":integer,
              "sampleLimit":integer,"includeSamples":boolean,"includeImage":boolean],requiring:["action"])
    }

    func scanStudio(_ a: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        var command = ScanStudio()
        command.action = try a.required("action")
        if command.action != .status { try requireRevision(a,in:doc) }
        if try a.optional("useKitValues") ?? false {
            guard command.action == .measureRim, let kit = ScanStudio.FieldKit(doc.part.package.manifest.scriptRecipe) else {
                throw MCPFailure("Use kit values with measureRim on the original Bronica Field Kit recipe.")
            }
            kit.load(into:&command)
        }
        if command.action == .load || command.action == .merge { command.path = try a.path(extensions:["xyz","stl","obj","ply"]) }
        if command.action == .photos {
            let path: String = try a.required("path")
            guard path.hasPrefix("/"), !path.contains("\0") else { throw MCPFailure("Choose an absolute local photo folder.") }
            command.path = URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
        }
        command.field.masking = try a.optional("masking") ?? true
        command.field.spanMM = try a.optional("spanMM") ?? 0
        command.field.picks = try a.optional("picks") ?? []
        command.field.widthMM = try a.optional("widthMM") ?? command.field.widthMM
        command.field.heightMM = try a.optional("heightMM") ?? command.field.heightMM
        command.field.cornerMM = try a.optional("cornerMM") ?? command.field.cornerMM
        command.field.profile = try a.optional("profile") ?? ""
        command.field.designedMM = try a.optional("designedMM") ?? .zero
        command.field.actualMM = try a.optional("actualMM") ?? .zero
        command.preview = try a.optional("preview") ?? true
        command.scale = try a.optional("scale") ?? 1
        command.voxelMM = try a.optional("voxelMM") ?? 0
        command.noiseRadiusMM = try a.optional("noiseRadiusMM") ?? 0
        command.minNeighbors = try a.optional("minNeighbors") ?? 2
        command.source = try a.optional("sourceMM") ?? []
        command.target = try a.optional("fixedMM") ?? []
        command.axis = try a.optional("axis") ?? .z
        command.regionMinMM = try a.optional("regionMinMM")
        command.regionMaxMM = try a.optional("regionMaxMM")
        command.toleranceMM = try a.optional("toleranceMM") ?? command.toleranceMM
        command.candidate = try a.optional("candidate") ?? 1
        command.depthMM = try a.optional("depthMM") ?? command.depthMM
        command.wallMM = try a.optional("wallMM") ?? command.wallMM
        command.floorMM = try a.optional("floorMM") ?? command.floorMM
        command.couponFraction = try a.optional("couponFraction") ?? command.couponFraction
        command.clearanceMM = try a.optional("clearanceMM") ?? command.clearanceMM
        command.useCorrection = try a.optional("useCorrection") ?? false
        command.parameter = try a.optional("parameter") ?? ""
        command.measurementID = try a.optional("measurementID")
        command.parameterID = try a.optional("parameterID")
        command.offsetMM = try a.optional("offsetMM") ?? 0
        command.targetMM = try a.optional("targetMM") ?? 0
        command.measuredMM = try a.optional("measuredMM") ?? 0
        command.bodyID = try a.optional("bodyID")
        command.uncertaintyMM = try a.optional("uncertaintyMM") ?? command.uncertaintyMM
        command.insertionMM = try a.optional("insertionMM") ?? .zero
        command.steps = try a.optional("steps") ?? command.steps
        command.sampleLimit = try a.optional("sampleLimit") ?? command.sampleLimit
        let include: Bool = try a.optional("includeSamples") ?? false
        let image: Bool = try a.optional("includeImage") ?? false
        let output = try await command.run(doc)
        let m = doc.part.package.manifest
        let study = m.scanStudy ?? ScanStudy()
        var r: Object = ["revision":m.revision, "preview":output.preview, "message":output.message,
                         "changesMM":output.changes, "trials":try json(study.trials),
                         "featureNames":output.features.map(\.name)]
        if !output.preview || command.action == .refresh || command.action == .link {
            r["featureIDs"] = try json(output.features.map(\.id))
            r["bodyIDs"] = try json(output.changedBodies)
        }
        if let plan = output.plan {
            r["rim"] = try json(plan)
            if command.action == .measureRim, let kit = ScanStudio.FieldKit(m.scriptRecipe) {
                do {
                    let values = try kit.proposed(command,plan:plan)
                    r["scriptValues"] = values.keys.sorted().map { ["name":$0,"value":values[$0]!] as Object }
                } catch { r["scriptNotice"] = error.localizedDescription }
            }
        }
        if let capture = output.capture { r["capture"] = try json(capture) }
        if let rms = output.rmsMM { r["alignmentRMSMM"] = rms }
        if let volume = output.volumeMM3 { r["volumeMM3"] = volume }
        if let scan = output.observation {
            r["scan"] = ["name":scan.name,"points":scan.points.count,"triangles":scan.triangles.count,
                         "minimumMM":vector(scan.minimum),"maximumMM":vector(scan.maximum)] as Object
            if image { pngs.append(try ScanStudioPlot.png(scan, fit:output.fit, tolerance:command.toleranceMM, uncertainty:command.uncertaintyMM,overlay:output.overlay,rim:output.plan)) }
        }
        if let report = output.recognition { r["recognition"] = try json(report) }
        if let report = output.fit, var fit = try json(report) as? Object {
            fit["count"] = report.samples.count
            if !include { fit.removeValue(forKey:"samples") }
            r["fit"] = fit
        }
        if command.action == .status {
            r["objectCaptureAvailable"] = PhotoCaptureCloud.supported
            r["coupons"] = try json(study.coupons ?? [])
            if let count: Int = try a.optional("pointCount") {
                let start: Int = try a.optional("startPoint") ?? 0
                guard let scan = study.scan, (1...1000).contains(count), scan.points.indices.contains(start) else {
                    throw MCPFailure("Choose a start point in the scan and 1–1000 points.")
                }
                r["pointsMM"] = try json(Array(scan.points[start...].prefix(count)))
                r["startPoint"] = start
            }
            let visible = Set(doc.photoBodies.map(\.id))
            r["bodies"] = m.bodies.filter { visible.contains($0.id) }.map { ["id":$0.id.description,"name":$0.name] }
            r["links"] = try study.links.map { link -> Object in
                var row = try json(link) as? Object ?? [:]
                row["parameter"] = m.parameterName(for:link.parameterID)
                row["proposedMM"] = try? study.reading(link,in:m)
                return row
            }
            r["readings"] = try json(PhotoMeasurement.resolve(m.photoMeasurements,references:m.photoReferences))
            if let trial = study.trials.last { r["correctionMM"] = trial.correctionMM }
        }
        return r
    }
}
