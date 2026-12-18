import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// Invert the two extended/folded crank positions, then screen the entire
/// rotation. This is a planar crank-rocker family, in mm and radians.
enum LinkageSynthesis {
    typealias P = SIMD2<Double>
    struct Request: Codable, Equatable, Sendable {
        var strokeDegrees = 65.0, groundMM = 150.0, maxCrankMM = 100.0
        var minTransmissionDegrees = 28.0, resistingNM = 4.0, clearanceMM = 2.0
        var objective = Objective.torque
    }
    enum Objective: String, CaseIterable, Codable {
        case torque, compact, transmission
        var title: String {
            switch self { case .torque: "Peak torque"; case .compact: "Link length"; case .transmission: "Transmission angle" }
        }
    }
    struct Design: Codable, Sendable {
        let groundMM, crankMM, couplerMM, rockerMM, midDegrees, strokeDegrees: Double
        let minTransmissionDegrees, peakTorqueNM, pinClearanceMM: Double
        func points(_ theta: Double) -> [P] {
            let b = crankMM * P(cos(theta), sin(theta)), d = P(groundMM, 0)
            let dist = simd_distance(b, d), unit = (d - b) / dist
            let along = (dist * dist + couplerMM * couplerMM - rockerMM * rockerMM) / (2 * dist)
            let height = sqrt(max(0, couplerMM * couplerMM - along * along))
            return [.zero, b, b + along * unit + height * P(-unit.y, unit.x), d]
        }
        var stockMM: Double { crankMM + rockerMM + couplerMM }
        func score(_ objective: Objective) -> Double {
            switch objective { case .compact: stockMM; case .transmission: -minTransmissionDegrees; case .torque: peakTorqueNM }
        }
    }

    static func search(_ request: Request) throws -> [Design] {
        let g = request.groundMM
        guard (25...3000).contains(g), (5...145).contains(request.strokeDegrees),
              (1...3000).contains(request.maxCrankMM), (1...85).contains(request.minTransmissionDegrees),
              (0.01...1e5).contains(request.resistingNM), (0...g).contains(request.clearanceMM) else {
            throw MCPFailure("Use 25–3000 mm ground, 5–145° stroke, 1–3000 mm crank limit, 1–85° transmission, 0.01–100000 Nm and clearance within the base length.")
        }
        let half = request.strokeDegrees * .pi / 360
        var feasible = [Design]()
        for length in 5...30 {
            try Task.checkCancellation()
            let r = Double(length) * g / 20
            for mid in stride(from: 16, through: 164, by: 2) {
                let beta = Double(mid) * .pi / 180
                guard beta > half, beta + half < .pi else { continue }
                func reach(_ angle: Double) -> Double { hypot(g + r * cos(angle), r * sin(angle)) }
                let far = reach(beta - half), near = reach(beta + half)
                let a = (far - near) / 2, b = (far + near) / 2
                // Exact worst transmission angle occurs at an extremal
                // crank-pin distance to the fixed rocker pivot.
                guard a <= request.maxCrankMM, a < g, g - a > abs(b - r), g + a < b + r else { continue }
                let cosine = max(abs(b * b + r * r - (g - a) * (g - a)), abs(b * b + r * r - (g + a) * (g + a))) / (2 * b * r)
                let mu = acos(min(1, cosine)) * 180 / .pi
                let gap = min(a, b, r, g - a, near) - 0.10 * g
                guard mu >= request.minTransmissionDegrees, gap >= request.clearanceMM else { continue }
                let draft = Design(groundMM: g, crankMM: a, couplerMM: b, rockerMM: r, midDegrees: Double(mid),
                                   strokeDegrees: request.strokeDegrees, minTransmissionDegrees: mu, peakTorqueNM: 0, pinClearanceMM: gap)
                var peak = 0.0
                for i in 0..<180 {
                    let p = draft.points(Double(i) * .pi / 90), rod = p[2] - p[1], rocker = p[2] - p[3]
                    func cross(_ p: P, _ q: P) -> Double { p.x * q.y - p.y * q.x }
                    // Virtual work for a constant opposing output couple.
                    peak = max(peak, abs(cross(p[1], rod) / cross(rocker, rod)))
                }
                feasible.append(.init(groundMM: g, crankMM: a, couplerMM: b, rockerMM: r, midDegrees: Double(mid),
                                      strokeDegrees: request.strokeDegrees, minTransmissionDegrees: mu,
                                      peakTorqueNM: peak * request.resistingNM, pinClearanceMM: gap))
            }
        }
        feasible.sort { $0.score(request.objective) < $1.score(request.objective) }
        var ranked = [Design]()
        for d in feasible where ranked.allSatisfy({ abs($0.rockerMM - d.rockerMM) > 0.08 * g || abs($0.midDegrees - d.midDegrees) >= 12 }) {
            ranked.append(d)
            if ranked.count == 3 { break }
        }
        return ranked
    }

    /// Build independent, editable native features in one history transaction.
    @MainActor static func install(_ design: Design, in doc: SceneDocument, revision: UInt64, preview: Bool) async throws {
        var package = doc.part.package
        guard doc.canStartFeature, package.manifest.features.isEmpty, package.manifest.mechanism == nil else {
            throw MCPFailure("Choose an empty part to build a mechanism.")
        }
        typealias V = SIMD3<Double>
        let p = design.points(0).map { V($0.x, $0.y, 0) }, u = design.groundMM / 100, z = V(0, 0, u)
        func bar(_ name: String, _ start: V, _ end: V, _ width: Double, _ color: BodyAppearancePreset) -> CADID {
            let path = Feature(.spatial(.path(.init([.init(start), .init(end)], smooth: false))), inputs: [], name: name + " axis")
            let id = CADID(), body = CADID()
            let part = Feature(.spatial(.loft(.init(width: width * u))), inputs: [.featureSource(path.id)],
                               name: name, id: id, outputs: [.init(body, .create, "spatial/\(id)")])
            package.manifest.features += [path, part]
            package.manifest.bodies.append(.init(id: body, name: name, appearance: color))
            return body
        }
        _ = bar("Ground", p[0] - z * 7, p[3] - z * 7, 5, .anodizedBlack)
        let a = bar("Crank", p[0], p[1], 4, .garnetMetallic)
        let b = bar("Coupler", p[1] + z * 6, p[2] + z * 6, 4, .turnedBrass)
        let c = bar("Rocker", p[3], p[2], 4, .cobaltMetallic)
        let pins = p.indices.map { i in
            bar("Pivot \(i + 1)", p[i] - z * (i == 0 || i == 3 ? 10.0 : 3.0), p[i] + z * (i == 0 || i == 3 ? 3.0 : 9.0), 5, .turnedSteel)
        }
        func hinge(_ i: Int, _ from: CADID?, _ to: CADID) -> AssemblyMechanism.Constraint {
            .init(kind: .hinge, a: .init(body: from, point: p[i], axis: [0, 0, 1]), b: .init(body: to, point: p[i], axis: [0, 0, 1]))
        }
        package.manifest.mechanism = .init(
            groups: [.init(name: "Crank", bodies: [a, pins[1]]), .init(name: "Coupler", bodies: [b]), .init(name: "Rocker", bodies: [c, pins[2]])],
            constraints: [hinge(0, nil, a), hinge(1, a, b), hinge(2, b, c), hinge(3, nil, c)],
            study: .init(drivers: [.init(constraint: 1)], tracer: .init(body: c, point: p[2]), inputRadiusMM: design.crankMM))
        _ = try await doc.evaluateMCPModel(at: revision, preview: preview) { history in
            let candidate = try await history.prepare(package)
            guard candidate.result.active.count == 8 else { throw MCPFailure("Could not build every link.") }
            return candidate
        }
        if !preview { doc.fit() }
    }
}

extension MacCadMCP {
    static let synthesisTool = tool("synthesize_linkage", """
        Rank up to three planar crank-rockers for an exact angular stroke. Pin clearance is a conservative
        center spacing less 10% of the base. Torque samples every 2° against constant output resistance.
        No solid interference or inertia check. Omit buildRank to search. Pass one-based buildRank with
        the same inputs to build in a blank document. preview:true dry-runs the build.
        """, ["revision": integer, "strokeDegrees": number, "groundMM": number, "maxCrankMM": number,
              "minTransmissionDegrees": number, "resistingNM": number, "clearanceMM": number,
              "objective": choice(LinkageSynthesis.Objective.self), "buildRank": integer, "preview": boolean],
        requiring: ["revision"])

    func synthesizeLinkage(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        var r = LinkageSynthesis.Request()
        r.strokeDegrees = try args.optional("strokeDegrees") ?? r.strokeDegrees
        r.groundMM = try args.optional("groundMM") ?? r.groundMM
        r.maxCrankMM = try args.optional("maxCrankMM") ?? r.maxCrankMM
        r.minTransmissionDegrees = try args.optional("minTransmissionDegrees") ?? r.minTransmissionDegrees
        r.resistingNM = try args.optional("resistingNM") ?? r.resistingNM
        r.clearanceMM = try args.optional("clearanceMM") ?? r.clearanceMM
        r.objective = try args.optional("objective") ?? r.objective
        let designs = try await Self.runDetached { [r] in try LinkageSynthesis.search(r) }
        try requireRevision(args, in: doc)
        let preview = try args.optional("preview") ?? false
        if let rank: Int = try args.optional("buildRank") {
            guard rank > 0, rank <= designs.count else { throw MCPFailure("Choose an available design rank.") }
            try await LinkageSynthesis.install(designs[rank - 1], in: doc, revision: revision, preview: preview)
        }
        return ["revision": doc.part.package.manifest.revision, "request": try json(r),
                "candidates": try json(designs), "preview": preview, "torqueStepDegrees": 2]
    }
}

struct SynthesisEditor: View {
    let document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var input = LinkageSynthesis.Request()
    @State private var options: [LinkageSynthesis.Design] = []
    @State private var message = ""
    @State private var busy = false
    @State private var angle = 0.0
    private var blank: Bool { document.part.package.manifest.features.isEmpty }

    private static let inputFields: [(String, WritableKeyPath<LinkageSynthesis.Request, Double>)] = [
        ("Stroke (°)", \.strokeDegrees), ("Pivot spacing (mm)", \.groundMM), ("Crank limit (mm)", \.maxCrankMM),
        ("Min transmission (°)", \.minTransmissionDegrees), ("Output load (Nm)", \.resistingNM), ("Pin clearance (mm)", \.clearanceMM)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Synthesize Linkage", systemImage: "compass.drawing").font(.title2.bold())
            Text("Design a crank that turns continuously and swings a rocker through a specified angle.")
            HStack(alignment: .top, spacing: 24) {
                Form {
                    ForEach(Self.inputFields, id: \.0) { name, key in
                        TextField(name, value: $input[dynamicMember: key], format: .number).textFieldStyle(.roundedBorder)
                    }
                    CasePicker("Optimize", selection: $input.objective, label: \.title)
                    Button("Find designs", action: search).buttonStyle(.borderedProminent)
                }.frame(width: 280)
                VStack(alignment: .leading) {
                    HStack {
                        Text("Crank").font(.headline)
                        Slider(value: $angle, in: 0...360)
                        Text("\(angle, specifier: "%.0f")°").monospacedDigit()
                    }
                    ForEach(options.indices, id: \.self) { card(options[$0]) }
                    if !blank { Text("Build a design in a new, empty part.").foregroundStyle(.secondary) }
                    if !message.isEmpty { Text(message).foregroundStyle(.orange) }
                }.frame(width: 438)
            }.disabled(busy)
            Spacer()
            Text("Static output load · peak sampled every 2° · pin spacing only. Check collisions and loads before fabrication.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
        }.padding(22).frame(width: 800, height: 540).onAppear(perform: search).onChange(of: input) { options = []; message = "" }
    }

    private func search() {
        let request = input; busy = true; options = []
        Task {
            defer { busy = false }
            do {
                options = try await Task.detached { try LinkageSynthesis.search(request) }.value
                message = options.isEmpty ? "No matches. Increase crank length or relax the angle limit." : ""
            } catch { message = error.localizedDescription }
        }
    }

    private func card(_ d: LinkageSynthesis.Design) -> some View {
        HStack {
            Canvas { ctx, size in
                let k = min(size.width / 3.4, size.height / 2.4) / d.groundMM
                let dots = d.points(angle * .pi / 180).map { CGPoint(x: size.width * 0.4 + $0.x * k, y: size.height * 0.66 - $0.y * k) }
                for i in 0...3 {
                    ctx.strokeLine(dots[i], dots[(i + 1) % 4], color: [Color.red, .orange, .blue, .secondary][i], width: 4)
                    ctx.fill(.circle(center: dots[i], radius: 3), with: .color(.primary))
                }
            }.frame(width: 132, height: 95)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(d.peakTorqueNM, specifier: "%.3f") Nm peak").font(.headline)
                Text("Crank \(d.crankMM, specifier: "%.1f") · Rod \(d.couplerMM, specifier: "%.1f") mm")
                Text("Rocker \(d.rockerMM, specifier: "%.1f") mm · μ ≥ \(d.minTransmissionDegrees, specifier: "%.1f")°")
                Text("Pin gap ≥ \(d.pinClearanceMM, specifier: "%.2f") mm")
            }.font(.caption.monospacedDigit())
            Spacer()
            Button("Build") {
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await LinkageSynthesis.install(d, in: document, revision: document.part.package.manifest.revision, preview: false)
                        dismiss()
                    } catch { message = error.localizedDescription }
                }
            }.disabled(!blank)
        }.padding(.horizontal, 10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}
