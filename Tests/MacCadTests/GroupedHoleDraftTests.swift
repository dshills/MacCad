import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class GroupedHoleDraftTests: XCTestCase {
    func testBlindPointedCounterboreKeepsEntryAndNamedDepthAcrossStack() throws {
        let owner = bodyVersion(), second = bodyVersion(), third = bodyVersion()
        let entry = FeatureInput.face(owner, "face/entry")
        var draft = makeDraft(entryOwner: owner, support: entry)
        draft.usesMultipleHoleTargets = true
        draft.additionalHoleTargets = [third, second]
        draft.hole?.diameter = "4"
        draft.hole?.entrance = .counterbore
        draft.hole?.entranceDiameter = "8"
        draft.hole?.entranceDepth = "2"
        draft.hole?.usesDrillPoint = true
        let formula = try ParameterFormula("stack_depth", unit: .mm)
        draft = draft.usingParameters(["stack_depth": .init(kind: .length, value: 7)],
                                      expressions: [.init(field: .blindDepth, formula: formula)])

        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(feature.inputs, [.target(owner), entry, .target(third), .target(second)])
        XCTAssertTrue(feature.isScopedHole)
        XCTAssertEqual(feature.holeTargets, [owner, third, second])
        XCTAssertEqual(hole.entrance, .counterbore(diameter: 8, depth: 2))
        XCTAssertEqual(hole.depth, .blind(7))
        XCTAssertEqual(try XCTUnwrap(hole.drillPointAngle), 118 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(feature.expressions, [.init(field: .blindDepth, formula: formula)])

        var reopened = makeDraft(entryOwner: owner, support: entry)
        reopened.loadHoleScope(feature)
        XCTAssertTrue(reopened.isScopedHole)
        XCTAssertEqual(reopened.additionalHoleTargets, [third, second])
        XCTAssertEqual(reopened.holeTargetVersions, [owner, third, second])
    }

    func testLayoutCentersTrailStockAndToFaceTemporarilyUsesSingleBody() throws {
        let owner = bodyVersion(), lower = bodyVersion(), endOwner = bodyVersion()
        let entry = FeatureInput.face(owner, "face/entry"), end = FeatureInput.face(endOwner, "face/end")
        let layout = CADID(), centers = [CADID(), CADID()]
        var draft = makeDraft(entryOwner: owner, support: entry)
        draft.usesMultipleHoleTargets = true
        draft.additionalHoleTargets = [lower]
        draft.hole?.depthKind = .throughAll
        draft.hole?.entrance = .countersink
        draft.hole?.diameter = "4"
        draft.hole?.entranceDiameter = "8"
        draft.hole?.usesSketchCenters = true
        draft.hole?.layoutSketch = layout
        draft.hole?.sketchCenters = centers

        let stack = try draft.feature(unit: .mm)
        guard case .hole(let parameters) = stack.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(stack.inputs, [.target(owner), entry, .target(lower), .profile(layout)])
        XCTAssertEqual(parameters.sketchCenters, centers)
        guard case .countersink(let diameter, let angle) = parameters.entrance else { return XCTFail("Expected a countersink.") }
        XCTAssertEqual(diameter, 8)
        XCTAssertEqual(angle, .pi / 2, accuracy: 1e-12)
        XCTAssertTrue(parameters.multipleTargets)
        XCTAssertNil(parameters.pattern)

        draft.hole?.depthKind = .toFace
        draft.endFace = end
        XCTAssertFalse(draft.supportsMultipleHoleTargets)
        XCTAssertFalse(draft.isScopedHole)
        let single = try draft.feature(unit: .mm)
        XCTAssertEqual(single.inputs, [.target(owner), entry, end, .profile(layout)])
        XCTAssertEqual(single.holeTargets, [owner])
        XCTAssertFalse(single.isScopedHole)
        XCTAssertEqual(draft.additionalHoleTargets, [lower])

        draft.hole?.depthKind = .throughAll
        XCTAssertTrue(draft.isScopedHole)
        XCTAssertEqual(try draft.feature(unit: .mm), stack)
        draft.usesMultipleHoleTargets = false
        XCTAssertEqual(try draft.feature(unit: .mm).inputs, [.target(owner), entry, .profile(layout)])
        XCTAssertEqual(draft.additionalHoleTargets, [lower])
    }

    func testGroupedPitchCircleKeepsOmissionsAndRejectsRepeatedStock() throws {
        let owner = bodyVersion(), lower = bodyVersion(), entry = FeatureInput.face(owner, "face/entry")
        let omission = HolePatternPosition.circular(instance: 3)
        var draft = makeDraft(entryOwner: owner, support: entry)
        draft.patternKind = .circular
        draft.hole?.seedPlacement = .pitchCircle
        draft.hole?.pitchDiameter = "16"
        draft.hole?.seedAngle = "30"
        draft.hole?.omittedPositions = [omission]
        draft.usesMultipleHoleTargets = true
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.target])
        }
        draft.additionalHoleTargets = [BodyVersion(owner.bodyId, CADID())]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, owner.bodyId.description)
        }
        draft.additionalHoleTargets = [lower, BodyVersion(lower.bodyId, CADID())]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, lower.bodyId.description)
        }
        draft.additionalHoleTargets = [lower]
        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertTrue(hole.multipleTargets)
        XCTAssertEqual(hole.pitchCircle?.diameter, 16)
        XCTAssertEqual(hole.omittedPositions, [omission])
        XCTAssertEqual(feature.inputs, [.target(owner), entry, .target(lower)])
    }

    private func bodyVersion() -> BodyVersion { BodyVersion(CADID(), CADID()) }

    private func makeDraft(entryOwner: BodyVersion, support: FeatureInput) -> ModelCommand {
        var draft = ModelCommand(kind: .hole, target: entryOwner, amount: "")
        draft.hole = HoleCommandDraft(frame: SketchFrame(.xy), support: support, unit: .mm)
        return draft
    }
}
