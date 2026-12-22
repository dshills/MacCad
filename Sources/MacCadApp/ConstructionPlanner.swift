import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers
import simd

/// MOD-76. A removable axle cartridge for a cylindrical seat. Distances
/// along the shaft use the right-handed normal of the chosen datum plane.
enum ConstructionPlanner {
    typealias V = SIMD3<Double>
    enum Support: String, CaseIterable, Codable, Sendable {
        case automatic, sleeve, bearing
        var label: String {
            switch self { case .automatic: "Best fit"; case .sleeve: "Bronze sleeve"; case .bearing: "Bearing pair" }
        }
    }
    struct Seat: Codable, Equatable, Sendable {
        var centerMM = V.zero
        var plane = DatumPlane.xy
        var boreMM = 22.04
        var widthMM = 18.0
        var face: UInt32?
        var bodyID: CADID?
    }
    struct Request: Codable, Equatable, Sendable {
        var seat = Seat()
        var support = Support.automatic
        var screw = HolePreset.Size.m4
        var gapMM = 0.10
        var endFloatMM = 0.20
        var maxLengthMM = 100.0
        var reverse = false
    }
    struct Bearing: Sendable {
        let code: String
        let bore, outside, width: Double
    }
    static let bearings = [
        Bearing(code:"625", bore:5, outside:16, width:5),
        Bearing(code:"626", bore:6, outside:19, width:6),
        Bearing(code:"608", bore:8, outside:22, width:7),
        Bearing(code:"6000", bore:10, outside:26, width:8)
    ]
    static let screws: [HolePreset.Size] = [.m3,.m4,.m5,.m6,.m8]
    static let lengths: [Double] = [8,10,12,14,16,18,20,22,25,30,35,40,45,50,55,60,65,70,75,80,90,100]
    enum Role: String, Codable, Sendable {
        case bushing, bearing, spacer, shaft, retainer, screw, nut
        var finish: BodyAppearancePreset {
            switch self {
            case .bearing, .shaft: .turnedSteel
            case .bushing, .retainer: .turnedBrass
            case .spacer: .cobaltMetallic
            case .screw, .nut: .anodizedBlack
            }
        }
    }
    struct Item: Codable, Sendable {
        let role: Role
        let name, stock: String
        let outsideMM, insideMM, startMM, lengthMM: Double
        let fromHigh: Bool
        var bodyID: CADID?
        var make: Bool { role != .bearing && role != .screw && role != .nut }
    }
    struct Plan: Codable, Sendable {
        let request: Request
        let supportName: String
        let housingGapMM, runningGapMM, overallMM, threadProjectionMM: Double
        var items: [Item]
        var conflicts: [String] = []
        var checked = false
        var passed: Bool { checked && conflicts.isEmpty }
    }
    static func mm(_ x: Double) -> String { String(format:"%.3f",locale:Locale(identifier:"en_US_POSIX"),x) }

    static func solve(_ r: Request) throws -> Plan {
        let seat = r.seat, hole = seat.boreMM, width = seat.widthMM, d = r.screw.nominalDiameter
        guard (6...100).contains(hole), (2...85).contains(width), screws.contains(r.screw),
              (0.02...0.6).contains(r.gapMM), (0.04...2).contains(r.endFloatMM),
              (10...200).contains(r.maxLengthMM), simd_length(seat.centerMM) <= 50_000 else {
            throw MCPFailure("Check seat, screw, gap and length limits. Use a 6–100 mm bore and 2–85 mm width.")
        }
        // For an axial pair, reserve room for the inner race spacer.
        let match = bearings.first {
            hole >= $0.outside && hole <= $0.outside + 0.2 && width >= 2 * $0.width + 1 &&
            $0.bore - r.gapMM >= d + 1.6
        }
        if r.support == .bearing && match == nil {
            throw MCPFailure("No pair fits. Use Ø16, 19, 22 or 26 mm seats (+0 to 0.2 mm), allow a 1 mm spacer and choose a smaller screw or a sleeve.")
        }
        let b = r.support == .sleeve ? nil : match
        let sleeveOD = hole - r.gapMM
        let journal = b?.bore ?? min(d + 4, sleeveOD - 2)
        let shaftOD = journal - r.gapMM, passage = d + 0.3
        guard shaftOD >= passage + 1.2 else {
            throw MCPFailure("Shaft wall below 0.6 mm. Use a smaller screw or larger bore.")
        }
        let nutAF: Double, nutHeight: Double
        switch r.screw {
        case .m3: (nutAF,nutHeight) = (5.5,2.4)
        case .m4: (nutAF,nutHeight) = (7,3.2)
        case .m5: (nutAF,nutHeight) = (8,4)
        case .m6: (nutAF,nutHeight) = (10,5)
        default: (nutAF,nutHeight) = (13,6.5)
        }
        let plate = max(1.5, d/3), shaft = width + r.endFloatMM, a = shaft/2 + plate
        let grip = 2*a + nutHeight
        guard let length = lengths.first(where:{ $0 >= grip + r.screw.pitch * 2 }),
              length + r.screw.socketHead.height <= r.maxLengthMM else {
            throw MCPFailure("No stock length clears the nut by two pitches within the length limit.")
        }
        var items = [Item]()
        func add(_ role: Role, _ name: String, _ stock: String, _ od: Double, _ id: Double,
                 _ z: Double, _ l: Double, high: Bool = false) {
            items.append(Item(role:role,name:name,stock:stock,outsideMM:od,insideMM:id,
                              startMM:z,lengthMM:l,fromHigh:high))
        }
        if let b {
            add(.bearing,"Inboard \(b.code)","\(b.code) bearing",b.outside,b.bore,-width/2,b.width)
            add(.spacer,"Inner spacer","Aluminum tube",b.bore+1.6,b.bore,-width/2+b.width,width-2*b.width,high:true)
            add(.bearing,"Outboard \(b.code)","\(b.code) bearing",b.outside,b.bore,width/2-b.width,b.width,high:true)
        } else {
            add(.bushing,"Journal bush","Bronze tube",sleeveOD,journal,-width/2,width)
        }
        add(.shaft,"Hollow shaft","Steel tube",shaftOD,passage,-shaft/2,shaft)
        add(.retainer,"Head retainer","Brass disc",hole+4,passage,-a,plate)
        add(.retainer,"Nut retainer","Brass disc",hole+4,passage,shaft/2,plate,high:true)
        let label = r.screw.label
        add(.screw,"Socket screw","\(label) × \(Int(length)) mm socket screw",d,0,-a,length)
        add(.nut,"Hex nut","\(label) nut",nutAF,d,a,nutHeight,high:true)
        return Plan(request:r,supportName:b.map { "2 × " + $0.code } ?? "Bronze sleeve",
                    housingGapMM:hole-(b?.outside ?? sleeveOD),runningGapMM:journal-shaftOD,
                    overallMM:length+r.screw.socketHead.height,threadProjectionMM:length-grip,items:items)
    }

    static func seats(in body: EvaluatedBody, geometry: GeometryService) async throws -> [Seat] {
        let features = try await geometry.recognizeFeatures(in:body.scene)
        let partial = features.compactMap { face -> Seat? in
            guard face.kind == .bore, (6...100).contains(2*face.radius), (0...85).contains(face.depth),
                  let plane = DatumPlane.allCases.first(where: { simd_length(simd_cross(face.axis,SketchFrame($0).normal)) < 1e-8 })
            else { return nil }
            return Seat(centerMM:face.center,plane:plane,boreMM:2*face.radius,widthMM:face.depth,face:face.id,bodyID:body.id)
        }
        return mergeSeats(partial)
    }

    /// A wheel's hub and rim can each contribute a separate cylindrical
    /// face to the same through bore. Keep the first face as its handle.
    static func mergeSeats(_ seats: [Seat]) -> [Seat] {
        struct Key: Hashable {
            let plane: DatumPlane
            let axis, u, v: Double
        }
        func rounded(_ x:Double) -> Double { (x * 1e6).rounded() }
        let groups = Dictionary(grouping:seats) { seat -> Key in
            let frame = SketchFrame(seat.plane)
            return Key(plane:seat.plane,axis:rounded(seat.boreMM),
                       u:rounded(simd_dot(seat.centerMM,frame.xDirection)),
                       v:rounded(simd_dot(seat.centerMM,frame.yDirection)))
        }
        var result = [Seat]()
        for (key,group) in groups {
            let axis = SketchFrame(key.plane).normal
            var previous: Seat?
            for seat in group.sorted(by: { simd_dot($0.centerMM,axis) < simd_dot($1.centerMM,axis) }) {
                if var last = previous {
                    let delta = simd_dot(seat.centerMM-last.centerMM,axis)
                    if abs(delta - (seat.widthMM+last.widthMM)/2) < 1e-6 {
                        last.centerMM += axis * (seat.widthMM/2)
                        last.widthMM += seat.widthMM
                        previous = last
                        continue
                    }
                    result.append(last)
                }
                previous = seat
            }
            if let previous { result.append(previous) }
        }
        return result.filter { (2...85).contains($0.widthMM) }.sorted { ($0.face ?? 0) < ($1.face ?? 0) }
    }

    static func alternatives(_ request: Request) -> [Plan] {
        var result = [Plan]()
        for support in [Support.bearing, .sleeve] {
            for size in screws {
                var r = request
                r.screw = size
                r.support = support
                if let plan = try? solve(r) { result.append(plan) }
            }
        }
        return result.sorted {
            if $0.overallMM != $1.overallMM { return $0.overallMM < $1.overallMM }
            return $0.items.count < $1.items.count
        }
    }
}

extension ConstructionPlanner {
    private static func approach(_ item: Item, in request: Request) -> RemovalPlanner.Direction {
        let positive = item.fromHigh != request.reverse
        switch request.seat.plane {
        case .xy: return positive ? .up : .down
        case .xz: return positive ? .front : .back
        case .yz: return positive ? .right : .left
        }
    }

    /// Build on a private candidate. Reversing a collision-free straight pull
    /// proves insertion for this order with the later components set aside.
    @MainActor static func prepare(_ request: Request, in doc: SceneDocument, at revision: UInt64,
                                   apply: Bool) async throws -> (Plan, PartEvaluation) {
        guard doc.canStartFeature, doc.part.rebuildIssues.isEmpty else {
            throw MCPFailure("Finish the current command and repair any broken features first.")
        }
        var plan = try solve(request)
        var package = doc.part.package
        let first = package.manifest.features.count
        let seat = request.seat, plane = seat.plane
        let frame = SketchFrame(plane)
        let p = SIMD2(simd_dot(seat.centerMM,frame.xDirection),simd_dot(seat.centerMM,frame.yDirection))
        func circle(_ d: Double) -> Curve { .circle(center:p,radius:d/2) }
        func hex(_ across: Double) -> [Curve] {
            let points = (0..<6).map { k -> SIMD2<Double> in
                let a = Double(k) * .pi/3
                return p + SIMD2(cos(a),sin(a)) * (across/sqrt(3.0))
            }
            return points.indices.map { .line(points[$0],points[($0+1)%6]) }
        }
        @discardableResult
        func add(_ name: String, _ curves: [Curve], _ start: Double, _ length: Double,
                 mode: ExtrudeParameters.Mode = .newBody, target: BodyVersion? = nil) -> CADID {
            let entities = curves.map { SketchEntity($0) }
            let offset = simd_dot(seat.centerMM,frame.normal) + (request.reverse ? -start-length : start)
            let profile = SketchParameters(frame:frame,draft:.init(entities:entities),planeOffset:offset)
            let sketch = Feature(.sketch(profile),inputs:[.datum(plane)],name:name+" section")
            var inputs: [FeatureInput] = [.profile(sketch.id)]
            if let target { inputs.append(.target(target)) }
            let solid = Feature(.extrude(.init(distance:length,mode:mode)),inputs:inputs,name:name)
            package.manifest.features += [sketch,solid]
            return solid.id
        }
        for row in plan.items {
            var contours = row.role == .nut ? hex(row.outsideMM) : [circle(row.outsideMM)]
            if row.insideMM > 0 { contours.append(circle(row.insideMM)) }
            let overlap = row.role == .screw ? 0.1 : 0
            add(row.name,contours,row.startMM-overlap,row.lengthMM+overlap)
        }
        let stock = try await doc.evaluateMCPModel(at:revision,preview:true) { history in
            try await history.prepare(package)
        }
        package = stock.package
        for (i,row) in plan.items.enumerated() {
            let f = package.manifest.features[first + i*2 + 1]
            guard let id = f.outputs.first?.bodyId,
                  let index = package.manifest.bodies.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Could not build \(row.name).")
            }
            plan.items[i].bodyID = id
            package.manifest.bodies[index] = BodyRecord(id:id,name:row.name,appearance:row.role.finish)
            if row.role == .screw {
                let h = request.screw.socketHead, z = row.startMM - h.height
                // Extend the shank 0.1 mm into the head for a volumetric join.
                let head = add("Head",[circle(h.diameter)],z,h.height,mode:.join,target:BodyVersion(id,f.id))
                add("Socket",hex(h.socketAcrossFlats),z-0.1,h.socketDepth+0.1,mode:.cut,target:BodyVersion(id,head))
            }
        }
        let finalPackage = package
        let candidate = try await doc.evaluateMCPModel(at:revision,preview:true) { history in
            try await history.prepare(finalPackage)
        }
        let ids = plan.items.compactMap(\.bodyID)
        guard candidate.rebuildIssues.isEmpty, Set(ids).count == plan.items.count,
              Set(candidate.active.keys) == Set(doc.part.active.keys).union(ids) else {
            throw MCPFailure("The axle geometry could not be verified.")
        }
        plan = try await inspect(plan, in:candidate, using:doc.geometry)
        guard doc.part.package.manifest.revision == revision else { throw MCPFailure("Refresh the changed document.") }
        guard apply else { return (plan,candidate) }
        guard plan.passed else { throw MCPFailure(plan.conflicts.prefix(3).joined(separator:" ")) }
        let result = try await doc.evaluateMCPModel(at:revision) { history in
            try await history.prepare(candidate.package)
        }
        doc.fit()
        return (plan,result)
    }

    private static func inspect(_ plan: Plan, in part: PartEvaluation, using geometry: GeometryService) async throws -> Plan {
        var result = plan
        let names = Dictionary(uniqueKeysWithValues:part.package.manifest.bodies.map { ($0.id,$0.name) })
        func label(_ id: CADID) -> String { names[id] ?? id.description }
        let ids = plan.items.compactMap(\.bodyID)
        let survey = try await AssemblyInterference.survey(in:part,involving:Set(ids),motorFraction:nil,using:geometry)
        if !survey.report.isComplete { result.conflicts.append("One or more hardware pairs could not be verified.") }
        for hit in survey.report.overlaps.prefix(12) {
            result.conflicts.append("\(label(hit.firstBodyID)) overlaps \(label(hit.secondBodyID)) by \(mm(hit.volume)) mm³.")
        }
        guard result.conflicts.isEmpty else { return result }
        for (i,id) in ids.enumerated() {
            try Task.checkCancellation()
            let direction = approach(plan.items[i],in:plan.request)
            let pull = try await RemovalPlanner.plan(in:part,target:[id],directions:[direction],using:geometry)
            guard let path = pull.paths.first?.first else { throw MCPFailure("Missing insertion path.") }
            let later = Set(ids.dropFirst(i+1))
            let blocked = path.blocked.subtracting(later).sorted()
            if !blocked.isEmpty {
                let blockers = blocked.prefix(4).map(label).joined(separator:", ")
                result.conflicts.append("\(label(id)) from \(direction.rawValue) blocked by \(blockers).")
            }
            let unknown = path.unknown.subtracting(later)
            if !unknown.isEmpty && plan.items[i].role == .screw {
                let findings = try await verifyScrew(plan.items[i],request:plan.request,travel:path.distance,
                                                     obstacles:part.assembledBodies.filter { unknown.contains($0.id) },
                                                     geometry:geometry)
                for obstacle in findings {
                    result.conflicts.append("Socket screw swept envelope obstructed by \(label(obstacle)).")
                }
            } else if !unknown.isEmpty {
                result.conflicts.append("Unverified approach for \(label(id)) from \(direction.rawValue).")
            }
        }
        result.checked = true
        return result
    }

    /// A recessed head and a hub with spokes can both defeat generic prismatic
    /// sweeps. The union of the two coaxial swept cylinders contains the
    /// entire screw, including the socket recess, at every insertion position.
    private static func verifyScrew(_ screw: Item, request: Request, travel: Double,
                                    obstacles: [EvaluatedBody], geometry: GeometryService) async throws -> Set<CADID> {
        let base = SketchFrame(request.seat.plane)
        let frame = SketchFrame(origin:request.seat.centerMM,xDirection:base.xDirection,
                                yDirection:request.reverse ? -base.yDirection : base.yDirection)
        let head = request.screw.socketHead
        let ranges = [(head.diameter,screw.startMM-head.height,head.height),
                      (screw.outsideMM,screw.startMM,screw.lengthMM)]
        var hits = Set<CADID>()
        for (diameter,start,length) in ranges {
            let profile = SketchDraft(entities:[SketchEntity(.circle(center:.zero,radius:diameter/2))])
            let sweeps = try await geometry.extrude(profile,frame:frame,start:start-travel,distance:travel+length)
            guard sweeps.count == 1, let sweep = sweeps.first else { throw MCPFailure("Cannot verify screw insertion.") }
            for body in obstacles {
                let scan = try await geometry.clearance(between:sweep.solid,and:body.scene.solid,includeOverlapMesh:false)
                if scan.overlapVolume > 0 { hits.insert(body.id) }
            }
        }
        return hits
    }
}

extension ConstructionPlanner {
    static func tint(_ role: Role) -> String {
        switch role {
        case .bearing: "#95b2cb"
        case .bushing, .retainer: "#e4ad60"
        case .spacer: "#679af4"
        case .shaft: "#6dd0bc"
        case .screw, .nut: "#cfd6e0"
        }
    }

    /// Axial section in drawing coordinates. Socket recess shown at nominal
    /// across-flats dimension and threaded regions at their major diameter.
    static func section(_ plan: Plan, through step:Int) -> String {
        let size = plan.request.screw, head = size.socketHead
        let bolt = plan.items.first { $0.role == .screw }!
        let scale = min(580 / plan.overallMM, 210 / (plan.request.seat.boreMM+4))
        let sign = plan.request.reverse ? -1.0 : 1.0
        let middle = bolt.startMM + (bolt.lengthMM-head.height)/2
        func x(_ z:Double) -> Double { 320 + sign * (z - middle) * scale }
        var svg = """
        <svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 640 250' width='640' height='250'>
        <defs>
        <linearGradient id='bg\(step)' x1='0%' y1='0%' x2='100%' y2='80%'>
          <stop offset='0' stop-color='#0b1727'/><stop offset='1' stop-color='#193346'/>
        </linearGradient>
        <pattern id='cut\(step)' patternUnits='userSpaceOnUse' width='9' height='9'>
          <path d='M0 9L9 0' stroke='#29465c' stroke-width='1.4'/>
        </pattern>
        </defs>
        <rect width='640' height='250' rx='14' fill='url(#bg\(step))'/>
        """
        var edge = "#0b1625", stroke = 0.8, hatch = false
        func ring(_ z: Double, _ l: Double, _ od: Double, _ id:Double, _ color:String) {
            let w = mm(scale*l), h = mm(scale*(od-id)/2), left = mm(min(x(z),x(z+l)))
            for y in [125-scale*od/2,125+scale*id/2] {
                let rect = "<rect x='\(left)' y='\(mm(y))' width='\(w)' height='\(h)'"
                svg += rect + " fill='\(color)' stroke='\(edge)' stroke-width='\(stroke)'/>"
                if hatch { svg += rect + " fill='url(#cut\(step))' opacity='0.32'/>" }
            }
        }
        let seat = plan.request.seat
        hatch = true
        ring(-seat.widthMM/2,seat.widthMM,seat.boreMM+4,seat.boreMM,"#3c5365")
        for (i,item) in plan.items.enumerated() {
            let color = tint(item.role)
            let current = i == step
            let opacity = current ? "1" : (i < step ? "0.85" : "0.40")
            svg += "<g opacity='\(opacity)'>"
            edge = current ? "#ffcf76" : (i < step ? "#0b1625" : color)
            stroke = current ? 2.5 : 1
            hatch = current
            ring(item.startMM,item.lengthMM,item.outsideMM,item.insideMM,color)
            if item.role == .screw {
                let z = item.startMM-head.height
                ring(z,head.socketDepth,head.diameter,head.socketAcrossFlats,color)
                ring(z+head.socketDepth,head.height-head.socketDepth,head.diameter,0,color)
            }
            svg += "</g>"
        }
        let entersRight = plan.items[step].fromHigh != plan.request.reverse
        let arrow = entersRight ? "M627 125H574M585 114L574 125L585 136" : "M13 125H66M55 114L66 125L55 136"
        return svg + """
        <path d='M10 125H630' stroke='#738ba0' stroke-dasharray='8 5'/>
        <path d='\(arrow)' stroke='#ffcf76' stroke-width='3' stroke-linecap='round' fill='none'/>
        </svg>
        """
    }

    static func instruction(_ item:Item, in request:Request) -> String {
        let side = approach(item,in:request).rawValue.uppercased()
        let action: String
        switch item.role {
        case .bearing: action = "Seat the outer ring flush with the housing face"
        case .spacer: action = "Align the spacer with the inner race"
        case .bushing: action = "Locate and retain the bush in the seat"
        case .shaft: action = "Center the shaft with equal projection at both ends"
        case .retainer: action = "Place the disc against the hollow shaft"
        case .screw: action = "Pass the bolt through both discs and the shaft"
        case .nut: action = "Start by hand and verify free rotation before tightening"
        }
        return "From \(side) · \(action)"
    }

    static func book(_ plan: Plan) -> String {
        let q = plan.request, p = q.seat.centerMM
        var text = """
        <!doctype html><meta charset="utf-8"><title>MacCad · Axle assembly</title>
        <style>body{font:16px system-ui;color:#263b50;margin:32px auto;max-width:740px}
        h1{font:600 34px Georgia}article{break-inside:avoid;border-top:1px solid #ccc;margin:24px 0}
        svg{width:100%;height:auto}small{color:#478277}a{color:#286999}</style>
        <small>MACCAD &nbsp; / &nbsp; ASSEMBLY &nbsp; / &nbsp; \(q.screw.label)</small>
        <h1>\(plan.supportName) · Captive axle</h1>
        <p>\(q.seat.plane.rawValue) · center (\(mm(p.x)), \(mm(p.y)), \(mm(p.z))) mm · seat Ø\(mm(q.seat.boreMM)) × \(mm(q.seat.widthMM)) mm.
        Gold outlines show the part to insert. Faded components come later. Dark blue shows the required housing seat. Support loose pieces during insertion.</p>
        <p>Housing and journal diametral gaps \(mm(plan.housingGapMM)) and \(mm(plan.runningGapMM)) mm.
        Total end float \(mm(q.endFloatMM)) mm. Screw projection \(mm(plan.threadProjectionMM)) mm.</p>
        <p>Verify outer-ring retention, tolerances, loads, wrench clearance and thread engagement before fabrication.
        Bearings use catalog envelopes. Threaded contacts use smooth nominal diameters. STL files are for dimensional prototypes.</p>
        """
        for (i,item) in plan.items.enumerated() {
            let dim = item.role == .nut ? "Across flats" : "OD"
            let drawing = item.make ? "<a href='\(i+1).svg'>Drawing</a> · <a href='\(i+1).stl'>Prototype</a>" : "Purchase"
            text += """
            <article><h2>\(i+1) &nbsp; \(item.name)</h2>
            \(section(plan,through:i))
            <p>\(instruction(item,in:q)).</p>
            <p>\(item.stock) · \(dim) \(mm(item.outsideMM)) · ID \(mm(item.insideMM)) · length \(mm(item.lengthMM)) mm · \(drawing)</p></article>
            """
        }
        return text
    }

    @MainActor static func export(_ plan: Plan, part: PartEvaluation, doc: SceneDocument,
                                  at revision:UInt64, to destination: URL, replace:Bool) async throws {
        guard plan.passed, doc.part.package.manifest.revision == revision else {
            throw MCPFailure("Check the current fit and clear all insertion conflicts first.")
        }
        let ticket = ShopDrawingExportTicket()
        let updates = doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        defer { updates.cancel() }
        var files = ["Assembly.html","Plan.json","Hardware.step","Shopping.csv"]
        var content = [Data(book(plan).utf8),try JSONEncoder().encode(plan)]
        var exchange = [GeometryService.ExchangeBody]()
        let bodies = Dictionary(uniqueKeysWithValues:part.assembledBodies.map { ($0.id,$0) })
        var csv = "Step,Source,Name,Stock,OD or nut AF mm,ID mm,Length mm,Instruction\r\n"
        for (i,item) in plan.items.enumerated() {
            guard let id = item.bodyID, let body = bodies[id] else { throw MCPFailure("Missing axle body.") }
            exchange.append(.init(solid:body.scene.solid,name:item.name,rgba:body.rgba))
            let source = item.make ? "Make" : "Buy"
            csv += "\(i+1),\(source),\(item.name),\(item.stock),\(mm(item.outsideMM)),\(mm(item.insideMM)),\(mm(item.lengthMM)),\(instruction(item,in:plan.request))\r\n"
        }
        let step = try await doc.geometry.verifiedSTEPExchange(exchange)
        content += [step.bytes, Data(csv.utf8)]
        for (i,item) in plan.items.enumerated() where item.make {
            try ticket.validate()
            guard let id = item.bodyID, let body = bodies[id] else { throw MCPFailure("Missing turned stock.") }
            let stl = try await doc.geometry.verifiedSTL(for:body)
            let drawing = try await ShopDrawingSheet.fabricationDrawing(for:body,in:part,geometry:doc.geometry)
            files += ["\(i+1).stl","\(i+1).svg"]
            content += [stl.bytes,drawing.svg]
        }
        let archive = content
        try await StudioArchive.write(to:destination,replacingExisting:replace,files:files,validate:{
            try Task.checkCancellation()
            try ticket.validate()
        },data:{ archive[$0] })
    }
}

extension MacCadMCP {
    static var constructionPlannerTool: Tool {
        tool("construction_planner","""
            Design a captive axle with a stock socket screw, turned shaft, retainers, nut and either a bushing
            or a pair of radial bearings with spacer. All dimensions in mm. seats lists axis-aligned bores of
            bodyID. Supply bodyID and face, or enter seat centerMM (assembled XYZ), plane, boreMM and widthMM.
            Defaults XY, origin, 22.04 × 18, m4. gapMM is diametral. reverse swaps sides. compare ranks
            dimensionally feasible sizes by length without a solid check. preview checks overlaps and straight
            insertion against current geometry. build repeats checks before committing. export generates an
            illustrated zip with shopping list, STEP, make-part STL and SVG from a checked preview without editing.
            Use before build. Bearing envelopes and smooth threads only. Verify retention, loads and tool access.
            """, ["revision":integer,"action":choice(["seats","compare","preview","build","export"]),
                  "bodyID":string,"face":integer,"centerMM":xyz,"plane":choice(DatumPlane.self),
                  "boreMM":range(6...100),"widthMM":range(2...85),"maxLengthMM":range(10...200),
                  "screw":choice(ConstructionPlanner.screws.map(\.rawValue)),
                  "support":choice(ConstructionPlanner.Support.self),"gapMM":range(0.02...0.6),
                  "endFloatMM":range(0.04...2),"reverse":boolean,"path":string,"overwrite":boolean],
             requiring:["action","revision"])
    }

    func constructionPlanner(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let revision = doc.part.package.manifest.revision
        let action: String = try args.required("action")
        guard action == "export" || !args.hasAny(["path","overwrite"]) else { throw MCPFailure("Only export accepts a path.") }
        var request = ConstructionPlanner.Request()
        if args.has("bodyID") {
            let id: CADID = try args.required("bodyID")
            guard let body = doc.part.assembledBodies.first(where:{$0.id == id}),
                  !args.hasAny(["centerMM","plane","boreMM","widthMM"]) else { throw MCPFailure("Choose one active body without manual dimensions.") }
            let seats = try await ConstructionPlanner.seats(in:body,geometry:doc.geometry)
            try requireRevision(args,in:doc)
            if action == "seats" { return ["revision":revision,"seats":try json(seats)] }
            let face: UInt32 = try args.required("face")
            guard let seat = seats.first(where:{$0.face == face}) else { throw MCPFailure("Choose a face from seats.") }
            request.seat = seat
        } else {
            guard !args.has("face"), action != "seats" else { throw MCPFailure("Choose a bodyID first.") }
            request.seat.plane = try args.optional("plane") ?? request.seat.plane
            request.seat.centerMM = try args.optional("centerMM") ?? .zero
            request.seat.boreMM = try args.optional("boreMM") ?? request.seat.boreMM
            request.seat.widthMM = try args.optional("widthMM") ?? request.seat.widthMM
        }
        request.support = try args.optional("support") ?? request.support
        request.screw = try args.optional("screw") ?? request.screw
        request.gapMM = try args.optional("gapMM") ?? request.gapMM
        request.endFloatMM = try args.optional("endFloatMM") ?? request.endFloatMM
        request.maxLengthMM = try args.optional("maxLengthMM") ?? request.maxLengthMM
        request.reverse = try args.optional("reverse") ?? false
        if action == "compare" {
            return ["revision":revision,"candidates":try json(ConstructionPlanner.alternatives(request))]
        }
        guard ["build","preview","export"].contains(action) else { throw MCPFailure("Choose a construction action.") }
        let (plan,part) = try await ConstructionPlanner.prepare(request,in:doc,at:revision,apply:action == "build")
        var answer: Object = ["revision":doc.part.package.manifest.revision,"plan":try json(plan),"passed":plan.passed,
                              "built":action == "build"]
        if action == "export" {
            let url = try args.path(extensions:["zip"])
            try await ConstructionPlanner.export(plan,part:part,doc:doc,at:revision,to:url,replace:args.overwrite())
            answer["path"] = url.path
        }
        return answer
    }
}

struct ConstructionPlannerEditor: View {
    typealias Axle = ConstructionPlanner
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var request = Axle.Request()
    @State private var report: Axle.Plan?
    @State private var seats: [Axle.Seat] = []
    @State private var busy = false
    @State private var status = ""
    @State private var index = 0
    @State private var revision: UInt64 = 0

    private var draft: Axle.Plan? { try? Axle.solve(request) }
    private var checked: Bool {
        report?.request == request && report?.passed == true && document.part.package.manifest.revision == revision
    }
    private func number(_ title:String, _ value:Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title,value:value,format:.number.grouping(.never)).frame(width:88)
        }
    }
    private var inputs: some View {
        VStack(alignment:.leading,spacing:11) {
            Text("Housing seat · mm").font(.headline)
            Picker("Locate",selection:Binding(get:{ request.seat.face ?? 0 },set:{ face in
                if let seat = seats.first(where:{ $0.face == face }) { request.seat = seat }
                else { request.seat.face = nil; request.seat.bodyID = nil }
            })) {
                Text("Manual").tag(UInt32(0))
                ForEach(seats.indices,id:\.self) { i in
                    Text("Ø\(Axle.mm(seats[i].boreMM)) · face \(seats[i].face ?? 0)").tag(seats[i].face ?? 0)
                }
            }
            Group {
                Picker("Plane",selection:$request.seat.plane) {
                    ForEach(DatumPlane.allCases,id:\.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented)
                number("Center X",$request.seat.centerMM.x)
                number("Center Y",$request.seat.centerMM.y)
                number("Center Z",$request.seat.centerMM.z)
                number("Bore Ø",$request.seat.boreMM)
                number("Width",$request.seat.widthMM)
            }.disabled(request.seat.face != nil)
            Divider()
            Picker("Support",selection:$request.support) {
                ForEach(Axle.Support.allCases,id:\.self) { Text($0.label) }
            }
            Picker("Screw",selection:$request.screw) {
                ForEach(Axle.screws,id:\.self) { Text($0.label) }
            }
            number("Diametral gap",$request.gapMM)
            number("End float",$request.endFloatMM)
            number("Max length",$request.maxLengthMM)
            Toggle("Reverse shaft",isOn:$request.reverse)
            Menu("Compare by total length") {
                ForEach(Axle.alternatives(request),id:\.supportNameAndSize) { p in
                    Button(p.supportNameAndSize+" · "+Axle.mm(p.overallMM)+" mm") { request = p.request }
                }
            }
        }.textFieldStyle(.roundedBorder)
    }
    private func diagram(_ plan: Axle.Plan) -> some View {
        let i = min(index,plan.items.count-1)
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(plan.supportName).font(.title2.bold())
                Spacer()
                Text(Axle.mm(plan.overallMM)+" mm overall").foregroundStyle(.secondary)
            }
            if let image = NSImage(data:Data(Axle.section(plan,through:i).utf8)) {
                Image(nsImage:image).resizable().aspectRatio(contentMode:.fit)
            }
            HStack {
                Text("Step \(i+1) of \(plan.items.count)").font(.headline)
                Text(Axle.instruction(plan.items[i],in:request)).foregroundStyle(.secondary)
            }
            ForEach(plan.items.indices,id:\.self) { n in
                let item = plan.items[n]
                Button {
                    index = n
                } label: {
                    HStack {
                        Text("\(n+1)").foregroundStyle(.secondary)
                        Text(item.name).fontWeight(.medium)
                        Spacer()
                        Text(item.make ? "Make" : "Buy").foregroundStyle(.secondary)
                        Text(item.stock)
                        Text(Axle.mm(item.lengthMM)+" mm").monospacedDigit().frame(width:84,alignment:.trailing)
                    }.padding(.horizontal,8).padding(.vertical,3)
                        .background(i == n ? Color.accentColor.opacity(0.18) : .clear,in:RoundedRectangle(cornerRadius:5))
                }.buttonStyle(.plain)
            }
            Text("Diametral gaps · Housing \(Axle.mm(plan.housingGapMM)) mm · Journal \(Axle.mm(plan.runningGapMM)) mm")
            Text("Dark band shows the seat. Check retention, tools and loads separately. Smooth threads and bearing envelopes.")
                .foregroundStyle(.secondary).font(.caption)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Label("Construction Planner",systemImage:"wrench.and.screwdriver").font(.title.bold())
            HStack(alignment:.top,spacing:18) {
                ScrollView { inputs }.frame(width:242)
                Divider()
                ScrollView {
                    if let draft { diagram(draft) }
                    else { Text(issue).foregroundStyle(.orange) }
                }.frame(width:540)
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(status).lineLimit(3).help(status)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Check fit") { run() }.disabled(draft == nil)
                Button("Export kit…") { exportKit() }.disabled(!checked)
                Button("Build axle") { run(build:true) }.disabled(!checked).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:870,height:690).disabled(busy).interactiveDismissDisabled(busy)
            .onChange(of:request) { _,_ in report = nil; status = "" }
            .task {
                revision = document.part.package.manifest.revision
                guard let id = document.selectedBody ?? document.part.assembledBodies.first?.id,
                      let body = document.part.assembledBodies.first(where:{$0.id == id}) else { return }
                busy = true
                defer { busy = false }
                do {
                    seats = try await Axle.seats(in:body,geometry:document.geometry)
                    if let seat = seats.first { request.seat = seat }
                    else { status = "No suitable bore in selected part. Enter a seat manually." }
                } catch { status = error.localizedDescription }
            }
    }
    private var issue: String {
        do { _ = try Axle.solve(request); return "" } catch { return error.localizedDescription }
    }
    private func exportKit() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Axle kit.zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let path = panel.url else { return }
        run(destination:path)
    }
    private func run(build:Bool = false, destination:URL? = nil) {
        busy = true
        let r = request
        Task {
            defer { busy = false }
            do {
                let (plan,part) = try await Axle.prepare(r,in:document,at:revision,apply:build)
                if build { dismiss(); return }
                report = plan
                index = plan.items.count-1
                if let destination {
                    try await Axle.export(plan,part:part,doc:document,at:revision,to:destination,replace:true)
                    status = "Saved \(destination.lastPathComponent)"
                } else {
                    status = plan.passed ? "No overlap. Straight insertion checked." : plan.conflicts.joined(separator:" ")
                }
            } catch { status = error.localizedDescription }
        }
    }
}

private extension ConstructionPlanner.Plan {
    var supportNameAndSize: String { supportName+" · "+request.screw.label }
}
