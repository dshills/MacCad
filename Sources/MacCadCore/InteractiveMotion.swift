import Foundation
import MacCadSketch
import simd

/// One saved degree of freedom, expressed relative to the evaluated assembly.
/// The viewport reuses its meshes during a gesture. Release solves the native
/// configuration again before the document can accept a change.
public struct InteractiveMotion: Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case hinge = "Hinge", slider = "Slider", helical = "Helical", screw = "Screw drive"
        case cylindrical = "Cylindrical", pinSlot = "Pin-slot", planar = "Planar", ball = "Ball"
    }

    public let id: CADID
    public let name: String
    public let kind: Kind
    public let axis: AssemblyAxis
    public let coordinate: AssemblyJoint.Axis?
    public let limits: ClosedRange<Double>
    public let saved: Double
    public let primary: CADID
    public let members: Set<CADID>
    public let translating: Set<CADID>
    public let lead: Double
    private let nutTravel: ScrewDrive.Travel?
    private let configuration: AssemblyConfiguration

    public var angular: Bool { coordinate?.isAngular ?? (kind == .hinge || kind == .ball || kind == .helical || kind == .screw) }
    public var span: Double { limits.upperBound - limits.lowerBound }

    public init(id: CADID, in part: PartEvaluation, coordinate: AssemblyJoint.Axis? = nil) throws {
        self.coordinate = coordinate
        let manifest = part.package.manifest
        let config = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        self.id = id
        self.configuration = config
        if let coordinate {
            guard let joint = config.joints.first(where: { $0.id == id }) else {
                throw SketchError.invalid("Choose a joint with a secondary axis.")
            }
            _ = try joint.coordinate(coordinate)
        }
        guard let axis = part.assembly.motionAxis(for: id, coordinate: coordinate) else {
            throw SketchError.invalid("Repair the saved motion in Assembly Motion before moving it.")
        }
        self.axis = axis
        if let joint = config.joints.first(where: { $0.id == id && $0.kind.hasTravel }) {
            name = joint.name
            switch joint.kind {
            case .hinge: kind = .hinge
            case .slider: kind = .slider
            case .helical: kind = .helical
            case .cylindrical: kind = .cylindrical
            case .pinSlot: kind = .pinSlot
            case .planar: kind = .planar
            case .ball: kind = .ball
            default: throw SketchError.invalid("Choose a moving joint.")
            }
            let travel = try joint.coordinate(coordinate)
            limits = travel.minimum...travel.maximum
            saved = travel.position
            primary = joint.child.bodyID
            members = AssemblyJoint.movingBodies(from: joint.child.bodyID, with: config, in: part)
            translating = []
            lead = joint.leadMMPerTurn ?? 0
            nutTravel = nil
        } else if let drive = config.drives.first(where: { $0.id == id }) {
            let travel = try drive.travel(in: part)
            name = drive.name
            kind = .screw
            limits = max(travel.minimumAngle, ScrewDrive.angleRange.lowerBound)...min(travel.maximumAngle, ScrewDrive.angleRange.upperBound)
            saved = drive.angle
            primary = drive.shaft.bodyID
            members = AssemblyJoint.movingBodies(for: drive, with: config, in: part)
            translating = AssemblyJoint.movingBodies(from: drive.nut.bodyID, with: config, in: part)
            lead = (travel.hand == .right ? -1 : 1) * travel.lead
            nutTravel = travel
        } else {
            throw SketchError.invalid("Choose a saved moving joint or screw drive.")
        }
        guard limits.contains(saved), span > 0 else { throw SketchError.invalid("Give this motion a nonzero travel range.") }
        // A partially constrained child can slide or spin independently. Never
        // make one appear welded to a parent while scrubbing a rigid group.
        if let link = config.joints.first(where: { members.contains($0.parent.bodyID) && $0.kind.isConstraint }) {
            throw SketchError.invalid("Use Assembly Motion to solve the dependent constraint “\(link.name)” at each position.")
        }
        guard members.allSatisfy({ part.active[$0] != nil }),
              part.assembly.diagnostics.isEmpty, part.assembly.screwDriveDiagnostics.isEmpty,
              part.assembly.fittedDiagnostics.isEmpty, part.featureRebuildIssue == nil else {
            throw SketchError.invalid("Repair the assembly or failed features before moving a joint.")
        }
    }

    public func clamped(_ value: Double) -> Double {
        value.isFinite ? min(limits.upperBound, max(limits.lowerBound, value)) : saved
    }

    public func axialPosition(_ value: Double) -> Double {
        if coordinate == .spin, kind == .cylindrical {
            return configuration.joints.first { $0.id == id }?.position ?? 0
        }
        let bounded = clamped(value)
        if let nutTravel {
            return min(nutTravel.maximumTravel, max(0, nutTravel.neutralPosition + lead * bounded / (2 * .pi)))
        }
        return angular ? lead * bounded / (2 * .pi) : bounded
    }

    public func pose(at value: Double) -> [CADID: MotorDrive.Motion] {
        let target = clamped(value)
        guard saved != target else { return [:] }
        let translation = axis.direction * (axialPosition(target) - axialPosition(saved))
        var result: [CADID: MotorDrive.Motion] = [:]
        for id in members {
            let linear = !angular || translating.contains(id)
            result[id] = .init(pivot: axis.origin, axis: axis.direction,
                               angle: linear ? 0 : target - saved,
                               translation: kind == .screw && !linear ? .zero : translation,
                               carrierPivot: nil)
        }
        return result
    }

    public func configuration(at value: Double) throws -> AssemblyConfiguration {
        guard limits.contains(value) else { throw SketchError.invalid("This position is outside the motion limits.") }
        var result = configuration
        if let index = result.joints.firstIndex(where: { $0.id == id }) {
            result.joints[index] = try result.joints[index].withPosition(value, on: coordinate)
        } else if let index = result.drives.firstIndex(where: { $0.id == id }) {
            result.drives[index] = try result.drives[index].withAngle(value)
        }
        return result
    }

    /// Reflect at both stops even when a slow frame crosses a turnaround.
    public func cycle(from value: Double, forward: Bool, distance: Double) -> (value: Double, forward: Bool) {
        guard distance.isFinite, distance >= 0 else { return (clamped(value), forward) }
        let offset = clamped(value) - limits.lowerBound
        let phase = ((forward ? offset : 2 * span - offset) + distance).truncatingRemainder(dividingBy: 2 * span)
        return (clamped(limits.lowerBound + (phase <= span ? phase : 2 * span - phase)), phase < span)
    }
}

extension InteractiveMotion {
    public struct ContactLimit: Sendable {
        public let position: Double
        public let status: AssemblyInterference.Coverage
        public let pair: [CADID]
        /// Distance of the limiting pair at the retained pose, never an estimate
        /// of the minimum through a motion interval.
        public let gapMM: Double?

        public func clamped(_ requested: Double, from saved: Double) -> Double {
            requested > saved ? min(position, requested) : max(position, requested)
        }
    }

    /// Traverse the connected, proven-clear prefix. A later clear sample never
    /// justifies crossing an unresolved interval, even if the far endpoint fits.
    public func contactLimit(toward target: Double, in part: PartEvaluation,
                             using geometry: GeometryService) async throws -> ContactLimit {
        let destination = try configuration(at: target)
        guard saved != target else { return .init(position: saved, status: .clear, pair: [], gapMM: nil) }
        let samples = try await AssemblyInterference.checkTravel(id, in: part, baseline: configuration,
            configuration: destination, adaptive: true, coordinate: coordinate, using: geometry)
        var position = saved
        for (a, b) in zip(samples, samples.dropFirst()) {
            try Task.checkCancellation()
            if a.toNext == .clear && a.report.isComplete && !a.report.hasViolation &&
                b.report.isComplete && !b.report.hasViolation {
                position = b.value
                continue
            }
            guard let overlap = a.report.overlaps.first ?? b.report.overlaps.first else {
                return .init(position: position, status: .unresolved, pair: [], gapMM: nil)
            }
            let pair = [overlap.firstBodyID, overlap.secondBodyID]
            let config = try configuration(at: position)
            let pose = try await AssemblyJoint.solve(config.joints, drives: config.drives, in: part, using: geometry)
            let bodies = part.bodies.filter { pair.contains($0.id) }.map { pose.bodies[$0.id] ?? $0 }
            var distance: Double?
            if bodies.count == 2, pose.diagnostics.isEmpty, pose.fittedDiagnostics.isEmpty, pose.screwDriveDiagnostics.isEmpty {
                let gap = try? await geometry.stlShellRelation(between: bodies[0].scene.solid, and: bodies[1].scene.solid)
                if let gap, gap.distance.isFinite { distance = gap.distance }
            }
            try Task.checkCancellation()
            return .init(position: position, status: .observedOverlap, pair: pair, gapMM: distance)
        }
        return .init(position: position, status: position == target ? .clear : .unresolved, pair: [], gapMM: nil)
    }
}
