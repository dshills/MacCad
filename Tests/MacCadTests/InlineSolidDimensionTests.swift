import AppKit
import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class InlineSolidDimensionTests: XCTestCase {
    func testSheetKeyholeDefaultsAndSuggestedPunchRespectHeadPosition() throws {
        var draft = SheetMetalDraft()
        let stock = try draft.parameters(thickness: 1, unit: .mm)
        var punch = SheetMetalDraft.Punch(stock.suggestedPunch(), unit: .mm)
        punch.kind = .window
        punch.windowWidth = "window_size"
        punch.kind = .keyhole
        punch.along = "2.5" // Fits at the start because the neck extends only toward the end.
        draft.punches = [punch]
        let sheet = try draft.parameters(thickness: 1, unit: .mm), next = sheet.suggestedPunch()
        XCTAssertEqual(next.kind, .keyhole); XCTAssertEqual(next.along, 2.5)
        XCTAssertEqual(next.windowWidth, 2); XCTAssertEqual(next.centerDistance, 4)
        draft.punches.append(.init(next, unit: .mm))
        XCTAssertEqual(try draft.parameters(thickness: 1, unit: .mm).cutouts.count, 2)
        draft.punches[0].kind = .window
        XCTAssertEqual(draft.punches[0].windowWidth, "window_size")
    }

    func testSheetKeyholePunchKeepsDimensionsAndFormulasAcrossUnits() throws {
        let values: [String: ParameterValue] = [
            "head": .init(kind: .length, value: 8), "shank": .init(kind: .length, value: 4),
            "travel": .init(kind: .length, value: 7), "angle": .init(kind: .angle, value: .pi / 6)
        ]
        var draft = ModelCommand(kind: .sheetMetal, amount: "1 mm").usingParameters(values)
        draft.sheet.firstRun = "60"
        var punch = SheetMetalDraft.Punch(.init(run: 1, along: 45, across: 30, diameter: 4), unit: .mm)
        punch.kind = .keyhole
        punch.diameter = "head"
        punch.windowWidth = "shank"
        punch.span = "travel"
        punch.rotation = "angle"
        punch.circular = true
        punch.centerAlong = "30"
        punch.centerAcross = "30"
        punch.rotateCopies = true
        draft.sheet.punches = [punch]
        let feature = try draft.feature(unit: .mm)
        guard case .sheetMetal(let sheet) = feature.parameters else { return XCTFail("Expected a punched sheet.") }
        XCTAssertEqual(Set(feature.expressions.map(\.field)), [
            .punchDiameter(punch.id), .punchWidth(punch.id), .punchSpan(punch.id), .punchRotation(punch.id)
        ])
        XCTAssertEqual(sheet.cutouts.count, 4)
        XCTAssertTrue(sheet.cutouts.allSatisfy { $0.kind == .keyhole && $0.windowLength == nil })
        var edit = ModelCommand(id: feature.id, kind: .sheetMetal, amount: "1 mm")
        edit.sheet = SheetMetalDraft(sheet, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try edit.feature(unit: .inch), feature)
        edit.sheet.punches[0].kind = .round
        XCTAssertEqual(try edit.feature(unit: .inch).expressions.map(\.field), [.punchDiameter(punch.id)])
        edit.sheet.punches[0].kind = .keyhole
        edit.sheet.punches[0].windowWidth = "0.2 in"
        let resized = try edit.resolvedSheet(unit: .inch)
        XCTAssertFalse(resized.expressions.contains { $0.field == .punchWidth(punch.id) })
        XCTAssertEqual(try XCTUnwrap(resized.sheet.cutouts.last?.windowWidth), 5.08, accuracy: 1e-8)
    }

    func testStripSectionKeepsRoundDriversAndRestoresStripDimensionsAcrossUnits() throws {
        let values: [String: ParameterValue] = [
            "stock": .init(kind: .length, value: 3), "gauge": .init(kind: .length, value: 0.5),
            "nose": .init(kind: .length, value: 16), "opening": .init(kind: .length, value: 9),
            "ribbon": .init(kind: .length, value: 5), "foil": .init(kind: .length, value: 1.2)
        ]
        var draft = ModelCommand(kind: .helicalCoil, amount: "").usingParameters(values)
        draft.loadHelicalCoil(nil, unit: .mm)
        draft.setCoilSection(.tube, unit: .mm)
        draft[.coilWire] = "stock"
        draft[.coilWall] = "gauge"
        draft.setCoilTapered(true, unit: .mm)
        draft[.coilEndDiameter] = "nose"
        draft.setCoilVariablePitch(true, unit: .mm)
        draft[.coilEndPitch] = "opening"
        let tube = try draft.feature(unit: .mm)
        draft.setCoilSection(.strip, unit: .mm)
        XCTAssertTrue(try draft.feature(unit: .mm).expressions.isEmpty)
        for hidden in [ModelInputError.Field.coilWall, .coilEndDiameter, .coilEndPitch] {
            XCTAssertNil(ModelNumericInput(hidden, for: draft, sketchSpace: .datum))
        }
        draft[.coilWire] = "ribbon"
        draft[.coilStripThickness] = "foil"
        let feature = try draft.feature(unit: .mm)
        XCTAssertEqual(Set(feature.expressions.map(\.field)), [.coilWire, .coilStripThickness])
        guard case .helicalCoil(let strip) = feature.parameters else { return XCTFail("Expected a strip coil.") }
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(inline.first { $0.0 == .coilWire }?.1, "Strip Width")
        XCTAssertEqual(inline.first { $0.0 == .coilStripThickness }?.2, 1.2)
        draft.setCoilSection(.tube, unit: .mm)
        XCTAssertNil(ModelNumericInput(.coilStripThickness, for: draft, sketchSpace: .datum))
        XCTAssertEqual(try draft.feature(unit: .mm), tube)
        draft.setCoilSection(.strip, unit: .mm)
        XCTAssertEqual(try draft.feature(unit: .mm), feature)

        var edit = ModelCommand(id: feature.id, kind: .helicalCoil, amount: "")
        edit.loadHelicalCoil(strip, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(edit.coilSection, .strip); XCTAssertEqual(try edit.feature(unit: .inch), feature)
        let thickness = try XCTUnwrap(ModelNumericInput(.coilStripThickness, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(thickness.bounds(at: 1.2), 0.2...12)
        _ = try thickness.scrub(to: 1.5, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertEqual(try edit.resolvedHelicalCoil(unit: .inch).stripThickness, 1.5)
        XCTAssertNotNil(thickness.linkedExpression(in: edit, unit: .inch))
        edit.setCoilSection(.wire, unit: .inch)
        XCTAssertTrue(try edit.feature(unit: .inch).expressions.isEmpty)
    }

    func testSolidGridAngleKeepsDriverAcrossModesAndUnits() throws {
        let target = BodyVersion(CADID(), CADID())
        let values: [String: ParameterValue] = ["slope": .init(kind: .angle, value: .pi / 6)]
        var draft = ModelCommand(kind: .bodyPattern, target: target, amount: "").usingParameters(values)
        draft.loadPattern(nil, unit: .mm)
        draft.setPatternKind(.rectangular, unit: .mm)
        draft.patternColumns = "2"
        draft.patternRows = "2"
        draft.columnSpacing = "-12"
        draft.rowSpacing = "9"
        draft.gridAngle = "slope"
        let feature = try draft.feature(unit: .mm)
        guard case .bodyPattern(let body) = feature.parameters else { return XCTFail() }
        XCTAssertEqual(feature.expressions.map(\.field), [.gridAngle])
        var edit = ModelCommand(id: feature.id, kind: .bodyPattern, target: target, amount: "")
        edit.loadPattern(body.pattern, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(edit.gridAngle, "slope"); XCTAssertEqual(try edit.feature(unit: .inch), feature)
        edit.setPatternKind(.circular, unit: .inch)
        XCTAssertNil(ModelNumericInput(.gridAngle, for: edit, sketchSpace: .datum))
        XCTAssertTrue(try edit.feature(unit: .inch).expressions.isEmpty)
        edit.setPatternKind(.rectangular, unit: .inch)
        let angle = try XCTUnwrap(ModelNumericInput(.gridAngle, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(angle.kind, .angle); XCTAssertEqual(angle.bounds(at: 0), RectangularCutPattern.angleRange)
        _ = try angle.scrub(to: 0, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertNotNil(angle.linkedExpression(in: edit, unit: .inch))
        let straight = try edit.feature(unit: .inch)
        XCTAssertEqual(straight.expressions.map(\.field), [.gridAngle])
        let inline = InlineSolidDimension.fields(of: straight.parameters)
        XCTAssertEqual(try XCTUnwrap(inline.first { $0.0 == .gridAngle }?.2), 0, accuracy: 1e-12)
        edit.gridAngle = "361 deg"
        XCTAssertThrowsError(try edit.feature(unit: .inch)) { XCTAssertEqual(($0 as? ModelInputError)?.fields, [.gridAngle]) }
        for kind in [ModelCommand.Kind.extrude, .revolve] {
            var profile = ModelCommand(kind: kind, profile: CADID(), target: target, amount: kind == .revolve ? "90" : "2")
            profile.mode = .cut
            profile.revolveAxisSource = .sketchY
            profile.loadPattern(body.pattern, unit: .mm)
            profile = profile.usingParameters(values, expressions: feature.expressions)
            let cut = try profile.feature(unit: .mm)
            XCTAssertEqual(cut.expressions.map(\.field), [.gridAngle])
            let fields = InlineSolidDimension.fields(of: cut.parameters)
            XCTAssertEqual(try XCTUnwrap(fields.first { $0.0 == .gridAngle }?.2), .pi / 6, accuracy: 1e-12)
            profile.mode = .newBody
            XCTAssertNil(ModelNumericInput(.gridAngle, for: profile, sketchSpace: .datum))
        }
    }

    func testVariablePitchScrubPreservesLoopSeamAndLinkedEndPitchAcrossUnits() throws {
        let rail = SketchEntity(.circle(center: .zero, radius: 10)), sketch = SketchDraft(entities: [rail])
        let values: [String: ParameterValue] = ["gap": .init(kind: .length, value: 12)]
        var edit = ModelCommand(kind: .pathPattern, amount: "").usingParameters(values)
        edit.pathPatternEntity = rail.id
        edit.circularCount = "4"
        edit.omittedPathInstances = [4]
        edit.loadPathPitch(10, endPitch: 12, unit: .inch)
        edit[.pathEndPitch] = "gap"
        let metrics = try PathPatternMetrics(edit.pathPatternParameters(unit: .inch), in: sketch)
        XCTAssertEqual(metrics.remaining, 20 * .pi - 33, accuracy: 1e-10)
        let end = try XCTUnwrap(ModelNumericInput(.pathEndPitch, for: edit, sketchSpace: .datum, unit: .inch,
                                                   pathPitchLimit: metrics.maximumPitch))
        let limit = end.bounds(at: 12).upperBound
        _ = try end.scrub(to: limit, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertNotNil(end.linkedExpression(in: edit, unit: .inch))
        let adjusted = try PathPatternMetrics(edit.pathPatternParameters(unit: .inch), in: sketch)
        XCTAssertEqual(adjusted.remaining, 0.001, accuracy: 1e-10)
    }

    @MainActor func testHerringboneMirrorsTheFirstHalfAndKeepsAnAngleDriverThroughZero() throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        XCTAssertEqual(CommandSearch.Command.search("herringbone", in: doc).defaultCommand, .modeling(.spurGear))
        var draft = ModelCommand(kind: .spurGear, amount: "")
        draft.loadSpurGear(nil, unit: .mm)
        draft.setHerringbone(true, unit: .mm)
        XCTAssertEqual(try draft.resolvedSpurGear(unit: .mm).helixAngle, .pi / 9, accuracy: 1e-12)
        draft.setHerringbone(false, unit: .mm)
        XCTAssertEqual(try draft.resolvedSpurGear(unit: .mm).helixAngle, 0)

        draft = draft.usingParameters(["lean": .init(kind: .angle, value: 0)])
        draft[.gearHelix] = "lean"
        draft.amount = "100"
        draft.setHerringbone(true, unit: .mm)
        let feature = try draft.feature(unit: .mm)
        guard case .spurGear(let straight) = feature.parameters else { return XCTFail("Expected a gear.") }
        XCTAssertTrue(straight.herringbone); XCTAssertEqual(straight.helixAngle, 0)
        var edit = ModelCommand(id: feature.id, kind: .spurGear, amount: "")
        edit.loadSpurGear(straight, unit: .inch)
        edit = edit.usingParameters(["lean": .init(kind: .angle, value: -.pi / 6)], expressions: feature.expressions)
        XCTAssertEqual(edit[.gearHelix], "lean")
        let mirrored = try edit.resolvedSpurGear(unit: .inch)
        XCTAssertTrue(mirrored.herringbone); XCTAssertLessThan(mirrored.centerTwist, -.pi / 4)
        XCTAssertEqual(mirrored.faceTwist, 0)
        let angle = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        let maximum = angle.bounds(at: mirrored.helixAngle).upperBound
        XCTAssertEqual(maximum, atan(.pi * mirrored.pitchDiameter / (2 * mirrored.faceWidth)), accuracy: 1e-12)
        edit.setInternalGear(true, unit: .inch)
        let ring = try edit.resolvedSpurGear(unit: .inch)
        XCTAssertTrue(ring.herringbone); XCTAssertEqual(ring.helixAngle, mirrored.helixAngle)
        XCTAssertEqual(ring.centerTwist * ring.pitchDiameter, mirrored.centerTwist * mirrored.pitchDiameter, accuracy: 1e-12)
        XCTAssertEqual(ring.faceTwist, 0)
        edit.setHerringbone(false, unit: .inch)
        XCTAssertFalse(edit.herringbone)
        let ringAngle = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(ringAngle.bounds(at: 0).upperBound, atan(.pi * ring.pitchDiameter / (4 * ring.faceWidth)), accuracy: 1e-12)
        edit.setHerringbone(true, unit: .inch)
        XCTAssertEqual(try edit.resolvedSpurGear(unit: .inch), ring)
        edit.setInternalGear(false, unit: .inch)
        XCTAssertEqual(try edit.resolvedSpurGear(unit: .inch), mirrored)
        edit.setHerringbone(false, unit: .inch)
        XCTAssertThrowsError(try edit.resolvedSpurGear(unit: .inch)); XCTAssertEqual(edit[.gearHelix], "lean")
    }

    @MainActor func testHelixAngleKeepsItsDriverAcrossUnitsAndRingTypeChanges() throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let command = try XCTUnwrap(CommandSearch.Command.search("helical gear", in: doc).defaultCommand)
        XCTAssertEqual(command, .modeling(.spurGear))
        XCTAssertEqual(CommandSearch.Command.search("herringbone ring", in: doc).defaultCommand, command)
        command.run(in: doc)
        let values: [String: ParameterValue] = ["tooth_lean": .init(kind: .angle, value: .pi / 6)]
        var draft = try XCTUnwrap(doc.command).usingParameters(values)
        XCTAssertEqual(try draft.resolvedSpurGear(unit: .mm).helixAngle, 0)
        draft[.gearHelix] = "tooth_lean"
        let feature = try draft.feature(unit: .mm)
        guard case .spurGear(let gear) = feature.parameters else { return XCTFail("Expected a helical gear.") }
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(try XCTUnwrap(inline.first { $0.0 == .gearHelix }?.2), .pi / 6, accuracy: 1e-12)
        XCTAssertGreaterThan(gear.faceTwist, 0)

        var edit = ModelCommand(id: feature.id, kind: .spurGear, amount: "")
        edit.loadSpurGear(gear, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(edit[.gearHelix], "tooth_lean"); XCTAssertEqual(try edit.feature(unit: .inch), feature)
        let angle = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(angle.kind, .angle)
        XCTAssertEqual(angle.bounds(at: gear.helixAngle), SpurGearParameters.helixAngleRange)
        _ = try angle.scrub(to: -.pi / 6, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertNotNil(angle.linkedExpression(in: edit, unit: .inch))
        let left = try edit.feature(unit: .inch)
        XCTAssertEqual(try edit.resolvedSpurGear(unit: .inch).faceTwist, -gear.faceTwist, accuracy: 1e-12)
        edit.setInternalGear(true, unit: .inch)
        let ring = try edit.feature(unit: .inch)
        guard case .spurGear(let internalGear) = ring.parameters else { return XCTFail("Expected a ring gear.") }
        XCTAssertTrue(internalGear.isInternal); XCTAssertLessThan(internalGear.faceTwist, 0)
        XCTAssertEqual(ring.expressions, left.expressions)
        let ringFields = InlineSolidDimension.fields(of: ring.parameters)
        XCTAssertEqual(try XCTUnwrap(ringFields.first { $0.0 == .gearHelix }?.2), -.pi / 6, accuracy: 1e-12)
        XCTAssertFalse(ringFields.contains { $0.0 == .gearBore || $0.0 == .gearProfileShift })
        var reopened = ModelCommand(id: ring.id, kind: .spurGear, amount: "")
        reopened.loadSpurGear(internalGear, unit: .mm)
        reopened = reopened.usingParameters(values, expressions: ring.expressions)
        XCTAssertEqual(try reopened.feature(unit: .mm), ring)
        let ringInput = try XCTUnwrap(ModelNumericInput(.gearHelix, for: reopened, sketchSpace: .datum, unit: .mm))
        _ = try ringInput.scrub(to: .pi / 9, unit: .mm, gesture: nil, previous: nil, in: &reopened)
        XCTAssertNotNil(ringInput.linkedExpression(in: reopened, unit: .mm))
        XCTAssertEqual(try reopened.resolvedSpurGear(unit: .mm).helixAngle, .pi / 9, accuracy: 1e-12)
        edit.setInternalGear(false, unit: .inch)
        XCTAssertEqual(try edit.feature(unit: .inch), left)

        edit.amount = "100 mm"
        XCTAssertThrowsError(try edit.resolvedSpurGear(unit: .inch))
        let narrow = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        let limit = narrow.bounds(at: gear.helixAngle).lowerBound
        _ = try narrow.scrub(to: limit, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertEqual(try edit.resolvedSpurGear(unit: .inch).faceTwist, -.pi / 2, accuracy: 1e-10)
    }

    func testProfileShiftDrivesSmallPinionBoreAndStaysUnitlessWhenEditing() throws {
        let values: [String: ParameterValue] = ["pinion_shift": .init(kind: .number, value: 0.35)]
        var draft = ModelCommand(kind: .spurGear, amount: "").usingParameters(values)
        draft.loadSpurGear(nil, unit: .mm)
        let teeth = try XCTUnwrap(ModelNumericInput(.gearTeeth, for: draft, sketchSpace: .datum))
        XCTAssertEqual(teeth.bounds(at: 24), 12...60)
        draft[.gearTeeth] = "12"
        XCTAssertThrowsError(try draft.resolvedSpurGear(unit: .mm))
        draft[.gearProfileShift] = "pinion_shift"
        let feature = try draft.feature(unit: .mm)
        guard case .spurGear(let pinion) = feature.parameters else { return XCTFail("Expected a shifted pinion.") }
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(inline.first { $0.0 == .gearProfileShift }?.2, 0.35)

        var edit = ModelCommand(id: feature.id, kind: .spurGear, amount: "")
        edit.loadSpurGear(pinion, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(edit[.gearProfileShift], "pinion_shift"); XCTAssertEqual(try edit.feature(unit: .inch), feature)
        let shift = try XCTUnwrap(ModelNumericInput(.gearProfileShift, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(shift.kind, .number); XCTAssertEqual(shift.bounds(at: 0.35), -0.5...0.5)
        _ = try shift.scrub(to: 0.4, unit: .inch, gesture: nil, previous: nil, in: &edit)
        let bore = try XCTUnwrap(ModelNumericInput(.gearBore, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(bore.bounds(at: 10).upperBound, 20.4, accuracy: 1e-10)
        let shifted = try edit.feature(unit: .inch)
        let updated = edit.usingParameters(["pinion_shift": .init(kind: .number, value: 0.4)], expressions: shifted.expressions)
        XCTAssertEqual(try updated.resolvedSpurGear(unit: .inch).profileShift, 0.45, accuracy: 1e-12)

        edit.setInternalGear(true, unit: .inch)
        XCTAssertNil(ModelNumericInput(.gearProfileShift, for: edit, sketchSpace: .datum))
        let ring = try edit.feature(unit: .inch)
        XCTAssertFalse(ring.expressions.contains { $0.field == .gearProfileShift })
        XCTAssertFalse(InlineSolidDimension.fields(of: ring.parameters).contains { $0.0 == .gearProfileShift })
        edit.setInternalGear(false, unit: .inch)
        XCTAssertEqual(try edit.feature(unit: .inch), shifted)
    }

    func testSwitchingToRingGearFindsAValidToothCountWithoutReplacingADriver() throws {
        var draft = ModelCommand(kind: .spurGear, amount: "")
            .usingParameters(["teeth_count": .init(kind: .number, value: 32)])
        draft.loadSpurGear(nil, unit: .mm)
        draft[.gearTeeth] = "32"
        draft[.gearPressure] = "15"
        draft.setInternalGear(true, unit: .mm)
        XCTAssertEqual(try draft.resolvedSpurGear(unit: .mm).teeth, 59)
        draft.setInternalGear(false, unit: .mm)
        XCTAssertEqual(draft[.gearTeeth], "32")
        draft[.gearTeeth] = "teeth_count"
        draft.setInternalGear(true, unit: .mm)
        XCTAssertEqual(draft[.gearTeeth], "teeth_count"); XCTAssertThrowsError(try draft.resolvedSpurGear(unit: .mm))
        draft[.gearTeeth] = "60"
        draft.setInternalGear(false, unit: .mm)
        XCTAssertEqual(draft[.gearTeeth], "60")
    }

    func testPinionAndRackShareAnAngleAcrossUnitsAndKeepIndependentScrubOffsets() throws {
        let values: [String: ParameterValue] = ["mesh_angle": .init(kind: .angle, value: .pi / 9)]
        var pinion = ModelCommand(kind: .spurGear, amount: "").usingParameters(values)
        pinion.loadSpurGear(nil, unit: .mm)
        pinion[.gearTeeth] = "32"
        pinion[.gearModule] = "2"
        pinion[.gearPressure] = "mesh_angle"
        var rack = ModelCommand(kind: .gearRack, amount: "").usingParameters(values)
        rack.loadGearRack(nil, unit: .mm)
        rack[.gearModule] = "2"
        rack[.gearPressure] = "mesh_angle"
        let gearFeature = try pinion.feature(unit: .mm), rackFeature = try rack.feature(unit: .mm)
        guard case .spurGear(let gear) = gearFeature.parameters,
              case .gearRack(let rail) = rackFeature.parameters else { return XCTFail("Expected rack and pinion.") }

        pinion.loadSpurGear(gear, unit: .inch)
        rack.loadGearRack(rail, unit: .inch)
        let changed: [String: ParameterValue] = ["mesh_angle": .init(kind: .angle, value: .pi / 8)]
        pinion = pinion.usingParameters(changed, expressions: gearFeature.expressions)
        rack = rack.usingParameters(changed, expressions: rackFeature.expressions)
        for draft in [pinion, rack] {
            XCTAssertEqual(draft[.gearPressure], "mesh_angle")
            let fields = InlineSolidDimension.fields(of: try draft.feature(unit: .inch).parameters)
            XCTAssertEqual(try XCTUnwrap(fields.first { $0.0 == .gearPressure }?.2), .pi / 8, accuracy: 1e-12)
        }
        let pressure = try XCTUnwrap(ModelNumericInput(.gearPressure, for: rack, sketchSpace: .datum, unit: .inch))
        _ = try pressure.scrub(to: 24 * .pi / 180, unit: .inch, gesture: nil, previous: nil, in: &rack)
        let edited = try rack.feature(unit: .inch)
        rack = rack.usingParameters(values, expressions: edited.expressions)
        XCTAssertEqual(try rack.resolvedGearRack(unit: .inch).pressureAngleRadians, 21.5 * .pi / 180, accuracy: 1e-10)
        XCTAssertEqual(try pinion.resolvedSpurGear(unit: .inch).pressureAngleRadians, .pi / 8, accuracy: 1e-12)
    }

    @MainActor func testRackHelixUsesThePinionSignAndUpdatesTheBackingAcrossUnits() throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        XCTAssertEqual(CommandSearch.Command.search("herringbone rack", in: doc).defaultCommand, .modeling(.gearRack))
        let lean: Double = atan(0.5)
        let values: [String: ParameterValue] = ["mesh_lean": .init(kind: .angle, value: lean)]
        var draft = ModelCommand(kind: .gearRack, amount: "").usingParameters(values)
        draft.loadGearRack(nil, unit: .mm)
        draft.amount = "12"
        draft[.rackTravel] = "3"
        draft[.rackLeftExtension] = "2"
        draft[.rackRightExtension] = "4"
        let straight = try draft.resolvedGearRack(unit: .mm)
        draft[.gearHelix] = "mesh_lean"
        draft.setHerringbone(true, unit: .mm)
        let feature = try draft.feature(unit: .mm)
        guard case .gearRack(let rack) = feature.parameters else { return XCTFail("Expected a gear rack.") }
        let pinion = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 12, helixAngle: lean, herringbone: true)
        XCTAssertEqual(rack.spanShift, pinion.centerTwist * pinion.pitchDiameter / 2, accuracy: 1e-10)
        XCTAssertEqual(rack.leftEnd, straight.leftEnd)
        XCTAssertEqual(rack.rightEnd, straight.rightEnd + 3, accuracy: 1e-10)
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(try XCTUnwrap(inline.first { $0.0 == .gearHelix }?.2), lean, accuracy: 1e-12)

        var edit = ModelCommand(id: feature.id, kind: .gearRack, amount: "")
        edit.loadGearRack(rack, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try edit.feature(unit: .inch), feature)
        let angle = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        _ = try angle.scrub(to: -lean, unit: .inch, gesture: nil, previous: nil, in: &edit)
        XCTAssertNotNil(angle.linkedExpression(in: edit, unit: .inch))
        edit.setHerringbone(false, unit: .inch)
        let skewed = try edit.resolvedGearRack(unit: .inch)
        XCTAssertEqual(skewed.spanShift, -6, accuracy: 1e-10)
        XCTAssertEqual(skewed.leftEnd, straight.leftEnd - 6, accuracy: 1e-10)
        XCTAssertEqual(skewed.rightEnd, straight.rightEnd)
        XCTAssertEqual(skewed.length, straight.length + 6, accuracy: 1e-10)
        edit.amount = "200 mm"
        let wide = try XCTUnwrap(ModelNumericInput(.gearHelix, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(wide.bounds(at: -lean), GearRackParameters.helixAngleRange)
    }

}

final class InlineSolidDimensionPartBTests: XCTestCase {
    func testGearRackExtensionsScrubIndependentlyAndKeepToothCenterAcrossUnits() throws {
        let values: [String: ParameterValue] = ["mount": .init(kind: .length, value: 12)]
        var draft = ModelCommand(kind: .gearRack, amount: "").usingParameters(values)
        draft.loadGearRack(nil, unit: .mm)
        draft[.rackTravel] = "7 mm"
        let teeth = try draft.resolvedGearRack(unit: .mm)
        draft[.rackLeftExtension] = "mount"
        draft[.rackRightExtension] = "mount / 2"
        let feature = try draft.feature(unit: .mm)
        guard case .gearRack(let rack) = feature.parameters else { return XCTFail("Expected a gear rack.") }
        let inline = Dictionary(uniqueKeysWithValues: InlineSolidDimension.fields(of: feature.parameters).map { ($0.0, $0.2) })
        XCTAssertEqual(inline[.rackLeftExtension], 12); XCTAssertEqual(inline[.rackRightExtension], 6)
        var edit = ModelCommand(id: feature.id, kind: .gearRack, amount: "")
        edit.loadGearRack(rack, unit: .inch)
        edit = edit.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try edit.feature(unit: .inch), feature)
        let left = try XCTUnwrap(ModelNumericInput(.rackLeftExtension, for: edit, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(left.bounds(at: 12), 0...1000)
        _ = try left.scrub(to: 14, unit: .inch, gesture: nil, previous: nil, in: &edit)
        let adjusted = try edit.feature(unit: .inch)
        let updated = edit.usingParameters(["mount": .init(kind: .length, value: 16)], expressions: adjusted.expressions)
        let result = try updated.resolvedGearRack(unit: .inch)
        XCTAssertEqual(result.leftEnd, teeth.leftEnd - 18, accuracy: 1e-10)
        XCTAssertEqual(result.rightEnd, teeth.rightEnd + 8, accuracy: 1e-10)
        XCTAssertEqual(result.length, teeth.toothedLength + 26, accuracy: 1e-10); XCTAssertEqual(result.travel, 7)
        edit[.rackRightExtension] = "-1 mm"
        XCTAssertThrowsError(try edit.feature(unit: .inch)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.rackRightExtension])
        }
    }

    func testGearRackScrubKeepsTravelFormulaAcrossUnits() throws {
        let values: [String: ParameterValue] = ["pitch_offset": .init(kind: .length, value: 4)]
        var draft = ModelCommand(kind: .gearRack, amount: "").usingParameters(values)
        draft.loadGearRack(nil, unit: .mm)
        draft[.gearTeeth] = "12"
        draft[.rackBase] = "3 mm * 2"
        draft[.rackTravel] = "pitch_offset"
        let travel = try XCTUnwrap(ModelNumericInput(.rackTravel, for: draft, sketchSpace: .datum))
        _ = try travel.scrub(to: -6, unit: .mm, gesture: nil, previous: nil, in: &draft)
        let feature = try draft.feature(unit: .mm)
        guard case .gearRack(let rack) = feature.parameters else { return XCTFail("Expected a gear rack.") }
        let inline = Dictionary(uniqueKeysWithValues: InlineSolidDimension.fields(of: feature.parameters).map { ($0.0, $0.2) })
        XCTAssertEqual(inline[.rackTravel], -6); XCTAssertEqual(inline[.rackBase], 6)

        var reopened = ModelCommand(id: feature.id, kind: .gearRack, amount: "")
        reopened.loadGearRack(rack, unit: .inch)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(reopened[.rackBase], "3 mm * 2"); XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        let moved = reopened.usingParameters(["pitch_offset": .init(kind: .length, value: 12)], expressions: feature.expressions)
        XCTAssertEqual(try moved.resolvedGearRack(unit: .inch).travel, 2)
    }

    func testSpurGearDraftRestoresToothThinningAndPhaseAcrossUnits() throws {
        let values: [String: ParameterValue] = ["pair_play": .init(kind: .length, value: 0.2),
                                                 "clocking": .init(kind: .angle, value: -.pi / 12)]
        var draft = ModelCommand(kind: .spurGear, amount: "").usingParameters(values)
        draft.loadSpurGear(nil, unit: .mm)
        draft[.gearThinning] = "pair_play / 2"
        draft[.gearPhase] = "clocking"
        let feature = try draft.feature(unit: .mm)
        guard case .spurGear(let gear) = feature.parameters else { return XCTFail("Expected a spur gear.") }
        let inline = Dictionary(uniqueKeysWithValues: InlineSolidDimension.fields(of: feature.parameters).map { ($0.0, $0.2) })
        XCTAssertEqual(try XCTUnwrap(inline[.gearThinning]), 0.1, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(inline[.gearPhase]), -.pi / 12, accuracy: 1e-12)

        var reopened = ModelCommand(id: feature.id, kind: .spurGear, amount: "")
        reopened.loadSpurGear(gear, unit: .inch)
        XCTAssertEqual(try reopened.resolvedSpurGear(unit: .inch), gear)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(reopened[.gearThinning], "pair_play / 2"); XCTAssertEqual(reopened[.gearPhase], "clocking")
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        reopened[.gearModule] = "1 mm"
        let thinning = try XCTUnwrap(ModelNumericInput(.gearThinning, for: reopened, sketchSpace: .datum, unit: .inch))
        XCTAssertEqual(thinning.bounds(at: 0.1), 0...0.25)
        reopened[.gearPhase] = "-45"
        XCTAssertEqual(try reopened.resolvedSpurGear(unit: .inch).phase, -.pi / 4, accuracy: 1e-12)
    }

    @MainActor func testSharedParameterAndFeatureFormulaPreviewRebuildDependentSolids() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        try await setParameters([
            try parameter("stock_thickness", "6 mm"),
            try parameter("shim_height", "stock_thickness / 2"), try parameter("alternate_depth", "9 mm")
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
        let bodyVersions = document.part.active, area = 600 - 4 * Double.pi

        document.selectFeature(stock.id)
        let dimension = try XCTUnwrap(document.inlineSolidDimensions.first { $0.field == .amount })
        XCTAssertEqual(dimension.featureID, stock.id); XCTAssertEqual(dimension.value, 6, accuracy: 1e-8)
        XCTAssertTrue(document.beginInlineSolidDimension(dimension))
        XCTAssertNil(document.inlineSolidDimensionDraft?.target); XCTAssertNil(document.previewInlineSolidDimension())
        XCTAssertFalse(document.canApplyInlineSolidDimension)

        document.setInlineDimensionTarget(.parameter("stock_thickness"))
        XCTAssertNil(document.inlineSolidDimensionDraft?.nudgedLength(increasing: true))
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
        XCTAssertNil(document.inlineSolidDimensionDraft); XCTAssertEqual(changed.revision, original.revision + 1)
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
        XCTAssertFalse(document.canApplyPreview); XCTAssertFalse(document.canApplyInlineSolidDimension)
        XCTAssertEqual(try volume(stock.id, in: document.displayPart), 3_600, accuracy: 1e-6)
        document.applyPreview()
        document.cancelEditing()
        XCTAssertNil(document.inlineSolidDimensionDraft); XCTAssertEqual(document.part.package.manifest, original)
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
        let service = geometry, history = makeHistory(geometry: service)
        try await setParameters([
            try parameter("locked_thickness", "6 mm"),
            try parameter("clearance", "1 mm"), try parameter("computed_allowance", "2 * clearance")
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
        let service = geometry, history = makeHistory(geometry: service)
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
}

private extension XCTestCase {
    func parameter(_ name: String, _ formula: String) throws -> DocumentParameter {
        try docParam(name, .length, formula)
    }

    @MainActor func drill(_ stock: EvaluatedBody, at point: SIMD3<Double>, depth: HoleParameters.Depth,
                          in history: PartHistory, geometry service: GeometryService) async throws -> Feature {
        let face = try await stock.topFace(at: point.z, geometry: service), offset = point - face.frame.origin
        let center = Point2(simd_dot(offset, face.frame.xDirection), simd_dot(offset, face.frame.yDirection))
        let hole = try HoleParameters(frame: face.frame, center: center, diameter: 4, depth: depth)
        return try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, face.key)], to: history)
    }

    @MainActor func edgeFinish(chamfer: Bool, at x: Double, in history: PartHistory) async throws -> (EvaluatedBody, Feature) {
        let (_, extrusion) = try await makeStock(in: history, size: Point2(30, 20), origin: Point2(x, 0), thickness: 10)
        let stock = try bodyFor(extrusion.id, in: history)
        let edge = try stock.edgeKey { points in
            points.count > 1 && points.allSatisfy { abs($0.x - x) < 1e-7 && abs($0.y) < 1e-7 }
        }
        return (stock, try await add(chamfer ? .chamfer(1) : .fillet(1), inputs: [.target(stock.version), .edge(stock.version, edge)], to: history))
    }

    func volume(_ body: CADID, in evaluation: PartEvaluation) throws -> Double {
        let active = try XCTUnwrap(evaluation.active[body])
        return try XCTUnwrap(evaluation.assembledBody(active)).scene.properties.volume
    }
}

extension InlineSolidDimensionPartBTests {
    @MainActor private func faceEdit(_ ordinal: UInt32, of body: EvaluatedBody, in document: SceneDocument) async throws -> DirectFaceEdit {
        let key = try XCTUnwrap(body.scene.mesh.faceReferences[ordinal])
        let pick = SceneDocument.Pick(kind: .face, version: body.version, key: key, meshOrdinal: ordinal)
        document.select(pick, additive: false, generation: document.viewportGeneration)
        await document.resolveFaceEdit()?.value
        return try XCTUnwrap(document.selectedFaceEdit)
    }

    @MainActor func testDirectFaceFollowsEqualBoresAndRetainedCapThroughLaterCuts() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (plate, stock) = try await makeStock(in: history, size: Point2(30, 20), thickness: 10)
        let first = try await drill(plate, at: SIMD3(10, 10, 10), depth: .blind(3), in: history, geometry: service)
        let second = try await drill(try bodyFor(first.id, in: history), at: SIMD3(20, 10, 10), depth: .throughAll, in: history, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let body = try XCTUnwrap(document.part.assembledBody(BodyVersion(plate.id, second.id)))
        let mesh = body.scene.mesh
        XCTAssertEqual(mesh.cylindricalFaceKeys.count, 2)
        func faceTools() throws -> SceneDocument.CanvasFaceTools {
            let target = try XCTUnwrap(document.selectedCanvasPartTarget)
            return try XCTUnwrap(document.canvasFaceTools(for: target))
        }
        for ordinal in mesh.cylindricalFaceKeys {
            let edit = try await faceEdit(ordinal, of: body, in: document)
            XCTAssertEqual(edit.dimension.featureID, edit.anchor.x < 15 ? first.id : second.id)
            XCTAssertEqual(edit.dimension.field, .diameter)
            let cylinder = try faceTools()
            XCTAssertEqual(cylinder.dimension?.featureID, edit.dimension.featureID)
            XCTAssertTrue(cylinder.actions.contains(.diameter))
            XCTAssertFalse(cylinder.actions.contains(.hole))
            XCTAssertFalse(cylinder.actions.contains(.sketch))
        }
        let previous = try faceTools()
        let top = try await body.topFace(at: 10, geometry: service)
        let depth = try await faceEdit(try XCTUnwrap(mesh.faceOrdinal(for: top.key)), of: body, in: document)
        XCTAssertEqual(depth.dimension.featureID, stock.id)
        XCTAssertEqual(try XCTUnwrap(depth.axis).z, 1, accuracy: 1e-7)
        XCTAssertFalse(document.runCanvasFaceTool(.diameter, from: previous))
        XCTAssertNil(document.localFaceEditor)
        let plane = try faceTools()
        XCTAssertTrue(plane.actions.contains(.hole))
        XCTAssertTrue(plane.actions.contains(.sketch))
        XCTAssertFalse(plane.actions.contains(.thread))
        XCTAssertTrue(document.runCanvasFaceTool(.dimension, from: plane))
        XCTAssertFalse(document.runCanvasFaceTool(.move, from: plane))
        let draft = try XCTUnwrap(document.inlineSolidDimensionDraft)
        XCTAssertEqual(draft.nudgedLength(increasing: true), document.unit.formatEditableLength(11))
        document.setInlineDimensionText("10 mm + 3 mm")
        XCTAssertNil(document.inlineSolidDimensionDraft?.nudgedLength(increasing: false))
        document.setInlineDimensionText("13 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        XCTAssertEqual(document.inlineComparisonMeshes(in: document.visibleGeometry).count, 1)
        XCTAssertEqual(try volume(plate.id, in: document.displayPart), 7800 - 64 * .pi, accuracy: 1e-6)
        document.comparesInlineGeometry = false
        XCTAssertTrue(document.inlineComparisonMeshes(in: document.visibleGeometry).isEmpty)
        document.setInlineDimensionText(draft.initialText)
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canApplyInlineSolidDimension)
        XCTAssertEqual(document.displayPart.evaluationID, document.part.evaluationID)
        document.cancelEditing()
        XCTAssertEqual(try volume(plate.id, in: document.part), 6000 - 52 * .pi, accuracy: 1e-6)
    }

    @MainActor func testDirectRadiusAndSketchDiameterDriveThePickedSolids() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 6))])
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)], to: history)
        let stock = try await add(Feature.extrude(sketch.id, distance: 10), to: history)
        let (block, finish) = try await edgeFinish(chamfer: false, at: 45, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let fillet = try XCTUnwrap(document.part.assembledBody(BodyVersion(block.id, finish.id)))
        let round = try await faceEdit(try XCTUnwrap(fillet.scene.mesh.filletFaceKeys.first), of: fillet, in: document)
        XCTAssertEqual(round.dimension.featureID, finish.id); XCTAssertEqual(round.dimension.title, "Radius")
        XCTAssertTrue(document.beginInlineSolidDimension(round.dimension))
        document.setInlineDimensionText("3 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertEqual(try volume(block.id, in: document.displayPart), 6000 - 90 * (1 - .pi / 4), accuracy: 1e-6)
        document.cancelEditing()
        let cylinder = try XCTUnwrap(document.part.assembledBody(try bodyFor(stock.id, in: history).version))
        let wall = try await faceEdit(try XCTUnwrap(cylinder.scene.mesh.cylindricalFaceKeys.first), of: cylinder, in: document)
        XCTAssertFalse(document.beginInlineSolidDimension(round.dimension))
        XCTAssertEqual(wall.dimension.value, 12, accuracy: 1e-7)
        document.select(wall.pick, additive: false, generation: document.viewportGeneration)
        await document.resolveFaceEdit(open: true)?.value
        XCTAssertEqual(document.inlineSolidDimensionDraft?.dimension.title, "Diameter")
        document.setInlineDimensionText("16 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "")
        document.applyInlineSolidDimension()
        XCTAssertEqual(try volume(cylinder.id, in: document.part), 640 * .pi, accuracy: 1e-6)
    }
}

extension InlineSolidDimensionPartBTests {
    @MainActor func testDragPlateCapPreviewsCounterboresWithoutCommitting() async throws {
        let (document, _) = try await openExampleDocument("02 Counterbored Mounting Plate.maccad")
        let controller = makeDocumentWindow(document, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true; window.alphaValue = 0; window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1470, height: 850)); window.orderBack(nil)
        defer { window.orderOut(nil); controller.close(); document.cancelOperations() }
        let host = try XCTUnwrap(window.contentView)
        try await waitUntil { document.solidViewport != nil && !document.isWorking }
        try await Task.sleep(for: .milliseconds(400))
        let viewport = try XCTUnwrap(document.solidViewport)
        viewport.update(increasedContrast: false, light: false)
        document.camera.zoom(-0.18, anchoredAt: .init(x: viewport.bounds.midX, y: viewport.bounds.midY), in: viewport.bounds.size)
        document.camera.pan(horizontal: 58, vertical: 50, viewport: viewport.bounds.size)
        let camera = document.camera
        func send(_ type: NSEvent.EventType, at xyz: SIMD3<Double>, clicks: Int = 1) throws {
            let size = viewport.bounds.size
            let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
            let p = try XCTUnwrap(camera.screenPoint(xyz, matrix: matrix, size: size))
            try viewport.sendMouse(type, at: viewport.localPoint(forScreen: p), in: window, clickCount: clicks)
        }
        let start = SIMD3<Double>(50, 26, 10), end = SIMD3<Double>(50, 26, 17)
        try send(.leftMouseDown, at: start)
        try send(.leftMouseUp, at: start)
        try await waitUntil { document.selectedFaceEdit != nil }
        let edit = try XCTUnwrap(document.selectedFaceEdit)
        XCTAssertEqual(edit.dimension.title, "Depth")
        host.layoutSubtreeIfNeeded()
        viewport.update(increasedContrast: false, light: false)
        try send(.leftMouseDown, at: start)
        try send(.leftMouseDragged, at: end)
        try await Task.sleep(for: .milliseconds(160))
        try send(.leftMouseUp, at: end)
        try await waitUntil { !document.isWorking }
        XCTAssertEqual(document.camera, camera)
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "Missing face drag preview")
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.maximum.z, 10, accuracy: 1e-5)
        XCTAssertEqual(try firstBody(in: document.displayPart).scene.properties.maximum.z, 17, accuracy: 0.02)
        document.cancelEditing()
        // Hit the far wall of the first counterbore, below the rim.
        try await Task.sleep(for: .milliseconds(250))
        viewport.update(increasedContrast: false, light: false)
        let wall = SIMD3<Double>(12 - 5 / sqrt(2.0), 12 + 5 / sqrt(2.0), 8.5)
        try send(.leftMouseDown, at: wall)
        try send(.leftMouseUp, at: wall)
        try await waitUntil { document.selectedFaceEdit?.dimension.field == .entranceDiameter }
        XCTAssertEqual(document.selectedFaceEdit?.dimension.field, .entranceDiameter)
        try send(.leftMouseDown, at: wall, clicks: 2)
        try send(.leftMouseUp, at: wall, clicks: 2)
        try await waitUntil { document.inlineSolidDimensionDraft != nil }
        XCTAssertEqual(document.inlineSolidDimensionDraft?.dimension.field, .entranceDiameter)
        document.setInlineDimensionText("14 mm")
        await document.previewInlineSolidDimension()?.value
        XCTAssertTrue(document.canApplyInlineSolidDimension, document.error ?? "Missing diameter preview")
        let original = try firstBody(in: document.part).scene.properties.volume
        let preview = try firstBody(in: document.displayPart).scene.properties.volume
        // All four entry seats widen, while the linked through bores stay intact.
        XCTAssertEqual(original - preview, 4 * 3 * (49 - 25) * Double.pi, accuracy: 1e-5)
        document.cancelEditing()
    }
}

extension InlineSolidDimensionPartBTests {
    @MainActor func testDepthAlignmentPreviewsOneNativeDriverAndRespectsScreenTolerance() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (_, first) = try await makeStock(in: history, thickness: 20, direction: .symmetric)
        let (_, second) = try await makeStock(in: history, origin: Point2(65, 0), thickness: 16.75)
        let doc = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { doc.cancelOperations() }
        let stock = try bodyFor(first.id, in: doc.part), target = try bodyFor(second.id, in: doc.part)
        let face = try await stock.topFace(at: 10, geometry: service)
        let edit = try await faceEdit(try XCTUnwrap(stock.scene.mesh.faceOrdinal(for: face.key)), of: stock, in: doc)
        XCTAssertTrue(doc.beginInlineSolidDimension(edit.dimension))
        let ruler = try XCTUnwrap(doc.inlineSolidDimensionDraft?.ruler)
        XCTAssertEqual(ruler.stops.count, 1)
        let stop = try XCTUnwrap(ruler.snap(33, pixelsPerUnit: 10))
        XCTAssertNil(ruler.snap(33, pixelsPerUnit: 15))
        XCTAssertEqual(stop.version, target.version)
        XCTAssertEqual(stop.depth, 33.5, accuracy: 1e-8)
        XCTAssertEqual(ruler.point(at: stop.depth).z, 16.75, accuracy: 1e-8)
        doc.snapInlineDimension(to: stop)
        await doc.previewInlineSolidDimension()?.value
        XCTAssertTrue(doc.canApplyInlineSolidDimension, doc.error ?? "Missing alignment preview")
        XCTAssertEqual(try bodyFor(first.id, in: doc.displayPart).scene.properties.maximum.z, 16.75, accuracy: 1e-6)
        XCTAssertEqual(try bodyFor(first.id, in: doc.part).scene.properties.maximum.z, 10, accuracy: 1e-6)
        doc.setInlineDimensionText("34 mm")
        XCTAssertNil(doc.inlineSolidDimensionDraft?.snapped)
        XCTAssertFalse(doc.canApplyInlineSolidDimension)
        doc.cancelEditing()

        let api = MacCadMCP(application: Application())
        let revision = doc.part.package.manifest.revision
        var request: MacCadMCP.Object = ["revision": revision, "operation": "alignDepth",
                                       "support": ["body": stock.id.description, "reference": face.key]]
        let list = try await api.editFace(.init(values: request), in: doc)
        let row = try XCTUnwrap((list["targets"] as? [MacCadMCP.Object])?.first)
        XCTAssertEqual(try XCTUnwrap(row["travelMM"] as? Double), 6.75, accuracy: 1e-8)
        request["alignmentFace"] = try XCTUnwrap(row["alignmentFace"])
        request["preview"] = true
        _ = try await api.editFace(.init(values: request), in: doc)
        XCTAssertEqual(doc.part.package.manifest.revision, revision)
        request["preview"] = false
        _ = try await api.editFace(.init(values: request), in: doc)
        XCTAssertEqual(try bodyFor(first.id, in: doc.part).scene.properties.minimum.z, -16.75, accuracy: 1e-6)
        XCTAssertEqual(try bodyFor(second.id, in: doc.part).scene.properties.minimum.z, 0, accuracy: 1e-6)
        XCTAssertEqual(doc.part.package.manifest.features.count, history.current.package.manifest.features.count)
        do {
            _ = try await api.editFace(.init(values: request), in: doc)
            XCTFail("An old revision must not reuse a snap target")
        } catch is MCPFailure {}
    }
}
