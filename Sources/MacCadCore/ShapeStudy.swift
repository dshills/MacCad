import Foundation
import MacCadSketch
import simd

/// A deterministic design study on a bounded NURBS wall. The original
/// weights, knots, reference frame, trims and boundary poles are retained.
public enum ShapeStudy {
    public enum Goal: String, Codable, CaseIterable, Sendable { case fairness, area, mass, volume }
    public struct Options: Sendable, Equatable {
        public var count = 5
        public var travelMM = 4.0
        public var densityKgM3 = 650.0
        public var minVolumeMM3 = 0.0
        public var maxExtentChangeMM = 0.0
        public var maximumBendPerMM = 0.0
        public var goal = Goal.fairness
        public var axis = 2
        public var fixedPoles = [Int]()
        public init() {}
        public func validate(for design: SurfaceDesign) throws {
            try design.validate()
            guard let cage = design.cage, design.depth > 0, design.region == nil, design.surfaceSources.isEmpty,
                  cage.rows >= 3, cage.columns >= 3 else {
                throw SketchError.invalid("Choose an independent NURBS wall with at least 3 × 3 poles and no intersection trim.")
            }
            guard (1...12).contains(count), (0.001...10000).contains(travelMM),
                  (0.001...100000).contains(densityKgM3), (0...1e18).contains(minVolumeMM3),
                  (0...1e6).contains(maxExtentChangeMM), (0...1e6).contains(maximumBendPerMM), (0...2).contains(axis),
                  fixedPoles.allSatisfy({ (1...cage.poles.count).contains($0) }) else {
                throw SketchError.invalid("Check the study limits, positive density and travel, and one-based fixed pole indices.")
            }
        }
    }

    public struct Metrics: Encodable, Sendable {
        public let areaMM2, volumeMM3, massGrams, maximumBendPerMM, curvatureVariationPerMM: Double
        public let extentMM: SIMD3<Double>
        public func score(_ goal: Goal) -> Double {
            switch goal {
            case .fairness: curvatureVariationPerMM
            case .area: areaMM2
            case .mass: massGrams
            case .volume: -volumeMM3
            }
        }
    }
    public struct Trial: Encodable, Sendable {
        public let index: Int
        public let metrics: Metrics?
        public let rejection: String?
        public let maxMoveMM: Double
    }
    public struct Report: Encodable, Sendable {
        public let baseline: Metrics
        public let trials: [Trial]
        public let rankedIndices: [Int]
    }

    /// Jacobi fairing and a symmetric crown function. Mirror pairs in a
    /// symmetric net receive equal offsets. Boundary positions remain exact.
    public static func variant(_ design: SurfaceDesign, _ options: Options, index: Int) throws -> SurfaceDesign {
        try options.validate(for: design)
        guard var cage = design.cage, (1...options.count).contains(index) else {
            throw SketchError.invalid("Choose an available shape index.")
        }
        let original = cage.poles, n = cage.rows, m = cage.columns
        let fixed = Set(options.fixedPoles)
        let axis = options.axis
        let phase = index == 1 ? 0.0 : (index.isMultiple(of: 2) ? -1.0 : 1.0) *
            Double(index / 2) / Double(max(1,options.count / 2))
        for _ in 0..<4 {
            let last = cage.poles
            for i in 1..<(m-1) {
                for j in 1..<(n-1) {
                    let k = i*n+j
                    if fixed.contains(k+1) { continue }
                    let u = Double(i) / Double(m-1), v = Double(j) / Double(n-1)
                    let mean = (last[k-1][axis]+last[k+1][axis]+last[k-n][axis]+last[k+n][axis])*0.25
                    let crown = sin(.pi*u)*sin(.pi*v)*phase*options.travelMM
                    let step = (mean-last[k][axis])*0.45
                    let delta = last[k][axis] + step - original[k][axis]
                    cage.poles[k][axis] = original[k][axis] + 0.7*min(options.travelMM,max(-options.travelMM,delta)) + 0.3*crown
                }
            }
        }
        var result=design
        result.cage=cage
        try result.validate()
        return result
    }

    public static func solve(_ design: SurfaceDesign, options: Options, geometry: GeometryService) async throws -> Report {
        try options.validate(for: design)
        func measure(_ panel: SurfaceDesign) async throws -> Metrics {
            try Task.checkCancellation()
            let solid = try await geometry.surfaceDesign(panel, id: CADID())
            let box = try await geometry.properties(of: solid)
            let area = try await geometry.surfaceArea(of: solid)
            let map = try panel.analysis(field:.bend,intervals:16)
            let samples = map.values[0]
            var sum = 0.0
            for k in samples.indices {
                if k >= 17 { sum += pow(samples[k] - samples[k-17], 2) }
                if k % 17 > 0 { sum += pow(samples[k] - samples[k-1], 2) }
            }
            guard sum.isFinite, box.volume > 0, area > 0 else {
                throw SketchError.invalid("The trial has a degenerate wall or curvature grid.")
            }
            return Metrics(areaMM2:area,volumeMM3:box.volume,
                           massGrams:box.volume*options.densityKgM3/1e6,
                           maximumBendPerMM:map.maximumBendPerMM.value,
                           curvatureVariationPerMM:sqrt(sum/544),extentMM:box.maximum-box.minimum)
        }
        let baseline = try await measure(design)
        var trials = [Trial](), scores = [(Int,Double)]()
        var seen = [design.cage!.poles]
        for index in 1...options.count {
            try Task.checkCancellation()
            let panel = try variant(design,options,index:index)
            let poles = panel.cage!.poles
            let travel = zip(seen[0],poles).map { simd_distance($0,$1) }.max() ?? 0
            if seen.contains(poles) {
                trials.append(.init(index:index,metrics:nil,rejection:"No distinct shape within the allowed travel.",maxMoveMM:travel))
                continue
            }
            seen.append(poles)
            do {
                let m = try await measure(panel)
                var reason:String?
                if m.volumeMM3 < options.minVolumeMM3 { reason = "Below the minimum material volume." }
                else if options.maxExtentChangeMM > 0 &&
                    simd_reduce_max(simd_abs(m.extentMM-baseline.extentMM)) > options.maxExtentChangeMM {
                    reason = "Outside the allowed change in overall dimensions."
                } else if options.maximumBendPerMM > 0 && m.maximumBendPerMM > options.maximumBendPerMM {
                    reason = "Above the sampled curvature limit."
                }
                if reason == nil { scores.append((index,m.score(options.goal))) }
                trials.append(.init(index:index,metrics:m,rejection:reason,maxMoveMM:travel))
            } catch {
                try Task.checkCancellation()
                trials.append(.init(index:index,metrics:nil,rejection:error.localizedDescription,maxMoveMM:travel))
            }
        }
        try Task.checkCancellation()
        return Report(baseline:baseline,trials:trials,rankedIndices:scores.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0))
    }
}
