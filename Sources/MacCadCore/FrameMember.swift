import Foundation
import MacCadSketch
import simd

/// A straight constant-section member, located by two master stations.
/// The optional third station at either end defines an adjoining centerline.
public struct FrameMember: Equatable, Codable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Profile: String, Codable, CaseIterable, Sendable { case rectangle, circle }

    public var from, to: Int
    public var profile: Profile
    public var width: Double
    public var height, wall, rollDegrees: Double?
    public var startMiter, endMiter: Int?
    public var startGap, endGap: Double?
    /// For a butt joint give the adjoining axis and its full thickness in the plane of the joint.
    public var startButt, endButt: Int?
    public var startStock, endStock: Double?

    public init(from: Int = 1, to: Int = 2, profile: Profile = .rectangle, width: Double = 8,
                height: Double? = nil, wall: Double? = nil, rollDegrees: Double? = nil) {
        self.from = from; self.to = to
        self.profile = profile; self.width = width; self.height = height
        self.wall = wall; self.rollDegrees = rollDegrees
    }

    public var references: [Int] {
        [from,to,startMiter,endMiter,startButt,endButt].compactMap { $0 }
    }

    func validate() throws {
        guard references.allSatisfy({ (1...64).contains($0) }), from != to,
              abs(rollDegrees ?? 0) <= 360, profile == .rectangle || height == nil else {
            throw SketchError.invalid("Choose distinct endpoints, roll within ±360° and height only on rectangular stock.")
        }
        for (gap,miter,butt,stock) in [(startGap,startMiter,startButt,startStock),(endGap,endMiter,endButt,endStock)] {
            guard (0...100000).contains(gap ?? 0), (butt == nil) == (stock == nil),
                  miter == nil || butt == nil, (0.001...100000).contains(stock ?? 1) else {
                throw SketchError.invalid("Use a nonnegative gap and either a miter or a butt joint with stock thickness.")
            }
        }
        try profileDesign(up:[0,0,1]).validate(count:1)
    }

    fileprivate func profileDesign(up:Point) -> SpatialLoft {
        .init(profile:profile == .rectangle ? .rectangle : .circle,
              width:width,height:height ?? width,up:up,wall:wall ?? 0,ruled:true)
    }

    public struct End: Codable, Equatable, Sendable {
        public let centerMM, inwardNormal: Point
        public let angleDegrees, extensionMM: Double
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
        func end(_ center:Point, _ inward:Point, gap:Double?, miter:Int?, butt:Int?, stock:Double?) throws -> End {
            var normal = inward
            if let link = miter ?? butt {
                let other = points[link-1]-center
                guard simd_length(other) > 0.001 else { throw SketchError.invalid("Choose a neighboring joint station.") }
                let vector = simd_normalize(other)
                // Miter shares the plane between two rays. A butt cuts against
                // the near side of a through member with the given thickness.
                let n = inward - vector * (butt == nil ? 1 : simd_dot(vector,inward))
                guard simd_length(n) > 1e-6 else { throw SketchError.invalid("The adjacent axis overlaps this member.") }
                normal = simd_normalize(n)
            }
            let cosine = simd_dot(normal,inward)
            guard cosine > 0.01 else { throw SketchError.invalid("The cut plane is too close to parallel to the member.") }
            let shift = (gap ?? 0) + (stock ?? 0)/(2*cosine)
            let dx = simd_dot(x,normal), dy = simd_dot(y,normal)
            let span = profile == .circle ? hypot(dx,dy)*width : abs(dx)*width + abs(dy)*(height ?? width)
            return End(centerMM:center + shift*inward, inwardNormal:normal,
                       angleDegrees:acos(min(cosine,1))*180 / .pi, extensionMM:span/(2*cosine))
        }
        let first = try end(a,axis,gap:startGap,miter:startMiter,butt:startButt,stock:startStock)
        let last = try end(b,-axis,gap:endGap,miter:endMiter,butt:endButt,stock:endStock)
        let length = simd_dot(last.centerMM-first.centerMM,axis)
        let extra = first.extensionMM + last.extensionMM
        guard length-extra > 0.001 else {
            throw SketchError.invalid("End trims overlap. Reduce the stock, gap or angle, or move the stations farther apart.")
        }
        return Cut(start:first,end:last,widthAxis:x,lengthMM:length,blankMM:length+extra)
    }
}

extension GeometryService {
    func frameJob(_ member:FrameMember, on master:SpatialSketch, solvedPoints: [SpatialSketch.Point]? = nil, id:CADID, key:String) throws -> BodyJob? {
        let cut = try member.cut(on: try solvedPoints ?? master.solved())
        guard cut.start.extensionMM <= 1e-8, cut.end.extensionMM <= 1e-8 else { return nil }
        return try generatedJob(key:key,make:frameBlank(member,cut:cut,id:id))
    }

    private func frameBlank(_ member:FrameMember, cut:FrameMember.Cut, id:CADID) throws -> SolidBuilder {
        let axis = simd_normalize(cut.end.centerMM-cut.start.centerMM)
        func allowance(_ end:FrameMember.End) -> Double {
            end.extensionMM > 1e-8 ? end.extensionMM + 1 : 0
        }
        let path = SpatialSketch([.init(cut.start.centerMM-axis*allowance(cut.start)),
                                  .init(cut.end.centerMM+axis*allowance(cut.end))],smooth:false)
        return try loftBuilder(member.profileDesign(up:cut.widthAxis),paths:[path],id:id)
    }

    func frameMember(_ member:FrameMember, on master:SpatialSketch, id:CADID) async throws -> Solid {
        let cut = try member.cut(on:master.solved())
        var solid = try await runSolid(frameBlank(member,cut:cut,id:id))
        for end in [cut.start,cut.end] where end.extensionMM > 1e-8 {
            solid = try await split(solid, origin:end.centerMM, normal:end.inwardNormal, id:id).positive
        }
        return solid
    }
}
