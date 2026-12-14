import AppKit
import Foundation
import Metal
import QuartzCore
import SwiftUI
import simd
import zlib

struct ExchangeProgressStatus: Equatable {
    let importing: Bool
    let export: SceneDocument.ExportProgress?
}

/// Attached to the exchange progress overlay only by the hosted native test.
struct ExchangeProgressRedrawProbe: NSViewRepresentable {
    let status: ExchangeProgressStatus
    let observe: (ExchangeProgressStatus, TimeInterval) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.observe = observe
        if view.status != status {
            view.status = status
            view.needsDisplay = true
        }
    }

    final class ProbeView: NSView {
        var status: ExchangeProgressStatus?
        var observe: ((ExchangeProgressStatus, TimeInterval) -> Void)?

        override func draw(_ dirtyRect: NSRect) {
            guard window?.isVisible == true, let status else { return }
            observe?(status, CACurrentMediaTime())
        }
    }
}

/// Only used when the executable is launched by the local qualification runner.
struct QualificationOptions {
    let fixtures: URL
    let report: URL
    let launchedAt: Double
    static let background = CommandLine.arguments.dropFirst().first == "--background-timings"

    /// A fully occluded Metal layer may never present. Leave a small
    /// corner visible without activating the app or intercepting clicks.
    @MainActor static func showInCorner(_ window: NSWindow) {
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.alphaValue = 0.04
        window.level = .floating
        if let screen = window.screen ?? NSScreen.main {
            let edge = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: edge.maxX - min(370, window.frame.width * 0.45),
                                          y: edge.minY + 175 - window.frame.height))
        }
        window.orderFrontRegardless()
    }

    static func from(_ arguments: [String]) -> Self? {
        guard arguments.count == 5, ["--qualify-release", "--background-timings"].contains(arguments[1]),
              let launchedAt = Double(arguments[4]), launchedAt.isFinite else { return nil }
        return Self(fixtures: URL(fileURLWithPath: arguments[2], isDirectory: true),
                    report: URL(fileURLWithPath: arguments[3]), launchedAt: launchedAt)
    }
}

final class ViewportPresentations: @unchecked Sendable {
    private let lock = NSLock()
    private var firstByGeneration: [UUID: TimeInterval] = [:]
    private var orbit: [TimeInterval] = []

    /// Background windows can receive only dropped-drawable callbacks. Time
    /// command completion explicitly for that separate, non-qualifying run.
    func track(_ drawable: MTLDrawable, command: MTLCommandBuffer, generation: UUID? = nil) {
        let sample: @Sendable (TimeInterval) -> Void = { [self] timestamp in
            if let generation { record(generation: generation, presented: timestamp) }
            else { recordOrbit(presented: timestamp) }
        }
        if QualificationOptions.background {
            command.addCompletedHandler { buffer in
                if buffer.status == .completed { sample(CACurrentMediaTime()) }
            }
        } else {
            drawable.addPresentedHandler { sample($0.presentedTime) }
        }
    }

    func record(generation: UUID, presented: TimeInterval) {
        guard presented > 0 else { return }
        lock.withLock {
            if firstByGeneration[generation] == nil { firstByGeneration[generation] = presented }
        }
    }

    func recordOrbit(presented: TimeInterval) {
        guard presented > 0 else { return }
        lock.withLock { orbit.append(presented) }
    }

    func first(for generation: UUID) -> TimeInterval? { lock.withLock { firstByGeneration[generation] } }

    func orbitIntervals() -> [Double] {
        let timestamps = lock.withLock { orbit.sorted() }
        guard let first = timestamps.first,
              let end = timestamps.firstIndex(where: { $0 - first >= 10 }) else { return [] }
        let measured = timestamps[...end].dropFirst()
        return zip(measured.dropFirst(), measured).map { ($0 - $1) * 1_000 }.filter { $0 > 0 }
    }
}

struct OrbitFixture: Sendable {
    static let vertexCount = 119_168
    static let triangleCount = 238_080
    let vertices: [ViewportRenderer.Vertex]
    let indices: [UInt32]

    static func load(_ url: URL) throws -> Self {
        guard let file = url.withUnsafeFileSystemRepresentation({ path in path.flatMap { gzopen($0, "rb") } }) else {
            throw QualificationFailure.invalidOrbit
        }
        defer { gzclose(file) }
        let header = Data("""
            ply
            format binary_little_endian 1.0
            element vertex \(vertexCount)
            property float x
            property float y
            property float z
            element face \(triangleCount)
            property list uchar int vertex_indices
            end_header

            """.utf8)
        let size = header.count + vertexCount * 12 + triangleCount * 13
        var data = Data(count: size + 1)
        let received = data.withUnsafeMutableBytes { gzread(file, $0.baseAddress, UInt32(size + 1)) }
        guard received == size, data.starts(with: header) else { throw QualificationFailure.invalidOrbit }
        return try data.withUnsafeBytes { bytes in
            func word(at offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func coordinate(at offset: Int) -> Float { Float(bitPattern: word(at: offset)) }
            var vertices: [ViewportRenderer.Vertex] = []
            vertices.reserveCapacity(vertexCount)
            let perSphere = vertexCount / 64
            let color = SIMD3<Float>(0.41, 0.76, 0.85)
            for index in 0..<vertexCount {
                let start = header.count + 12 * index
                let position = SIMD3(coordinate(at: start), coordinate(at: start + 4), coordinate(at: start + 8))
                let sphere = index / perSphere
                let center = SIMD3<Float>(Float(sphere % 8) * 25, Float(sphere / 8) * 25, 0)
                let offset = position - center
                guard abs(simd_length(offset) - 10) < 0.001 else { throw QualificationFailure.invalidOrbit }
                vertices.append(.init(position, normal: simd_normalize(offset), color: color))
            }

            let faceStart = header.count + vertexCount * 12
            var indices: [UInt32] = []
            indices.reserveCapacity(triangleCount * 3)
            for index in 0..<triangleCount {
                let start = faceStart + index * 13
                guard bytes[start] == 3 else { throw QualificationFailure.invalidOrbit }
                let sphere = index / (triangleCount / 64)
                let first = UInt32(sphere * perSphere)
                let end = first + UInt32(perSphere)
                for offset in [1, 5, 9] {
                    let vertex = word(at: start + offset)
                    guard vertex >= first, vertex < end else { throw QualificationFailure.invalidOrbit }
                    indices.append(vertex)
                }
            }
            return Self(vertices: vertices, indices: indices)
        }
    }
}

enum QualificationFailure: String, Error {
    case invalidOrbit, noViewport, noLaunchFrame, noPlateFrame, noAssemblyFrame
    case invalidPlate, invalidAssembly, invalidOrbitPresentation, insufficientViewport
}

struct QualificationResult: Codable {
    var frameTiming = QualificationOptions.background ? "commandCompletion" : "presentation"
    let launchMilliseconds: Double
    let plateMilliseconds: Double
    let assemblyMilliseconds: Double
    let cancelMilliseconds: Double
    let workerActiveAtCancel: Bool
    let frameP95Milliseconds: Double
    let frameIntervals: [Double]
    let viewportWidth: Int
    let viewportHeight: Int
    let builtInDisplay: Bool
}

@MainActor
enum ReleaseQualification {
    static func run(
        _ options: QualificationOptions, document: SceneDocument, presentations: ViewportPresentations,
        newDocument: () -> SceneDocument
    ) async throws -> QualificationResult {
        let launch = try await frame(for: document, in: presentations, failure: .noLaunchFrame)
        let launchMs = (Date().timeIntervalSince1970 - (CACurrentMediaTime() - launch) - options.launchedAt) * 1_000
        let plate = options.fixtures.appendingPathComponent("plate-25-v1.maccad")
        let assembly = options.fixtures.appendingPathComponent("plates-100-v1.step")

        let plateStart = CACurrentMediaTime()
        await document.openPart(plate).value
        guard document.part.states.count == 25, document.part.states.values.allSatisfy({ $0 == .valid }),
              document.part.bodies.count == 1 else { throw QualificationFailure.invalidPlate }
        let plateMs = (try await frame(for: document, in: presentations, failure: .noPlateFrame) - plateStart) * 1_000

        // Measure time from a request made off the main actor through dismissal of
        // the in-flight command, even when OCCT has not returned yet.
        let previousRevision = document.part.package.manifest.revision
        let inFlight = document.openPart(plate)
        let geometry = document.geometry
        let responsiveness = await Task.detached { [document] in
            let deadline = CACurrentMediaTime() + 0.5
            while !geometry.isWorkerBusy, CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
            let workerActive = geometry.isWorkerBusy
            let requested = CACurrentMediaTime()
            return await MainActor.run {
                let busy = document.isWorking
                document.cancelEditing()
                return (workerActive && busy && !document.isWorking, (CACurrentMediaTime() - requested) * 1_000)
            }
        }.value
        await inFlight.value
        guard document.part.package.manifest.revision == previousRevision else { throw QualificationFailure.invalidPlate }

        let imported = newDocument()
        let importStart = CACurrentMediaTime()
        await imported.openSTEP(assembly).value
        guard imported.part.bodies.count == 100 else { throw QualificationFailure.invalidAssembly }
        let assemblyMs = (try await frame(for: imported, in: presentations, failure: .noAssemblyFrame) - importStart) * 1_000

        let fixture = try await Task.detached {
            try OrbitFixture.load(options.fixtures.appendingPathComponent("orbit-spheres-v1.ply.gz"))
        }.value
        let orbit = try await measureOrbit(fixture, document: document, presentations: presentations)
        let sorted = orbit.intervals.sorted()
        guard sorted.count > 1 else { throw QualificationFailure.invalidOrbitPresentation }
        let p95 = sorted[Int(ceil(0.95 * Double(sorted.count))) - 1]
        return QualificationResult(launchMilliseconds: launchMs, plateMilliseconds: plateMs,
                                   assemblyMilliseconds: assemblyMs, cancelMilliseconds: responsiveness.1,
                                   workerActiveAtCancel: responsiveness.0, frameP95Milliseconds: p95,
                                   frameIntervals: orbit.intervals, viewportWidth: Int(orbit.size.width),
                                   viewportHeight: Int(orbit.size.height), builtInDisplay: orbit.builtIn)
    }

    private static func frame(for document: SceneDocument, in presentations: ViewportPresentations,
                              failure: QualificationFailure) async throws -> TimeInterval {
        let generation = document.viewportGeneration
        let deadline = CACurrentMediaTime() + 8
        while CACurrentMediaTime() < deadline {
            if let time = presentations.first(for: generation) { return time }
            document.solidViewport?.requestQualificationFrame()
            try await Task.sleep(for: .milliseconds(16))
        }
        throw failure
    }

    private static func measureOrbit(
        _ fixture: OrbitFixture, document: SceneDocument, presentations: ViewportPresentations
    ) async throws -> (intervals: [Double], size: CGSize, builtIn: Bool) {
        func isBuiltIn(_ screen: NSScreen) -> Bool {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let number = screen.deviceDescription[key] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(number.uint32Value) != 0
        }
        guard let screen = NSScreen.screens.first(where: isBuiltIn) ?? NSScreen.main else {
            throw QualificationFailure.noViewport
        }
        let size = CGSize(width: 1_440, height: 900)
        guard screen.frame.width >= size.width, screen.frame.height >= size.height else {
            throw QualificationFailure.insufficientViewport
        }
        let frame = CGRect(origin: screen.frame.origin, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        let viewport = try DrawableViewport(document: document)
        window.contentView = viewport
        window.setFrame(frame, display: true)
        try viewport.startOrbit(fixture, presentations: presentations)
        if QualificationOptions.background { QualificationOptions.showInCorner(window) }
        else { window.orderFrontRegardless() }
        defer {
            viewport.isPaused = true
            window.close()
        }
        // Leave time for the first fitted frame and the last present callback.
        try await Task.sleep(for: .seconds(11))
        return (presentations.orbitIntervals(), viewport.bounds.size, isBuiltIn(screen))
    }
}
