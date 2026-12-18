import Foundation
import CoreImage
import MacCadSketch
import MacCadCore
import Metal
import simd

struct StudioSettings: Equatable, Sendable {
    enum Preset: String, CaseIterable, Sendable {
        case showcase, gallery, cinema, interactive, pathTrace, illustration, precision, workshop, classic

        var title: String { self == .pathTrace ? "Path Trace" : rawValue.capitalized }

        var settings: StudioSettings {
            switch self {
            case .showcase:
                return StudioSettings(lightRotation: 10, exposure: 0.1, backdrop: .slateGradient,
                               showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 85)
            case .gallery:
                var photo = StudioSettings(lightRig: .gallery, exposure: 0.15, backdrop: .customGradient,
                                           showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 95)
                photo.gradientStart = OpaqueSRGB(5, 10, 20)
                photo.gradientEnd = OpaqueSRGB(66, 91, 115)
                photo.gradientAngle = 28
                photo.softboxSize = 120
                photo.shadowSoftness = 80
                photo.reflectionQuality = .standard
                return photo
            case .cinema:
                var photo = Self.gallery.settings
                photo.environment = .atelier
                photo.environmentIntensity = 90
                photo.environmentRotation = 25
                photo.filmStrength = 85
                photo.exposure = -0.35
                photo.gradientStart = OpaqueSRGB(4, 6, 13)
                photo.gradientEnd = OpaqueSRGB(37, 55, 78)
                photo.gradientAngle = 32
                photo.softboxShape = .strip
                photo.softboxSize = 105
                photo.fillIntensity = 55
                photo.rimIntensity = 150
                photo.focalLengthMM = 75
                return photo
            case .pathTrace:
                var photo = Self.interactive.settings
                photo.pathSamples = 16
                photo.shadowQuality = .fast
                photo.reflectionQuality = .mirror
                return photo
            case .interactive:
                var photo = Self.cinema.settings
                photo.rayTracing = StudioSettings.rayTracingSupported
                photo.reflectionDepth = 2
                photo.shadowQuality = .standard
                photo.reflectionShadows = true
                return photo
            case .illustration:
                return StudioSettings(lightRig: .illustration, lightRotation: -12, backdrop: .paper,
                                      showsModelEdges: true, showsGroundShadow: true, reflections: 0)
            case .precision:
                return StudioSettings(lightRig: .rim, lightRotation: -25, backdrop: .paper,
                               showsModelEdges: true, showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 50)
            case .workshop:
                return StudioSettings(lightRig: .warm, lightRotation: 35, exposure: 0.2, backdrop: .midnight,
                               showsGroundShadow: true, showsAmbientOcclusion: true, reflections: 95)
            case .classic:
                return StudioSettings()
            }
        }
    }

    // Lighting presets and inspection settings are independent.
    func applying(_ preset: Preset) -> StudioSettings {
        var settings = preset.settings
        settings.zebraCount = zebraCount
        settings.zebraAngle = zebraAngle
        settings.draftDirection = draftDirection
        settings.draftAngle = draftAngle
        settings.explodedPercent = explodedPercent
        settings.environmentMap = environmentMap
        settings.decal = decal
        settings.matchEnvironment = matchEnvironment
        return settings
    }

    typealias Environment = SavedCameraView.Studio.Environment
    var environment = Environment.off
    var filmStrength = 0.0
    var environmentIntensity = 100.0
    var environmentRotation = 0.0
    private var probe: Data?
    var environmentMap: Data? {
        get { probe }
        set {
            if probe != newValue { exposureGain = Self.meter(newValue) }
            probe = newValue
        }
    }
    var matchEnvironment = false
    var decal: SavedCameraView.Studio.Decal?
    private(set) var exposureGain = 1.0

    // Weight each equirectangular row by the solid angle it covers.
    static func meter(_ data: Data?) -> Double {
        let w = SavedCameraView.Studio.environmentWidth, h = SavedCameraView.Studio.environmentHeight
        guard let data, data.count == w * h * 8 else { return 1 }
        return data.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: Float16.self)
            var total = 0.0, area = 0.0
            for row in 0..<h {
                let weight = sin(.pi * (Double(row) + 0.5) / Double(h))
                area += weight * Double(w)
                for column in 0..<w {
                    let i = (row * w + column) * 4
                    let y = 0.2126 * Double(values[i]) + 0.7152 * Double(values[i+1]) + 0.0722 * Double(values[i+2])
                    total += weight * y
                }
            }
            return total > 0 ? min(1024, max(1.0 / 1024, area / total)) : 1
        }
    }
    var focalLengthMM = 37.0
    var depthOfField = false
    var aperture = 4.0
    var focusOffsetMM = 0.0
    var explodedPercent = 0.0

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

    typealias SoftboxShape = SavedCameraView.Studio.SoftboxShape
    typealias ReflectionQuality = SavedCameraView.Studio.ReflectionQuality
    typealias ShadowQuality = SavedCameraView.Studio.ShadowQuality
    typealias LightRig = SavedCameraView.Studio.LightRig
    typealias Finish = SavedCameraView.Studio.Finish
    typealias PullDirection = SavedCameraView.Studio.PullDirection
    enum SurfaceInspection: CaseIterable, Sendable { case off, zebra, draft }
    typealias Backdrop = SavedCameraView.Studio.Backdrop

    init(saved: SavedCameraView.Studio) {
        self.init(lightRig: saved.lightRig, lightRotation: saved.lightRotation, exposure: saved.exposure,
                  finish: saved.finish, backdrop: saved.backdrop, transparentPNG: saved.transparentPNG,
                  showsModelEdges: saved.showsModelEdges, showsGroundShadow: saved.showsGroundShadow,
                  showsAmbientOcclusion: saved.showsAmbientOcclusion, reflections: saved.reflections)
        environment = saved.environment
        filmStrength = saved.filmStrength
        environmentRotation = saved.environmentRotation
        environmentIntensity = saved.environmentIntensity
        environmentMap = saved.environmentMap
        matchEnvironment = saved.matchEnvironment
        decal = saved.decal
        focalLengthMM = saved.focalLengthMM
        depthOfField = saved.depthOfField
        aperture = saved.aperture
        focusOffsetMM = saved.focusOffsetMM
        explodedPercent = saved.explodedPercent
        framesForHD = saved.framesForHD
        rayTracing = saved.rayTracing
        pathSamples = saved.pathSamples ?? 0
        reflectionDepth = saved.reflectionDepth
        reflectionShadows = saved.reflectionShadows
        shadowSoftness = saved.shadowSoftness
        shadowQuality = saved.shadowQuality
        softboxShape = saved.softboxShape
        softboxSize = saved.softboxSize
        softboxLift = saved.softboxLift
        reflectionQuality = saved.reflectionQuality
        occlusionRadiusMM = saved.occlusionRadiusMM
        colorBounce = saved.colorBounce
        keyIntensity = saved.keyIntensity
        fillIntensity = saved.fillIntensity
        rimIntensity = saved.rimIntensity
        keyFilter = saved.keyFilter
        fillFilter = saved.fillFilter
        rimFilter = saved.rimFilter
        gradientStart = saved.gradientStart
        gradientEnd = saved.gradientEnd
        gradientAngle = saved.gradientAngle
        inspection = saved.draftAnalysis ? .draft : (saved.zebraStripes ? .zebra : .off)
        draftDirection = saved.draftDirection
        draftAngle = saved.draftAngle
        zebraAngle = saved.zebraAngle
        zebraCount = saved.zebraCount
    }

    func snapshot() throws -> SavedCameraView.Studio {
        try .init(lightRig: lightRig, finish: finish, backdrop: backdrop, lightRotation: lightRotation,
                  exposure: exposure, reflections: reflections, showsModelEdges: showsModelEdges,
                  showsGroundShadow: showsGroundShadow, showsAmbientOcclusion: showsAmbientOcclusion,
                  transparentPNG: transparentPNG, framesForHD: framesForHD, rayTracing: rayTracing,
                  pathSamples: pathSamples, reflectionDepth: reflectionDepth,
                  reflectionShadows: reflectionShadows,
                  shadowSoftness: shadowSoftness, shadowQuality: shadowQuality,
                  softboxShape: softboxShape, softboxSize: softboxSize, softboxLift: softboxLift,
                  reflectionQuality: reflectionQuality,
                  occlusionRadiusMM: occlusionRadiusMM, colorBounce: colorBounce,
                  keyIntensity: keyIntensity, fillIntensity: fillIntensity, rimIntensity: rimIntensity,
                  keyFilter: keyFilter, fillFilter: fillFilter, rimFilter: rimFilter,
                  gradientStart: gradientStart, gradientEnd: gradientEnd, gradientAngle: gradientAngle,
                  zebraStripes: zebraStripes, zebraAngle: zebraAngle, zebraCount: zebraCount,
                  draftAnalysis: draftAnalysis, draftDirection: draftDirection, draftAngle: draftAngle,
                  environment: environment, environmentIntensity: environmentIntensity,
                  environmentRotation: environmentRotation, environmentMap: environmentMap,
                  matchEnvironment: matchEnvironment, decal: decal, filmStrength: filmStrength,
                  focalLengthMM: focalLengthMM, depthOfField: depthOfField, aperture: aperture,
                  focusOffsetMM: focusOffsetMM, explodedPercent: explodedPercent)
    }

    static let intensityRange = 0.0...300.0
    static let lightRotationRange = -180.0...180.0
    static let exposureRange = -2.0...2.0
    static let shadowSoftnessRange = 0.0...200.0
    static let colorBounceRange = 0.0...100.0
    static let occlusionRadiusRange = 0.0...100.0
    static let reflectionsRange = 0.0...100.0
    struct Gradient {
        let start, end: OpaqueSRGB
        let angle: Double
    }

    static let gradientAngleRange = -180.0...180.0
    var gradientStart = SavedCameraView.Studio.defaultStart
    var gradientEnd = SavedCameraView.Studio.defaultEnd
    var gradientAngle = 0.0 {
        didSet { gradientAngle = Self.bounded(gradientAngle, to: Self.gradientAngleRange) }
    }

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
    var keyIntensity = 100.0 {
        didSet { keyIntensity = Self.bounded(keyIntensity, to: Self.intensityRange) }
    }
    var fillIntensity = 100.0 {
        didSet { fillIntensity = Self.bounded(fillIntensity, to: Self.intensityRange) }
    }
    var rimIntensity = 100.0 {
        didSet { rimIntensity = Self.bounded(rimIntensity, to: Self.intensityRange) }
    }
    var lightRotation: Double {
        didSet { lightRotation = Self.bounded(lightRotation, to: Self.lightRotationRange) }
    }
    var exposure: Double {
        didSet { exposure = Self.bounded(exposure, to: Self.exposureRange) }
    }
    var reflections: Double {
        didSet { reflections = Self.bounded(reflections, to: Self.reflectionsRange) }
    }
    var finish: Finish
    var backdrop: Backdrop
    var transparentPNG: Bool
    var framesForHD = false
    static let zebraAngleRange = SavedCameraView.Studio.zebraAngleRange
    static let zebraCountRange = SavedCameraView.Studio.zebraCountRange
    var inspection = SurfaceInspection.off
    var inspectingSurface: Bool { inspection != .off }
    var zebraStripes: Bool {
        get { inspection == .zebra }
        set {
            if newValue { inspection = .zebra }
            else if inspection == .zebra { inspection = .off }
        }
    }
    var draftAnalysis: Bool {
        get { inspection == .draft }
        set {
            if newValue { inspection = .draft }
            else if inspection == .draft { inspection = .off }
        }
    }
    static let draftAngleRange = SavedCameraView.Studio.draftAngleRange
    var draftDirection = PullDirection.positiveZ
    var draftAngle = 3.0 {
        didSet { draftAngle = draftAngle.isFinite ? Self.bounded(draftAngle, to: Self.draftAngleRange) : 3 }
    }
    var zebraAngle = 0.0 {
        didSet { zebraAngle = Self.bounded(zebraAngle, to: Self.zebraAngleRange) }
    }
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
    static let softboxSizeRange = SavedCameraView.Studio.softboxSizeRange
    static let softboxLiftRange = SavedCameraView.Studio.softboxLiftRange
    var softboxSize: Double = 100 {
        didSet { softboxSize = Self.bounded(softboxSize, to: Self.softboxSizeRange) }
    }
    var softboxLift: Double = 0 {
        didSet { softboxLift = Self.bounded(softboxLift, to: Self.softboxLiftRange) }
    }
    var reflectionQuality: ReflectionQuality = .mirror
    var occlusionRadiusMM = 0.0 {
        didSet { occlusionRadiusMM = Self.bounded(occlusionRadiusMM, to: Self.occlusionRadiusRange) }
    }
    var colorBounce = 0.0 {
        didSet { colorBounce = Self.bounded(colorBounce, to: Self.colorBounceRange) }
    }
    var tracesOcclusion: Bool { !inspectingSurface && rayTracing && showsAmbientOcclusion && (pathPass > 0 || occlusionRadiusMM > 0) }
    var shadowSoftness = 100.0 {
        didSet { shadowSoftness = Self.bounded(shadowSoftness, to: Self.shadowSoftnessRange) }
    }
    var shadowQuality: ShadowQuality = .standard
    // During orbit keep direct ray shadows and mirror reflections. Full shading
    // returns on the idle redraw. Never downgrade saved views or image exports.
    var movingPreview: StudioSettings {
        guard rayTracing, !inspectingSurface else { return self }
        var quick = self
        quick.reflectionQuality = .mirror
        quick.shadowSoftness = 0
        quick.reflectionDepth = 1
        quick.reflectionShadows = false
        quick.showsAmbientOcclusion = false
        return quick
    }

    static let rayTracingSupported = MTLCreateSystemDefaultDevice()?.supportsRaytracingFromRender == true

    static func hdFrame(in size: CGSize) -> CGSize {
        let unit = max(0, min(size.width / 16, size.height / 9))
        return CGSize(width: 16 * unit, height: 9 * unit)
    }
    var showsModelEdges: Bool
    var showsGroundShadow: Bool
    var showsAmbientOcclusion: Bool

    init(lightRig: LightRig = .softbox, lightRotation: Double = 0, exposure: Double = 0, finish: Finish = .original,
         backdrop: Backdrop = .theme, transparentPNG: Bool = false, showsModelEdges: Bool = false,
         showsGroundShadow: Bool = false, showsAmbientOcclusion: Bool = false, reflections: Double = 75) {
        self.lightRig = lightRig
        self.lightRotation = Self.bounded(lightRotation, to: Self.lightRotationRange)
        self.exposure = Self.bounded(exposure, to: Self.exposureRange)
        self.reflections = Self.bounded(reflections, to: Self.reflectionsRange)
        self.finish = finish; self.backdrop = backdrop
        self.transparentPNG = transparentPNG; self.showsModelEdges = showsModelEdges
        self.showsGroundShadow = showsGroundShadow
        self.showsAmbientOcclusion = showsAmbientOcclusion
    }

    static func clearColor(_ studio: Self?, light: Bool, increasedContrast: Bool, forPNG: Bool = false) -> MTLClearColor {
        if forPNG && studio?.transparentPNG == true { return MTLClearColorMake(0, 0, 0, 0) }
        switch studio?.backdrop ?? .theme {
        case .theme:
            if light { return MTLClearColorMake(0.933, 0.945, 0.961, 1) }
            if increasedContrast { return MTLClearColorMake(0.015, 0.02, 0.03, 1) }
            return MTLClearColorMake(0.071, 0.082, 0.106, 1)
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

    private static func bounded(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : 0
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
        func direction(_ light: Source) -> SIMD4<Float> {
            SIMD4(rotation.act(simd_normalize(light.direction)), light.spread)
        }
        // Scale after normalizing the base rig so muting one light
        // leaves the exposure and the other two sources unchanged.
        func tint(_ light: Source, _ intensity: Double, _ filter: OpaqueSRGB) -> SIMD4<Float> {
            // Convert sRGB once per light. Direct shading, reflected cards
            // and traced reflections all use this same linear energy.
            func linear(_ c: Float) -> Float {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let rgb = filter.rgb
            let transmission = SIMD3(linear(rgb.x), linear(rgb.y), linear(rgb.z))
            return SIMD4(light.tint * transmission * (scale * light.energy * Float(intensity / 100)), 0)
        }
        // Half-width and half-height of the key and fill cards at unit
        // distance. Tall reproduces the original Studio light rig exactly.
        let extents: SIMD4<Float> = switch softboxShape {
        case .tall: SIMD4(0.29, 0.81, 0.23, 0.70)
        case .strip: SIMD4(0.085, 0.96, 0.07, 0.82)
        case .square: SIMD4(0.56, 0.56, 0.46, 0.46)
        case .wide: SIMD4(0.88, 0.26, 0.76, 0.21)
        }
        // Rotate the reflection cards upward independently of the lights.
        // Preserve the original shader inputs at zero lift.
        let lift = Float(softboxLift * .pi / 180)
        let directionRZ = SIMD2<Float>(0.8944, -0.4472)
        let card = directionRZ * cos(lift) + SIMD2(-directionRZ.y, directionRZ.x) * sin(lift)
        let reflectionSamples: UInt32 = switch reflectionQuality {
        case .mirror: 1
        case .standard: 8
        case .fine: 32
        }
        let samples: UInt32 = switch shadowQuality {
        case .fast: 4
        case .standard: 12
        case .fine: 48
        }
        let angle = Float(environmentRotation * .pi / 180)
        let dome = SIMD4(cos(angle), sin(angle), Float(environmentIntensity / 100 * (environment == .imported && matchEnvironment ? exposureGain : 1)),
                         Float(Environment.allCases.firstIndex(of: environment) ?? 0))
        let printResponse = SIMD4<Float>(Float(filmStrength / 100), Float((decal?.opacity ?? 100) / 100),
            Float(StudioDecal.Finish.allCases.firstIndex(of: decal?.finish ?? .inherit) ?? 0), Float(pathPass))
        return Lighting(keyDirection: direction(key), fillDirection: direction(fill), rimDirection: direction(rim),
                        keyTint: tint(key, keyIntensity, keyFilter), fillTint: tint(fill, fillIntensity, fillFilter),
                        rimTint: tint(rim, rimIntensity, rimFilter),
                        exposure: Float(exp2(exposure)), ambient: 0.20, enabled: lightRig == .illustration ? 2 : 1, reflections: Float(reflections / 100),
                        reflectionDepth: reflectionDepth == 2 ? 2 : 1, shadowSpread: Float(shadowSoftness / 100),
                        shadowSamples: shadowSoftness == 0 ? 1 : samples, reflectionSamples: reflectionSamples,
                        occlusionRadius: tracesOcclusion ? Float(occlusionRadiusMM) : (pathPass > 0 ? -1 : 0),
                        colorBounce: tracesOcclusion ? Float(colorBounce / 100) : 0,
                        reflectedShadowSamples: reflectionShadows ? (shadowSoftness == 0 ? 1 : max(1, samples / reflectionSamples)) : 0,
                        softboxExtents: extents * Float(softboxSize / 100), softboxDirection: card, environment: dome,
                        printResponse: printResponse)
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
        case .softbox: "Softbox"
        case .rim: "Rim Highlights"
        case .warm: "Warm Workshop"
        case .gallery: "Gallery"
        case .illustration: "Illustration"
        }
    }
}

extension SavedCameraView.Studio.Finish {
    var title: String {
        switch self {
        case .original: "Original"
        case .metallic: "Metallic"
        case .powder: "Powder Coat"
        }
    }
}

extension SavedCameraView.Studio.Backdrop {
    var title: String {
        switch self {
        case .theme: "Theme"
        case .paper: "Paper"
        case .sand: "Sand"
        case .midnight: "Midnight"
        case .slateGradient: "Slate Gradient"
        case .customGradient: "Custom Gradient"
        }
    }
}

extension BodyAppearancePreset {
    var studioOpacity: Float {
        switch self {
        case .glass: 0.28
        case .acrylic: 0.55
        case .frostedGlass: 0.68
        case .amberGrease: 0.52
        default: 1
        }
    }

    var translucent: Bool { studioOpacity < 1 }

    var displayName: String {
        switch self {
        case .brushedAluminum: "Brushed Aluminum"
        case .polishedSteel: "Polished Steel"
        case .anodizedBlue: "Anodized Blue"
        case .castIron: "Cast Iron"
        case .brushedTitanium: "Brushed Titanium"
        case .satinBronze: "Satin Bronze"
        case .polishedGold: "Polished Gold"
        case .anodizedBlack: "Anodized Black"
        case .anodizedRed: "Anodized Red"
        case .ceramicIvory: "Ceramic Ivory"
        case .racingEnamel: "Racing Enamel"
        case .texturedNylon: "Textured Nylon"
        case .turnedAluminum: "Turned Aluminum"
        case .turnedSteel: "Turned Steel"
        case .turnedBrass: "Turned Brass"
        case .cobaltMetallic: "Cobalt Metallic"
        case .garnetMetallic: "Garnet Metallic"
        case .pearlWhite: "Pearl White"
        case .carbonTwill: "Carbon Twill"
        case .slickRubber: "Slick Rubber"
        case .anodizedTitanium: "Anodized Titanium"
        case .forgedMagnesium: "Forged Magnesium"
        case .auroraPearl: "Aurora Pearl"
        case .milledAluminum: "Milled Aluminum"
        case .agedBrass: "Aged Brass"
        case .wovenLinen: "Woven Linen"
        case .marineVarnish: "Marine Varnish"
        case .polishedChrome: "Polished Chrome"
        case .stitchedLeather: "Stitched Leather"
        case .brushedBronze: "Brushed Bronze"
        case .rossoMetallic: "Rosso Metallic"
        case .knurledSteel: "Knurled Steel"
        case .knurledBrass: "Knurled Brass"
        case .groundSteel: "Ground Steel"
        case .amberGrease: "Amber Grease"
        case .frostedGlass: "Frosted Glass"
        case .oilFilm: "Oil Film"
        case .wornSteel: "Worn Steel"
        case .flyCutAluminum: "Fly-Cut Aluminum"
        case .engravedBrass: "Engraved Brass"
        case .custom(let finish): "Custom \(finish.hex)"
        default: rawValue.capitalized
        }
    }

    // sRGB tint, metallic weight and perceptual roughness for both viewing modes.
    var surface: (color: SIMD3<Float>, metallic: Float, roughness: Float)? {
        switch self {
        case .default: nil
        case .plastic: (SIMD3(0.19, 0.53, 0.60), 0, 0.61)
        case .steel: (SIMD3(0.51, 0.60, 0.69), 0.92, 0.24)
        case .aluminum: (SIMD3(0.80, 0.79, 0.75), 0.75, 0.43)
        case .brushedAluminum: (SIMD3(0.76, 0.79, 0.83), 0.88, 0.48)
        case .polishedSteel: (SIMD3(0.64, 0.70, 0.76), 0.98, 0.09)
        case .anodizedBlue: (SIMD3(0.09, 0.38, 0.76), 0.64, 0.37)
        case .brass: (SIMD3(0.93, 0.72, 0.32), 0.91, 0.31)
        case .copper: (SIMD3(0.94, 0.53, 0.34), 0.95, 0.27)
        case .castIron: (SIMD3(0.32, 0.33, 0.35), 0.56, 0.82)
        case .knurledSteel: (SIMD3(0.56, 0.61, 0.67), 0.93, 0.30)
        case .knurledBrass: (SIMD3(0.93, 0.69, 0.31), 0.90, 0.32)
        case .groundSteel: (SIMD3(0.64, 0.68, 0.71), 0.96, 0.25)
        case .amberGrease: (SIMD3(0.94, 0.51, 0.09), 0, 0.11)
        case .frostedGlass: (SIMD3(0.80, 0.91, 0.95), 0, 0.69)
        case .oilFilm: (SIMD3(0.54, 0.57, 0.61), 0.94, 0.14)
        case .wornSteel: (SIMD3(0.48, 0.49, 0.50), 0.87, 0.44)
        case .flyCutAluminum: (SIMD3(0.85, 0.87, 0.89), 0.93, 0.25)
        case .engravedBrass: (SIMD3(0.92, 0.65, 0.27), 0.91, 0.31)
        case .glass: (SIMD3(0.70, 0.90, 0.85), 0, 0.08)
        case .acrylic: (SIMD3(0.28, 0.64, 0.91), 0, 0.18)
        case .rubber: (SIMD3(0.13, 0.14, 0.16), 0, 0.93)
        case .brushedTitanium: (SIMD3(0.59, 0.63, 0.68), 0.90, 0.39)
        case .satinBronze: (SIMD3(0.77, 0.50, 0.29), 0.88, 0.43)
        case .polishedGold: (SIMD3(1.00, 0.81, 0.40), 0.99, 0.10)
        case .anodizedBlack: (SIMD3(0.16, 0.18, 0.21), 0.61, 0.33)
        case .anodizedRed: (SIMD3(0.78, 0.12, 0.10), 0.66, 0.32)
        case .ceramicIvory: (SIMD3(0.95, 0.91, 0.81), 0, 0.23)
        case .racingEnamel: (SIMD3(0.035, 0.325, 0.235), 0, 0.12)
        case .texturedNylon: (SIMD3(0.235, 0.25, 0.27), 0, 0.86)
        case .turnedAluminum: (SIMD3(0.81, 0.84, 0.87), 0.96, 0.31)
        case .turnedSteel: (SIMD3(0.49, 0.54, 0.61), 0.95, 0.23)
        case .turnedBrass: (SIMD3(0.93, 0.71, 0.38), 0.94, 0.27)
        case .cobaltMetallic: (OpaqueSRGB(14, 69, 159).rgb, 0.68, 0.38)
        case .garnetMetallic: (OpaqueSRGB(161, 16, 37).rgb, 0.64, 0.36)
        case .pearlWhite: (OpaqueSRGB(230, 227, 216).rgb, 0.32, 0.42)
        case .carbonTwill: (OpaqueSRGB(46, 52, 60).rgb, 0.42, 0.35)
        case .slickRubber: (OpaqueSRGB(36, 37, 40).rgb, 0.04, 0.79)
        case .anodizedTitanium: (OpaqueSRGB(98, 92, 168).rgb, 0.84, 0.27)
        case .forgedMagnesium: (OpaqueSRGB(171, 142, 86).rgb, 0.83, 0.44)
        case .auroraPearl: (OpaqueSRGB(15, 128, 138).rgb, 0.49, 0.3)
        case .milledAluminum: (OpaqueSRGB(190, 202, 214).rgb, 0.95, 0.34)
        case .mahogany: (OpaqueSRGB(151, 59, 30).rgb, 0.015, 0.33)
        case .marineVarnish: (OpaqueSRGB(189, 85, 35).rgb, 0.02, 0.19)
        case .polishedChrome: (OpaqueSRGB(218, 228, 239).rgb, 0.99, 0.075)
        case .stitchedLeather: (OpaqueSRGB(247, 224, 183).rgb, 0, 0.57)
        case .brushedBronze: (OpaqueSRGB(197, 133, 74).rgb, 0.89, 0.33)
        case .walnut: (OpaqueSRGB(134, 70, 36).rgb, 0.03, 0.44)
        case .oak: (OpaqueSRGB(205, 148, 79).rgb, 0.01, 0.57)
        case .agedBrass: (OpaqueSRGB(198, 142, 59).rgb, 0.83, 0.41)
        case .leather: (OpaqueSRGB(104, 42, 24).rgb, 0.02, 0.64)
        case .wovenLinen: (OpaqueSRGB(240, 214, 160).rgb, 0, 0.88)
        case .rossoMetallic: (OpaqueSRGB(209, 17, 27).rgb, 0.57, 0.31)
        case .custom(let finish): (finish.rgb, Float(finish.metallic), Float(finish.roughness))
        }
    }
}
