import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Independent axial lengths. The signed sum is positive for free space,
/// negative for compression. A caller chooses the physical load path.
enum StackAnalysis {
    enum Direction: String, Codable, CaseIterable, Sendable { case add, subtract }
    enum Distribution: String, Codable, CaseIterable, Sendable { case normal, uniform }
    struct Term: Codable, Sendable, Equatable {
        let body: CADID, firstFace: String, secondFace: String
        var direction: Direction
        var deviationsMM: SIMD2<Double>
    }
    struct Study: Sendable, Equatable {
        var terms: [Term] = []
        var targetMM = SIMD2(0.0, 0.1)
        var stiffnessNPerMM: Double?
        var distribution = Distribution.normal
        var samples = 10000, seed = 29
    }
    struct Span: Encodable, Sendable {
        let term: Term, name: String
        let firstMM, secondMM, axis: SIMD3<Double>
        let lengthMM: Double
        var sign: Double { term.direction == .add ? 1 : -1 }
        var halfWidth: Double { (term.deviationsMM.y - term.deviationsMM.x) / 2 }
    }
    struct Contributor: Encodable, Sendable {
        let index: Int, variancePercent, rangeMM: Double
        /// Alternative deviations if the nominal chain is first recentered.
        let proposedDeviationsMM: SIMD2<Double>
    }
    struct Report: Encodable, Sendable {
        let spans: [Span], contributors: [Contributor]
        let nominalMM: Double, worstCaseMM, targetMM: SIMD2<Double>, worstCasePass: Bool
        let meanMM, sigmaMM: Double, threeSigmaMM: SIMD2<Double>
        let endplayMM: SIMD2<Double>, preloadN: SIMD2<Double>?
        let centerCorrectionMM, toleranceScale: Double
        let distribution: Distribution, samples, seed, below, above: Int
        let simulatedYieldPercent: Double, percentilesMM: SIMD3<Double>
        let bins: [Int], binLimitsMM: SIMD2<Double>
    }

    @MainActor static func resolve(_ study: Study, in doc: SceneDocument) async throws -> Report {
        let part = doc.part, names = doc.bodyDisplayNames
        guard (2...32).contains(study.terms.count) else { throw MCPFailure("Add 2 to 32 independent face pairs.") }
        var catalogs = [CADID: PrecisionInspection.Catalog](), spans = [Span]()
        var seen = [CADID: Set<Set<UInt32>>]()
        for (index, term) in study.terms.enumerated() {
            try Task.checkCancellation()
            guard let scene = part.active[term.body].flatMap(part.assembledBody)?.scene else {
                throw MCPFailure("Term \(index + 1) needs an active body.")
            }
            if catalogs[term.body] == nil { catalogs[term.body] = .init(scene.mesh) }
            let planes = catalogs[term.body]?.planes ?? []
            guard let a = planes.first(where: { $0.id == scene.mesh.preferredFaceReference(term.firstFace) }),
                  let b = planes.first(where: { $0.id == scene.mesh.preferredFaceReference(term.secondFace) }),
                  a.ordinal != b.ordinal, seen[term.body, default: []].insert([a.ordinal, b.ordinal]).inserted else {
                throw MCPFailure("Term \(index + 1) needs a distinct pair of current planar faces.")
            }
            let first = try await doc.geometry.plane(ofFace: a.id, on: scene.solid, meshOrdinal: a.ordinal)
            let second = try await doc.geometry.plane(ofFace: b.id, on: scene.solid, meshOrdinal: b.ordinal)
            let axis = first.normal, length = simd_dot(second.origin - first.origin, axis)
            guard abs(length) > 1e-7, simd_length(simd_cross(axis, second.normal)) < 1e-7,
                  simd_length(simd_cross(axis, spans.first?.axis ?? axis)) < 1e-7 else {
                throw MCPFailure("Term \(index + 1) must span parallel, separated planes normal to the stack axis.")
            }
            spans.append(Span(term: term, name: names.label(for: term.body), firstMM: first.origin,
                              secondMM: first.origin + axis * length, axis: axis, lengthMM: abs(length)))
        }
        let report = try await compute(study, spans: spans)
        guard part.evaluationID == doc.part.evaluationID else { throw MCPFailure("The assembly changed. Refresh the face pairs.") }
        return report
    }

    // Seeded SplitMix64 with open-interval uniforms. The normal model treats
    // the tolerance limits as ±3σ and intentionally permits process tails.
    private struct Generator {
        var state: UInt64
        mutating func uniform() -> Double {
            state &+= 0x9e3779b97f4a7c15
            var v = state
            v = (v ^ (v >> 30)) &* 0xbf58476d1ce4e5b9
            v = (v ^ (v >> 27)) &* 0x94d049bb133111eb
            return (Double((v ^ (v >> 31)) >> 12) + 0.5) / 4503599627370496
        }
        mutating func draw(_ distribution: Distribution) -> Double {
            switch distribution {
            case .uniform: return 2 * uniform() - 1
            case .normal: return sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform()) / 3
            }
        }
    }

    @concurrent static func compute(_ study: Study, spans: [Span]) async throws -> Report {
        let target = study.targetMM
        guard target.x < target.y, max(abs(target.x), abs(target.y)) <= 100000,
              (1000...100000).contains(study.samples), (0...2147483647).contains(study.seed),
              study.stiffnessNPerMM.map({ (1e-9...1e12).contains($0) }) ?? true else {
            throw MCPFailure("Use increasing target limits, 1,000–100,000 samples, a 31-bit nonnegative seed and positive stiffness.")
        }
        let stack = try ShopToleranceStack(spans.map { span in
            let d = span.term.deviationsMM
            guard d.x <= 0, d.y >= 0 else { throw MCPFailure("Each signed deviation pair must span zero.") }
            return try .init(nominal: span.lengthMM, lower: d.x, upper: d.y,
                             direction: span.term.direction == .add ? .add : .subtract)
        })
        let worst = SIMD2(stack.minimum, stack.maximum)
        let mean = (stack.minimum + stack.maximum) / 2
        let varianceWeights = spans.map { $0.halfWidth * $0.halfWidth }
        let total = varianceWeights.reduce(0, +)
        let sigma = sqrt(total / (study.distribution == .normal ? 9 : 3))
        let spread = stack.maximum - stack.minimum
        let scale = spread > 0 ? min(1, (target.y - target.x) / spread) : 1
        var ranked: [Contributor] = spans.enumerated().map { i, span in
            let d = span.term.deviationsMM
            return Contributor(index: i + 1, variancePercent: total > 0 ? 100 * varianceWeights[i] / total : 0,
                               rangeMM: 2 * span.halfWidth,
                               proposedDeviationsMM: d * scale)
        }
        ranked.sort { $0.rangeMM == $1.rangeMM ? $0.index < $1.index : $0.rangeMM > $1.rangeMM }
        var random = Generator(state: UInt64(study.seed)), values = [Double](), below = 0, above = 0
        let weights = spans.map { $0.sign * $0.halfWidth }
        values.reserveCapacity(study.samples)
        for n in 0..<study.samples {
            if n % 256 == 0 { try Task.checkCancellation() }
            var value = mean
            for weight in weights { value += weight * random.draw(study.distribution) }
            if value < target.x { below += 1 }
            if value > target.y { above += 1 }
            values.append(value)
        }
        values.sort()
        let n = values.count, lo = values[0], hi = values[n - 1]
        var bins = Array(repeating: 0, count: 48)
        for value in values {
            let i = hi > lo ? Int((value - lo) / (hi - lo) * Double(bins.count)) : bins.count / 2
            bins[min(i, bins.count - 1)] += 1
        }
        return Report(spans: spans, contributors: ranked, nominalMM: stack.nominal, worstCaseMM: worst,
            targetMM: target, worstCasePass: worst.x >= target.x && worst.y <= target.y,
            meanMM: mean, sigmaMM: sigma, threeSigmaMM: SIMD2(mean - 3 * sigma, mean + 3 * sigma),
            endplayMM: SIMD2(max(0, worst.x), max(0, worst.y)),
            preloadN: study.stiffnessNPerMM.map { SIMD2(max(0, -worst.y), max(0, -worst.x)) * $0 },
            centerCorrectionMM: (target.x + target.y) / 2 - stack.nominal - (mean - stack.nominal) * scale, toleranceScale: scale,
            distribution: study.distribution, samples: n, seed: study.seed, below: below, above: above,
            simulatedYieldPercent: 100 * Double(n - below - above) / Double(n),
            percentilesMM: SIMD3(values[n / 100], values[n / 2], values[n - 1 - n / 100]),
            bins: bins, binLimitsMM: SIMD2(lo, hi))
    }
}

extension MacCadMCP {
    static let stackAnalysisTool = tool("stack_analysis", """
        Resolve 2–32 independent axial dimensions from maccad_precision plane IDs on assembled bodies. Each term has
        body, firstFace, secondFace, direction add/subtract and signed deviationsMM [lower,upper] spanning zero.
        All planes must be parallel. Positive stack is endplay. Negative stack gives linear preload with optional
        stiffnessNPerMM. Supply targetMM [min,max]. Returns worst case, RSS, seeded simulation, variance contributors
        and suggested recentering after tolerance scaling. Normal models limits at ±3σ with unbounded tails.
        Uniform samples within limits. Defaults normal, 10000 samples, seed 29. Optional image returns a PNG.
        """, ["revision": integer, "terms": array(modelingObject(["body": string, "firstFace": string,
              "secondFace": string, "direction": choice(StackAnalysis.Direction.self), "deviationsMM": array(number, min: 2, max: 2)],
              requiring: ["body", "firstFace", "secondFace", "direction", "deviationsMM"]), min: 2, max: 32),
              "targetMM": array(number, min: 2, max: 2), "stiffnessNPerMM": range(1e-9...1e12),
              "distribution": choice(StackAnalysis.Distribution.self), "samples": intRange(1000...100000),
              "seed": intRange(0...2147483647), "image": boolean], requiring: ["revision", "terms", "targetMM"], readOnly: true)

    func stackAnalysis(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args, in: doc)
        var study = StackAnalysis.Study()
        study.terms = try args.required("terms")
        study.targetMM = try args.required("targetMM")
        study.stiffnessNPerMM = try args.optional("stiffnessNPerMM")
        study.distribution = try args.optional("distribution") ?? study.distribution
        study.samples = try args.optional("samples") ?? study.samples
        study.seed = try args.optional("seed") ?? study.seed
        let image = try args.optional("image") ?? false
        let report = try await StackAnalysis.resolve(study, in: doc)
        try requireRevision(args, in: doc)
        if image { pngs.append(try StackGraphic(report: report).png()) }
        return ["revision": doc.part.package.manifest.revision, "report": try json(report)]
    }
}

private struct StackGraphic: View {
    let report: StackAnalysis.Report
    private let mint = Color(red: 0.26, green: 0.91, blue: 0.79)
    private let amber = Color(red: 1, green: 0.69, blue: 0.32)
    private let slate = Color(red: 0.64, green: 0.72, blue: 0.81)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 800, y: size.height / 500)
            draw(&context)
        }.aspectRatio(1.6, contentMode: .fit)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width: 1200, height: 750, error: "Couldn’t render the tolerance study.")
    }

    private func draw(_ c: inout GraphicsContext) {
        let r = report
        let background = Gradient(colors: [Color(red: 0.10, green: 0.17, blue: 0.23), Color(red: 0.03, green: 0.05, blue: 0.09)])
        c.fill(Path(CGRect(x: 0, y: 0, width: 800, height: 500)), with: .linearGradient(background, startPoint: .zero, endPoint: CGPoint(x: 610, y: 500)))
        func text(_ value: String, _ x: Double, _ y: Double, _ size: Double, _ color: Color = .white, _ width: Double = 200) {
            c.draw(Text(verbatim: value).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(color), in: CGRect(x: x, y: y, width: width, height: size * 1.4))
        }
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color) {
            c.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
        }
        func mm(_ value: Double) -> String { String(format: "%.4f", value) }
        func range(_ v: SIMD2<Double>) -> String { mm(v.x) + " … " + mm(v.y) }
        text("AXIAL STACK   /   \(r.spans.count) LENGTHS", 24, 18, 17, mint, 440)
        text(r.worstCasePass ? "WITHIN LIMITS" : "REVIEW LIMITS", 602, 18, 17, r.worstCasePass ? mint : amber)
        bar(24, 56, 752, 1, slate.opacity(0.3))
        text("TARGET   " + range(r.targetMM) + " mm", 24, 74, 16, slate, 420)
        text(String(format: "%.2f%%", r.simulatedYieldPercent), 550, 74, 24, mint)
        text("IN RANGE", 681, 84, 13, slate)
        let lo = min(r.targetMM.x, r.worstCaseMM.x, r.binLimitsMM.x)
        let hi = max(r.targetMM.y, r.worstCaseMM.y, r.binLimitsMM.y)
        func x(_ value: Double) -> Double { 24 + (value - lo) / (hi - lo) * 752 }
        bar(x(r.targetMM.x), 116, x(r.targetMM.y) - x(r.targetMM.x), 126, mint.opacity(0.09))
        let peak = Double(r.bins.max() ?? 1), start = x(r.binLimitsMM.x)
        let step = (x(r.binLimitsMM.y) - start) / Double(r.bins.count)
        for (index, count) in r.bins.enumerated() where count > 0 {
            let left = start + step * Double(index), height = Double(count) / peak * 118
            let valid = (x(r.targetMM.x)...x(r.targetMM.y)).contains(left + step / 2)
            bar(min(774, left), 242 - height, max(2, step - 1), height, valid ? mint : amber)
        }
        for boundary in [r.targetMM.x, r.targetMM.y] { bar(x(boundary), 116, 1, 128, mint) }
        bar(x(r.worstCaseMM.x), 248, max(2, x(r.worstCaseMM.y) - x(r.worstCaseMM.x)), 3, r.worstCasePass ? mint : amber)
        text(mm(lo), 24, 260, 14, slate)
        text("\(r.samples) SAMPLES   ·   " + r.distribution.rawValue.uppercased(), 275, 260, 14, slate, 300)
        text(mm(hi), 675, 260, 14, slate)
        text("WORST CASE   mm", 24, 300, 13, slate)
        text(range(r.worstCaseMM), 24, 321, 18, .white, 350)
        text("STATISTICAL   ±3σ   mm", 413, 300, 13, slate)
        text(range(r.threeSigmaMM), 413, 321, 18, .white, 350)
        bar(24, 366, 752, 1, slate.opacity(0.3))
        text("VARIANCE LEADERS", 24, 380, 13, slate)
        for (i, ranked) in r.contributors.prefix(3).enumerated() {
            let y = 404 + Double(i) * 26, span = r.spans[ranked.index - 1]
            text("\(ranked.index)   " + span.name, 24, y, 15, .white, 295)
            bar(330, y + 6, 340, 8, slate.opacity(0.15))
            bar(330, y + 6, 3.4 * ranked.variancePercent, 8, i == 0 ? amber : mint)
            text(String(format: "%.1f%%", ranked.variancePercent), 696, y, 15)
        }
    }
}

struct StackControls: View {
    let document: SceneDocument, bodyID: CADID, planes: [PrecisionInspection.Reference]
    let picked: String?
    @Binding var study: StackAnalysis.Study
    @State private var first = ""
    @State private var second = ""
    @State private var direction = StackAnalysis.Direction.add
    @State private var deviations = SIMD2(-0.01, 0.01)

    private var ends: [PrecisionInspection.Reference] {
        guard let start = planes.first(where: { $0.id == first }) else { return [] }
        return planes.filter { $0.id != first && abs(simd_dot($0.direction, start.direction)) > 0.999999
            && abs(simd_dot($0.centerMM - start.centerMM, start.direction)) > 1e-7 }
    }

    private func selectStart() {
        first = planes.first(where: { $0.id == picked })?.id ?? planes.first?.id ?? ""
        second = ends.first?.id ?? ""
    }

    private var duplicate: Bool {
        study.terms.contains { $0.body == bodyID && Set([$0.firstFace, $0.secondFace]) == [first, second] }
    }

    var body: some View {
        Section("Measure a length") {
            if planes.count < 2 { Text("Choose a body with two parallel faces.").foregroundStyle(.secondary) }
            else {
                Picker("From", selection: $first) {
                    ForEach(planes) { Text($0.label).tag($0.id) }
                }
                if ends.isEmpty { Text("Choose a face with a parallel partner.").foregroundStyle(.secondary) }
                else {
                    Picker("To", selection: $second) {
                        ForEach(ends) { Text($0.label).tag($0.id) }
                    }
                    Picker("Sign", selection: $direction) {
                        Text("+ Add").tag(StackAnalysis.Direction.add)
                        Text("− Subtract").tag(StackAnalysis.Direction.subtract)
                    }.pickerStyle(.segmented)
                    DecimalTextField(title: "Lower deviation (mm)", value: $deviations.x)
                    DecimalTextField(title: "Upper deviation (mm)", value: $deviations.y)
                    Button(duplicate ? "Already added" : "Add face pair") {
                        study.terms.append(.init(body: bodyID, firstFace: first, secondFace: second,
                                                 direction: direction, deviationsMM: deviations))
                        direction = .subtract
                    }.disabled(second.isEmpty || duplicate || study.terms.count == 32)
                }
            }
        }.onAppear { selectStart() }.onChange(of: bodyID) { selectStart() }
            .onChange(of: first) { second = ends.first?.id ?? "" }
        Section("Chain  ·  \(study.terms.count) of 32") {
            ForEach(Array(study.terms.enumerated()), id: \.offset) { i, span in
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(i + 1)   " + (span.direction == .add ? "+ " : "− ") + document.bodyDisplayNames.label(for: span.body))
                        Text(String(format: "%+.4f / %+.4f mm", span.deviationsMM.x, span.deviationsMM.y))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    Button { study.terms.remove(at: i) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).help("Remove this dimension")
                }
            }
        }
        Section("Acceptance and process") {
            DecimalTextField(title: "Minimum (mm)", value: $study.targetMM.x)
            DecimalTextField(title: "Maximum (mm)", value: $study.targetMM.y)
            Toggle("Linear preload", isOn: Binding(get: { study.stiffnessNPerMM != nil },
                                                    set: { study.stiffnessNPerMM = $0 ? 2000 : nil }))
            if study.stiffnessNPerMM != nil {
                DecimalTextField(title: "Stiffness (N/mm)", value: Binding(get: { study.stiffnessNPerMM ?? 0 },
                                                                          set: { study.stiffnessNPerMM = $0 }))
            }
            Picker("Distribution", selection: $study.distribution) {
                Text("Normal ±3σ").tag(StackAnalysis.Distribution.normal)
                Text("Uniform").tag(StackAnalysis.Distribution.uniform)
            }
            TextField("Samples", value: $study.samples, format: .number)
            TextField("Seed", value: $study.seed, format: .number.grouping(.never))
        }
    }
}

struct StackResultView: View {
    let report: StackAnalysis.Report
    @State private var error: String?
    var body: some View {
        let graphic = StackGraphic(report: report)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                graphic.clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text(String(format: "Endplay   %.4f … %.4f mm", report.endplayMM.x, report.endplayMM.y))
                    if let p = report.preloadN { Text(String(format: "Preload   %.2f … %.2f N", p.x, p.y)) }
                    Spacer()
                    Button("Export PNG…") {
                        error = StudySheet.saveFile(name: "Axial stack.png", types: [.png]) {
                            try graphic.png().write(to: $0, options: .atomic)
                        }
                    }
                }.font(.headline)
                if let error { Text(error).foregroundStyle(.red) }
                if !report.worstCasePass {
                    Text(String(format: "To meet both limits, scale each deviation to %.2f%% and shift the signed nominal by %+.5f mm.",
                                100 * report.toleranceScale, report.centerCorrectionMM))
                        .foregroundStyle(.secondary)
                }
                ForEach(report.contributors, id: \.index) { c in
                    let span = report.spans[c.index - 1]
                    HStack {
                        Text("\(c.index)  " + span.name)
                        Spacer()
                        Text(String(format: "%+.4f mm", span.lengthMM * span.sign))
                        Text(String(format: "%.1f%% variance", c.variancePercent))
                    }.font(.callout)
                }
            }.monospacedDigit().padding(2)
        }
    }
}
