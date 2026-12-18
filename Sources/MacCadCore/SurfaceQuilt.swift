import Foundation
import MacCadSketch
import simd

extension SurfaceDesign {
    public struct RimMatch: Codable, Equatable, Sendable {
        public var featureID: CADID
        public var edge, sourceEdge: Edge
        public var continuity: Continuity
        public var reverse: Bool?
        public init(featureID: CADID, edge: Edge, sourceEdge: Edge, continuity: Continuity, reverse: Bool = false) {
            self.featureID = featureID
            self.edge = edge
            self.sourceEdge = sourceEdge
            self.continuity = continuity
            self.reverse = reverse
        }
    }
    public var surfaceSources: [CADID] {
        if let sew { return sew }
        return [match?.featureID, trimSource].compactMap { $0 }
    }
}

extension SurfaceDesign {
    /// Interpolating tensor Hermite net. Each interior station lies halfway
    /// between the two adjacent controls of a double cubic knot.
    public static func network(_ grid: [[SIMD3<Double>]], depth: Double = 0) throws -> Self {
        typealias P = SIMD3<Double>
        guard (2...16).contains(grid.count), let n = grid.first?.count,
              (2...16).contains(n), grid.allSatisfy({ $0.count == n }) else {
            throw SketchError.invalid("Supply 2–16 equal-length sections of 2–16 XYZ stations each.")
        }
        func curve(_ points: [P]) -> [P] {
            let end = points.count - 1
            var controls = [points[0],points[0] + (points[1]-points[0])/3]
            for i in 1..<end {
                let offset = (points[i+1]-points[i-1])/6
                controls += [points[i]-offset,points[i]+offset]
            }
            return controls + [points[end] - (points[end]-points[end-1])/3, points[end]]
        }
        func knots(_ count: Int) -> [Double] {
            var values = Array(repeating: 0.0, count: 4)
            for i in 1..<(count-1) {
                let t = Double(i)/Double(count-1)
                values += [t,t]
            }
            return values + [1,1,1,1]
        }
        let sections = grid.map(curve)
        let cross = (0..<(2*n)).map { j in curve(sections.map { $0[j] }) }
        let poles = (0..<(2*grid.count)).flatMap { i in cross.map { $0[i] } }
        let panel = Self(cage: .init(degreeU: 3, degreeV: 3, columns: 2*grid.count, poles: poles,
                                     knotsU: knots(grid.count), knotsV: knots(n)), depth: depth)
        try panel.validate()
        return panel
    }

    /// Coons interpolation in 3D. Opposing Bézier rims run in like directions.
    public static func boundary(_ edges: [[SIMD3<Double>]], depth: Double = 0) throws -> Self {
        guard edges.count == 4, edges.allSatisfy({ (2...8).contains($0.count) }),
              edges[0].count == edges[1].count, edges[2].count == edges[3].count else {
            throw SketchError.invalid("Supply U start, U end, V start and V end as four Bézier rims with 2–8 controls. Opposite counts must match.")
        }
        let a=edges[0], b=edges[1], c=edges[2], d=edges[3]
        let m=c.count-1, n=a.count-1
        guard simd_distance(a[0],c[0]) < 1e-7, simd_distance(a[n],d[0]) < 1e-7,
              simd_distance(b[0],c[m]) < 1e-7, simd_distance(b[n],d[m]) < 1e-7 else {
            throw SketchError.invalid("The boundary is open. Align each pair of corners and keep opposite curves parallel in parameter direction.")
        }
        var points = [SIMD3<Double>]()
        for i in 0...m {
            let u = Double(i)/Double(m)
            let low = c[i] - (c[0]*(1-u) + c[m]*u)
            let high = d[i] - (d[0]*(1-u) + d[m]*u)
            for j in 0...n {
                let v = Double(j)/Double(n)
                let ruled = a[j]*(1-u) + b[j]*u
                points.append(ruled + low*(1-v) + high*v)
            }
        }
        let panel = Self(cage:.init(degreeU:m,degreeV:n,columns:m+1,poles:points),depth:depth)
        try panel.validate()
        return panel
    }

    public func smoothed(strength: Double) throws -> Self {
        try validate()
        guard var net=cage, sew == nil, (0...1).contains(strength), net.rows > 2, net.columns > 2 else {
            throw SketchError.invalid("Smooth needs interior controls and strength from 0 to 1.")
        }
        let p=net.poles, n=net.rows
        for i in 1..<(net.columns-1) {
            for j in 1..<(n-1) {
                let k=i*n+j
                let mean=(p[k-n]+p[k+n]+p[k-1]+p[k+1])/4
                net.poles[k] += (mean-p[k])*strength
            }
        }
        var result=self
        result.cage=net
        return result
    }

    public func resolvingSurfaces(_ lookup: (CADID) throws -> Self) throws -> Self {
        try validate()
        var resolved = self
        if let match { resolved = try matched(to:lookup(match.featureID), by:match) }
        if let id=trimSource,let region {
            let cutter=try lookup(id)
            guard cutter.sew == nil else { throw SketchError.invalid("Choose an upstream sheet or wall to trim against.") }
            resolved = try resolved.trimmed(by:cutter,keepUV:region.keepUV)
        }
        return resolved
    }

    /// Set clamped boundary jets in homogeneous coordinates. With inward
    /// normals to the parameter domains, first derivatives must be opposite,
    /// second derivatives equal. Non-uniform cross-rim spans are significant.
    public func matched(to source: Self, by rule: RimMatch) throws -> Self {
        try validate()
        try source.validate()
        guard var target=cage, let master=source.cage, sew == nil, source.sew == nil,
              [self,source].allSatisfy({$0.trimU == [0,1] && $0.trimV == [0,1] && $0.region == nil}) else {
            throw SketchError.invalid("Match full untrimmed NURBS rims.")
        }
        struct Rim {
            let u,start:Bool
            let net:Cage
            init(_ net:Cage,_ edge:Edge) {
                self.net=net
                u = edge == .uStart || edge == .uEnd
                start = edge == .uStart || edge == .vStart
            }
            var count:Int { u ? net.rows:net.columns }
            var degree:Int {u ? net.degreeU:net.degreeV}
            func index(_ i:Int,_ row:Int) -> Int {
                let j = start ? row : (u ? net.columns:net.rows)-1-row
                return u ? j*net.rows+i : i*net.rows+j
            }
            func pole(_ i:Int,_ row:Int) -> SIMD4<Double> {
                let k=index(i,row)
                return SIMD4(net.poles[k],1)*(net.weights?[k] ?? 1)
            }
            func span(_ j:Int) -> Double {
                let knots=net.knots(alongU:u)
                return start ? knots[degree+j] : 1-knots[knots.count-degree-j-1]
            }
        }
        let a=Rim(master,rule.sourceEdge), b=Rim(target,rule.edge)
        let order=rule.continuity == .G0 ? 0 : rule.continuity == .G1 ? 1 : 2
        let reverse=rule.reverse ?? false
        var ka=master.knots(alongU:!a.u)
        if reverse { ka=ka.reversed().map {1-$0} }
        let kb=target.knots(alongU:!b.u)
        guard a.count == b.count,ka.count == kb.count,
              zip(ka,kb).allSatisfy({abs($0-$1)<1e-10}), min(a.degree,b.degree)>=order else {
            throw SketchError.invalid("Align rim degree, knot vector and pole count. Choose sufficient cross-rim degree for the requested continuity.")
        }
        var weights=target.weights ?? Array(repeating:1,count:target.poles.count)
        for i in 0..<b.count {
            let k=reverse ? b.count-1-i:i
            let p=a.pole(k,0)
            var jets=[p]
            if order>=1 {
                let da=(a.pole(k,1)-p)*(Double(a.degree)/a.span(1))
                let q=p-da*(b.span(1)/Double(b.degree))
                jets.append(q)
                if order>=2 {
                    let da2=(a.pole(k,2)-a.pole(k,1))*(Double(a.degree)/a.span(2))
                    let second=(da2-da)*(Double(a.degree-1)/a.span(1))
                    let db2=second*(b.span(1)/Double(b.degree-1))-da
                    jets.append(q+db2*(b.span(2)/Double(b.degree)))
                }
            }
            for (j,value) in jets.enumerated() {
                guard (0.0001...10000).contains(value.w) else {
                    throw SketchError.invalid("Matching would reverse a rational weight. Reduce the source weight gradient.")
                }
                let key=b.index(i,j)
                target.poles[key]=SIMD3(value.x,value.y,value.z)/value.w
                weights[key]=value.w
            }
        }
        target.weights = weights.allSatisfy({$0==1}) ? nil:weights
        var out=self
        out.cage=target
        out.match=rule
        try out.validate()
        return out
    }

    public struct SeamReport: Encodable, Sendable {
        public var gapMM=0.0, normalTurnDegrees=0.0, curvatureJumpPerMM=0.0
        public var worstGapAt=0.0
    }

    public func seamReport(to source:Self, by rule:RimMatch) throws -> SeamReport {
        func sample(_ p:Self, _ edge:Edge,_ t:Double) throws -> Probe {
            switch edge {
            case .uStart: return try p.probe(atU:0,atV:t)
            case .uEnd: return try p.probe(atU:1,atV:t)
            case .vStart: return try p.probe(atU:t,atV:0)
            case .vEnd: return try p.probe(atU:t,atV:1)
            }
        }
        var report=SeamReport()
        for i in 0...32 {
            let t=Double(i)/32
            let a=try sample(self,rule.edge,t)
            let b=try sample(source,rule.sourceEdge,rule.reverse == true ? 1-t:t)
            let gap=simd_distance(a.positionMM,b.positionMM)
            if gap>report.gapMM { report.gapMM=gap;report.worstGapAt=t }
            let dot=simd_dot(a.normal,b.normal)
            report.normalTurnDegrees=max(report.normalTurnDegrees,acos(min(1,abs(dot)))*180/Double.pi)
            let lo=dot<0 ? -b.maximumCurvaturePerMM:b.minimumCurvaturePerMM
            let hi=dot<0 ? -b.minimumCurvaturePerMM:b.maximumCurvaturePerMM
            report.curvatureJumpPerMM=max(report.curvatureJumpPerMM,abs(a.minimumCurvaturePerMM-lo),abs(a.maximumCurvaturePerMM-hi))
        }
        return report
    }
}

extension SurfaceDesign {
    public func sewing(_ ids:[CADID]) throws -> Self {
        guard let cage,depth==0,sew==nil else { throw SketchError.invalid("Select zero-thickness NURBS sheets.") }
        var output=Self(cage:cage,depth:0)
        output.sew=ids
        try output.validate()
        return output
    }
}
