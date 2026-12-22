import Foundation
import MacCadSketch
import simd

/// MOD-80/81. Looking down +Y, the XZ spindle face turns clockwise.
/// The fixed stylus reads the positive X ray through a polygonal rosette.
public struct RoseEngine: Codable, Equatable, Sendable {
    public struct Pattern: Codable, Equatable, Sendable {
        public var petals: Int
        public var gearing: Int
        public var lanes: Int
        public var diameter, amplitude, width, depth, spacing, meanRadius, camRadius, harmonic: Double

        public init(petals: Int, gearing: Int, lanes: Int, diameter: Double, amplitude: Double,
                    width: Double, depth: Double, spacing: Double, meanRadius: Double, camRadius: Double, harmonic: Double) {
            self.petals = petals
            self.gearing = gearing
            self.lanes = lanes
            self.diameter = diameter
            self.amplitude = amplitude
            self.width = width
            self.depth = depth
            self.spacing = spacing
            self.meanRadius = meanRadius
            self.camRadius = camRadius
            self.harmonic = harmonic
        }

        public func validate() throws {
            guard (3...24).contains(petals), (1...3).contains(gearing), petals % gearing == 0,
                  petals/gearing >= 3, (1...5).contains(lanes), (20...90).contains(diameter),
                  (0.1...6).contains(amplitude), (0.08...1.5).contains(width),
                  (0.02...1.5).contains(depth), (width+0.05...20).contains(spacing),
                  (18...60).contains(camRadius), abs(harmonic) <= 0.22,
                  meanRadius - amplitude - width/2 > 1.8,
                  meanRadius + amplitude + Double(lanes-1)*spacing + width/2 < diameter/2 - 0.25
            else { throw ModelInputError("Check dial margins, stroke, cutter pitch and the integral rosette ratio.") }
        }

        public var camSteps: Int { max(48, petals / max(1, gearing) * 12) }
        public var steps: Int { camSteps * gearing }
        public func radius(at index: Int) -> Double {
            let phase = 2 * Double.pi * Double(index * (petals/gearing)) / Double(camSteps)
            return camRadius + amplitude * (cos(phase) + harmonic * (cos(2*phase)-1))
        }
        public func point(_ i: Int, radius r: Double, divisions: Int) -> SIMD2<Double> {
            let a = 2 * Double.pi * Double(i % divisions) / Double(divisions)
            return [r*cos(a),r*sin(a)]
        }
        public var rim: [SIMD2<Double>] {
            (0..<camSteps).map { point($0,radius:radius(at:$0),divisions:camSteps) }
        }
        public func travel(_ degrees: Double) -> Double {
            guard degrees.isFinite else { return 0 }
            let phase = degrees.truncatingRemainder(dividingBy: 360) * Double(gearing)
            let a = (phase.truncatingRemainder(dividingBy:360) + 360).truncatingRemainder(dividingBy:360)
            let i = min(camSteps - 1, Int(a * Double(camSteps) / 360))
            let p = point(i,radius:radius(at:i),divisions:camSteps)
            let q = point(i+1,radius:radius(at:i+1),divisions:camSteps)
            let u = WritingBank.radial(0,a)
            return radius(at:0) - (p.x*q.y-p.y*q.x)/(u.x*(q.y-p.y)-u.y*(q.x-p.x))
        }
        public func home(_ lane: Int) -> Double { meanRadius + amplitude + spacing*Double(lane) }
        public func path(_ lane: Int, side: Double = 0) -> [SIMD2<Double>] {
            (0..<steps).map { i in
                let r = home(lane) - (radius(at:0)-radius(at:i % camSteps)) + side * width/2
                return point(i,radius:r,divisions:steps)
            }
        }

        /// Project a fractional turn onto a straight facet. Adjacent rails can
        /// have different radii but must stop on the same radial plane.
        public func fraction(_ t: Double, from a: Double, to b: Double) -> Double {
            if t <= 0 || t >= 1 { return t }
            let arc = 2 * Double.pi / Double(steps)
            let u = a * sin(t * arc)
            return u / (u + b * sin((1-t) * arc))
        }

        /// Exact polygon area removed by the faceted radial cutter model.
        public func removedVolume(through degrees: Double) -> Double {
            let until = min(360,abs(degrees)) * Double(steps)/360
            let n = Int(until)
            var total = 0.0
            for lane in 0..<lanes {
                for side in [-1.0,1] {
                    let v = path(lane,side:side)
                    for i in 0..<min(steps,n+1) {
                        let j = degrees < 0 ? steps-i : i
                        let p = v[j % steps], q = v[(j + (degrees < 0 ? -1 : 1)) % steps]
                        let t = min(1,until-Double(i))
                        let f = t == 1 ? 1 : fraction(t,from:simd_length(p),to:simd_length(q))
                        total += side * abs(p.x*q.y-p.y*q.x) * f
                    }
                }
            }
            return total * depth/2
        }
    }
    public let pattern: Pattern
    public let dial, cam: CADID
    public init(pattern: Pattern, dial: CADID, cam: CADID) {
        self.pattern = pattern
        self.dial = dial
        self.cam = cam
    }
    public func travel(_ degrees: Double) -> Double { pattern.travel(degrees) }
    func validate(_ rig: CompoundMotion) throws {
        try pattern.validate()
        let j = rig.joints
        guard rig.machine == nil, rig.writingBank == nil, j.count >= 4, dial != cam,
              j[0].parent == nil, !j[0].linear, j[0].axis == [0,1,0], j[0].ratios == [1,0,0],
              j[1].ratios == .zero,
              j[1].linear, j[1].axis == [1,0,0], j[1].parent == nil,
              j[2].bodies.contains(dial), j[3].bodies.contains(cam),
              j[2].ratios == [1,0,0], j[3].ratios == [Double(pattern.gearing),0,0],
              j[2...3].allSatisfy({ !$0.linear && $0.parent == 1 && $0.axis == [0,1,0] && $0.pivot == [0,0,100] }),
              j.prefix(4).allSatisfy({ $0.track == nil && $0.swing == nil && $0.indicator == nil && $0.pickup == nil && $0.stepDegrees == nil })
        else { throw ModelInputError("Restore the rosette, guided headstock and dial drive before running this machine.") }
    }
}

extension RoseEngine {
    /// MOD-81. Sweep concentric cutting tips across the spindle face one sector at a time.
    /// The last frame returns the exact model. A reverse turn removes sectors in reverse order.
    public func displaying(_ bodies: [EvaluatedBody], through degrees: Double) -> [EvaluatedBody] {
        guard degrees.isFinite, abs(degrees)<360, let i=bodies.firstIndex(where:{$0.id==dial}),
              (try? pattern.validate()) != nil else { return bodies }
        let b=bodies[i], box=b.scene.properties, r=pattern.diameter/2
        guard simd_distance(box.minimum,[-r,-56,100-r]) < 0.002,
              simd_distance(box.maximum,[r,-53,100+r]) < 0.002 else { return bodies }
        var result=bodies
        let scene=b.scene.replacingDisplayMesh(with:stockMesh(through:degrees))
        result[i] = EvaluatedBody(version:b.version,scene:scene,rgba:b.rgba)
        return result
    }

    private func stockMesh(through degrees:Double) -> DisplayMesh {
        typealias V = SIMD3<Double>
        var vertices=[DisplayMesh.Vertex](), triangles=[UInt32](), edges=[DisplayMesh.Edge](), wire=[V]()
        func quad(_ a:V, _ b:V, _ c:V, _ d:V) {
            let cross = simd_cross(b-a,c-a)
            guard simd_length_squared(cross)>1e-22 else { return }
            let n=SIMD3<Float>(simd_normalize(cross))
            let i=UInt32(vertices.count)
            for p in [a,b,c,d] { vertices.append(.init(position:p,normal:n)) }
            triangles += [i,i+1,i+2,i,i+2,i+3]
        }
        func line(_ a:V, _ b:V) {
            let start=wire.count
            wire.append(a); wire.append(b)
            edges.append(.init(key:UInt32(edges.count+1),points:start..<start+2,role:.feature,
                               displayIndices:0..<0,isStraight:true,isCircular:false,isSpline:false))
        }
        let p=pattern, count=p.steps, limit=abs(degrees)*Double(count)/360
        let radii=(0..<count).map { i in p.home(0) - (p.radius(at:0)-p.radius(at:i % p.camSteps)) }
        let ray=(0..<count).map { i -> V in
            let a=Double(i)*2*Double.pi/Double(count)
            return [cos(a),0,sin(a)]
        }
        let back=V(0,3,0), plunge=V(0,p.depth,0)
        for i in 0..<count {
            let j=(i+1)%count
            let left=ray[i], right=ray[j]
            let lo=left*1.5, hi=right*1.5, a=left*(p.diameter/2), b=right*(p.diameter/2)
            quad(lo+back,hi+back,b+back,a+back)
            quad(a,a+back,b+back,b)
            quad(hi,hi+back,lo+back,lo)
            line(lo,hi); line(a,b)
            let step=degrees<0 ? count-1-i:i
            let fraction=min(1,max(0,limit-Double(step)))
            if fraction==0 { quad(lo,a,b,hi); continue }
            let u=degrees<0 ? 1-fraction:0, v=degrees<0 ? 1:fraction
            func between(_ x:V,_ y:V,_ t:Double) -> V {
                if t == 0 { return x }
                if t == 1 { return y }
                return x+(y-x)*p.fraction(t,from:simd_length(x),to:simd_length(y))
            }
            var l=between(lo,hi,u), h=between(lo,hi,v)
            let endL=between(a,b,u), endH=between(a,b,v)
            if u>0 { quad(lo,a,endL,l) }
            if v<1 { quad(h,endH,b,hi) }
            for k in 0..<p.lanes {
                let delta=Double(k)*p.spacing-p.width/2
                let x=left*(radii[i]+delta), y=right*(radii[j]+delta)
                let z=x+left*p.width, w=y+right*p.width
                let x0=between(x,y,u), x1=between(x,y,v), y0=between(z,w,u), y1=between(z,w,v)
                quad(l,x0,x1,h)
                quad(x0,x0+plunge,x1+plunge,x1)
                quad(x0+plunge,y0+plunge,y1+plunge,x1+plunge)
                quad(y1,y1+plunge,y0+plunge,y0)
                if (degrees>=0 && step==0) || (degrees<0 && limit<=Double(step+1)) {
                    quad(y0,y0+plunge,x0+plunge,x0)
                }
                if (degrees<0 && step==0) || (degrees>=0 && limit<=Double(step+1)) {
                    quad(x1,x1+plunge,y1+plunge,y1)
                }
                line(x0,x1); line(y0,y1)
                l=y0; h=y1
            }
            quad(l,endL,endH,h)
        }
        return DisplayMesh(stock:vertices,indices:triangles,edges:edges,wire:wire)
    }
}
