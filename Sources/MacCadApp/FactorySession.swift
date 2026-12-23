import Foundation
import MacCadCore
import MacCadSketch

/// Temporary machining state. The source solid and its references stay intact.
struct FactorySession: Sendable {
    let program: FactoryProgram
    let schedule: FactoryProgram.Schedule
    var signals = Set<String>()
    var seconds = 0.0
    var speed = 1.0
    var playing = false
    var resolution = 96
    var stock: FactoryStock.Result
    var mesh: DisplayMesh
    var motion: [CADID:MotorDrive.Motion]
    var frame: RobotCell.Frame
    var comparison: FactoryCollision.Report?
    var study: FactoryProgram.Study?
    var message: String?
    var token = UUID()
    private var previous: [Double]
    var active: [Int] { schedule.active(at:seconds) }
    var waiting: String? {
        let gate = schedule.gate(inputs:signals)
        return seconds >= gate.time ? gate.waiting : nil
    }

    init(_ program: FactoryProgram, schedule: FactoryProgram.Schedule, resolution: Int = 96) throws {
        self.program = program; self.schedule = schedule; self.resolution = resolution
        previous = try program.fractions(schedule,at:0)
        frame = try schedule.machine.frame(at:0)
        motion = schedule.machine.motion(frame)
        stock = try program.material(schedule,at:0,resolution:resolution)
        mesh = program.display(stock)
    }

    mutating func seek(_ requested: Double) throws {
        guard requested.isFinite, requested >= 0, requested <= schedule.seconds + 1e-7 else {
            throw MCPFailure("Choose a position inside the manufacturing cycle.")
        }
        seconds = min(requested,schedule.gate(inputs:signals).time)
        frame = try schedule.machine.frame(at:seconds)
        motion = schedule.machine.motion(frame)
        let progress = try program.fractions(schedule,at:seconds)
        if progress.indices.contains(where: { program.operations[$0].cut != nil && progress[$0] != previous[$0] }) {
            stock = try program.material(schedule,at:seconds,resolution:resolution)
            mesh = program.display(stock)
        }
        previous = progress
        token = UUID()
        message = nil
        if waiting != nil || seconds >= schedule.seconds { playing = false }
    }

    mutating func play() throws {
        if seconds >= schedule.seconds { try seek(0) }
        playing = waiting == nil
    }
}

@MainActor
extension SceneDocument {
    var canOpenFactory: Bool { canOpenRobot }

    func openFactory() {
        guard canOpenFactory else { return }
        guard let job = part.package.manifest.factory else { factoryEditorPage = .stock; factoryEditorTime = 0; factoryEditorOpen = true; return }
        do {
            let schedule = try job.schedule(cell:part.package.manifest.robotCell,members:Set(part.assembledBodies.map(\.id)))
            try presentFactory(FactorySession(job,schedule:schedule))
        } catch {
            // The setup may outlive an axis, step, contact or stock body.
            factoryEditorPage = .stock
            factoryEditorTime = 0
            factoryEditorOpen = true
        }
    }

    func closeFactory() {
        factoryTask?.cancel()
        factoryTask = nil
        factorySession = nil
    }

    func saveFactory(_ value: FactoryProgram?, at revision: UInt64, preview: Bool = false) async throws {
        var package = part.package
        guard revision == package.manifest.revision, !editing, !saving else {
            throw MCPFailure("Finish the current operation and refresh the document before changing the program.")
        }
        if let value {
            _ = try value.schedule(cell:package.manifest.robotCell,members:Set(part.assembledBodies.map(\.id)))
        }
        guard package.manifest.factory != value else { return }
        package.manifest.factory = value
        _ = try await evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
    }

    func changeFactory(_ change: (inout FactorySession) throws -> Void) {
        guard var state = factorySession else { return }
        do {
            state.playing = false; state.message = nil
            try change(&state)
            try presentFactory(state)
        } catch {
            factoryTask?.cancel(); factoryTask = nil
            factorySession?.playing = false
            factorySession?.message = error.localizedDescription
        }
    }

    func presentFactory(_ next: FactorySession) throws {
        guard factorySession != nil || canOpenFactory else {
            throw MCPFailure("Finish the active operation before previewing a manufacturing program.")
        }
        var state = next
        state.token = UUID()
        factorySession = state
        factoryTask?.cancel(); factoryTask = nil
        guard state.playing else { return }
        factoryTask = Task { @MainActor [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(32)) } catch { return }
                guard let source = self?.factorySession, source.playing else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let advance = min(0.25,now-last)*source.speed
                last = now
                do {
                    let result = try await Task.detached(priority:.userInitiated) {
                        var current = source
                        try current.seek(min(source.seconds+advance,source.schedule.seconds))
                        return current
                    }.value
                    guard !Task.isCancelled, self?.factorySession?.token == source.token else { return }
                    self?.factorySession = result
                } catch {
                    guard !Task.isCancelled, self?.factorySession?.token == source.token else { return }
                    self?.factorySession?.playing = false
                    self?.factorySession?.message = error.localizedDescription
                    return
                }
            }
        }
    }
}
