import CoreImage
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// MOD-129. Convert three corners of the rectified image into sketch space.
/// Reversed or rotated supports are valid. Parallel, offset supports are not.
struct PhotoSketchPlacement: Equatable {
    let reference: PhotoReference
    let topLeft, topRight, bottomLeft: Point2

    init?(_ reference: PhotoReference, in frame: SketchFrame) {
        let source = reference.frame
        guard reference.visible, reference.opacity > 0,
              simd_length(simd_cross(source.normal, frame.normal)) < 1e-8,
              abs(simd_dot(source.origin - frame.origin, frame.normal)) < 1e-6,
              let map = try? reference.mapping() else { return nil }
        func project(_ pixel: Point2) -> Point2 {
            let d = map.world(pixel) - frame.origin
            return [simd_dot(d, frame.xDirection), simd_dot(d, frame.yDirection)]
        }
        self.reference = reference
        let pins = reference.calibration.points
        if pins.count == 4 {
            topLeft = project(pins[0]); topRight = project(pins[1]); bottomLeft = project(pins[3])
        } else {
            topLeft = project(.zero)
            topRight = project([Double(reference.image.width), 0])
            bottomLeft = project([0, Double(reference.image.height)])
        }
    }

    func transform(in paper: Paper) -> CGAffineTransform {
        let p = paper.screen(topLeft), x = paper.screen(topRight), y = paper.screen(bottomLeft)
        return .init(a: x.x-p.x, b: x.y-p.y, c: y.x-p.x, d: y.y-p.y, tx: p.x, ty: p.y)
    }
}

/// Keep decoding and perspective correction off the main actor. Serialize the
/// temporary buffers and reuse a single rendering context across documents.
actor PhotoSketchRasterizer {
    static let shared = PhotoSketchRasterizer()
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    func bitmap(_ ref: PhotoReference, pixelBudget: Int) throws -> CGImage {
        try Task.checkCancellation()
        let bitmap = try ref.image.cgImage()
        let pins = ref.calibration.points
        if pins.count == 2 && bitmap.width * bitmap.height <= pixelBudget { return bitmap }
        var image = CIImage(cgImage: bitmap)
        if pins.count == 4 {
            // Core Image uses a bottom-left origin, including for a rotated phone photo.
            func corner(_ i: Int) -> CIVector {
                CIVector(x: pins[i].x, y: Double(bitmap.height) - pins[i].y)
            }
            image = image.applyingFilter("CIPerspectiveCorrection", parameters: [
                "inputTopLeft": corner(0), "inputTopRight": corner(1),
                "inputBottomRight": corner(2), "inputBottomLeft": corner(3)
            ])
        }
        let bounds = image.extent
        let failure = SketchError.invalid("Could not rectify the reference image.")
        guard !bounds.isEmpty, !bounds.isInfinite, bounds.width.isFinite, bounds.height.isFinite else { throw failure }
        let scale = min(1, Double(PhotoImage.maximumSide) / max(bounds.width, bounds.height),
                        sqrt(Double(pixelBudget) / (bounds.width * bounds.height)))
        let target = CGRect(x: 0, y: 0, width: max(1, (bounds.width * scale).rounded()),
                            height: max(1, (bounds.height * scale).rounded()))
        let normalized = image.transformed(by: .init(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: .init(scaleX: target.width / bounds.width, y: target.height / bounds.height))
        try Task.checkCancellation()
        guard let result = context.createCGImage(normalized, from: target) else { throw failure }
        return result
    }
}

struct PhotoSketchUnderlay: View {
    private let paper: Paper
    private let placements: [PhotoSketchPlacement]
    @State private var bitmaps: [CADID: CGImage] = [:]

    init(document: SceneDocument, session: SketchSession, paper: Paper) {
        self.paper = paper
        let manifest = document.authoringPart.package.manifest
        guard !manifest.photoReferences.isEmpty, let local = session.placedFrame else {
            placements = []
            return
        }
        let owner = document.componentOwner(ofFeature: session.id) ?? document.activeComponentID
        let frame = manifest.componentPlacement(owner).rigidPose.applied(to: local)
        placements = manifest.photoReferences.compactMap { PhotoSketchPlacement($0, in: frame) }
    }

    var body: some View {
        if !placements.isEmpty {
            Canvas { context, _ in
                for item in placements {
                    guard let bitmap = bitmaps[item.reference.id] else { continue }
                    var layer = context
                    layer.opacity = item.reference.opacity
                    layer.concatenate(item.transform(in: paper))
                    layer.draw(Image(decorative: bitmap, scale: 1), in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onDisappear { bitmaps = [:] }
            .task(id: placements.map(\.reference)) {
                // Pan, zoom and sketch edits only change the affine draw step.
                bitmaps = [:]
                let budget = 20_000_000 / placements.count
                for item in placements {
                    let bitmap = try? await PhotoSketchRasterizer.shared.bitmap(item.reference, pixelBudget: budget)
                    guard !Task.isCancelled else { return }
                    bitmaps[item.reference.id] = bitmap
                }
            }
        }
    }
}
