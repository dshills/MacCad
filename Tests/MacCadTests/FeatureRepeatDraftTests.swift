import CoreGraphics
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class FeatureRepeatDraftTests: XCTestCase {
    func testArrangementSweepUnwrapsBothWaysAndClampsAtOneTurn() throws {
        let frame = SketchFrame(.xz)
        let outline = SketchEntity(.circle(center: Point2(20, 0), radius: 2))
        for sign in [-1.0, 1.0] {
            let circle = try CircularCutPattern(count: 4, center: .zero, sweep: sign * .pi * 175 / 180)
            let layout = SketchPatternLayout(profile: CADID(), frame: frame, entities: [outline], pattern: .circular(circle))
            let diagram = try XCTUnwrap(RepeatArrangementDiagram(layout: layout, arrangement: .circular))
            let projection = diagram.projection(in: CGSize(width: 400, height: 180))
            func pointer(_ degrees: Double) -> CGPoint {
                let angle = sign * degrees / 180 * .pi
                return projection.screen(20 * Point2(cos(angle), sin(angle)))
            }
            var drag = RepeatArrangementDiagram.Drag(handle: .sweep, down: pointer(175), projection: projection, diagram: diagram)
            for degrees in [210.0, 290, 350, 385] {
                let edit = drag.update(at: pointer(degrees))
                XCTAssertEqual(try XCTUnwrap(edit.values.first), sign * min(360, degrees) / 180 * .pi, accuracy: 1e-9)
            }
            XCTAssertEqual(try XCTUnwrap(drag.update(at: pointer(365)).values.first), sign * 340 / 180 * .pi, accuracy: 1e-9)
        }
    }

    func testLinearRepeatPreservesOrderedStockAndNamedSignedSpacingAcrossAxes() throws {
        let source = CADID(), first = bodyVersion(), second = bodyVersion()
        var draft = ModelCommand(kind: .repeatFeature, amount: "")
        draft.repeatSource = source
        draft.repeatTargets = [second, first]
        let count = try ParameterFormula("copies", unit: .mm)
        let spacing = try ParameterFormula("signed_step", unit: .mm)
        let angle = try ParameterFormula("tilt", unit: .mm)
        let values: [String: ParameterValue] = ["copies": .init(kind: .number, value: 4),
                                                "tilt": .init(kind: .angle, value: -.pi / 6),
                                                "signed_step": .init(kind: .length, value: -12.5)]
        draft = draft.usingParameters(values, expressions: [.init(field: .columns, formula: count),
                                                             .init(field: .gridAngle, formula: angle),
                                                             .init(field: .columnSpacing, formula: spacing)])

        XCTAssertEqual(try draft.featureRepeatParameters(unit: .mm).spacing, -12.5)
        XCTAssertFalse(draft.accepts(.target))
        draft.setRepeatArrangement(.linearY)
        let feature = try draft.feature(unit: .mm)
        XCTAssertEqual(feature.inputs, [.featureSource(source), .target(second), .target(first)])
        XCTAssertEqual(feature.repeatTargets, [second, first])
        XCTAssertEqual(feature.repeatSourceID, source)
        XCTAssertEqual(feature.parameters, .repeatFeature(try .init(mode: .cut, arrangement: .linearY, count: 4,
                                                                    spacing: -12.5, gridAngle: -.pi / 6)))
        let expressions = Dictionary(uniqueKeysWithValues: feature.expressions.map { ($0.field, $0.formula) })
        XCTAssertEqual(expressions, [.rows: count, .rowSpacing: spacing, .gridAngle: angle])

        var reopened = ModelCommand(id: feature.id, kind: .repeatFeature, amount: "")
        reopened.loadFeatureRepeat(feature, unit: .inch)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        let input = try XCTUnwrap(ModelNumericInput(.rows, for: reopened, sketchSpace: .datum))
        XCTAssertEqual(input.bounds(at: 4), 2...32)
        XCTAssertNil(ModelNumericInput(.columns, for: reopened, sketchSpace: .datum))
        reopened.setRepeatArrangement(.circular)
        XCTAssertNil(ModelNumericInput(.gridAngle, for: reopened, sketchSpace: .datum))
        XCTAssertEqual(try reopened.feature(unit: .inch).expressions.map(\.field), [.instances])
        reopened.setRepeatArrangement(.linearY)
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
    }

    func testAngledRepeatProjectsDragAlongGridAndKeepsAngleFormula() throws {
        let outline = SketchEntity(.circle(center: Point2(-8, 3), radius: 2))
        let values: [String: ParameterValue] = ["lean": .init(kind: .angle, value: .pi / 4)]
        for arrangement in [FeatureRepeatParameters.Arrangement.linearX, .linearY] {
            let parameters = try FeatureRepeatParameters(mode: .cut, arrangement: arrangement, count: 4,
                                                          spacing: -10, gridAngle: .pi / 4)
            let feature = Feature(.repeatFeature(parameters), inputs: [.featureSource(CADID()), .target(bodyVersion())])
            var draft = ModelCommand(id: feature.id, kind: .repeatFeature, amount: "")
            draft.loadFeatureRepeat(feature, unit: .inch)
            XCTAssertEqual(try draft.feature(unit: .inch), feature)
            draft = draft.usingParameters(values)
            draft.gridAngle = "lean"
            let layout = SketchPatternLayout(profile: CADID(), frame: SketchFrame(.xz),
                                             entities: [outline], pattern: parameters.cutPattern)
            let diagram = try XCTUnwrap(RepeatArrangementDiagram(layout: layout, arrangement: arrangement))
            let projection = diagram.projection(in: CGSize(width: 400, height: 170))
            let axis = simd_normalize(Point2(arrangement == .linearX ? 1 : -1, 1))
            let down = diagram.handlePosition(.spacing, values: diagram.values)
            XCTAssertLessThan(simd_distance(down, diagram.anchor - 10 * axis), 1e-10)
            let last = diagram.transform(at: 3, values: diagram.values)(diagram.anchor)
            XCTAssertLessThan(simd_distance(last, diagram.anchor - 30 * axis), 1e-10)
            var drag = RepeatArrangementDiagram.Drag(handle: .spacing, down: projection.screen(down),
                                                      projection: projection, diagram: diagram)
            let cursor = diagram.anchor + 7 * axis + 3 * Point2(-axis.y, axis.x)
            draft.placeRepeatArrangement(drag.update(at: projection.screen(cursor)), unit: .inch)
            let adjusted = try draft.feature(unit: .inch)
            XCTAssertEqual(adjusted.expressions.map(\.field), [.gridAngle])
            guard case .repeatFeature(let repeatFeature) = adjusted.parameters else { return XCTFail() }
            XCTAssertEqual(repeatFeature.spacing, 7, accuracy: 1e-10)
            let inline = InlineSolidDimension.fields(of: adjusted.parameters)
            XCTAssertEqual(try XCTUnwrap(inline.first { $0.0 == .gridAngle }?.2), .pi / 4, accuracy: 1e-12)
        }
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
