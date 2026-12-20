import Foundation
import MacCadSketch
import simd

/// A plate on the inside of two directed, coplanar support lines. The
/// virtual corner and two points on the supports belong to a single skeleton.
public struct FrameGusset: Codable, Equatable, Sendable {
    public var corner, armA, armB: Int
    public var legA, legB, thickness: Double
    public var insetA, insetB, offset, relief, tipClip, holeDiameter: Double

    public init(corner: Int = 1, armA: Int = 2, armB: Int = 3,
                legA: Double = 60, legB: Double = 60, thickness: Double = 5,
                insetA: Double = 0, insetB: Double = 0, offset: Double = 0,
                relief: Double = 0, tipClip: Double = 0, holeDiameter: Double = 0) {
        self.corner = corner; self.armA = armA; self.armB = armB
        self.legA = legA; self.legB = legB; self.thickness = thickness
        self.insetA = insetA; self.insetB = insetB; self.offset = offset
        self.relief = relief; self.tipClip = tipClip; self.holeDiameter = holeDiameter
    }

    public var references: [Int] { [corner, armA, armB] }

    func validate() throws {
        guard Set(references).count == 3, references.allSatisfy({ (1...64).contains($0) }) else {
            throw SketchError.invalid("Select three distinct stations for the corner and its two arms.")
        }
        guard [legA,legB,thickness].allSatisfy({ (0.01...50_000).contains($0) }),
              abs(offset) <= 100_000, [insetA,insetB,relief,tipClip,holeDiameter].allSatisfy({ (0...50_000).contains($0) }) else {
            throw SketchError.invalid("Use positive legs and thickness, nonnegative insets, clips and hole size, and a finite offset.")
        }
        guard min(legA,legB) > relief + tipClip + 0.001 else {
            throw SketchError.invalid("Reduce the root relief or tip clips to leave a straight edge on each leg.")
        }
    }

    public struct Layout: Encodable, Sendable {
        public let origin, xAxis, yAxis, normal: SIMD3<Double>
        public let polygon: [Point2]
        public let holeCenter: Point2?
        public let holeDiameter, angleDegrees, areaMM2, volumeMM3: Double
        public let edgeClearanceMM: Double?

        public func point(_ p: Point2) -> SIMD3<Double> { origin + xAxis*p.x + yAxis*p.y }

        public func dxf() throws -> Data {
            var curves = polygon.indices.map { Curve.line(polygon[$0],polygon[($0+1)%polygon.count]) }
            if let holeCenter { curves.append(.circle(center:holeCenter,radius:holeDiameter/2)) }
            return try SketchDXF.encode(curves,unit:.mm,layers:Array(repeating:.cut,count:curves.count))
        }
    }

    public func layout(on points: [SIMD3<Double>]) throws -> Layout {
        try validate()
        guard references.allSatisfy({ $0 <= points.count && simd_length(points[$0-1]) < 1e6 }) else {
            throw SketchError.invalid("A gusset references a missing or invalid station.")
        }
        let vertex = points[corner-1], a = points[armA-1]-vertex, b = points[armB-1]-vertex
        guard min(simd_length(a),simd_length(b)) > 0.001 else { throw SketchError.invalid("A gusset arm collapsed.") }
        let x = simd_normalize(a), z = simd_normalize(simd_cross(x,simd_normalize(b)))
        let y = simd_cross(z,x)
        let cosine = simd_dot(x,simd_normalize(b)), sine = simd_dot(y,simd_normalize(b))
        guard sine > 0.01 else { throw SketchError.invalid("The gusset needs two nonparallel arms.") }
        // Locally the inner lines are y = insetA and x sin θ − y cos θ = insetB.
        let origin = vertex + x*((insetB + insetA*cosine)/sine) + y*insetA + z*offset
        let u = Point2(1,0), v = Point2(cosine,sine)
        let p = u*legA, q = v*legB, diagonal = simd_distance(p,q)
        guard diagonal > 2*tipClip + 0.001 else { throw SketchError.invalid("Tip clips meet along the diagonal.") }
        let along = (q-p)/diagonal
        var outline: [Point2] = [u*relief]
        if tipClip > 0 {
            outline += [p-u*tipClip,p+along*tipClip,q-along*tipClip,q-v*tipClip]
        } else { outline += [p,q] }
        if relief > 0 { outline.append(v*relief) }
        // The opening stays at the incenter of the original triangle. Check
        // every trimmed edge, including the root and both free tips.
        let center = (p*legB + q*legA)/(legA + legB + diagonal)
        var clearance = Double.infinity
        for i in outline.indices {
            let d = outline[(i+1)%outline.count] - outline[i], r = center - outline[i]
            guard simd_length(d) > 0.001 else { throw SketchError.invalid("A clipped edge is too short.") }
            clearance = min(clearance,(d.x*r.y-d.y*r.x)/simd_length(d) - holeDiameter/2)
        }
        guard holeDiameter == 0 || (holeDiameter > 0.001 && clearance > 0.001) else {
            throw SketchError.invalid("The opening is too small or reaches a plate edge. Check the clips and diameter.")
        }
        let area = abs(try Curve.checkedPolygonArea(outline)) - .pi*holeDiameter*holeDiameter/4
        return Layout(origin:origin,xAxis:x,yAxis:y,normal:z,polygon:outline,holeCenter:holeDiameter > 0 ? center : nil,
                      holeDiameter:holeDiameter,angleDegrees:atan2(sine,cosine)*180 / .pi,
                      areaMM2:area,volumeMM3:area*thickness,edgeClearanceMM:holeDiameter > 0 ? clearance : nil)
    }
}

extension GeometryService {
    func gussetPlate(_ plate: FrameGusset, on points: [SIMD3<Double>], id: CADID) async throws -> Solid {
        let layout = try plate.layout(on:points)
        let half = layout.normal * (plate.thickness/2)
        let path = SpatialSketch([.init(layout.origin-half),.init(layout.origin+half)],smooth:false)
        let design = SpatialLoft(profile:.polygon, width:plate.legA, height:plate.legB, up:layout.xAxis,
                                 polygon:layout.polygon, ruled:true)
        let solid = try await spatialLoft(design,paths:[path],id:id)
        guard let center = layout.holeCenter else { return solid }
        let frame = SketchFrame(origin:layout.point(center)+half+layout.normal,xDirection:layout.xAxis,yDirection:layout.yAxis)
        let tool = try await saddleTool(frame:frame,diameter:plate.holeDiameter,length:plate.thickness+2,
                                        seed:id.description + "/gusset/opening")
        return try await cut(solid,with:[tool])
    }
}
