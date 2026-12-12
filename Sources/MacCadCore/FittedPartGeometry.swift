import Foundation
import MacCadSketch
import simd

enum FittedPartGeometry {
    /// Fits the source's exact B-rep envelope in its unplaced axes. Only the generated solid gets the output pose.
    static func build(source: Solid, parameters: FittedPartParameters, sourcePlacement: AssemblyRigidPose,
                      followedPlacement: AssemblyRigidPose,
                      featureID: CADID, using geometry: GeometryService) async throws -> SolidScene {
        try Task.checkCancellation()
        // FittedPartParameters requires exactly one placement mode when authored or decoded.
        let placement = parameters.fixedPlacement?.pose ?? followedPlacement

        let bounds: SolidProperties
        do {
            let sourceInLocalAxes = try await placed(source, by: sourcePlacement.inverse, using: geometry)
            bounds = try await geometry.properties(of: sourceInLocalAxes)
        } catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("Could not measure the source solid in its local axes. \(error.localizedDescription)") }
        let size = bounds.maximum - bounds.minimum
        guard bounds.solidCount == 1, [size.x, size.y, size.z].allSatisfy({ $0.isFinite && $0 > 0.00001 }) else {
            throw SketchError.invalid("Choose a single solid with finite length, width, and height for the fitted part.")
        }

        let plan = try Plan(size: size, parameters: parameters)
        let scene: SolidScene
        do {
            // Identical geometric roles keep their native trim identities across dimension changes.
            // Scope the name to the fitted feature so different fits can be used in one Boolean.
            let key = "org.maccad.fitted-part/\(featureID)/\(parameters.kind.rawValue)"
            let stock = try await plan.stock.solid(key: key + "/stock", using: geometry)
            let tool = try await plan.tool.solid(key: key + "/tool", using: geometry)
            let local = try await geometry.cut(stock, with: [tool], joining: plan.joinsTool)
            // Rebase the temporary boxes about the source center. This keeps the Boolean close to
            // the origin and avoids forcing an oversized trim tool into the world envelope.
            let center = bounds.minimum + size / 2
            let output = AssemblyRigidPose(rotation: placement.rotation, translation: placement.point(center))
            let solid = try await placed(local, by: output, using: geometry)
            scene = try await geometry.scene(for: solid)
        } catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("Could not build the fitted part. \(error.localizedDescription)") }
        guard scene.properties.solidCount == 1, scene.properties.volume.isFinite,
              abs(scene.properties.volume - plan.volume) <= max(1e-7, plan.volume * 1e-8) else {
            throw SketchError.invalid("The fitted part did not produce one valid solid with the expected material volume.")
        }
        return scene
    }

    private static func placed(_ solid: Solid, by pose: AssemblyRigidPose, using geometry: GeometryService) async throws -> Solid {
        guard pose.rotation.imag != .zero || pose.translation != .zero else { return solid }
        return try await geometry.transform(solid, by: ResolvedFaceMove(rotation: pose.rotation, translation: pose.translation))
    }

    private struct Box {
        let minimum, size: SIMD3<Double>

        var fitsKernel: Bool {
            let maximum = minimum + size, limit = SketchCoordinateSpace.worldLimit
            return [size.x, size.y, size.z].allSatisfy(ModelLimits.positiveLength.contains)
                && [minimum.x, minimum.y, minimum.z, maximum.x, maximum.y, maximum.z].allSatisfy { abs($0) <= limit }
        }

        func solid(key: String, using geometry: GeometryService) async throws -> Solid {
            let corners = [Point2.zero, Point2(size.x, 0), Point2(size.x, size.y), Point2(0, size.y)]
            let sides = ["negative-y", "positive-x", "positive-y", "negative-x"]
            let draft = SketchDraft(entities: corners.indices.map { index in
                SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]),
                             id: .derived(from: key + "/" + sides[index]))
            })
            let frame = SketchFrame(origin: minimum, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let results = try await geometry.extrude(draft, frame: frame, distance: size.z)
            guard results.count == 1, let solid = results.first?.solid else {
                throw SketchError.invalid("A fitted part's rectangular tool did not produce one solid.")
            }
            return solid
        }
    }

    private struct Plan {
        let stock, tool: Box
        let joinsTool: Bool
        let volume: Double

        init(size: SIMD3<Double>, parameters: FittedPartParameters) throws {
            let clearance = parameters.clearance, thickness = parameters.thickness
            let openingMinimum = -size / 2 - clearance, outerMinimum = openingMinimum - thickness
            let opening = size + 2 * clearance, outer = opening + 2 * thickness
            // Expanded form of outer.width × outer.depth minus inner.width × inner.depth.
            let horizontalRingArea = 2 * thickness * (opening.x + outer.y)
            switch parameters.kind {
            case .enclosure:
                stock = Box(minimum: outerMinimum, size: SIMD3(outer.x, outer.y, opening.z + thickness))
                tool = Box(minimum: openingMinimum, size: SIMD3(opening.x, opening.y, opening.z + thickness))
                joinsTool = false
                volume = outer.x * outer.y * thickness + horizontalRingArea * opening.z
            case .bracket:
                stock = Box(minimum: outerMinimum, size: SIMD3(outer.x, outer.y, thickness))
                let aboveFloor = size.z + clearance
                tool = Box(minimum: outerMinimum, size: SIMD3(outer.x, thickness, aboveFloor + thickness))
                joinsTool = true
                volume = outer.x * thickness * (outer.y + aboveFloor)
            case .sleeve:
                stock = Box(minimum: SIMD3(outerMinimum.x, outerMinimum.y, openingMinimum.z),
                            size: SIMD3(outer.x, outer.y, opening.z))
                tool = Box(minimum: SIMD3(openingMinimum.x, openingMinimum.y, outerMinimum.z),
                           size: SIMD3(opening.x, opening.y, outer.z))
                joinsTool = false
                volume = horizontalRingArea * opening.z
            }
            guard stock.fitsKernel, tool.fitsKernel, volume.isFinite, volume > 0 else {
                throw SketchError.invalid("The fitted part exceeds MacCad's supported solid dimensions. Reduce clearance or wall thickness.")
            }
        }
    }
}
