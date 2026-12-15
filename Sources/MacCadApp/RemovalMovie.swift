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
                     travel: pull.translation * (installing ? 1 - eased : eased),
                     moving: Set(pull.bodies), absent: Set(steps.prefix(index).flatMap(\.bodies)))
    }

    func fitted(_ camera: Camera, bodies: [EvaluatedBody]) throws -> Camera {
        let ends = Dictionary(uniqueKeysWithValues: steps.flatMap { pull in
            pull.bodies.map { ($0, pull.translation) }
        })
        var meshes = bodies.map { ($0.scene.mesh, SIMD3<Double>.zero) }
        for body in bodies {
            if let offset = ends[body.id] { meshes.append((body.scene.mesh, offset)) }
        }
        var view = camera
        view.projection = .orthographic
        guard var framed = view.framedForHD(meshes: meshes, fill: 0.82) else { throw ViewportPNG.Failure.invalidScene }
        framed.pan(horizontal: 0, vertical: -62, viewport: CGSize(width: 1920, height: 1080))
        return framed
    }

    @MainActor func caption(_ image: CGImage, frame: Frame) throws -> CGImage {
        guard let context = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let step = steps[frame.index]
        let number = frame.installing ? steps.count - frame.index : frame.index + 1
        let phase = frame.installing ? "INSTALL" : "REMOVE"
        let tint = frame.installing ? NSColor(srgbRed: 1, green: 0.79, blue: 0.45, alpha: 1)
                                    : NSColor(srgbRed: 0.41, green: 0.87, blue: 0.87, alpha: 1)
        let direction = step.direction.rawValue.hasPrefix("+") != frame.installing ? "+" : "−"
        let axis = step.direction.rawValue.suffix(1).uppercased()
        let name = step.bodies.map { records[$0]?.name ?? $0.description }.joined(separator: " + ")
        func text(_ string: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat,
                  color: NSColor, right: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.alignment = right ? .right : .left
            style.lineBreakMode = .byTruncatingTail
            (string as NSString).draw(in: CGRect(x: x, y: y, width: width, height: size + 14),
                                      withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                                                       .foregroundColor: color, .paragraphStyle: style])
        }
        NSColor(srgbRed: 0.032, green: 0.06, blue: 0.097, alpha: 0.96).setFill()
        CGRect(x: 0, y: 0, width: 1920, height: 122).fill()
        text("\(phase)   \(number) / \(steps.count)", x: 56, y: 32, width: 260, size: 28, color: tint)
        text(name, x: 326, y: 26, width: 1080, size: 40, color: .white)
        text("\(direction)\(axis)     \(StudySheet.number(step.distance)) mm", x: 1410, y: 30,
             width: 454, size: 34, color: .white, right: true)
        let stride = 1920 / CGFloat(steps.count)
        for index in 0..<steps.count {
            let bar = CGRect(x: CGFloat(index) * stride, y: 116, width: stride - 3, height: 6)
            tint.withAlphaComponent(0.2).setFill()
            bar.fill()
            let fill = index < number - 1 ? 1.0 : index == number - 1 ? frame.fraction : 0.0
            tint.setFill()
            CGRect(x: bar.minX, y: bar.minY, width: bar.width * fill, height: bar.height).fill()
        }
        guard let output = context.makeImage() else { throw ViewportPNG.Failure.encode }
        return output
    }
}
