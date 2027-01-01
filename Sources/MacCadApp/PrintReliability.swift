import Foundation
import simd
import MacCadCore
import MacCadPersistence
import MacCadSketch

/// MOD-173. Model a single dimensional fit. A coupon row and an observed
/// interface are alternative evidence, never two corrections to the same print.
enum PrintReliability {
    typealias Direction = PrintStudio.Orientation
    static let directions: [Direction] = [.upright, .inverted, .right, .left, .front, .back]
    enum Kind: String, Codable, CaseIterable, Sendable {
        case rotating, sliding, hinge, gear, snap, thread
        func startingGap(_ p: PrinterProfile) -> Double {
            switch self {
            case .sliding: p.sliding
            case .thread: p.thread
            case .snap: p.snap
            default: p.clearance
            }
        }
    }
    enum Control: String, Codable, CaseIterable, Sendable {
        case gap, bore, pin
        var multiplier: Double { self == .gap ? 1 : self == .pin ? -2 : 2 }
    }
    struct Request: Codable, Equatable, Sendable {
        var bodies = [CADID]()
        var kind = Kind.rotating
        var context = ""
        var nominalGapMM: Double?
        var spanMM = 10.0
        var axis = 0
        var firstLayerSides = 0
        var minimumMM = 0.1
        var maximumMM = 0.6
        var targetPercent = 95.0
        var limitMM = 0.3
        var samples = 10000
        var seed = 29
        var replay: Int?
        var parameter: String?
        var control = Control.gap

        func validate() throws {
            guard (1...2).contains(bodies.count), Set(bodies).count == bodies.count,
                  nominalGapMM.map({ (0...10).contains($0) }) ?? (bodies.count == 2),
                  (0.01...10000).contains(spanMM), (0...2).contains(axis), (0...bodies.count).contains(firstLayerSides),
                  minimumMM >= 0, maximumMM > minimumMM, maximumMM <= 10,
                  (1...100).contains(targetPercent), (0...2).contains(limitMM),
                  (1000...100000).contains(samples), (0...2147483647).contains(seed),
                  replay.map({ (1...samples).contains($0) }) ?? true,
                  context.count <= 120, context.rangeOfCharacter(from: .controlCharacters) == nil,
                  context == context.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw MCPFailure("Choose one or two different solids, specify a gap for a single solid, and check the fit limits, sample count and replay index.")
            }
        }
    }
    struct Draw: Encodable, Sendable {
        let index: Int, row: Int
        let source: String
        let gapMM, scaleMM, featureMM, spreadMM: Double
        let outcome: String
    }
    struct Lot: Encodable, Sendable {
        let count, passed, tight, loose: Int
        let yieldPercent: Double
        let simulation95Percent: SIMD2<Double>
        let medianMM, lowMM, highMM: Double
        let selected: Draw
        let bins: [Int]
    }
    struct Correction: Encodable, Sendable {
        let deltaMM, gapMM: Double
        let validation: Lot
        let meetsTarget: Bool
        let scriptValues: [String:Double]?
    }
    enum Risk: String, Codable, Sendable {
        case unknown, likelyFailure, marginal, favorable
    }
    struct Candidate: Encodable, Sendable {
        let orientation: Direction
        let fits: Bool
        let plates: Int
        let contactMM2, overhangMM2, supportProxyGrams: Double
        let printerAxes: [Int]
        let coupons, trials, successfulTrials: Int
        let risk: Risk
        let lot: Lot?
        let correction: Correction?
    }
    struct Report: Encodable, Sendable {
        let demonstration: Bool
        let request: Request
        let nominalGapMM: Double
        let solidGapMM: Double?
        let names: [String]
        let materialGrams: SIMD2<Double>
        let candidates: [Candidate]
        let assumptions = [
            "One static fit, in mm per side. A specified design gap can differ from the closest solid pair.",
            "Coupon errors move with the packed axes. Residual widths transfer from the reference coupon. First-layer spread uses the number of affected boundaries you select.",
            "One solid assumes a fixed external mate. Two printed parts share a coupon row. A gear pair uses two outside flanks.",
            "Matching actual gaps replace synthetic errors for their rows. Outcomes are shown separately. A failed observation prevents a favorable rating.",
            "95% simulation bounds cover random draws from these rows only. Additional virtual trials cannot establish printer capability.",
            "Support proxy assumes 15% fill under projected overhangs at half height. Validate the proposed orientation in Print Studio and the slicer.",
            "Corrections assume a local one-for-one gap change. Recheck the rebuilt geometry and print a fresh gauge."
        ]
    }
    // A process-specific gap residual. Two dimensions on the same build share
    // one recorded row. Common scale therefore cancels on equal spans.
    struct ErrorRow: Sendable {
        let scale, feature, spread: Double
        let actual: Bool
        var total: Double { scale + feature - spread }
    }

    static func errors(_ request: Request, nominal: Double, axes: [Int],
                       readings: [PrinterFingerprint.Reading], feedback: [PrinterFingerprint.Feedback]) -> [ErrorRow] {
        let first = axes[0], second = axes.last ?? first
        let projected = readings.map { r -> ErrorRow in
            let f = SIMD3(r.xPercent,r.yPercent,r.zPercent) * 0.01
            let external = request.bodies.count == 1
            let mateScale = external ? 0 : request.spanMM/2*f[second]
            let scale = (request.spanMM/2 + nominal)*f[first] - mateScale
            let firstEdge = request.kind == .gear ? -r.outsideMM : r.holeMM
            let feature = (firstEdge - (external ? 0 : r.outsideMM))/2
            return ErrorRow(scale:scale, feature:feature, spread:r.footMM*Double(request.firstLayerSides), actual:false)
        }
        return projected + feedback.map {
            ErrorRow(scale:0, feature:$0.measuredGapMM - $0.nominalGapMM, spread:0, actual:true)
        }
    }

    static func simulate(_ q: Request, nominal: Double, rows: [ErrorRow], seed: Int) throws -> Lot {
        guard !rows.isEmpty else { throw MCPFailure("Import calibration readings or record a fit first.") }
        var rng = StackAnalysis.Generator(state: UInt64(seed))
        var gaps = [Double](), tight = 0, loose = 0, selected: Draw?
        let couponCount = rows.firstIndex(where: \.actual) ?? rows.count
        gaps.reserveCapacity(q.samples)
        for index in 1...q.samples {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let i = min(rows.count-1,Int(rng.uniform() * Double(rows.count)))
            let error = rows[i], gap = nominal + error.total
            gaps.append(gap)
            let small = gap <= 0 || gap < q.minimumMM, large = gap > q.maximumMM
            if small { tight += 1 }
            if large { loose += 1 }
            if index == q.replay || (q.replay == nil && (selected == nil || (selected?.outcome == "pass" && (small || large)))) {
                selected = Draw(index:index,row:i+1-(error.actual ? couponCount : 0),source:error.actual ? "feedback" : "coupon",
                                gapMM:gap,scaleMM:error.scale,featureMM:error.feature,spreadMM:error.spread,
                                outcome:small ? "tight" : large ? "loose" : "pass")
            }
        }
        gaps.sort()
        let low = gaps[0], high = gaps[gaps.count-1], passed = q.samples-tight-loose
        var bins = [Int](repeating:0,count:40)
        for v in gaps { bins[low == high ? 20 : min(39,Int(40*((v-low)/(high-low))))] += 1 }
        return Lot(count:q.samples,passed:passed,tight:tight,loose:loose,yieldPercent:100*Double(passed)/Double(q.samples),
                   simulation95Percent:ProductionRun.interval(passed:passed,total:q.samples,looks:12),
                   medianMM:(gaps[(q.samples-1)/2]+gaps[q.samples/2])/2,lowMM:low,highMM:high,selected:selected!,bins:bins)
    }

    /// Optimize on the complete empirical distribution in 0.01 mm steps, not
    /// on the replay seed. Scan the sorted residuals with a sliding window.
    static func proposedDelta(_ q: Request, nominal: Double, rows: [ErrorRow]) -> Double {
        let radius = Int((q.limitMM*100).rounded(.down))
        let errors = rows.map(\.total).sorted()
        var a = 0, b = 0, best = -1, chosen = 0
        let target = Int(ceil(Double(rows.count)*q.targetPercent/100))
        for tick in stride(from:radius,through:-radius,by:-1) {
            let gap = nominal + Double(tick)/100
            guard (0...10).contains(gap) else { continue }
            while a < errors.count && (gap+errors[a] < q.minimumMM || gap+errors[a] <= 0) { a += 1 }
            while b < errors.count && gap+errors[b] <= q.maximumMM { b += 1 }
            let score = min(target,b-a)
            if score > best || (score == best && abs(tick) < abs(chosen)) { best = score; chosen = tick }
        }
        return Double(chosen)/100
    }

    static func mapped(_ q: Request, delta: Double, values: [String:Double]) throws -> [String:Double]? {
        guard let name = q.parameter else { return nil }
        guard let value = values[name] else { throw MCPFailure("Choose an existing Script Studio input.") }
        var change = values
        change[name] = value + delta*q.control.multiplier
        return change
    }


    @MainActor static func run(_ request: Request, review: PrintReviewSnapshot, document: SceneDocument,
                               demonstration: Bool = false) async throws -> Report {
        try review.validate(document)
        try request.validate()
        let plan = review.plan
        guard plan.parts.count == plan.report.placements.count, !plan.report.findings.contains(where: { $0.kind == "mesh" }) else {
            throw MCPFailure("Repair the failed print meshes first.")
        }
        let pair = try request.bodies.map { id in
            guard let part = plan.parts.first(where: { $0.body.id == id }) else { throw MCPFailure("Choose solids in this plan.") }
            return part.body
        }
        let values = document.part.package.manifest.scriptRecipe?.values ?? [:]
        _ = try mapped(request,delta:0,values:values)
        var solidGap: Double?
        if pair.count == 2 {
            let relation = try await document.geometry.stlShellRelation(between:pair[0].solid, and:pair[1].solid)
            guard relation.overlap <= 0 else { throw MCPFailure("These solids overlap. Resolve interference before comparing fits.") }
            solidGap = relation.distance
        }
        guard let gap = request.nominalGapMM ?? solidGap, (0...10).contains(gap) else {
            throw MCPFailure("Use a per-side gap up to 10 mm. For separated parts specify the assembled design gap.")
        }
        let library = try directions.map { try PrinterFingerprint.load(profile:plan.report.printer,orientation:$0) }
        let report = try await compare(request, nominal:gap, measured:solidGap, names:pair.map(\.name),
                                       plan:plan, library:library, values:values, demonstration:demonstration)
        try Task.checkCancellation()
        try review.validate(document)
        return report
    }

    /// Deliberately synthetic practice data. Never write to the printer library.
    static func practice(_ direction: Direction) -> [PrinterFingerprint.Reading] {
        let side = direction == .left || direction == .right || direction == .back || direction == .front
        return (0..<24).map { i in
            let variation = Double(i % 8) * 0.012
            return .init(outsideMM:0.04 + variation, holeMM:(side ? -0.20 : -0.09) - variation,
                         footMM:0.035 + Double(i/8)*0.015, xPercent:-0.15, yPercent:-0.23, zPercent:0.1)
        }
    }

    @concurrent static func compare(_ q: Request, nominal: Double, measured: Double?, names: [String],
                                   plan: PrintStudio, library: [PrinterFingerprint], values: [String:Double],
                                   demonstration: Bool) async throws -> Report {
        let p = plan.report.printer
        var candidates = [Candidate]()
        for data in library {
            try Task.checkCancellation()
            let direction = data.orientation
            let placements = try plan.comparisonPlacements(direction)
            let groups = plan.report.assembled ? Array(placements.prefix(1)) : placements
            var contact = 0.0, overhang = 0.0, supports = 0.0
            for placement in groups {
                guard let option = placement.options.first(where: { $0.orientation == direction }) else {
                    throw MCPFailure("Missing orientation for the print group.")
                }
                contact += option.contactMM2
                overhang += option.overhangMM2
                supports += option.overhangMM2 * option.size.z * 0.5 * 0.15 * p.density / 1000
            }
            let axes = try q.bodies.map { id -> Int in
                guard let placement = placements.first(where: { $0.body == id }) else { throw MCPFailure("Missing placement.") }
                var v = SIMD3<Double>.zero
                v[q.axis] = 1
                let bed = abs(placement.pose.vector(v))
                return bed.x > 0.5 ? 0 : bed.y > 0.5 ? 1 : 2
            }
            let coupons = demonstration ? practice(direction) : data.readings
            let feedback = demonstration ? [] : data.feedback.filter {
                $0.kind == q.kind.rawValue && ($0.context ?? "") == q.context && abs($0.nominalGapMM-nominal) <= 0.000001
            }
            let rows = errors(q,nominal:nominal,axes:axes,readings:coupons,feedback:feedback)
            let fits = placements.allSatisfy { $0.plate > 0 }
            let successes = feedback.filter(\.passed).count
            var lot: Lot?, correction: Correction?, risk: Risk = .unknown
            if rows.count >= 5 && fits {
                let trial = try simulate(q,nominal:nominal,rows:rows,seed:q.seed)
                lot = trial
                risk = trial.yieldPercent < 50 ? .likelyFailure :
                    (trial.simulation95Percent.x >= q.targetPercent && successes == feedback.count ? .favorable : .marginal)
                if trial.simulation95Percent.x < q.targetPercent {
                    let delta = proposedDelta(q,nominal:nominal,rows:rows)
                    if delta != 0 {
                        let proposed = nominal + delta
                        let test = try simulate(q,nominal:proposed,rows:rows,seed:q.seed ^ 0x44ac3c4d)
                        if test.yieldPercent > trial.yieldPercent {
                            correction = Correction(deltaMM:delta,gapMM:proposed,validation:test,
                                meetsTarget:test.simulation95Percent.x >= q.targetPercent,
                                scriptValues:try mapped(q,delta:delta,values:values))
                        }
                    }
                }
            }
            candidates.append(Candidate(orientation:direction,fits:fits,plates:placements.map(\.plate).max() ?? 0,
                contactMM2:contact,overhangMM2:overhang,supportProxyGrams:supports,printerAxes:axes,
                coupons:coupons.count,trials:feedback.count,successfulTrials:successes,risk:risk,lot:lot,correction:correction))
        }
        func score(_ c: Candidate) -> (Int,Double,Int,Double,Double,String) {
            let penalty = !c.fits ? 5 : c.contactMM2 < 0.001 ? 4 : c.risk == .favorable ? 0 :
                c.risk == .marginal ? 1 : c.risk == .unknown ? 2 : 3
            return (penalty, -(c.lot?.yieldPercent ?? 0), c.plates, c.supportProxyGrams, -c.contactMM2, c.orientation.rawValue)
        }
        return Report(demonstration:demonstration,request:q,nominalGapMM:nominal,solidGapMM:measured,names:names,
                      materialGrams:[plan.report.lowGrams,plan.report.highGrams], candidates:candidates.sorted { score($0) < score($1) })
    }
}
