import CoreGraphics
import Foundation
import ImageIO
import MacCadCore
import MacCadPersistence
import Metal
import UniformTypeIdentifiers
import simd

enum ViewportPNG {
    enum Resolution: String, CaseIterable, Sendable {
        case viewport, hd, uhd

        var title: String {
            switch self {
            case .viewport: "Viewport Size"
            case .hd: "1920 × 1080"
            case .uhd: "3840 × 2160"
            }
        }

        fileprivate func dimensions(in viewport: CGSize) throws -> (width: Int, height: Int) {
            switch self {
            case .viewport:
                let width = viewport.width.rounded(), height = viewport.height.rounded()
                guard (1...4096).contains(width), (1...4096).contains(height), width * height <= 10_000_000 else {
                    throw Failure.resolution
                }
                return (Int(width), Int(height))
            case .hd: return (1920, 1080)
            case .uhd: return (3840, 2160)
            }
        }
    }

    enum Failure: LocalizedError {
        case invalidScene, resolution, encode

        var errorDescription: String? {
            switch self {
            case .invalidScene: "Show at least one valid solid to export a PNG. An image can include up to 256 solids."
            case .resolution: "This viewport size is unavailable for PNG export. Choose 1920 × 1080 or 3840 × 2160."
            case .encode: "The viewport image could not be written as a PNG."
            }
        }
    }

    struct Body: Sendable {
        let mesh: DisplayMesh
        let color: SIMD3<Float>?
        let preset: BodyAppearancePreset
        let offset: SIMD3<Double>

        init(mesh: DisplayMesh, color: SIMD3<Float>? = nil, preset: BodyAppearancePreset = .default, offset: SIMD3<Double> = .zero) {
            self.mesh = mesh; self.color = color; self.preset = preset; self.offset = offset
        }
    }

    struct Snapshot: Sendable {
        let bodies: [Body]
        let camera: Camera
        let viewportSize: CGSize
        let blueprintSplit: Double?
        let section: ViewportSection?
        let sectionGeometry: ViewportSectionGeometry?
        let light: Bool
        let increasedContrast: Bool
        let showsTangentEdges: Bool
        let backingScale: Int
        let preservesViewportFraming: Bool
        let studio: StudioSettings?

        init(bodies: [Body], camera: Camera, viewportSize: CGSize, blueprintSplit: Double? = nil,
             section: ViewportSection? = nil, sectionGeometry: ViewportSectionGeometry? = nil,
             light: Bool = false, increasedContrast: Bool = false, showsTangentEdges: Bool = false,
             backingScale: Int = 1, preservesViewportFraming: Bool = true, studio: StudioSettings? = nil) {
            self.bodies = bodies; self.camera = camera; self.viewportSize = viewportSize; self.blueprintSplit = blueprintSplit
            self.section = section; self.sectionGeometry = sectionGeometry
            self.light = light; self.increasedContrast = increasedContrast; self.showsTangentEdges = showsTangentEdges
            self.backingScale = backingScale; self.preservesViewportFraming = preservesViewportFraming
            self.studio = studio
        }
    }

    @MainActor
    static func image(_ snapshot: Snapshot, resolution: Resolution) async throws -> CGImage {
        try Task.checkCancellation()
        let camera = snapshot.camera
        guard (1...256).contains(snapshot.bodies.count), camera.scale.isFinite, camera.scale > 0,
              camera.radius.isFinite, camera.radius > 0, camera.angles.x.isFinite, camera.angles.y.isFinite,
              isFinite(camera.center), snapshot.bodies.allSatisfy({ body in
                  !body.mesh.indices.isEmpty && isFinite(body.offset) && (body.color.map {
                      (0...1).contains($0.x) && (0...1).contains($0.y) && (0...1).contains($0.z)
                  } ?? true)
              }) else { throw Failure.invalidScene }
        let dimensions = try resolution.dimensions(in: snapshot.viewportSize)
        let outputAspect = Float(dimensions.width) / Float(dimensions.height)
        var split = snapshot.studio == nil ? snapshot.blueprintSplit : nil
        let framing: ViewportRenderer.CaptureFraming?
        if snapshot.preservesViewportFraming {
            let sourceAspect = Float(snapshot.viewportSize.width / snapshot.viewportSize.height)
            guard sourceAspect.isFinite, sourceAspect > 0 else { throw Failure.resolution }
            let expansion = ViewportRenderer.CaptureFraming(sourceAspect: sourceAspect, outputAspect: outputAspect)
            framing = expansion
            if let fraction = split { split = 0.5 + (fraction - 0.5) * Double(expansion.clipScale.x) }
        } else {
            framing = nil
        }

        let renderer = try ViewportRenderer()
        try renderer.setMeshes(snapshot.bodies.map(\.mesh), colors: snapshot.bodies.map(\.color), light: snapshot.light)
        renderer.setBodyOffsets(snapshot.bodies.map(\.offset))
        if snapshot.section != nil { try renderer.setSection(snapshot.sectionGeometry) }
        let presets = Dictionary(uniqueKeysWithValues: snapshot.bodies.enumerated().map { ($0.offset, $0.element.preset) })
        renderer.bodyAppearance = .init(increasedContrast: snapshot.increasedContrast, light: snapshot.light,
                                        showsTangentEdges: snapshot.showsTangentEdges, presets: presets)
        let background = StudioSettings.clearColor(snapshot.studio, light: snapshot.light, increasedContrast: snapshot.increasedContrast,
                                                   forPNG: true)
        let image = try await renderer.captureViewport(width: dimensions.width, height: dimensions.height,
                                                       camera: camera, framing: framing, blueprintSplit: split,
                                                       section: snapshot.section, clearColor: background,
                                                       contourWidth: min(4, max(1, snapshot.backingScale)), studio: snapshot.studio)
        try Task.checkCancellation()
        return image
    }

    static func write(_ snapshot: Snapshot, resolution: Resolution, to destination: URL, replacingExisting: Bool = true,
                      beforeReplacement: (@Sendable () throws -> Void)? = nil,
                      validate: (@Sendable () async throws -> Void)? = nil) async throws {
        try Task.checkCancellation()
        try await validate?()
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting, beforeReplacement: beforeReplacement) { url in
            let image = try await Self.image(snapshot, resolution: resolution)
            try Task.checkCancellation()
            guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw Failure.encode
            }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw Failure.encode }
            try Task.checkCancellation()
            try await validate?()
        }
    }

    private static func isFinite(_ point: SIMD3<Double>) -> Bool {
        point.x.isFinite && point.y.isFinite && point.z.isFinite
    }
}
