import Foundation
import MacCadCore
import MacCadSketch

/// MOD-91…96. A reversible rehearsal. The lathe and a scripted cut use separate
/// coordinates so scrubbing or leaving the cut cannot accumulate lead or backlash.
struct ToolroomSession {
    typealias Drive = ToolroomDrive
    var manual = Drive.State()
    var rpm = 24.0
    var cutSeconds = 16.0
    var cutaway = false
    var position: Double?
    var frame: ToolroomCut.Frame?
    var displayed = Drive.State()
    var hidden = Set<CADID>()
    var message: String?
    var playing = false

    func profile(_ rig: CompoundMotion) throws -> ToolroomTurning {
        guard let drive = rig.toolroom, var profile = rig.turning else {
            throw MCPFailure("Save a turning profile on the drive before cutting.")
        }
        let report = drive.report(manual)
        profile.feed = report.feedMMPerTurn
        profile.pitch = report.threadMMPerTurn
        return profile
    }

    mutating func prepare(_ rig: CompoundMotion) throws {
        guard let drive = rig.toolroom else { throw MCPFailure("Choose a toolroom drive.") }
        guard (0.1...600).contains(rpm), (2...300).contains(cutSeconds) else {
            throw MCPFailure("Use 0.1–600 input RPM and a cut duration from 2 to 300 seconds.")
        }
        if let position {
            guard (0...1).contains(position) else { throw MCPFailure("Choose a cut fraction between 0 and 1.") }
            let job = try profile(rig)
            displayed = try ToolroomCut.state(job, fraction: position, program: rig, from: manual)
            frame = try ToolroomCut.frame(job, fraction: position, startTurns: manual.spindleTurns)
        } else {
            frame = nil
            displayed = manual
        }
        hidden = drive.hiddenBodies(displayed, joints: rig.joints)
        for display in rig.readout ?? [] { hidden.formUnion(display.hiddenBodies(displayed)) }
        if cutaway { hidden.formUnion(drive.covers ?? []) }
    }

    mutating func operate(_ command: Drive.Command, drive: Drive) throws {
        guard position == nil else { throw MCPFailure("Return to the hand controls before changing the setup.") }
        try drive.apply(command, to: &manual)
        message = nil
    }

    mutating func advance(seconds: Double, rig: CompoundMotion) throws {
        guard let drive = rig.toolroom else { throw MCPFailure("The drive is unavailable.") }
        if let position {
            let next = min(1, position + seconds / cutSeconds)
            self.position = next
            if next == 1 { playing = false }
        } else {
            try operate(.init(turns: seconds * rpm / 60), drive: drive)
        }
        try prepare(rig)
    }

    /// Body picks and automation resolve to the same detent or wheel advance.
    mutating func touch(_ body: CADID, turns: Double?, rig: CompoundMotion) throws {
        guard let drive = rig.toolroom, !hidden.contains(body),
              let channel = drive.channel(for: body, joints: rig.joints) else {
            throw MCPFailure("Choose a visible, bound machine control.")
        }
        if let turns, !turns.isFinite || turns == 0 { throw MCPFailure("Specify a nonzero handwheel movement.") }
        if turns != nil && !Self.isWheel(channel) { throw MCPFailure("Drag a handwheel or click a selector.") }
        let command: Drive.Command
        switch channel {
        case .gear: command = .init(gear: (manual.gear + 1) % drive.gears.count)
        case .feed: command = .init(feed: (manual.feed + 1) % drive.feeds.count)
        case .thread: command = .init(thread: (manual.thread + 1) % drive.threads.count)
        case .clutch: command = .init(clutch: !manual.clutch)
        case .halfNut: command = .init(engagement: manual.engagement == .thread ? .free : .thread)
        case .lever:
            command = .init(direction: manual.direction == .forward ? .neutral : manual.direction == .neutral ? .reverse : .forward)
        case .engagement:
            let choices = Drive.Engagement.allCases
            let i = choices.firstIndex(of: manual.engagement) ?? 0
            command = .init(engagement: choices[(i+1) % choices.count])
        case .carriageWheel, .compoundWheel, .crossWheel, .quillWheel:
            command = .init(wheel: channel.axis, wheelTurns: turns ?? 0.25)
        default: throw MCPFailure("Choose a handwheel, clutch, half-nut or selector.")
        }
        try operate(command, drive: drive)
    }

    static func isWheel(_ channel: Drive.Channel) -> Bool {
        [.carriageWheel, .compoundWheel, .crossWheel, .quillWheel].contains(channel)
    }
}

extension SceneDocument {
    var toolroomSession: ToolroomSession? { compoundState?.toolroom }

    func showMachineControls() {
        if part.package.manifest.compoundMotion?.toolroom != nil { updateToolroom { _, _ in } }
        else { showCompound(.init()) }
    }

    func updateToolroom(_ change: (inout ToolroomSession, CompoundMotion) throws -> Void) {
        guard let rig = part.package.manifest.compoundMotion else { return }
        var next = toolroomSession ?? ToolroomSession()
        do {
            next.message = nil
            try change(&next, rig)
            try next.prepare(rig)
            try presentToolroom(next)
        } catch { stopToolroom(error) }
    }

    private func stopToolroom(_ failure: Error) {
        guard var current = toolroomSession else { report(failure); return }
        current.message = failure.localizedDescription
        current.playing = false
        do { try presentToolroom(current) } catch { closeCompound(); report(error) }
    }

    func presentToolroom(_ session: ToolroomSession) throws {
        guard let rig = part.package.manifest.compoundMotion, let drive = rig.toolroom,
              toolroomSession != nil || canOpenCompound else {
            throw MCPFailure("Close the active editor or motion preview before operating this machine.")
        }
        if session.frame != nil, toolroomSession?.frame == nil, let job = rig.turning {
            guard let body = part.assembledBodies.first(where: { $0.id == job.stock }) else { throw MCPFailure("Restore the billet.") }
            try job.verifyStock(body)
        }
        compoundPose = .init(drive.pose(session.displayed, joints: rig.joints))
        compoundState = .init(angle: session.displayed.spindleTurns * 360, rpm: session.rpm,
                              playing: session.playing, toolroom: session)
        if !session.playing {
            compoundTask?.cancel()
            compoundTask = nil
        } else if compoundTask == nil {
            compoundTask = Task { @MainActor [weak self] in
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                    guard let self, var next = self.toolroomSession, next.playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    do {
                        try next.advance(seconds: min(now - last, 0.25), rig: rig)
                        last = now
                        try self.presentToolroom(next)
                    } catch { self.stopToolroom(error); return }
                }
            }
        }
    }
}

extension SceneDocument {
    /// The setup editor and MCP replace a setup on the same joint tree. Validate
    /// the full path, including returns that are invisible at the final frame.
    func saveToolroom(_ rig: CompoundMotion, at revision: UInt64, preview: Bool = false) async throws {
        var package = part.package
        guard compoundState == nil, package.manifest.revision == revision,
              package.manifest.compoundMotion?.joints == rig.joints else {
            throw MCPFailure("Close Machine Controls and reopen the setup on the current machine.")
        }
        let bodies = part.assembledBodies
        try rig.validate(members: Set(bodies.map(\.id)))
        if let job = rig.turning {
            guard let blank = bodies.first(where: { $0.id == job.stock }) else { throw MCPFailure("Restore the billet.") }
            try job.verifyStock(blank)
            let profile = try ToolroomSession().profile(rig)
            for fraction in try profile.sampleFractions(through:1,samples:1) {
                _ = try ToolroomCut.state(profile, fraction:fraction, program:rig)
            }
        }
        guard package.manifest.compoundMotion != rig else { return }
        package.manifest.compoundMotion = rig
        _ = try await evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
    }
}
