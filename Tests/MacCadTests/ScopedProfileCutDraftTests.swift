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
        XCTAssertThrowsError(try draft.feature(unit: .mm))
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
}
