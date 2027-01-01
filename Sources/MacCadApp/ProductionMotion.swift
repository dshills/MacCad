import Charts
import MacCadCore
import MacCadSketch
import SwiftUI

/// MOD-172. Resolve a real pair at nominal geometry once per pose. Each production
/// trial contributes one signed, common clearance offset across these samples.
/// The result neither re-solves deformed geometry nor certifies between samples.
struct ProductionMotion: Codable, Equatable, Sendable {
    var bodyIDs: [CADID]
    var samples = 9
    var motionID: CADID?
    var axis: AssemblyJoint.Axis?
    var start = 0.0
    var end = 1.0
    var minimumClearanceMM = 0.0

    // Pre-fill from the first applicable drive requirement when enabling the
    // motor. One-tooth windows need a pitch calculation, so leave them alone.
    @MainActor static func savedMotor(in part: PartEvaluation) -> Self? {
        guard let checks = try? MacCadMCP.storedChecks(part.package.manifest) else { return nil }
        for check in checks {
            guard let drive = check["drive"] as? MacCadMCP.Object,
                  drive["oneTooth"] as? Bool != true, let minimum = drive["minimumClearanceMM"] as? Double,
                  let ids: [CADID] = try? MacCadMCP.Arguments(values: drive).required("bodyIDs"),
                  ids.count == 2, ids.allSatisfy({ part.active[$0] != nil }) else { continue }
            return Self(bodyIDs: ids, samples: drive["samples"] as? Int ?? 9,
                        start: drive["startFraction"] as? Double ?? 0, end: drive["endFraction"] as? Double ?? 1,
                        minimumClearanceMM: minimum)
        }
        return nil
    }

    struct Sample: Codable, Equatable, Sendable {
        let position, gapMM, overlapMM3: Double
    }

    struct Inspection: Codable, Equatable, Sendable {
        struct Pose: Codable, Equatable, Sendable {
            let motionID: CADID
            let axis: AssemblyJoint.Axis?
            let target: Double
            let unit: String
        }
        let bodyIDs: [CADID]
        let minimumClearanceMM: Double
        let motorFraction: Double?
        let pose: Pose?
    }

    struct Envelope: Codable, Equatable, Sendable {
        let samples: [Sample]
        let unit: String
        let minimumGapMM, minimumClearanceMM: Double
        let hasOverlap: Bool
        let critical: Sample
        let criticalInspection: Inspection
        let coverage, assumption: String
    }

    @MainActor func measure(in part: PartEvaluation, geometry: GeometryService) async throws -> Envelope {
        guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the rebuild before sampling motion.") }
        guard bodyIDs.count == 2, bodyIDs[0] != bodyIDs[1] else { throw MCPFailure("Choose two different bodies.") }
        guard (2...61).contains(samples), start.isFinite, end.isFinite, start != end,
              minimumClearanceMM.isFinite, minimumClearanceMM >= 0 else {
            throw MCPFailure("Choose 2–61 poses, distinct endpoints and a nonnegative minimum gap.")
        }
        let first: EvaluatedBody, second: EvaluatedBody
        let unit: String
        let pose: (Double) -> [CADID: MotorDrive.Motion]
        if let motionID {
            let joint = try InteractiveMotion(id: motionID, in: part, coordinate: axis)
            guard joint.limits.contains(start), joint.limits.contains(end) else {
                throw MCPFailure("Both endpoints must lie within the saved motion limits.")
            }
            guard !joint.members.isDisjoint(with: bodyIDs) else {
                throw MCPFailure("Choose at least one body moved by the selected joint.")
            }
            func resolve(_ id: CADID) throws -> EvaluatedBody {
                guard let version = part.active[id], let body = part.assembledBody(version) else {
                    throw ClearanceReport.InputError.inactive(id)
                }
                return body
            }
            first = try resolve(bodyIDs[0])
            second = try resolve(bodyIDs[1])
            unit = joint.angular ? "rad" : "mm"
            pose = joint.pose(at:)
        } else {
            guard axis == nil, (0...1).contains(start), (0...1).contains(end) else {
                throw MCPFailure("Motor positions are fractions in 0–1. Omit the joint axis.")
            }
            let pair = try MacCadMCP.DrivePair(bodyIDs, in: part)
            guard !pair.motor.drive.clock.stalled else { throw MCPFailure("The saved motor is stalled.") }
            first = pair.first
            second = pair.second
            unit = "fraction"
            pose = pair.motor.pose(at:)
        }
        var readings: [Sample] = []
        for index in 0..<samples {
            try Task.checkCancellation()
            let value = index == samples - 1 ? end : start + (end - start) * Double(index) / Double(samples - 1)
            if let last = readings.last, start < end ? value <= last.position : value >= last.position {
                throw MCPFailure("Increase the motion range to sample distinct positions.")
            }
            let gap = try await geometry.clearance(between: first, and: second, in: pose(value))
            readings.append(Sample(position: value, gapMM: gap.distance, overlapMM3: gap.overlapVolume))
        }
        try Task.checkCancellation()
        guard let critical = readings.min(by: {
            if $0.overlapMM3 != $1.overlapMM3 { return $0.overlapMM3 > $1.overlapMM3 }
            return $0.gapMM < $1.gapMM
        }) else { throw MCPFailure("The motion returned no poses.") }
        let inspection = Inspection(bodyIDs: bodyIDs, minimumClearanceMM: minimumClearanceMM,
            motorFraction: motionID == nil ? critical.position : nil,
            pose: motionID.map { .init(motionID: $0, axis: axis, target: critical.position, unit: unit) })
        return Envelope(samples: readings, unit: unit, minimumGapMM: critical.gapMM,
                        minimumClearanceMM: minimumClearanceMM, hasOverlap: critical.overlapMM3 > 0,
                        critical: critical, criticalInspection: inspection, coverage: "sampledOnly",
                        assumption: "The signed stack deviation changes every sampled gap equally. Nominal overlap fails every trial. Travel between samples remains unchecked.")
    }
}

extension MacCadMCP {
    static var productionMotionSchema: Object {
        modelingObject(["bodyIDs": array(string, min: 2, max: 2, unique: true),
                        "samples": intRange(2...61), "motionID": string, "axis": choice(AssemblyJoint.Axis.self),
                        "start": number, "end": number, "minimumClearanceMM": numMin(0)],
                       requiring: ["bodyIDs", "samples", "start", "end", "minimumClearanceMM"])
    }
}

struct ProductionMotionEditor: View {
    let part: PartEvaluation
    @Binding var motion: ProductionMotion?
    @State private var filter = ""

    private struct Source: Identifiable {
        let motionID: CADID?
        let axis: AssemblyJoint.Axis?
        let name, unit: String
        let start, end: Double
        let moving: CADID
        var id: String { Self.key(motionID, axis) }
        static func key(_ id: CADID?, _ axis: AssemblyJoint.Axis?) -> String {
            (id?.description ?? "motor") + (axis?.rawValue ?? "")
        }
    }

    private var sources: [Source] {
        let manifest = part.package.manifest
        var result = [Source]()
        if let drive = manifest.motorDrive, let shaft = drive.stages.first?.body {
            result.append(.init(motionID: nil, axis: nil, name: "Motor drive", unit: "fraction",
                                start: 0, end: 1, moving: shaft))
        }
        for joint in manifest.assemblyJoints {
            for axis in joint.movableCoordinates {
                guard let coord = try? joint.coordinate(axis) else { continue }
                let name = joint.name + (axis.map { " · " + $0.rawValue } ?? "")
                let angular = axis?.isAngular ?? joint.kind.isAngular
                result.append(.init(motionID: joint.id, axis: axis, name: name, unit: angular ? "rad" : "mm",
                                    start: coord.minimum, end: coord.maximum, moving: joint.child.bodyID))
            }
        }
        for drive in manifest.screwDrives {
            guard let joint = try? InteractiveMotion(id: drive.id, in: part) else { continue }
            result.append(.init(motionID: drive.id, axis: nil, name: drive.name, unit: "rad",
                                start: joint.limits.lowerBound, end: joint.limits.upperBound, moving: joint.primary))
        }
        return result
    }

    private func select(_ source: Source?) {
        guard let source, let other = part.bodies.first(where: { $0.id != source.moving }) else {
            motion = nil
            return
        }
        if source.motionID == nil, let saved = ProductionMotion.savedMotor(in: part) {
            motion = saved
            return
        }
        motion = ProductionMotion(bodyIDs: [source.moving, other.id], samples: motion?.samples ?? 9,
                                  motionID: source.motionID, axis: source.axis, start: source.start, end: source.end,
                                  minimumClearanceMM: motion?.minimumClearanceMM ?? 0)
    }

    var body: some View {
        let choices = sources
        let current = motion.map { Source.key($0.motionID, $0.axis) }
        Group {
            Toggle("Check motion clearance", isOn: Binding(get: { motion != nil },
                                                           set: { select($0 ? choices.first : nil) }))
                .disabled(motion == nil && (choices.isEmpty || part.active.count < 2))
            if let request = Binding($motion) {
                Picker("Motion", selection: Binding(get: { current ?? "" }, set: { id in
                    select(choices.first { $0.id == id })
                })) {
                    ForEach(choices) { Text($0.name).tag($0.id) }
                    if let current, !choices.contains(where: { $0.id == current }) {
                        Text("Motion unavailable").tag(current)
                    }
                }
                let unit = choices.first { $0.id == current }?.unit ?? ""
                let names = BodyDisplayNames(part.package.manifest.bodies)
                let bodies = part.bodies
                if bodies.count > 20 { TextField("Filter pair by name", text: $filter) }
                ForEach(0..<2, id: \.self) { i in
                    Picker(i == 0 ? "First body" : "Second body", selection: Binding<CADID?>(
                        get: { request.wrappedValue.bodyIDs.dropFirst(i).first },
                        set: { id in
                            guard let id, request.wrappedValue.bodyIDs.count == 2 else { return }
                            request.wrappedValue.bodyIDs[i] = id
                        }
                    )) {
                        ForEach(bodies.filter { item in
                            request.wrappedValue.bodyIDs.contains(item.id) || filter.isEmpty ||
                                names.label(for: item.id).localizedCaseInsensitiveContains(filter)
                        }) { item in
                            Text(names.label(for: item.id)).tag(Optional(item.id))
                        }
                    }
                }
                DecimalTextField(title: "From (\(unit))", value: request.start)
                DecimalTextField(title: "To (\(unit))", value: request.end)
                Stepper("\(request.wrappedValue.samples) poses", value: request.samples, in: 2...61)
                DecimalTextField(title: "Minimum gap (mm)", value: request.minimumClearanceMM)
                Text("Choose a pair whose gap increases as the stack grows. Each trial shifts every sampled gap by the same amount.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if choices.isEmpty {
                Text("Save a motor or a moving joint to check a pair in motion.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ProductionMotionResult: View {
    let envelope: ProductionMotion.Envelope
    var modeledMinimumGapMM: Double? = nil
    @State private var selection: Double?

    private var selectedSample: ProductionMotion.Sample {
        guard let selection, let nearest = envelope.samples.min(by: {
            abs($0.position - selection) < abs($1.position - selection)
        }) else { return envelope.critical }
        return nearest
    }

    private var offset: Double {
        guard let modeledMinimumGapMM, !envelope.hasOverlap else { return 0 }
        return modeledMinimumGapMM - envelope.minimumGapMM
    }

    private func tint(_ gap: Double) -> Color {
        gap <= 0 || gap < envelope.minimumClearanceMM ? .red : .teal
    }

    var body: some View {
        let sample = selectedSample
        let shift = offset
        VStack(alignment: .leading, spacing: 6) {
            Label("Motion clearance · \(envelope.samples.count) poses", systemImage: "waveform.path.ecg").font(.headline)
            Chart {
                RuleMark(y: .value("Required", envelope.minimumClearanceMM))
                    .foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 3]))
                RuleMark(x: .value("Selected position", sample.position)).foregroundStyle(.secondary.opacity(0.35))
                ForEach(envelope.samples, id: \.position) { reading in
                    if shift != 0 {
                        PointMark(x: .value("Position", reading.position), y: .value("Nominal", reading.gapMM))
                            .foregroundStyle(.secondary).symbolSize(12)
                    }
                    PointMark(x: .value("Position", reading.position), y: .value("Gap", reading.gapMM + shift))
                        .foregroundStyle(tint(reading.gapMM + shift))
                        .symbolSize(reading == sample ? 56 : 20)
                }
            }
            .chartXSelection(value: $selection)
            .chartYAxisLabel("Gap (mm)").chartXAxisLabel("Position (\(envelope.unit))").frame(height: 124)
            HStack {
                Text(selection == nil ? "Critical pose" : "Selected pose")
                Text("\(sample.position.formatted(.number.precision(.fractionLength(0...5)))) \(envelope.unit)")
                Spacer()
                if selection != nil { Button("Critical") { selection = nil }.buttonStyle(.link) }
            }
            if sample.overlapMM3 > 0 {
                Text("Nominal overlap of \(sample.overlapMM3.formatted()) mm³").foregroundStyle(.red)
            } else {
                HStack {
                    if shift != 0 {
                        Text(String(format: "Nominal %.5f", sample.gapMM)).foregroundStyle(.secondary)
                    }
                    Text(String(format: "Gap %.5f", sample.gapMM + shift)).foregroundStyle(tint(sample.gapMM + shift))
                    Text(String(format: "Minimum %.5f mm", envelope.minimumClearanceMM)).foregroundStyle(.orange)
                }
                .monospacedDigit()
            }
            Text(envelope.assumption).font(.caption).foregroundStyle(.secondary)
        }
    }
}
