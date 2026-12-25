import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// MOD-70. Translating roller. Derivatives are per radian in rotor coordinates.
enum CamDesigner {
    typealias P = SIMD2<Double>
    enum Kind: String, CaseIterable, Codable, Sendable {
        case disk, groove
        var title: String { self == .disk ? "Disk" : "Face groove" }
    }
    struct Track: Codable, Equatable, Sendable {
        var kind: Kind = .disk
        var pitchRadiusMM = 26.0, rollerRadiusMM = 4.0, liftMM = 12.0
        var delay = 0.0, rise = 100.0, dwell = 60.0, fall = 120.0
        var end: Double { delay + rise + dwell + fall }
        var keys: [CompoundMotion.Key] {
            var result = [CompoundMotion.Key(phase: 0, value: 0)]
            for (p, v) in [(delay, 0.0), (delay + rise, liftMM), (delay + rise + dwell, liftMM), (end, 0), (360, 0)]
            where p > result.last!.phase {
                result.append(.init(phase: p, value: v))
            }
            return result
        }
        var offset: Double { rollerRadiusMM + (kind == .groove ? 0.18 : 0.04) }
        var radius: Double { pitchRadiusMM + liftMM + (kind == .groove ? offset + 3 : -offset) }
    }
    struct Request: Codable, Equatable, Sendable {
        var rpm = 40.0, pressureLimit = 35.0, accelerationLimit = 3000.0
        var tracks = [Track()]
    }
    struct Sample: Codable, Sendable {
        let degrees, liftMM, velocityMMs, accelerationMMs2, pressureDegrees, curvaturePerMM: Double
        let pitch, inner, outer: P
        let tangent: P
        func point(_ d: Double) -> P { d > 0 ? outer : inner }
        func derivative(_ d: Double) -> P { tangent * (1 + d * curvaturePerMM) }
    }
    struct Report: Codable, Sendable {
        let maxVelocityMMs, maxAccelerationMMs2, maxPressureDegrees, minOffsetFactor, maxProfileErrorMM: Double
        let warnings: [String]
    }
    struct Shape: Sendable {
        let track: Track
        let report: Report
        let samples: [Sample]
        let curves: [Curve]
    }
    struct Design: Sendable {
        let request: Request
        let shapes: [Shape]
        var valid: Bool { shapes.allSatisfy { $0.report.warnings.isEmpty } }
    }

    static func solve(_ input: Request) throws -> Design {
        guard (1...4).contains(input.tracks.count), (0.1...2000).contains(input.rpm),
            (5...60).contains(input.pressureLimit), (1...1e7).contains(input.accelerationLimit)
        else {
            throw MCPFailure("Use 1–4 tracks, 0.1–2000 rpm, 5–60° pressure limit and 1–10,000,000 mm/s² acceleration limit.")
        }
        return try Design(request: input, shapes: input.tracks.map { try build($0, input) })
    }

    private static func build(_ t: Track, _ input: Request) throws -> Shape {
        guard (12...150).contains(t.pitchRadiusMM), (2...15).contains(t.rollerRadiusMM),
            t.pitchRadiusMM - t.offset >= 7, (0.2...100).contains(t.liftMM),
            (20...315).contains(t.rise), (20...315).contains(t.fall),
            (0...320).contains(t.dwell), (0...320).contains(t.delay), t.end <= 360,
            [t.dwell, t.delay, 360 - t.end].allSatisfy({ $0 == 0 || $0 >= 1 })
        else {
            throw MCPFailure(
                "Use a 12–150 mm pitch radius at least 7 mm above the roller offset, 2–15 mm roller, 0.2–100 mm lift, rise and return ≥20° and dwells of zero or ≥1°. Keep the cycle within 360°."
            )
        }
        let keys = t.keys
        var samples = [Sample]()
        var curves = [Curve]()
        var maxError = 0.0
        let offsets = t.kind == .groove ? [-t.offset, t.offset] : [-t.offset]
        let spans = (1..<keys.count).map { keys[$0].phase - keys[$0 - 1].phase }
        var counts = spans.indices.map { Int(ceil(spans[$0] / 9)) + (keys[$0].value == keys[$0 + 1].value ? 0 : 7) }
        // Keep topology stable for edits while preserving every timing knot.
        while counts.reduce(0, +) < 60 {
            func step(_ i: Int) -> Double { spans[i] / Double(counts[i]) }
            if let i = counts.indices.max(by: { step($0) < step($1) }) { counts[i] += 1 }
        }
        var loops = offsets.map { _ in [Curve]() }
        for i in spans.indices {
            let start = keys[i]
            let end = keys[i + 1]
            let span = spans[i]
            func at(_ u: Double) -> Sample {
                let delta = end.value - start.value
                let beta = span * .pi / 180
                let theta = u == 1 ? end.phase : start.phase + span * u
                let lift = u == 1 ? end.value : start.value + delta * u * u * (3 - 2 * u)
                let v = delta * 6 * u * (1 - u) / beta
                let a = delta * 6 * (1 - 2 * u) / (beta * beta)
                let angle = theta == 360 ? 0 : theta * .pi / 180
                let e = P(sin(angle), cos(angle))
                let tangent = P(e.y, -e.x)
                let r = t.pitchRadiusMM + lift
                let len = hypot(r, v)
                let normal = (r * e - v * tangent) / len
                let curvature = (r * r + 2 * v * v - r * a) / (len * len * len)
                let omega = input.rpm * .pi / 30
                return Sample(
                    degrees: theta, liftMM: lift, velocityMMs: v * omega, accelerationMMs2: a * omega * omega,
                    pressureDegrees: atan2(abs(v), r) * 180 / .pi, curvaturePerMM: curvature,
                    pitch: r * e, inner: r * e - t.offset * normal, outer: r * e + t.offset * normal,
                    tangent: v * e + r * tangent)
            }
            // Keep both one-sided accelerations at phase boundaries.
            let n = 2 * Int(ceil(span))
            for k in 0...n { samples.append(at(Double(k) / Double(n))) }
            // Hermite fit to the roller-normal offset locus.
            let m = Double(counts[i])
            let scale = span * .pi / (540 * m)
            for j in 0..<counts[i] {
                let first = at(Double(j) / m)
                let last = at(Double(j + 1) / m)
                for (l, d) in offsets.enumerated() {
                    let p = first.point(d)
                    let q = last.point(d)
                    let c1 = p + scale * first.derivative(d)
                    let c2 = q - scale * last.derivative(d)
                    loops[l].append(.spline(start: p, control1: c1, control2: c2, end: q))
                    for k in 1...7 {
                        let u = Double(k) / 8
                        let v = 1 - u
                        let x = (v * v * v) * p + (3 * v * v * u) * c1
                        let y = (u * u * u) * q + (3 * v * u * u) * c2
                        maxError = max(maxError, simd_distance(x + y, at((Double(j) + u) / m).point(d)))
                    }
                }
            }
        }
        curves = loops.flatMap { $0 }
        let speed = samples.map { abs($0.velocityMMs) }.max()!
        let accel = samples.map { abs($0.accelerationMMs2) }.max()!
        let pressure = samples.map(\.pressureDegrees).max()!
        let factor = samples.map { s in offsets.map { 1 + $0 * s.curvaturePerMM }.min()! }.min()!
        var warnings = [String]()
        if factor <= 0.02 { warnings.append("Undercut risk. Use a smaller roller or longer rise and return.") }
        if pressure > input.pressureLimit { warnings.append("Pressure angle exceeds limit. Increase the pitch radius.") }
        if accel > input.accelerationLimit { warnings.append("Acceleration exceeds limit. Lower the shaft rpm.") }
        if maxError > 0.015 { warnings.append("Profile error exceeds 0.015 mm. Lengthen rise and return.") }
        let report = Report(
            maxVelocityMMs: speed, maxAccelerationMMs2: accel, maxPressureDegrees: pressure,
            minOffsetFactor: factor, maxProfileErrorMM: maxError, warnings: warnings)
        return Shape(track: t, report: report, samples: samples, curves: curves)
    }
}

extension CamDesigner {
    private struct Stock {
        var name: String, contours: [Curve], offset: Double, depth: Double, finish: BodyAppearancePreset
        var plane: DatumPlane = .xy
    }
    private static func stock(_ design: Design) -> [Stock] {
        func ring(_ r: Double, _ y: Double = 0) -> Curve { .circle(center: P(0, y), radius: r) }
        func rect(_ x: Double, _ low: Double, _ high: Double) -> [Curve] {
            let v = [P(-x, low), P(x, low), P(x, high), P(-x, high)]
            return v.indices.map { Curve.line(v[$0], v[($0 + 1) % 4]) }
        }
        var parts = [
            Stock(
                name: "Drive arbor", contours: [ring(3.85), ring(1.8)], offset: -6,
                depth: Double(design.shapes.count) * 20 + 4, finish: .turnedSteel)
        ]
        for (i, s) in design.shapes.enumerated() {
            let t = s.track
            let y = t.pitchRadiusMM
            let z = Double(i) * 20
            let n = String(i + 1)
            let face = t.kind == .disk ? s.curves : [ring(t.radius)]
            parts.append(
                Stock(
                    name: "Cam " + n, contours: face + [ring(4)], offset: z, depth: 8,
                    finish: i.isMultiple(of: 2) ? .turnedBrass : .cobaltMetallic))
            let base = t.kind == .disk ? z + 1 : z + 4
            parts.append(
                Stock(
                    name: "Roller " + n, contours: [ring(t.rollerRadiusMM, y), ring(1.15, y)], offset: base,
                    depth: z + 9 - base, finish: .garnetMetallic))
            parts.append(
                Stock(name: "Spindle " + n, contours: [ring(1, y)], offset: base, depth: z + 14 - base, finish: .turnedSteel))
            let guide = y + t.liftMM + t.rollerRadiusMM + 11
            parts.append(
                Stock(
                    name: "Lifter " + n, contours: rect(3, y - 3, guide + 12) + [ring(1.15, y)], offset: z + 10, depth: 3,
                    finish: .ceramicIvory))
            parts.append(
                Stock(
                    name: "Guide " + n, contours: rect(6, z + 7, z + 16) + rect(3.25, z + 9.75, z + 13.25),
                    offset: -guide, depth: 6, finish: .anodizedBlack, plane: .xz))
        }
        return parts
    }
    private static func channel(_ s: Shape, _ i: Int) -> Stock {
        Stock(name: "Channel \(i+1)", contours: s.curves, offset: Double(i) * 20 + 3, depth: 6, finish: .default)
    }
    static func read(_ manifest: PartManifest) -> Request? {
        let features = manifest.features
        guard let joints = manifest.compoundMotion?.joints, (2...5).contains(joints.count),
            joints.first?.name == "Camshaft", manifest.bodies.count == 1 + (joints.count - 1) * 5,
            features.count >= 2 + 10 * (joints.count - 1),
            features.allSatisfy({ $0.expressions.isEmpty && $0.enabled })
        else { return nil }
        var tracks = [Track]()
        for i in 0..<(joints.count - 1) {
            guard case .sketch(let roller) = features[4 + 10 * i].parameters,
                case .circle(let center, let radius)? = roller.entities.first?.curve,
                case .sketch(let face) = features[2 + 10 * i].parameters,
                let keys = joints[i + 1].track,
                let high = keys.firstIndex(where: { $0.value > 0 }), high > 0,
                let low = keys.lastIndex(where: { $0.value > 0 }), low + 1 < keys.count
            else { return nil }
            let t = Track(
                kind: face.entities.count == 2 ? .groove : .disk,
                pitchRadiusMM: center.y, rollerRadiusMM: radius, liftMM: keys[high].value,
                delay: keys[high - 1].phase, rise: keys[high].phase - keys[high - 1].phase,
                dwell: keys[low].phase - keys[high].phase, fall: keys[low + 1].phase - keys[low].phase)
            guard t.keys == keys else { return nil }
            tracks.append(t)
        }
        let input = Request(tracks: tracks)
        guard let design = try? solve(input) else { return nil }
        var expected = stock(design)
        for (i, s) in design.shapes.enumerated() where s.track.kind == .groove { expected.append(channel(s, i)) }
        guard features.count == 2 * expected.count else { return nil }
        for (i, p) in expected.enumerated() {
            guard case .sketch(let sketch) = features[2 * i].parameters, sketch.entities.map(\.curve) == p.contours,
                sketch.constraints.isEmpty, sketch.planeOffset == p.offset,
                case .extrude(let extrusion) = features[2 * i + 1].parameters,
                features[2 * i + 1].name == p.name, extrusion.distance == p.depth
            else { return nil }
        }
        return input
    }
    @MainActor static func install(_ design: Design, in doc: SceneDocument, revision: UInt64, preview: Bool) async throws {
        var package = doc.part.package
        let initial = package.manifest
        let new = initial.features.isEmpty
        guard doc.canStartFeature, design.valid else {
            throw MCPFailure("Finish the current operation and resolve cam warnings.")
        }
        guard new ? initial.compoundMotion == nil : read(initial)?.tracks.map(\.kind) == design.request.tracks.map(\.kind)
        else {
            throw MCPFailure("Build in an empty part or update a generated cam set of the same track count and types.")
        }
        let parts = stock(design)
        func add(_ item: Stock, index: Int, cut: BodyVersion? = nil) {
            let i = index * 2
            var entities = item.contours.map { SketchEntity($0) }
            if !new, case .sketch(let old) = initial.features[i].parameters {
                for j in entities.indices { entities[j] = SketchEntity(item.contours[j], id: old.entities[j].id) }
            }
            let sketch = SketchParameters(
                frame: SketchFrame(item.plane), draft: .init(entities: entities), planeOffset: item.offset)
            let extrude = ExtrudeParameters(distance: item.depth, mode: cut == nil ? .newBody : .cut)
            if new {
                let f = Feature(.sketch(sketch), inputs: [.datum(item.plane)], name: item.name + " profile")
                var inputs: [FeatureInput] = [.profile(f.id)]
                if let cut { inputs.append(.target(cut)) }
                package.manifest.features += [f, Feature(.extrude(extrude), inputs: inputs, name: item.name)]
            } else {
                package.manifest.features[i].parameters = .sketch(sketch)
                package.manifest.features[i + 1].parameters = .extrude(extrude)
            }
        }
        for (i, p) in parts.enumerated() { add(p, index: i) }
        if new { package = try await PartEvaluator(geometry: doc.geometry).evaluate(package).package }
        var ids = [CADID]()
        for (i, p) in parts.enumerated() {
            guard let id = package.manifest.features[2 * i + 1].outputs.first?.bodyId else {
                throw MCPFailure("Could not form \(p.name). Increase pitch radius.")
            }
            ids.append(id)
            if new, let j = package.manifest.bodies.firstIndex(where: { $0.id == id }) {
                package.manifest.bodies[j] = BodyRecord(id: id, name: p.name, appearance: p.finish)
            }
        }
        var driver = [ids[0]]
        var slides = [CompoundMotion.Joint]()
        var next = parts.count
        for (i, s) in design.shapes.enumerated() {
            let slot = 1 + 5 * i
            driver.append(ids[slot])
            slides.append(
                .init(
                    name: "Follower \(i+1)", axis: [0, 1, 0], pivot: .zero, ratios: [1, 0, 0], linear: true,
                    bodies: Array(ids[(slot + 1)...(slot + 3)]), track: s.track.keys))
            if s.track.kind == .groove {
                add(channel(s, i), index: next, cut: BodyVersion(ids[slot], package.manifest.features[2 * slot + 1].id))
                next += 1
            }
        }
        package.manifest.compoundMotion = CompoundMotion(
            joints: [
                .init(name: "Camshaft", axis: [0, 0, 1], pivot: .zero, ratios: [1, 0, 0], linear: false, bodies: driver)
            ] + slides)
        _ = try await doc.evaluateMCPModel(at: revision, preview: preview) { history in
            let candidate = try await history.prepare(package)
            guard Set(candidate.result.active.keys) == Set(ids),
                package.manifest.features.allSatisfy({ candidate.result.states[$0.id] == .valid })
            else {
                throw MCPFailure("Cam geometry failed to rebuild. Increase the pitch radius or return angle.")
            }
            return candidate
        }
        if !preview { doc.fit() }
    }
}

extension MacCadMCP {
    static var camDesignerTool: Tool {
        let row = modelingObject(
            [
                "kind": choice(CamDesigner.Kind.self), "pitchRadiusMM": number, "rollerRadiusMM": number,
                "liftMM": number, "delay": number, "rise": number, "dwell": number, "fall": number,
            ], requiring: [])
        return tool(
            "design_cam",
            """
            Design 1–4 roller cams on a common shaft. Defaults disk, 26 mm pitch, 4 mm roller radius, 12 mm lift,
            delay 0°, rise 100°, dwell 60°, fall 120°. Remainder is low dwell. Omit tracks to reuse a cam set or defaults.
            detailTrack (1-based) returns sampled contact and one-sided acceleration. Pressure limit in degrees,
            acceleration in mm/s². preview dry runs, build requires a blank part, update keeps track count and types.
            Speed and limits are study inputs. Sampled profile screening only. Check actual loads and fits separately.
            """,
            [
                "revision": integer, "action": choice(["analyze", "preview", "build", "update"]),
                "rpm": number, "pressureLimit": number, "accelerationLimit": number,
                "tracks": array(row, min: 1, max: 4), "detailTrack": integer,
            ], requiring: ["revision", "action"])
    }

    func designCam(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let manifest = doc.part.package.manifest
        let saved = CamDesigner.read(manifest)
        var request = saved ?? CamDesigner.Request()
        request.rpm = try args.optional("rpm") ?? request.rpm
        request.pressureLimit = try args.optional("pressureLimit") ?? request.pressureLimit
        request.accelerationLimit = try args.optional("accelerationLimit") ?? request.accelerationLimit
        if args.has("tracks") {
            request.tracks = try args.array("tracks").map { raw in
                guard let object = raw as? Object else { throw MCPFailure("Expected a cam track object.") }
                let row = Arguments(values: object)
                try row.requireKeys(
                    ["kind", "pitchRadiusMM", "rollerRadiusMM", "liftMM", "delay", "rise", "dwell", "fall"],
                    "Unknown cam track field.")
                var t = CamDesigner.Track()
                t.kind = try row.optional("kind") ?? t.kind
                t.pitchRadiusMM = try row.optional("pitchRadiusMM") ?? t.pitchRadiusMM
                t.rollerRadiusMM = try row.optional("rollerRadiusMM") ?? t.rollerRadiusMM
                t.liftMM = try row.optional("liftMM") ?? t.liftMM
                t.delay = try row.optional("delay") ?? t.delay
                t.rise = try row.optional("rise") ?? t.rise
                t.dwell = try row.optional("dwell") ?? t.dwell
                t.fall = try row.optional("fall") ?? t.fall
                return t
            }
        }
        let design = try CamDesigner.solve(request)
        let action: String = try args.required("action")
        var result: Object = [
            "request": try json(request), "reports": try json(design.shapes.map(\.report)),
            "withinLimits": design.valid, "generatedSet": saved != nil,
            "motionKeys": try json(request.tracks.map(\.keys)),
        ]
        if let detail: Int = try args.optional("detailTrack") {
            guard (1...design.shapes.count).contains(detail) else {
                throw MCPFailure("Select a track from 1 through the track count.")
            }
            result["samples"] = try json(design.shapes[detail - 1].samples)
        }
        if action != "analyze" {
            guard
                action == "preview" || (action == "build" && manifest.features.isEmpty)
                    || (action == "update" && saved != nil)
            else {
                throw MCPFailure("Build in an empty part or update a generated cam set.")
            }
            try await CamDesigner.install(design, in: doc, revision: manifest.revision, preview: action == "preview")
        }
        result["revision"] = doc.part.package.manifest.revision
        return result
    }
}

struct CamDesignerEditor: View {
    let document: SceneDocument
    @State private var request: CamDesigner.Request
    @State private var selection = 0
    @State private var angle = 0.0
    @State private var chart = 0
    @State private var message = ""
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss
    private let updating: Bool, canBuild: Bool

    init(document: SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        let old = CamDesigner.read(manifest)
        _request = State(initialValue: old ?? .init())
        updating = old != nil
        canBuild = updating || manifest.features.isEmpty
    }
    @ViewBuilder private var fields: some View {
        if let track = $request.tracks.safeItem(selection) {
            Form {
                CasePicker("Profile", selection: track.kind, label: \.title).disabled(updating)
                TextField("Pitch radius (mm)", value: track.pitchRadiusMM, format: .number)
                TextField("Roller radius (mm)", value: track.rollerRadiusMM, format: .number)
                TextField("Lift (mm)", value: track.liftMM, format: .number)
                Divider()
                TextField("Delay (°)", value: track.delay, format: .number)
                TextField("Rise (°)", value: track.rise, format: .number)
                TextField("High dwell (°)", value: track.dwell, format: .number)
                TextField("Return (°)", value: track.fall, format: .number)
                Text("Final dwell \(360-track.wrappedValue.end,specifier:"%.1f")°").foregroundStyle(.secondary)
                Divider()
                TextField("Shaft (rpm)", value: $request.rpm, format: .number)
                TextField("Max pressure angle (°)", value: $request.pressureLimit, format: .number)
                TextField("Max accel. (mm/s²)", value: $request.accelerationLimit, format: .number)
            }.textFieldStyle(.roundedBorder).frame(width: 265)
        }
    }
    private var header: some View {
        HStack {
            Label("Cam Designer", systemImage: "gearshape.2").font(.title2.bold())
            Spacer()
            Picker("Track", selection: $selection) {
                ForEach(request.tracks.indices, id: \.self) { i in Text("\(i+1)").tag(i) }
            }.pickerStyle(.segmented).frame(width: 210)
            Button("Add track", systemImage: "plus") {
                request.tracks.append(.init(kind: .groove, delay: 60))
                selection = request.tracks.count - 1
            }.disabled(updating || request.tracks.count >= 4)
            Button("Remove", systemImage: "minus") {
                let old = selection
                selection = 0
                request.tracks.remove(at: old)
            }.disabled(updating || request.tracks.count == 1)
        }
    }
    private func plot(_ d: CamDesigner.Design) -> some View {
        let s = d.shapes[selection]
        let r = s.report
        return VStack(alignment: .leading, spacing: 9) {
            CamTrace(shape: s, angle: angle).frame(height: 220)
            HStack {
                Text("Shaft")
                Slider(value: $angle, in: 0...360)
                Text("\(angle,specifier:"%.1f")°").frame(width: 64)
            }
            Picker("Metric", selection: $chart) {
                Text("Lift").tag(0)
                Text("Velocity").tag(1)
                Text("Acceleration").tag(2)
                Text("Pressure").tag(3)
            }.pickerStyle(.segmented).labelsHidden()
            CamChart(design: d, selection: selection, angle: angle, metric: chart).frame(height: 86)
            Text(
                "Peak  \(r.maxPressureDegrees,specifier:"%.1f")°   ·   \(r.maxVelocityMMs,specifier:"%.1f") mm/s   ·   \(r.maxAccelerationMMs2,specifier:"%.0f") mm/s²"
            )
            .font(.callout.bold())
            if let i = d.shapes.firstIndex(where: { !$0.report.warnings.isEmpty }) {
                Text("Track \(i+1) · " + d.shapes[i].report.warnings.joined(separator: " ")).foregroundStyle(.orange)
            } else {
                Text(
                    "Profile error \(r.maxProfileErrorMM,specifier:"%.4f") mm · Offset factor \(r.minOffsetFactor,specifier:"%.2f")"
                ).foregroundStyle(.secondary)
            }
        }.monospacedDigit()
    }
    var body: some View {
        let solution = Result { try CamDesigner.solve(request) }
        VStack(alignment: .leading, spacing: 12) {
            header
            HStack(alignment: .top, spacing: 24) {
                fields
                Group {
                    switch solution {
                    case .success(let d): plot(d)
                    case .failure(let error): Text(error.localizedDescription).foregroundStyle(.orange)
                    }
                }.frame(width: 470, alignment: .leading)
            }
            Spacer(minLength: 0)
            if !message.isEmpty { Text(message).foregroundStyle(.orange).lineLimit(2) }
            if !canBuild {
                Text("Build in an empty part or reopen an unmodified cam set to update it.").foregroundStyle(.secondary)
            }
            HStack {
                Text("Cubic motion · Sampled geometry only · Check loads and running fits separately.").font(.caption)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(updating ? "Update cams" : "Build cams") {
                    guard let design = try? solution.get() else { return }
                    let revision = document.part.package.manifest.revision
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await CamDesigner.install(design, in: document, revision: revision, preview: false)
                            dismiss()
                        } catch { message = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).disabled(!canBuild || (try? solution.get().valid) != true)
            }
        }.disabled(busy).padding(22).frame(width: 810, height: 625)
            .onChange(of: request) { message = "" }.interactiveDismissDisabled(busy)
    }
}

private let camColors: [Color] = [.orange, .cyan, .pink, .mint]

private struct CamTrace: View {
    let shape: CamDesigner.Shape
    let angle: Double
    var body: some View {
        Canvas { ctx, size in
            let t = shape.track
            let a = angle * .pi / 180
            let reach = t.pitchRadiusMM + t.liftMM + t.offset + 3
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let k = (size.height - 14) / (2 * reach)
            func point(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: center.x + k * (p.x * cos(a) - p.y * sin(a)), y: center.y - k * (p.x * sin(a) + p.y * cos(a)))
            }
            func curve(_ field: KeyPath<CamDesigner.Sample, SIMD2<Double>>) -> Path {
                Path { path in
                    path.addLines(shape.samples.map { point($0[keyPath: field]) })
                    path.closeSubpath()
                }
            }
            let dark = Color(red: 0.04, green: 0.09, blue: 0.16)
            let inner = curve(\.inner)
            if t.kind == .groove {
                ctx.fill(.circle(center: center, radius: k * t.radius), with: .color(.blue.opacity(0.6)))
                ctx.fill(curve(\.outer), with: .color(dark))
                ctx.stroke(curve(\.outer), with: .color(.cyan))
            }
            ctx.fill(
                inner,
                with: .linearGradient(
                    .init(colors: [.orange, .brown]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            ctx.stroke(inner, with: .color(.yellow), lineWidth: 1.3)
            ctx.stroke(curve(\.pitch), with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            ctx.fill(.circle(center: center, radius: 4 * k), with: .color(dark))
            ctx.strokeLine(center, point([0, t.pitchRadiusMM - t.offset]), color: .white.opacity(0.7), width: 1.5)
            let lift = shape.samples.min { abs($0.degrees - angle) < abs($1.degrees - angle) }!.liftMM
            let roller = CGPoint(x: center.x, y: center.y - k * (t.pitchRadiusMM + lift))
            ctx.strokeLine(roller, CGPoint(x: center.x, y: 0), color: .white, width: 3)
            ctx.fill(.circle(center: roller, radius: k * t.rollerRadiusMM), with: .color(.red))
            ctx.stroke(.circle(center: roller, radius: k * t.rollerRadiusMM), with: .color(.white))
            ctx.draw(
                Text(String(format: "%.2f mm", lift)).foregroundStyle(.white).bold(), at: CGPoint(x: 20, y: 22),
                anchor: .leading)
            ctx.draw(Text("Roller lift").foregroundStyle(.white.opacity(0.72)), at: CGPoint(x: 20, y: 40), anchor: .leading)
        }.background(Color(red: 0.04, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 13))
    }
}

private struct CamChart: View {
    let design: CamDesigner.Design
    let selection: Int
    let angle: Double
    let metric: Int
    var body: some View {
        Canvas { ctx, size in
            let fields: [KeyPath<CamDesigner.Sample, Double>] = [
                \.liftMM, \.velocityMMs, \.accelerationMMs2, \.pressureDegrees,
            ]
            let f = fields[metric]
            let all = design.shapes.flatMap { $0.samples.map { $0[keyPath: f] } }
            let lo = min(0, all.min() ?? 0)
            let hi = max(0.000001, all.max() ?? 1)
            func pt(_ x: Double, _ y: Double) -> CGPoint {
                .init(x: size.width * x / 360, y: 8 + (size.height - 16) * (hi - y) / (hi - lo))
            }
            for i in 1...3 {
                ctx.strokeLine(pt(Double(i * 90), lo), pt(Double(i * 90), hi), color: .white.opacity(0.12), width: 1)
            }
            ctx.strokeLine(pt(0, 0), pt(360, 0), color: .white.opacity(0.4), width: 1)
            for (i, s) in design.shapes.enumerated() {
                let path = Path { $0.addLines(s.samples.map { pt($0.degrees, $0[keyPath: f]) }) }
                ctx.stroke(
                    path, with: .color(camColors[i].opacity(selection == i ? 1 : 0.58)), lineWidth: selection == i ? 2.5 : 1.5
                )
            }
            ctx.strokeLine(pt(angle, lo), pt(angle, hi), color: .white, width: 1)
        }.background(Color(red: 0.04, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 8))
    }
}
