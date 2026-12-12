import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ScopedProfileCutDraftTests: XCTestCase {
    func testFixedDraftPreservesOrderedTargetsAndLinkedDepthOnReopen() throws {
        let sketch = CADID(), front = BodyVersion(CADID(), CADID()), rear = BodyVersion(CADID(), CADID())
        var draft = ModelCommand(kind: .cut, profile: sketch, amount: "cut_depth")
        draft.usesMultipleCutTargets = true
        draft.profileCutTargets = [rear, front]
        draft.direction = .reverse
        let formula = try ParameterFormula("cut_depth", unit: .mm)
        draft = draft.usingParameters(["cut_depth": .init(kind: .length, value: 6)], expressions: [.init(field: .amount, formula: formula)])

        let feature = try draft.feature(unit: .mm)
        guard case .extrude(let extrusion) = feature.parameters else { return XCTFail("Expected a profile cut.") }
        XCTAssertTrue(extrusion.multipleTargets)
        XCTAssertEqual(extrusion.mode, .cut)
        XCTAssertEqual(extrusion.direction, .reverse)
        XCTAssertEqual(extrusion.extent, .distance)
        XCTAssertEqual(extrusion.distance, 6)
        XCTAssertEqual(feature.inputs, [.profile(sketch), .target(rear), .target(front)])
        XCTAssertEqual(feature.expressions, [.init(field: .amount, formula: formula)])
        XCTAssertFalse(draft.accepts(.target))

        var reopened = ModelCommand(kind: .cut, profile: sketch, target: rear, amount: "6")
        reopened.loadProfileCutScope(feature)
        XCTAssertTrue(reopened.isScopedProfileCut)
        XCTAssertEqual(reopened.profileCutTargets, [rear, front])
    }

    func testThroughAllRequiresDistinctTargetsAndLegacyModesUseSingleSelection() throws {
        let sketch = CADID(), first = BodyVersion(CADID(), CADID()), second = BodyVersion(CADID(), CADID())
        var draft = ModelCommand(kind: .extrude, profile: sketch, target: first, amount: "4")
        draft.mode = .cut
        draft.extent = .throughAll
        draft.direction = .symmetric
        draft.usesMultipleCutTargets = true
        draft.profileCutTargets = [first]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.target])
        }
        draft.profileCutTargets.append(BodyVersion(first.bodyId, CADID()))
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, first.bodyId.description)
        }
        draft.profileCutTargets = [first, second]
        let cut = try draft.feature(unit: .mm)
        guard case .extrude(let extrusion) = cut.parameters else { return XCTFail("Expected a profile cut.") }
        XCTAssertEqual(extrusion.extent, .throughAll)
        XCTAssertEqual(extrusion.direction, .symmetric)
        XCTAssertTrue(extrusion.multipleTargets)

        draft.patternKind = .rectangular
        guard case .extrude(let patterned) = try draft.feature(unit: .mm).parameters else { return XCTFail("Expected a patterned cut.") }
        XCTAssertNotNil(patterned.pattern)
        XCTAssertTrue(patterned.multipleTargets)
        draft.patternKind = .none
        draft.extent = .toFace
        XCTAssertThrowsError(try draft.feature(unit: .mm))
        draft.extent = .distance
        draft.mode = .join
        let joined = try draft.feature(unit: .mm)
        guard case .extrude(let join) = joined.parameters else { return XCTFail("Expected an extrusion.") }
        XCTAssertEqual(join.mode, .join)
        XCTAssertFalse(join.multipleTargets)
        XCTAssertEqual(joined.inputs, [.profile(sketch), .target(first)])
        XCTAssertTrue(draft.accepts(.target))

        draft.mode = .cut
        draft.usesMultipleCutTargets = false
        let single = try draft.feature(unit: .mm)
        XCTAssertEqual(single.inputs, [.profile(sketch), .target(first)])
    }

    func testCaptureRecipeNeedsNoStockAndUsesExactExtrudeInputs() throws {
        let sketch = CADID()
        var draft = ModelCommand(kind: .cut, profile: sketch, amount: "cutter_depth")
        draft.direction = .reverse
        draft.patternKind = .circular
        let formula = try ParameterFormula("cutter_depth", unit: .mm)
        draft = draft.usingParameters(["cutter_depth": .init(kind: .length, value: 7)],
                                      expressions: [.init(field: .amount, formula: formula)])
        XCTAssertTrue(draft.canCaptureProfileCutTargets)
        XCTAssertThrowsError(try draft.feature(unit: .mm))
        let single = try draft.profileCutCaptureFeature(unit: .mm)
        guard case .extrude(let extrusion) = single.parameters else { return XCTFail("Expected an Extrude Cut tool.") }
        XCTAssertEqual(single.inputs, [.profile(sketch)])
        XCTAssertTrue(single.outputs.isEmpty)
        XCTAssertEqual(single.expressions, [.init(field: .amount, formula: formula)])
        XCTAssertEqual(extrusion.mode, .cut)
        XCTAssertEqual(extrusion.direction, .reverse)
        XCTAssertEqual(extrusion.distance, 7)
        XCTAssertNotNil(extrusion.pattern)
        XCTAssertFalse(extrusion.multipleTargets)

        draft.usesMultipleCutTargets = true
        XCTAssertTrue(draft.canCaptureProfileCutTargets)
        XCTAssertEqual(try draft.profileCutCaptureFeature(unit: .mm), single)
        draft.extent = .toFace
        XCTAssertFalse(draft.canCaptureProfileCutTargets)
        XCTAssertThrowsError(try draft.profileCutCaptureFeature(unit: .mm))
    }

    func testScopedRevolveSeparatesTrailingAxisFromPatternedCutTargets() throws {
        let profile = CADID(), first = BodyVersion(CADID(), CADID()), second = BodyVersion(CADID(), CADID())
        let axisBody = BodyVersion(CADID(), CADID()), axisKey = "edge/persistent-axis"
        var draft = ModelCommand(kind: .revolve, profile: profile, target: first, amount: "-90")
        draft.mode = .cut
        draft.usesMultipleCutTargets = true
        draft.profileCutTargets = [second, first]
        draft.revolveAxisSource = .referenceEdge
        draft.patternKind = .rectangular
        XCTAssertFalse(draft.canCaptureProfileCutTargets)
        draft.revolveAxisEdge = .init(body: axisBody, key: axisKey)
        XCTAssertTrue(draft.isScopedProfileCut)
        XCTAssertTrue(draft.supportsProfilePattern)
        XCTAssertTrue(draft.canCaptureProfileCutTargets)

        let cut = try draft.feature(unit: .mm)
        guard case .revolve(let revolution) = cut.parameters else { return XCTFail("Expected a Revolve Cut.") }
        XCTAssertEqual(cut.inputs, [.profile(profile), .target(second), .target(first), .edge(axisBody, axisKey)])
        XCTAssertEqual(cut.profileCutTargets, [second, first])
        XCTAssertTrue(revolution.multipleTargets)
        XCTAssertEqual(revolution.angle, -.pi / 2, accuracy: 1e-12)
        XCTAssertNotNil(revolution.pattern)
        let capture = try draft.profileCutCaptureFeature(unit: .mm)
        guard case .revolve(let cutter) = capture.parameters else { return XCTFail("Expected a Revolve Cut tool.") }
        XCTAssertEqual(capture.inputs, [.profile(profile), .edge(axisBody, axisKey)])
        XCTAssertFalse(cutter.multipleTargets)
        XCTAssertEqual(cutter.pattern, revolution.pattern)
        XCTAssertTrue(capture.outputs.isEmpty)

        var reopened = ModelCommand(kind: .revolve, profile: profile, target: second, amount: "-90")
        reopened.mode = .cut
        reopened.loadProfileCutScope(cut)
        XCTAssertTrue(reopened.isScopedProfileCut)
        XCTAssertEqual(reopened.profileCutTargets, [second, first])
        draft.mode = .join
        XCTAssertFalse(draft.canCaptureProfileCutTargets)
        let joined = try draft.feature(unit: .mm)
        guard case .revolve(let join) = joined.parameters else { return XCTFail("Expected a Revolve Join.") }
        XCTAssertFalse(join.multipleTargets)
        XCTAssertEqual(joined.inputs, [.profile(profile), .target(first), .edge(axisBody, axisKey)])
    }
}
