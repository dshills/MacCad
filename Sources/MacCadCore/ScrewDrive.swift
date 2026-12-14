import Foundation
import MacCadSketch
import simd

/// A saved relationship between one modeled lead screw and its matching nut.
public struct ScrewDrive: Codable, Equatable, Identifiable, Sendable {
    public struct Endpoint: Codable, Equatable, Hashable, Sendable {
        public let bodyID: CADID
        public let featureID: CADID

        public init(bodyID: CADID, featureID: CADID) {
            self.bodyID = bodyID
            self.featureID = featureID
        }

        public var version: BodyVersion { BodyVersion(bodyID, featureID) }

        private enum CodingKeys: String, CodingKey {
            case bodyID = "bodyId"
            case featureID = "featureId"
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["bodyId", "featureId"])
            self.init(bodyID: try object.get("bodyId"), featureID: try object.get("featureId"))
        }
    }

    public struct Pair: Equatable, Sendable {
        public let shaft: Endpoint
        public let nut: Endpoint
        public let travel: Travel
    }

    /// Current motion limits, recomputed from the two modeled solids.
    public struct Travel: Equatable, Sendable {
        public let minimumAngle: Double
        public let maximumAngle: Double
        public let pitch: Double
        public let lead: Double
        public let hand: LeadScrewHand
        public let neutralPosition: Double
        public let maximumTravel: Double

        init(screw: LeadScrewParameters, nut: MatchingNutParameters) throws {
            try nut.validate(for: screw)
            pitch = screw.pitch
            lead = screw.lead
            hand = screw.hand
            maximumTravel = screw.length - nut.length
            // Keep every start in phase. Subtracting the nut length can leave
            // an exact midpoint just below a whole pitch (e.g. 5.6 − 4 mm).
            let halfTravel = maximumTravel / 2
            let pitches = halfTravel / pitch
            let nearest = pitches.rounded() * pitch
            neutralPosition = abs(halfTravel - nearest) <= screw.length.ulp ? nearest : floor(pitches) * pitch
            let radiansPerMillimeter = (hand == .right ? -1.0 : 1.0) * 2 * .pi / lead
            let first = -neutralPosition * radiansPerMillimeter
            let last = (maximumTravel - neutralPosition) * radiansPerMillimeter
            minimumAngle = min(first, last)
            maximumAngle = max(first, last)
        }

        /// Millimeters from the shaft origin, with angles in radians.
        public func nutPosition(for angle: Double) throws -> Double {
            let direction = hand == .right ? -1.0 : 1.0
            let position = neutralPosition + direction * angle * lead / (2 * .pi)
            // Allow only the roundoff required to evaluate the computed endpoints.
            let slack = 16 * max(maximumTravel.ulp, max(neutralPosition.ulp, 1.0.ulp))
            guard angle.isFinite, position.isFinite, position >= -slack, position <= maximumTravel + slack else {
                throw SketchError.invalid("The screw angle would move the nut past the modeled shaft. Choose an angle within the current travel range.")
            }
            return min(maximumTravel, max(0, position))
        }
    }

    public static let angleRange = (-20 * Double.pi)...(20 * Double.pi)
    public let id: CADID
    public let name: String
    public let shaft: Endpoint
    public let nut: Endpoint
    public let angle: Double

    public init(id: CADID = CADID(), name: String, shaft: Endpoint, nut: Endpoint, angle: Double = 0) throws {
        guard (1...128).contains(name.unicodeScalars.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw SketchError.invalid("Enter a screw drive name from 1 to 128 characters.")
        }
        guard Set([id, shaft.bodyID, shaft.featureID, nut.bodyID, nut.featureID]).count == 5 else {
            throw SketchError.invalid("Choose a distinct modeled lead screw and its matching nut.")
        }
        guard Self.angleRange.contains(angle) else {
            throw SketchError.invalid("Enter a finite screw angle within ten turns of neutral.")
        }
        self.id = id
        self.name = name
        self.shaft = shaft
        self.nut = nut
        self.angle = angle
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["id", "name", "shaft", "nut", "angle"])
        try self.init(id: object.get("id"), name: object.get("name"), shaft: object.get("shaft"),
                      nut: object.get("nut"), angle: object.get("angle"))
    }

    public func withAngle(_ angle: Double) throws -> Self {
        try Self(id: id, name: name, shaft: shaft, nut: nut, angle: angle)
    }

    public func travel(in part: PartEvaluation) throws -> Travel {
        try Hardware(in: part).resolve(shaft: shaft, nut: nut).travel
    }

    /// Finds modeled pairs with active native bodies. Placement-parent availability
    /// depends on the assembly configuration being edited and is checked separately.
    public static func availablePairs(in part: PartEvaluation) -> [Pair] {
        let hardware = Hardware(in: part)
        return part.package.manifest.features.compactMap { feature in
            guard case .matchingNut = feature.parameters, case .target(let source)? = feature.inputs.first,
                  let output = feature.outputs.first(where: { $0.disposition == .create }) else { return nil }
            let shaft = Endpoint(bodyID: source.bodyId, featureID: source.featureId)
            let nut = Endpoint(bodyID: output.bodyId, featureID: feature.id)
            guard let available = try? hardware.resolve(shaft: shaft, nut: nut) else { return nil }
            return Pair(shaft: shaft, nut: nut, travel: available.travel)
        }
    }

    struct Solution: Sendable {
        let shaft: EvaluatedBody
        let nut: EvaluatedBody
        let shaftPose: AssemblyRigidPose
        let nutPose: AssemblyRigidPose
        let axis: AssemblyAxis
    }

    func solve(in part: PartEvaluation, using geometry: GeometryService, reusing previous: PartEvaluation) async throws -> Solution {
        let hardware = try Hardware(in: part).resolve(shaft: shaft, nut: nut)
        let position = try hardware.travel.nutPosition(for: angle)
        let shaftRest = part.worldAuthoredPlacement(for: hardware.shaft.version)
        let nutRest = part.worldAuthoredPlacement(for: hardware.nut.version)
        let axis = simd_normalize(shaftRest.rotation.act(SIMD3(0, 0, 1)))
        let spin = simd_quatd(angle: angle.remainder(dividingBy: 2 * .pi), axis: axis)
        let shaftPose = AssemblyRigidPose(rotation: spin, translation: shaftRest.translation - spin.act(shaftRest.translation))
        let nutFrame = AssemblyRigidPose(rotation: shaftRest.rotation, translation: shaftRest.point(SIMD3(0, 0, position)))
        let nutPose = nutFrame.composed(with: nutRest.inverse)

        let shaft = try await shaftPose.placed(hardware.shaft, using: geometry, reusing: previous,
                                               volumeFailure: "The screw drive could not preserve the shaft's exact solid volume.")
        let nut = try await nutPose.placed(hardware.nut, using: geometry, reusing: previous,
                                           volumeFailure: "The screw drive could not preserve the nut's exact solid volume.")
        try Task.checkCancellation()
        return Solution(shaft: shaft, nut: nut, shaftPose: shaftPose, nutPose: nutPose,
                        axis: AssemblyAxis(origin: shaftRest.translation, direction: axis))
    }

    private struct Hardware {
        let part: PartEvaluation
        let features: [CADID: Feature]

        init(in part: PartEvaluation) {
            self.part = part
            features = Dictionary(uniqueKeysWithValues: part.package.manifest.features.map { ($0.id, $0) })
        }

        func resolve(shaft: Endpoint, nut: Endpoint) throws -> (shaft: EvaluatedBody, nut: EvaluatedBody, travel: Travel) {
            guard let shaftFeature = features[shaft.featureID], case .leadScrew(let screw) = shaftFeature.parameters,
                  let nutFeature = features[nut.featureID], case .matchingNut(let matching) = nutFeature.parameters,
                  nutFeature.inputs == [.target(shaft.version)] else {
                throw SketchError.invalid("Restore the original modeled lead screw and its matching nut, or remove the screw drive.")
            }
            let shaftBody = try activeBody(for: shaft, feature: shaftFeature, role: "shaft")
            let nutBody = try activeBody(for: nut, feature: nutFeature, role: "nut")
            return (shaftBody, nutBody, try Travel(screw: screw, nut: matching))
        }

        private func activeBody(for endpoint: Endpoint, feature: Feature, role: String) throws -> EvaluatedBody {
            guard part.states[feature.id] == .valid,
                  feature.outputs.contains(where: { $0.disposition == .create && $0.bodyId == endpoint.bodyID }),
                  part.versions[endpoint.version] != nil,
                  let active = part.active[endpoint.bodyID], let body = part.componentBody(active),
                  body.scene.properties.solidCount == 1 else {
                throw SketchError.invalid("The screw drive's modeled \(role) is unavailable. Restore the original solid or remove the drive.")
            }

            var current = active, visited: Set<CADID> = []
            while current != endpoint.version {
                // A Move / Rotate preserves the native hardware, unlike a
                // downstream edit to the material or a new copied body.
                guard visited.insert(current.featureId).inserted, let step = features[current.featureId],
                      part.states[current.featureId] == .valid, case .transform = step.parameters,
                      case .target(let previous)? = step.inputs.first, previous.bodyId == endpoint.bodyID,
                      part.versions[previous] != nil else {
                    throw SketchError.invalid("The screw drive's \(role) has edits beyond rigid placement. Restore its original thread before driving it.")
                }
                current = previous
            }
            return body
        }
    }
}

public struct AssemblyConfiguration: Equatable, Sendable {
    public var joints: [AssemblyJoint]
    public var drives: [ScrewDrive]

    public init(joints: [AssemblyJoint] = [], drives: [ScrewDrive] = []) {
        self.joints = joints
        self.drives = drives
    }
}
