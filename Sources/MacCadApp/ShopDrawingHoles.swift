import Foundation
import MacCadCore
import MacCadSketch

struct ShopDrawingHole: Sendable {
    let id: CADID
    let title: String
    let lines: [String]
    let anchors: [SIMD3<Double>]
    let outward: SIMD3<Double>
    let issue: String?
}

@MainActor
enum ShopDrawingHoles {
    static func resolve(for body: EvaluatedBody, in part: PartEvaluation,
                        using geometry: GeometryService) async throws -> [ShopDrawingHole] {
        guard part.active[body.id] == body.version, part.versions[body.version]?.scene.mesh.id == body.scene.mesh.id else {
            throw ModelInputError("The drawing body has changed. Regenerate the drawing.", fields: .target)
        }
        var drawings: [ShopDrawingHole] = []
        let unit = part.package.manifest.displayLengthUnit
        for feature in part.package.manifest.features {
            guard feature.enabled, case .hole(let hole) = feature.parameters,
                  case .target(let target)? = feature.inputs.first, target.bodyId == body.id else { continue }
            try Task.checkCancellation()

            func unavailable(_ message: String) -> ShopDrawingHole {
                ShopDrawingHole(id: feature.id, title: feature.name, lines: [], anchors: [], outward: .zero, issue: message)
            }

            let state = part.states[feature.id]
            guard state == .valid else {
                drawings.append(unavailable(state?.message ?? "The Hole result is unavailable."))
                continue
            }
            let drilled = BodyVersion(body.id, feature.id)
            guard let path = BlueprintHolePath(from: drilled, to: body, in: part) else {
                drawings.append(unavailable("The Hole cannot be verified on the current body."))
                continue
            }
            do {
                guard try await path.retainsCavity(using: geometry) else {
                    drawings.append(unavailable("Later modeling changed the Hole cavity."))
                    continue
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drawings.append(unavailable("The Hole cavity could not be verified. \(error.localizedDescription)"))
                continue
            }

            let diagnostics = part.patternCutDiagnostics[feature.id]
            let positions = BlueprintHolePositions(hole: hole, diagnostics: diagnostics)
            let frame = path.placement.frame(path.frame)
            let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: path.sketchCenters)
            let centers = positions.centers(in: guide)
            guard !centers.isEmpty, centers.count == positions.cutCount else {
                drawings.append(unavailable("The Hole has no verified cut positions."))
                continue
            }
            let labels = BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: diagnostics)
            drawings.append(ShopDrawingHole(id: feature.id, title: feature.name, lines: labels.lines,
                                            anchors: centers.map(frame.world),
                                            outward: path.placement.direction(path.outward), issue: nil))
        }
        try Task.checkCancellation()
        return drawings
    }
}
