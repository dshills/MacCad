import Foundation
import MacCadSketch
import simd

/// One saved degree of freedom, expressed relative to the evaluated assembly.
/// The viewport reuses its meshes during a gesture. Release solves the native
/// configuration again before the document can accept a change.
public struct InteractiveMotion: Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case hinge = "Hinge", slider = "Slider", helical = "Helical", screw = "Screw drive"
    }

    public let id: CADID
    public let name: String
    public let kind: Kind
    public let axis: AssemblyAxis
    public let limits: ClosedRange<Double>
    public let saved: Double
    public let primary: CADID
    public let members: Set<CADID>
    public let translating: Set<CADID>
    public let lead: Double
    private let nutTravel: ScrewDrive.Travel?
    private let configuration: AssemblyConfiguration

    public var angular: Bool { kind != .slider }
    public var span: Double { limits.upperBound - limits.lowerBound }

    public init(id: CADID, in part: PartEvaluation) throws {
        let manifest = part.package.manifest
        let config = AssemblyConfiguration(joints: manifest.assemblyJoints, drives: manifest.screwDrives)
        self.id = id
        self.configuration = config
        guard let axis = part.assembly.axisByJoint[id] else {
            throw SketchError.invalid("Repair the saved motion in Assembly Motion before moving it.")
        }
        self.axis = axis
        if let joint = config.joints.first(where: { $0.id == id && $0.kind.hasTravel }) {
            name = joint.name
            kind = joint.kind == .hinge ? .hinge : (joint.kind == .slider ? .slider : .helical)
            limits = joint.minimum...joint.maximum
            saved = joint.position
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
            throw SketchError.invalid("Choose a saved hinge, slider, helical joint or screw drive.")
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
            result.joints[index] = try result.joints[index].withPosition(value)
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
