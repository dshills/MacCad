import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Nominal geometry and kinematics at the saved assembly pose, independent of the playhead.
struct CompoundGearCheck: Encodable {
    struct Wheel: Identifiable {
        let id: CADID
        let name: String
        let gear: SpurGearParameters
        let placement: AssemblyRigidPose
        let joint: CompoundMotion.Joint?

        var axis: SIMD3<Double> { placement.rotation.act([0,0,1]) }
        var center: SIMD3<Double> { placement.point([0,0,gear.faceWidth/2]) }
        var rates: SIMD3<Double> {
            guard let joint else { return .zero }
            return joint.ratios * (simd_dot(simd_normalize(joint.axis),axis) < 0 ? -1.0 : 1.0)
        }
        var unsupported: String? {
            if gear.crossAxis || gear.isInternal || gear.helixAngle != 0 || gear.herringbone || gear.profileShift != 0 {
                return "Choose straight external spur gears without profile shift."
            }
            guard let joint else { return "Assign a rotary joint to \(name)." }
            if joint.linear || joint.parent != nil || joint.swing != nil || joint.track != nil || joint.indicator != nil ||
                joint.stepDegrees != nil || joint.pickup != nil {
                return "\(name) needs an independent, continuously rotating shaft."
            }
            return nil
        }
        var pivotAligned: Bool {
            guard let joint else { return false }
            return simd_length(simd_cross(axis,simd_normalize(joint.axis))) < 1e-7 &&
                simd_length(simd_cross(axis,center-joint.pivot)) < 1e-5
        }
        func contactPhase(_ radial: SIMD3<Double>) -> Double {
            let local = placement.rotation.inverse.act(radial)
            return (atan2(local.y,local.x) - gear.phase) * Double(gear.teeth)
        }
    }

    struct Pair: Encodable {
        let first, second: CADID
        let driver, driven: String
        let driverTeeth, drivenTeeth: Int
        let centerMM, nominalCenterMM, faceOverlapMM: Double
        let phaseErrorDegrees: Double?
        let expectedRatio, actualRatio: Double?
        let issues: [String]

        init(_ a: Wheel, _ b: Wheel) {
            first = a.id; second = b.id
            driver = a.name; driven = b.name
            let ga = a.gear, gb = b.gear
            driverTeeth = ga.teeth; drivenTeeth = gb.teeth
            let delta = b.center - a.center
            let along = simd_dot(a.axis,delta)
            let line = delta - a.axis * along
            centerMM = simd_length(line)
            nominalCenterMM = (ga.pitchDiameter + gb.pitchDiameter) / 2
            faceOverlapMM = max(0, min(ga.faceWidth, gb.faceWidth, (ga.faceWidth + gb.faceWidth)/2 - abs(along)))
            var reasons: [String] = []
            let sameAxis = simd_length(simd_cross(a.axis,b.axis)) < 1e-7
            if !sameAxis { reasons.append("Make the shaft axes parallel.") }
            if !a.pivotAligned { reasons.append("Center the \(a.name) joint on its bore axis.") }
            if !b.pivotAligned { reasons.append("Center the \(b.name) joint on its bore axis.") }
            if abs(ga.module-gb.module) > 1e-8 { reasons.append("Match both gear modules.") }
            if abs(ga.pressureAngleRadians-gb.pressureAngleRadians) > 1e-8 { reasons.append("Match both pressure angles.") }
            if abs(centerMM-nominalCenterMM) > 1e-5 { reasons.append("Adjust the shaft spacing to the pitch center distance.") }
            if faceOverlapMM < 1e-5 { reasons.append("Slide one gear along its shaft until the faces overlap.") }

            // Opposed local Z axes reverse the sign of both the phase contribution and the rates.
            let sign = simd_dot(a.axis,b.axis) < 0 ? -1.0 : 1.0
            if sameAxis && centerMM > 1e-5 {
                let phase = a.contactPhase(line) + sign*b.contactPhase(-line) - .pi
                let error = phase.remainder(dividingBy: 2 * .pi) / Double(gb.teeth) * sign * 180 / .pi
                phaseErrorDegrees = error
                if abs(error) > 1e-5 {
                    reasons.append(String(format:"Adjust the second gear’s phase by %+.4f° to center tooth in gap.",error))
                }
            } else { phaseErrorDegrees = nil }
            let expected = -Double(ga.teeth) / Double(gb.teeth)
            let actual = b.rates * sign
            expectedRatio = sameAxis ? expected : nil
            actualRatio = sameAxis && abs(a.rates.x) > 1e-12 ? actual.x / a.rates.x : nil
            if a.rates == .zero && actual == .zero { reasons.append("Give the gear pair a drive input.") }
            for (i,channel) in ["Drive","Steer","Pitch"].enumerated() where sameAxis {
                let target = a.rates[i]*expected
                if abs(actual[i]-target) > max(1e-12,abs(target)*1e-8) {
                    reasons.append(String(format:"%@ needs %+.6g° per degree on %@, measured about the first axis.",
                                          channel,target,b.name))
                }
            }
            issues = reasons
        }
    }

    let pairs: [Pair]
    let skipped: [String]
    let unpaired: [String]
    let scope: String
    let limitation = "Nominal straight spur gears at rest. A match does not establish collision clearance or strength."

    static func wheels(in part: PartEvaluation) -> [Wheel] {
        let manifest = part.package.manifest
        guard let rig = manifest.compoundMotion else { return [] }
        var joints: [CADID: CompoundMotion.Joint] = [:]
        for (index,joint) in rig.joints.enumerated() where rig.machine?.axes.contains(index) != true {
            for body in joint.bodies { joints[body] = joint }
        }
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.name) })
        return manifest.features.compactMap { feature in
            guard feature.enabled, case .spurGear(let gear) = feature.parameters,
                  let id = feature.outputs.first?.bodyId, let version = part.active[id] else { return nil }
            return Wheel(id:id,name:names[id] ?? feature.name, gear:gear,
                         placement:part.resolvedPlacement(for:version),joint:joints[id])
        }
    }

    init(_ wheels: [Wheel], pair: [CADID]? = nil) throws {
        var results: [Pair] = []
        if let pair {
            guard pair.count == 2, pair[0] != pair[1], let a = wheels.first(where: { $0.id == pair[0] }),
                  let b = wheels.first(where: { $0.id == pair[1] }) else {
                throw MCPFailure("Choose two different active spur gear bodies.")
            }
            if let reason = a.unsupported ?? b.unsupported { throw MCPFailure(reason) }
            results.append(Pair(a,b))
            scope = "Selected pair"; skipped = []; unpaired = []
        } else {
            let candidates = wheels.filter { $0.unsupported == nil }
            guard candidates.count <= 128 else { throw MCPFailure("Choose two gears for assemblies over 128 driven gears.") }
            for (i,a) in candidates.enumerated() {
                for b in candidates.dropFirst(i+1) {
                    let gap = simd_length(b.center-a.center)
                    if gap > (a.gear.pitchDiameter+b.gear.pitchDiameter)/2 + max(a.gear.module,b.gear.module)*2 +
                        (a.gear.faceWidth+b.gear.faceWidth)/2 { continue }
                    let row = Pair(a,b)
                    guard row.centerMM > 1e-5, row.faceOverlapMM > 0,
                          abs(row.centerMM-row.nominalCenterMM) <= 2 * max(a.gear.module,b.gear.module) else { continue }
                    results.append(row)
                }
            }
            let used = Set(results.flatMap { [$0.first,$0.second] })
            scope = "Nearby overlapping faces within two modules of pitch distance"
            skipped = wheels.compactMap { wheel in wheel.unsupported.map { "\(wheel.name) · \($0)" } }
            unpaired = candidates.filter { !used.contains($0.id) }.map(\.name)
        }
        pairs = results
    }
}
