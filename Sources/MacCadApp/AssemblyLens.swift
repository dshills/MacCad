import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import MacCadCore
import MacCadSketch
import simd

/// Read-only projections from one assembled evaluation. A row is always a
/// whole body, never a sampled patch of a surface.
struct AssemblyLens: Sendable {
    typealias V = SIMD3<Double>
    enum Mode: String, CaseIterable, Sendable {
        case xray, clearance, power, dependencies, assembly, stress
        var title: String {
            switch self {
            case .xray: "X-ray"
            case .clearance: "Clearance"
            case .power: "Power flow"
            case .dependencies: "Dependencies"
            case .assembly: "Assembly order"
            case .stress: "Shaft stress"
            }
        }
    }
    enum Color: String, Sendable {
        case cyan, mint, gold, red, blue
        var rgb: V {
            switch self {
            case .cyan: V(0.23,0.83,1)
            case .mint: V(0.25,0.96,0.70)
            case .gold: V(1,0.70,0.27)
            case .red: V(1,0.26,0.25)
            case .blue: V(0.41,0.54,1)
            }
        }
    }
    struct Row: Sendable {
        let id: CADID
        let name: String
        let color: Color
        let detail: String
        var gapMM: Double?
        var overlapMM3: Double?
        var driver: CADID?
        var stage: Int?
        var translation: V?
    }
    let mode: Mode
    let caption: String
    let rows: [Row]
    var stress: ShaftStress?
    var installation = [RemovalPlanner.Pull]()
    var status: String?
    var highlights: [CADID:Color] = [:]

    static func analyze(_ part: PartEvaluation, mode: Mode, bodyIDs: [CADID], fixed: [CADID] = [], parameter: String?, threshold: Double,
                        loadN: Double = 1000, torqueNm: Double = 0, loadFraction: Double = 0.5,
                        using geometry: GeometryService) async throws -> Self {
        let bodies = part.assembledBodies
        let active = Set(bodies.map(\.id))
        guard !bodies.isEmpty, part.rebuildIssues.isEmpty, active == Set(part.active.keys) else {
            throw MCPFailure("Open an assembly and resolve rebuild issues before inspecting it.")
        }
        let ids = Set(bodyIDs), manifest = part.package.manifest
        guard ids.count == bodyIDs.count, ids.isSubset(of:active), threshold.isFinite, (0.0001...10000).contains(threshold) else {
            throw MCPFailure("Choose distinct current bodies and a clearance threshold from 0.0001 to 10000 mm.")
        }
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id,$0.name) })
        func name(_ id: CADID) -> String { names[id] ?? id.description }
        switch mode {
        case .xray:
            guard !ids.isEmpty else { throw MCPFailure("Choose at least one body to reveal.") }
            return Self(mode:mode, caption:"Selected solids in cyan. Faint edges include hidden parts.",
                        rows:bodyIDs.map { Row(id:$0,name:name($0),color:.cyan,detail:"Revealed") })
        case .stress:
            guard ids.count == 1, let target = bodies.first(where: { ids.contains($0.id) }) else {
                throw MCPFailure("Choose one straight-sided turned shaft for the stress map.")
            }
            let turning = try await geometry.recognizeTurning(target.scene.solid)
            let map = try ShaftStress(points: turning.points, frame: turning.frame, loadN: loadN,
                                      torqueNm: torqueNm, loadFraction: loadFraction)
            func value(_ v: Double) -> String { v.formatted(.number.precision(.significantDigits(1...4))) }
            let detail = "\(value(map.peak.equivalentMPa)) MPa at \(value(map.peak.stationMM)) mm · Ø\(value(map.peak.outsideMM))"
            let caption = "Peak outer-fibre von Mises by station. End supports, transverse load at \(value(map.positionMM)) mm and steady torque. Excludes notches, transverse shear and fatigue."
            return Self(mode: mode, caption: caption, rows: [Row(id: target.id, name: name(target.id), color: .red, detail: detail)], stress: map)
        case .clearance:
            guard ids.count == 1, let target = bodies.first(where:{ ids.contains($0.id) }) else {
                throw MCPFailure("Choose one reference body for the clearance map.")
            }
            var rows = [Row]()
            let a = target.scene.properties
            for body in bodies where body.id != target.id {
                try Task.checkCancellation()
                let b = body.scene.properties
                let lower = simd_length(simd_max(.zero,simd_max(a.minimum-b.maximum,b.minimum-a.maximum)))
                guard lower <= threshold + 1e-6 else { continue }
                let check = try await geometry.clearance(between:target.scene.solid,and:body.scene.solid,includeOverlapMesh:false)
                guard check.overlapVolume > 0 || check.distance <= threshold else { continue }
                let hit = check.overlapVolume > 0
                let metric = hit ? "\(check.overlapVolume.formatted(.number.precision(.significantDigits(1...5)))) mm³ overlap"
                                 : "\(check.distance.formatted(.number.precision(.significantDigits(1...5)))) mm gap"
                let color: Color = hit ? .red : check.distance <= threshold/2 ? .gold : .mint
                rows.append(Row(id:body.id,name:name(body.id),color:color,detail:metric,gapMM:check.distance,overlapMM3:check.overlapVolume))
            }
            rows.sort {
                let a = $0.overlapMM3 ?? 0, b = $1.overlapMM3 ?? 0
                if a != b { return a > b }
                if $0.gapMM != $1.gapMM { return ($0.gapMM ?? 0) < ($1.gapMM ?? 0) }
                return $0.id < $1.id
            }
            rows.insert(Row(id:target.id,name:name(target.id),color:.cyan,detail:"Reference"),at:0)
            return Self(mode:mode,caption:"Red overlaps. Gold ≤ \(threshold/2) mm. Mint up to \(threshold) mm. Other solids are outside the range.",rows:rows)
        case .dependencies:
            guard let parameter, manifest.parameters?.contains(where:{ $0.name == parameter }) == true else {
                throw MCPFailure("Choose a named parameter to trace.")
            }
            let graph = DependencyGraph(part)
            let trace = graph.trace(from:graph.parameter(named:parameter),in:.outputs)
            var rows = [Row](), seen = Set<CADID>()
            for entry in trace.entries {
                guard case .body(let id) = entry.node.id, active.contains(id), seen.insert(id).inserted else { continue }
                rows.append(Row(id:id,name:name(id),color:entry.distance <= 3 ? .cyan : .gold,
                                detail:"\(entry.distance) links via \(entry.via.title)"))
            }
            return Self(mode:mode,caption:"\(parameter) · Active bodies affected: \(rows.count). Cyan marks up to three links. Gold marks longer paths.",rows:rows)
        case .power:
            guard let drive = manifest.motorDrive else { throw MCPFailure("Save a motor study to see its drive path.") }
            let motion = try drive.resolve(in:part)
            var rows = [Row](), followers = [CADID:Color]()
            let palette: [Color] = [.gold,.cyan,.mint,.blue]
            for (i,step) in motion.steps.enumerated() {
                let stage = step.stage, color = palette[i % palette.count]
                let unit = stage.kind.linear ? "mm/rev" : "rev/rev"
                let amount = step.ratio.formatted(.number.precision(.significantDigits(1...5)))
                let detail = stage.kind.keyed ? "Keyed track" : "\(stage.kind.rawValue)  ·  \(amount) \(unit)"
                rows.append(Row(id:stage.body,name:name(stage.body),color:color,detail:detail,driver:stage.driver,stage:i+1))
                for id in stage.followers ?? [] { followers[id] = color }
            }
            return Self(mode:mode,caption:"Saved motor stages and followers. Paths show drive relationships at the home pose. No force analysis.",rows:rows,highlights:followers)
        case .assembly:
            guard !ids.isEmpty else { throw MCPFailure("Choose the part or group to install.") }
            let plan = try await RemovalPlanner.plan(in:part,target:bodyIDs,discoverUpTo:3,fixed:fixed,using:geometry)
            var rows = [Row]()
            if plan.status == .clear {
                for (i,pull) in plan.steps.reversed().enumerated() {
                    for id in pull.bodies {
                        let distance = pull.distance.formatted(.number.precision(.fractionLength(0...3)))
                        let direction = pull.direction.rawValue
                        let sign = direction.first == "+" ? "−" : "+"
                        rows.append(Row(id:id,name:name(id),color:i == 0 ? .cyan : .gold,
                                        detail:"\(i+1)  ·  \(sign)\(direction.dropFirst())  \(distance) mm",stage:i+1,translation:-pull.translation))
                    }
                }
            }
            let caption = plan.status == .clear ? "Reverse of verified straight pulls. Keep other loose parts aside until their step."
                : "No verified straight assembly order found within the search limits. Inspect removal for obstructions."
            return Self(mode:mode,caption:caption,rows:rows,installation:plan.status == .clear ? plan.steps : [],status:plan.status.rawValue)
        }
    }
}

extension AssemblyLens {
    struct Link: Sendable {
        let from, to: CGPoint
    }
    struct Picture: Sendable {
        let png: Data
        let links: [Link]
    }

    /// Fit all solids once. Render identified solids through the same depth
    /// buffer used by library thumbnails and trace the surrounding B-rep edges.
    func draw(_ bodies: [EvaluatedBody], azimuth: Double, phase: Double, size: Int = 1080) throws -> Picture {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let canvas = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:4*size,
                                     space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MCPFailure("Cannot allocate an assembly image.")
        }
        let n = Double(size), center = CGPoint(x:n/2,y:n/2)
        let theta = azimuth * Double.pi/180
        let eye = simd_normalize(V(cos(theta),sin(theta),0.62)), right = simd_normalize(simd_cross(V(0,0,1),eye))
        let down = simd_cross(right,eye)
        var lo = V(repeating:.infinity), hi = V(repeating:-.infinity)
        var colors = highlights
        for row in rows { colors[row.id] = row.color }
        func project(_ p: V) -> V { V(simd_dot(p,right),simd_dot(p,down),simd_dot(p,eye)) }
        for body in bodies {
            try Task.checkCancellation()
            let mesh = body.scene.mesh
            for vertex in mesh.vertices {
                let point = project(mesh.worldPoint(vertex.position))
                lo = simd_min(lo,point); hi = simd_max(hi,point)
            }
        }
        let span = max(hi.x-lo.x,hi.y-lo.y)
        guard span.isFinite, span > 1e-8 else { throw MCPFailure("No geometry in this view.") }
        let scale = 0.88*n/span
        func screen(_ p: V) -> V {
            let q = (project(p) - (lo+hi)/2)*scale
            return V(q.x+n/2,q.y+n/2,q.z)
        }
        func point(_ p: V) -> CGPoint {
            let v = screen(p)
            return CGPoint(x:v.x,y:n-v.y)
        }
        let bounds = CGRect(x:0,y:0,width:size,height:size)
        let background = [CGColor(red:0.072,green:0.155,blue:0.225,alpha:1),
                          CGColor(red:0.014,green:0.043,blue:0.083,alpha:1)]
        if let field = CGGradient(colorsSpace:space,colors:background as CFArray,locations:nil) {
            canvas.drawRadialGradient(field,startCenter:center,startRadius:0,endCenter:center,endRadius:n*0.72,options:.drawsAfterEndLocation)
        }
        canvas.setStrokeColor(red:0.28,green:0.58,blue:0.72,alpha:0.12)
        canvas.setLineWidth(n/1500)
        for i in 1..<24 {
            let p = Double(i)*n/24
            canvas.move(to:CGPoint(x:p,y:0)); canvas.addLine(to:CGPoint(x:p,y:n))
            canvas.move(to:CGPoint(x:0,y:p)); canvas.addLine(to:CGPoint(x:n,y:p))
        }
        canvas.strokePath()
        var pixels = [UInt8](repeating:0,count:size*size*4)
        var depth = [Double](repeating:-.infinity,count:size*size)
        var remaining = 180_000_000
        let light = simd_normalize(eye - 0.52*right - 0.86*down)
        let context = CGMutablePath(), outlines = CGMutablePath()
        var locations = [CADID:CGPoint]()
        for body in bodies {
            try Task.checkCancellation()
            let mesh = body.scene.mesh
            let color = colors[body.id]
            if let color {
                let points = mesh.vertices.map { screen(mesh.worldPoint($0.position)) }
                guard try PartLibraryThumbnail.shade(mesh,color:color.rgb,projected:points,light:light,pixels:&pixels,
                                                     depth:&depth,remainingSamples:&remaining,size:size,stress:stress) else {
                    throw MCPFailure("Too many surfaces to display together. Choose fewer bodies.")
                }
                let box = body.scene.properties
                locations[body.id] = point((box.minimum + box.maximum)/2)
            }
            let path = color == nil ? context : outlines
            for edge in mesh.edges where edge.role != .seam {
                let points = mesh.edgePoints[edge.points]
                guard let first = points.first else { continue }
                path.move(to:point(mesh.worldPoint(first)))
                for p in points.dropFirst() { path.addLine(to:point(mesh.worldPoint(p))) }
            }
        }
        func stroke(_ path: CGPath, _ alpha: Double, _ width: Double) {
            canvas.addPath(path)
            canvas.setStrokeColor(red:0.55,green:0.83,blue:1,alpha:alpha)
            canvas.setLineWidth(width*n/1080)
            canvas.strokePath()
        }
        stroke(context,0.32,1.05)
        guard let provider = CGDataProvider(data:Data(pixels) as CFData),
              let surface = CGImage(width:size,height:size,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:size*4,space:space,
                                    bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,
                                    decode:nil,shouldInterpolate:true,intent:.defaultIntent) else {
            throw MCPFailure("Cannot create a depth image.")
        }
        canvas.draw(surface,in:bounds)
        stroke(outlines,0.26,0.85)
        var links = [Link]()
        for row in rows {
            guard let driver = row.driver, let a = locations[driver], let b = locations[row.id] else { continue }
            func normalized(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x/n,y:1-p.y/n) }
            links.append(Link(from:normalized(a),to:normalized(b)))
            canvas.move(to:a); canvas.addLine(to:b)
            canvas.setStrokeColor(red:1,green:1,blue:1,alpha:0.8)
            canvas.setLineWidth(n/430); canvas.strokePath()
            let dot = CGPoint(x:a.x+(b.x-a.x)*phase,y:a.y+(b.y-a.y)*phase)
            canvas.setFillColor(red:1,green:0.95,blue:0.6,alpha:1)
            canvas.fillEllipse(in:CGRect(x:dot.x-n/120,y:dot.y-n/120,width:n/60,height:n/60))
        }
        let data = NSMutableData()
        guard let image = canvas.makeImage(), let dst = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw MCPFailure("Cannot encode the image.")
        }
        CGImageDestinationAddImage(dst,image,nil)
        guard CGImageDestinationFinalize(dst) else { throw MCPFailure("Failed to finish assembly image.") }
        return Picture(png:data as Data,links:links)
    }
}

extension MacCadMCP {
    static var assemblyLensTool: Tool {
        tool("assembly_lens", "Inspect assembled geometry including hidden parts. Modes xray and assembly need bodyIDs. stress needs one verified turned shaft, loadN (default 1000), torqueNm (default 0) and loadFraction (default 0.5). Nominal outer-fibre envelope with end supports. clearance needs exactly one reference and optional thresholdMM (1 by default). dependencies needs a parameter name. power reads saved motor stages and optional phase 0–1 for the flow marker. assembly reverses verified removal with up to three discovered obstacles. Use fixedBodyIDs to hold parts in place. Returns colored body rows and a PNG unless includeImage is false. Optional azimuthDegrees. Supports a ready plan, design study or temporary variation.",
             ["revision":integer,"mode":choice(AssemblyLens.Mode.allCases.map(\.rawValue)),"bodyIDs":strings,"fixedBodyIDs":strings,"parameter":string,
              "loadN":number,"torqueNm":number,"loadFraction":number,"thresholdMM":number,"phase":number,"azimuthDegrees":number,"includeImage":boolean,
              "planId":string,"studyID":string,"index":integer,"cornerIndex":integer,"configurationID":string,"variation":variationSchema],
             requiring:["revision","mode"],readOnly:true)
    }

    func assemblyLens(_ args: Arguments, in doc: SceneDocument) async throws -> (Object,[Data]) {
        let source = try await variedInspection(args,in:doc)
        guard let mode = try args.choice("mode",as:AssemblyLens.Mode.self) else { throw MCPFailure("Choose a view.") }
        let fixed: [CADID] = try args.optional("fixedBodyIDs") ?? []
        let ids: [CADID] = try args.optional("bodyIDs") ?? []
        let parameter: String? = try args.optional("parameter")
        let angle: Double = try args.optional("azimuthDegrees") ?? -55
        let threshold: Double = try args.optional("thresholdMM") ?? 1
        let phase: Double = try args.optional("phase") ?? 0
        guard mode == .stress || ["loadN", "torqueNm", "loadFraction"].allSatisfy({ args.values[$0] == nil }),
              mode == .assembly || fixed.isEmpty, (0...1).contains(phase), abs(angle) <= 360, (mode == .power || args.values["phase"] == nil),
              (mode == .clearance || args.values["thresholdMM"] == nil), (mode == .dependencies || parameter == nil),
              (mode != .dependencies && mode != .power || ids.isEmpty) else {
            throw MCPFailure("Check the view arguments. Use phase from 0 to 1 and azimuth within ±360°.")
        }
        try source.validate()
        let lens = try await AssemblyLens.analyze(source.part,mode:mode,bodyIDs:ids,fixed:fixed,parameter:parameter,threshold:threshold,
                                                 loadN:args.optional("loadN") ?? 1000, torqueNm:args.optional("torqueNm") ?? 0,
                                                 loadFraction:args.optional("loadFraction") ?? 0.5, using:doc.geometry)
        let rows: [Object] = lens.rows.map { row in
            var item: Object = ["bodyID":row.id.description,"name":row.name,"color":row.color.rawValue,"detail":row.detail]
            item["gapMM"] = row.gapMM
            item["overlapMM3"] = row.overlapMM3
            item["stage"] = row.stage
            item["driver"] = row.driver?.description
            item["installationMM"] = row.translation.map(vector)
            return item
        }
        var result = source.details
        result["rows"] = rows
        if let map = lens.stress {
            result["stress"] = ["peak": try json(map.peak), "stations": try json(map.samples),
                                "spanMM": map.spanMM, "loadN": map.loadN, "positionMM": map.positionMM, "torqueNm": map.torqueNm,
                                "originMM": vector(map.frame.origin), "axis": vector(map.frame.xDirection),
                                "scale": "Blue 0 to red peak nominal equivalent MPa"] as Object
        }
        result["caption"] = lens.caption
        result["mode"] = mode.rawValue
        result["status"] = lens.status
        result["followers"] = lens.highlights.map { ["bodyID":$0.key.description,"color":$0.value.rawValue] }.sorted { ($0["bodyID"] ?? "") < ($1["bodyID"] ?? "") }
        var images = [Data]()
        if try args.optional("includeImage") ?? true {
            let bodies = source.part.assembledBodies
            let work = Task.detached(priority:.userInitiated) { try lens.draw(bodies,azimuth:angle,phase:phase) }
            let picture = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            images = [picture.png]
        }
        try source.validate()
        return (result,images)
    }
}

/// Nominal outer-fibre envelope at each axial station of a verified turning.
/// A surface colour is the maximum around that cross-section, not a local
/// stress tensor. Sample each side of every abrupt diameter change.
struct ShaftStress: Sendable {
    struct Sample: Codable, Sendable {
        let stationMM, outsideMM, boreMM, bendingMPa, shearMPa, equivalentMPa: Double
    }
    let frame: SketchFrame
    let samples: [Sample]
    let peak: Sample
    let loadN, torqueNm, positionMM, spanMM: Double

    init(points: [Point2], frame: SketchFrame, loadN: Double, torqueNm: Double, loadFraction: Double) throws {
        let stops = Set(points.map(\.x)).sorted()
        guard let length = stops.last, stops.first == 0, length > 0,
              (0...1e9).contains(loadN), (0...1e9).contains(torqueNm), loadN + torqueNm > 0,
              (0.001...0.999).contains(loadFraction) else {
            throw MCPFailure("Use nonnegative loads up to 10⁹, at least one positive, with the load between 0.1 and 99.9% of the span.")
        }
        let a = length * loadFraction
        var rows = [Sample]()
        for (lo, hi) in zip(stops, stops.dropFirst()) {
            let middle = (lo + hi) / 2
            let edges = points.indices.compactMap { i -> (Point2, Point2)? in
                let p = points[i], q = points[(i + 1) % points.count]
                return min(p.x,q.x) < middle && max(p.x,q.x) > middle ? (p,q) : nil
            }
            guard edges.count == 2 else { throw MCPFailure("Each shaft station needs one solid or annular cross-section.") }
            let count = max(8, Int(ceil(256 * (hi - lo) / length)))
            var stations = (0...count).map { lo + (hi-lo) * Double($0) / Double(count) }
            if a > lo && a < hi { stations.append(a) }
            for x in Set(stations).sorted() {
                let r = edges.map { p, q in p.y + (q.y-p.y) * ((x-p.x)/(q.x-p.x)) }.sorted()
                guard r[0] >= -1e-8, r[1] > r[0] + 1e-8 else { throw MCPFailure("Check the shaft wall at the end of the profile.") }
                let inertia = Double.pi * (pow(r[1],4) - pow(r[0],4)) / 4
                let moment = loadN * min(x * (1 - loadFraction), (length-x) * loadFraction)
                let bending = moment * r[1] / inertia
                let shear = torqueNm * 1000 * r[1] / (2 * inertia)
                rows.append(Sample(stationMM:x, outsideMM:r[1]*2, boreMM:2*max(0,r[0]), bendingMPa:bending,
                                   shearMPa:shear, equivalentMPa:hypot(bending,sqrt(3)*shear)))
            }
        }
        guard let highest = rows.max(by: { $0.equivalentMPa < $1.equivalentMPa }),
              highest.equivalentMPa.isFinite, highest.equivalentMPa > 0 else { throw MCPFailure("Check the load and section.") }
        self.frame = frame
        self.loadN = loadN
        self.torqueNm = torqueNm
        positionMM = a
        spanMM = length
        peak = highest
        samples = rows
    }

    func color(at x: Double) -> SIMD3<Double> {
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 {
            let m = (lo + hi) / 2
            if x < samples[m].stationMM { hi = m } else { lo = m }
        }
        let left = samples[lo], right = samples[hi]
        let t = min(1,max(0,(x-left.stationMM) / max(1e-12,right.stationMM-left.stationMM)))
        let fraction = (left.equivalentMPa * (1-t) + right.equivalentMPa * t) / peak.equivalentMPa
        let band = min(3, max(0, 3*fraction))
        let i = min(2, Int(band))
        let palette = Self.palette
        return palette[i] + (palette[i+1]-palette[i]) * (band-Double(i))
    }
    static let palette = [SIMD3<Double>(0.19,0.38,0.95), SIMD3<Double>(0.13,0.96,0.89),
                          SIMD3<Double>(1,0.81,0.19), SIMD3<Double>(1,0.15,0.09)]
}
