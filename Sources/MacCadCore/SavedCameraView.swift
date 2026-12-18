import Foundation
import MacCadSketch
import simd

public struct SavedCameraView: Codable, Equatable, Sendable, Identifiable {
    public struct Studio: Codable, Equatable, Sendable {
        public enum Environment: String, Codable, CaseIterable, Sendable { case off, atrium, foundry, coast, imported, atelier }
        public static let environmentWidth = 128, environmentHeight = 64
        public static let lensRange = 18.0...160.0, apertureRange = 1.4...22.0, focusRange = -100_000.0...100_000.0
        public let environment: Environment; public let environmentIntensity, environmentRotation: Double
        /// Little-endian linear RGBA16F, embedded so a saved view needs no access to the source file.
        public let environmentMap: Data?; public let matchEnvironment: Bool
        public let filmStrength: Double; public let decal: Decal?

        /// Premultiplied sRGB with a transparent texel around the artwork.
        public struct Decal: Codable, Equatable, Sendable {
            public let body: CADID; public let reference: String; public let width, height: Int; public let pixels: Data
            public enum Finish: String, Codable, CaseIterable, Sendable { case inherit, matte, enamel, foil }
            public var finish: Finish = .inherit; public var opacity: Double = 100
            public var widthMM, offsetX, offsetY, angle: Double

            public init(body: CADID, reference: String, width: Int, height: Int, pixels: Data,
                        widthMM: Double, offsetX: Double = 0, offsetY: Double = 0, angle: Double = 0) throws {
                self.body = body; self.reference = reference; self.width = width; self.height = height
                self.pixels = pixels; self.widthMM = widthMM; self.offsetX = offsetX; self.offsetY = offsetY; self.angle = angle
                try validate()
            }

            private static let allowedKeys: Set<String> = [
                "body", "reference", "width", "height", "pixels", "widthMM", "offsetX", "offsetY", "angle", "opacity", "finish"
            ]
            public init(from decoder: Decoder) throws {
                let o = try decoder.wireContainer(requiring: Self.allowedKeys)
                try self.init(body: o.get("body"), reference: o.get("reference"), width: o.get("width"), height: o.get("height"),
                              pixels: o.get("pixels"), widthMM: o.get("widthMM"), offsetX: o.get("offsetX"),
                              offsetY: o.get("offsetY"), angle: o.get("angle"))
                finish = try o.get("finish", default: .inherit); opacity = try o.get("opacity", default: 100)
                try validate()
            }

            public func validate() throws {
                guard (0...100).contains(opacity), reference.isProvenanceKey, (3...512).contains(width), (3...512).contains(height),
                      pixels.count == width * height * 4, (0.01...100000).contains(widthMM),
                      abs(offsetX) <= 100000, abs(offsetY) <= 100000, abs(angle) <= 360 else {
                    throw SketchError.invalid("Check the decal image, planar face, size, offsets, angle and opacity.")
                }
            }
        }
        public let focalLengthMM, aperture, focusOffsetMM, explodedPercent: Double
        public let depthOfField: Bool
        public enum LightRig: String, Codable, CaseIterable, Sendable { case softbox, rim, warm, gallery, illustration }
        public enum SoftboxShape: String, Codable, CaseIterable, Sendable { case tall, strip, square, wide }
        public enum ReflectionQuality: String, Codable, CaseIterable, Sendable { case mirror, standard, fine }
        public enum ShadowQuality: String, Codable, CaseIterable, Sendable { case fast, standard, fine }
        public enum Finish: String, Codable, CaseIterable, Sendable { case original, metallic, powder }
        public enum PullDirection: String, Codable, CaseIterable, Sendable {
            case positiveX = "+X", negativeX = "-X", positiveY = "+Y", negativeY = "-Y", positiveZ = "+Z", negativeZ = "-Z"
            public var vector: SIMD3<Float> {
                switch self {
                case .positiveX: SIMD3(1, 0, 0); case .negativeX: SIMD3(-1, 0, 0)
                case .positiveY: SIMD3(0, 1, 0); case .negativeY: SIMD3(0, -1, 0)
                case .positiveZ: SIMD3(0, 0, 1); case .negativeZ: SIMD3(0, 0, -1)
                }
            }
        }
        public enum Backdrop: String, Codable, CaseIterable, Sendable { case theme, paper, sand, midnight, slateGradient, customGradient }

        public let lightRig: LightRig; public let finish: Finish; public let backdrop: Backdrop
        public static let defaultStart = OpaqueSRGB(13, 25, 47), defaultEnd = OpaqueSRGB(65, 132, 151)
        public let gradientStart, gradientEnd: OpaqueSRGB
        public let gradientAngle, lightRotation, keyIntensity, fillIntensity, rimIntensity: Double
        public static let clearFilter = OpaqueSRGB(255, 255, 255)
        public let keyFilter, fillFilter, rimFilter: OpaqueSRGB
        public let exposure, reflections: Double
        public let showsModelEdges, showsGroundShadow, showsAmbientOcclusion, rayTracing: Bool
        public let pathSamples: Int?; public let reflectionShadows: Bool; public let reflectionDepth: Int
        public let occlusionRadiusMM, colorBounce, shadowSoftness: Double; public let softboxShape: SoftboxShape
        public static let softboxSizeRange = 25.0...200.0, softboxLiftRange = -45.0...105.0
        public let softboxSize, softboxLift: Double
        public let reflectionQuality: ReflectionQuality; public let shadowQuality: ShadowQuality
        public let transparentPNG, framesForHD: Bool
        public static let zebraAngleRange = -180.0...180.0; public static let zebraCountRange = 4...64
        public let zebraStripes: Bool; public let zebraAngle: Double; public let zebraCount: Int
        public static let draftAngleRange = 0.1...30.0
        public let draftAnalysis: Bool; public let draftDirection: PullDirection; public let draftAngle: Double

        public init(lightRig: LightRig, finish: Finish, backdrop: Backdrop, lightRotation: Double, exposure: Double,
                    reflections: Double, showsModelEdges: Bool, showsGroundShadow: Bool,
                    showsAmbientOcclusion: Bool, transparentPNG: Bool, framesForHD: Bool = false,
                    rayTracing: Bool = false, pathSamples: Int? = nil, reflectionDepth: Int = 1, reflectionShadows: Bool = false,
                    shadowSoftness: Double = 100, shadowQuality: ShadowQuality = .standard,
                    softboxShape: SoftboxShape = .tall, softboxSize: Double = 100, softboxLift: Double = 0,
                    reflectionQuality: ReflectionQuality = .mirror, occlusionRadiusMM: Double = 0,
                    colorBounce: Double = 0, keyIntensity: Double = 100, fillIntensity: Double = 100,
                    rimIntensity: Double = 100, keyFilter: OpaqueSRGB = Self.clearFilter,
                    fillFilter: OpaqueSRGB = Self.clearFilter, rimFilter: OpaqueSRGB = Self.clearFilter,
                    gradientStart: OpaqueSRGB = Self.defaultStart,
                    gradientEnd: OpaqueSRGB = Self.defaultEnd, gradientAngle: Double = 0,
                    zebraStripes: Bool = false, zebraAngle: Double = 0, zebraCount: Int = 16,
                    draftAnalysis: Bool = false, draftDirection: PullDirection = .positiveZ, draftAngle: Double = 3,
                    environment: Environment = .off, environmentIntensity: Double = 100, environmentRotation: Double = 0,
                    environmentMap: Data? = nil, matchEnvironment: Bool = false, decal: Decal? = nil, filmStrength: Double = 0,
                    focalLengthMM: Double = 37, depthOfField: Bool = false,
                    aperture: Double = 4, focusOffsetMM: Double = 0, explodedPercent: Double = 0) throws {
            guard (0...100).contains(filmStrength), Self.lensRange.contains(focalLengthMM), Self.apertureRange.contains(aperture),
                  Self.focusRange.contains(focusOffsetMM), (0...100).contains(explodedPercent),
                  (0...300).contains(environmentIntensity), (-180...180).contains(environmentRotation) else {
                throw SketchError.invalid("Choose supported Studio lens, environment and assembly settings.")
            }
            if let map = environmentMap {
                guard map.count == Self.environmentWidth * Self.environmentHeight * 8,
                      map.withUnsafeBytes({ $0.bindMemory(to: UInt16.self).allSatisfy { $0 <= 0x7bff } }) else {
                    throw SketchError.invalid("The Studio panorama must contain finite, nonnegative HDR values.")
                }
            } else if environment == .imported {
                throw SketchError.invalid("Import an HDR panorama before choosing the imported environment.")
            }
            self.filmStrength = filmStrength; self.environment = environment
            self.environmentIntensity = environmentIntensity; self.environmentRotation = environmentRotation
            self.environmentMap = environmentMap; self.matchEnvironment = matchEnvironment
            try decal?.validate(); self.decal = decal
            self.focalLengthMM = focalLengthMM; self.depthOfField = depthOfField
            self.aperture = aperture; self.focusOffsetMM = focusOffsetMM; self.explodedPercent = explodedPercent
            guard !(zebraStripes && draftAnalysis) else { throw SketchError.invalid("Choose one surface inspection at a time.") }
            guard Self.draftAngleRange.contains(draftAngle) else { throw SketchError.invalid("Choose a minimum draft angle from 0.1° to 30°.") }
            self.draftAnalysis = draftAnalysis; self.draftDirection = draftDirection; self.draftAngle = draftAngle
            guard Self.zebraAngleRange.contains(zebraAngle), Self.zebraCountRange.contains(zebraCount) else {
                throw SketchError.invalid("Choose 4 to 64 zebra stripes and an angle from −180° to 180°.")
            }
            self.zebraStripes = zebraStripes; self.zebraAngle = zebraAngle; self.zebraCount = zebraCount
            guard (-180...180).contains(gradientAngle) else { throw SketchError.invalid("Choose a backdrop angle from −180° to 180°.") }
            self.gradientStart = gradientStart; self.gradientEnd = gradientEnd; self.gradientAngle = gradientAngle
            guard (1...2).contains(reflectionDepth) else { throw SketchError.invalid("Choose one or two reflection bounces.") }
            guard Self.softboxSizeRange.contains(softboxSize), Self.softboxLiftRange.contains(softboxLift),
                  (-180...180).contains(lightRotation), (-2...2).contains(exposure), (0...100).contains(reflections),
                  (0...200).contains(shadowSoftness), (0...100).contains(occlusionRadiusMM),
                  (0...100).contains(colorBounce), (0...300).contains(keyIntensity),
                  (0...300).contains(fillIntensity), (0...300).contains(rimIntensity) else {
                throw SketchError.invalid("The saved view has unsupported Studio lighting values.")
            }
            guard (0...64).contains(pathSamples ?? 0) else { throw SketchError.invalid("Choose 0 to 64 Studio path samples.") }
            self.lightRig = lightRig; self.finish = finish; self.backdrop = backdrop; self.lightRotation = lightRotation
            self.keyIntensity = keyIntensity; self.fillIntensity = fillIntensity; self.rimIntensity = rimIntensity
            self.keyFilter = keyFilter; self.fillFilter = fillFilter; self.rimFilter = rimFilter
            self.exposure = exposure; self.reflections = reflections; self.showsModelEdges = showsModelEdges
            self.showsGroundShadow = showsGroundShadow; self.showsAmbientOcclusion = showsAmbientOcclusion
            self.pathSamples = pathSamples == 0 ? nil : pathSamples
            self.rayTracing = rayTracing; self.reflectionShadows = reflectionShadows; self.reflectionDepth = reflectionDepth
            self.shadowSoftness = shadowSoftness; self.shadowQuality = shadowQuality
            self.softboxShape = softboxShape; self.softboxSize = softboxSize; self.softboxLift = softboxLift
            self.reflectionQuality = reflectionQuality; self.occlusionRadiusMM = occlusionRadiusMM
            self.colorBounce = colorBounce; self.transparentPNG = transparentPNG; self.framesForHD = framesForHD
        }

        private static let allowedKeys: Set<String> = [
            "lightRig", "finish", "backdrop", "lightRotation", "exposure", "reflections", "showsModelEdges",
            "showsGroundShadow", "showsAmbientOcclusion", "transparentPNG", "framesForHD", "rayTracing", "pathSamples",
            "reflectionDepth", "reflectionShadows", "shadowSoftness", "shadowQuality", "softboxShape", "softboxSize",
            "softboxLift", "reflectionQuality", "occlusionRadiusMM", "colorBounce", "keyIntensity", "fillIntensity",
            "rimIntensity", "keyFilter", "fillFilter", "rimFilter", "gradientStart", "gradientEnd", "gradientAngle",
            "zebraStripes", "zebraAngle", "zebraCount", "draftAnalysis", "draftDirection", "draftAngle",
            "environment", "environmentIntensity", "environmentRotation", "environmentMap", "matchEnvironment", "decal",
            "filmStrength", "focalLengthMM", "depthOfField", "aperture", "focusOffsetMM", "explodedPercent"
        ]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(
                lightRig: o.get("lightRig"), finish: o.get("finish"), backdrop: o.get("backdrop"),
                lightRotation: o.get("lightRotation"), exposure: o.get("exposure"), reflections: o.get("reflections"),
                showsModelEdges: o.get("showsModelEdges"), showsGroundShadow: o.get("showsGroundShadow"),
                showsAmbientOcclusion: o.get("showsAmbientOcclusion"), transparentPNG: o.get("transparentPNG"),
                framesForHD: o.get("framesForHD", default: false), rayTracing: o.get("rayTracing", default: false),
                pathSamples: o.getPresent("pathSamples"), reflectionDepth: o.get("reflectionDepth", default: 1),
                reflectionShadows: o.get("reflectionShadows", default: false), shadowSoftness: o.get("shadowSoftness", default: 100),
                shadowQuality: o.get("shadowQuality", default: .standard), softboxShape: o.get("softboxShape", default: .tall),
                softboxSize: o.get("softboxSize", default: 100), softboxLift: o.get("softboxLift", default: 0),
                reflectionQuality: o.get("reflectionQuality", default: .mirror), occlusionRadiusMM: o.get("occlusionRadiusMM", default: 0),
                colorBounce: o.get("colorBounce", default: 0), keyIntensity: o.get("keyIntensity", default: 100),
                fillIntensity: o.get("fillIntensity", default: 100), rimIntensity: o.get("rimIntensity", default: 100),
                keyFilter: o.get("keyFilter", default: Self.clearFilter), fillFilter: o.get("fillFilter", default: Self.clearFilter),
                rimFilter: o.get("rimFilter", default: Self.clearFilter), gradientStart: o.get("gradientStart", default: Self.defaultStart),
                gradientEnd: o.get("gradientEnd", default: Self.defaultEnd), gradientAngle: o.get("gradientAngle", default: 0),
                zebraStripes: o.get("zebraStripes", default: false), zebraAngle: o.get("zebraAngle", default: 0),
                zebraCount: o.get("zebraCount", default: 16), draftAnalysis: o.get("draftAnalysis", default: false),
                draftDirection: o.get("draftDirection", default: .positiveZ), draftAngle: o.get("draftAngle", default: 3),
                environment: o.get("environment", default: .off), environmentIntensity: o.get("environmentIntensity", default: 100),
                environmentRotation: o.get("environmentRotation", default: 0), environmentMap: o.getPresent("environmentMap"),
                matchEnvironment: o.get("matchEnvironment", default: false), decal: o.getPresent("decal"),
                filmStrength: o.get("filmStrength", default: 0), focalLengthMM: o.get("focalLengthMM", default: 37),
                depthOfField: o.get("depthOfField", default: false), aperture: o.get("aperture", default: 4),
                focusOffsetMM: o.get("focusOffsetMM", default: 0), explodedPercent: o.get("explodedPercent", default: 0))
        }
    }

    public struct Pose: Codable, Equatable, Sendable {
        public enum Projection: String, Codable, Sendable { case orthographic, perspective }

        public let yaw, pitch: Float; public let center: SIMD3<Double>
        public let radius, scale: Float; public let projection: Projection; public let studio: Studio?

        public init(yaw: Float, pitch: Float, center: SIMD3<Double>, radius: Float, scale: Float,
                    projection: Projection, studio: Studio? = nil) throws {
            // The native viewport stores the pole as a Float. Keep that pole
            // and preserve framing from narrow Blueprint regions or large solids.
            guard (-1e9...1e9).contains(yaw), (-Float.pi / 2...Float.pi / 2).contains(pitch),
                  (-1e9...1e9).contains(center.x), (-1e9...1e9).contains(center.y), (-1e9...1e9).contains(center.z),
                  (0.001...2e9).contains(radius), (0.08...1e6).contains(scale) else {
                throw SketchError.invalid("The camera is outside the supported saved view bounds.")
            }
            self.yaw = yaw; self.pitch = pitch; self.center = center
            self.radius = radius; self.scale = scale; self.projection = projection
            self.studio = studio
        }

        private static let allowedKeys: Set<String> = ["yaw", "pitch", "center", "radius", "scale", "projection", "studio"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(yaw: o.get("yaw"), pitch: o.get("pitch"),
                          center: o.getVector3("center", message: "A saved view needs three camera center coordinates."),
                          radius: o.get("radius"), scale: o.get("scale"), projection: o.get("projection"),
                          studio: o.getPresent("studio"))
        }

        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: WireKey.self)
            try o.encode(yaw, forKey: "yaw"); try o.encode(pitch, forKey: "pitch")
            try o.encode([center.x, center.y, center.z], forKey: "center")
            try o.encode(radius, forKey: "radius"); try o.encode(scale, forKey: "scale")
            try o.encode(projection, forKey: "projection"); try o.encodeIfPresent(studio, forKey: "studio")
        }
    }

    public static let maximumCount = 20, maximumNameLength = 80
    public let id: CADID; public let name: String; public let pose: Pose

    public init(id: CADID = CADID(), name: String, pose: Pose) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...Self.maximumNameLength).contains(name.unicodeScalars.count),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw SketchError.invalid("Enter a saved view name from 1 to \(Self.maximumNameLength) characters.")
        }
        self.id = id; self.name = name; self.pose = pose
    }

    private static let allowedKeys: Set<String> = ["id", "name", "pose"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let name: String = try o.get("name")
        try self.init(id: o.get("id"), name: name, pose: o.get("pose"))
        guard self.name == name else { throw SketchError.invalid("A saved view name cannot have leading or trailing spaces.") }
    }

    var nameKey: String { name.folding(options: .caseInsensitive, locale: ParameterFormula.wireLocale) }
}
