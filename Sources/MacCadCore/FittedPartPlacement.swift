import Foundation
import MacCadSketch
import simd

/// Exact saved placement of a fitted part with its source-follow relationship disabled.
public struct FittedPartPlacement: Codable, Equatable, Sendable {
    private let quaternion: SIMD4<Double>
    private let translation: SIMD3<Double>

    public init(_ pose: AssemblyRigidPose) {
        self.quaternion = pose.rotation.vector
        self.translation = pose.translation
    }

    public var pose: AssemblyRigidPose {
        AssemblyRigidPose(rotation: simd_quatd(vector: quaternion), translation: translation)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["quaternion", "translation"])
        let rotation: [Double] = try object.get("quaternion")
        let offset: [Double] = try object.get("translation")
        guard rotation.count == 4, offset.count == 3 else { throw Self.invalid }
        quaternion = SIMD4(rotation[0], rotation[1], rotation[2], rotation[3])
        translation = SIMD3(offset[0], offset[1], offset[2])
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        try validate()
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode([quaternion.x, quaternion.y, quaternion.z, quaternion.w], forKey: "quaternion")
        try object.encode([translation.x, translation.y, translation.z], forKey: "translation")
    }

    func validate() throws {
        let norm = simd_length_squared(quaternion)
        guard norm.isFinite, abs(norm - 1) <= 1e-10,
              translation.x.isFinite, translation.y.isFinite, translation.z.isFinite else { throw Self.invalid }
    }

    private static var invalid: SketchError {
        .invalid("A fitted part placement requires a unit rotation quaternion and three finite translation coordinates.")
    }
}

/// The exact authored versions used by a fitted part, before final assembly placement.
public struct FittedPartFollowLink: Equatable, Sendable {
    public let featureID: CADID
    public let source: BodyVersion
    public let child: BodyVersion

    public init(featureID: CADID, source: BodyVersion, child: BodyVersion) {
        self.featureID = featureID
        self.source = source
        self.child = child
    }
}
