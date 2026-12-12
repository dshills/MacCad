import Foundation
import MacCadSketch
import simd

/// A native history candidate and the result of rechecking the selected finding.
public struct ManufacturingCorrectionPreview: Sendable {
    public let candidate: PartHistory.Candidate
    public let updatedReport: ManufacturingChecks.Report
    public let findingID: String
    public let reportID: UUID
    public let sourceEvaluationID: UUID
    public let featureID: CADID

    static func edit(_ correction: ManufacturingChecks.Correction, in base: PartEvaluation) throws -> PartPackage {
        var package = base.package
        guard correction.value.isFinite, correction.value > 0,
              let index = package.manifest.features.firstIndex(where: { $0.id == correction.featureID }),
              base.states[correction.featureID] == .valid else {
            throw SketchError.invalid("This finding no longer has an editable correction.")
        }
        var feature = package.manifest.features[index]
        switch (correction.kind, feature.parameters) {
        case (.fittedWall, .fittedPart(let fitted)), (.fittedClearance, .fittedPart(let fitted)):
            let clearance = correction.kind == .fittedClearance ? correction.value : fitted.clearance
            let thickness = correction.kind == .fittedWall ? correction.value : fitted.thickness
            feature.parameters = .fittedPart(try .init(kind: fitted.kind, clearance: clearance, thickness: thickness,
                                                       followsSource: fitted.followsSource, fixedPlacement: fitted.fixedPlacement))
        case (.extrusionThickness, .extrude(var extrusion)):
            extrusion.distance = correction.value
            feature.parameters = .extrude(extrusion)
        case (.holeDiameter, .hole(let hole)):
            feature.parameters = .hole(try HoleParameters(frame: hole.frame, center: hole.center, diameter: correction.value,
                depth: hole.depth, entrance: hole.entrance, pattern: hole.pattern, pitchCircle: hole.pitchCircle,
                placementOrigin: hole.placementOrigin, omittedPositions: hole.omittedPositions,
                drillPointAngle: hole.drillPointAngle, sketchCenters: hole.sketchCenters, endOffset: hole.endOffset,
                multipleTargets: hole.multipleTargets, sketchDirection: hole.sketchDirection)
                .preservingLegacyPlacement(from: hole))
        default:
            throw SketchError.invalid("This finding requires a manual edit.")
        }
        // This correction owns one feature field. Shared parameter definitions
        // and every other binding stay with their original authors.
        feature.expressions.removeAll { $0.field == correction.field }
        package.manifest.features[index] = feature
        return package
    }

    static func verify(_ candidate: PartHistory.Candidate, against base: PartEvaluation, bodies: [CADID],
                       using geometry: GeometryService) async throws {
        let result = candidate.result
        let oldPose = base.assembly, newPose = result.assembly
        let scopedIDs = Set(bodies)
        guard !scopedIDs.isEmpty, result.active == base.active, !candidate.downstreamProblems.contains(where: \.isFailure),
              base.states.allSatisfy({ $0.value != .valid || result.states[$0.key] == .valid }),
              newPose.diagnostics.allSatisfy({ oldPose.diagnostics[$0.key] == $0.value }),
              newPose.fittedDiagnostics.allSatisfy({ oldPose.fittedDiagnostics[$0.key] == $0.value }),
              newPose.screwDriveDiagnostics.allSatisfy({ oldPose.screwDriveDiagnostics[$0.key] == $0.value }) else {
            throw SketchError.invalid("The correction could not preserve the active solids and their modeling or assembly references.")
        }
        let before = Dictionary(uniqueKeysWithValues: base.assembledBodies.map { ($0.id, $0.scene) })
        let after = Dictionary(uniqueKeysWithValues: result.assembledBodies.map { ($0.id, $0.scene) })
        for id in scopedIDs {
            try Task.checkCancellation()
            guard let old = before[id], let new = after[id], old.properties.solidCount == 1, new.properties.solidCount == 1,
                  try await geometryChanged(from: old, to: new, using: geometry) else {
                throw SketchError.invalid("The correction needs a measurable native geometry change on each affected solid.")
            }
        }
    }

    private static func geometryChanged(from old: SolidScene, to new: SolidScene, using geometry: GeometryService) async throws -> Bool {
        guard old.solid !== new.solid else { return false }
        let a = old.properties, b = new.properties
        let volumeTolerance = max(1e-8, max(a.volume, b.volume) * 1e-9)
        if abs(a.volume - b.volume) > volumeTolerance
            || simd_reduce_max(simd_abs(a.minimum - b.minimum)) > 2e-6
            || simd_reduce_max(simd_abs(a.maximum - b.maximum)) > 2e-6 { return true }
        let aArea = try await geometry.massProperties(of: old.solid).surfaceArea
        let bArea = try await geometry.massProperties(of: new.solid).surfaceArea
        if abs(aArea - bArea) > max(1e-8, max(aArea, bArea) * 1e-9) { return true }
        let overlap = try await geometry.overlapVolume(between: old.solid, and: new.solid)
        return a.volume - overlap > volumeTolerance || b.volume - overlap > volumeTolerance
    }
}
