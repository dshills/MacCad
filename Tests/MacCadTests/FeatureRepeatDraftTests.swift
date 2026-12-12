import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class FeatureRepeatDraftTests: XCTestCase {
    func testLinearRepeatPreservesOrderedStockAndNamedSignedSpacingAcrossAxes() throws {
        let source = CADID(), first = bodyVersion(), second = bodyVersion()
        var draft = ModelCommand(kind: .repeatFeature, amount: "")
        draft.repeatSource = source
        draft.repeatTargets = [second, first]
        let count = try ParameterFormula("copies", unit: .mm)
        let spacing = try ParameterFormula("signed_step", unit: .mm)
        let values: [String: ParameterValue] = ["copies": .init(kind: .number, value: 4),
                                                "signed_step": .init(kind: .length, value: -12.5)]
        draft = draft.usingParameters(values, expressions: [.init(field: .columns, formula: count),
                                                             .init(field: .columnSpacing, formula: spacing)])

        XCTAssertEqual(try draft.featureRepeatParameters(unit: .mm).spacing, -12.5)
        XCTAssertFalse(draft.accepts(.target))
        draft.setRepeatArrangement(.linearY)
        let feature = try draft.feature(unit: .mm)
        XCTAssertEqual(feature.inputs, [.featureSource(source), .target(second), .target(first)])
        XCTAssertEqual(feature.repeatTargets, [second, first])
        XCTAssertEqual(feature.repeatSourceID, source)
        XCTAssertEqual(feature.parameters, .repeatFeature(try .init(mode: .cut, arrangement: .linearY, count: 4, spacing: -12.5)))
        let expressions = Dictionary(uniqueKeysWithValues: feature.expressions.map { ($0.field, $0.formula) })
        XCTAssertEqual(expressions, [.rows: count, .rowSpacing: spacing])

        var reopened = ModelCommand(id: feature.id, kind: .repeatFeature, amount: "")
        reopened.loadFeatureRepeat(feature, unit: .inch)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        let input = try XCTUnwrap(ModelNumericInput(.rows, for: reopened, sketchSpace: .datum))
        XCTAssertEqual(input.bounds(at: 4), 2...32)
        XCTAssertNil(ModelNumericInput(.columns, for: reopened, sketchSpace: .datum))
    }

    func testCircularCenterPickRequiresConsentAndOnlyReplacesChangedAxis() throws {
        let source = CADID(), body = bodyVersion()
        let parameters = try FeatureRepeatParameters(mode: .join, arrangement: .circular, count: 6,
                                                     center: Point2(3, 4), sweep: -.pi)
        let feature = Feature(.repeatFeature(parameters), inputs: [.featureSource(source), .target(body)])
        let x = try ParameterFormula("center_x", unit: .mm), y = try ParameterFormula("center_y", unit: .mm)
        var draft = ModelCommand(id: feature.id, kind: .repeatFeature, amount: "")
        draft.loadFeatureRepeat(feature, unit: .mm)
        draft = draft.usingParameters(["center_x": .init(kind: .length, value: 3), "center_y": .init(kind: .length, value: 4)],
                                      expressions: [.init(field: .patternCenterX, formula: x), .init(field: .patternCenterY, formula: y)])
        XCTAssertEqual(try draft.featureRepeatParameters(unit: .mm), parameters)
        XCTAssertTrue(draft.repeatCenterHasExpressions)
        draft.placeRepeatCenter(Point2(10, 4), unit: .mm)
        XCTAssertEqual(try draft.featureRepeatParameters(unit: .mm), parameters)

        draft.allowsRepeatLiteralPlacement = true
        draft.placeRepeatCenter(Point2(10, 4), unit: .mm)
        let shifted = try draft.feature(unit: .mm)
        XCTAssertFalse(draft.allowsRepeatLiteralPlacement)
        XCTAssertTrue(draft.repeatCenterHasExpressions)
        XCTAssertEqual(shifted.expressions, [.init(field: .patternCenterY, formula: y)])
        XCTAssertEqual(shifted.parameters, .repeatFeature(try .init(mode: .join, arrangement: .circular, count: 6,
                                                                   center: Point2(10, 4), sweep: -.pi)))
    }

    func testMissingSourceDuplicateStockAndOutOfRangeCountReachTheirFields() throws {
        var draft = ModelCommand(kind: .repeatFeature, amount: "")
        let body = bodyVersion()
        draft.repeatTargets = [body]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.profile])
        }
        draft.repeatSource = CADID()
        draft.repeatTargets.append(BodyVersion(body.bodyId, CADID()))
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.target])
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, body.bodyId.description)
        }
        draft.repeatTargets.removeLast()
        draft.patternColumns = "33"
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.columns])
        }
    }

    private func bodyVersion() -> BodyVersion { BodyVersion(CADID(), CADID()) }
}
