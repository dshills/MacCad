import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class GroupedProfileJoinDraftTests: XCTestCase {
    func testCutAndJoinKeepIndependentOrderedScopes() throws {
        let profile = CADID(), single = BodyVersion(CADID(), CADID())
        let first = BodyVersion(CADID(), CADID()), second = BodyVersion(CADID(), CADID()), third = BodyVersion(CADID(), CADID())
        var draft = ModelCommand(kind: .extrude, profile: profile, target: single, amount: "10")
        draft.mode = .cut
        draft.usesMultipleCutTargets = true
        draft.profileCutTargets = [first, second]
        XCTAssertEqual(try draft.feature(unit: .mm).profileCutTargets, [first, second])

        draft.mode = .join
        XCTAssertFalse(draft.isScopedProfileOperation)
        XCTAssertTrue(draft.accepts(.target))
        let singleJoin = try draft.feature(unit: .mm)
        XCTAssertFalse(singleJoin.isScopedProfileJoin)
        XCTAssertEqual(singleJoin.inputs, [.profile(profile), .target(single)])

        draft.usesMultipleJoinTargets = true
        draft.profileJoinTargets = [third, first, second]
        draft.patternKind = .rectangular
        let grouped = try draft.feature(unit: .mm)
        guard case .extrude(let extrusion) = grouped.parameters else { return XCTFail("Expected an Extrude Join.") }
        XCTAssertEqual(extrusion.mode, .join)
        XCTAssertTrue(extrusion.multipleTargets)
        XCTAssertNotNil(extrusion.pattern)
        XCTAssertEqual(grouped.inputs, [.profile(profile), .target(third), .target(first), .target(second)])
        XCTAssertEqual(draft.profileOperationTargets, [third, first, second])
        XCTAssertFalse(draft.accepts(.target))

        draft.mode = .cut
        XCTAssertEqual(try draft.feature(unit: .mm).profileCutTargets, [first, second])
        XCTAssertEqual(draft.profileJoinTargets, [third, first, second])
    }

    func testRevolveJoinCaptureOmitsStockButKeepsAxisAndAuthoredAngle() throws {
        let profile = CADID(), primary = BodyVersion(CADID(), CADID()), secondary = BodyVersion(CADID(), CADID())
        let owner = BodyVersion(CADID(), CADID()), axisKey = "edge/join-axis"
        let angle = try ParameterFormula("join_sweep", unit: .mm)
        var draft = ModelCommand(kind: .revolve, profile: profile, amount: "join_sweep")
        draft.mode = .join
        draft.usesMultipleJoinTargets = true
        draft.revolveAxisSource = .referenceEdge
        draft.revolveAxisEdge = .init(body: owner, key: axisKey)
        draft.patternKind = .circular
        draft = draft.usingParameters(["join_sweep": .init(kind: .angle, value: .pi / 2)],
                                      expressions: [.init(field: .amount, formula: angle)])
        XCTAssertTrue(draft.canCaptureProfileJoinTargets)
        XCTAssertFalse(draft.canCaptureProfileCutTargets)
        XCTAssertThrowsError(try draft.feature(unit: .mm))
        let probe = try draft.profileJoinCaptureFeature(unit: .mm)
        guard case .revolve(let cutter) = probe.parameters else { return XCTFail("Expected a Revolve Join tool.") }
        XCTAssertEqual(cutter.mode, .join)
        XCTAssertNotNil(cutter.pattern)
        XCTAssertFalse(cutter.multipleTargets)
        XCTAssertEqual(probe.inputs, [.profile(profile), .edge(owner, axisKey)])
        XCTAssertEqual(probe.expressions, [.init(field: .amount, formula: angle)])
        XCTAssertTrue(probe.outputs.isEmpty)

        draft.profileJoinTargets = [primary, secondary]
        let grouped = try draft.feature(unit: .mm)
        XCTAssertEqual(grouped.inputs, [.profile(profile), .target(primary), .target(secondary), .edge(owner, axisKey)])
        var reopened = ModelCommand(kind: .revolve, profile: profile, target: primary, amount: "90")
        reopened.mode = .join
        reopened.loadProfileJoinScope(grouped)
        XCTAssertEqual(reopened.profileJoinTargets, [primary, secondary])
        XCTAssertTrue(reopened.isScopedProfileJoin)
    }

    func testGroupedExtrudeRejectsRepeatedOrToFaceStock() throws {
        let profile = CADID(), first = BodyVersion(CADID(), CADID()), second = BodyVersion(CADID(), CADID())
        var draft = ModelCommand(kind: .extrude, profile: profile, target: first, amount: "7")
        draft.mode = .join
        draft.usesMultipleJoinTargets = true
        draft.profileJoinTargets = [first, BodyVersion(first.bodyId, CADID())]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, first.bodyId.description)
        }

        draft.profileJoinTargets = [first, second]
        draft.extent = .toFace
        draft.endFace = .face(second, "face/end")
        XCTAssertFalse(draft.canCaptureProfileJoinTargets)
        XCTAssertThrowsError(try draft.profileJoinCaptureFeature(unit: .mm))
        XCTAssertThrowsError(try draft.feature(unit: .mm))
        draft.usesMultipleJoinTargets = false
        XCTAssertEqual(try draft.feature(unit: .mm).inputs, [.profile(profile), .target(first), .face(second, "face/end")])
    }
}
