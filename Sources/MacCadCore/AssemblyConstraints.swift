import Foundation
import MacCadSketch
import simd

extension AssemblyJoint.Kind {
    public var hasTravel: Bool { isAngular || self == .slider || self == .cylindrical || slidesInPlane }
    public var isConstraint: Bool { !hasTravel && self != .fixed }
    public var usesPlanes: Bool { self == .coincident || self == .parallel || self == .distance }

    /// Independent coordinates left to the child after the parent pose is known.
    public var freedoms: [String] {
        switch self {
        case .fixed, .gearMesh, .fastener: []
        case .hinge: ["Spin"]
        case .slider: ["Slide"]
        case .helical: ["Screw"]
        case .concentric, .cylindrical: ["Slide", "Spin"]
        case .pinSlot: ["U", "Spin"]
        case .planar: ["U", "V", "Spin"]
        case .ball: ["Yaw", "Pitch", "Roll"]
        case .parallel: ["U", "V", "Normal", "Spin"]
        case .coincident, .distance: ["U", "V", "Spin"]
        case .tangent: ["Slide", "Spin", "Orbit"]
        }
    }

    func validate(parent: AssemblyJoint.Anchor, child: AssemblyJoint.Anchor) throws {
        if self == .tangent {
            guard parent.rim?.inner == false, child.rim?.inner == false else {
                throw SketchError.invalid("Tangent needs two outside circular rims. Choose an external tangent suggestion.")
            }
        } else if usesPlanes || self == .gearMesh {
            guard parent.rim == nil && child.rim == nil else {
                throw SketchError.invalid("Choose two planar faces without shaft or bore references.")
            }
        } else if self == .concentric {
            guard parent.rim != nil && child.rim != nil else {
                throw SketchError.invalid("Choose two circular rims from Suggested joints to align their axes.")
            }
        } else if self == .fastener || parent.rim != nil || child.rim != nil {
            guard let a = parent.rim, let b = child.rim, a.inner != b.inner else {
                throw SketchError.invalid("Choose one shaft and one bore from Suggested joints.")
            }
            if self == .fastener && !a.inner {
                throw SketchError.invalid("Fix the hole and choose a socket head fastener as the moving body.")
            }
        }
    }
}

extension AssemblyJoint {
    /// Align the normals with the smallest possible change to the free spin.
    private static func align(_ from: SIMD3<Double>, to: SIMD3<Double>) -> simd_quatd {
        let cosine = simd_dot(from, to)
        if cosine > 1 - 1e-14 { return .init(real: 1, imag: .zero) }
        if cosine < -1 + 1e-14 {
            let seed = abs(from.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
            return .init(real: 0, imag: simd_normalize(simd_cross(from, seed)))
        }
        return simd_quatd(from: from, to: to)
    }

    func constrainedPose(fixed: EvaluatedBody, moving: EvaluatedBody, in part: PartEvaluation,
                         parentPose: AssemblyRigidPose, using geometry: GeometryService) async throws
        -> (placement: AssemblyRigidPose, axis: AssemblyAxis) {
        if kind == .gearMesh {
            guard let pair = try GearPair(parent: parent.bodyID, child: child.bodyID, in: part) else {
                throw SketchError.invalid("Gear Mesh requires two native gears. Restore the missing gear or choose another pair.")
            }
            return try pair.solve(parentPose: parentPose)
        }
        if kind.usesPlanes {
            let a = try await geometry.planarFaceCentroid(of: parent.faceKey, on: fixed.scene.solid)
            let b = try await geometry.planarFaceCentroid(of: child.faceKey, on: moving.scene.solid)
            let center = parentPose.point(a.0)
            let axis = simd_normalize(parentPose.rotation.act(a.1))
            let normal = simd_normalize(b.1)
            let target = kind == .parallel && simd_dot(normal, axis) > 0 ? axis : -axis
            let spin = Self.align(normal, to: target)
            let shift = kind == .parallel ? 0 : position - simd_dot(b.0 - center, axis)
            let placement = AssemblyRigidPose(rotation: spin, translation: b.0 - spin.act(b.0) + axis * shift)
            return (placement, .init(origin: center, direction: axis))
        }

        let a = try await parent.resolvedRim(on: fixed, using: geometry)
        let b = try await child.resolvedRim(on: moving, using: geometry)
        let axis = simd_normalize(parentPose.rotation.act(a.frame.normal))
        let center = parentPose.point(a.frame.origin) - (parent.rim?.offsetMM ?? 0) * axis
        let origin = b.frame.origin - (child.rim?.offsetMM ?? 0) * b.frame.normal
        let displacement = origin - center
        let axial = simd_dot(displacement, axis)
        var target = center + axial * axis
        let spin = Self.align(b.frame.normal, to: -axis)
        if kind == .tangent {
            let radial = displacement - axial * axis
            guard simd_length(radial) > 1e-7 else {
                throw SketchError.invalid("The two axes coincide. Move one body off axis to choose the tangent side.")
            }
            target += (a.radius + b.radius) * simd_normalize(radial)
        } else if parent.rim?.inner != child.rim?.inner {
            let clearance = parent.rim?.inner == true ? a.radius - b.radius : b.radius - a.radius
            guard clearance >= -1e-7 else {
                throw SketchError.invalid("The shaft exceeds the bore diameter by \(-2 * clearance) mm. Increase the bore or reduce the shaft.")
            }
            if kind == .fastener {
                guard let hardware = Self.fastener(child.bodyID, in: part) else {
                    throw SketchError.invalid("Choose a native socket head fastener for the moving body.")
                }
                let stock = part.worldAuthoredPlacement(for: moving.version)
                guard simd_distance(origin, stock.point(SIMD3(0, 0, -hardware.length))) < 1e-5 else {
                    throw SketchError.invalid("Use the circular end of the fastener shank, not the head.")
                }
                target = center - hardware.length * axis
            }
        }
        return (.init(rotation: spin, translation: target - spin.act(origin)), .init(origin: center, direction: axis))
    }

    static func fastener(_ id: CADID, in part: PartEvaluation) -> SocketHeadFastenerParameters? {
        for feature in part.package.manifest.features where feature.outputs.contains(where: { $0.bodyId == id }) {
            if case .socketHeadFastener(let bolt) = feature.parameters { return bolt }
        }
        return nil
    }

    struct GearPair {
        let driver, driven: SpurGearParameters
        let a, b: AssemblyRigidPose
        let distance: Double

        init?(parent: CADID, child: CADID, in part: PartEvaluation) throws {
            func gear(_ id: CADID) -> SpurGearParameters? {
                for feature in part.package.manifest.features where feature.outputs.contains(where: { $0.bodyId == id }) {
                    if case .spurGear(let value) = feature.parameters { return value }
                }
                return nil
            }
            guard let av = part.active[parent], let bv = part.active[child],
                  let first = gear(parent), let second = gear(child) else { return nil }
            guard !first.crossAxis, !second.crossAxis else {
                throw SketchError.invalid("Gear Mesh spaces parallel shafts. Place bevel gears at a common apex or offset a worm and use a motor drive.")
            }
            guard abs(first.module - second.module) < 1e-8 else {
                throw SketchError.invalid("Gear modules differ (\(first.module) and \(second.module) mm). Set the same module on both gears.")
            }
            guard abs(first.pressureAngleRadians - second.pressureAngleRadians) < 1e-8 else {
                throw SketchError.invalid("The gears use different pressure angles. Match the pressure angles first.")
            }
            guard !(first.isInternal && second.isInternal) else {
                throw SketchError.invalid("Two internal rings cannot mesh. Choose an external pinion.")
            }
            let internalPair = first.isInternal || second.isInternal
            guard first.herringbone == second.herringbone,
                  abs(first.helixAngle - (internalPair ? second.helixAngle : -second.helixAngle)) < 1e-8 else {
                throw SketchError.invalid("Use matching gear styles and helix angles. External pairs need opposite hands and internal pairs need the same hand.")
            }
            guard abs(first.profileShift) < 1e-8 && abs(second.profileShift) < 1e-8 else {
                throw SketchError.invalid("Automatic pitch spacing requires zero profile shift on both gears.")
            }
            if internalPair {
                let ring = first.isInternal ? first : second
                let pinion = first.isInternal ? second : first
                guard ring.teeth > pinion.teeth else {
                    throw SketchError.invalid("The internal ring needs more teeth than the pinion.")
                }
            }
            driver = first
            driven = second
            a = part.worldAuthoredPlacement(for: av)
            b = part.worldAuthoredPlacement(for: bv)
            distance = (internalPair ? abs(first.pitchDiameter - second.pitchDiameter)
                                     : first.pitchDiameter + second.pitchDiameter) / 2
        }

        func solve(parentPose: AssemblyRigidPose) throws -> (placement: AssemblyRigidPose, axis: AssemblyAxis) {
            let frame = parentPose.composed(with: a)
            let axis = frame.rotation.act(SIMD3(0, 0, 1))
            let center = frame.point(SIMD3(0, 0, driver.faceWidth / 2))
            let delta = b.translation - a.translation
            let radial = delta - simd_dot(delta, axis) * axis
            let fallback = abs(axis.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
            let line = simd_length(radial) > 1e-7 ? simd_normalize(radial)
                : simd_normalize(fallback - simd_dot(fallback, axis) * axis)
            let contact = driven.isInternal ? -line : line
            let external = !driver.isInternal && !driven.isInternal
            let x = frame.rotation.act(SIMD3(1, 0, 0))
            // At the pitch point a driver's tooth center must face a driven tooth space.
            let angle = atan2(simd_dot(axis, simd_cross(x, contact)), simd_dot(x, contact))
            let tooth = (angle - driver.phase - driver.centerTwist) * Double(driver.teeth)
            let gap = (external ? Double.pi - tooth : tooth - Double.pi) / Double(driven.teeth)
            let phase = -gap - driven.phase - driven.centerTwist
            let nextX = simd_quatd(angle: phase, axis: axis).act(external ? -contact : contact)
            let target = simd_quatd(simd_double3x3(columns: (nextX, simd_cross(axis, nextX), axis)))
            let rotation = simd_normalize(target * b.rotation.inverse)
            let destination = center + distance * line - driven.faceWidth / 2 * axis
            return (.init(rotation: rotation, translation: destination - rotation.act(b.translation)),
                    .init(origin: center, direction: axis))
        }
    }
}
