import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchPlaneHoleDraftTests: XCTestCase {
    func testPlaneDrillingRetainsOrderedStockAndNamedPointedBlindDepth() throws {
        let layout = CADID(), first = bodyVersion(), second = bodyVersion()
        let centers = [CADID(), CADID()]
        var draft = makeDraft(layout: layout, centers: centers)
        draft.sketchHoleTargets = [second, first]
        draft.hole?.sketchDirection = .reverse
        draft.hole?.usesDrillPoint = true
        let depth = try ParameterFormula("drill_depth", unit: .inch)
        let values: [String: ParameterValue] = ["drill_depth": .init(kind: .length, value: 12)]
        draft = draft.usingParameters(values, expressions: [.init(field: .blindDepth, formula: depth)])

        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(feature.inputs, [.target(second), .target(first), .profile(layout)])
        XCTAssertEqual(feature.holeTargets, [second, first])
        XCTAssertEqual(draft.holeTargetVersions, [second, first])
        XCTAssertTrue(feature.isSketchPlaneHole)
        XCTAssertFalse(draft.isScopedHole)
        XCTAssertTrue(hole.multipleTargets)
        XCTAssertEqual(hole.sketchDirection, .reverse)
        XCTAssertEqual(hole.sketchCenters, centers)
        XCTAssertEqual(hole.depth, .blind(12))
        XCTAssertEqual(try XCTUnwrap(hole.drillPointAngle), 118 / 180 * .pi, accuracy: 1e-12)
        XCTAssertEqual(feature.expressions, [.init(field: .blindDepth, formula: depth)])

        var reopened = ModelCommand(id: feature.id, kind: .hole, amount: "")
        reopened.hole = HoleCommandDraft(hole, support: .profile(layout), unit: .inch, layoutSketch: layout)
        reopened.loadHoleScope(feature)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
    }

    func testSingleStockUsesNoFaceAndLayoutReplacementDiscardsOnlyOldCenters() throws {
        let layout = CADID(), center = CADID(), stock = bodyVersion()
        var draft = makeDraft(layout: layout, centers: [center])
        draft.sketchHoleTargets = [stock]
        draft.hole?.depthKind = .throughAll
        let refreshed = SketchFrame(.yz).offsetAlongNormal(by: 18)
        draft.hole?.setSketchPlaneLayout(layout, frame: refreshed)
        XCTAssertEqual(draft.hole?.sketchCenters, [center])
        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(feature.inputs, [.target(stock), .profile(layout)])
        XCTAssertEqual(hole.frame, refreshed)
        XCTAssertEqual(hole.depth, .throughAll)
        XCTAssertFalse(hole.multipleTargets)

        let replacement = CADID()
        draft.hole?.setSketchPlaneLayout(replacement, frame: SketchFrame(.xz))
        XCTAssertEqual(draft.hole?.support, .profile(replacement))
        XCTAssertEqual(draft.hole?.layoutFrame, SketchFrame(.xz))
        XCTAssertEqual(draft.hole?.sketchCenters, [])
        let replacementCenter = CADID()
        draft.hole?.sketchCenters = [replacementCenter]
        XCTAssertEqual(try draft.feature(unit: .mm).inputs, [.target(stock), .profile(replacement)])
    }

    func testInvalidStockAndFaceOnlyModesReportFields() throws {
        let stock = bodyVersion()
        var draft = makeDraft(layout: CADID(), centers: [CADID()])
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.target])
        }
        draft.sketchHoleTargets = [stock, BodyVersion(stock.bodyId, CADID())]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, stock.bodyId.description)
        }
        draft.sketchHoleTargets = [stock]
        draft.hole?.depthKind = .toFace
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.endFace])
        }
        draft.hole?.depthKind = .blind
        draft.hole?.entrance = .counterbore
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceDiameter])
        }
    }

    func testGuideUsesSignedSketchPlaneAxisAndFaceGuideAddsNoArrows() throws {
        let layout = CADID(), center = Point2(6, 9)
        var draft = makeDraft(layout: layout, centers: [CADID()])
        let frame = try XCTUnwrap(draft.hole?.layoutFrame)
        let forward = try XCTUnwrap(draft.holePlacementGuide(unit: .mm, sketchCenters: [center]))
        draft.hole?.sketchDirection = .reverse
        let reverse = try XCTUnwrap(draft.holePlacementGuide(unit: .mm, sketchCenters: [center]))
        XCTAssertEqual(forward.directionLines.count, 10)
        XCTAssertEqual(forward.directionLines[0], frame.world(center))
        XCTAssertGreaterThan(simd_dot(forward.directionLines[1] - forward.directionLines[0], frame.normal), 0)
        XCTAssertLessThan(simd_dot(reverse.directionLines[1] - reverse.directionLines[0], frame.normal), 0)

        let entry = bodyVersion()
        draft.hole = HoleCommandDraft(frame: frame, support: .face(entry, "face/entry"), unit: .mm)
        let faceGuide = try XCTUnwrap(draft.holePlacementGuide(unit: .mm))
        XCTAssertTrue(faceGuide.directionLines.isEmpty)
    }

    private func bodyVersion() -> BodyVersion { BodyVersion(CADID(), CADID()) }

    private func makeDraft(layout: CADID, centers: [CADID]) -> ModelCommand {
        var draft = ModelCommand(kind: .hole, amount: "")
        draft.hole = HoleCommandDraft(sketchLayout: layout, frame: SketchFrame(.yz), unit: .mm)
        draft.hole?.sketchCenters = centers
        return draft
    }
}
