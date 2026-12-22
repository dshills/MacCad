import CoreImage
import Foundation
import MacCadCore
import MacCadSketch
import Metal
import os
import simd

struct StudioSettings: Equatable, Sendable {
    @propertyWrapper
    struct Clamped: Equatable, Sendable {
        var wrappedValue: Double {
            didSet { wrappedValue = Self.clamp(wrappedValue, to: range, fallback: fallback) }
        }
        private let range: ClosedRange<Double>
        private let fallback: Double

        init(wrappedValue: Double, _ range: ClosedRange<Double>, fallback: Double = 0) {
            self.range = range
            self.fallback = fallback
            self.wrappedValue = Self.clamp(wrappedValue, to: range, fallback: fallback)
        }

        private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
    }

    // Lightweight identity + cached metering for the 64 KiB HDR probe.
    // Copying presets or diffing SwiftUI state compares one UInt64 token in O(1).
    struct EnvironmentProbe: Equatable, Sendable {
        let data: Data
        let token: UInt64
        let digest: UInt64
        let exposureGain: Double

        private static let nextToken = OSAllocatedUnfairLock(initialState: UInt64(1))

        init(_ data: Data) {
            self.data = data
            self.token = Self.nextToken.withLock { value in defer { value &+= 1 }; return value }
            let (gain, hash) = StudioSettings.meterAndHash(data)
            self.exposureGain = gain
            self.digest = hash
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            if lhs.token == rhs.token { return true }
            return lhs.digest == rhs.digest && lhs.data.count == rhs.data.count && lhs.data == rhs.data
        }
    }

    enum Preset: String, CaseIterable, Sendable {
        case showcase, gallery, cinema, interactive, pathTrace, illustration, precision, workshop, classic

        var title: String { self == .pathTrace ? "Path Trace" : rawValue.capitalized }

        private static let cached: [Preset: StudioSettings] = {
            let showcase = StudioSettings(lightRotation: 10, exposure: 0.1, backdrop: .slateGradient,
                                          showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 85)
            var gallery = StudioSettings(lightRig: .gallery, exposure: 0.15, backdrop: .customGradient,
                                         showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 95)
            gallery.gradientStart = OpaqueSRGB(5, 10, 20); gallery.gradientEnd = OpaqueSRGB(66, 91, 115)
            gallery.gradientAngle = 28; gallery.softboxSize = 120; gallery.shadowSoftness = 80
            gallery.reflectionQuality = .standard

            var cinema = gallery
            cinema.environment = .atelier; cinema.environmentIntensity = 90; cinema.environmentRotation = 25
            cinema.filmStrength = 85; cinema.exposure = -0.35
            cinema.gradientStart = OpaqueSRGB(4, 6, 13); cinema.gradientEnd = OpaqueSRGB(37, 55, 78)
            cinema.gradientAngle = 32; cinema.softboxShape = .strip; cinema.softboxSize = 105
            cinema.fillIntensity = 55; cinema.rimIntensity = 150; cinema.focalLengthMM = 75

            var interactive = cinema
            interactive.rayTracing = StudioSettings.rayTracingSupported
            interactive.reflectionDepth = 2; interactive.shadowQuality = .standard; interactive.reflectionShadows = true

            var pathTrace = interactive
            pathTrace.pathSamples = 16; pathTrace.shadowQuality = .fast; pathTrace.reflectionQuality = .mirror

            return [
                .showcase: showcase, .gallery: gallery, .cinema: cinema,
                .interactive: interactive, .pathTrace: pathTrace,
                .illustration: StudioSettings(lightRig: .illustration, lightRotation: -12, backdrop: .paper,
                                              showsModelEdges: true, showsGroundShadow: true, reflections: 0),
                .precision: StudioSettings(lightRig: .rim, lightRotation: -25, backdrop: .paper,
                                           showsModelEdges: true, showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 50),
                .workshop: StudioSettings(lightRig: .warm, lightRotation: 35, exposure: 0.2, backdrop: .midnight,
                                          showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 95),
                .classic: StudioSettings()
            ]
        }()

        var settings: StudioSettings { Self.cached[self]! }
    }

    // Lighting presets and inspection settings are independent.
    func applying(_ preset: Preset) -> StudioSettings {
        var settings = preset.settings
        settings.zebraCount = zebraCount; settings.zebraAngle = zebraAngle
        settings.draftDirection = draftDirection; settings.draftAngle = draftAngle
        settings.explodedPercent = explodedPercent
        settings.environmentProbe = environmentProbe
        settings.decal = decal; settings.matchEnvironment = matchEnvironment
        return settings
    }

    var activePreset: Preset? {
        Preset.allCases.first { applying($0) == self }
    }

    typealias Environment = SavedCameraView.Studio.Environment
    typealias SoftboxShape = SavedCameraView.Studio.SoftboxShape
    typealias ReflectionQuality = SavedCameraView.Studio.ReflectionQuality
    typealias ShadowQuality = SavedCameraView.Studio.ShadowQuality
    typealias LightRig = SavedCameraView.Studio.LightRig
    typealias Finish = SavedCameraView.Studio.Finish
    typealias PullDirection = SavedCameraView.Studio.PullDirection
    typealias Backdrop = SavedCameraView.Studio.Backdrop
    enum SurfaceInspection: CaseIterable, Sendable { case off, zebra, draft }

    struct Gradient {
        let start, end: OpaqueSRGB
        let angle: Double
    }

    static let intensityRange = 0.0...300.0
    static let lightRotationRange = -180.0...180.0
    static let exposureRange = -2.0...2.0
    static let shadowSoftnessRange = 0.0...200.0
    static let colorBounceRange = 0.0...100.0
    static let occlusionRadiusRange = 0.0...100.0
    static let reflectionsRange = 0.0...100.0
    static let gradientAngleRange = -180.0...180.0
    static let zebraAngleRange = SavedCameraView.Studio.zebraAngleRange
    static let zebraCountRange = SavedCameraView.Studio.zebraCountRange
    static let draftAngleRange = SavedCameraView.Studio.draftAngleRange
    static let softboxSizeRange = SavedCameraView.Studio.softboxSizeRange
    static let softboxLiftRange = SavedCameraView.Studio.softboxLiftRange
    static let rayTracingSupported = MTLCreateSystemDefaultDevice()?.supportsRaytracingFromRender == true

    var environment = Environment.off
    var filmStrength = 0.0
    var environmentIntensity = 100.0
    var environmentRotation = 0.0
    private(set) var environmentProbe: EnvironmentProbe?
    var environmentMap: Data? {
        get { environmentProbe?.data }
        set {
            guard let newValue else { environmentProbe = nil; return }
            if let existing = environmentProbe, existing.data.count == newValue.count, existing.data == newValue { return }
            environmentProbe = EnvironmentProbe(newValue)
        }
    }
    var matchEnvironment = false
    var decal: SavedCameraView.Studio.Decal?
    var exposureGain: Double { environmentProbe?.exposureGain ?? 1 }

    // Weight each equirectangular row by the solid angle it covers and compute a 64-bit digest.
    static func meterAndHash(_ data: Data) -> (gain: Double, digest: UInt64) {
        let w = SavedCameraView.Studio.environmentWidth, h = SavedCameraView.Studio.environmentHeight
        var hash: UInt64 = 14695981039346656037
        return data.withUnsafeBytes { bytes in
            let fullWords = bytes.count & ~7
            for offset in stride(from: 0, to: fullWords, by: 8) {
                hash = (hash ^ bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) &* 1099511628211
            }
            for offset in fullWords..<bytes.count {
                hash = (hash ^ UInt64(bytes[offset])) &* 1099511628211
            }
            guard bytes.count == w * h * 8 else { return (1, hash) }
            let values = bytes.bindMemory(to: Float16.self)
            var total = 0.0, area = 0.0
            for row in 0..<h {
                let weight = sin(.pi * (Double(row) + 0.5) / Double(h))
                area += weight * Double(w)
                var rowSum = 0.0
                let base = row * w * 4
                for column in 0..<w {
                    let i = base + column * 4
                    rowSum += 0.2126 * Double(values[i]) + 0.7152 * Double(values[i + 1]) + 0.0722 * Double(values[i + 2])
                }
                total += weight * rowSum
            }
            return (total > 0 ? min(1024, max(1.0 / 1024, area / total)) : 1, hash)
        }
    }

    static func meter(_ data: Data?) -> Double { data.map { meterAndHash($0).gain } ?? 1 }

    var focalLengthMM = 37.0
    var depthOfField = false
    var aperture = 4.0
    var focusOffsetMM = 0.0
    var explodedPercent = 0.0
    var gradientStart = SavedCameraView.Studio.defaultStart
    var gradientEnd = SavedCameraView.Studio.defaultEnd
    @Clamped(gradientAngleRange) var gradientAngle = 0.0

    var gradient: Gradient? {
        switch backdrop {
        case .slateGradient: Gradient(start: OpaqueSRGB(73, 97, 120), end: OpaqueSRGB(148, 168, 180), angle: 0)
        case .customGradient: Gradient(start: gradientStart, end: gradientEnd, angle: gradientAngle)
        default: nil
        }
    }

    var lightRig: LightRig
    var keyFilter = SavedCameraView.Studio.clearFilter
    var fillFilter = SavedCameraView.Studio.clearFilter
    var rimFilter = SavedCameraView.Studio.clearFilter
    @Clamped(intensityRange) var keyIntensity = 100.0
    @Clamped(intensityRange) var fillIntensity = 100.0
    @Clamped(intensityRange) var rimIntensity = 100.0
    @Clamped(lightRotationRange) var lightRotation = 0.0
    @Clamped(exposureRange) var exposure = 0.0
    @Clamped(reflectionsRange) var reflections = 75.0
    var finish: Finish
    var backdrop: Backdrop
    var transparentPNG: Bool
    var framesForHD = false
    var forModel = false
    var inspection = SurfaceInspection.off
    var inspectingSurface: Bool { inspection != .off }
    var zebraStripes: Bool {
        get { inspection == .zebra }
        set { if newValue { inspection = .zebra } else if inspection == .zebra { inspection = .off } }
    }
    var draftAnalysis: Bool {
        get { inspection == .draft }
        set { if newValue { inspection = .draft } else if inspection == .draft { inspection = .off } }
    }
    var draftDirection = PullDirection.positiveZ
    @Clamped(draftAngleRange, fallback: 3) var draftAngle = 3.0
    @Clamped(zebraAngleRange) var zebraAngle = 0.0
    var zebraCount = 16 {
        didSet { zebraCount = min(Self.zebraCountRange.upperBound, max(Self.zebraCountRange.lowerBound, zebraCount)) }
    }
    var rayTracing = false
    var pathSamples = 0
    // Only a still capture sets this one-based pass index. Keep previews interactive.
    var pathPass = 0
    var reflectionDepth = 1
    var reflectionShadows = false
    var softboxShape: SoftboxShape = .tall
    @Clamped(softboxSizeRange) var softboxSize = 100.0
    @Clamped(softboxLiftRange) var softboxLift = 0.0
    var reflectionQuality: ReflectionQuality = .mirror
    @Clamped(occlusionRadiusRange) var occlusionRadiusMM = 0.0
    @Clamped(colorBounceRange) var colorBounce = 0.0
    var tracesOcclusion: Bool { !inspectingSurface && rayTracing && showsAmbientOcclusion && (pathPass > 0 || occlusionRadiusMM > 0) }
    @Clamped(shadowSoftnessRange) var shadowSoftness = 100.0
    var shadowQuality: ShadowQuality = .standard
    var showsModelEdges: Bool
    var showsGroundShadow: Bool
    var showsAmbientOcclusion: Bool

    // Even a single reflection per pixel is expensive in a dense assembly.
    // This only changes the interactive preview, never a saved rig or export.
    func defersTracing(visibleBodies: Int) -> Bool {
        rayTracing && !inspectingSurface && visibleBodies >= 512
    }

    func movingPreview(visibleBodies: Int) -> StudioSettings {
        if forModel {
            var quick = self
            quick.rayTracing = false
            quick.showsGroundShadow = false
            quick.showsAmbientOcclusion = false
            return quick
        }
        guard rayTracing, !inspectingSurface else { return self }
        var quick = self
        if defersTracing(visibleBodies: visibleBodies) { quick.rayTracing = false }
        quick.reflectionQuality = .mirror; quick.shadowSoftness = 0
        quick.reflectionDepth = 1; quick.reflectionShadows = false; quick.showsAmbientOcclusion = false
        return quick
    }

    init(lightRig: LightRig = .softbox, lightRotation: Double = 0, exposure: Double = 0, finish: Finish = .original,
         backdrop: Backdrop = .theme, transparentPNG: Bool = false, showsModelEdges: Bool = false,
         showsGroundShadow: Bool = false, showsAmbientOcclusion: Bool = false, reflections: Double = 75) {
        self.lightRig = lightRig
        self._lightRotation = Clamped(wrappedValue: lightRotation, Self.lightRotationRange)
        self._exposure = Clamped(wrappedValue: exposure, Self.exposureRange)
        self._reflections = Clamped(wrappedValue: reflections, Self.reflectionsRange)
        self.finish = finish; self.backdrop = backdrop
        self.transparentPNG = transparentPNG; self.showsModelEdges = showsModelEdges
        self.showsGroundShadow = showsGroundShadow; self.showsAmbientOcclusion = showsAmbientOcclusion
    }

    init(saved: SavedCameraView.Studio) {
        self.init(lightRig: saved.lightRig, lightRotation: saved.lightRotation, exposure: saved.exposure,
                  finish: saved.finish, backdrop: saved.backdrop, transparentPNG: saved.transparentPNG,
                  showsModelEdges: saved.showsModelEdges, showsGroundShadow: saved.showsGroundShadow,
                  showsAmbientOcclusion: saved.showsAmbientOcclusion, reflections: saved.reflections)
        environment = saved.environment; filmStrength = saved.filmStrength
        environmentRotation = saved.environmentRotation; environmentIntensity = saved.environmentIntensity
        environmentMap = saved.environmentMap; matchEnvironment = saved.matchEnvironment
        decal = saved.decal; focalLengthMM = saved.focalLengthMM; depthOfField = saved.depthOfField
        aperture = saved.aperture; focusOffsetMM = saved.focusOffsetMM; explodedPercent = saved.explodedPercent
        framesForHD = saved.framesForHD; rayTracing = saved.rayTracing; pathSamples = saved.pathSamples ?? 0
        reflectionDepth = saved.reflectionDepth; reflectionShadows = saved.reflectionShadows
        shadowSoftness = saved.shadowSoftness; shadowQuality = saved.shadowQuality
        softboxShape = saved.softboxShape; softboxSize = saved.softboxSize; softboxLift = saved.softboxLift
        reflectionQuality = saved.reflectionQuality; occlusionRadiusMM = saved.occlusionRadiusMM
        colorBounce = saved.colorBounce; keyIntensity = saved.keyIntensity; fillIntensity = saved.fillIntensity
        rimIntensity = saved.rimIntensity; keyFilter = saved.keyFilter; fillFilter = saved.fillFilter
        rimFilter = saved.rimFilter; gradientStart = saved.gradientStart; gradientEnd = saved.gradientEnd
        gradientAngle = saved.gradientAngle
        inspection = saved.draftAnalysis ? .draft : (saved.zebraStripes ? .zebra : .off)
        draftDirection = saved.draftDirection; draftAngle = saved.draftAngle
        zebraAngle = saved.zebraAngle; zebraCount = saved.zebraCount
    }

    func snapshot() throws -> SavedCameraView.Studio {
        try .init(lightRig: lightRig, finish: finish, backdrop: backdrop, lightRotation: lightRotation,
                  exposure: exposure, reflections: reflections, showsModelEdges: showsModelEdges,
                  showsGroundShadow: showsGroundShadow, showsAmbientOcclusion: showsAmbientOcclusion,
                  transparentPNG: transparentPNG, framesForHD: framesForHD, rayTracing: rayTracing,
                  pathSamples: pathSamples, reflectionDepth: reflectionDepth, reflectionShadows: reflectionShadows,
                  shadowSoftness: shadowSoftness, shadowQuality: shadowQuality, softboxShape: softboxShape,
                  softboxSize: softboxSize, softboxLift: softboxLift, reflectionQuality: reflectionQuality,
                  occlusionRadiusMM: occlusionRadiusMM, colorBounce: colorBounce, keyIntensity: keyIntensity,
                  fillIntensity: fillIntensity, rimIntensity: rimIntensity, keyFilter: keyFilter,
                  fillFilter: fillFilter, rimFilter: rimFilter, gradientStart: gradientStart,
                  gradientEnd: gradientEnd, gradientAngle: gradientAngle, zebraStripes: zebraStripes,
                  zebraAngle: zebraAngle, zebraCount: zebraCount, draftAnalysis: draftAnalysis,
                  draftDirection: draftDirection, draftAngle: draftAngle, environment: environment,
                  environmentIntensity: environmentIntensity, environmentRotation: environmentRotation,
                  environmentMap: environmentMap, matchEnvironment: matchEnvironment, decal: decal,
                  filmStrength: filmStrength, focalLengthMM: focalLengthMM, depthOfField: depthOfField,
                  aperture: aperture, focusOffsetMM: focusOffsetMM, explodedPercent: explodedPercent)
    }

    /// Decode a local Radiance panorama in linear light. Store a low resolution
    /// lighting probe, never the external URL or the original multi-megabyte file.
    mutating func importEnvironment(_ url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "hdr",
              let file = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              file.isRegularFile == true, let bytes = file.fileSize, (1...100_000_000).contains(bytes),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(width), (1...4096).contains(height), width == height * 2,
              let color = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let image = CIImage(contentsOf: url, options: [.colorSpace: color]) else {
            throw SketchError.invalid("Choose a 2∶1 Radiance .hdr panorama up to 8192 × 4096 and 100 MB.")
        }
        let w = SavedCameraView.Studio.environmentWidth, h = SavedCameraView.Studio.environmentHeight
        let filtered = image.clampedToExtent().applyingFilter("CILanczosScaleTransform",
            parameters: [kCIInputScaleKey: Double(w) / Double(width)])
        var samples = [Float16](repeating: 0, count: w * h * 4)
        let context = CIContext(options: [.workingColorSpace: color])
        samples.withUnsafeMutableBytes { buffer in
            context.render(filtered, toBitmap: buffer.baseAddress!, rowBytes: w * 8,
                           bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAh, colorSpace: color)
        }
        // Lanczos can undershoot at the edge of a very bright light.
        for i in samples.indices { samples[i] = min(65504, max(0, samples[i])) }
        guard samples.enumerated().contains(where: { $0.offset % 4 != 3 && $0.element > 0 }) else {
            throw SketchError.invalid("The panorama contains no readable lighting.")
        }
        environmentMap = samples.withUnsafeBytes { Data($0) }
        environment = .imported
    }

    static func hdFrame(in size: CGSize) -> CGSize {
        let unit = max(0, min(size.width / 16, size.height / 9))
        return CGSize(width: 16 * unit, height: 9 * unit)
    }

    static func clearColor(_ studio: Self?, light: Bool, increasedContrast: Bool, forPNG: Bool = false) -> MTLClearColor {
        if forPNG && studio?.transparentPNG == true { return MTLClearColorMake(0, 0, 0, 0) }
        switch studio?.backdrop ?? .theme {
        case .theme:
            if light { return MTLClearColorMake(0.933, 0.945, 0.961, 1) }
            return increasedContrast ? MTLClearColorMake(0.015, 0.02, 0.03, 1) : MTLClearColorMake(0.071, 0.082, 0.106, 1)
        case .paper: return rgb(0xE7E9ED)
        case .sand: return rgb(0xE8DFCF)
        case .midnight: return rgb(0x171D29)
        case .slateGradient, .customGradient:
            let start = studio?.gradient?.start ?? SavedCameraView.Studio.defaultStart
            return MTLClearColorMake(Double(start.red) / 255, Double(start.green) / 255, Double(start.blue) / 255, 1)
        }
    }

    private static func rgb(_ hex: UInt32) -> MTLClearColor {
        MTLClearColorMake(Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255, 1)
    }

    // The layout mirrors StudioLighting in Viewport.metal. The directions stay
    // in world space and the tint already includes each source's energy.
    struct Lighting: Sendable {
        var keyDirection = SIMD4<Float>.zero
        var fillDirection = SIMD4<Float>.zero
        var rimDirection = SIMD4<Float>.zero
        var keyTint = SIMD4<Float>.zero
        var fillTint = SIMD4<Float>.zero
        var rimTint = SIMD4<Float>.zero
        var exposure: Float = 0
        var ambient: Float = 0
        var enabled: Float = 0
        var reflections: Float = 0
        var reflectionDepth: UInt32 = 1
        var shadowSpread: Float = 1
        var shadowSamples: UInt32 = 12
        var reflectionSamples: UInt32 = 1
        var occlusionRadius: Float = 0
        var colorBounce: Float = 0
        var reflectedShadowSamples: UInt32 = 0
        var softboxExtents = SIMD4<Float>.zero
        var softboxDirection = SIMD2<Float>(0.8944, -0.4472)
        var zebra = SIMD4<Float>.zero
        var draft = SIMD4<Float>.zero
        // Camera-relative center and inverse diagonal of the Gallery setup.
        var gallery = SIMD4<Float>.zero
        var environment = SIMD4<Float>.zero
        var printResponse = SIMD4<Float>.zero
    }

    var lighting: Lighting {
        let (key, fill, rim) = sources
        let rotation = simd_quatf(angle: Float(lightRotation * .pi / 180), axis: SIMD3(0, 0, 1))
        let scale = 1.75 / (key.energy + fill.energy + rim.energy)
        func direction(_ light: Source) -> SIMD4<Float> { SIMD4(rotation.act(simd_normalize(light.direction)), light.spread) }
        // Scale after normalizing the base rig so muting one light leaves exposure and the other two unchanged.
        func tint(_ light: Source, _ intensity: Double, _ filter: OpaqueSRGB) -> SIMD4<Float> {
            func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            let rgb = filter.rgb
            let transmission = SIMD3(linear(rgb.x), linear(rgb.y), linear(rgb.z))
            return SIMD4(light.tint * transmission * (scale * light.energy * Float(intensity / 100)), 0)
        }
        let extents: SIMD4<Float> = switch softboxShape {
        case .tall: SIMD4(0.29, 0.81, 0.23, 0.70)
        case .strip: SIMD4(0.085, 0.96, 0.07, 0.82)
        case .square: SIMD4(0.56, 0.56, 0.46, 0.46)
        case .wide: SIMD4(0.88, 0.26, 0.76, 0.21)
        }
        let lift = Float(softboxLift * .pi / 180)
        let directionRZ = SIMD2<Float>(0.8944, -0.4472)
        let card = directionRZ * cos(lift) + SIMD2(-directionRZ.y, directionRZ.x) * sin(lift)
        let reflectionSamples: UInt32 = switch reflectionQuality { case .mirror: 1; case .standard: 8; case .fine: 32 }
        let samples: UInt32 = switch shadowQuality { case .fast: 4; case .standard: 12; case .fine: 48 }
        let angle = Float(environmentRotation * .pi / 180)
        let domeGain = Float(environmentIntensity / 100 * (environment == .imported && matchEnvironment ? exposureGain : 1))
        let dome = SIMD4(cos(angle), sin(angle), domeGain, Float(Environment.allCases.firstIndex(of: environment) ?? 0))
        let printResponse = SIMD4<Float>(Float(filmStrength / 100), Float((decal?.opacity ?? 100) / 100),
            Float(StudioDecal.Finish.allCases.firstIndex(of: decal?.finish ?? .inherit) ?? 0), Float(pathPass))
        return Lighting(keyDirection: direction(key), fillDirection: direction(fill), rimDirection: direction(rim),
                        keyTint: tint(key, keyIntensity, keyFilter), fillTint: tint(fill, fillIntensity, fillFilter),
                        rimTint: tint(rim, rimIntensity, rimFilter),
                        exposure: Float(exp2(exposure)), ambient: 0.20, enabled: lightRig == .illustration ? 2 : 1,
                        reflections: Float(reflections / 100), reflectionDepth: reflectionDepth == 2 ? 2 : 1,
                        shadowSpread: Float(shadowSoftness / 100), shadowSamples: shadowSoftness == 0 ? 1 : samples,
                        reflectionSamples: reflectionSamples,
                        occlusionRadius: tracesOcclusion ? Float(occlusionRadiusMM) : (pathPass > 0 ? -1 : 0),
                        colorBounce: tracesOcclusion ? Float(colorBounce / 100) : 0,
                        reflectedShadowSamples: reflectionShadows ? (shadowSoftness == 0 ? 1 : max(1, samples / reflectionSamples)) : 0,
                        softboxExtents: extents * Float(softboxSize / 100), softboxDirection: card,
                        environment: dome, printResponse: printResponse)
    }

    private typealias Source = (direction: SIMD3<Float>, spread: Float, energy: Float, tint: SIMD3<Float>)

    private var sources: (Source, Source, Source) {
        switch lightRig {
        case .softbox, .illustration:
            ((SIMD3(-0.5, -0.8, 1), 0.30, 6, SIMD3(1, 0.95, 0.88)),
             (SIMD3(0.7, 0.6, 0.7), 0.23, 3, SIMD3(0.76, 0.87, 1)),
             (SIMD3(0.8, -0.3, 0.05), 0.32, 1.4, SIMD3(1, 1, 1)))
        case .rim:
            ((SIMD3(-0.9, 0.3, 0.6), 0.17, 9, SIMD3(0.84, 0.92, 1)),
             (SIMD3(0.8, 0.6, 0.85), 0.20, 7, SIMD3(1, 0.88, 0.74)),
             (SIMD3(0.2, -0.7, 0.9), 0.38, 1.2, SIMD3(1, 1, 1)))
        case .gallery:
            ((SIMD3(-0.88, -0.58, 0.95), 0.38, 7.0, SIMD3(1, 0.89, 0.76)),
             (SIMD3(-0.36, 0.85, 0.90), 0.46, 3.4, SIMD3(0.70, 0.85, 1)),
             (SIMD3(0.92, 0.28, 0.45), 0.16, 2.6, SIMD3(0.78, 0.90, 1)))
        case .warm:
            ((SIMD3(-0.65, -0.7, 0.95), 0.42, 5, SIMD3(1, 0.82, 0.62)),
             (SIMD3(0.3, 0.8, 0.95), 0.34, 2.8, SIMD3(0.65, 0.8, 1)),
             (SIMD3(0.9, -0.1, 0.4), 0.22, 2, SIMD3(1, 0.94, 0.81)))
        }
    }
}

extension SavedCameraView.Studio.LightRig {
    var title: String {
        switch self {
        case .softbox: "Softbox"; case .rim: "Rim Highlights"; case .warm: "Warm Workshop"
        case .gallery: "Gallery"; case .illustration: "Illustration"
        }
    }
}

extension SavedCameraView.Studio.Finish {
    var title: String {
        switch self { case .original: "Original"; case .metallic: "Metallic"; case .powder: "Powder Coat" }
    }
}

extension SavedCameraView.Studio.Backdrop {
    var title: String {
        switch self {
        case .theme: "Theme"; case .paper: "Paper"; case .sand: "Sand"; case .midnight: "Midnight"
        case .slateGradient: "Slate Gradient"; case .customGradient: "Custom Gradient"
        }
    }
}

extension BodyAppearancePreset {
    var studioOpacity: Float {
        switch self { case .custom(let f): Float(f.opacity ?? 1); case .glass: 0.28; case .acrylic: 0.55; case .frostedGlass: 0.68; case .amberGrease: 0.52; default: 1 }
    }

    var translucent: Bool { studioOpacity < 1 }

    var displayName: String {
        switch self {
        case .flyCutAluminum: return "Fly-Cut Aluminum"
        case .custom(let finish): return "Custom \(finish.hex)"
        default:
            var out = ""
            for ch in rawValue {
                if ch.isUppercase { out.append(" ") }
                out.append(out.isEmpty ? ch.uppercased() : String(ch))
            }
            return out
        }
    }

    // sRGB tint, metallic weight, perceptual roughness, shader detail ID, and grain scale.
    var studioMaterial: (color: SIMD3<Float>, metallic: Float, roughness: Float, detail: Float, scale: Float)? {
        func m(_ r: Float, _ g: Float, _ b: Float, _ met: Float, _ ro: Float, _ d: Float = 0)
            -> (SIMD3<Float>, Float, Float, Float, Float) { (SIMD3(r, g, b), met, ro, d, 0) }
        func b(_ r: UInt8, _ g: UInt8, _ bl: UInt8, _ met: Float, _ ro: Float, _ d: Float = 0)
            -> (SIMD3<Float>, Float, Float, Float, Float) { (OpaqueSRGB(r, g, bl).rgb, met, ro, d, 0) }
        switch self {
        case .default: return nil
        case .plastic: return m(0.19, 0.53, 0.60, 0, 0.61)
        case .steel: return m(0.51, 0.60, 0.69, 0.92, 0.24)
        case .aluminum: return m(0.80, 0.79, 0.75, 0.75, 0.43)
        case .brushedAluminum: return m(0.76, 0.79, 0.83, 0.88, 0.48, 1)
        case .polishedSteel: return m(0.64, 0.70, 0.76, 0.98, 0.09)
        case .anodizedBlue: return m(0.09, 0.38, 0.76, 0.64, 0.37)
        case .brass: return m(0.93, 0.72, 0.32, 0.91, 0.31)
        case .copper: return m(0.94, 0.53, 0.34, 0.95, 0.27)
        case .castIron: return m(0.32, 0.33, 0.35, 0.56, 0.82, 8)
        case .knurledSteel: return m(0.56, 0.61, 0.67, 0.93, 0.30, 9)
        case .knurledBrass: return m(0.93, 0.69, 0.31, 0.90, 0.32, 9)
        case .groundSteel: return m(0.64, 0.68, 0.71, 0.96, 0.25, 17)
        case .amberGrease: return m(0.94, 0.51, 0.09, 0, 0.11, 18)
        case .frostedGlass: return m(0.80, 0.91, 0.95, 0, 0.69, 19)
        case .oilFilm: return m(0.54, 0.57, 0.61, 0.94, 0.14, 20)
        case .wornSteel: return m(0.48, 0.49, 0.50, 0.87, 0.44, 21)
        case .flyCutAluminum: return m(0.85, 0.87, 0.89, 0.93, 0.25, 22)
        case .engravedBrass: return m(0.92, 0.65, 0.27, 0.91, 0.31, 23)
        case .glass: return m(0.70, 0.90, 0.85, 0, 0.08, 12)
        case .acrylic: return m(0.28, 0.64, 0.91, 0, 0.18, 13)
        case .rubber: return m(0.13, 0.14, 0.16, 0, 0.93)
        case .brushedTitanium: return m(0.59, 0.63, 0.68, 0.90, 0.39, 2)
        case .satinBronze: return m(0.77, 0.50, 0.29, 0.88, 0.43)
        case .polishedGold: return m(1.00, 0.81, 0.40, 0.99, 0.10)
        case .anodizedBlack: return m(0.16, 0.18, 0.21, 0.61, 0.33)
        case .anodizedRed: return m(0.78, 0.12, 0.10, 0.66, 0.32)
        case .ceramicIvory: return m(0.95, 0.91, 0.81, 0, 0.23)
        case .racingEnamel: return m(0.035, 0.325, 0.235, 0, 0.12)
        case .texturedNylon: return m(0.235, 0.25, 0.27, 0, 0.86, 3)
        case .turnedAluminum: return m(0.81, 0.84, 0.87, 0.96, 0.31, 4)
        case .turnedSteel: return m(0.49, 0.54, 0.61, 0.95, 0.23, 4)
        case .turnedBrass: return m(0.93, 0.71, 0.38, 0.94, 0.27, 4)
        case .cobaltMetallic: return b(14, 69, 159, 0.68, 0.38, 5)
        case .garnetMetallic: return b(161, 16, 37, 0.64, 0.36, 5)
        case .pearlWhite: return b(230, 227, 216, 0.32, 0.42, 5)
        case .carbonTwill: return b(46, 52, 60, 0.42, 0.35, 24.25)
        case .slickRubber: return b(36, 37, 40, 0.04, 0.79, 26)
        case .anodizedTitanium: return b(98, 92, 168, 0.84, 0.27, 27)
        case .forgedMagnesium: return b(171, 142, 86, 0.83, 0.44, 28)
        case .auroraPearl: return b(15, 128, 138, 0.49, 0.3, 29)
        case .milledAluminum: return b(190, 202, 214, 0.95, 0.34, 30)
        case .mahogany: return b(151, 59, 30, 0.015, 0.33, 36)
        case .marineVarnish: return b(189, 85, 35, 0.02, 0.19, 37)
        case .polishedChrome: return b(218, 228, 239, 0.99, 0.075, 16)
        case .blackLeather: return b(39, 38, 40, 0, 0.59, 39)
        case .stitchedLeather: return b(247, 224, 183, 0, 0.57, 38)
        case .brushedBronze: return b(197, 133, 74, 0.89, 0.33, 2)
        case .walnut: return b(134, 70, 36, 0.03, 0.44, 31)
        case .oak: return b(205, 148, 79, 0.01, 0.57, 32)
        case .agedBrass: return b(198, 142, 59, 0.83, 0.41, 33)
        case .leather: return b(104, 42, 24, 0.02, 0.64, 34)
        case .wovenLinen: return b(240, 214, 160, 0, 0.88, 35)
        case .rossoMetallic: return b(209, 17, 27, 0.57, 0.31, 5)
        case .satinSteel: return b(164, 182, 198, 0.93, 0.34, 43)
        case .hairlineSilver: return b(225, 222, 216, 0.97, 0.21, 44)
        case .engineTurnedGold: return b(254, 185, 79, 0.95, 0.25, 45)
        case .emeraldGlaze: return b(11, 124, 95, 0.48, 0.26, 46)
        case .midnightGlaze: return b(19, 61, 151, 0.53, 0.24, 46)
        case .pianoWalnut: return b(129, 57, 25, 0.04, 0.29, 47)
        case .custom(let finish):
            // The integral part selects the finish, the fractional part encodes a half turn (180°).
            func oriented(_ code: Float) -> Float {
                let angle = (finish.grainAngleDegrees ?? (finish.texture == .twill ? 45 : 0)) + 180
                // Never round to the next detail ID even with a nearly complete turn.
                return min((code + 1).nextDown, code + Float(angle.truncatingRemainder(dividingBy: 180) / 180))
            }
            let detail: Float = switch finish.texture {
            case .brushed: 2; case .textured: 3; case .turned: 4; case .metallicFlake: 5; case .pearl: 29
            case .leather: 39; case .rubber: 26; case .enamel: 41; case .ceramic: 42
            case .twill: oriented(24); case .milled: oriented(30); case .wood: oriented(40)
            case .satin: oriented(43); case .hairline: oriented(44); case .guilloche: 45
            case .glaze: 46; case .lacquer: oriented(47)
            case .oxidized: 14; case .anodized: 15; case .polished: 16; case nil: 0
            }
            return (finish.rgb, Float(finish.metallic), Float(finish.roughness), detail, Float(finish.grainScale ?? 1))
        }
    }

    var surface: (color: SIMD3<Float>, metallic: Float, roughness: Float)? {
        studioMaterial.map { ($0.color, $0.metallic, $0.roughness) }
    }
}
