import Foundation
import MacCadSketch
import simd

public struct SavedCameraView: Codable, Equatable, Sendable, Identifiable {
    public struct Pose: Codable, Equatable, Sendable {
        public enum Projection: String, Codable, Sendable { case orthographic, perspective }

        public let yaw: Float
        public let pitch: Float
        public let center: SIMD3<Double>
        public let radius: Float
        public let scale: Float
        public let projection: Projection

        public init(yaw: Float, pitch: Float, center: SIMD3<Double>, radius: Float, scale: Float,
                    projection: Projection) throws {
            // The native viewport stores the pole as a Float. Keep that pole
            // and preserve framing from narrow Blueprint regions or large solids.
            guard (-1e9...1e9).contains(yaw), (-Float.pi / 2...Float.pi / 2).contains(pitch),
                  (-1e9...1e9).contains(center.x), (-1e9...1e9).contains(center.y), (-1e9...1e9).contains(center.z),
                  (0.001...2e9).contains(radius), (0.08...1e6).contains(scale) else {
                throw SketchError.invalid("The camera is outside the supported saved view bounds.")
            }
            self.yaw = yaw; self.pitch = pitch; self.center = center
            self.radius = radius; self.scale = scale; self.projection = projection
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["yaw", "pitch", "center", "radius", "scale", "projection"])
            let center: [Double] = try object.get("center")
            guard center.count == 3 else { throw SketchError.invalid("A saved view needs three camera center coordinates.") }
            try self.init(yaw: object.get("yaw"), pitch: object.get("pitch"), center: SIMD3(center[0], center[1], center[2]),
                          radius: object.get("radius"), scale: object.get("scale"), projection: object.get("projection"))
        }

        public func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode(yaw, forKey: "yaw")
            try object.encode(pitch, forKey: "pitch")
            try object.encode([center.x, center.y, center.z], forKey: "center")
            try object.encode(radius, forKey: "radius")
            try object.encode(scale, forKey: "scale")
            try object.encode(projection, forKey: "projection")
        }
    }

    public static let maximumCount = 20
    public static let maximumNameLength = 80

    public let id: CADID
    public let name: String
    public let pose: Pose

    public init(id: CADID = CADID(), name: String, pose: Pose) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...Self.maximumNameLength).contains(name.unicodeScalars.count),
              !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw SketchError.invalid("Enter a saved view name from 1 to \(Self.maximumNameLength) characters.")
        }
        self.id = id; self.name = name; self.pose = pose
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["id", "name", "pose"])
        let name: String = try object.get("name")
        try self.init(id: object.get("id"), name: name, pose: object.get("pose"))
        guard self.name == name else { throw SketchError.invalid("A saved view name cannot have leading or trailing spaces.") }
    }

    var nameKey: String { name.folding(options: .caseInsensitive, locale: ParameterFormula.wireLocale) }
}
