import Foundation
import MacCadCore
import MacCadSketch

/// MOD-95/96. UI, MCP and the fixture survey all evaluate the same absolute
/// path. No model body, tool setting or undo history changes during playback.
enum ToolroomCut {
    typealias Reading = ToolroomTurning.Reading
    typealias State = ToolroomDrive.State

    struct Frame: Sendable {
        let mesh: DisplayMesh
        let reading: Reading
    }

    struct Conflict: Encodable, Sendable {
        let fraction: Double
        let tool, obstacle: CADID
        let overlapMM3, gapMM: Double?
    }

    struct Report: Encodable, Sendable {
        let passed, complete: Bool
        let posesChecked: Int
        let clearanceMM: Double
        let conflicts: [Conflict]
        let issues: [String]
        let firstConflict: Conflict?
        let scope = "Sampled tool-to-fixture solids at the selected interval and pass transitions. Excludes the cutting stock, internal fits and inactive chucks. Between-sample motion is unverified."
    }

    static func reading(_ profile: ToolroomTurning, fraction: Double) throws -> Reading {
        try profile.reading(at:fraction)
    }

    static func frame(_ profile: ToolroomTurning, fraction: Double, startTurns: Double = 0) throws -> Frame {
        try Frame(mesh:profile.mesh(at:fraction, startTurns:startTurns), reading:reading(profile, fraction:fraction))
    }

    static func state(_ profile: ToolroomTurning, fraction: Double, program: CompoundMotion,
                      from base: State = .init()) throws -> State {
        guard let drive = program.toolroom else { throw ModelInputError("Save a transmission before turning.") }
        let cut = try reading(profile, fraction:fraction)
        let lead = cut.threaded ? cut.threadLengthMM / profile.pitch : 0
        return try drive.cuttingState(carriageMM:cut.carriageMM, crossMM:cut.crossMM, spindleTurns:cut.spindleTurns,
                                     threaded:cut.threaded, from:base, threadedTurns:lead)
    }

    static func pose(_ profile: ToolroomTurning, fraction: Double, program: CompoundMotion,
                     from base: State = .init()) throws -> [CADID:MotorDrive.Motion] {
        let position = try state(profile, fraction:fraction, program:program, from:base)
        guard let drive = program.toolroom else { throw ModelInputError("Save a transmission before turning.") }
        return drive.pose(position, joints:program.joints)
    }

    static func check(_ profile: ToolroomTurning, in part: PartEvaluation, through fraction: Double = 1,
                      samples: Int = 24, clearanceMM: Double = 0, from base: State = .init(),
                      using geometry: GeometryService) async throws -> Report {
        guard let program = part.package.manifest.compoundMotion, let drive = program.toolroom,
              part.rebuildIssues.isEmpty, clearanceMM.isFinite, clearanceMM >= 0 else {
            throw ModelInputError("Use a clean machine assembly with a transmission and a nonnegative clearance.")
        }
        let bodies = part.assembledBodies
        try profile.validate(members:Set(bodies.map(\.id)))
        guard let stock = bodies.first(where: { $0.id == profile.stock }) else { throw ModelInputError("Restore the billet.") }
        try profile.verifyStock(stock)
        let hidden = drive.hiddenBodies(base, joints:program.joints)
        let selected = Set(profile.tools + profile.obstacles).subtracting(hidden)
        let subjects = bodies.filter { selected.contains($0.id) }
        let stations = try profile.sampleFractions(through:fraction, samples:samples)
        var conflicts = [Conflict](), issues = [String]()
        let tools = Set(profile.tools)
        for t in stations {
            try Task.checkCancellation()
            let poses = try pose(profile, fraction:t, program:program, from:base)
            let report: AssemblyInterference.Report
            do {
                report = try await profile.interference(bodies:subjects, poses:poses, clearanceMM:clearanceMM, using:geometry)
            } catch {
                try Task.checkCancellation()
                issues.append("At fraction \(t): \(error.localizedDescription)")
                continue
            }
            func record(_ first: CADID, _ second: CADID, gap: Double? = nil, volume: Double? = nil) {
                let (tool, obstacle) = tools.contains(first) ? (first,second) : (second,first)
                conflicts.append(.init(fraction:t, tool:tool, obstacle:obstacle, overlapMM3:volume, gapMM:gap))
            }
            for overlap in report.overlaps { record(overlap.firstBodyID, overlap.secondBodyID, volume:overlap.volume) }
            for gap in report.shortfalls { record(gap.firstBodyID, gap.secondBodyID, gap:gap.distance) }
            for issue in report.issues {
                switch issue {
                case .pairUnverified(let a, let b, let reason): issues.append("At fraction \(t): \(a) / \(b) · \(reason)")
                case .probeLimit: issues.append("At fraction \(t): pair limit reached.")
                case .unavailableBody(let id): issues.append("At fraction \(t): unavailable body \(id).")
                case .poseUnavailable(let reason): issues.append("At fraction \(t): \(reason)")
                }
            }
        }
        return Report(passed:conflicts.isEmpty && issues.isEmpty, complete:issues.isEmpty,
                      posesChecked:stations.count, clearanceMM:clearanceMM, conflicts:conflicts,
                      issues:issues, firstConflict:conflicts.first)
    }
}
