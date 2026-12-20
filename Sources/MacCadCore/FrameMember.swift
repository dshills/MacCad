import Foundation
import MacCadSketch
import simd

/// A straight constant-section member, located by two master stations.
/// The optional third station at either end defines an adjoining centerline.
public struct FrameMember: Equatable, Codable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Profile: String, Codable, CaseIterable, Sendable {
        case rectangle, circle, angle, channel, tee, iBeam
        public var openSection: Bool { self != .rectangle && self != .circle }
        public var title: String {
            switch self {
            case .rectangle: "Rectangle"
            case .circle: "Round"
            case .angle: "Angle • L"
            case .channel: "Channel • C"
            case .tee: "Tee • T"
            case .iBeam: "I-beam"
            }
        }
    }

    public var from, to: Int
    public var profile: Profile
    public var width: Double
    public var height, wall, rollDegrees, flangeThickness: Double?
    public var startMiter, endMiter: Int?
    public var startGap, endGap: Double?
    /// For a butt joint give the adjoining axis and its full thickness in the plane of the joint.
    public var startButt, endButt: Int?
    /// A saddle wraps the cylindrical through stock. The station identifies
    /// its axis and the stock dimension gives its full outside diameter.
    public var startSaddle, endSaddle: Int?
    public var startStock, endStock: Double?

    public init(from: Int = 1, to: Int = 2, profile: Profile = .rectangle, width: Double = 8,
                height: Double? = nil, wall: Double? = nil, rollDegrees: Double? = nil, flangeThickness: Double? = nil) {
        self.from = from; self.to = to
        self.profile = profile; self.width = width; self.height = height
        self.wall = wall; self.rollDegrees = rollDegrees; self.flangeThickness = flangeThickness
    }

    public enum Dimension: String, Codable, CaseIterable, Sendable {
        case width, height, wall, flangeThickness, rollDegrees, startGap, endGap, startStock, endStock

        public var title: String {
            switch self {
            case .width: "Width or diameter"
            case .height: "Height"
            case .wall: "Wall or web"
            case .flangeThickness: "Flange"
            case .rollDegrees: "Roll"
            case .startGap: "Start gap"
            case .endGap: "End gap"
            case .startStock: "Start stock"
            case .endStock: "End stock"
            }
        }
        public var kind: ParameterKind { self == .rollDegrees ? .angle : .length }
    }

    public var dimensions: [Dimension] {
        Dimension.allCases.filter {
            switch $0 {
            case .height: profile != .circle
            case .flangeThickness: profile.openSection
            case .startStock: startButt != nil || startSaddle != nil
            case .endStock: endButt != nil || endSaddle != nil
            default: true
            }
        }
    }

    public mutating func set(_ dimension: Dimension, to value: Double) {
        switch dimension {
        case .width: width = value
        case .height: height = value
        case .wall: wall = value
        case .flangeThickness: flangeThickness = value
        case .rollDegrees: rollDegrees = value * 180 / .pi
        case .startGap: startGap = value
        case .endGap: endGap = value
        case .startStock: startStock = value
        case .endStock: endStock = value
        }
    }

    public var references: [Int] {
        [from,to,startMiter,endMiter,startButt,endButt,startSaddle,endSaddle].compactMap { $0 }
    }

    func validate() throws {
        guard references.allSatisfy({ (1...64).contains($0) }), from != to,
              abs(rollDegrees ?? 0) <= 360, profile != .circle || height == nil, profile.openSection || flangeThickness == nil else {
            throw SketchError.invalid("Choose distinct endpoints and a roll within ±360°. Height needs non-round stock and flange thickness needs an open section.")
        }
        if profile.openSection {
            let web = wall ?? 0, flange = flangeThickness ?? web
            let count = (profile == .iBeam || profile == .channel) ? 2.0 : 1.0
            guard web >= 0.001, flange >= 0.001, width - web >= 0.002, (height ?? width) - count * flange >= 0.002 else {
                throw SketchError.invalid("Enter positive web and flange thicknesses with space between the flanges and beyond the web.")
            }
        }
        for (gap,miter,butt,saddle,stock) in [(startGap,startMiter,startButt,startSaddle,startStock),
                                             (endGap,endMiter,endButt,endSaddle,endStock)] {
            guard (0...100000).contains(gap ?? 0), ((butt ?? saddle) == nil) == (stock == nil),
                  [miter,butt,saddle].compactMap({ $0 }).count <= 1, (0.001...100000).contains(stock ?? 1) else {
                throw SketchError.invalid("Choose one joint per end, a nonnegative gap and a through size for a butt or saddle.")
            }
            if saddle != nil, let stock, stock <= envelope + 0.002 {
                throw SketchError.invalid("For a full saddle, the rail diameter must exceed the branch diameter or section diagonal by more than 0.002 mm.")
            }
        }
        try profileDesign(up:[0,0,1]).validate(count:1)
    }

    fileprivate var envelope: Double { profile == .circle ? width : hypot(width, height ?? width) }

    /// Outside bounds are centered on the skeleton, independent of web asymmetry.
    public var sectionVertices: [SIMD2<Double>] {
        let a = width/2, b = (height ?? width)/2
        let web = wall ?? 0, f = flangeThickness ?? web, t = web/2
        switch profile {
        case .circle: return []
        case .rectangle: return [[-a,-b],[a,-b],[a,b],[-a,b]]
        case .angle:
            return [[-a,-b],[a,-b],[a,-b+f],[-a+web,-b+f],[-a+web,b],[-a,b]]
        case .channel:
            return [[-a,-b],[a,-b],[a,-b+f],[-a+web,-b+f],[-a+web,b-f],[a,b-f],[a,b],[-a,b]]
        case .tee:
            return [[-t,-b],[t,-b],[t,b-f],[a,b-f],[a,b],[-a,b],[-a,b-f],[-t,b-f]]
        case .iBeam:
            return [[-a,-b],[a,-b],[a,-b+f],[t,-b+f],[t,b-f],[a,b-f],[a,b],[-a,b],[-a,b-f],[-t,b-f],[-t,-b+f],[-a,-b+f]]
        }
    }

    fileprivate func profileDesign(up:Point) -> SpatialLoft {
        if profile.openSection {
            return .init(profile:.polygon, width:width, height:height ?? width, up:up, polygon:sectionVertices, ruled:true)
        }
        return .init(profile:profile == .rectangle ? .rectangle : .circle,
                     width:width,height:height ?? width,up:up,wall:wall ?? 0,ruled:true)
    }

    public struct End: Codable, Equatable, Sendable {
        public let centerMM, inwardNormal: Point
        public let angleDegrees, extensionMM: Double
        public let saddleAxis: Point?
        public let inwardExtentMM: Double
    }
    public struct Cut: Codable, Equatable, Sendable {
        public let start, end: End
        public let widthAxis: Point
        public let lengthMM, blankMM: Double
    }

    public func cut(on points: [Point]) throws -> Cut {
        try validate()
        guard references.allSatisfy({ $0 <= points.count && simd_length(points[$0-1]) < 1e6 }) else {
            throw SketchError.invalid("One or more frame stations are missing or too far from the origin.")
        }
        let a = points[from-1], b = points[to-1]
        guard simd_distance(a,b) > 0.001 else { throw SketchError.invalid("The frame member has collapsed.") }
        let axis = simd_normalize(b-a)
        let up: Point = abs(axis.z) < 0.999999 ? [0,0,1] : [1,0,0]
        let roll = simd_quatd(angle:(rollDegrees ?? 0) * .pi / 180, axis:axis)
        let x = roll.act(simd_normalize(simd_cross(up,axis))), y = simd_cross(axis,x)
        func end(_ center:Point, _ inward:Point, gap:Double?, miter:Int?, butt:Int?, saddle:Int?, stock:Double?) throws -> End {
            var normal = inward
            var rail: Point?
            if let link = miter ?? butt ?? saddle {
                let other = points[link-1]-center
                guard simd_length(other) > 0.001 else { throw SketchError.invalid("Choose a neighboring joint station.") }
                let vector = simd_normalize(other)
                // Miter shares the plane between two rays. A butt cuts against
                // the near side of a through member with the given thickness.
                if saddle != nil { rail = vector }
                let n = inward - vector * (miter != nil ? 1 : simd_dot(vector,inward))
                guard simd_length(n) > 1e-6 else { throw SketchError.invalid("The adjacent axis overlaps this member.") }
                normal = simd_normalize(n)
            }
            let cosine = simd_dot(normal,inward)
            guard cosine > 0.01 else { throw SketchError.invalid("The cut plane is too close to parallel to the member.") }
            let shift = (gap ?? 0) + (stock ?? 0)/(2*cosine)
            let dx = simd_dot(x,normal), dy = simd_dot(y,normal)
            let vertices = sectionVertices
            let span = vertices.map { $0.x*dx + $0.y*dy }
            let inset = (span.map { -$0 }.max() ?? (hypot(dx,dy)*width/2)) / cosine
            var extra = (span.max() ?? (hypot(dx,dy)*width/2)) / cosine
            if let rail, let stock {
                // At transverse offset q, solve the near cylindrical intersection
                // along the member. The blank must reach its furthest long point.
                let radius = stock / 2, lateral = simd_normalize(simd_cross(inward, rail))
                func reach(_ across: Double, _ along: Double) -> Double {
                    let root = sqrt(max(0, radius * radius - across * across))
                    return (across * across / (radius + root) + along) / cosine
                }
                if profile == .circle {
                    let r = width / 2, sine = abs(simd_dot(inward,rail))
                    // The rim maximum is on the joint plane for a steep
                    // bevel, otherwise at the stationary pair either side.
                    let lateral2 = max(0, (r*r - sine*sine*radius*radius) / (cosine*cosine))
                    extra = reach(sqrt(lateral2), sine * sqrt(max(0, r*r - lateral2)))
                } else {
                    // The reach is convex over the section, so a corner wins.
                    for p in vertices {
                        let q = x * p.x + y * p.y
                        extra = max(extra, reach(simd_dot(q,lateral),simd_dot(q,normal)))
                    }
                }
            }
            return End(centerMM:center + shift*inward, inwardNormal:normal,
                       angleDegrees:acos(min(cosine,1))*180 / .pi, extensionMM:extra, saddleAxis:rail, inwardExtentMM:inset)
        }
        let first = try end(a,axis,gap:startGap,miter:startMiter,butt:startButt,saddle:startSaddle,stock:startStock)
        let last = try end(b,-axis,gap:endGap,miter:endMiter,butt:endButt,saddle:endSaddle,stock:endStock)
        let length = simd_dot(last.centerMM-first.centerMM,axis)
        let extra = first.extensionMM + last.extensionMM
        guard length - first.inwardExtentMM - last.inwardExtentMM > 0.001 else {
            throw SketchError.invalid("End trims overlap. Reduce the stock, gap or angle, or move the stations farther apart.")
        }
        return Cut(start:first,end:last,widthAxis:x,lengthMM:length,blankMM:length+extra)
    }
}

extension GeometryService {
    func frameJob(_ member:FrameMember, on master:SpatialSketch, solvedPoints: [SpatialSketch.Point]? = nil, id:CADID, key:String) throws -> BodyJob? {
        let cut = try member.cut(on: try solvedPoints ?? master.solved())
        guard member.startSaddle == nil, member.endSaddle == nil, max(cut.start.extensionMM,cut.start.inwardExtentMM) <= 1e-8, max(cut.end.extensionMM,cut.end.inwardExtentMM) <= 1e-8 else { return nil }
        return try generatedJob(key:key,make:frameBlank(member,cut:cut,id:id))
    }

    private func frameBlank(_ member:FrameMember, cut:FrameMember.Cut, id:CADID) throws -> SolidBuilder {
        let axis = simd_normalize(cut.end.centerMM-cut.start.centerMM)
        func allowance(_ end:FrameMember.End, _ stock:Double?) -> Double {
            // Start the blank inside the cutter, avoiding an offcut on the far side.
            if end.saddleAxis != nil, let stock { return stock / (2 * abs(simd_dot(axis,end.inwardNormal))) }
            return max(end.extensionMM,end.inwardExtentMM) > 1e-8 ? end.extensionMM + 1 : 0
        }
        let path = SpatialSketch([.init(cut.start.centerMM-axis*allowance(cut.start,member.startStock)),
                                  .init(cut.end.centerMM+axis*allowance(cut.end,member.endStock))],smooth:false)
        return try loftBuilder(member.profileDesign(up:cut.widthAxis),paths:[path],id:id)
    }

    func frameMember(_ member:FrameMember, on master:SpatialSketch, id:CADID) async throws -> Solid {
        let cut = try member.cut(on:master.solved())
        var solid = try await runSolid(frameBlank(member,cut:cut,id:id))
        let axis = simd_normalize(cut.end.centerMM - cut.start.centerMM)
        for (end,stock,inward,label) in [(cut.start,member.startStock,axis,"start"), (cut.end,member.endStock,-axis,"end")] {
            if let rail = end.saddleAxis, let stock {
                let cosine = simd_dot(inward, end.inwardNormal)
                let center = end.centerMM - inward * (stock / (2*cosine))
                let reach = (stock + member.envelope) / (2*cosine) + member.envelope/2 + 1
                let x = -end.inwardNormal
                let frame = SketchFrame(origin:center + rail*reach, xDirection:x, yDirection:simd_cross(rail,x))
                let tool = try await saddleTool(frame:frame, diameter:stock, length:2*reach, seed:id.description + "/saddle/" + label)
                solid = try await self.cut(solid, with:[tool])
            } else if max(end.extensionMM,end.inwardExtentMM) > 1e-8 {
                solid = try await split(solid, origin:end.centerMM, normal:end.inwardNormal, id:id).positive
            }
        }
        return solid
    }
}
