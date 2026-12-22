import Foundation
import MacCadCore
import MacCadSketch

/// Ephemeral viewport state. The stored cell and native bodies remain at home.
struct RobotPlayback {
    var cell: RobotCell
    var frame: RobotCell.Frame
    var signals: Set<String> = []
    var playing = false
    var overlays = true
    var showReach = false
    var reach: [RobotCell.Point] = []
    var trail: [RobotCell.Sample] = []
    var path: RobotKinematics.Path?
    var progress = 0.0
    var gap: RobotKinematics.Clearance?
    var services: [RobotRouting.Report] = []
    var message: String?
    var study: RobotCell.Study?
    var motion: [CADID: MotorDrive.Motion] = [:]
    var margin = 0.0
    var manual = false
    var speed = 1.0
    var playingPath = false
    var toolLocked = false
    var viewID = UUID()
    init(_ cell: RobotCell, signals: Set<String> = []) throws {
        self.cell = cell
        self.signals = signals
        frame = try cell.frame(at: 0,signals: signals)
        try refresh()
        try trace()
    }
    mutating func trace() throws {
        let count = min(160, max(20, cell.steps.count * 6))
        let duration = cell.duration
        trail = try (0...count).map { i in
            let frame = try cell.frame(at: Double(i) * duration / Double(count), signals: signals)
            return try sample(frame.pose)
        }
    }
    private func sample(_ pose: RobotKinematics.Pose) throws -> RobotCell.Sample {
        let gap = try cell.arm.clearance(pose.values, obstacles:cell.obstacles)
        return .init(seconds: 0, tip: pose.tip, gapMM:gap?.distance, joint:gap?.joint,
                     obstacle:gap?.obstacle, singular:pose.singular)
    }
    mutating func refresh() throws {
        gap = try cell.arm.clearance(frame.pose.values, obstacles: cell.obstacles)
        services = try cell.lines(frame).map { try $0.solve() }
        motion = cell.motion(frame)
        message = nil
        viewID = UUID()
    }
    mutating func seek(_ time: Double) throws {
        if path != nil { path = nil; try trace() }
        playingPath = false; manual = false
        frame = try cell.frame(at:time,signals:signals)
        if frame.waiting != nil || frame.seconds >= cell.duration { playing = false }
        try refresh()
    }
    mutating func jog(_ values: [Double], slides: [Double]? = nil) throws {
        frame = try cell.frame(at:frame.seconds,signals:signals,jog:values,travel:slides ?? frame.slides)
        manual = true
        try refresh()
    }
    mutating func setPath(_ proposed: RobotKinematics.Path, at fraction: Double) throws {
        path = proposed
        trail = try proposed.poses.map { try sample($0) }
        try follow(fraction)
    }
    mutating func follow(_ fraction: Double) throws {
        guard let path else { throw MCPFailure("Plan a move first.") }
        progress = fraction
        try jog(path.values(at: fraction))
    }
    mutating func signal(_ inputs: Set<String>) throws {
        signals = inputs
        try seek(frame.seconds)
        study = nil
        try trace()
    }
}

extension SceneDocument {
    var canOpenRobot: Bool {
        canStartFeature && workspace == .solid && !part.assembledBodies.isEmpty && viewportSection == nil && blueprintSplit == nil
    }
    func openRobot() {
        guard canOpenRobot else { return }
        guard let cell = part.package.manifest.robotCell else { robotSetupOpen = true; return }
        do { try presentRobot(RobotPlayback(cell)) } catch { report(error) }
    }
    func closeRobot() {
        robotTask?.cancel(); robotTask = nil; robotPlayback = nil
    }
    func saveRobotCell(_ cell: RobotCell?, at revision: UInt64, preview: Bool = false) async throws {
        var package = part.package
        guard revision == package.manifest.revision, !editing, !saving else {
            throw MCPFailure("Finish the active operation and read the current revision before editing the robot.")
        }
        try cell?.validate(members:Set(part.assembledBodies.map(\.id)))
        guard package.manifest.robotCell != cell else { return }
        package.manifest.robotCell = cell
        _ = try await evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
    }
    func changeRobot(_ change: (inout RobotPlayback) throws -> Void) {
        guard var state = robotPlayback else { return }
        do {
            state.playing = false
            state.message = nil
            try change(&state)
            try presentRobot(state)
        } catch {
            robotTask?.cancel(); robotTask = nil
            robotPlayback?.playing = false
            robotPlayback?.message = error.localizedDescription
        }
    }
    func presentRobot(_ state: RobotPlayback) throws {
        guard robotPlayback != nil || canOpenRobot else { throw MCPFailure("Finish the active edit or motion preview before operating the robot.") }
        robotPlayback = state
        if !state.playing {
            robotTask?.cancel(); robotTask = nil
        } else if robotTask == nil {
            robotTask = Task { @MainActor [weak self] in
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                    guard let self, var next = self.robotPlayback, next.playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let delta = min(0.15,now - last) * next.speed
                    last = now
                    do {
                        if next.playingPath {
                            try next.follow(min(1,next.progress+delta/2))
                            if next.progress >= 1 { next.playing = false }
                        } else {
                            try next.seek(min(next.frame.seconds+delta,next.cell.duration))
                        }
                        self.robotPlayback = next
                        if !next.playing { self.robotTask = nil; return }
                    } catch {
                        self.robotTask = nil; self.robotPlayback?.playing = false
                        self.robotPlayback?.message = error.localizedDescription
                        return
                    }
                }
            }
        }
    }
}
