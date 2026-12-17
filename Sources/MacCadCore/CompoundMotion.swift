import Foundation
import MacCadSketch
import simd

/// Articulated preview driven by three independent angular inputs. Each joint
/// is authored in assembly coordinates at rest, before its ancestors move.
public struct CompoundMotion: Codable, Equatable, Sendable {
    public struct Joint: Codable, Equatable, Sendable {
        public var name: String
        public var parent: Int?
        public var axis, pivot, ratios: SIMD3<Double>
        public var linear: Bool
        public var bodies: [CADID]
    }
    public var joints: [Joint]
    public init(joints: [Joint]) { self.joints = joints }

    public func validate(members: Set<CADID>) throws {
        guard (1...256).contains(joints.count) else {
            throw ModelInputError("Define between one and 256 motion joints.")
        }
        var assigned: Set<CADID> = []
        for (index, joint) in joints.enumerated() {
            guard joint.parent.map({ (0..<index).contains($0) }) ?? true,
                  !joint.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, joint.name.count <= 128,
                  (1e-9...1e9).contains(simd_length(joint.axis)), simd_length(joint.pivot) <= 1e7,
                  simd_length(joint.ratios) <= 1e4 else {
                throw ModelInputError("Joint \(index) needs a name, a nonzero axis, finite pivot and ratios, and an earlier parent or no parent.")
            }
            for id in joint.bodies {
                guard members.contains(id), assigned.insert(id).inserted else {
                    throw ModelInputError("Use an existing body in just one motion joint. Check \(joint.name).")
                }
            }
        }
        guard !assigned.isEmpty else { throw ModelInputError("Attach a body to the motion study.") }
    }

    /// Compose each child with its parent's full rigid transform. Input in degrees,
    /// joint gains in degrees/degree or millimeters/degree for a slide.
    public func pose(_ input: SIMD3<Double>) -> [CADID: MotorDrive.Motion] {
        var frames: [(rotation: simd_quatd, translation: SIMD3<Double>)] = []
        var result: [CADID: MotorDrive.Motion] = [:]
        for joint in joints {
            let value = simd_dot(joint.ratios, input)
            let axis = simd_normalize(joint.axis)
            var q = simd_quatd(angle: joint.linear ? 0 : value.remainder(dividingBy: 360) * .pi / 180, axis: axis)
            var t = joint.linear ? axis * value : joint.pivot - q.act(joint.pivot)
            if let parent = joint.parent {
                guard frames.indices.contains(parent) else { return [:] }
                let base = frames[parent]
                t = base.translation + base.rotation.act(t)
                q = simd_normalize(base.rotation * q)
            }
            frames.append((q, t))
            let rotates = simd_length_squared(q.imag) > 1e-28
            let motion = MotorDrive.Motion(pivot: .zero, axis: rotates ? q.axis : .init(1,0,0),
                                           angle: rotates ? q.angle : 0, translation: t, carrierPivot: nil)
            for id in joint.bodies { result[id] = motion }
        }
        return result
    }
}
