import Foundation
import MacCadCore
import MacCadSketch
import simd

extension ScanObservation {
    var cloud: ScanCloud { ScanCloud(points: points, triangles: triangles) }
}

/// One command path for the Mac sheet and MCP. Read-only analyses capture an
/// immutable observation. Any change is committed against the captured revision.
struct ScanStudio: Sendable, Equatable {
    typealias Point = SIMD3<Double>
    enum Action: String, Codable, CaseIterable, Sendable {
        case photos, calibrate, measureRim, recordRim, clearRim, fieldGauge, fieldCap
        case status, load, clean, merge, remove, recognize, reconstruct
        case link, refresh, unlink, cover, sleeve, pocket, fit, coupon, record, resetTrials
    }
    var action: Action = .status
    var field = Field()
    var path: URL?
    var scale = 1.0, voxelMM = 0.0, noiseRadiusMM = 0.0
    var minNeighbors = 2
    var source: [Point] = [], target: [Point] = []
    var axis: ScanModeling.Axis = .z
    var toleranceMM = 0.2
    var regionMinMM: Point?, regionMaxMM: Point?
    var candidate = 1
    var depthMM = 6.0, clearanceMM = 0.25, wallMM = 2.0, floorMM = 2.0
    var couponFraction = 0.25
    var useCorrection = false
    var parameter = ""
    var measurementID: CADID?
    var parameterID: CADID?
    var offsetMM = 0.0
    var bodyID: CADID?
    var uncertaintyMM = 0.05
    var insertionMM = Point.zero
    var steps = 8, sampleLimit = 10000
    var targetMM = 0.0, measuredMM = 0.0
    var preview = true

    struct Output {
        var capture: ScanStudy.Capture?
        var plan: FitPlan?
        var message = ""
        var observation: ScanObservation?
        var rmsMM: Double?
        var recognition: ScanRecognition.Report?
        var fit: ScanFit.Report?
        var features: [Feature] = []
        var changes = [String: Double]()
        var changedBodies: [CADID] = []
        var preview = false
        var overlay: DisplayMesh?
        var volumeMM3: Double?
    }

    func process(_ previous: ScanObservation?) throws -> (ScanObservation, Double?) {
        var input: ScanCloud
        let name: String
        if action == .clean, let previous {
            input = previous.cloud; name = previous.name
        } else {
            guard let path, action == .load || action == .merge else { throw MCPFailure("Choose a scan file first.") }
            input = try ScanCloud.load(path)
            name = path.lastPathComponent
        }
        input = try input.processed(scale:scale, voxelMM:voxelMM, noiseRadiusMM:noiseRadiusMM, minNeighbors:minNeighbors)
        var residual: Double?
        if action == .merge {
            guard let previous else { throw MCPFailure("Load the fixed scan first.") }
            let aligned = try previous.cloud.merged(with:input, source:source, target:target)
            input = aligned.cloud; residual = aligned.rmsMM
        }
        return (try ScanObservation(name:action == .merge ? previous?.name ?? name : name,
            points:input.points, triangles:input.triangles), residual)
    }

    // MOD-137. Explicit refresh keeps recalibration non-destructive. Store
    // absolute corrections, never accumulate deltas on repeated refresh.
    func update(_ manifest: inout PartManifest) throws -> [String:Double] {
        var study = manifest.scanStudy ?? ScanStudy()
        var params = manifest.parameters ?? []
        let id = parameterID ?? manifest.parameterIdentity(named:parameter)
        if action == .unlink {
            guard let id, study.links.contains(where: { $0.parameterID == id }) else { throw MCPFailure("Choose a linked parameter.") }
            study.links.removeAll { $0.parameterID == id }
            manifest.scanStudy = study == ScanStudy() ? nil : study
            return [:]
        }
        if action == .link {
            guard !parameter.isEmpty, parameterID == nil else { throw MCPFailure("Supply the length parameter name.") }
            if !params.contains(where: { $0.name == parameter }) {
                params.append(.init(name:parameter, kind:.length, formula:try ParameterFormula("1", unit:.mm)))
            }
            manifest.setParameters(params)
            guard let target = manifest.parameterIdentity(named:parameter) else { throw MCPFailure("Use a valid parameter name.") }
            study.links.removeAll { $0.parameterID == target }
            study.links.append(.init(parameterID:target, measurementID:measurementID,
                axis:measurementID == nil ? axis.index : nil, offsetMM:offsetMM))
        }
        try study.validate()
        var changes = [String:Double]()
        for link in study.links {
            if action == .link && manifest.parameterName(for:link.parameterID) != parameter { continue }
            if action == .refresh && (parameterID != nil || !parameter.isEmpty) && link.parameterID != id { continue }
            guard let name = manifest.parameterName(for:link.parameterID),
                  let i = params.firstIndex(where: { $0.name == name && $0.kind == .length }),
                  !manifest.isParameterLocked(name) else { throw MCPFailure("A linked length was removed or locked. Unlock or unlink it before refreshing.") }
            let mm = try study.reading(link, in:manifest)
            guard mm.isFinite, abs(mm) <= 1e7 else { throw MCPFailure("Check the measurement and offset.") }
            let text = String(format:"%.12f",locale:Locale(identifier:"en_US_POSIX"),mm)
            params[i] = .init(name:name, kind:.length, formula:try ParameterFormula(text,unit:.mm,locale:Locale(identifier:"en_US_POSIX")))
            changes[name] = mm
        }
        guard !changes.isEmpty else { throw MCPFailure("Link a length parameter to an observation first.") }
        manifest.setParameters(params)
        manifest.scanStudy = study
        _ = try manifest.parameterValues()
        return changes
    }

    func analyze(_ scan: ScanObservation) throws -> ScanRecognition.Report {
        try ScanRecognition.analyze(scan.cloud, axis:axis.index, toleranceMM:toleranceMM,
            regionMinMM:regionMinMM, regionMaxMM:regionMaxMM)
    }

    /// MOD-138, MOD-140. Offset a measured cross section in its own plane.
    /// The fit coupon is a shortened open sleeve, or a central fraction of a skin.
    func recipe(_ report: ScanRecognition.Report, owner: CADID?, trial: ScanStudy.Trial?) throws -> PhotoTrace.Stock {
        guard let fit = report.candidates.first(where: { $0.index == candidate }) else {
            throw MCPFailure("Analyze this region and choose a candidate.")
        }
        if action == .reconstruct {
            return .init(features:try report.features(index:candidate,depthMM:depthMM,componentID:owner))
        }
        guard !useCorrection || trial != nil else { throw MCPFailure("Record a fit trial before using its correction.") }
        let correction = useCorrection ? trial?.correctionMM ?? 0 : 0
        let gap = clearanceMM + correction
        guard gap >= 0, gap <= 10000, (0.05...10000).contains(wallMM),
              action != .coupon || (0.02...0.95).contains(couponFraction) else {
            throw MCPFailure("Check corrected gap, wall and coupon fraction (0.02–0.95).")
        }
        if var panel = fit.surface, action == .cover || action == .coupon {
            panel.origin[axis.index] += gap + wallMM
            panel.depth = wallMM
            if action == .coupon {
                let inset = (1 - couponFraction) / 2
                panel.trimU = [inset,1-inset]; panel.trimV = panel.trimU
            }
            try panel.validate()
            let f = Feature(.spatial(.surface(panel)), inputs:[], name:action == .coupon ? "Cover coupon" : "Conforming cover", componentID:owner)
            return .init(features:[f])
        }
        guard fit.canCreate, action != .cover, fit.kind == "plate" || fit.kind == "cylinder",
              (0.05...10000).contains(depthMM), action != .pocket || (0.05...10000).contains(floorMM) else {
            throw MCPFailure("Use a surface for Cover or a plate or cylinder for a sleeve or pocket. Set positive depths.")
        }
        let datum: DatumPlane = [.yz,.xz,.xy][axis.index], frame = SketchFrame(datum)
        func uv(_ p: Point) -> Point2 { [simd_dot(p,frame.xDirection),simd_dot(p,frame.yDirection)] }
        let center = uv(fit.centerMM)
        var draft = SketchDraft()
        func loop(_ offset: Double) throws -> [CADID] {
            let count = draft.entities.count
            if fit.kind == "plate", let size = fit.sizeMM {
                let span = uv(size) + Point2(repeating:offset * 2)
                let r = (fit.radiusMM ?? 0) + offset
                if r > 0 {
                    try draft.positionedRoundedRectangle(anchor:center,placement:.center,width:span.x,height:span.y,radius:r)
                } else {
                    try draft.positionedRectangle(anchor:center,placement:.center,width:span.x,height:span.y)
                }
            } else if let radius = fit.radiusMM {
                try draft.positionedCircle(center:center,radius:radius + offset)
            } else { throw MCPFailure("The fit has no usable outside profile.") }
            return draft.entities.dropFirst(count).filter(\.contributesToProfile).map(\.id)
        }
        let outside = try loop(gap + wallMM), inside = try loop(gap)
        let floor = action == .pocket ? floorMM : 0
        let length = action == .coupon ? depthMM * couponFraction : depthMM
        let base = simd_dot(fit.centerMM,frame.normal) - (fit.depthMM ?? 0) / 2 - floor
        let sketch = Feature(.sketch(.init(frame:frame,draft:draft,planeOffset:base)), inputs:[.datum(datum)], name:"Clearance profile", componentID:owner)
        let edges = action == .pocket ? outside : outside + inside
        let solid = Feature(.extrude(.init(distance:length + floor,profileCurveIDs:edges)),inputs:[.profile(sketch.id)],
            name:action == .coupon ? "Fit coupon" : action == .pocket ? "Pocket blank" : "Fitted sleeve",componentID:owner)
        let cut = action == .pocket ? ExtrudeParameters(distance:length,mode:.cut,startOffset:floor,profileCurveIDs:inside) : nil
        return .init(features:[sketch,solid],cut:cut)
    }
}

extension ScanStudio {
    private func compare(_ scan: ScanObservation, mesh: DisplayMesh) throws -> ScanFit.Report {
        guard mesh.indices.count <= ScanCloud.triangleLimit * 3, mesh.vertices.count <= ScanCloud.pointLimit else {
            throw ScanCloud.sizeError
        }
        let p = mesh.vertices.map { mesh.worldPoint($0.position) }
        var faces = [SIMD3<Int>]()
        for i in stride(from:0,to:mesh.indices.count,by:3) {
            let t = SIMD3<Int>(Int(mesh.indices[i]),Int(mesh.indices[i+1]),Int(mesh.indices[i+2]))
            if simd_length_squared(simd_cross(p[t.y]-p[t.x],p[t.z]-p[t.x])) > 0 { faces.append(t) }
        }
        return try ScanFit.analyze(scan:scan.cloud,body:.init(points:p,triangles:faces),toleranceMM:toleranceMM,
            uncertaintyMM:uncertaintyMM,insertionMM:insertionMM,steps:steps,sampleLimit:sampleLimit)
    }

    @MainActor func run(_ doc: SceneDocument, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Output {
        var package = doc.part.package
        let manifest = package.manifest, revision = manifest.revision
        var study = manifest.scanStudy ?? ScanStudy()
        var output = Output(observation:study.scan)
        func check() throws {
            try Task.checkCancellation()
            guard doc.part.package.manifest.revision == revision, doc.part.package.manifest.documentId == manifest.documentId else {
                throw MCPFailure("The design changed. Repeat the scan operation.")
            }
        }
        func analyzeRim(_ observation: ScanObservation, _ snapshot: ScanStudy) async throws -> FitPlan {
            let cached = doc.rimSection
            let worker = Task.detached(priority:.userInitiated) {
                let section: RimSection
                if let cached, cached.matches(self) { section = cached }
                else { section = try RimSection(observation,request:self) }
                return (section,try fitPlan(section,study:snapshot))
            }
            let (section,plan) = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            try check()
            doc.rimSection = section
            return plan
        }
        output.capture = study.capture
        if study.needsScale && ![.status,.photos,.calibrate,.clean,.load,.remove,.unlink,.resetTrials,.clearRim].contains(action) {
            throw MCPFailure("Calibrate the photo cloud with a known span first.")
        }
        switch action {
        case .status: return output
        case .photos,.calibrate,.recordRim,.clearRim:
            switch action {
            case .photos:
                guard let path else { throw MCPFailure("Choose a photo folder.") }
                let capture = try await PhotoCaptureCloud.reconstruct(path,masking:field.masking,progress:progress)
                study.scan = try ScanObservation(name:"Photo capture",points:capture.points,triangles:[])
                study.capture = .init(photos:capture.photos,skipped:capture.skipped,originalCount:capture.originalCount)
                output.message = "\(capture.photos) photos · \(capture.skipped) skipped · Calibrate before measuring."
            case .calibrate:
                guard let scan = study.scan else { throw MCPFailure("Load a scan first.") }
                study.scan = try calibrated(scan)
                study.capture?.calibratedMM = field.spanMM
                output.message = "Calibrated · Review linked dimensions before refreshing."
            case .recordRim,.clearRim:
                let profile = field.profile.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !profile.isEmpty else { throw MCPFailure("Name this process and interface.") }
                var coupons = study.coupons ?? []
                if action == .clearRim {
                    coupons.removeAll { $0.profile == profile }
                    output.message = "Cleared the selected process."
                } else {
                    guard let scan = study.scan else { throw MCPFailure("Load a scan first.") }
                    coupons.append(.init(profile:profile,designedMM:field.designedMM,actualMM:field.actualMM))
                    study.coupons = coupons
                    try study.validate()
                    let assessment = try await analyzeRim(scan,study)
                    output.plan = assessment
                    output.message = assessment.verdict
                }
                study.coupons = coupons.isEmpty ? nil : coupons
            default: break
            }
            try check()
            try study.validate()
            output.observation = study.scan
            output.capture = study.capture
            output.preview = preview
            if !preview { try doc.saveScanStudy(study,revision:revision) }
            return output
        case .load,.clean,.merge,.remove,.record,.resetTrials,.unlink:
            switch action {
            case .load,.clean,.merge:
                let old = study.scan
                let (new,rms) = try await Task.detached(priority:.userInitiated) { try process(old) }.value
                if action == .load || action == .merge { study.capture = nil }
                if action == .clean && scale != 1 { study.capture?.calibratedMM = nil }
                study.scan = new
                output.rmsMM = rms
                output.message = "\(new.points.count) points · \(new.triangles.count) faces"
                if let rms { output.message += String(format:" · %.4f mm alignment RMS",rms) }
                if !study.links.isEmpty { output.message += " · Review links to update dimensions." }
            case .remove:
                study.capture = nil
                study.scan = nil
                output.message = "Scan removed. Existing features remain editable."
            case .record:
                let trial = ScanStudy.Trial(targetMM:targetMM,measuredMM:measuredMM)
                study.trials.append(trial)
                output.message = String(format:"Gap correction %+.3f mm",trial.correctionMM)
            case .resetTrials:
                study.trials.removeAll()
                output.message = "Cleared trial history."
            case .unlink:
                _ = try update(&package.manifest)
                study = package.manifest.scanStudy ?? ScanStudy()
                output.message = "Unlinked. The parameter retains its value."
            default: break
            }
            try check()
            try study.validate()
            output.observation = study.scan
            output.capture = study.capture
            output.preview = preview
            if !preview { try doc.saveScanStudy(study, revision:revision) }
            return output
        case .link,.refresh:
            output.changes = try update(&package.manifest)
            let before = doc.part
            let result = try await doc.evaluateMCPModel(at:revision,preview:preview) { history in
                try await history.prepareParameterEdit(package)
            }
            let previous = Dictionary(uniqueKeysWithValues:manifest.features.map { ($0.id,$0.parameters) })
            output.features = result.package.manifest.features.filter { previous[$0.id] != $0.parameters }
            output.changedBodies = result.bodies.filter { body in
                before.versions[body.version]?.scene.solid !== body.scene.solid
            }.map(\.id)
            output.overlay = result.bodies.first(where: { output.changedBodies.contains($0.id) })?.scene.mesh
            output.preview = preview
            output.message = output.changes.keys.sorted().map { "\($0) = \(output.changes[$0]!) mm" }.joined(separator:" · ")
            output.message += " · \(output.changedBodies.count) rebuilt bodies"
            return output
        default: break
        }
        guard let scan = study.scan else { throw MCPFailure("Load a scan before analyzing it.") }
        if action == .fit {
            guard let mesh = doc.photoBodies.first(where: { $0.id == bodyID })?.scene.mesh else {
                throw MCPFailure("Select a visible assembled body.")
            }
            let result = try await Task.detached(priority:.userInitiated) { try compare(scan,mesh:mesh) }.value
            try check()
            guard doc.photoBodies.first(where: { $0.id == bodyID })?.scene.mesh.id == mesh.id else {
                throw MCPFailure("The assembly moved. Check fit again.")
            }
            output.overlay = mesh
            output.fit = result
            output.message = String(format:"Signed minimum %.3f mm · RMS %.3f mm",result.minimumMM,result.rmsMM)
            if !result.signed { output.message = String(format:"Unsigned minimum %.3f mm · Open mesh",result.minimumMM) }
            return output
        }
        let active = doc.activeComponentID
        let owner = active ?? manifest.components.first?.id
        let plan: PhotoTrace.Stock
        if [.measureRim,.fieldGauge,.fieldCap].contains(action) {
            let fit = try await analyzeRim(scan,study)
            output.plan = fit
            if action == .measureRim {
                output.message = fit.clearance.condition == "clear" ? fit.readings[0].question : fit.clearance.advice
                return output
            }
            plan = try fittedStock(fit,owner:owner)
        } else {
            let report = try await Task.detached(priority:.userInitiated) { try analyze(scan) }.value
            try check()
            output.recognition = report
            if action == .recognize {
                output.message = "\(report.candidates.count) candidates from \(report.sampleCount) points"
                return output
            }
            plan = try recipe(report,owner:owner,trial:study.trials.last)
        }
        guard manifest.componentPlacement(owner).rigidPose.isIdentity else {
            throw MCPFailure("Activate an untransformed component before reconstructing in world coordinates.")
        }
        let selection = plan.cut == nil ? plan.features.last?.id : CADID()
        let result = try await doc.evaluateMCPModel(at:revision,selection:selection,preview:preview) { history in
            var proposed = try await history.prepare(packageWith(plan.features, in:package),editing:plan.features.last?.id)
            if let cut = plan.cut, let selection, let solid = proposed.result.package.manifest.features.last,
               let target = solid.outputs.first?.bodyId {
                let inputs: [FeatureInput] = [.profile(plan.features[0].id),.target(BodyVersion(target,solid.id))]
                let feature = Feature(.extrude(cut),inputs:inputs,name:"Fitted recess",id:selection,componentID:owner)
                proposed = try await history.prepare(packageWith([feature],in:proposed.result.package),editing:selection)
            }
            guard active == doc.activeComponentID,
                  let final = proposed.result.package.manifest.features.last, final.id == selection,
                  final.outputs.count == 1, let target = final.outputs.first?.bodyId,
                  proposed.result.versions[BodyVersion(target,final.id)]?.scene.properties.solidCount == 1 else {
                throw MCPFailure("The selection changed or the reconstructed part did not form a single solid.")
            }
            return proposed
        }
        output.preview = preview
        output.features = Array(result.package.manifest.features.dropFirst(manifest.features.count))
        if let last = output.features.last, let body = last.outputs.first?.bodyId {
            output.changedBodies = [body]
            output.overlay = result.versions[BodyVersion(body,last.id)]?.scene.mesh
            output.volumeMM3 = result.versions[BodyVersion(body,last.id)]?.scene.properties.volume
            output.message = last.name + String(format:" · %.2f mm³",output.volumeMM3 ?? 0)
        }
        return output
    }

    private func packageWith(_ features: [Feature], in source: PartPackage) -> PartPackage {
        var package = source
        package.manifest.features += features
        return package
    }
}

// MOD-170, SCR-02. Read only the bundled recipe's known parameter contract.
// Matching names or geometry alone must never opt another script into a handoff.
extension ScanStudio {
    struct FieldKit {
        private static let bundledSource: String? = {
            struct Project: Decodable { let scriptRecipe: ScriptRecipe }
            let gallery = LearningGallery.shared
            guard let item = gallery.example(385), let data = try? gallery.manifestData(item) else { return nil }
            return try? JSONDecoder().decode(Project.self,from:data).scriptRecipe.source
        }()
        enum Key: String, CaseIterable {
            case width, height, gap, corner, seat, dx, dy
            var spec: (label: String, initial: Double, limits: ClosedRange<Double>) {
                switch self {
                case .width: ("Hood outside width",95.37,85...110)
                case .height: ("Hood outside height",81.08,70...95)
                case .gap: ("Clearance per side",0.35,0.1...1)
                case .corner: ("Inside radius",3,0.5...8)
                case .seat: ("Seating length",10,6...16)
                case .dx: ("Opening correction X",0,(-0.2)...0.8)
                case .dy: ("Opening correction Y",0,(-0.2)...0.8)
                }
            }
        }
        private let saved: [String: Double]
        subscript(key: Key) -> Double { saved[key.rawValue] ?? key.spec.initial }

        init?(_ recipe: ScriptRecipe?) {
            guard let recipe else { return nil }
            self.init(source:recipe.source,values:recipe.values)
        }

        init?(source: String, values saved: [String:Double]) {
            guard let original = Self.bundledSource, source.utf8.elementsEqual(original.utf8),
                  saved.allSatisfy({ Key(rawValue:$0.key)?.spec.limits.contains($0.value) == true }) else { return nil }
            self.saved = saved
        }

        func load(into request: inout ScanStudio) {
            request.field.widthMM = self[.width]
            request.field.heightMM = self[.height]
            request.clearanceMM = self[.gap]
            request.field.cornerMM = self[.corner]
            request.depthMM = self[.seat]
            request.field.kitCorrectionMM = [self[.dx],self[.dy]]
            request.useCorrection = false
        }

        func proposed(_ request: ScanStudio, plan: FitPlan) throws -> [String: Double] {
            guard request.field.widthMM > 0, request.field.heightMM > 0 else {
                throw MCPFailure("Enter both outside readings or choose Use kit values first.")
            }
            guard request.depthMM.rounded() == request.depthMM else {
                throw MCPFailure("The kit accepts whole millimeters for the seating length.")
            }
            let result = ["width":request.field.widthMM, "height":request.field.heightMM,
                          "gap":request.clearanceMM, "corner":request.field.cornerMM, "seat":request.depthMM,
                          "dx":plan.appliedCorrectionMM.x, "dy":plan.appliedCorrectionMM.y]
            for key in Key.allCases {
                let range = key.spec.limits
                if let value = result[key.rawValue], range.contains(value) { continue }
                throw MCPFailure("The kit accepts \(key.spec.label.lowercased()) from \(range.lowerBound) to \(range.upperBound) mm.")
            }
            return result
        }
    }
}
