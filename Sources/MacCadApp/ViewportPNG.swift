import CoreGraphics
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import MacCadPersistence
import Metal
import UniformTypeIdentifiers
import simd

/// Shared by the live overlay and the exported cut. The center remains open.
enum SectionMarker {
    private static let haloColor = CGColor(red: 0.04, green: 0.10, blue: 0.16, alpha: 1)
    private static let cyanColor = CGColor(red: 0.27, green: 0.96, blue: 1, alpha: 1)
    private static let goldColor = CGColor(red: 1, green: 0.75, blue: 0.23, alpha: 1)

    private static func withTransform(in context: CGContext, at point: CGPoint, scale: CGFloat, _ draw: () -> Void) {
        context.saveGState(); defer { context.restoreGState() }
        context.translateBy(x: point.x, y: point.y); context.scaleBy(x: scale, y: scale); context.setLineCap(.round)
        draw()
    }

    private static func strokeMarked(_ path: CGPath, in context: CGContext, ink: CGColor, dashed: Bool = false) {
        context.setLineDash(phase: 0, lengths: dashed ? [6, 5] : [])
        for (color, width) in [(haloColor, 4.0), (ink, 1.8)] {
            context.setStrokeColor(color); context.setLineWidth(width); context.addPath(path); context.strokePath()
        }
    }

    /// Project the derivative of each centroidal line, including perspective foreshortening.
    /// The symmetric arms show directions only, with no arbitrary choice of arrowhead.
    static func drawAxes(_ axes: SectionMoments.PrincipalAxes, in context: CGContext, at point: CGPoint,
                         center: SIMD3<Double>, camera: Camera, matrix: simd_float4x4, size: CGSize,
                         scale: CGFloat, yUp: Bool, hasReticle: Bool) {
        let anchor = matrix * SIMD4(SIMD3<Float>(center - camera.center), 1)
        func projected(_ axis: SIMD3<Double>) -> CGPoint {
            let delta = matrix * SIMD4(SIMD3<Float>(axis), 0)
            return CGPoint(x: CGFloat(delta.x * anchor.w - anchor.x * delta.w) * size.width,
                           y: CGFloat(delta.y * anchor.w - anchor.y * delta.w) * size.height * (yUp ? 1 : -1))
        }
        let short = projected(axes.minimum), long = projected(axes.maximum)
        let extent = max(hypot(short.x, short.y), hypot(long.x, long.y))
        guard extent.isFinite, extent > 0 else { return }
        let gap: CGFloat = hasReticle ? 17 : 3
        withTransform(in: context, at: point, scale: scale) {
            for (direction, ink, dashed) in [(short, cyanColor, false), (long, goldColor, true)] {
                let length = hypot(direction.x, direction.y), reach = 55 * length / extent
                guard reach > gap + 2 else { continue }
                let path = CGMutablePath()
                for sign: CGFloat in [-1, 1] {
                    let x = sign * direction.x / length, y = sign * direction.y / length
                    path.move(to: CGPoint(x: gap * x, y: gap * y)); path.addLine(to: CGPoint(x: reach * x, y: reach * y))
                }
                strokeMarked(path, in: context, ink: ink, dashed: dashed)
            }
        }
    }

    static func draw(in context: CGContext, at point: CGPoint, scale: CGFloat) {
        withTransform(in: context, at: point, scale: scale) {
            let path = CGMutablePath()
            path.addEllipse(in: CGRect(x: -7, y: -7, width: 14, height: 14))
            for sign: CGFloat in [-1, 1] {
                path.move(to: CGPoint(x: sign * 3, y: 0)); path.addLine(to: CGPoint(x: sign * 12, y: 0))
                path.move(to: CGPoint(x: 0, y: sign * 3)); path.addLine(to: CGPoint(x: 0, y: sign * 12))
            }
            strokeMarked(path, in: context, ink: cyanColor)
        }
    }
}

enum ViewportPNG {
    enum Resolution: String, CaseIterable, Sendable {
        case viewport, hd, uhd

        var title: String {
            switch self { case .viewport: "Viewport Size"; case .hd: "1920 × 1080"; case .uhd: "3840 × 2160" }
        }

        fileprivate func dimensions(in viewport: CGSize) throws -> (width: Int, height: Int) {
            switch self {
            case .viewport:
                let width = viewport.width.rounded(), height = viewport.height.rounded()
                guard (1...4096).contains(width), (1...4096).contains(height), width * height <= 10_000_000 else { throw Failure.resolution }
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
            case .invalidScene: "Show at least one valid solid to export a PNG. An image can include up to \(PartComponent.maximumCount) solids."
            case .resolution: "This viewport size is unavailable for PNG export. Choose 1920 × 1080 or 3840 × 2160."
            case .encode: "The viewport image could not be written as a PNG."
            }
        }
    }

    struct Body: Sendable {
        let mesh: DisplayMesh, color: SIMD3<Float>?, preset: BodyAppearancePreset
        let offset: SIMD3<Double>, motion: MotorDrive.Motion?, id: CADID?
        let coatings: [String: BodyAppearancePreset]

        init(mesh: DisplayMesh, color: SIMD3<Float>? = nil, preset: BodyAppearancePreset = .default,
             offset: SIMD3<Double> = .zero, motion: MotorDrive.Motion? = nil, id: CADID? = nil, coatings: [String: BodyAppearancePreset] = [:]) {
            self.coatings = coatings
            self.id = id; self.motion = motion; self.mesh = mesh; self.color = color; self.preset = preset; self.offset = offset
        }
    }

    struct Snapshot: Sendable {
        let contextMeshes: [DisplayMesh]
        var bodies: [Body]
        let camera: Camera, viewportSize: CGSize, blueprintSplit: Double?
        let section: ViewportSection?, sectionGeometry: ViewportSectionGeometry?
        let centroidMarker: SIMD3<Double>?, principalMarker: ViewportSectionGeometry.PrincipalMarker?
        let light: Bool, increasedContrast: Bool, showsTangentEdges: Bool, backingScale: Int
        let preservesViewportFraming: Bool, studio: StudioSettings?, flexibleScene: FlexibleScene?

        init(bodies: [Body], camera: Camera, viewportSize: CGSize, blueprintSplit: Double? = nil,
             section: ViewportSection? = nil, sectionGeometry: ViewportSectionGeometry? = nil, centroidMarker: SIMD3<Double>? = nil,
             principalMarker: ViewportSectionGeometry.PrincipalMarker? = nil,
             light: Bool = false, increasedContrast: Bool = false, showsTangentEdges: Bool = false,
             backingScale: Int = 1, preservesViewportFraming: Bool = true, studio: StudioSettings? = nil,
             flexibleScene: FlexibleScene? = nil, contextMeshes: [DisplayMesh] = []) {
            self.contextMeshes = contextMeshes
            self.flexibleScene = flexibleScene; self.bodies = bodies; self.camera = camera; self.viewportSize = viewportSize
            self.blueprintSplit = blueprintSplit; self.section = section; self.sectionGeometry = sectionGeometry
            self.centroidMarker = centroidMarker; self.principalMarker = principalMarker
            self.light = light; self.increasedContrast = increasedContrast; self.showsTangentEdges = showsTangentEdges
            self.backingScale = backingScale; self.preservesViewportFraming = preservesViewportFraming; self.studio = studio
        }
    }

    @MainActor
    static func image(_ snapshot: Snapshot, resolution: Resolution, renderer shared: ViewportRenderer? = nil,
                      preview: ViewportRenderer.PathPreview? = nil, highlighting: Set<CADID> = []) async throws -> CGImage {
        try Task.checkCancellation()
        let camera = snapshot.camera
        guard (1...PartComponent.maximumCount).contains(snapshot.bodies.count), camera.scale.isFinite, camera.scale > 0,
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

        let renderer = try shared ?? ViewportRenderer()
        try renderer.setMeshes(snapshot.bodies.map(\.mesh), colors: snapshot.bodies.map(\.color), light: snapshot.light)
        renderer.setDirectComparison([], context: snapshot.contextMeshes)
        let rotations: [Int: ViewportRenderer.BodyRotation] = Dictionary(uniqueKeysWithValues: snapshot.bodies.enumerated().compactMap { i, b in
            b.motion.flatMap { $0.angle != 0 ? (i, .init(pivot: $0.pivot, axis: $0.axis, angle: $0.angle)) : nil }
        })
        renderer.flexibleScene = snapshot.flexibleScene
        renderer.setBodyTransforms(offsets: snapshot.bodies.map(\.offset), rotations: rotations)
        try renderer.setSection(snapshot.section == nil ? nil : snapshot.sectionGeometry)
        let presets = Dictionary(uniqueKeysWithValues: snapshot.bodies.enumerated().map { ($0.offset, $0.element.preset) })
        let cues = highlighting.isEmpty ? IndexSet() : IndexSet(snapshot.bodies.indices.filter {
            snapshot.bodies[$0].id.map(highlighting.contains) == true
        })
        renderer.bodyAppearance = .init(previewHighlights: cues, increasedContrast: snapshot.increasedContrast, light: snapshot.light,
                                        showsTangentEdges: snapshot.showsTangentEdges, presets: presets,
                                        sources: snapshot.bodies.map { ($0.id, $0.mesh) },
                                        coatings: snapshot.bodies.reduce(into: [:]) { result, body in
                                            if let id = body.id, !body.coatings.isEmpty { result[id] = body.coatings }
                                        })
        let background = StudioSettings.clearColor(snapshot.studio, light: snapshot.light, increasedContrast: snapshot.increasedContrast,
                                                   forPNG: true)
        let image = try await renderer.captureViewport(width: dimensions.width, height: dimensions.height,
                                                       camera: camera, framing: framing, blueprintSplit: split,
                                                       section: snapshot.section, clearColor: background,
                                                       contourWidth: min(4, max(1, snapshot.backingScale)), studio: snapshot.studio,
                                                       preview: preview)
        try Task.checkCancellation()
        guard let marker = snapshot.centroidMarker ?? snapshot.principalMarker?.center, snapshot.section != nil, snapshot.studio == nil else { return image }
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        let divider = ViewportDivider(split, drawableWidth: image.width)
        let pane = divider?.pane(in: bounds, blueprint: true) ?? bounds
        let projection = camera.matrix(aspect: framing?.sourceAspect ?? outputAspect,
                                       projection: divider == nil ? nil : .orthographic, relativeTo: camera.center)
        let matrix = framing?.transform(projection) ?? projection
        guard let point = camera.screenPoint(marker, matrix: matrix, size: size), pane.contains(point) else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.encode }
        context.draw(image, in: bounds)
        context.clip(to: pane)
        let target = CGPoint(x: point.x, y: size.height - point.y)
        let scale = max(1, min(size.width, size.height) / 540)
        if let axes = snapshot.principalMarker?.axes {
            SectionMarker.drawAxes(axes, in: context, at: target, center: marker, camera: camera, matrix: matrix,
                                   size: size, scale: scale, yUp: true, hasReticle: snapshot.centroidMarker != nil)
        }
        if snapshot.centroidMarker != nil { SectionMarker.draw(in: context, at: target, scale: scale) }
        guard let marked = context.makeImage() else { throw Failure.encode }
        return marked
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

extension ViewportPNG {
    static func comparisonBodies(_ bodies: [EvaluatedBody], _ records: [CADID: BodyRecord]) -> [Body] {
        bodies.map { body in
            ViewportPNG.Body(mesh: body.scene.mesh,
                color: body.rgba.flatMap { $0.count < 3 ? nil : SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) },
                preset: records[body.id]?.appearance ?? .default, id: body.id, coatings: records[body.id]?.faceFinishes ?? [:])
        }
    }

    static func comparisonFrame(_ meshes: [Body], camera: Camera, preset: StudioSettings.Preset = .gallery) -> Snapshot {
        .init(bodies: meshes, camera: camera, viewportSize: CGSize(width: 1280, height: 720),
                     preservesViewportFraming: false, studio: preset.settings)
    }
}
