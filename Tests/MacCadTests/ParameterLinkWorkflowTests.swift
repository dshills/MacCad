import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ParameterLinkWorkflowTests: XCTestCase {
    @MainActor func testFormulaHelpExamplesPreviewAndRecoverFromInvalidUnits() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let examples = try DocumentParametersView.formulaExamples()
        let original = document.part.package.manifest
        var candidate = original
        candidate.setParameters(examples)
        try candidate.bindParameterReferences()
        XCTAssertEqual(Set(try candidate.parameterUsage().keys), ["arm", "tilt", "rise", "run"])
        XCTAssertTrue(try candidate.missingParameterBindings().isEmpty)
        let results = try candidate.parameterResolution()
        XCTAssertEqual(try results.value(for: "rise").value, 60, accuracy: 1e-9)
        XCTAssertEqual(try results.value(for: "run").value, 80, accuracy: 1e-9)
        XCTAssertEqual(try results.value(for: "gap").value, 20, accuracy: 1e-9)

        var invalid = candidate
        invalid.setParameters(try examples.map { $0.name == "rise" ? try definition("rise", "arm * sin(arm)") : $0 })
        document.beginParameterEditing()
        await document.previewParametersAndWait(invalid)
        XCTAssertFalse(document.canApplyParameterPreview(invalid))
        XCTAssertTrue(try XCTUnwrap(document.error).contains("angle"))
        XCTAssertEqual(document.part.package.manifest, original)

        // A bare parameter may share a name with a function call in the same expression.
        try candidate.renameParameter("arm", to: "sin")
        await document.previewParametersAndWait(candidate)
        XCTAssertTrue(document.canApplyParameterPreview(candidate), document.error ?? "")
        document.applyParameterPreview(candidate)
        XCTAssertNil(document.error)
        let rise = try XCTUnwrap(document.documentParameters.first { $0.name == "rise" })
        XCTAssertEqual(rise.formula.text, "sin * sin(tilt)")
        XCTAssertEqual(try rise.formula.references(), ["sin", "tilt"])
        XCTAssertEqual(try XCTUnwrap(document.parameterValues["rise"]?.value), 60, accuracy: 1e-9)
    }

    @MainActor func testDeletedDrillBindingSurvivesReopenAndExplicitRepair() async throws {
        let history = makeHistory()
        let extra = try await add(Feature.rectSketch(Point2(80, 0), Point2(100, 15)), to: history)
        let independent = try await add(Feature.extrude(extra.id, distance: 4, name: "Independent Gauge"), to: history)
        let extraPackage = history.current.package
        var mounting = try await PartTemplate.mountingPlate.makePackage(using: geometry)
        mounting.manifest.features += extraPackage.manifest.features
        mounting.manifest.bodies += extraPackage.manifest.bodies
        let hole = try XCTUnwrap(mounting.manifest.features.first { if case .hole = $0.parameters { true } else { false } })
        let plateID = try XCTUnwrap(mounting.manifest.bodies.first?.id)
        let definitions = try (mounting.manifest.parameters ?? []).map { parameter in
            guard parameter.name == "hole_diameter" else { return parameter }
            return try definition("hole_diameter", "drill_master")
        }
        mounting.manifest.setParameters(try definitions + [definition("drill_master", "3.2 mm")])
        let document = try await openDocument(copyOf: mounting)
        defer { document.cancelOperations() }
        let gauge = try bodyFor(independent.id, in: document.part)
        let originalPlate = try plate(in: document, id: plateID)
        XCTAssertEqual(originalPlate.version.featureId, hole.id)
        assertSolid(originalPlate.scene.properties, volume: plateVolume(diameter: 3.2))
        let originalManifest = document.part.package.manifest
        let retiredID = try XCTUnwrap(originalManifest.parameterIdentity(named: "drill_master"))

        var renamed = originalManifest
        try renamed.renameParameter("drill_master", to: "shop_drill")
        renamed.setParameters(try (renamed.parameters ?? []) + [definition("drill_master", "6 mm")])
        try await apply(renamed, to: document)
        let afterRename = document.part.package.manifest
        XCTAssertEqual(afterRename.parameterIdentity(named: "shop_drill"), retiredID)
        XCTAssertNotEqual(afterRename.parameterIdentity(named: "drill_master"), retiredID)
        XCTAssertEqual(try afterRename.parameterValues()["hole_diameter"]?.value, 3.2)
        XCTAssertTrue(try plate(in: document, id: plateID).scene.solid === originalPlate.scene.solid)

        var removed = afterRename
        removed.setParameters((removed.parameters ?? []).filter { $0.name != "shop_drill" })
        try await apply(removed, to: document, reviewing: hole.id)
        try assertBroken(in: document, hole: hole.id, plateID: plateID, gauge: gauge.id, missing: retiredID)
        XCTAssertTrue(try bodyFor(independent.id, in: document.part).scene.solid === gauge.scene.solid)
        document.undo()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        document.redo()
        try assertBroken(in: document, hole: hole.id, plateID: plateID, gauge: gauge.id, missing: retiredID)

        var replacement = document.part.package.manifest
        replacement.setParameters(try (replacement.parameters ?? []) + [definition("shop_drill", "5 mm")])
        try await apply(replacement, to: document)
        let newID = try XCTUnwrap(document.part.package.manifest.parameterIdentity(named: "shop_drill"))
        XCTAssertNotEqual(newID, retiredID)
        try assertBroken(in: document, hole: hole.id, plateID: plateID, gauge: gauge.id, missing: retiredID)
        let reopened = try await saveAndReopenDocument(document, named: "Mounting Plate - Missing Drill Link.maccad").document
        defer { reopened.cancelOperations() }
        try assertBroken(in: reopened, hole: hole.id, plateID: plateID, gauge: gauge.id, missing: retiredID)

        var repaired = reopened.part.package.manifest
        try repaired.rebindMissingParameter(retiredID, to: newID)
        try await apply(repaired, to: reopened)
        XCTAssertTrue(reopened.part.package.manifest.parameterIdentity(named: "shop_drill") == newID)
        XCTAssertEqual(try reopened.part.package.manifest.missingParameterBindings().count, 0)
        XCTAssertEqual(try reopened.part.package.manifest.parameterValues()["hole_diameter"]?.value, 5)
        let restored = try plate(in: reopened, id: plateID)
        XCTAssertEqual(restored.version, originalPlate.version)
        assertSolid(restored.scene.properties, volume: plateVolume(diameter: 5))
        XCTAssertEqual(Set(reopened.exportScope().bodies.map(\.id)), [plateID, gauge.id])
        reopened.undo()
        try assertBroken(in: reopened, hole: hole.id, plateID: plateID, gauge: gauge.id, missing: retiredID)
        reopened.redo()
        assertSolid(try plate(in: reopened, id: plateID).scene.properties, volume: plateVolume(diameter: 5))
    }

    @MainActor private func apply(_ manifest: PartManifest, to document: SceneDocument, reviewing feature: CADID? = nil,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        document.beginParameterEditing()
        await document.previewParametersAndWait(manifest, file: file, line: line)
        guard document.canApplyParameterPreview(manifest) else {
            XCTFail(document.error ?? "Expected an applicable parameter preview", file: file, line: line)
            throw SketchError.invalid(document.error ?? "No parameter preview")
        }
        document.applyParameterPreview(manifest)
        if let feature {
            let change = try XCTUnwrap(document.confirmation, file: file, line: line)
            XCTAssertTrue(change.downstreamProblems.contains { $0.id == feature && $0.isFailure }, file: file, line: line)
            document.keepChange()
        } else { XCTAssertNil(document.confirmation, file: file, line: line) }
        await document.waitUntilIdle(file: file, line: line)
        XCTAssertNil(document.error, file: file, line: line)
    }

    @MainActor private func assertBroken(in document: SceneDocument, hole: CADID, plateID: CADID, gauge: CADID, missing: CADID,
                                         file: StaticString = #filePath, line: UInt = #line) throws {
        let manifest = document.part.package.manifest
        XCTAssertEqual(try manifest.missingParameterBindings().map(\.parameterID), [missing], file: file, line: line)
        XCTAssertNil(document.parameterValues["hole_diameter"], file: file, line: line)
        XCTAssertEqual(document.parameterValues["plate_width"]?.value, 80, file: file, line: line)
        let state = try XCTUnwrap(document.part.states[hole], file: file, line: line)
        guard case .blocked(let message) = state else { return XCTFail("Expected a blocked Hole", file: file, line: line) }
        XCTAssertTrue(message.contains("shop_drill"), message, file: file, line: line)
        let fallback = try plate(in: document, id: plateID, file: file, line: line)
        XCTAssertNotEqual(fallback.version.featureId, hole, file: file, line: line)
        XCTAssertEqual(document.part.parameterBlockedBodyVersions, [fallback.version], file: file, line: line)
        XCTAssertEqual(document.exportScope().bodies.map(\.id), [gauge], file: file, line: line)
    }

    @MainActor private func plate(in document: SceneDocument, id: CADID, file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody {
        try XCTUnwrap(document.part.bodies.first { $0.id == id }, file: file, line: line)
    }

    private func plateVolume(diameter: Double) -> Double { 5 * (4_000 - .pi * diameter * diameter) }

    private func definition(_ name: String, _ expression: String) throws -> DocumentParameter {
        try .init(name: name, kind: .length, formula: ParameterFormula(expression, unit: .mm))
    }

}
