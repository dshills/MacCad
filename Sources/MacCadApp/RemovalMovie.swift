import AppKit
import MacCadCore
import MacCadSketch

/// Play each verified translation independently. Earlier parts are set
/// aside, never parked where they might obstruct a later operation.
struct RemovalMovie {
    enum Sequence: String, CaseIterable, Codable { case remove, install, roundTrip }

    let steps: [RemovalPlanner.Pull]
    let sequence: Sequence
    let records: [CADID: BodyRecord]

    static func label(for step: RemovalPlanner.Pull, records: [CADID: BodyRecord]) -> String {
        let first = step.bodies.prefix(2).map { records[$0]?.name ?? $0.description }.joined(separator: " + ")
        return step.bodies.count > 2 ? "\(first) + \(step.bodies.count - 2) more" : first
    }

    var segmentCount: Int { steps.count * (sequence == .roundTrip ? 2 : 1) }

    struct Frame {
        let index: Int
        let installing: Bool
        let fraction: Double
        let travel: SIMD3<Double>
        let moving: Set<CADID>
        let absent: Set<CADID>
    }

    func frame(at position: Double) -> Frame {
        let time = min(1, max(0, position)) * Double(segmentCount)
        let segment = min(Int(time), segmentCount - 1)
        let installing = sequence == .install || segment >= steps.count
        let index = installing ? segmentCount - 1 - segment : segment
        let pull = steps[index]
        let t = min(1, max(0, (time - Double(segment) - 0.14) / 0.72))
        let eased = t * t * (3 - 2 * t)
        return Frame(index: index, installing: installing, fraction: eased,
                     travel: pull.startOffset + pull.translation * (installing ? 1 - eased : eased),
                     moving: Set(pull.bodies), absent: Set(steps.prefix(index).filter(\.exits).flatMap(\.bodies)))
    }

    func fitted(_ camera: Camera, bodies: [EvaluatedBody]) throws -> Camera {
        let ends = Dictionary(grouping: steps.flatMap { pull in
            pull.bodies.map { ($0, pull.endOffset) }
        }, by: { $0.0 })
        var meshes = bodies.map { ($0.scene.mesh, SIMD3<Double>.zero) }
        for body in bodies {
            for (_, offset) in ends[body.id] ?? [] { meshes.append((body.scene.mesh, offset)) }
        }
        var view = camera
        view.projection = .orthographic
        guard var framed = view.framedForHD(meshes: meshes, fill: 0.82) else { throw ViewportPNG.Failure.invalidScene }
        framed.pan(horizontal: 0, vertical: -62, viewport: CGSize(width: 1920, height: 1080))
        return framed
    }

    @MainActor func caption(_ image: CGImage, frame: Frame) throws -> CGImage {
        let context = try StudySheet.makeBitmapContext(width: 1920, height: 1080)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        StudySheet.withNSGraphics(context) {
            let step = steps[frame.index], number = frame.installing ? steps.count - frame.index : frame.index + 1
            let phase = frame.installing ? "INSTALL" : "REMOVE"
            let tint = frame.installing ? NSColor(srgbRed: 1, green: 0.79, blue: 0.45, alpha: 1)
                                        : NSColor(srgbRed: 0.41, green: 0.87, blue: 0.87, alpha: 1)
            let direction = step.direction.rawValue.hasPrefix("+") != frame.installing ? "+" : "−"
            let axis = step.direction.rawValue.suffix(1).uppercased()
            let name = Self.label(for: step, records: records)
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ size: CGFloat, _ color: NSColor, right: Bool = false) {
                StudySheet.drawLabel(s, in: CGRect(x: x, y: y, width: w, height: size + 14),
                                     size: size, color: color, alignment: right ? .right : .left)
            }
            NSColor(srgbRed: 0.032, green: 0.06, blue: 0.097, alpha: 0.96).setFill()
            CGRect(x: 0, y: 0, width: 1920, height: 122).fill()
            text("\(phase)   \(number) / \(steps.count)", 56, 32, 260, 28, tint)
            text(name, 326, 26, 1080, 40, .white)
            text("\(direction)\(axis)     \(StudySheet.number(step.distance)) mm", 1410, 30, 454, 34, .white, right: true)
            let stride = 1920 / CGFloat(steps.count)
            for index in 0..<steps.count {
                let bar = CGRect(x: CGFloat(index) * stride, y: 116, width: stride - 3, height: 6)
                tint.withAlphaComponent(0.2).setFill(); bar.fill()
                let fill = index < number - 1 ? 1.0 : index == number - 1 ? frame.fraction : 0.0
                tint.setFill()
                CGRect(x: bar.minX, y: bar.minY, width: bar.width * fill, height: bar.height).fill()
            }
        }
        guard let output = context.makeImage() else { throw ViewportPNG.Failure.encode }
        return output
    }
}
