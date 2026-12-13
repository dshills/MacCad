import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class InlineSolidDimensionTests: XCTestCase {
    func testGearRackScrubKeepsTravelFormulaAcrossUnits() throws {
        let values: [String: ParameterValue] = ["pitch_offset": .init(kind: .length, value: 4)]
        var draft = ModelCommand(kind: .gearRack, amount: "").usingParameters(values)
        draft.loadGearRack(nil, unit: .mm)
        draft.gearTeeth = "12"
        draft.rackBase = "3 mm * 2"
        draft.rackTravel = "pitch_offset"
        let travel = try XCTUnwrap(ModelNumericInput(.rackTravel, for: draft, sketchSpace: .datum))
        _ = try travel.scrub(to: -6, unit: .mm, gesture: nil, previous: nil, in: &draft)
        let feature = try draft.feature(unit: .mm)
        guard case .gearRack(let rack) = feature.parameters else { return XCTFail("Expected a gear rack.") }
        let inline = Dictionary(uniqueKeysWithValues: InlineSolidDimension.fields(of: feature.parameters).map { ($0.0, $0.2) })
        XCTAssertEqual(inline[.rackTravel], -6)
        XCTAssertEqual(inline[.rackBase], 6)

        var reopened = ModelCommand(id: feature.id, kind: .gearRack, amount: "")
        reopened.loadGearRack(rack, unit: .inch)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(reopened.rackBase, "3 mm * 2")
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        let moved = reopened.usingParameters(["pitch_offset": .init(kind: .length, value: 12)], expressions: feature.expressions)
        XCTAssertEqual(try moved.resolvedGearRack(unit: .inch).travel, 2)
    }

    func testSpurGearDraftRestoresToothThinningAndPhaseAcrossUnits() throws {
        let values: [String: ParameterValue] = ["pair_play": .init(kind: .length, value: 0.2),
                                                 "clocking": .init(kind: .angle, value: -.pi / 12)]
        var draft = ModelCommand(kind: .spurGear, amount: "").usingParameters(values)
        draft.loadSpurGear(nil, unit: .mm)
        draft.gearThinning = "pair_play / 2"
        draft.gearPhase = "clocking"
        let feature = try draft.feature(unit: .mm)
        guard case .spurGear(let gear) = feature.parameters else { return XCTFail("Expected a spur gear.") }
        let inline = Dictionary(uniqueKeysWithValues: InlineSolidDimension.fields(of: feature.parameters).map { ($0.0, $0.2) })
        XCTAssertEqual(try XCTUnwrap(inline[.gearThinning]), 0.1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(inline[.gearPhase]), -.pi / 12, accuracy: 1e-12)

        var reopened = ModelCommand(id: feature.id, kind: .spurGear, amount: "")
        reopened.loadSpurGear(gear, unit: .inch)
        XCTAssertEqual(try reopened.resolvedSpurGear(unit: .inch), gear)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(reopened.gearThinning, "pair_play / 2")
        XCTAssertEqual(reopened.gearPhase, "clocking")
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        reopened.gearModule = "1 mm"
        let thinning = try XCTUnwrap(ModelNumericInput(.gearThinning, for: reopened, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(thinning.bounds(at: 0.1), 0...0.25)
        reopened.gearPhase = "-45"
        XCTAssertEqual(try reopened.resolvedSpurGear(unit: .inch).phase, -.pi / 4, accuracy: 1e-12)
    }

    @MainActor func testSharedParameterAndFeatureFormulaPreviewRebuildDependentSolids() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        try await setParameters([
            try parameter("stock_thickness", "6 mm"),
            try parameter("shim_height", "stock_thickness / 2"),
            try parameter("alternate_depth", "9 mm")
        ], in: history)
        let stockSketch = try await add(Feature.rectSketch(.zero, Point2(30, 20)), to: history)
        let stock = try await add(Feature.extrude(stockSketch.id, distance: 6, name: "Main Stock", expressions: [
            .init(field: .amount, formula: try .init("stock_thickness", unit: .mm))
        ]), to: history)
        let stockBody = try bodyFor(stock.id, in: history)
        let hole = try await drill(stockBody, at: SIMD3(15, 10, 6), depth: .throughAll, in: history, geometry: service)
        let shimSketch = try await add(Feature.rectSketch(Point2(48, 0), Point2(58, 8)), to: history)
        let shim = try await add(Feature.extrude(shimSketch.id, distance: 3, name: "Shim", expressions: [
            .init(field: .amount, formula: try .init("shim_height", unit: .mm))
        ]), to: history)
        let shimBody = try bodyFor(shim.id, in: history)
        try await edit(history) { _ = try $0.manifest.captureConfiguration(name: "Original thickness") }

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        let originalBinding = try XCTUnwrap(original.features.first { $0.id == stock.id }?.expressions.first)
        let parameterID = try XCTUnwrap(original.parameterIdentity(named: "stock_thickness"))
        let bodyVersions = document.part.active
        let area = 600 - 4 * Double.pi

        document.selectFeature(stock.id)
        let dimension = try XCTUnwrap(document.inlineSolidDimensions.first { $0.field == .amount })
        XCTAssertEqual(dimension.featureID, stock.id)
        XCTAssertEqual(dimension.value, 6, accuracy: 1e-8)
        XCTAssertTrue(document.beginInlineSolidDimension(dimension))
        XCTAssertNil(document.inlineSolidDimensionDraft?.target)
        XCTAssertNil(document.previewInlineSolidDimension())
        XCTAssertFalse(document.canApplyInlineSolidDimension)

        document.setInlineDimensionTarget(.parameter("stock_thickness"))
        document.setInlineDimensionText("8 mm")
        await (try XCTUnwrap(document.previewInlineSolidDimension())).value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertEqual(try volume(stockBody.id, in: document.displayPart), area * 8, accuracy: 1e-6)
        XCTAssertEqual(try volume(shimBody.id, in: document.displayPart), 320, accuracy: 1e-6)
        XCTAssertEqual(document.displayPart.states[hole.id], .valid)
        document.setReviewView(.current)
        XCTAssertEqual(try volume(stockBody.id, in: document.displayPart), area * 6, accuracy: 1e-6)
        document.setReviewView(.proposed)
        XCTAssertEqual(try volume(stockBody.id, in: document.displayPart), area * 8, accuracy: 1e-6)
        document.applyInlineSolidDimension()
        let changed = document.part.package.manifest
        XCTAssertNil(document.inlineSolidDimensionDraft)
        XCTAssertEqual(changed.revision, original.revision + 1)
        XCTAssertEqual(changed.parameterIdentity(named: "stock_thickness"), parameterID)
        XCTAssertEqual(changed.features.first { $0.id == stock.id }?.expressions, [originalBinding])
        XCTAssertEqual(document.part.active, bodyVersions)

        document.selectFeature(stock.id)
        let currentDimension = try XCTUnwrap(document.inlineSolidDimensions.first { $0.field == .amount })
        XCTAssertEqual(currentDimension.value, 8, accuracy: 1e-8)
        XCTAssertTrue(document.beginInlineSolidDimension(currentDimension))
        document.setInlineDimensionTarget(.featureFormula)
        document.setInlineDimensionText("alternate_depth + 1 mm")
        await (try XCTUnwrap(document.previewInlineSolidDimension())).value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, changed)
        XCTAssertEqual(try volume(stockBody.id, in: document.displayPart), area * 10, accuracy: 1e-6)
        XCTAssertEqual(try volume(shimBody.id, in: document.displayPart), 320, accuracy: 1e-6)
        document.applyInlineSolidDimension()
        let authored = document.part.package.manifest
        XCTAssertEqual(authored.revision, changed.revision + 1)
        XCTAssertEqual(authored.parameters, changed.parameters)
        XCTAssertEqual(authored.configurations, changed.configurations)
        let binding = try XCTUnwrap(authored.features.first { $0.id == stock.id }?.expressions.first)
        XCTAssertEqual(try binding.formula.references(), ["alternate_depth"])
        XCTAssertEqual(document.part.active, bodyVersions)

        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, changed.features)
        XCTAssertEqual(try volume(stockBody.id, in: document.part), area * 8, accuracy: 1e-6)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features, authored.features)
        XCTAssertEqual(try volume(stockBody.id, in: document.part), area * 10, accuracy: 1e-6)
        let reopened = try await saveAndReopenDocument(document, named: "Inline solid dimensions.maccad", geometry: service).document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active, bodyVersions)
        XCTAssertEqual(reopened.part.package.manifest.features, authored.features)
        XCTAssertEqual(reopened.part.package.manifest.configurations, authored.configurations)
        XCTAssertEqual(try volume(stockBody.id, in: reopened.part), area * 10, accuracy: 1e-6)
        XCTAssertEqual(try volume(shimBody.id, in: reopened.part), 320, accuracy: 1e-6)
    }

    @MainActor func testEditingDuringNativePreviewRetiresPreviousProofAndSelection() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let (history, stock, feature) = try await makeStockHistory(size: Point2(30, 20), thickness: 6, geometry: gate.geometry)
        let other = try await makeStock(in: history, size: Point2(8, 6), origin: Point2(50, 0), thickness: 4).1
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectBody(stock.id)
        let chip = try XCTUnwrap(document.inlineSolidDimensions.first)
        XCTAssertEqual(chip.featureID, feature.id)
        document.selectFeature(other.id)
        XCTAssertFalse(document.beginInlineSolidDimension(chip))

        document.selectFeature(feature.id)
        XCTAssertTrue(document.beginInlineSolidDimension(try XCTUnwrap(document.inlineSolidDimensions.first)))
        document.setInlineDimensionTarget(.featureFormula)
        document.setInlineDimensionText("8 mm")
        gate.arm()
        let obsolete = try XCTUnwrap(document.previewInlineSolidDimension())
        _ = try await waitForObservation("geometry worker reached the first dimension preview", timeout: .seconds(3)) {
            gate.isEntered ? true : nil
        }
        document.setInlineDimensionText("11 mm")
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        document.applyInlineSolidDimension()
        XCTAssertEqual(document.part.package.manifest, original)
        gate.signal()
        await obsolete.value
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        XCTAssertEqual(document.part.package.manifest, original)

        await (try XCTUnwrap(document.previewInlineSolidDimension())).value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        XCTAssertEqual(try volume(stock.id, in: document.displayPart), 6_600, accuracy: 1e-6)
        document.selectFeature(other.id)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        XCTAssertEqual(try volume(stock.id, in: document.displayPart), 3_600, accuracy: 1e-6)
        document.applyPreview()
        document.cancelEditing()
        XCTAssertNil(document.inlineSolidDimensionDraft)
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertEqual(try volume(stock.id, in: document.displayPart), 3_600, accuracy: 1e-6)
    }

    @MainActor func testInlineChangeCannotApplyWhenDownstreamFilletFails() async throws {
        let service = geometry
        let (history, stock, plate) = try await makeStockHistory(size: Point2(30, 20), thickness: 6, geometry: service)
        let edge = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 6) < 1e-8 }
        }
        let finish = try await add(.fillet(2), inputs: [.target(stock.version), .edge(stock.version, edge)], name: "Round Top", to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectFeature(plate.id)
        XCTAssertTrue(document.beginInlineSolidDimension(try XCTUnwrap(document.inlineSolidDimensions.first)))
        document.setInlineDimensionTarget(.featureFormula)
        document.setInlineDimensionText("8 mm")
        await (try XCTUnwrap(document.previewInlineSolidDimension())).value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        XCTAssertEqual(document.displayPart.states[finish.id], .valid)

        document.setInlineDimensionText("0.25 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        document.applyInlineSolidDimension()
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertEqual(document.part.states[finish.id], .valid)
        document.cancelEditing()
        XCTAssertEqual(try volume(stock.id, in: document.displayPart), 3_600 - 120 * (1 - .pi / 4), accuracy: 1e-6)
    }

    @MainActor func testLockedAndDerivedInputsRequireAFeatureFormulaEdit() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        try await setParameters([
            try parameter("locked_thickness", "6 mm"),
            try parameter("clearance", "1 mm"),
            try parameter("computed_allowance", "2 * clearance")
        ], in: history)
        try await edit(history) { try $0.manifest.setParameterLocked("locked_thickness", locked: true) }
        let sketch = try await add(Feature.rectSketch(.zero, Point2(30, 20)), to: history)
        let plate = try await add(Feature.extrude(sketch.id, distance: 8, expressions: [
            .init(field: .amount, formula: try .init("locked_thickness + computed_allowance", unit: .mm))
        ]), to: history)
        let stock = try bodyFor(plate.id, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectFeature(plate.id)
        XCTAssertTrue(document.beginInlineSolidDimension(try XCTUnwrap(document.inlineSolidDimensions.first)))
        for name in ["locked_thickness", "computed_allowance"] {
            document.setInlineDimensionTarget(.parameter(name))
            XCTAssertNil(document.inlineSolidDimensionDraft?.target)
        }
        document.setInlineDimensionTarget(.featureFormula)
        document.setInlineDimensionText("8 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        XCTAssertEqual(document.part.package.manifest, original)
        document.setInlineDimensionText("locked_thickness + 3 mm")
        await (try XCTUnwrap(document.previewInlineSolidDimension())).value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        document.applyInlineSolidDimension()
        XCTAssertEqual(try volume(stock.id, in: document.part), 5_400, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.parameters, original.parameters)
        XCTAssertTrue(document.part.package.manifest.isParameterLocked("locked_thickness"))
    }

    @MainActor func testHoleRevolveAndEdgeFinishesPreviewTheirAuthoredDimensions() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let (plate, _) = try await makeStock(in: history, size: Point2(30, 20), thickness: 10)
        let blind = try await drill(plate, at: SIMD3(10, 10, 10), depth: .blind(3), in: history, geometry: service)
        let drilled = try bodyFor(blind.id, in: history)
        let through = try await drill(drilled, at: SIMD3(20, 10, 10), depth: .throughAll, in: history, geometry: service)
        let turnedSketch = try await add(Feature.rectSketch(Point2(5, 2), Point2(8, 6)), to: history)
        let turned = try await add(.revolve(.init(angle: .pi / 2, axis: .sketchY)), inputs: [.profile(turnedSketch.id)], to: history)
        let turnedBody = try bodyFor(turned.id, in: history)
        let (filletBody, fillet) = try await edgeFinish(chamfer: false, at: 45, in: history)
        let (chamferBody, chamfer) = try await edgeFinish(chamfer: true, at: 95, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest

        document.selectFeature(through.id)
        XCTAssertEqual(document.inlineSolidDimensions.map(\.field), [.diameter])
        document.selectFeature(blind.id)
        XCTAssertEqual(Set(document.inlineSolidDimensions.map(\.field)), [.diameter, .blindDepth])
        let cases: [(CADID, CADID, ModelInputError.Field, String, Double)] = [
            (blind.id, plate.id, .blindDepth, "5 mm", 6_000 - 60 * .pi),
            (through.id, plate.id, .diameter, "6 mm", 6_000 - 102 * .pi),
            (turned.id, turnedBody.id, .amount, "180 deg", 78 * .pi),
            (fillet.id, filletBody.id, .amount, "3 mm", 6_000 - 90 * (1 - .pi / 4)),
            (chamfer.id, chamferBody.id, .amount, "3 mm", 5_955)
        ]
        for (feature, body, field, text, expected) in cases {
            document.selectFeature(feature)
            XCTAssertTrue(document.beginInlineSolidDimension(try XCTUnwrap(document.inlineSolidDimensions.first { $0.field == field })))
            document.setInlineDimensionTarget(.featureFormula)
            document.setInlineDimensionText(text)
            await (try XCTUnwrap(document.previewInlineSolidDimension())).value
            XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
            XCTAssertEqual(try volume(body, in: document.displayPart), expected, accuracy: 1e-6)
            XCTAssertEqual(document.part.package.manifest, original)
            document.cancelEditing()
        }
    }

    private func parameter(_ name: String, _ formula: String) throws -> DocumentParameter {
        .init(name: name, kind: .length, formula: try .init(formula, unit: .mm))
    }

    @MainActor private func drill(_ stock: EvaluatedBody, at point: SIMD3<Double>, depth: HoleParameters.Depth,
                                  in history: PartHistory, geometry service: GeometryService) async throws -> Feature {
        let face = try await stock.topFace(at: point.z, geometry: service)
        let offset = point - face.frame.origin
        let center = Point2(simd_dot(offset, face.frame.xDirection), simd_dot(offset, face.frame.yDirection))
        let hole = try HoleParameters(frame: face.frame, center: center, diameter: 4, depth: depth)
        return try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, face.key)], to: history)
    }

    @MainActor private func edgeFinish(chamfer: Bool, at x: Double, in history: PartHistory) async throws -> (EvaluatedBody, Feature) {
        let (_, extrusion) = try await makeStock(in: history, size: Point2(30, 20), origin: Point2(x, 0), thickness: 10)
        let stock = try bodyFor(extrusion.id, in: history)
        let edge = try stock.edgeKey { points in
            points.count > 1 && points.allSatisfy { abs($0.x - x) < 1e-7 && abs($0.y) < 1e-7 }
        }
        return (stock, try await add(chamfer ? .chamfer(1) : .fillet(1), inputs: [.target(stock.version), .edge(stock.version, edge)], to: history))
    }

    private func volume(_ body: CADID, in evaluation: PartEvaluation) throws -> Double {
        let active = try XCTUnwrap(evaluation.active[body])
        return try XCTUnwrap(evaluation.assembledBody(active)).scene.properties.volume
    }
}
