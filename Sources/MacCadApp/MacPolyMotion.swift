import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Rigid motion only. The link's mesh is already in the assembled world frame.
/// Sample the same saved rig as a MacCad movie, independent of playback or selection.
enum MacPolyMotion {
    @MainActor
    static func frames(in document: SceneDocument, bodies: Set<CADID>, seconds: Double? = nil,
                       fps: Int = 24, turns: Double = 1) throws -> [MacPolyLink.Frame] {
        let part = document.part, manifest = part.package.manifest
        if let rig = manifest.compoundMotion {
            try rig.validate(members: Set(part.assembledBodies.map(\.id)))
            guard (-20...20).contains(turns), turns != 0 else {
                throw SketchError.invalid("Choose a nonzero compound drive between −20 and 20 turns.")
            }
            return try sample(bodies: bodies, seconds: seconds ?? 4, fps: fps) { phase in
                rig.pose([360 * turns * phase, 0, 0])
            }
        }
        guard let drive = try manifest.motorDrive?.resolve(in: part) else {
            throw SketchError.invalid("Save Compound Motion or a Motor Drive first, or link without motion.")
        }
        guard turns == 1 else {
            throw SketchError.invalid("A motor uses its saved turn count. Set turns only for Compound Motion.")
        }
        return try sample(bodies: bodies, seconds: seconds ?? drive.duration, fps: fps, solve: drive.pose(at:))
    }

    /// Keep both endpoints, including a final home pose for a cyclic drive.
    /// Evaluate all parents even when only a child is included in the link.
    static func sample(bodies: Set<CADID>, seconds: Double, fps: Int,
                       solve: (Double) -> [CADID: MotorDrive.Motion]) throws -> [MacPolyLink.Frame] {
        guard (0.25...60).contains(seconds), [12, 24, 30].contains(fps) else {
            throw SketchError.invalid("Set the link duration to 0.25–60 seconds and choose 12, 24 or 30 fps.")
        }
        try Task.checkCancellation()
        let steps = Int((seconds * Double(fps)).rounded())
        let first = solve(0)
        let driven = bodies.intersection(first.keys)
        guard !driven.isEmpty else {
            throw SketchError.invalid("Include at least one body driven by the saved motion.")
        }
        guard driven.count * (steps + 1) <= 200_000 else {
            throw SketchError.invalid("This clip exceeds 200,000 poses. Link fewer moving parts or reduce the duration or frame rate.")
        }
        let tracks = try driven.sorted().map { id -> (CADID, UUID) in
            guard let uuid = UUID(uuidString: id.description) else {
                throw SketchError.invalid("The moving body has an invalid identifier.")
            }
            return (id, uuid)
        }
        let frames = try (0...steps).map { index in
            try Task.checkCancellation()
            let phase = Double(index) / Double(steps)
            let motions = index == 0 ? first : solve(phase)
            let poses = try tracks.map { id, uuid -> MacPolyLink.Pose in
                guard let motion = motions[id] else {
                    throw SketchError.invalid("A moving part is unavailable at sample \(index). Check the saved motion.")
                }
                // R(p − pivot) + pivot + travel, including carrier orbits.
                let q = simd_quatd(angle: motion.angle, axis: motion.axis)
                let (x, y, z) = simd_double3x3(q).columns
                let t = motion.pivot - q.act(motion.pivot) + motion.translation
                let matrix = [x.x, x.y, x.z, 0, y.x, y.y, y.z, 0, z.x, z.y, z.z, 0, t.x, t.y, t.z, 1]
                guard matrix.allSatisfy(\.isFinite) else {
                    throw SketchError.invalid("Nonfinite motion at sample \(index). Check the saved rig.")
                }
                return MacPolyLink.Pose(id: uuid, matrix: matrix)
            }
            return MacPolyLink.Frame(time: phase * seconds, poses: poses)
        }
        // Compare actual transforms: a whole turn between samples has a
        // different motor angle but still produces a motionless animation.
        let home = frames[0].poses
        let changed = frames.dropFirst().contains { frame in
            zip(home, frame.poses).contains { a, b in
                zip(a.matrix, b.matrix).contains { abs($0 - $1) > 1e-9 }
            }
        }
        guard changed else {
            throw SketchError.invalid("These parts stay still at every sample. Check the primary drive or increase the sample count.")
        }
        return frames
    }
}
