import Foundation
import Metal
import simd

struct StudioSettings: Equatable, Sendable {
    enum LightRig: String, CaseIterable, Hashable, Sendable {
        case softbox, rim, warm

        var title: String {
            switch self {
            case .softbox: "Softbox"
            case .rim: "Rim Highlights"
            case .warm: "Warm Workshop"
            }
        }
    }

    enum Finish: String, CaseIterable, Hashable, Sendable {
        case original, metallic, powder

        var title: String {
            switch self {
            case .original: "Original"
            case .metallic: "Metallic"
            case .powder: "Powder Coat"
            }
        }
    }

    enum Backdrop: String, CaseIterable, Hashable, Sendable {
        case theme, paper, sand, midnight, slateGradient

        var title: String {
            switch self {
            case .theme: "Theme"
            case .paper: "Paper"
            case .sand: "Sand"
            case .midnight: "Midnight"
            case .slateGradient: "Slate Gradient"
            }
        }
    }

    static let lightRotationRange = -180.0...180.0
    static let exposureRange = -2.0...2.0
    static let reflectionsRange = 0.0...100.0
    static let slateGradient = (top: rgb(0x496178), bottom: rgb(0x94A8B4))

    var lightRig: LightRig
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
        case .slateGradient: return slateGradient.top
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
    }

    var lighting: Lighting {
        let (key, fill, rim) = sources
        let rotation = simd_quatf(angle: Float(lightRotation * .pi / 180), axis: SIMD3(0, 0, 1))
        let scale = 1.75 / (key.energy + fill.energy + rim.energy)
        func direction(_ light: Source) -> SIMD4<Float> {
            SIMD4(rotation.act(simd_normalize(light.direction)), light.spread)
        }
        func tint(_ light: Source) -> SIMD4<Float> { SIMD4(light.tint * (scale * light.energy), 0) }
        return Lighting(keyDirection: direction(key), fillDirection: direction(fill), rimDirection: direction(rim),
                        keyTint: tint(key), fillTint: tint(fill), rimTint: tint(rim),
                        exposure: Float(exp2(exposure)), ambient: 0.20, enabled: 1, reflections: Float(reflections / 100))
    }

    private typealias Source = (direction: SIMD3<Float>, spread: Float, energy: Float, tint: SIMD3<Float>)

    private var sources: (Source, Source, Source) {
        switch lightRig {
        case .softbox:
            ((SIMD3(-0.5, -0.8, 1), 0.30, 6, SIMD3(1, 0.95, 0.88)),
             (SIMD3(0.7, 0.6, 0.7), 0.23, 3, SIMD3(0.76, 0.87, 1)),
             (SIMD3(0.8, -0.3, 0.05), 0.32, 1.4, SIMD3(1, 1, 1)))
        case .rim:
            ((SIMD3(-0.9, 0.3, 0.6), 0.17, 9, SIMD3(0.84, 0.92, 1)),
             (SIMD3(0.8, 0.6, 0.85), 0.20, 7, SIMD3(1, 0.88, 0.74)),
             (SIMD3(0.2, -0.7, 0.9), 0.38, 1.2, SIMD3(1, 1, 1)))
        case .warm:
            ((SIMD3(-0.65, -0.7, 0.95), 0.42, 5, SIMD3(1, 0.82, 0.62)),
             (SIMD3(0.3, 0.8, 0.95), 0.34, 2.8, SIMD3(0.65, 0.8, 1)),
             (SIMD3(0.9, -0.1, 0.4), 0.22, 2, SIMD3(1, 0.94, 0.81)))
        }
    }
}
