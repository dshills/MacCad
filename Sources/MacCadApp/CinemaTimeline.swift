import Foundation
import MacCadCore
import MacCadSketch

/// The same non-destructive shot list drives the editor, exported movies and MCP still proofs.
/// Absolute drive positions let the clock change speed or reverse without integrating frame deltas.
struct CinemaTimeline: Codable, Equatable, Sendable {
    enum Curve: String, Codable, CaseIterable, Sendable { case smooth, linear, cut }
    enum Axis: String, Codable, CaseIterable, Sendable {
        case x, y, z
        var plane: ViewportSection.Axis { switch self { case .x: .x; case .y: .y; case .z: .z } }
    }
    struct Key: Codable, Equatable, Sendable {
        var fraction: Double
        var viewID: CADID?
        var driveFraction: Double?
        var sectionPercent: Double?
        var explodedPercent: Double?
        var buildPercent: Double?
        var focusOffsetMM: Double?
        var aperture: Double?
        var lightRotation: Double?
        var exposure: Double?
        var curve: Curve?
    }
    var keys: [Key]
    var returnLoop: Bool?
    var sectionAxis: Axis?
    var keepPositive: Bool?
    /// Prefix of bodies to bring in first. Remaining bodies follow in assembly order.
    var buildOrder: [CADID]?

    struct Sample {
        let index: Int
        let progress: Double
        let blend: Double
        let drive: Double
        let section: Double
        let build: Double
    }

    func validate(frames: Int, visible: Set<CADID>, drive: Bool, explosion: Bool) throws {
        let intervals = returnLoop == true ? frames / 2 : frames - 1
        guard (2...64).contains(keys.count), keys.first?.fraction == 0, keys.last?.fraction == 1,
              zip(keys, keys.dropFirst()).allSatisfy({ ($1.fraction - $0.fraction) * Double(intervals) >= 1 - 1e-8 }) else {
            throw SketchError.invalid("Use 2–64 keys from 0 to 1 in order, at least one frame apart on the outward trip.")
        }
        if let order = buildOrder {
            guard !order.isEmpty, Set(order).count == order.count, Set(order).isSubset(of: visible) else {
                throw SketchError.invalid("Choose distinct visible parts for the construction order.")
            }
        }
        for key in keys {
            guard (0...1).contains(key.driveFraction ?? 0), (0...100).contains(key.sectionPercent ?? 0),
                  (0...100).contains(key.buildPercent ?? 100), (0...100).contains(key.explodedPercent ?? 0),
                  SavedCameraView.Studio.focusRange.contains(key.focusOffsetMM ?? 0),
                  SavedCameraView.Studio.apertureRange.contains(key.aperture ?? 4),
                  (-180...180).contains(key.lightRotation ?? 0), (-2...2).contains(key.exposure ?? 0) else {
                throw SketchError.invalid("Check keyframe percentages, focus, aperture, light angle and exposure.")
            }
            guard explosion || (key.explodedPercent ?? 0) == 0 else {
                throw SketchError.invalid("Save an exploded layout before separating parts.")
            }
            guard drive || (key.driveFraction ?? 0) == 0 else {
                throw SketchError.invalid("Save a motor or compound motion before advancing the drive.")
            }
        }
    }

    func position(frame: Int, count: Int) -> Double {
        guard returnLoop == true else { return Double(frame) / Double(count - 1) }
        // Share both endpoints, including the outer turnaround for odd frame counts.
        let peak = count / 2
        if frame <= peak { return Double(frame) / Double(peak) }
        return Double(count - frame) / Double(count - peak)
    }

    func sample(at position: Double) -> Sample {
        let t = min(1, max(0, position))
        let i = (keys.firstIndex { $0.fraction > t } ?? (keys.count - 1)) - 1
        let a = keys[i], b = keys[i + 1]
        var p = (t - a.fraction) / (b.fraction - a.fraction)
        if a.curve == .cut { p = p < 1 ? 0 : 1 }
        let s = p * p * (3 - 2 * p)
        let drive = a.curve == .smooth ? s : p
        let blend = a.curve == .linear ? p : s
        let first = a.driveFraction ?? a.fraction, last = b.driveFraction ?? b.fraction
        func mix(_ x: Double, _ y: Double) -> Double { x + blend * (y - x) }
        return Sample(index: i, progress: p, blend: blend, drive: first + drive * (last - first),
                      section: mix(a.sectionPercent ?? 0, b.sectionPercent ?? 0),
                      build: mix(a.buildPercent ?? 100, b.buildPercent ?? 100))
    }

    func cut(at depth: Double, in bodies: [EvaluatedBody]) -> ViewportSection? {
        let axis = (sectionAxis ?? .y).plane
        guard depth > 0, let range = axis.extent(of: bodies.map({ $0.scene.properties })) else { return nil }
        let keep = keepPositive ?? true
        let distance = (range.upperBound - range.lowerBound) * depth / 100
        return ViewportSection(axis: axis, offset: keep ? range.lowerBound + distance : range.upperBound - distance,
                               keepPositive: keep)
    }

    @MainActor func poses(in document: SceneDocument, settings: StudioSettings) throws -> [SavedCameraView.Pose] {
        let views = document.part.package.manifest.savedCameraViews
        let current = try document.camera.savedPose(studio: settings)
        return try keys.map { key in
            guard let id = key.viewID else { return current }
            guard let view = views.first(where: { $0.id == id && $0.pose.studio != nil }) else {
                throw SketchError.invalid("Replace the missing Studio view in this timeline.")
            }
            return view.pose
        }
    }
}
