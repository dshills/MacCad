import Foundation
import Accelerate
import MacCadCore
import MacCadSketch
import simd

/// MOD-169. A caliper span sets a uniform scale. A third landmark also
/// establishes the contact plane. Keep the original face winding.
extension ScanStudio {
    struct Field: Equatable, Sendable {
        var spanMM = 0.0, widthMM = 0.0, heightMM = 0.0, cornerMM = 0.0
        var profile = ""
        var designedMM = SIMD2<Double>.zero, actualMM = SIMD2<Double>.zero
        var kitCorrectionMM = SIMD2<Double>.zero
        var picks: [Int] = []
        var masking = true
    }

    func calibrated(_ scan: ScanObservation) throws -> ScanObservation {
        let picks = field.picks
        guard [0,2,3].contains(picks.count), picks.allSatisfy({ scan.points.indices.contains($0) }),
              (0.001...1e7).contains(field.spanMM) else {
            throw MCPFailure("Enter a known span in mm. Use a full axis or select two points and an optional third on the plane.")
        }
        let p = picks.map { scan.points[$0] }
        let span = p.isEmpty ? scan.maximum[axis.index] - scan.minimum[axis.index] : simd_distance(p[1],p[0])
        guard span > 1e-8 else { throw MCPFailure("Choose two distinct points or a longer axis.") }
        let factor = field.spanMM / span
        var transform = matrix_identity_double3x3
        if p.count == 3 {
            let x = normalize(p[1]-p[0]), normal = cross(x,p[2]-p[0])
            guard length(normal) > max(1e-8,length(p[2]-p[0]) * 0.01) else {
                throw MCPFailure("Pick the third point away from the reference line.")
            }
            let z = normalize(normal)
            transform = simd_double3x3(rows:[x,cross(z,x),z])
        }
        let origin = p.count == 3 ? p[0] : .zero
        return try ScanObservation(name:scan.name,points:scan.points.map { (transform * ($0-origin)) * factor },triangles:scan.triangles)
    }

    struct Reading: Codable, Sendable {
        let axis: String
        let observedMM, endSpreadMM: Double
        let measuredMM: Double?
        let question: String
    }

    struct FitPlan: Codable, Sendable {
        let centerMM: Point
        let readings: [Reading]
        let envelopeMM, openingMM, correctionMM: SIMD2<Double>
        let appliedCorrectionMM: SIMD2<Double>
        let profile: String
        let coupons: Int
        let measuredGapMM: SIMD2<Double>?
        let verdict: String
        let samples: Int
        let clearance: Clearance
    }

    /// The scan and current crop determine the expensive statistics. Opening
    /// dimensions, compensation and radius only change the clearance query.
    struct RimSection: Sendable {
        let low, high: Point?
        let depth: Double
        let center: Point
        let size, spread: SIMD2<Double>
        let samples, bandSamples: Int
        let observedDepthMM, sampledDepthMM: Double
        let frontier: [Point]

        func matches(_ request: ScanStudio) -> Bool {
            low == request.regionMinMM && high == request.regionMaxMM && depth == request.depthMM
        }

        init(_ scan: ScanObservation, request: ScanStudio) throws {
            let lo = request.regionMinMM ?? scan.minimum, hi = request.regionMaxMM ?? scan.maximum
            guard all(lo .<= hi), (0.05...10000).contains(request.depthMM) else {
                throw MCPFailure("Check the region limits and seating depth.")
            }
            low = request.regionMinMM; high = request.regionMaxMM; depth = request.depthMM
            let n = scan.points.count
            var xs = [Double](), ys = [Double](), order = [vDSP_Length]()
            xs.reserveCapacity(n); ys.reserveCapacity(n); order.reserveCapacity(n)
            var top = -Double.infinity, bottom = Double.infinity
            for i in scan.points.indices {
                let p = scan.points[i]
                if i & 16383 == 0 { try Task.checkCancellation() }
                xs.append(p.x)
                if p.x < lo.x || p.x > hi.x || p.y < lo.y || p.y > hi.y || p.z < lo.z || p.z > hi.z { continue }
                order.append(vDSP_Length(i)); ys.append(p.y)
                top = max(top,p.z); bottom = min(bottom,p.z)
            }
            let count = order.count
            guard count >= 4 else { throw MCPFailure("Include the outside rim in the region.") }
            samples = count
            observedDepthMM = top-bottom
            let trim = max(1,count/50), last = count-1
            vDSP_vsortiD(xs,&order,nil,vDSP_Length(count),1)
            try Task.checkCancellation()
            vDSP_vsortD(&ys,vDSP_Length(count),1)
            func x(_ i: Int) -> Double { xs[Int(order[i])] }
            size = [x(last)-x(0),ys[last]-ys[0]]
            spread = [(x(trim)-x(0))+(x(last)-x(last-trim)),(ys[trim]-ys[0])+(ys[last]-ys[last-trim])]
            let cx = (x(0)+x(last))/2, cy = (ys[0]+ys[last])/2
            center = [cx,cy,top]

            // Visit both ends of the sorted X list from the outside in.
            // Clearance to any centered rounded rectangle decreases with
            // both |x| and |y|. A point dominated on both axes cannot bind.
            var first = 0, end = last, highY = -1.0, band = 0, boundary = [Point]()
            let base = top-request.depthMM
            var deepest = top
            while first <= end {
                if (end-first) & 16383 == 0 { try Task.checkCancellation() }
                let left = abs(x(first)-cx) >= abs(x(end)-cx)
                let index = Int(order[left ? first : end])
                if left { first += 1 } else { end -= 1 }
                let p = scan.points[index]
                guard p.z >= base else { continue }
                band += 1
                deepest = min(deepest,p.z)
                let y = abs(p.y-cy)
                if y > highY { boundary.append(p); highY = y }
            }
            frontier = boundary; bandSamples = band
            sampledDepthMM = top-deepest
        }
    }

    struct Clearance: Codable, Sendable {
        let minimumMM: Double
        let pointMM, wallPointMM: Point
        let maxRadiusForGapMM: Double?
        let radiusMM, depthMM, observedDepthMM, sampledDepthMM: Double
        let samples: Int
        let condition: String
        let advice: String

        init(section: RimSection, opening: SIMD2<Double>, radius: Double, gap: Double, uncertainty: Double) throws {
            guard radius >= 0, radius < opening.min()/2 else {
                throw MCPFailure("Use an inside radius smaller than half the shorter opening.")
            }
            var minimum = Double.infinity, point = section.center
            var limit = opening.min()/2
            var processed = 0
            for p in section.frontier {
                processed += 1
                if processed & 16383 == 0 { try Task.checkCancellation() }
                // Distances to the straight edges, then to the quarter circle.
                let x = opening.x/2-abs(p.x-section.center.x)
                let y = opening.y/2-abs(p.y-section.center.y)
                let distance = x < radius && y < radius ? radius-hypot(radius-x,radius-y) : min(x,y)
                if distance < minimum { minimum = distance; point = p }
                // Inset the opening by the desired gap. Solve for the largest
                // radius tangent to this sample, including straight-edge cases.
                let a = x-gap, b = y-gap
                if min(a,b) < -1e-9 { limit = -1 }
                else { limit = min(limit,gap+max(0,a)+max(0,b)+sqrt(2*max(0,a)*max(0,b))) }
            }
            minimumMM = minimum
            pointMM = point
            // Project onto the straight edge or quarter arc at the sample's Z.
            let q = SIMD2(point.x-section.center.x,point.y-section.center.y)
            let core = opening/2 - radius
            let delta = q - simd_clamp(q,-core,core)
            let normal: SIMD2<Double>
            if delta != .zero {
                normal = delta / hypot(delta.x,delta.y)
            } else if core.x-abs(q.x) <= core.y-abs(q.y) {
                normal = [q.x < 0 ? -1 : 1,0]
            } else {
                normal = [0,q.y < 0 ? -1 : 1]
            }
            wallPointMM = point + minimum * Point(normal.x,normal.y,0)
            radiusMM = radius; depthMM = section.depth
            samples = section.bandSamples; observedDepthMM = section.observedDepthMM
            sampledDepthMM = section.sampledDepthMM
            // Round down so the suggested value still preserves the requested gap.
            let safe = min(limit,opening.min()/2-0.001)
            maxRadiusForGapMM = safe >= 0 ? floor(safe*1000+1e-8)/1000 : nil
            if minimum < -uncertainty { condition = "interference" }
            else if minimum <= uncertainty { condition = "uncertain" }
            else if minimum+1e-9 < gap { condition = "tight" }
            else if observedDepthMM+1e-9 < depthMM { condition = "uncertain" }
            else { condition = "clear" }
            if let r = maxRadiusForGapMM, radius > r && minimum+1e-9 < gap {
                advice = String(format:"Reduce the inside radius to %.3f mm or less to keep the requested gap.",r)
            } else if maxRadiusForGapMM == nil {
                advice = "Check the outside dimensions and crop. Even square corners lose clearance."
            } else if minimum <= uncertainty {
                advice = "The gap is within measurement uncertainty. Check the marked location."
            } else if observedDepthMM+1e-9 < depthMM {
                advice = "The scan is shallower than the seating depth. Measure farther down the part."
            } else {
                advice = "Check the corners with a gauge before making the cap."
            }
        }
    }

    func fitPlan(_ scan: ScanObservation, study: ScanStudy) throws -> FitPlan {
        try fitPlan(RimSection(scan,request:self),study:study)
    }

    func fitPlan(_ section: RimSection, study: ScanStudy) throws -> FitPlan {
        let measured = SIMD2(field.widthMM,field.heightMM)
        var readings = [Reading](), envelope = section.size
        for i in 0...1 {
            let spread = section.spread[i]
            let manual = measured[i] > 0
            guard (0...10000).contains(measured[i]) else { throw MCPFailure("Check the caliper dimensions.") }
            if manual { envelope[i] = measured[i] }
            let label = i == 0 ? "width" : "height"
            let question = manual ? "Verify the \(label) at the other end of the seating band." :
                spread > clearanceMM ? "Check the \(label) first. Sparse edge points could change the fit." :
                "Measure the widest \(label) across the seating band."
            readings.append(.init(axis:i == 0 ? "X" : "Y",observedMM:section.size[i],endSpreadMM:spread,
                                  measuredMM:manual ? measured[i] : nil,question:question))
        }
        readings.sort { a,b in
            if (a.measuredMM == nil) != (b.measuredMM == nil) { return a.measuredMM == nil }
            if a.endSpreadMM != b.endSpreadMM { return a.endSpreadMM > b.endSpreadMM }
            return a.observedMM > b.observedMM
        }
        let profile = field.profile.trimmingCharacters(in:.whitespacesAndNewlines)
        let trials = (study.coupons ?? []).filter { $0.profile == profile }
        func median(_ i: Int) -> Double {
            let errors = trials.map { $0.designedMM[i] - $0.actualMM[i] }.sorted()
            let n = errors.count
            return n == 0 ? 0 : (errors[(n-1)/2] + errors[n/2])/2
        }
        guard !useCorrection || !trials.isEmpty else { throw MCPFailure("Record a coupon for this process before compensating.") }
        let bias = SIMD2(median(0),median(1))
        // A process correction replaces the recipe correction. Never stack them.
        let correction = useCorrection ? bias : field.kitCorrectionMM
        let opening = envelope + 2*clearanceMM + correction
        guard (0...100).contains(clearanceMM), (0...100).contains(uncertaintyMM), (0...100).contains(toleranceMM),
              envelope.min() > 0, opening.min() >= 0.05, opening.max() <= 10000 else {
            throw MCPFailure("Check the opening dimensions, clearance and tolerance.")
        }
        let gap = trials.last.map { ($0.actualMM-envelope)/2 }
        var verdict = "Measure a coupon"
        if let gap {
            let error = abs(gap-clearanceMM)
            if gap.min() + uncertaintyMM < 0 { verdict = "Interference" }
            else if measured.min() <= 0 { verdict = "Confirm both outside dimensions" }
            else if error.max()+uncertaintyMM <= toleranceMM && gap.min() >= uncertaintyMM { verdict = "Within gap tolerance" }
            else if error.max()-uncertaintyMM > toleranceMM { verdict = "Outside gap tolerance" }
            else { verdict = "Uncertain · measure again" }
        }
        return .init(centerMM:section.center,readings:readings,envelopeMM:envelope,openingMM:opening,correctionMM:bias,
                     appliedCorrectionMM:correction,
                     profile:profile,coupons:trials.count,measuredGapMM:gap,verdict:verdict,samples:section.samples,
                     clearance:try Clearance(section:section,opening:opening,radius:field.cornerMM,
                                             gap:clearanceMM,uncertainty:uncertaintyMM))
    }

    /// A cap approaches the high Z face from above. The pocket is open at
    /// its low end. The short gauge and cap use exactly the same inner loop.
    func fittedStock(_ plan: FitPlan, owner: CADID?) throws -> PhotoTrace.Stock {
        let cap = action == .fieldCap
        let depth = cap ? depthMM : depthMM * couponFraction
        let floor = cap ? floorMM : 0
        guard (0.05...10000).contains(depth), (0.05...1000).contains(wallMM),
              !cap || (0.05...1000).contains(floor), cap || (0.02...0.95).contains(couponFraction),
              field.cornerMM >= 0, 2*field.cornerMM < plan.openingMM.min() else {
            throw MCPFailure("Check seating depth, wall, closed end, coupon fraction and inside corner radius.")
        }
        let center = Point2(plan.centerMM.x,plan.centerMM.y)
        var draft = SketchDraft()
        func loop(_ outward: Double) throws -> [CADID] {
            let size = plan.openingMM + 2*outward, radius = field.cornerMM + outward
            let n = draft.entities.count
            if radius > 0 {
                try draft.positionedRoundedRectangle(anchor:center,placement:.center,width:size.x,height:size.y,radius:radius)
            } else {
                try draft.positionedRectangle(anchor:center,placement:.center,width:size.x,height:size.y)
            }
            return draft.entities.dropFirst(n).filter(\.contributesToProfile).map(\.id)
        }
        let outer = try loop(wallMM), inner = try loop(0)
        let base = plan.centerMM.z - depth
        let sketch = Feature(.sketch(.init(frame:SketchFrame(.xy),draft:draft,planeOffset:base)),inputs:[.datum(.xy)],name:"Measured rim",componentID:owner)
        let blank = Feature(.extrude(.init(distance:depth+floor,profileCurveIDs:cap ? outer : outer+inner)),
                            inputs:[.profile(sketch.id)], name:cap ? "Cap blank" : "Rim gauge",componentID:owner)
        return .init(features:[sketch,blank],cut:cap ? ExtrudeParameters(distance:depth,mode:.cut,profileCurveIDs:inner) : nil)
    }
}
