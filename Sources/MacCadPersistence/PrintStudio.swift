import Foundation
import simd
import MacCadCore
import MacCadSketch

/// Printer and material are stored together. Measurements are user observations,
/// not guaranteed tolerances supplied by a printer manufacturer.
public struct PrinterProfile: Codable, Equatable, Sendable {
    public var name: String, width: Double, depth: Double, height: Double
    public var margin = 5.0, gap = 3.0, nozzle = 0.4, layer = 0.2
    public var material = "PLA", density = 1.24, pricePerKg = 24.0
    public var clearance = 0.3, holeAllowance = 0.2, bridge = 15.0, overhang = 45.0
    public var sliding = 0.2, snap = 0.25, thread = 0.25
    public var calibrated = false
    public init(_ name: String, _ width: Double, _ depth: Double, _ height: Double) {
        self.name = name; self.width = width; self.depth = depth; self.height = height
    }
    public static let presets: [Self] = [
        .init("Bambu Lab A1 mini", 180,180,180), .init("Original Prusa MK4S", 250,210,220),
        .init("Creality Ender-3 V3 SE", 220,220,250), .init("ELEGOO Neptune 4", 225,225,265),
        .init("Anycubic Kobra 2 Neo", 220,220,250), .init("Custom", 200,200,200)
    ]
    public func validate() throws {
        guard [name,material].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.count <= 80 && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
            [width,depth,height].allSatisfy({ (1...10000).contains($0) }),
            margin >= 0, 2*margin < min(width,depth), (0.1...1000).contains(gap),
            (0.1...3).contains(nozzle), (0.01...nozzle).contains(layer),
            (0.01...30).contains(density), (0...100000).contains(pricePerKg),
            [sliding,clearance,snap,thread,holeAllowance].allSatisfy({ (0...5).contains($0) }),
            (1...89).contains(overhang), (0...1000).contains(bridge) else {
            throw SketchError.invalid("Check printer dimensions, margins, gap, material and fit settings. Use a layer height no larger than the nozzle.")
        }
    }
    public var bed: SIMD3<Double> { .init(width - margin*2,depth - margin*2,height) }
}

public struct PrintStudio: Sendable {
    public typealias V = SIMD3<Double>
    public typealias Body = PrintingSTLExport.SelectedBody
    public enum Orientation: String, CaseIterable, Codable, Sendable {
        case automatic, compact, upright, inverted, right, left, front, back
        public var label: String {
            switch self {
            case .automatic: "Low support"
            case .compact: "Small footprint"
            case .upright: "As modeled (+Z)"
            case .inverted: "Upside down (−Z)"
            case .right: "+X up"
            case .left: "−X up"
            case .front: "+Y up"
            case .back: "−Y up"
            }
        }
        static let axes: [Self] = [.upright,.inverted,.front,.back,.right,.left]
        func rotate(_ v: V) -> V {
            switch self {
            case .inverted: V(v.x,-v.y,-v.z)
            case .right: V(-v.z,v.y,v.x)
            case .left: V(v.z,v.y,-v.x)
            case .front: V(v.x,-v.z,v.y)
            case .back: V(v.x,v.z,-v.y)
            default: v
            }
        }
    }
    public struct Pose: Sendable, Codable {
        public var orientation: Orientation, turned: Bool, translation: V
        public func vector(_ v: V) -> V {
            let a = orientation.rotate(v)
            return turned ? V(-a.y,a.x,a.z) : a
        }
        public func point(_ v: V) -> V { vector(v) + translation }
        var transform: String {
            [vector(V(1,0,0)),vector(V(0,1,0)),vector(V(0,0,1)),translation]
                .flatMap { [$0.x,$0.y,$0.z] }.map { String($0) }.joined(separator:" ")
        }
    }
    public struct Part: Sendable {
        public let body: Body, mesh: VerifiedSTL
        public let triangles: [Face]
        public struct Face: Sendable {
            public let a,b,c,normal: V
            let area: Double
            public static func read(_ mesh: VerifiedSTL) -> [Face] {
                mesh.bytes.withUnsafeBytes { raw -> [Face] in
                    func scalar(_ p: Int) -> Double { Double(raw.loadUnaligned(fromByteOffset:p,as:Float.self)) }
                    func point(_ p: Int) -> V { V(scalar(p),scalar(p+4),scalar(p+8)) }
                    var result = [Face]()
                    result.reserveCapacity(mesh.triangleCount)
                    for i in 0..<mesh.triangleCount {
                        let k = 84 + i*50 + 12
                        let a = point(k), b = point(k+12), c = point(k+24)
                        let n = cross(b-a,c-a), length = simd_length(n)
                        if length > 0 { result.append(Face(a:a,b:b,c:c,normal:n/length,area:length/2)) }
                    }
                    return result
                }
            }
        }
    }
    public struct Finding: Codable, Equatable, Sendable {
        public let kind, message: String
        public let body: CADID
        public let other: CADID?
        public let value: Double?
        public let location: V?
        init(_ kind:String, _ message:String, _ body:CADID, _ value:Double? = nil, _ location:V? = nil, other: CADID? = nil) {
            self.kind = kind; self.message = message; self.body = body; self.other = other
            self.value = value; self.location = location
        }
    }
    public struct Option: Codable, Sendable {
        public let orientation: Orientation, size: V, fits: Bool, contactMM2: Double, overhangMM2: Double
        public let heightRatio: Double
    }
    public struct Placement: Sendable, Codable {
        public let body: CADID, name: String, plate: Int, size: V, minimum: V, pose: Pose
        public let options: [Option]
        public let triangleCount: Int
    }
    public struct Report: Encodable, Sendable {
        public let printer: PrinterProfile, orientation: Orientation
        public let plateCount: Int, placements: [Placement], findings: [Finding]
        public let lowGrams, highGrams, lowCost, highCost: Double
        public let assembled: Bool
        public var blocked: Bool { findings.contains { ["oversize","overlap","mesh","unchecked"].contains($0.kind) } }
        public let assumptions = "Millimeters. Rectangular envelopes, sampled walls and span screening. Cost and mass use 15–100% core fill with a two-nozzle skin estimate, excluding support, brim and waste. Check in a slicer and test fit before production."
    }
    public let parts: [Part]
    public let report: Report
    public let quality: STLQuality

    public static func plan(_ bodies:[Body], printer p:PrinterProfile, orientation:Orientation = .automatic,
                            assembled:Bool = false, quality:STLQuality = .standard, geometry:GeometryService,
                            loadAxis:Int? = nil, overrides:[CADID:Orientation] = [:]) async throws -> Self {
        guard overrides.isEmpty || (!assembled && Set(overrides.keys).isSubset(of:Set(bodies.map(\.id)))) else {
            throw SketchError.invalid("Choose separate parts before setting individual orientations.")
        }
        try p.validate()
        try PrintingSTLExport.validate(bodies)
        guard bodies.count <= 512 else { throw SketchError.invalid("Choose at most 512 solids per print project.") }
        guard loadAxis.map({ (0...2).contains($0) }) ?? true else { throw SketchError.invalid("Use 0, 1 or 2 for the X, Y or Z pull axis.") }
        var parts = [Part](), warnings = [Finding](), count = 0
        for body in bodies {
            try Task.checkCancellation()
            do {
                let mesh = try await PrintingSTLExport.verified(body,geometry:geometry,quality:quality)
                count += mesh.triangleCount
                guard count <= 1_500_000 else { throw SketchError.invalid("Select fewer bodies to stay within 1.5 million print triangles.") }
                parts.append(Part(body:body,mesh:mesh,triangles:Part.Face.read(mesh)))
            } catch is CancellationError { throw CancellationError() }
            catch {
                if count > 1_500_000 { throw error }
                warnings.append(Finding("mesh",error.localizedDescription,body.id))
            }
        }
        if assembled && parts.count > 1 {
            try await checkFits(parts,p,geometry,&warnings)
        }
        return try arrange(parts,p,orientation,assembled,quality,loadAxis,warnings,overrides)
    }
}

extension PrintStudio {
    static func checkFits(_ parts:[Part], _ p:PrinterProfile, _ geometry:GeometryService,
                          _ warnings:inout [Finding]) async throws {
        var tested = 0
        for (i,a) in parts.enumerated() {
            for b in parts.dropFirst(i+1) {
                let gap = simd_max(a.mesh.minimum-b.mesh.maximum,b.mesh.minimum-a.mesh.maximum)
                if gap.max() > p.clearance + 1e-6 { continue }
                try Task.checkCancellation()
                guard tested < 1024 else {
                    warnings.append(.init("unchecked","Too many nearby pairs. Check smaller print-in-place groups.",a.body.id))
                    return
                }
                tested += 1
                let r = try await geometry.stlShellRelation(between:a.body.solid,and:b.body.solid)
                if r.overlap > 0 {
                    warnings.append(.init("overlap","Overlaps \(b.body.name). Separate or unite solids.",a.body.id,r.overlap,other:b.body.id))
                } else if r.distance < p.clearance || r.distance < 1e-6 {
                    warnings.append(.init("clearance","Gap to \(b.body.name) may fuse. Check the rotating fit gauge.",a.body.id,r.distance,other:b.body.id))
                }
            }
        }
    }

    private struct Group {
        let parts:[Part], lower:V, upper:V, options:[Option]
        init(_ parts:[Part], _ p:PrinterProfile) {
            self.parts = parts
            let lo = parts.reduce(V(repeating: .infinity)) { simd_min($0,$1.mesh.minimum) }
            let hi = parts.reduce(V(repeating: -.infinity)) { simd_max($0,$1.mesh.maximum) }
            lower = lo; upper = hi
            let threshold = -cos(p.overhang * .pi / 180)
            options = Orientation.axes.map { o in
                let size = abs(o.rotate(hi-lo)), base = min(o.rotate(lo).z,o.rotate(hi).z)
                var contact = 0.0, down = 0.0
                for part in parts {
                    for f in part.triangles {
                        let nz = o.rotate(f.normal).z
                        guard nz < 0 else { continue }
                        if max(o.rotate(f.a).z,o.rotate(f.b).z,o.rotate(f.c).z) <= base + 0.001 {
                            contact += f.area * -nz
                        } else if nz < threshold { down += f.area }
                    }
                }
                let bed = p.bed + V(repeating:1e-6)
                let fits = size.z <= bed.z && ((size.x <= bed.x && size.y <= bed.y) || (size.x <= bed.y && size.y <= bed.x))
                return Option(orientation:o,size:size,fits:fits,contactMM2:contact,overhangMM2:down,
                              heightRatio:size.z / max(min(size.x,size.y),0.001))
            }
        }
        func best(_ mode:Orientation) -> Option {
            if let fixed = options.first(where:{$0.orientation == mode}) { return fixed }
            func score(_ o:Option) -> (Int,Int,Double,Double) {
                let area = o.size.x*o.size.y
                let risk = o.overhangMM2 + max(0,area*0.05-o.contactMM2) + max(0,o.heightRatio-4)*5
                return (o.fits ? 0 : 1,o.contactMM2 < 0.001 ? 1 : 0,mode == .compact ? area : risk,o.size.z)
            }
            return options.min { score($0) < score($1) }!
        }
    }

    private struct Slot {
        let plate:Int, x,y,w,d:Double
    }
    /// Reuse the verified meshes and packing rules, including the final quarter
    /// turn on the bed. A placement comparison cannot be exported as a review.
    public func comparisonPlacements(_ direction: Orientation) throws -> [Placement] {
        try Self.arrange(parts, report.printer, direction, report.assembled, quality, nil, [], [:],
                         placementsOnly: true).report.placements
    }

    static func arrange(_ parts:[Part], _ p:PrinterProfile, _ mode:Orientation, _ assembled:Bool, _ quality:STLQuality,
                        _ loadAxis:Int?, _ initial:[Finding], _ overrides:[CADID:Orientation], placementsOnly: Bool = false) throws -> Self {
        var findings = initial
        let groups = assembled && !parts.isEmpty ? [Group(parts,p)] : parts.map { Group([$0],p) }
        let ranked = groups.map { ($0,$0.best(overrides[$0.parts[0].body.id] ?? mode)) }.sorted {
            let a = $0.1.size, b = $1.1.size
            return (max(a.x,a.y),a.x*a.y) > (max(b.x,b.y),b.x*b.y)
        }
        var slots = [Slot](), placements = [Placement](), pages = 0
        var mass = 0.0, solid = 0.0
        for (group,choice) in ranked {
            try Task.checkCancellation()
            let size = choice.size, o = choice.orientation
            var page = 0, turn = false, x = p.margin, y = p.margin
            if choice.fits {
                var best: (index:Int,turned:Bool,score:(Int,Double,Double,Int))?
                for i in slots.indices {
                    let s = slots[i]
                    for rotated in [false,true] {
                        let dw = s.w - (rotated ? size.y : size.x), dd = s.d - (rotated ? size.x : size.y)
                        if min(dw,dd) < -1e-6 { continue }
                        let score = (s.plate,min(dw,dd),max(dw,dd),rotated ? 1 : 0)
                        if best == nil || score < best!.score { best = (i,rotated,score) }
                    }
                }
                let slot: Slot
                if let best { slot = slots.remove(at:best.index); turn = best.turned }
                else {
                    pages += 1
                    slot = Slot(plate:pages,x:x,y:y,w:p.bed.x,d:p.bed.y)
                    turn = size.x > slot.w+1e-6 || size.y > slot.d+1e-6
                }
                x = slot.x; y = slot.y; page = slot.plate
                let w = turn ? size.y : size.x, d = turn ? size.x : size.y
                let dw = slot.w-w-p.gap, dd = slot.d-d-p.gap
                if dw > 0 { slots.append(Slot(plate:page,x:x+w+p.gap,y:y,w:dw,d:dw > dd ? slot.d : d)) }
                if dd > 0 { slots.append(Slot(plate:page,x:x,y:y+d+p.gap,w:dw > dd ? w : slot.w,d:dd)) }
            } else {
                let alternative = group.options.first(where:\.fits)
                let text = alternative.map { "Try \($0.orientation.label) to fit." } ?? "No axis-aligned fit. Split the part or choose a larger bed."
                findings.append(.init("oversize",text,group.parts[0].body.id))
            }
            var pose = Pose(orientation:o,turned:turn,translation:.zero)
            pose.translation = V(x,y,0) - simd_min(pose.vector(group.lower),pose.vector(group.upper))
            for part in group.parts {
                let a = pose.point(part.mesh.minimum), b = pose.point(part.mesh.maximum)
                let position = Placement(body:part.body.id,name:part.body.name,plate:page,size:abs(b-a),
                    minimum:simd_min(a,b),pose:pose,options:group.options,triangleCount:part.mesh.triangleCount)
                placements.append(position)
                if placementsOnly { continue }
                try inspect(part,position,p,loadAxis,&findings)
                let v = part.mesh.volume, skin = min(v,part.triangles.reduce(0){$0+$1.area}*p.nozzle*2)
                mass += (skin+(v-skin)*0.15)*p.density/1000
                solid += v*p.density/1000
            }
        }
        let report = Report(printer:p,orientation:mode,plateCount:pages,placements:placements,findings:findings,
            lowGrams:mass,highGrams:solid,lowCost:mass*p.pricePerKg/1000,highCost:solid*p.pricePerKg/1000,assembled:assembled)
        return Self(parts:parts,report:report,quality:quality)
    }
}

extension PrintStudio {
    private static func inspect(_ part:Part, _ pos:Placement, _ p:PrinterProfile, _ loadAxis:Int?,
                                _ findings:inout [Finding]) throws {
        let id = part.body.id, pose = pos.pose
        let threshold = -cos(p.overhang * .pi / 180), base = 0.001
        var down = 0.0, contact = 0.0, worst = 0.0, point = V.zero
        for face in part.triangles {
            let n = pose.vector(face.normal)
            if n.z >= 0 { continue }
            let hi = max(pose.point(face.a).z,pose.point(face.b).z,pose.point(face.c).z)
            if hi <= base { contact += face.area * -n.z }
            else if n.z < threshold {
                down += face.area
                if face.area > worst { worst = face.area; point = pose.point((face.a+face.b+face.c)/3) }
            }
        }
        if down > p.nozzle*p.nozzle {
            findings.append(.init("overhang","Downward area beyond the angle limit. Review supports.",id,down,point))
        }
        if contact < max(p.nozzle*p.nozzle*4,pos.size.x*pos.size.y*0.02) {
            findings.append(.init("adhesion",pos.minimum.z > base ? "Raised above bed. Check for a supported start." : "Small contact patch. Review stability or try a brim.",id,contact,pos.minimum))
        }
        if let axis = loadAxis {
            var v = V.zero; v[axis] = 1
            if abs(pose.vector(v).z) > 0.5 {
                findings.append(.init("strength","The selected pull direction crosses layer bonds. Consider another orientation.",id))
            }
        }

        // Scan parallel rays in each build axis. Pair entering and exiting faces only.
        // A nearly vertical side wall should not be judged by a grazing ray.
        struct Hit { let z,n:Double }
        var thinnest = Double.infinity, thinPoint = V.zero, bridge = 0.0, bridgePoint = V.zero
        for k in [2,0,1] {
            try Task.checkCancellation()
            let i = (k+1)%3, j = (k+2)%3
            let nx = min(64,max(4,Int(ceil(pos.size[i]/p.nozzle))))
            let ny = min(64,max(4,Int(ceil(pos.size[j]/p.nozzle))))
            let dx = pos.size[i]/Double(nx), dy = pos.size[j]/Double(ny)
            guard dx > 0 && dy > 0 else { continue }
            var hits = Array(repeating:[Hit](),count:nx*ny)
            var budget = 2_000_000
            for f in part.triangles {
                let n = pose.vector(f.normal)[k]
                if abs(n) < 1e-9 { continue }
                let a = pose.point(f.a)-pos.minimum, b = pose.point(f.b)-pos.minimum, c = pose.point(f.c)-pos.minimum
                let lo = simd_min(a,simd_min(b,c)), hi = simd_max(a,simd_max(b,c))
                let u = b-a, v = c-a, det = u[i]*v[j]-u[j]*v[i]
                guard abs(det) > 1e-16 else { continue }
                let l = max(0,Int(lo[i]/dx)), r = min(nx,Int(hi[i]/dx)+1)
                let bot = max(0,Int(lo[j]/dy)), top = min(ny,Int(hi[j]/dy)+1)
                guard l < r, bot < top else { continue }
                budget -= (r-l)*(top-bot)
                if budget < 0 { break }
                for y in bot..<top {
                    let my = (Double(y)+0.491)*dy-a[j]
                    for x in l..<r {
                        let mx = (Double(x)+0.503)*dx-a[i]
                        let s = (mx*v[j]-my*v[i])/det, t = (my*u[i]-mx*u[j])/det
                        if s >= 0 && t >= 0 && s+t <= 1 {
                            hits[y*nx+x].append(Hit(z:a[k]+s*u[k]+t*v[k],n:n))
                        }
                    }
                }
            }
            if budget < 0 {
                findings.append(.init("incomplete","Sampling budget reached. Inspect thickness and bridges manually.",id))
                break
            }
            var ceiling = [Double?](repeating:nil,count:nx*ny)
            func location(_ cell:Int, _ z:Double) -> V {
                var result = pos.minimum
                result[i] += (Double(cell%nx)+0.503)*dx
                result[j] += (Double(cell/nx)+0.491)*dy
                result[k] += z
                return result
            }
            for cell in hits.indices where hits[cell].count > 1 {
                let row = hits[cell].sorted { $0.z < $1.z }
                var floorZ = 0.0
                for m in 0..<(row.count-1) {
                    let a = row[m], b = row[m+1]
                    if a.n > 0 { floorZ = a.z }
                    guard a.n < 0, b.n > 0 else { continue }
                    let thickness = b.z-a.z
                    if a.n < -0.8 && b.n > 0.8 && thickness > 1e-5 && thickness < thinnest {
                        thinnest = thickness; thinPoint = location(cell,a.z)
                    }
                    if k == 2 && a.n < -0.999 && a.z-floorZ > p.layer { ceiling[cell] = a.z }
                }
            }
            // A horizontal roof needs material at both ends at the same height
            // to count as a potential bridge. An open cantilever remains an overhang.
            if k == 2 {
                func supports(_ index:Int, _ z:Double) -> Bool {
                    guard let hit = hits[index].filter({$0.z < z - p.layer*0.5}).max(by:{$0.z < $1.z}) else { return false }
                    return hit.n < 0
                }
                for axis in [0,1] {
                    let step = axis == 0 ? 1 : nx, length = axis == 0 ? nx : ny
                    for line in 0..<(axis == 0 ? ny : nx) {
                        let start = axis == 0 ? line*nx : line
                        var n = 0
                        while n < length {
                            let l = n, cell = start+n*step
                            n += 1
                            guard let z = ceiling[cell] else { continue }
                            while n < length, let next = ceiling[start+n*step], abs(next-z) < p.layer { n += 1 }
                            let span = Double(n-l)*(axis == 0 ? dx : dy)
                            if l > 0 && n < length && span > bridge && supports(cell-step,z) && supports(start+n*step,z) {
                                bridge = span; bridgePoint = location(cell,z)
                            }
                        }
                    }
                }
            }
        }
        if thinnest < 2*p.nozzle-0.0001 {
            findings.append(.init("wall","Sampled thickness below two nozzle widths. Inspect the wall or change nozzle.",id,thinnest,thinPoint))
        }
        if bridge > p.bridge {
            findings.append(.init("bridge","Possible horizontal span exceeds the calibrated bridge length.",id,bridge,bridgePoint))
        }
    }
}

extension PrintStudio {
    public func write(to staging:URL, geometry:GeometryService, plate:Int? = nil) async throws {
        guard !report.blocked, report.plateCount > 0 else { throw SketchError.invalid("Resolve mesh, fit or overlap errors before export.") }
        let lookup = Dictionary(uniqueKeysWithValues:parts.map { ($0.body.id,$0) })
        func writePlate(_ n:Int, _ url:URL) async throws {
            let placements = report.placements.filter { $0.plate == n }
            let selected = placements.compactMap { lookup[$0.body] }
            guard !selected.isEmpty, selected.count == placements.count else { throw SketchError.invalid("Choose an existing plate.") }
            let meshes = zip(selected,placements).map { ($0.mesh,$1.pose) }
            _ = try await PrintingSTLExport.write3MF(selected.map(\.body),to:url,geometry:geometry,quality:quality,plate:nil,prepared:meshes)
        }
        if let plate { try await writePlate(plate,staging); return }
        let archive = try StoredZIPWriter(url:staging,maximumBytes:512*1024*1024)
        let folder = staging.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        for page in 1...report.plateCount {
            try Task.checkCancellation()
            let name = String(format:"Plate-%02d.3mf",page), file = folder.appendingPathComponent(name)
            try await writePlate(page,file)
            try archive.append(path:name,data:Data(contentsOf:file))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try archive.append(path:"Print-plan.json",data:encoder.encode(report))
        try archive.append(path:"Assembly.html",data:Data(guide.utf8))
        try archive.finish()
    }

    private var guide: String {
        func escape(_ s:String)->String {
            s.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
        }
        let p = report.printer
        var html = """
        <!doctype html><html lang="en"><meta charset="utf-8"><title>MacCad · Print Studio</title>
        <style>body{font:16px system-ui;max-width:760px;margin:auto;padding:32px;color:#193447}
        svg{width:52%;background:#142639;float:left;margin-right:24px}section{clear:both;display:flow-root;break-before:page}
        rect{fill:#93e1cd;stroke:#142639;stroke-width:0.3}text{text-anchor:middle;dominant-baseline:middle}ol{overflow:hidden}
        li{break-inside:avoid;margin-bottom:8px}small{color:#526275}</style>
        <h1>Print Studio · \(escape(p.name))</h1><p>\(escape(p.material)) · \(p.nozzle) mm nozzle · \(p.layer) mm layers</p>
        <p>1. Check bed size, placement, material and supports in your slicer. Keep imported transforms.
        2. Print a gauge and confirm fit before making the full set.
        3. Match the numbered pieces to the model and inspect the joints before assembly.</p>
        <p>\(report.assembled ? "Print the assembly together. Keep the relative offsets." : "Each body has been seated separately.") \(report.assumptions)</p>
        """
        for page in 1...report.plateCount {
            let items = report.placements.filter { $0.plate == page }
            var diagram = "", list = ""
            for (i,item) in items.enumerated() {
                let s = item.size, x = item.minimum.x, y = p.depth-item.minimum.y-s.y
                let fs = min(p.width/25,s.x/2,s.y*0.65)
                diagram += "<rect x='\(x)' y='\(y)' width='\(s.x)' height='\(s.y)'/><text x='\(x+s.x/2)' y='\(y+s.y/2)' font-size='\(fs)'>\(i+1)</text>"
                let alerts = report.findings.filter{$0.body == item.body}.map {escape($0.message)}.joined(separator:" ")
                list += "<li>\(escape(item.name))<br><small>\(item.pose.orientation.label) \(alerts)</small></li>"
            }
            html += "<section><h2>Plate \(page) of \(report.plateCount)</h2><svg viewBox='0 0 \(p.width) \(p.depth)'>\(diagram)</svg><ol>\(list)</ol></section>"
        }
        return html+"</html>"
    }
}
