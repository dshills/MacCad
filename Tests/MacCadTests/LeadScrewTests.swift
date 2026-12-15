import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class LeadScrewTests: XCTestCase {
    @MainActor func testFourStartTrapezoidalPairHasSeparateNativeSolidsAndOpenReliefs() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let shaftParameters = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 8, pitch: 2,
                                                      starts: 4, hand: .right, length: 18)
        let nutParameters = try MatchingNutParameters(length: 10, radialClearance: 0.1)
        let pair = try await addPair(shaftParameters, nutParameters, to: history)

        let shaftID = pair.screw.version.featureId, nutID = pair.nut.version.featureId
        let repeated = try await service.leadScrew(shaftParameters, id: shaftID)
        XCTAssertTrue(repeated === pair.screw.scene.solid)
        let firstNut = try await service.matchingNut(nutParameters, for: repeated, screw: shaftParameters, id: nutID)
        let nextNut = try await service.matchingNut(nutParameters, for: repeated, screw: shaftParameters, id: nutID)
        XCTAssertTrue(firstNut === nextNut)
        let invalid = try await service.box(width: 8, depth: 8, height: 18)
        do {
            _ = try await service.matchingNut(nutParameters, for: invalid, screw: shaftParameters, id: nutID)
            XCTFail("A cached nut must not bypass validation of a different shaft.")
        } catch is GeometryFailure {}

        XCTAssertEqual(shaftParameters.lead, 8, accuracy: 1e-12)
        XCTAssertEqual(history.current.bodies.count, 2)
        XCTAssertEqual(history.current.active[pair.screw.id], pair.screw.version)
        XCTAssertEqual(history.current.active[pair.nut.id], pair.nut.version)
        XCTAssertNil(history.current.consumer(of: pair.screw.version))
        let shaft = pair.screw.scene.properties, nut = pair.nut.scene.properties
        XCTAssertEqual(shaft.solidCount, 1)
        XCTAssertGreaterThan(shaft.volume, .pi * 3 * 3 * 18)
        XCTAssertLessThan(shaft.volume, .pi * 4 * 4 * 18)
        assertBounds(shaft, min: SIMD3(-4, -4, 0), max: SIMD3(4, 4, 18), accuracy: 1e-5)
        XCTAssertEqual(nut.solidCount, 1)
        XCTAssertGreaterThan(nut.volume, 0)
        XCTAssertLessThan(nut.volume, .pi * 6 * 6 * 10)
        XCTAssertGreaterThan(nut.minimum.x, shaft.maximum.x)
        XCTAssertEqual(nut.minimum.z, 0, accuracy: 1e-5)
        XCTAssertEqual(nut.maximum.z, 10, accuracy: 1e-5)
        let common = try await service.overlapVolume(between: pair.screw.scene.solid, and: pair.nut.scene.solid)
        XCTAssertEqual(common, 0)

        let center = (nut.minimum + nut.maximum) / 2
        for (normal, z) in [(SIMD3<Double>(0, 0, -1), 0.0), (SIMD3<Double>(0, 0, 1), 10.0)] {
            let face = try await pair.nut.planarFace(normal: normal, offset: normal.z * z, geometry: service, accuracy: 1e-6)
            let hole = SIMD3(center.x, center.y, z)
            let stock = SIMD3(nut.maximum.x - 0.25, center.y, z)
            let containsHole = try await service.contains(hole, onPlanarFace: face, of: pair.nut.scene.solid)
            let containsStock = try await service.contains(stock, onPlanarFace: face, of: pair.nut.scene.solid)
            XCTAssertFalse(containsHole)
            XCTAssertTrue(containsStock)
        }
    }

    @MainActor func testLinkedLeftHandedAcmePairRebuildsAndKeepsFeatureBodyAndEndFaceIdentities() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        func definitions(diameter: String, nutLength: String, clearance: String) throws -> [DocumentParameter] {
            try [lengthParameter("shaft_diameter", diameter), lengthParameter("nut_length", nutLength),
                 lengthParameter("nut_clearance", clearance),
                 .init(name: "thread_starts", kind: .number, formula: .init("2", unit: .mm))]
        }
        try await setParameters(definitions(diameter: "8 mm", nutLength: "6.25 mm", clearance: "0.0625 mm"), in: history)
        let shaftParameters = try LeadScrewParameters(family: .acme, nominalDiameter: 8, pitch: 1.25,
                                                      starts: 2, hand: .left, length: 8.75)
        let nutParameters = try MatchingNutParameters(length: 6.25, radialClearance: 0.0625)
        let pair = try await addPair(shaftParameters, nutParameters,
                                     screwExpressions: [try expression(.threadDiameter, "shaft_diameter"),
                                                        try expression(.leadStarts, "thread_starts")],
                                     nutExpressions: [try expression(.threadLength, "nut_length"),
                                                      try expression(.nutClearance, "nut_clearance")], to: history)
        let shaftCap = try await pair.screw.planarFace(normal: SIMD3(0, 0, 1), offset: shaftParameters.length, geometry: service)
        let nutCap = try await pair.nut.planarFace(normal: SIMD3(0, 0, 1), offset: nutParameters.length, geometry: service)
        let initial = history.current
        XCTAssertEqual(shaftParameters.lead, 2.5, accuracy: 1e-12)

        try await setParameters(definitions(diameter: "8.5 mm", nutLength: "6.5 mm", clearance: "0.06 mm"),
                                in: history, checkDownstream: true)
        let newScrew = try bodyFor(pair.screw.version.featureId, in: history)
        let newNut = try bodyFor(pair.nut.version.featureId, in: history)
        XCTAssertEqual(newScrew.version, pair.screw.version)
        XCTAssertEqual(newNut.version, pair.nut.version)
        XCTAssertEqual(history.current.package.manifest.features.map(\.outputs), initial.package.manifest.features.map(\.outputs))
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, [.target(pair.screw.version)])
        XCTAssertGreaterThan(newScrew.scene.properties.volume, pair.screw.scene.properties.volume)
        XCTAssertGreaterThan(newNut.scene.properties.volume, pair.nut.scene.properties.volume)
        let originalNutWidth = pair.nut.scene.properties.maximum.x - pair.nut.scene.properties.minimum.x
        let editedNutWidth = newNut.scene.properties.maximum.x - newNut.scene.properties.minimum.x
        XCTAssertEqual(editedNutWidth - originalNutWidth, 0.5, accuracy: 1e-6)

        let newShaftPlane = try await service.plane(ofFace: shaftCap, on: newScrew.scene.solid)
        let newNutPlane = try await service.plane(ofFace: nutCap, on: newNut.scene.solid)
        XCTAssertEqual(newShaftPlane.origin.z, 8.75, accuracy: 1e-6)
        XCTAssertEqual(newNutPlane.origin.z, 6.5, accuracy: 1e-6)
        guard case .leadScrew(let editedScrew)? = history.current.package.manifest.features.first?.parameters else {
            return XCTFail("The shaft is missing its editable lead-screw parameters.")
        }
        XCTAssertEqual(editedScrew.family, .acme)
        XCTAssertEqual(editedScrew.hand, .left)
        XCTAssertEqual(editedScrew.starts, 2)
        XCTAssertEqual(editedScrew.nominalDiameter, 8.5, accuracy: 1e-12)

        history.undo()
        XCTAssertEqual(try bodyFor(pair.nut.version.featureId, in: history).scene.properties.volume,
                       pair.nut.scene.properties.volume, accuracy: 1e-6)
        history.redo()
        XCTAssertEqual(history.current.active[pair.nut.id], pair.nut.version)
        let reopened = try await roundTrip(history, named: "Left-hand Acme pair.maccad")
        XCTAssertEqual(reopened.package.manifest.features, history.current.package.manifest.features)
        XCTAssertEqual(reopened.active, history.current.active)
        XCTAssertEqual(try bodyFor(pair.nut.version.featureId, in: reopened).scene.properties.volume,
                       newNut.scene.properties.volume, accuracy: 1e-6)
    }

    @MainActor func testShortLeadPairInsertionRemapsItsLinkAndMissingSourceStaysRepairable() async throws {
        let service = geometry
        let original = makeHistory(geometry: service)
        let pair = try await addPair(.init(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                          starts: 1, hand: .right, length: 7),
                                     .init(length: 5, radialClearance: 0.05), to: original)
        let destination = makeHistory(geometry: service)
        do {
            _ = try await destination.prepareNativeInsertion(original.current, selection: .body(pair.nut.id))
            XCTFail("Inserting only a linked nut must fail.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(destination.current.bodies.isEmpty)

        let candidate = try await destination.prepareNativeInsertion(original.current, selection: .all)
        try destination.commit(candidate)
        let copiedFeatures = destination.current.package.manifest.features
        XCTAssertEqual(copiedFeatures.count, 2)
        let screwFeature = try XCTUnwrap(copiedFeatures.first)
        let nutFeature = try XCTUnwrap(copiedFeatures.last)
        let copiedScrew = try bodyFor(screwFeature.id, in: destination)
        let copiedNut = try bodyFor(nutFeature.id, in: destination)
        XCTAssertNotEqual(copiedScrew.version.featureId, pair.screw.version.featureId)
        XCTAssertNotEqual(copiedNut.version.featureId, pair.nut.version.featureId)
        XCTAssertNotEqual(copiedScrew.id, pair.screw.id)
        XCTAssertNotEqual(copiedNut.id, pair.nut.id)
        XCTAssertEqual(nutFeature.inputs, [.target(copiedScrew.version)])
        XCTAssertEqual(destination.current.active[copiedScrew.id], copiedScrew.version)
        XCTAssertNil(destination.current.consumer(of: copiedScrew.version))
        for (copy, source) in [(copiedScrew, pair.screw), (copiedNut, pair.nut)] {
            let expected = source.scene.properties, actual = copy.scene.properties
            XCTAssertEqual(actual.solidCount, 1)
            XCTAssertEqual(actual.volume, expected.volume, accuracy: 1e-6)
            assertBounds(actual, min: expected.minimum, max: expected.maximum, accuracy: 1e-6)
        }

        let suppressed = try await prepareFeatureEdit(screwFeature.id, in: destination,
                                                       deletingOrSuppressing: screwFeature.id) { $0.enabled = false }
        XCTAssertTrue(suppressed.downstreamProblems.contains { $0.id == nutFeature.id && $0.isFailure })
        XCTAssertEqual(suppressed.result.states[screwFeature.id], .suppressed)
        if case .blocked(let diagnostic)? = suppressed.result.states[nutFeature.id] {
            XCTAssertFalse(diagnostic.isEmpty)
        } else {
            XCTFail("The nut should report the unavailable lead-screw source.")
        }
        XCTAssertNil(suppressed.result.active[copiedNut.id])
        XCTAssertTrue(suppressed.result.package.manifest.bodies.contains { $0.id == copiedNut.id })
        try destination.commit(suppressed)
        destination.undo()
        XCTAssertEqual(destination.current.active[copiedScrew.id], copiedScrew.version)
        XCTAssertEqual(destination.current.active[copiedNut.id], copiedNut.version)

        let removed = try await edit(destination, deletingOrSuppressing: screwFeature.id) { package in
            package.manifest.features.removeAll { $0.id == screwFeature.id }
            package.manifest.bodies.removeAll { $0.id == copiedScrew.id }
        }
        XCTAssertTrue(removed.downstreamProblems.contains { $0.id == nutFeature.id && $0.isFailure })
        let reopened = try await roundTrip(destination, named: "Missing lead-screw source.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first?.inputs, [.target(copiedScrew.version)])
        XCTAssertEqual(reopened.states[nutFeature.id]?.title, "Blocked")
        XCTAssertNil(reopened.active[copiedNut.id])
    }

    @MainActor func testThreeStartShortPairAndCoupledParameterLimits() async throws {
        XCTAssertThrowsError(try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                                     starts: 0, hand: .right, length: 7))
        XCTAssertThrowsError(try LeadScrewParameters(family: .acme, nominalDiameter: 6, pitch: 1,
                                                     starts: 5, hand: .left, length: 7))
        XCTAssertThrowsError(try LeadScrewParameters(family: .acme, nominalDiameter: 2, pitch: 1,
                                                     starts: 2, hand: .left, length: 7))
        XCTAssertThrowsError(try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                                     starts: 3, hand: .right, length: 11))
        XCTAssertThrowsError(try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: .infinity,
                                                     starts: 2, hand: .right, length: 7))
        let maximumPitch = try LeadScrewParameters(family: .acme, nominalDiameter: 18, pitch: 6,
                                                   starts: 4, hand: .left, length: 60)
        XCTAssertNoThrow(try MatchingNutParameters(length: 28.5, radialClearance: 0.15).validate(for: maximumPitch))
        XCTAssertThrowsError(try MatchingNutParameters(length: 28.4, radialClearance: 0.15).validate(for: maximumPitch))

        let history = makeHistory()
        let shaft = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                           starts: 3, hand: .right, length: 7)
        XCTAssertEqual(shaft.lead, 3, accuracy: 1e-12)
        let screwFeature = try await add(.leadScrew(shaft), inputs: [], to: history)
        let screw = try bodyFor(screwFeature.id, in: history)
        let before = history.current
        for dimensions in [(length: 6.5, clearance: 0.05), (length: 5.0, clearance: 0.15)] {
            do {
                let nut = try MatchingNutParameters(length: dimensions.length, radialClearance: dimensions.clearance)
                try await append(Feature(.matchingNut(nut), inputs: [.target(screw.version)]), to: history)
                XCTFail("The nut should be rejected by its source-relative length and clearance limits.")
            } catch {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
            XCTAssertEqual(history.current.package.manifest, before.package.manifest)
        }
        let nut = try await add(.matchingNut(.init(length: 5, radialClearance: 0.05)), inputs: [.target(screw.version)], to: history)
        let matched = try bodyFor(nut.id, in: history)
        XCTAssertEqual(screw.scene.properties.solidCount, 1)
        XCTAssertEqual(matched.scene.properties.solidCount, 1)
        XCTAssertEqual(matched.scene.properties.maximum.z, 5, accuracy: 1e-5)
    }

    @MainActor func testLeadHardwareCommandDerivesNutDefaultsAndPreservesPreviewThroughInvalidInput() async throws {
        let service = geometry
        let document = try makeDocument(geometry: service)
        defer { document.cancelOperations() }
        document.setUnits(.inch)
        await document.waitUntilIdle()
        XCTAssertEqual(document.unit, .inch)
        document.beginCommand(.leadScrew)
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(try draft.dimensionValue(.threadDiameter, unit: document.unit), 8, accuracy: 1e-12)
        XCTAssertEqual(try draft.dimensionValue(.threadPitch, unit: document.unit), 2, accuracy: 1e-12)
        XCTAssertEqual(try draft.dimensionValue(.threadLength, unit: document.unit), 18, accuracy: 1e-12)
        let diameter = try XCTUnwrap(document.numericInput(.threadDiameter, for: draft))
        let pitch = try XCTUnwrap(document.numericInput(.threadPitch, for: draft))
        let length = try XCTUnwrap(document.numericInput(.threadLength, for: draft))
        await document.previewCommand {
            diameter.setText("6 mm", in: &$0)
            pitch.setText("1 mm", in: &$0)
            length.setText("7 mm", in: &$0)
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertTrue(document.part.bodies.isEmpty)
        await document.applyCommand { _ in }
        let screw = try document.firstBody()
        let savedScrew = document.part.package.manifest
        XCTAssertTrue(document.canBeginMatchingNut(from: screw.id))

        document.beginMatchingNut(from: screw.id)
        let nutDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(nutDraft.kind, .matchingNut)
        XCTAssertEqual(nutDraft.target, screw.version)
        XCTAssertEqual(try nutDraft.dimensionValue(.threadLength, unit: document.unit), 5, accuracy: 1e-12)
        XCTAssertEqual(try nutDraft.dimensionValue(.nutClearance, unit: document.unit), 0.05, accuracy: 1e-12)
        let clearance = try XCTUnwrap(document.numericInput(.nutClearance, for: nutDraft))
        await document.previewCommand { clearance.setText("0.002 in", in: &$0) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let proposed = try document.firstPreviewBody()
        XCTAssertEqual(document.part.package.manifest, savedScrew)
        await document.changeAndWait { clearance.setText("0.2 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.inputIssue != nil || document.error != nil)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === proposed.scene.solid)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest, savedScrew)

        document.beginMatchingNut(from: screw.id)
        await document.applyCommand { clearance.setText("0.002 in", in: &$0) }
        let nut = try XCTUnwrap(document.part.bodies.first { $0.id != screw.id })
        document.editFeature(nut.version.featureId)
        let editor = try XCTUnwrap(document.command)
        XCTAssertEqual(editor.kind, .matchingNut)
        XCTAssertEqual(editor.target, screw.version)
        XCTAssertEqual(try editor.dimensionValue(.nutClearance, unit: document.unit), 0.0508, accuracy: 1e-12)
        let nutLength = try XCTUnwrap(document.numericInput(.threadLength, for: editor))
        await document.applyCommand { nutLength.setText("0.21 in", in: &$0) }
        let edited = try XCTUnwrap(document.part.versions[nut.version])
        XCTAssertEqual(edited.scene.properties.maximum.z, 5.334, accuracy: 1e-5)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Machined lead pair.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.unit, .inch)
        XCTAssertEqual(reopened.part.active[screw.id], screw.version)
        XCTAssertEqual(reopened.part.active[nut.id], nut.version)
        XCTAssertEqual(reopened.part.package.manifest.features.last?.inputs, [.target(screw.version)])
        XCTAssertEqual(try XCTUnwrap(reopened.part.versions[nut.version]).scene.properties.volume,
                       edited.scene.properties.volume, accuracy: 1e-6)
    }

    private func lengthParameter(_ name: String, _ value: String) throws -> DocumentParameter {
        DocumentParameter(name: name, kind: .length, formula: try .init(value, unit: .mm))
    }

    private func expression(_ field: ModelInputError.Field, _ value: String) throws -> FeatureExpression {
        FeatureExpression(field: field, formula: try .init(value, unit: .mm))
    }
}

final class FinePitchLeadTests: XCTestCase {
    @MainActor func testWideFinePitchAcmePairTrimsBothStartsAndKeepsTheMatch() async throws {
        let history = makeHistory()
        let screw = try LeadScrewParameters(family: .acme, nominalDiameter: 50, pitch: 0.5,
                                           starts: 2, hand: .right, length: 7)
        let pair = try await addPair(screw, MatchingNutParameters(length: 4, radialClearance: 0.05), to: history)
        let shaft = pair.screw.scene.properties, nut = pair.nut.scene.properties
        XCTAssertEqual(shaft.solidCount, 1)
        XCTAssertEqual(nut.solidCount, 1)
        XCTAssertEqual(shaft.maximum.x - shaft.minimum.x, 50, accuracy: 1e-5)
        XCTAssertEqual(shaft.maximum.z, 7, accuracy: 1e-5)
        XCTAssertEqual(nut.maximum.z, 4, accuracy: 1e-5)
        XCTAssertEqual(nut.minimum.x - shaft.maximum.x, 0.5, accuracy: 1e-5)
        XCTAssertLessThan(shaft.volume, .pi * 25 * 25 * 7)
        XCTAssertLessThan(nut.volume, .pi * (25.5 * 25.5 - 24.8 * 24.8) * 4)
    }
}

private extension XCTestCase {
    @MainActor func addPair(_ screw: LeadScrewParameters, _ nut: MatchingNutParameters,
                                    screwExpressions: [FeatureExpression] = [], nutExpressions: [FeatureExpression] = [],
                                    to history: PartHistory) async throws -> (screw: EvaluatedBody, nut: EvaluatedBody) {
        let source = try await add(.leadScrew(screw), inputs: [], expressions: screwExpressions, to: history)
        let shaft = try bodyFor(source.id, in: history)
        let matching = try await add(.matchingNut(nut), inputs: [.target(shaft.version)], expressions: nutExpressions, to: history)
        return (shaft, try bodyFor(matching.id, in: history))
    }
}
