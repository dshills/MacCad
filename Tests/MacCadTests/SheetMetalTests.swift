import Foundation
import simd
import XCTest
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SheetMetalTests: XCTestCase {
    @MainActor func testCommandPreviewAndUnfoldPreserveMetricStockInInchDocument() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.beginCommand(.sheetMetal)
        await document.previewCommand { $0.sheet.bends[1].angle = "-90" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? ""); XCTAssertTrue(document.part.bodies.isEmpty)
        await document.applyCommand { _ in }
        let folded = try document.firstBody()
        document.editFeature(folded.version.featureId)
        await document.applyCommand { $0.sheet.flat = true }
        let blank = try document.firstBody()
        XCTAssertEqual(folded.id, blank.id)
        XCTAssertEqual(blank.scene.properties.maximum.x, 90 + 2.63 * Double.pi, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.y, 60, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.z, 1.5, accuracy: 1e-6)
    }

    @MainActor func testRemovingBendInInchesPreservesSurvivingMetricFormulasAndUndo() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        func dimensions(_ span: Int, _ angle: Int) throws -> [DocumentParameter] {
            try [.init(name: "span", kind: .length, formula: .init("\(span) mm", unit: .mm)),
                 .init(name: "fold", kind: .angle, formula: .init("\(angle) deg", unit: .mm)),
                 .init(name: "neutral", kind: .number, formula: .init("0.4", unit: .mm))]
        }
        document.applyParameters(try dimensions(30, 80), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        document.beginCommand(.sheetMetal)
        await document.applyCommand {
            $0.sheet.width = "span * 2"
            $0.sheet.radius = "span / 10"
            $0.sheet.kFactor = "neutral"
            $0.sheet.firstRun = "span"
            $0.sheet.bends[0].angle = "fold"
            $0.sheet.bends[0].run = "span / 2"
            $0.sheet.bends[1].angle = "-fold"
            $0.sheet.bends[1].radius = "span / 5"
            $0.sheet.bends[1].run = "span + 2"
        }
        let body = try document.firstBody()
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.editFeature(body.version.featureId)
        await document.applyCommand {
            XCTAssertEqual($0.sheet.bends[1].run, "span + 2"); XCTAssertEqual($0.sheet.bends[1].radius, "span / 5")
            $0.sheet.bends.removeFirst()
            $0.sheet.flat = true
        }
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        XCTAssertEqual(feature.expressions.first { $0.field == .sheetRun(1) }?.formula.lengthUnit, .mm)
        XCTAssertEqual(feature.expressions.first { $0.field == .sheetBend(0) }?.formula.text, "-fold")
        XCTAssertEqual(feature.expressions.first { $0.field == .sheetBendRadius(0) }?.formula.text, "span / 5")
        XCTAssertEqual(feature.expressions.count, 7)
        document.applyParameters(try dimensions(40, 60), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        let blank = try document.firstBody()
        XCTAssertEqual(blank.id, body.id)
        XCTAssertEqual(blank.scene.properties.maximum.x, 82 + 8.6 * .pi / 3, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.y, 80, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.x, 62 + 6.6 * 80 * .pi / 180, accuracy: 1e-6)
    }

    @MainActor func testOutsideLegsPreserveDimensionsAndCheckPunchesAgainstStraightStock() throws {
        func panel(_ runs: [Double], basis: SheetMetalParameters.RunBasis = .outside,
                   holes: [SheetMetalParameters.Punch] = []) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 2, kFactor: 0.43,
                runs: runs, bendDegrees: [90, -60], punches: holes, bendRadii: [nil, 4],
                bendDeductions: [3, 1.5], runBasis: basis)
        }
        let leg = 6 / sqrt(3.0), outside = try panel([20, 44, 18])
        let reference = try panel([16, 40 - leg, 18 - leg], basis: .tangent)
        XCTAssertEqual(outside.flatLength, 82 - 4.5, accuracy: 1e-10)
        for (a, b) in zip(outside.runs, reference.runs) { XCTAssertEqual(a, b, accuracy: 1e-10) }
        for (a, b) in zip(reference.outsideLengths, outside.runDimensions) { XCTAssertEqual(a, b, accuracy: 1e-10) }
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(outside)), outside)
        XCTAssertEqual(try SheetMetalDraft(outside, unit: .inch).parameters(thickness: 2, unit: .inch), outside)
        XCTAssertThrowsError(try panel([20, 7, 18]))
        let punch = SheetMetalParameters.Punch(run: 2, along: 38, across: 10, diameter: 4)
        XCTAssertThrowsError(try panel([20, 44, 18], holes: [punch]))
        XCTAssertNoThrow(try panel([20, 44, 18], basis: .tangent, holes: [punch]))
    }

    @MainActor func testPunchReferencesResolveBeforePatterningAndFollowChangesToBothBends() throws {
        typealias Punch = SheetMetalParameters.Punch
        let grid = Punch(run: 2, along: 12, across: 10, diameter: 3,
                         grid: .init(columns: 2, rows: 1, alongPitch: 8), alongFrom: .outsideStart)
        let ring = Punch(run: 2, along: 12, across: 12, diameter: 3,
                         ring: .init(count: 4, centerAlong: 20, centerAcross: 12),
                         alongFrom: .outsideEnd, acrossFrom: .far)
        func panel(_ radius: Double, _ width: Double, _ seeds: [Punch]) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: width, thickness: 2, insideRadius: radius, kFactor: 0.4,
                runs: [20, 60, 22], bendDegrees: [90, -90], punches: seeds, bendRadii: [nil, 4], runBasis: .outside)
        }
        let sheet = try panel(2, 50, [grid, ring])
        XCTAssertEqual(sheet.cutouts.map { $0.along.rounded() }, [8, 16, 44, 36, 28, 36])
        XCTAssertEqual(sheet.cutouts.map { $0.across.rounded() }, [10, 10, 38, 46, 38, 30])
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(sheet)), sheet)
        XCTAssertEqual(try SheetMetalDraft(sheet, unit: .inch).parameters(thickness: 2, unit: .inch), sheet)
        let changed = try panel(4, 55, sheet.punchSeeds)
        XCTAssertEqual(changed.cutouts.map(\.id), sheet.cutouts.map(\.id))
        XCTAssertEqual(changed.cutouts[2].along, 42, accuracy: 1e-10)
        XCTAssertEqual(changed.cutouts[3].across, 51, accuracy: 1e-10)
        let end = Punch(run: 2, along: 12, across: 10, diameter: 3, alongFrom: .end)
        XCTAssertEqual(try panel(2, 50, [end]).cutouts[0].along, 38, accuracy: 1e-10)
        XCTAssertThrowsError(try panel(9, 50, [grid]))
    }

    @MainActor func testOutsideDeductionsRecomputeAcrossToolAndAngleChanges() async throws {
        let cut = SheetMetalParameters.Punch(run: 3, along: 6, across: 15, diameter: 3)
        func stock(_ values: [Double?], radius: Double = 3, k: Double? = nil, ba: Double? = nil) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 32, thickness: 2, insideRadius: 2, kFactor: 0.4,
                runs: [24, 42, 20], bendDegrees: [60, -90],
                punches: [cut],
                bendRadii: [nil, radius], bendKFactors: [nil, k], bendAllowances: [nil, ba], bendDeductions: values)
        }
        for invalid: [Double?] in [[2], [nil, 1], [nil, 6], [nil, .nan]] { XCTAssertThrowsError(try stock(invalid)) }
        XCTAssertThrowsError(try stock([nil, 4], k: 0.4)); XCTAssertThrowsError(try stock([nil, 4], ba: 6))
        let sheet = try stock([1.5, 4])
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(sheet)), sheet)
        let revised = try stock([1.5, 4], radius: 4)
        XCTAssertEqual(sheet.bendStations[0].outsideSetback, 4 / sqrt(3.0), accuracy: 1e-12)
        XCTAssertEqual(sheet.allowances[0], 8 / sqrt(3.0) - 1.5, accuracy: 1e-12)
        XCTAssertEqual(sheet.allowances[1], 6, accuracy: 1e-12)
        XCTAssertEqual(revised.flatLength - sheet.flatLength, 2, accuracy: 1e-12)
        XCTAssertEqual(revised.flatPunchCenters[0].x - sheet.flatPunchCenters[0].x, 2, accuracy: 1e-12)
        XCTAssertEqual(revised.bendStations[1].kFactor, (16 / .pi - 4) / 2, accuracy: 1e-12)
        var draft = SheetMetalDraft(sheet, unit: .inch)
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), sheet)
        draft.bends[1].method = .factor
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), try stock([1.5, nil]))
    }

    @MainActor func testMeasuredBendAllowanceControlsTheBlankAndSurvivesReopen() async throws {
        let cut = SheetMetalParameters.Punch(run: 3, along: 6, across: 15, diameter: 3)
        func stock(_ lengths: [Double?]?, _ factors: [Double?]? = nil) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 30, thickness: 2, insideRadius: 2, kFactor: 0.5, runs: [12, 25, 12],
                bendDegrees: [90, -90], punches: [cut],
                bendRadii: [nil, 3], bendKFactors: factors, bendAllowances: lengths)
        }
        XCTAssertThrowsError(try stock([nil])); XCTAssertThrowsError(try stock([nil, 4]))
        XCTAssertThrowsError(try stock([nil, 8])); XCTAssertThrowsError(try stock([nil, .nan]))
        XCTAssertThrowsError(try stock([nil, 6], [nil, 0.5]))
        let sheet = try stock([nil, 6])
        XCTAssertEqual(sheet.bendStations[1].kFactor, (12 / .pi - 3) / 2, accuracy: 1e-12)
        XCTAssertEqual(sheet.bendCenters[1], 40 + 1.5 * .pi, accuracy: 1e-10)
        XCTAssertEqual(sheet.flatPunchCenters[0].x, 49 + 1.5 * .pi, accuracy: 1e-10)
        let history = makeHistory()
        let (base, feature) = try await addBody(.sheetMetal(stock(nil)), inputs: [], to: history)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(sheet) }
        let reopened = try await roundTrip(history, named: "Tooling.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first?.parameters, .sheetMetal(sheet))
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, base.scene.properties.volume, accuracy: 1e-6)
        var draft = SheetMetalDraft(sheet, unit: .inch)
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), sheet)
        draft.bends[1].allowance = ""
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), try stock(nil))
    }

    @MainActor func testBendKFactorOnlyMovesBlankStationsAndFollowingPunches() async throws {
        let cuts = [1, 2, 3].map { SheetMetalParameters.Punch(run: $0, along: 5, across: 10, diameter: 2) }
        func stock(_ factors: [Double?]?) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 25, thickness: 2, insideRadius: 3, kFactor: 0.4,
                runs: [12, 20, 10], bendDegrees: [90, -90], punches: cuts, bendKFactors: factors)
        }
        XCTAssertThrowsError(try stock([1])); XCTAssertThrowsError(try stock([nil, -0.1]))
        XCTAssertThrowsError(try stock([1.1, nil])); XCTAssertThrowsError(try stock([nil, .nan]))
        let baseline = try stock(nil)
        XCTAssertEqual(try stock([nil, nil]), baseline)
        let sheet = try stock([nil, 0.7])
        XCTAssertEqual(sheet.bendStations.map(\.kFactor), [0.4, 0.7])
        XCTAssertEqual(sheet.flatLength - baseline.flatLength, 0.3 * .pi, accuracy: 1e-9)
        XCTAssertEqual(sheet.bendCenters[1] - baseline.bendCenters[1], 0.15 * .pi, accuracy: 1e-9)
        XCTAssertEqual(sheet.flatPunchCenters.prefix(2), baseline.flatPunchCenters.prefix(2))
        XCTAssertEqual(sheet.flatPunchCenters[2].x - baseline.flatPunchCenters[2].x, 0.3 * .pi, accuracy: 1e-9)
        let history = makeHistory()
        let (first, feature) = try await addBody(.sheetMetal(baseline), inputs: [], to: history)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(sheet) }
        let reopened = try await roundTrip(history, named: "Adjusted blank.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first?.parameters, .sheetMetal(sheet))
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, first.scene.properties.volume, accuracy: 1e-6)
        var draft = SheetMetalDraft(sheet, unit: .inch)
        draft.bends[1].kFactor = ""
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), baseline)
    }

    @MainActor func testIndependentBendRadiiMoveFoldedRunsAndBlankStations() async throws {
        func stock(_ radii: [Double?]?) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 25, thickness: 2, insideRadius: 3, kFactor: 0.4,
                                     runs: [12, 20, 8], bendDegrees: [90, -90],
                                     punches: [.init(run: 3, along: 4, across: 10, diameter: 2)], bendRadii: radii)
        }
        XCTAssertThrowsError(try stock([1])); XCTAssertThrowsError(try stock([nil, 0]))
        XCTAssertThrowsError(try stock([.infinity, nil])); XCTAssertEqual(try stock(nil).bendRadii, [nil, nil])
        let legacy = try JSONEncoder().encode(stock([nil, nil]))
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("radiusOverrides"))
        let sheet = try stock([nil, 8]), history = makeHistory()
        let (body, _) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let developed = 40 + 6.3 * Double.pi
        XCTAssertEqual(sheet.flatLength, developed, accuracy: 1e-8)
        XCTAssertEqual(sheet.bendStations.map(\.insideRadius), [3, 8])
        XCTAssertEqual(sheet.flatPunchCenters[0].x, developed - 4, accuracy: 1e-8)
        XCTAssertEqual(body.scene.properties.maximum.z, 35, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.volume, (40 + 6.5 * Double.pi) * 50 - 2 * .pi, accuracy: 1e-5)
        let reopened = try await roundTrip(history, named: "Bend radii.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first?.parameters, .sheetMetal(sheet))
        var draft = SheetMetalDraft(sheet, unit: .inch)
        XCTAssertTrue(draft.bends[0].radius.isEmpty)
        draft.radius = "5 mm"
        let changed = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(changed.bendStations.map(\.insideRadius), [5, 8])
        XCTAssertEqual(changed.bendCenters[1], sheet.bendCenters[1] + .pi, accuracy: 1e-6)
        draft.bends[1].radius = ""
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch).bendStations.map(\.insideRadius), [5, 5])
    }

    @MainActor func testOpposingBendsUnfoldAndKeepBodyIdentity() async throws {
        let history = makeHistory()
        let p = try SheetMetalParameters(width: 25, thickness: 2, insideRadius: 3, kFactor: 0.4,
                                         runs: [12, 20, 8], bendDegrees: [90, -90])
        let (body, feature) = try await addBody(.sheetMetal(p), inputs: [], to: history)
        XCTAssertEqual(body.scene.properties.volume, 25 * 2 * (40 + 4 * Double.pi), accuracy: 1e-5)
        XCTAssertEqual(body.scene.properties.maximum.z, 30, accuracy: 1e-6)
        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try JSONDecoder().decode(PartManifest.self, from: saved)
        XCTAssertEqual(reopened.features.first?.parameters, .sheetMetal(p))
        var draft = SheetMetalDraft(p, unit: .mm)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await edit(history, editing: feature.id) { package in
            package.manifest.features[0].parameters = .sheetMetal(flat)
        }
        let blank = try firstBody(in: history)
        XCTAssertEqual(blank.id, body.id)
        XCTAssertEqual(blank.scene.properties.volume, 25 * 2 * (40 + 3.8 * Double.pi), accuracy: 1e-5)
        XCTAssertEqual(blank.scene.properties.maximum.x, p.flatLength, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.z, 2, accuracy: 1e-6)
    }

    func testDXFSeparatesCutAndBendLayersAndUsesNeutralAxis() throws {
        let p = try SheetMetalParameters(width: 30, thickness: 2, insideRadius: 2, kFactor: 0.5,
                                         runs: [10, 40, 12], bendDegrees: [60, -120])
        let outline = try p.flatDXF(includeBends: false)
        XCTAssertEqual(try SketchDXF.decode(outline).entities.count, 4)
        let data = try p.flatDXF(includeBends: true), text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("BEND_UP")); XCTAssertTrue(text.contains("BEND_DOWN"))
        let curves = try SketchDXF.decode(data).entities.map(\.curve)
        XCTAssertEqual(curves.count, 6)
        for (curve, x) in zip(curves.suffix(2), [10 + Double.pi / 2, 50 + 2 * Double.pi]) {
            guard case .line(let a, let b) = curve else { return XCTFail("Missing bend line") }
            XCTAssertEqual(a.x, x, accuracy: 1e-9); XCTAssertEqual(b.x, x, accuracy: 1e-9)
            XCTAssertEqual(b.y - a.y, 30)
        }
    }

    @MainActor func testKeyholeRingRetainsAnalyticalCutsThroughFoldAndExports() async throws {
        let seed = SheetMetalParameters.Punch(run: 2, along: 60, across: 40, diameter: 10,
            kind: .keyhole, centerDistance: 12, windowWidth: 6,
            ring: .init(count: 4, centerAlong: 40, centerAcross: 40, rotateCopies: true), rotationDegrees: 30)
        func sheet(flat: Bool) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 80, thickness: 2, insideRadius: 3, kFactor: 0.5, runs: [14, 80],
                                     bendDegrees: [90], flat: flat, punches: [seed])
        }
        let formed = try sheet(flat: false), flat = try sheet(flat: true)
        XCTAssertEqual(flat.cutouts.map(\.degrees), [30, 120, 210, 300])
        XCTAssertEqual(flat.cutouts.map(\.id), formed.cutouts.map(\.id))
        // Subtract the removed circular segment from the head, then add
        // the two parallel walls' rectangle and the semicircular cap.
        let angle = atan2(3.0, 4.0), area = 25 * (Double.pi - angle) + 12 + 6 * (12 - 4) + 4.5 * Double.pi
        let volume = 2 * (flat.flatLength * flat.width - 4 * area), history = makeHistory()
        let (body, feature) = try await addBody(.sheetMetal(formed), inputs: [], to: history)
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Keyhole ring.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, volume, accuracy: 1e-5)
        guard case .sheetMetal(let saved) = replay.package.manifest.features.first?.parameters else { return XCTFail() }
        XCTAssertEqual(saved, flat)

        let curves = try SketchDXF.decode(flat.flatDXF(includeBends: false)).entities.map(\.curve)
        XCTAssertEqual(curves.filter { $0.kind == .line }.count, 12)
        var heads = [Point2](), caps = [Point2]()
        for case .arc(let center, let radius, _, let sweep) in curves {
            if radius > 4 {
                XCTAssertEqual(radius, 5, accuracy: 1e-8); XCTAssertEqual(sweep, 2 * (.pi - angle), accuracy: 1e-8)
                heads.append(center)
            } else {
                XCTAssertEqual(radius, 3, accuracy: 1e-8); XCTAssertEqual(sweep, .pi, accuracy: 1e-8)
                caps.append(center)
            }
        }
        for (cut, head) in zip(flat.cutouts, flat.flatPunchCenters) {
            let cap = head + Point2(cos(cut.rotation), sin(cut.rotation)) * 12
            XCTAssertTrue(heads.contains { simd_distance($0, head) < 1e-6 })
            XCTAssertTrue(caps.contains { simd_distance($0, cap) < 1e-6 })
        }
        let svg = String(decoding: flat.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertEqual(svg.components(separatedBy: " A 5.0 5.0 0 1 0 ").count, 5)
        XCTAssertEqual(svg.components(separatedBy: " A 3.0 3.0 0 0 0 ").count, 5)
        let rows = String(decoding: flat.punchCSV(), as: UTF8.self).components(separatedBy: "\r\n")
        let fields = rows[4].components(separatedBy: ",")
        XCTAssertEqual(fields[2], "keyhole")
        XCTAssertEqual(fields[7...13].compactMap(Double.init), [20, 6, 5, 300, 300, 12, 2])
    }

    func testKeyholeGridChecksAsymmetricClearancesAndDrivenDimensions() throws {
        typealias Punch = SheetMetalParameters.Punch
        func sheet(_ cuts: [Punch]) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                     runs: [42, 10], bendDegrees: [90], punches: cuts)
        }
        let seed = Punch(run: 1, along: 6, across: 10, diameter: 10, kind: .keyhole, centerDistance: 10,
                         windowWidth: 4, grid: .init(columns: 2, rows: 1, alongPitch: 22))
        let nearNeck = Punch(run: 1, along: 13, across: 13.02, diameter: 2)
        XCTAssertEqual(seed.edgeGap(to: nearNeck), 0.02, accuracy: 1e-10)
        _ = try sheet([nearNeck, seed])
        let crossed = Punch(run: 1, along: 13, across: 17, diameter: 6, kind: .keyhole,
                            centerDistance: 14, windowWidth: 2, rotationDegrees: -90)
        XCTAssertThrowsError(try sheet([seed, crossed]))
        XCTAssertThrowsError(try sheet([seed, .init(run: 1, along: 38, across: 13, diameter: 2)]))
        let raw = Feature.Parameters.sheetMetal(try sheet([seed]))
        let fields = Dictionary(uniqueKeysWithValues: raw.expressionFields)
        XCTAssertEqual(fields[.punchWidth(seed.id)], .length); XCTAssertNil(fields[.punchLength(seed.id)])
        let neck = FeatureExpression(field: .punchWidth(seed.id), formula: try .init("neck", unit: .mm))
        let reach = FeatureExpression(field: .punchSpan(seed.id), formula: try .init("11 mm", unit: .mm))
        func edit(_ value: Double) throws -> Feature.Parameters {
            try raw.resolving([neck, reach], parameters: ["neck": .init(kind: .length, value: value)])
        }
        guard case .sheetMetal(let resized) = try edit(5) else { return XCTFail() }
        XCTAssertEqual(resized.cutouts.map(\.windowWidth), [5, 5])
        XCTAssertEqual(resized.cutouts.map(\.centerDistance), [11, 11])
        XCTAssertThrowsError(try edit(6)) // Second cap would touch the bend tangent.
        for (w, d) in [(0.019, 12.0), (9.99, 12), (4, 5.009)] {
            XCTAssertThrowsError(try sheet([.init(run: 1, along: 12, across: 12, diameter: 10,
                kind: .keyhole, centerDistance: d, windowWidth: w)]))
        }
        XCTAssertThrowsError(try sheet([.init(run: 1, along: 12, across: 12, diameter: 10,
            kind: .keyhole, centerDistance: 12, windowLength: 18, windowWidth: 4)]))
    }

    @MainActor func testHexPunchMeasuresAcrossFlatsAndExportsSixEdgesThroughFold() async throws {
        typealias Punch = SheetMetalParameters.Punch
        let hex = Punch(run: 2, along: 12, across: 12, diameter: 10, kind: .hexagon,
                        grid: .init(columns: 3, rows: 3, alongPitch: 13, acrossPitch: 12))
        let nearFlat = Punch(run: 2, along: 12, across: 18.02, diameter: 2)
        XCTAssertEqual(hex.edgeGap(to: nearFlat), 0.02, accuracy: 1e-9)
        let vertex = Punch(run: 2, along: 18 + 10 / sqrt(3.0), across: 12, diameter: 4)
        XCTAssertEqual(vertex.edgeGap(to: hex), 4, accuracy: 1e-9)
        let crossing = Punch(run: 2, along: 12, across: 12, diameter: 1, kind: .slotAcross, centerDistance: 22, rotationDegrees: 37)
        XCTAssertLessThan(hex.edgeGap(to: crossing), 0)
        let sheet = try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [10, 50, 10], bendDegrees: [90, 90], punches: [hex])
        let history = makeHistory()
        let (formed, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = 2 * (50 * sheet.flatLength - 9 * 50 * sqrt(3.0))
        XCTAssertEqual(formed.scene.properties.volume, volume, accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.flat = true
        draft.punches[0].rotation = "30"
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        XCTAssertEqual(flat.cutouts[0].axisSpan.x, 5, accuracy: 1e-8)
        XCTAssertEqual(flat.cutouts[0].axisSpan.y, 10 / sqrt(3.0), accuracy: 1e-8)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Hex keyways.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, volume, accuracy: 1e-5)
        let cutters = try SketchDXF.decode(flat.flatDXF(includeBends: false)).entities
        XCTAssertEqual(cutters.count, 4 + 9 * 6)
        XCTAssertTrue(cutters.allSatisfy { $0.curve.kind == .line })
        let svg = String(decoding: flat.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertEqual(svg.components(separatedBy: "<polygon ").count, 10)
        let row = String(decoding: flat.punchCSV(), as: UTF8.self).components(separatedBy: "\r\n")[1]
        XCTAssertTrue(row.contains(",11.547005384,10.000000000,0.000000000,30.000000000,"))
    }

    @MainActor func testNotchesBreakTheOuterCutAtEachEdgeAndStayAttachedAfterResize() async throws {
        let sheet = try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [30, 36], bendDegrees: [90], punches: [
                .init(run: 2, along: 26, across: 0, diameter: 0, kind: .notch, windowLength: 8, windowWidth: 7,
                      grid: .init(columns: 2, rows: 1, alongPitch: -16)),
                .init(run: 2, along: 18, across: 0, diameter: 0, kind: .notch, windowLength: 10, windowWidth: 6,
                      acrossFrom: .far)])
        let history = makeHistory()
        let (formed, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        XCTAssertEqual(formed.scene.properties.volume, 2 * (50 * sheet.flatLength - 172), accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.flat = true
        draft.width = "60"
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Notched blank.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, 2 * (60 * sheet.flatLength - 172), accuracy: 1e-5)
        XCTAssertEqual(flat.flatPunchCenters.map(\.y), [0, 0, 60])
        let corners = flat.blankPerimeter.compactMap { $0.point(.start) }
        XCTAssertEqual(corners.count, 16)
        let area = corners.indices.reduce(0.0) { sum, i in
            let a = corners[i], b = corners[(i + 1) % corners.count]
            return sum + (a.x * b.y - b.x * a.y) / 2
        }
        XCTAssertEqual(area, 60 * flat.flatLength - 172, accuracy: 1e-6)
        let edges = try SketchDXF.decode(flat.flatDXF(includeBends: false)).entities
        XCTAssertEqual(edges.count, corners.count)
        for (i, edge) in edges.enumerated() {
            guard case let .line(a, b) = edge.curve else { return XCTFail("Unexpected arc in notch outline") }
            XCTAssertLessThan(simd_distance(a, corners[i]), 1e-6)
            XCTAssertLessThan(simd_distance(b, corners[(i + 1) % corners.count]), 1e-6)
        }
        let svg = String(decoding: flat.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertEqual(svg.components(separatedBy: "<polygon").count, 2); XCTAssertFalse(svg.contains("<rect"))
        draft.punches[0].windowWidth = "55"
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
        draft.punches[0].windowWidth = "7"
        draft.punches[0].rows = 2
        draft.punches[0].acrossPitch = "20"
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
    }

    @MainActor func testCornerClipsFollowBothLegsAndKeepTheRoundedPerimeterClosed() async throws {
        typealias Punch = SheetMetalParameters.Punch
        var clips: [Punch] = []
        for run in [1, 3] {
            for far in [false, true] {
                clips.append(.init(run: run, along: 0, across: 0, diameter: 0, kind: .cornerClip,
                                   windowLength: 12, windowWidth: 9, alongFrom: run == 1 ? .start : .end,
                                   acrossFrom: far ? .far : .near))
            }
        }
        let seat = Punch(run: 1, along: 0, across: 25, diameter: 8, kind: .endNotch, windowLength: 8, windowWidth: 10)
        func sheet(_ more: [Punch]) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                     runs: [20, 40, 20], bendDegrees: [90, 90], punches: clips + [seat] + more)
        }
        // A hole in the clip's bounding box can clear the actual slope.
        let stock = try sheet([.init(run: 1, along: 8, across: 10, diameter: 3)])
        XCTAssertThrowsError(try sheet([.init(run: 1, along: 5, across: 6, diameter: 3)]))
        XCTAssertThrowsError(try sheet([clips[0]]))
        let history = makeHistory()
        let (formed, feature) = try await addBody(.sheetMetal(stock), inputs: [], to: history)
        let removed = 4 * 54 + 48 + 10.25 * Double.pi
        XCTAssertEqual(formed.scene.properties.volume, 2 * (stock.flatLength * 50 - removed), accuracy: 1e-5)
        var draft = SheetMetalDraft(stock, unit: .mm)
        draft.width = "60"
        draft.bends[1].run = "26"
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Clipped carrier.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, 2 * (flat.flatLength * 60 - removed), accuracy: 1e-5)
        let perimeter = flat.blankPerimeter
        XCTAssertEqual(perimeter.count, 12); XCTAssertEqual(perimeter.first?.point(.start), Point2(9, 0))
        XCTAssertEqual(perimeter.last?.point(.end), Point2(9, 0))
        XCTAssertTrue(String(decoding: flat.flatSVG(includeBends: true), as: UTF8.self).contains("M 9.0 60.0"))
        let dxf = try SketchDXF.decode(flat.flatDXF(includeBends: false))
        XCTAssertEqual(dxf.entities.count, 13)
        draft.punches[0].windowWidth = "20"
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
    }

    @MainActor func testNotchesOnBothFreeEndsFollowLegEditsAndShareOneCutPath() async throws {
        let sheet = try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [25, 40, 25], bendDegrees: [90, 90], punches: [
                .init(run: 1, along: 0, across: 15, diameter: 8, kind: .endNotch,
                      windowLength: 8, windowWidth: 12, grid: .init(columns: 1, rows: 2, acrossPitch: 30)),
                .init(run: 3, along: 0, across: 18, diameter: 0, kind: .endVNotch,
                      windowLength: 14, windowWidth: 11, alongFrom: .end, acrossFrom: .far),
                .init(run: 2, along: 20, across: 0, diameter: 0, kind: .notch,
                      windowLength: 10, windowWidth: 6)])
        let history = makeHistory()
        let (formed, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let removed = 2 * (64 + 8 * Double.pi) + 77 + 60
        XCTAssertEqual(formed.scene.properties.volume, 2 * (60 * sheet.flatLength - removed), accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.flat = true
        draft.width = "70"
        draft.bends[1].run = "35"
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "End notches.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, 2 * (70 * flat.flatLength - removed), accuracy: 1e-5)
        XCTAssertEqual(flat.flatLength, sheet.flatLength + 10, accuracy: 1e-8)
        XCTAssertEqual(flat.flatPunchCenters[2], Point2(flat.flatLength, 52))
        let path = flat.blankPerimeter
        for i in path.indices {
            let a = try XCTUnwrap(path[i].point(.end)), b = try XCTUnwrap(path[(i + 1) % path.count].point(.start))
            XCTAssertLessThan(simd_distance(a, b), 1e-8)
        }
        let dxf = try SketchDXF.decode(flat.flatDXF(includeBends: false))
        XCTAssertEqual(dxf.entities.filter { $0.curve.kind == .arc }.count, 2)
        XCTAssertEqual(dxf.entities.count, path.count)
        draft.punches[0].run = 2
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
        draft.punches[0].run = 1
        draft.punches[0].windowWidth = "25"
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
    }

    @MainActor func testVNotchesCutOnlyTheTriangleAndClearHolesBesideTheSlope() async throws {
        typealias Punch = SheetMetalParameters.Punch
        let near = Punch(run: 1, along: 14, across: 0, diameter: 0, kind: .vNotch, windowLength: 16, windowWidth: 8)
        let far = Punch(run: 2, along: 20, across: 0, diameter: 0, kind: .vNotch,
                        windowLength: 12, windowWidth: 10, acrossFrom: .far)
        func blank(_ hole: Punch) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                     runs: [36, 40], bendDegrees: [-90], punches: [near, far, hole])
        }
        // Inside the bounding rectangle, outside the 45° face by 4 / sqrt(2).
        let hole = Punch(run: 1, along: 20, across: 6, diameter: 4)
        XCTAssertEqual(near.edgeGap(to: hole), 2 * sqrt(2.0) - 2, accuracy: 1e-9)
        XCTAssertThrowsError(try blank(Punch(run: 1, along: 18, across: 6, diameter: 4)))
        let sheet = try blank(hole), draft = SheetMetalDraft(sheet, unit: .mm)
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .mm), sheet)
        let (formed, _) = try await addBody(.sheetMetal(sheet), inputs: [], to: makeHistory())
        let area = 40 * sheet.flatLength - 64 - 60 - 4 * .pi
        XCTAssertEqual(formed.scene.properties.volume, 2 * area, accuracy: 1e-5)
        let dxf = try SketchDXF.decode(sheet.flatDXF(includeBends: false))
        XCTAssertEqual(dxf.entities.count, 11)
        let tips = dxf.entities.compactMap { $0.curve.point(.start) }
        XCTAssertTrue(tips.contains(Point2(14, 8)))
        XCTAssertTrue(tips.contains { simd_distance($0, Point2(sheet.flatPunchCenters[1].x, 30)) < 1e-6 })
        let svg = String(decoding: sheet.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertEqual(svg.components(separatedBy: "<polygon").count, 2)
        XCTAssertTrue(String(decoding: sheet.punchCSV(), as: UTF8.self).contains(",vNotch,"))
    }

    @MainActor func testRoundedEdgeNotchesShareSideReferencesAndExportTrueArcs() async throws {
        func sheet(_ diameter: Double) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 52, thickness: 2, insideRadius: 3, kFactor: 0.5,
                runs: [30, 36], bendDegrees: [90], punches: [
                    .init(run: 1, along: 15, across: 0, diameter: diameter, kind: .notch,
                          windowLength: 12, windowWidth: 16),
                    .init(run: 2, along: 18, across: 0, diameter: diameter, kind: .notch,
                          windowLength: 12, windowWidth: 16, acrossFrom: .far)])
        }
        let base = try sheet(0), history = makeHistory()
        let (original, feature) = try await addBody(.sheetMetal(base), inputs: [], to: history)
        var draft = SheetMetalDraft(base, unit: .mm)
        let sides = Set(original.scene.mesh.faceReferences.values)
        for diameter in [6.0, 12.0] {
            draft.punches[0].diameter = String(diameter)
            draft.punches[1].diameter = String(diameter)
            let rounded = try draft.parameters(thickness: 2, unit: .mm)
            try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(rounded) }
            let body = try firstBody(in: history), r = diameter / 2, removed = 12 * 16 - (2 - Double.pi / 2) * r * r
            XCTAssertEqual(body.scene.properties.volume, 2 * (52 * base.flatLength - 2 * removed), accuracy: 1e-5)
            let lost = sides.subtracting(body.scene.mesh.faceReferences.values)
            XCTAssertEqual(lost.count, diameter == 12 ? 2 : 0)
            let dxf = try SketchDXF.decode(rounded.flatDXF(includeBends: false))
            let arcs = dxf.entities.filter { $0.curve.kind == .arc }
            XCTAssertEqual(arcs.count, diameter == 12 ? 2 : 4)
            let svg = String(decoding: rounded.flatSVG(includeBends: false), as: UTF8.self)
            XCTAssertEqual(svg.components(separatedBy: " A ").count - 1, arcs.count)
            let edges = rounded.blankPerimeter
            for i in edges.indices {
                let end = try XCTUnwrap(edges[i].point(.end))
                let next = try XCTUnwrap(edges[(i + 1) % edges.count].point(.start))
                XCTAssertLessThan(simd_distance(end, next), 1e-8)
            }
        }
        XCTAssertThrowsError(try sheet(12.01))
    }

    @MainActor func testSharpWindowPreservesStraightSidesAndCutsFourLinesAfterUnfolding() async throws {
        let sheet = try SheetMetalParameters(width: 68, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [30, 32, 30], bendDegrees: [90, 90], punches: [
                .init(run: 2, along: 16, across: 15, diameter: 4, kind: .window, windowLength: 16, windowWidth: 20, rotationDegrees: 20)])
        let history = makeHistory()
        let (rounded, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.punches[0].diameter = "0"
        let sharp = try draft.parameters(thickness: 2, unit: .mm), next = sharp.suggestedPunch()
        XCTAssertEqual(next.kind, .window); XCTAssertGreaterThanOrEqual(next.edgeGap(to: sharp.cutouts[0]), 0.01)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(sharp) }
        let body = try firstBody(in: history), expected = (sheet.flatLength * 68 - 16 * 20) * 2
        XCTAssertEqual(body.scene.properties.volume, expected, accuracy: 1e-5)
        let original = Set(rounded.scene.mesh.faceReferences.values)
        XCTAssertTrue(Set(body.scene.mesh.faceReferences.values).isSubset(of: original))
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Sharp Window.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, expected, accuracy: 1e-5)
        let outline = try SketchDXF.decode(flat.flatDXF(includeBends: false)).entities
        XCTAssertEqual(outline.count, 8)
        XCTAssertTrue(outline.allSatisfy { $0.curve.kind == .line })
        let svg = String(decoding: flat.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertTrue(svg.contains(#"rx="0.0" ry="0.0""#))
        draft.punches[0].kind = .round
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .mm))
    }

    @MainActor func testRoundedWindowFollowsFoldAndExportsFourCircularCorners() async throws {
        let sheet = try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [30, 24, 30], bendDegrees: [90, 90], punches: [
                .init(run: 2, along: 12, across: 15, diameter: 4, kind: .window, windowLength: 16, windowWidth: 20)])
        let history = makeHistory()
        let (body, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = (sheet.flatLength * 50 - (16 * 20 - (4 - Double.pi) * 4)) * 2
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
        let mesh = body.scene.mesh
        let centers = mesh.circularEdges.map { mesh.worldPoint($0.center) }
        for x in [33.0, 35] {
            for y in [7.0, 23] {
                for z in [11.0, 23] {
                    XCTAssertTrue(centers.contains { simd_distance($0, SIMD3(x, y, z)) < 1e-6 })
                }
            }
        }
        let curves = try SketchDXF.decode(sheet.flatDXF(includeBends: false)).entities.map(\.curve)
        XCTAssertEqual(curves.count, 12)
        let arcs = curves.compactMap { curve -> Point2? in
            guard case .arc(let center, let r, _, let sweep) = curve else { return nil }
            XCTAssertEqual(r, 2, accuracy: 1e-8); XCTAssertEqual(abs(sweep), .pi / 2, accuracy: 1e-8)
            return center
        }
        XCTAssertEqual(arcs.count, 4)
        for center in arcs {
            XCTAssertEqual(abs(center.x - (42 + 2 * Double.pi)), 6, accuracy: 1e-6)
            XCTAssertEqual(abs(center.y - 15), 8, accuracy: 1e-6)
        }
        let svg = String(decoding: sheet.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertTrue(svg.contains(#"width="16.0" height="20.0" rx="2.0" ry="2.0""#))
        var draft = SheetMetalDraft(sheet, unit: .inch)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(flat.cutouts, sheet.cutouts)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(flat) }
        let reopened = try await roundTrip(history, named: "Window.maccad"), blank = try firstBody(in: reopened)
        XCTAssertEqual(blank.id, body.id); XCTAssertEqual(blank.scene.properties.volume, volume, accuracy: 1e-5)
        draft.punches[0].windowLength = "0.5 in"
        let resized = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(resized.cutouts.first?.windowLength, 12.7)
        XCTAssertEqual(resized.suggestedPunch().kind, .window)
    }

    @MainActor func testPunchGridKeepsExistingCellsWhenColumnsGrowAndAcrossFoldChanges() async throws {
        let sheet = try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [20, 50], bendDegrees: [90], punches: [
                .init(run: 2, along: 7, across: 8, diameter: 4, kind: .slotAlong, centerDistance: 5,
                      grid: .init(columns: 2, rows: 3, alongPitch: 13, acrossPitch: 15, rowOffset: 6.5))])
        let history = makeHistory()
        let (body, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let slot = 20 + 4 * Double.pi
        XCTAssertEqual(body.scene.properties.volume, (60 * sheet.flatLength - 6 * slot) * 2, accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .inch)
        XCTAssertEqual(draft.punches.count, 1)
        draft.punches[0].columns = 3
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(flat.cutouts.count, 9); XCTAssertEqual(Set(flat.cutouts.map(\.id)).count, 9)
        for (i, old) in sheet.cutouts.enumerated() {
            let index = i / 2 * 3 + i % 2
            XCTAssertEqual(flat.cutouts[index].id, old.id)
            XCTAssertEqual(flat.flatPunchCenters[index], sheet.flatPunchCenters[i])
        }
        let centers = flat.flatPunchCenters
        XCTAssertEqual(centers[8].x, 53 + 2 * Double.pi, accuracy: 1e-6); XCTAssertEqual(centers[8].y, 38)
        XCTAssertEqual(centers[3].x - centers[0].x, 6.5, accuracy: 1e-8); XCTAssertEqual(centers[6].x, centers[0].x)
        draft.punches[0].rowOffset = "-0.05 in"
        let reversed = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(reversed.flatPunchCenters[3].x - centers[0].x, -1.27, accuracy: 1e-8)
        XCTAssertEqual(reversed.cutouts.map(\.id), flat.cutouts.map(\.id))
        draft.punches[0].rowOffset = ""
        let aligned = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertNil(aligned.punchSeeds[0].grid?.rowOffset)
        XCTAssertEqual(aligned.flatPunchCenters[3].x, centers[0].x)
        XCTAssertEqual(try SketchDXF.decode(flat.flatDXF(includeBends: false)).entities.count, 40)
        let svg = String(decoding: flat.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertEqual(svg.components(separatedBy: "<rect ").count - 1, 10)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(flat) }
        let reopened = try await roundTrip(history, named: "Flange slots.maccad"), blank = try firstBody(in: reopened)
        XCTAssertEqual(blank.id, body.id)
        XCTAssertEqual(blank.scene.properties.volume, (60 * flat.flatLength - 9 * slot) * 2, accuracy: 1e-5)
        guard case .sheetMetal(let saved) = reopened.package.manifest.features.first?.parameters else { return XCTFail() }
        XCTAssertEqual(saved, flat)
    }

    @MainActor func testSheetRingMovesParallelSlotsThroughFoldingAndReopen() async throws {
        let sheet = try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [15, 60], bendDegrees: [90], punches: [
                .init(run: 2, along: 45, across: 30, diameter: 4, kind: .slotAlong, centerDistance: 6,
                      ring: .init(count: 4, centerAlong: 30, centerAcross: 30))])
        XCTAssertEqual(sheet.cutouts.map { $0.along.rounded() }, [45, 30, 15, 30])
        XCTAssertEqual(sheet.cutouts.map { $0.across.rounded() }, [30, 45, 30, 15])
        XCTAssertTrue(sheet.cutouts.allSatisfy { $0.kind == .slotAlong && $0.centerDistance == 6 })
        let history = makeHistory()
        let (body, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = 2 * (60 * sheet.flatLength - 4 * (24 + 4 * Double.pi))
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .inch)
        XCTAssertEqual(draft.punches.count, 1)
        draft.punches[0].centerAlong = "1 in"
        draft.flat = true
        let edited = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(edited.cutouts[2].along, 5.8, accuracy: 1e-7)
        XCTAssertEqual(edited.cutouts.map(\.id), sheet.cutouts.map(\.id))
        XCTAssertEqual(try SketchDXF.decode(edited.flatDXF(includeBends: false)).entities.count, 20)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(edited) }
        let reopened = try await roundTrip(history, named: "Slotted ring.maccad")
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, volume, accuracy: 1e-5)
        guard case .sheetMetal(let saved) = reopened.package.manifest.features.first?.parameters else { return XCTFail() }
        XCTAssertEqual(saved, edited)
        draft.punches[0].circular = false
        let single = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(single.cutouts.count, 1); XCTAssertNil(single.cutouts[0].ring)
    }

    @MainActor func testRotatingSlotRingChecksTheCutAndKeepsItsAngleThroughBlankAndReopen() async throws {
        func ring(_ radius: Double, _ count: Int = 8) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 80, thickness: 2, insideRadius: 3, kFactor: 0.5, runs: [80, 15],
                bendDegrees: [90], punches: [
                    .init(run: 1, along: 40 + radius, across: 40, diameter: 3, kind: .slotAlong, centerDistance: 20,
                          ring: .init(count: count, centerAlong: 40, centerAcross: 40, rotateCopies: true))])
        }
        let sheet = try ring(20), first = sheet.cutouts[0], diagonal = sheet.cutouts[1]
        XCTAssertEqual(diagonal.rotation, .pi / 4, accuracy: 1e-12)
        XCTAssertEqual(first.edgeGap(to: diagonal), 20 * sin(.pi / 8) - 3, accuracy: 1e-8)
        XCTAssertEqual(diagonal.edgeGap(to: first), first.edgeGap(to: diagonal), accuracy: 1e-10)
        XCTAssertNoThrow(try ring(20, 16)) // overlapping axis-aligned bounds
        XCTAssertThrowsError(try ring(8, 4)) // crossed centerlines
        XCTAssertThrowsError(try ring(28.5)) // touches sheet edge
        let lines = try SketchDXF.decode(sheet.flatDXF(includeBends: false)).entities.compactMap { entity -> Point2? in
            guard case .line(let a, let b) = entity.curve, abs(simd_length(b - a) - 20) < 1e-7 else { return nil }
            return b - a
        }
        XCTAssertEqual(lines.filter { abs(abs($0.x) - sqrt(200)) < 1e-7 }.count, 8)
        let svg = String(decoding: sheet.flatSVG(includeBends: false), as: UTF8.self)
        XCTAssertTrue(svg.contains("rotate(-45.0 "))
        let history = makeHistory()
        let (body, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = 2 * (80 * sheet.flatLength - 8 * (60 + 2.25 * Double.pi))
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.flat = true
        draft.punches[0].sweep = "-360"
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        XCTAssertEqual(flat.cutouts[1].rotation, -.pi / 4, accuracy: 1e-12)
        XCTAssertEqual(flat.cutouts.map(\.id), sheet.cutouts.map(\.id))
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(flat) }
        let reopened = try await roundTrip(history, named: "Radial slots.maccad")
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, volume, accuracy: 1e-5)
        guard case .sheetMetal(let saved) = reopened.package.manifest.features.first?.parameters else { return XCTFail() }
        XCTAssertEqual(saved, flat)
    }

}

final class SheetMetalPartBTests: XCTestCase {
    func testPunchScheduleUsesDevelopedCoordinatesAndSlotLengthAxis() throws {
        let across = SheetMetalParameters.Punch(run: 2, along: 15, across: 16, diameter: 4, kind: .slotAcross,
            centerDistance: 8, grid: .init(columns: 2, rows: 1, alongPitch: 18), rotationDegrees: -30)
        let sheet = try SheetMetalParameters(width: 42, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                             runs: [12, 48], bendDegrees: [-90], punches: [across])
        let rows = String(decoding: sheet.punchCSV(), as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(rows.count, 4)
        let columns = rows[2].components(separatedBy: ",")
        XCTAssertEqual(columns.count, 15)
        XCTAssertEqual(try XCTUnwrap(Double(columns[3])), 45 + 2 * .pi, accuracy: 1e-8)
        XCTAssertEqual(columns[4...13].compactMap(Double.init), [16, 33, 16, 12, 4, 2, 60, -30, 8, 2])
        XCTAssertEqual(columns.last, sheet.cutouts[1].id.description)
    }

    func testPunchTurnsProjectCornersOntoSheetEdgesAndCombineWithPatternTurns() throws {
        typealias Punch = SheetMetalParameters.Punch
        func sheet(_ punches: [Punch]) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 80, thickness: 2, insideRadius: 3, kFactor: 0.5, runs: [80, 12],
                                     bendDegrees: [90], punches: punches)
        }
        func window(_ y: Double, _ angle: Double) -> Punch {
            Punch(run: 1, along: 20, across: y, diameter: 2, kind: .window,
                  windowLength: 14, windowWidth: 6, rotationDegrees: angle)
        }
        let margin = 8 / sqrt(2.0) + 1.01
        XCTAssertNoThrow(try sheet([window(margin + 0.001, 45)]))
        XCTAssertThrowsError(try sheet([window(margin - 0.001, 45)]))
        XCTAssertThrowsError(try sheet([window(20, 361)]))
        let grid = Punch(run: 1, along: 16, across: 16, diameter: 3, kind: .slotAcross, centerDistance: 16,
                         grid: .init(columns: 2, rows: 1, alongPitch: 8), rotationDegrees: -30)
        let pair = try sheet([grid]).cutouts
        XCTAssertEqual(pair.map(\.degrees), [-30, -30])
        XCTAssertEqual(pair[0].edgeGap(to: pair[1]), 8 * cos(.pi / 6) - 3, accuracy: 1e-9)
        let seed = Punch(run: 1, along: 60, across: 40, diameter: 4, kind: .slotAlong, centerDistance: 12,
                         ring: .init(count: 4, centerAlong: 40, centerAcross: 40, rotateCopies: true), rotationDegrees: -15)
        let source = try sheet([seed])
        XCTAssertEqual(source.cutouts.map(\.degrees), [-15, 75, 165, 255])
        var draft = SheetMetalDraft(source, unit: .inch)
        draft.punches[0].rotation = "30"
        let updated = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(updated.cutouts[1].degrees, 120, accuracy: 1e-8)
        draft.punches[0].kind = .round
        let round = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertTrue(round.cutouts.allSatisfy { $0.degrees == 0 })
    }

    func testSignedPunchArcsIncludeEndpointsAndKeepFullRingIdentity() throws {
        let seed = CADID()
        func arc(_ degrees: Double) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
                runs: [15, 60], bendDegrees: [90], punches: [
                    .init(id: seed, run: 2, along: 45, across: 30, diameter: 4,
                          ring: .init(count: 3, centerAlong: 30, centerAcross: 30, sweepDegrees: degrees))])
        }
        let upper = try arc(180), lower = try arc(-180)
        XCTAssertEqual(upper.cutouts.map { $0.along.rounded() }, [45, 30, 15])
        XCTAssertEqual(upper.cutouts.map { $0.across.rounded() }, [30, 45, 30])
        XCTAssertEqual(lower.cutouts.map { $0.across.rounded() }, [30, 15, 30])
        XCTAssertEqual(upper.cutouts.map(\.id), lower.cutouts.map(\.id))
        let full = try arc(-360)
        XCTAssertEqual(full.cutouts[1].along, 22.5, accuracy: 1e-8)
        XCTAssertEqual(full.cutouts[2].across, 30 + 7.5 * sqrt(3), accuracy: 1e-8)
        var draft = SheetMetalDraft(full, unit: .inch)
        draft.punches[0].sweep = "-180"
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .inch), lower)
        let encoded = try JSONEncoder().encode(upper)
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: encoded), upper)
        let original = try JSONEncoder().encode(arc(360))
        XCTAssertFalse(String(decoding: original, as: UTF8.self).contains("sweepDegrees"))
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: original), try arc(360))
        for bad in [0, -361, 361, 0.1, 359.99, .nan, .infinity] { XCTAssertThrowsError(try arc(bad)) }
    }

    func testSheetRingRejectsInvalidCountsAndCopiesOutsideTheStock() throws {
        func ring(_ count: Int, _ center: Double, grid: SheetMetalParameters.Punch.Grid? = nil) throws -> SheetMetalParameters {
            try .init(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5, runs: [60], bendDegrees: [],
                      punches: [.init(run: 1, along: 45, across: 30, diameter: 4, grid: grid,
                                      ring: .init(count: count, centerAlong: center, centerAcross: 30))])
        }
        XCTAssertThrowsError(try ring(Int.max, 30)); XCTAssertThrowsError(try ring(1, 30))
        XCTAssertThrowsError(try ring(4, 45)); XCTAssertThrowsError(try ring(4, 20))
        XCTAssertThrowsError(try ring(64, 30))
        XCTAssertThrowsError(try ring(4, 30, grid: .init(columns: 2, rows: 1, alongPitch: 6)))
    }

    @MainActor func testSkippedPositionsKeepPatternIdentityAndLeaveSolidStock() async throws {
        let sheet = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 2, kFactor: 0.5,
            runs: [100, 12], bendDegrees: [90], punches: [
                .init(run: 1, along: 6, across: 6, diameter: 4,
                      grid: .init(columns: 3, rows: 2, alongPitch: 12, acrossPitch: 16)),
                .init(run: 1, along: 80, across: 20, diameter: 4, kind: .slotAlong, centerDistance: 6,
                      ring: .init(count: 8, centerAlong: 68, centerAcross: 20, rotateCopies: true))])
        var draft = SheetMetalDraft(sheet, unit: .mm)
        draft.punches[0].skipped = [2, 5, 6]
        draft.punches[1].skipped = [2, 4, 6, 8]
        let reduced = try draft.parameters(thickness: 2, unit: .mm), kept = [0, 2, 3, 6, 8, 10, 12]
        XCTAssertEqual(reduced.cutouts.map(\.id), kept.map { sheet.cutouts[$0].id })
        XCTAssertEqual(reduced.flatPunchCenters, kept.map { sheet.flatPunchCenters[$0] })
        XCTAssertEqual(reduced.cutouts[4].degrees, 90, accuracy: 1e-8)
        XCTAssertEqual(try SketchDXF.decode(reduced.flatDXF(includeBends: false)).entities.count, 4 + 3 + 4 * 4)
        let history = makeHistory()
        let (body, _) = try await addBody(.sheetMetal(reduced), inputs: [], to: history)
        let removed = 7 * 4 * Double.pi + 4 * 6 * 4
        XCTAssertEqual(body.scene.properties.volume, (40 * sheet.flatLength - removed) * 2, accuracy: 1e-5)
        let reopened = try await roundTrip(history, named: "Vent web.maccad")
        guard case .sheetMetal(let saved) = reopened.package.manifest.features.first?.parameters else { return XCTFail() }
        XCTAssertEqual(saved, reduced)
        draft = SheetMetalDraft(saved, unit: .mm)
        draft.punches[0].columns = 4
        XCTAssertEqual(draft.punches[0].skipped, [2, 6, 7])
        draft.punches[0].columns = 3
        draft.punches[0].skipped = []
        draft.punches[1].skipped = []
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .mm), sheet)
    }

    func testSkippedGridCellCanHoldAnotherPunchAtTheActiveLimit() throws {
        func plate(_ skip: [Int]) throws -> SheetMetalParameters {
            try .init(width: 80, thickness: 1, insideRadius: 2, kFactor: 0.5, runs: [80], bendDegrees: [], punches: [
                .init(run: 1, along: 5, across: 5, diameter: 4,
                      grid: .init(columns: 8, rows: 8, alongPitch: 10, acrossPitch: 10), skippedPositions: skip),
                .init(run: 1, along: 75, across: 75, diameter: 7)])
        }
        XCTAssertEqual(try plate([64]).cutouts.count, 64)
        for invalid in [[1, 64], [64, 64], [64, 65], [63]] { XCTAssertThrowsError(try plate(invalid)) }
    }

    func testGridAngleRotatesCentersAndStaggerButPreservesSlotDirections() throws {
        typealias Punch = SheetMetalParameters.Punch
        let id = CADID()
        func rotate(_ angle: Double) throws -> SheetMetalParameters {
            let grid = Punch.Grid(columns: 3, rows: 2, alongPitch: 10, acrossPitch: -15, rowOffset: 3, angleDegrees: angle)
            return try .init(width: 60, thickness: 1, insideRadius: 2, kFactor: 0.5, runs: [60], bendDegrees: [],
                punches: [.init(id: id, run: 1, along: 30, across: 30, diameter: 3, kind: .slotAlong,
                                centerDistance: 5, grid: grid, rotationDegrees: -25, skippedPositions: [3])])
        }
        let straight = try rotate(0), turned = try rotate(90)
        XCTAssertEqual(straight.cutouts.map(\.id), turned.cutouts.map(\.id))
        for (index, p) in turned.cutouts.enumerated() {
            XCTAssertEqual(p.along, [30, 30, 45, 45, 45][index], accuracy: 1e-8)
            XCTAssertEqual(p.across, [30, 40, 33, 43, 53][index], accuracy: 1e-8); XCTAssertEqual(p.degrees, -25)
        }
        let data = try JSONEncoder().encode(turned)
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: data), turned)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(straight), as: UTF8.self).contains("angleDegrees"))
        XCTAssertThrowsError(try rotate(-361)); XCTAssertThrowsError(try rotate(.nan))
    }

    func testSignedGridKeepsCellIdentityAndSkipOrderInEveryDirection() throws {
        typealias Punch = SheetMetalParameters.Punch
        let key = CADID()
        func build(_ x: Double, _ y: Double) throws -> [Punch] {
            let grid = Punch.Grid(columns: 3, rows: 3, alongPitch: x, acrossPitch: y, rowOffset: -2)
            let sheet = try SheetMetalParameters(width: 80, thickness: 1, insideRadius: 2, kFactor: 0.5,
                runs: [80], bendDegrees: [], punches: [.init(id: key, run: 1, along: 40, across: 40, diameter: 4,
                                                             grid: grid, skippedPositions: [2, 6])])
            return sheet.cutouts
        }
        let ids = try build(12, 14).map(\.id)
        for x in [-12.0, 12.0] {
            for y in [-14.0, 14.0] {
                let holes = try build(x, y)
                XCTAssertEqual(holes.map(\.id), ids)
                XCTAssertEqual(holes.map(\.along), [40, 40 + 2*x, 38, 38 + x, 40, 40 + x, 40 + 2*x])
                XCTAssertEqual(holes.map(\.across), [40, 40, 40 + y, 40 + y, 40 + 2*y, 40 + 2*y, 40 + 2*y])
            }
        }
        for bad in [0.0, -.infinity, .nan, -20] {
            XCTAssertThrowsError(try build(bad, 14)); XCTAssertThrowsError(try build(12, bad))
        }
    }

    func testGridValidatesEveryCopyAndBoundsCountsBeforeMultiplication() throws {
        typealias Punch = SheetMetalParameters.Punch
        func check(_ grid: Punch.Grid, extra: [Punch] = []) throws -> SheetMetalParameters {
            try .init(width: 90, thickness: 1, insideRadius: 2, kFactor: 0.5, runs: [90], bendDegrees: [],
                      punches: [.init(run: 1, along: 5, across: 5, diameter: 4, grid: grid)] + extra)
        }
        XCTAssertThrowsError(try check(.init(columns: 2, rows: 1, alongPitch: 10, rowOffset: 3)))
        XCTAssertThrowsError(try check(.init(columns: 1, rows: 2, acrossPitch: 10, rowOffset: -4)))
        XCTAssertThrowsError(try check(.init(columns: 1, rows: 2, acrossPitch: 3, rowOffset: 1)))
        let close = try check(.init(columns: 1, rows: 4, acrossPitch: 3, rowOffset: 4))
        XCTAssertEqual(close.cutouts.map(\.along), [5, 9, 5, 9])
        let full = Punch.Grid(columns: 8, rows: 8, alongPitch: 10, acrossPitch: 10)
        XCTAssertEqual(try check(full).cutouts.count, 64)
        XCTAssertThrowsError(try check(full, extra: [.init(run: 1, along: 85, across: 85, diameter: 2)]))
        XCTAssertThrowsError(try check(.init(columns: Int.max, rows: Int.max, alongPitch: 1, acrossPitch: 1)))
        XCTAssertThrowsError(try check(.init(columns: 2, rows: 1, alongPitch: 3)))
        XCTAssertThrowsError(try check(.init(columns: 1, rows: 2, acrossPitch: 85)))
        XCTAssertThrowsError(try check(.init(columns: 1, rows: 2, alongPitch: 12)))
        XCTAssertThrowsError(try check(.init(columns: 2, rows: 1, alongPitch: 20),
                                       extra: [.init(run: 1, along: 27, across: 5, diameter: 3)]))
    }

    func testFullyPunchedBlankExportsWithoutIncreasingSketchComplexityLimit() throws {
        var windows: [SheetMetalParameters.Punch] = []
        for i in 0..<SheetMetalParameters.maxPunches {
            windows.append(.init(run: 1, along: 5 + 10 * Double(i % 8), across: 5 + 10 * Double(i / 8),
                                 diameter: 2, kind: .window, windowLength: 8, windowWidth: 6))
        }
        let bends = SheetMetalParameters.maxBends
        let sheet = try SheetMetalParameters(width: 80, thickness: 1, insideRadius: 1, kFactor: 0.4,
                                             runs: [80] + Array(repeating: 10, count: bends),
                                             bendDegrees: Array(repeating: 5, count: bends), punches: windows)
        let data = try sheet.flatDXF(includeBends: true)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.filter { $0 == "CUT" }.count, 4 + 8 * windows.count)
        XCTAssertEqual(lines.filter { $0 == "ARC" }.count, 4 * windows.count)
        XCTAssertEqual(lines.filter { $0 == "BEND_UP" }.count, bends)
        XCTAssertThrowsError(try SketchDXF.decode(data))
        let many = Array(repeating: Curve.circle(center: .zero, radius: 1), count: SketchDXF.maximumCurveCount + 1)
        XCTAssertThrowsError(try SketchDXF.encode(many, unit: .mm))
    }

    func testWindowChecksCornerClearanceAndRejectsMixedShapeFields() throws {
        typealias Punch = SheetMetalParameters.Punch
        func validate(_ punches: [Punch]) throws {
            _ = try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                         runs: [40], bendDegrees: [], punches: punches)
        }
        let window = Punch(run: 1, along: 15, across: 15, diameter: 8, kind: .window, windowLength: 20, windowWidth: 20)
        try validate([window, .init(run: 1, along: 25, across: 25, diameter: 2)])
        XCTAssertThrowsError(try validate([window, .init(run: 1, along: 24, across: 24, diameter: 2)]))
        XCTAssertThrowsError(try validate([window, .init(run: 1, along: 28, across: 15, diameter: 2, kind: .slotAlong, centerDistance: 6)]))
        XCTAssertThrowsError(try validate([.init(run: 1, along: 10, across: 20, diameter: 4, kind: .window, windowLength: 20, windowWidth: 12)]))
        XCTAssertThrowsError(try validate([.init(run: 1, along: 15, across: 15, diameter: 8, kind: .window, windowLength: 8, windowWidth: 20)]))
        XCTAssertThrowsError(try validate([.init(run: 1, along: 15, across: 15, diameter: 8, windowLength: 20)]))
    }

    @MainActor func testSheetSlotsKeepTangentEndsOnFoldedRunsAndInFlatExports() async throws {
        let history = makeHistory()
        let sheet = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [30, 16, 30], bendDegrees: [90, 90], punches: [
                .init(run: 2, along: 8, across: 20, diameter: 4, kind: .slotAcross, centerDistance: 18),
                .init(run: 3, along: 15, across: 12, diameter: 6, kind: .slotAlong, centerDistance: 14)])
        let (body, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = (sheet.flatLength * 40 - 4 * 18 - 6 * 14 - 13 * Double.pi) * 2
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
        let mesh = body.scene.mesh
        let rims = mesh.circularEdges.map { mesh.worldPoint($0.center) }
        for center in [SIMD3<Double>(35, 11, 13), SIMD3(33, 29, 13), SIMD3(22, 12, 26), SIMD3(8, 12, 24)] {
            XCTAssertTrue(rims.contains { simd_distance($0, center) < 1e-6 })
        }
        let curves = try SketchDXF.decode(sheet.flatDXF(includeBends: false)).entities.map(\.curve)
        XCTAssertEqual(curves.count, 12)
        let arcs = curves.compactMap { curve -> Point2? in
            guard case .arc(let center, _, _, let sweep) = curve else { return nil }
            XCTAssertEqual(abs(sweep), .pi, accuracy: 1e-8)
            return center
        }
        XCTAssertEqual(arcs.count, 4)
        let centers = sheet.flatPunchCenters
        for (i, cut) in sheet.cutouts.enumerated() {
            for sign in [-1.0, 1.0] {
                let end = centers[i] + sign * cut.halfSpan
                XCTAssertTrue(arcs.contains { simd_distance($0, end) < 1e-6 })
            }
        }
        var draft = SheetMetalDraft(sheet, unit: .inch)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(flat.cutouts, sheet.cutouts)
        try await edit(history, editing: feature.id) { $0.manifest.features[0].parameters = .sheetMetal(flat) }
        let reopened = try await roundTrip(history, named: "Slotted bridge.maccad")
        let blank = try firstBody(in: reopened)
        XCTAssertEqual(blank.id, body.id); XCTAssertEqual(blank.scene.properties.volume, volume, accuracy: 1e-5)
    }

    func testSheetSlotsRejectCrossingSpansAndBendOverrunsButAllowStaggeredEnds() throws {
        typealias Punch = SheetMetalParameters.Punch
        func check(_ cuts: [Punch]) throws {
            _ = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                          runs: [40, 16], bendDegrees: [90], punches: cuts)
        }
        let x = Punch(run: 1, along: 14, across: 12, diameter: 4, kind: .slotAlong, centerDistance: 20)
        let y = Punch(run: 1, along: 22, across: 20, diameter: 4, kind: .slotAcross, centerDistance: 20)
        let stock = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                             runs: [40, 16], bendDegrees: [90], punches: [y])
        let next = stock.suggestedPunch()
        XCTAssertEqual(next.kind, .slotAcross); XCTAssertEqual(next.centerDistance, y.centerDistance)
        XCTAssertEqual(next.along, 30); XCTAssertNoThrow(try check([y, next]))
        XCTAssertThrowsError(try check([x, y]))
        XCTAssertThrowsError(try check([x, .init(run: 1, along: 24, across: 15, diameter: 2)]))
        XCTAssertNoThrow(try check([x, .init(run: 1, along: 27, across: 15, diameter: 4)]))
        XCTAssertThrowsError(try check([.init(run: 1, along: 28, across: 10, diameter: 4, kind: .slotAlong, centerDistance: 20)]))
        XCTAssertThrowsError(try check([.init(run: 1, along: 10, across: 10, diameter: 4, kind: .slotAcross)]))
        XCTAssertThrowsError(try check([.init(run: 1, along: 10, across: 10, diameter: 4, centerDistance: 5)]))
    }

    @MainActor func testPunchFollowsReturnFlangeWithoutPiercingOtherSkin() async throws {
        let history = makeHistory()
        let p = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                         runs: [30, 16, 30], bendDegrees: [90, 90],
                                         punches: [.init(run: 2, along: 8, across: 20, diameter: 5),
                                                   .init(run: 3, along: 8, across: 12, diameter: 4)])
        let (body, feature) = try await addBody(.sheetMetal(p), inputs: [], to: history)
        let expected = p.flatLength * 40 * 2 - 2 * .pi * (6.25 + 4)
        XCTAssertEqual(body.scene.properties.volume, expected, accuracy: 1e-5)
        let mesh = body.scene.mesh
        let rims = mesh.circularEdges.map { mesh.worldPoint($0.center) }
        for center in [SIMD3<Double>(35, 20, 13), SIMD3(33, 20, 13), SIMD3(22, 12, 26), SIMD3(22, 12, 24)] {
            XCTAssertTrue(rims.contains { simd_distance($0, center) < 1e-6 })
        }
        XCTAssertFalse(rims.contains { simd_distance($0, SIMD3(22, 12, 0)) < 1e-6 })

        var draft = SheetMetalDraft(p, unit: .inch)
        draft.removeBend(draft.bends[0].id)
        XCTAssertEqual(draft.bends.count, 2, "A punched run must stay in the sheet")
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(flat.roundPunches, p.roundPunches)
        try await edit(history, editing: feature.id) { package in package.manifest.features[0].parameters = .sheetMetal(flat) }
        let blank = try firstBody(in: history)
        XCTAssertEqual(blank.id, body.id); XCTAssertEqual(blank.scene.properties.volume, expected, accuracy: 1e-5)
        let circles = try SketchDXF.decode(p.flatDXF(includeBends: true)).entities.compactMap { entity -> Point2? in
            if case .circle(let center, _) = entity.curve { return center }
            return nil
        }
        XCTAssertEqual(circles.count, 2)
        let blankMesh = blank.scene.mesh
        for (i, center) in [Point2(38 + 2 * .pi, 20), Point2(54 + 4 * .pi, 12)].enumerated() {
            XCTAssertEqual(simd_distance(circles[i], center), 0, accuracy: 1e-8)
            XCTAssertTrue(blankMesh.circularEdges.contains { simd_distance(blankMesh.worldPoint($0.center), SIMD3(center.x, center.y, 2)) < 1e-6 })
        }
        draft.punches.removeFirst()
        draft.removeBend(draft.bends[0].id)
        XCTAssertEqual(draft.punches.first?.run, 2)
    }

    func testNewPunchFitsBetweenVentsWhenRowReachesSheetEdge() throws {
        let vents = (0..<7).map { i in
            SheetMetalParameters.Punch(run: 1, along: 12, across: Double(11 + i * 15), diameter: 8)
        }
        let sheet = try SheetMetalParameters(width: 112, thickness: 2, insideRadius: 2, kFactor: 0.42,
                                            runs: [24], bendDegrees: [], punches: vents)
        var draft = SheetMetalDraft(sheet)
        draft.punches.append(.init(sheet.suggestedPunch(), unit: .mm))
        let revised = try draft.parameters(thickness: 2, unit: .mm)
        XCTAssertEqual(revised.roundPunches.count, 8); XCTAssertEqual(revised.roundPunches.last?.diameter, 8)
    }

    func testPunchesRejectEdgeBreakoutsOverlapAndMissingRuns() throws {
        func sheet(_ holes: [SheetMetalParameters.Punch]) throws -> SheetMetalParameters {
            try .init(width: 20, thickness: 1, insideRadius: 1, kFactor: 0.4, runs: [10, 20], bendDegrees: [-90], punches: holes)
        }
        let p = SheetMetalParameters.Punch(run: 1, along: 4, across: 5, diameter: 4)
        XCTAssertThrowsError(try sheet([p, p]))
        XCTAssertThrowsError(try sheet([p, .init(run: 1, along: 4, across: 9, diameter: 4)]))
        XCTAssertThrowsError(try sheet([.init(run: 3, along: 5, across: 5, diameter: 2)]))
        XCTAssertThrowsError(try sheet([.init(run: 1, along: 9, across: 5, diameter: 2)]))
        XCTAssertThrowsError(try sheet([.init(run: 2, along: 9, across: 1, diameter: 2)]))
        let valid = try sheet([p, .init(run: 2, along: 4, across: 5, diameter: 4)])
        XCTAssertEqual(try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(valid)), valid)
    }

    func testBendTableAgreesWithTangentRunsAndSignedDXFStations() throws {
        let sheet = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                             runs: [12, 25, 4], bendDegrees: [45, -90])
        let stations = sheet.bendStations
        XCTAssertEqual(stations.map(\.direction), ["Up", "Down"]); XCTAssertEqual(stations.map(\.degrees), [45, -90])
        XCTAssertEqual(stations[0].start, 12); XCTAssertEqual(stations[0].end, 12 + .pi, accuracy: 1e-9)
        XCTAssertEqual(stations[1].start - stations[0].end, 25, accuracy: 1e-9)
        XCTAssertEqual(stations[1].center, 37 + 2 * .pi, accuracy: 1e-9)
        XCTAssertEqual(sheet.flatLength - stations[1].end, 4, accuracy: 1e-9)
        let csv = String(decoding: sheet.bendCSV(), as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(csv.count, 4); XCTAssertTrue(csv[0].hasSuffix("OutsideSetback_mm,Deduction_mm"))
        XCTAssertTrue(csv[2].hasSuffix(",5.000000000,3.716814693"))
        XCTAssertTrue(csv[2].hasPrefix("2,Down,-90.000000000,40.141592654,43.283185307,46.424777961,6.283185307,"))
    }

    @MainActor func testOpenHemsReturnParallelLegsAndUseTheNoseForOutsideDimensions() async throws {
        let sheet = try SheetMetalParameters(width: 24, thickness: 2, insideRadius: 3, kFactor: 0.5,
            runs: [45, 70, 45], bendDegrees: [180, -180],
            punches: [.init(run: 3, along: 15, across: 12, diameter: 4, alongFrom: .outsideStart)],
            runBasis: .outside)
        XCTAssertEqual(sheet.runs, [40, 60, 40]); XCTAssertEqual(sheet.cutouts[0].along, 10)
        XCTAssertEqual(sheet.bendStations.compactMap(\.openHemGap), [6, 6])
        XCTAssertEqual(sheet.flatLength, 140 + 8 * .pi, accuracy: 1e-9)
        let history = makeHistory()
        let (formed, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
        let volume = 2 * (24 * sheet.flatLength - 4 * Double.pi)
        XCTAssertEqual(formed.scene.properties.volume, volume, accuracy: 1e-5)
        XCTAssertEqual(formed.scene.properties.maximum.z, 18, accuracy: 1e-6)
        XCTAssertEqual(formed.scene.properties.maximum.x, 45, accuracy: 1e-6)
        XCTAssertEqual(formed.scene.properties.minimum.x, -25, accuracy: 1e-6)
        let flat = try SheetMetalParameters(width: 24, thickness: 2, insideRadius: 3, kFactor: 0.35, runs: sheet.runs,
            bendDegrees: sheet.bendDegrees, flat: true, punches: sheet.punchSeeds,
            bendDeductions: sheet.bendStations.map { $0.deduction })
        XCTAssertEqual(flat.outsideLengths, sheet.runDimensions)
        XCTAssertEqual(flat.bendStations[1].deduction, 10 - 4 * .pi, accuracy: 1e-9)
        XCTAssertEqual(flat.bendStations[1].kFactor, 0.5, accuracy: 1e-9)
        try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
        let replay = try await roundTrip(history, named: "Open hems.maccad")
        XCTAssertEqual(try firstBody(in: replay).scene.properties.volume, volume, accuracy: 1e-5)
    }

    @MainActor func testRolledEdgesKeepMajorArcsAndDevelopBothWays() async throws {
        for turn in [270.0, -300.0] {
            let sheet = try SheetMetalParameters(width: 30, thickness: 2, insideRadius: 10, kFactor: 0.5,
                runs: [52, 15], bendDegrees: [turn], runBasis: .outside)
            let bend = try XCTUnwrap(sheet.bendStations.first)
            XCTAssertNil(bend.openHemGap); XCTAssertEqual(bend.curlOpeningDegrees, 360 - abs(turn))
            XCTAssertEqual(sheet.runs, [40, 3])
            let length = 43 + 11 * abs(turn) * .pi / 180
            XCTAssertEqual(sheet.flatLength, length, accuracy: 1e-8)
            let history = makeHistory()
            let (stock, feature) = try await addBody(.sheetMetal(sheet), inputs: [], to: history)
            XCTAssertEqual(stock.scene.properties.volume, 60 * length, accuracy: 1e-5)
            XCTAssertEqual(stock.scene.properties.maximum.x, 52, accuracy: 1e-6)
            XCTAssertEqual(stock.scene.properties.maximum.z - stock.scene.properties.minimum.z, 24, accuracy: 1e-6)
            let flat = try SheetMetalParameters(width: 30, thickness: 2, insideRadius: 10, kFactor: 0.3,
                runs: sheet.runs, bendDegrees: [turn], flat: true, bendDeductions: [bend.deduction])
            XCTAssertEqual(flat.flatLength, length, accuracy: 1e-8)
            try await editFeature(feature.id, in: history) { $0.parameters = .sheetMetal(flat) }
            let replay = try await roundTrip(history, named: "Curl \(turn).maccad")
            XCTAssertEqual(try firstBody(in: replay).scene.properties.maximum.x, length, accuracy: 1e-6)
        }
    }

    func testCurlChecksTheThicknessOfBothLegsEvenInFlatMode() throws {
        for flat in [false, true] {
            for turn in [270.0, -270, 300, -300] {
                XCTAssertThrowsError(try SheetMetalParameters(width: 20, thickness: 2, insideRadius: 10, kFactor: 0.5,
                    runs: [40, 10], bendDegrees: [turn], flat: flat))
            }
            // At 300° the inner tangent lines meet 5.774 mm from the curl.
            // A shorter 5.5 mm tab still touches the side of a long return.
            XCTAssertThrowsError(try SheetMetalParameters(width: 20, thickness: 2, insideRadius: 10, kFactor: 0.5,
                runs: [5.5, 20], bendDegrees: [300], flat: flat))
        }
    }

    func testRejectsDegenerateAndMiscountedBendsOnReadAndCreate() throws {
        for turn in [0.0, 179.5, 359.1, -360, -.infinity, .nan] {
            XCTAssertThrowsError(try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.4,
                                                          runs: [20, 10], bendDegrees: [turn]))
        }
        let invalid = #"{"width":30,"thickness":2,"insideRadius":1,"kFactor":0.3,"runs":[2],"bendDegrees":[90],"flat":true}"#
        XCTAssertThrowsError(try JSONDecoder().decode(SheetMetalParameters.self, from: Data(invalid.utf8)))
    }
}

extension SheetMetalPartBTests {
    @MainActor func testFourEdgeTrayRoundTripAndDevelopedGeometry() async throws {
        let sides = SheetMetalParameters.Edge.allCases.map { edge in
            SheetMetalParameters.Flange(edge: edge, height: 16, relief: 2, holes: [.init(along: 14, rise: 7, diameter: 4)])
        }
        let folded = try SheetMetalParameters(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                              runs: [100], bendDegrees: [], flat: false,
                                              punches: [.init(run: 1, along: 10, across: 20, diameter: 6)],
                                              flanges: sides)
        let reopened = try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(folded))
        XCTAssertEqual(reopened, folded)
        var draft = SheetMetalDraft(reopened, unit: .inch)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch), leg = 16 + 2 * Double.pi
        XCTAssertEqual(flat.flatLength, 100 + 2 * leg, accuracy: 1e-8)
        XCTAssertEqual(flat.blankWidth, 60 + 2 * leg, accuracy: 1e-8)
        XCTAssertEqual(flat.flatPunchCenters.first, Point2(10 + leg, 20 + leg))
        XCTAssertEqual(flat.flangeLayout[0].holes[0].y, 9, accuracy: 1e-8)
        XCTAssertEqual(flat.flangeLayout[2].holes[0].x, leg + 86, accuracy: 1e-8)
        let volume = 2 * (6000 + 304 * leg - 25 * Double.pi)
        for sheet in [folded, flat] {
            let (body, _) = try await addBody(.sheetMetal(sheet), inputs: [], to: makeHistory())
            let properties = body.scene.properties
            XCTAssertEqual(properties.volume, volume, accuracy: 1e-5)
            XCTAssertEqual(properties.maximum.z, sheet.flat ? 2 : 21, accuracy: 1e-6)
            XCTAssertEqual(properties.maximum.x, sheet.flat ? flat.flatLength : 105, accuracy: 1e-6)
        }
        let edited = try draft.parameters(thickness: 3, unit: .inch)
        XCTAssertEqual(edited.flatLength - flat.flatLength, Double.pi / 2, accuracy: 1e-8)
        XCTAssertEqual(edited.flanges?.map(\.id), folded.flanges?.map(\.id))
        XCTAssertEqual(String(decoding: edited.bendCSV(), as: UTF8.self).components(separatedBy: ",Up,90,").count, 5)
        XCTAssertTrue(String(decoding: edited.punchCSV(), as: UTF8.self).contains("left-1"))
        XCTAssertEqual(String(decoding: edited.flatSVG(includeBends: true), as: UTF8.self).components(separatedBy: "<line ").count, 5)
        XCTAssertEqual(String(decoding: try edited.flatDXF(includeBends: true), as: UTF8.self).components(separatedBy: "CIRCLE").count, 6)
    }

    @MainActor func testCrossBendWindowsDevelopRefoldAndPreserveMaterialAtMidThickness() async throws {
        typealias Sheet = SheetMetalParameters
        let service = geometry
        let a = Sheet.Flange.Window(along: 24, width: 12, baseDepth: 8, rise: 6)
        let b = Sheet.Flange.Window(along: 38, width: 14, baseDepth: 5, rise: 7)
        let faces: [Sheet.Flange] = [
            .init(edge: .front, height: 18, relief: 2, degrees: -60, windows: [a]),
            .init(edge: .right, height: 22, relief: 3, degrees: 105, insideRadius: 5, windows: [b])]
        func make(_ flat: Bool, open: [Sheet.Edge] = [], cut: Bool = true) throws -> Sheet {
            var walls = faces
            if !cut { for i in walls.indices { walls[i].windows = nil } }
            return try Sheet(width: 60, thickness: 2, insideRadius: 3, kFactor: 0.5, runs: [80],
                             bendDegrees: [], flat: flat, flanges: walls, unfoldedEdges: open)
        }
        let source = try make(false)
        let decoded = try JSONDecoder().decode(Sheet.self, from: JSONEncoder().encode(source))
        XCTAssertEqual(decoded, source)
        let lengthA = 14 + 4 * Double.pi / 3, lengthB = 12 + 6 * Double.pi * 105 / 180
        let windows = source.flangeLayout.flatMap(\.windows)
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0].half.x * 2, 12)
        XCTAssertEqual(windows[0].half.y * 2, lengthA, accuracy: 1e-7)
        XCTAssertEqual(windows[1].half.x * 2, lengthB, accuracy: 1e-7)
        XCTAssertEqual(windows[1].half.y * 2, 14)
        XCTAssertEqual(source.blankCutouts.count, 2)
        XCTAssertEqual(source.flatGeometry(includeBends: false).curves.count, source.blankPerimeter.count + 8)
        XCTAssertEqual(String(decoding: source.punchCSV(), as: UTF8.self).components(separatedBy: ",bendWindow,").count, 3)
        let full = try await make(false, cut: false).makeSolid(id: CADID(), using: service)
        let stock = try await service.properties(of: full).volume
        for form in [source, try make(false, open: [.front]), try make(false, open: [.right]), try make(true)] {
            let solid = try await form.makeSolid(id: CADID(), using: service)
            let volume = try await service.properties(of: solid).volume
            XCTAssertEqual(stock - volume, 2 * (12 * lengthA + 14 * lengthB), accuracy: 1e-5)
            XCTAssertEqual(try form.flatDXF(includeBends: true), try source.flatDXF(includeBends: true))
        }
    }

    func testCrossBendWindowGuardsBothSkinsAndAdjacentCuts() throws {
        typealias Sheet = SheetMetalParameters
        let opening = Sheet.Flange.Window(along: 18, width: 12, baseDepth: 8, rise: 6)
        func make(_ second: Sheet.Flange.Window? = nil, hole: Bool = false, base: Bool = false) throws -> Sheet {
            try Sheet(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.4, runs: [80], bendDegrees: [],
                      punches: base ? [.init(run: 1, along: 18, across: 8, diameter: 4)] : [],
                      flanges: [.init(edge: .front, height: 16, relief: 3,
                                      holes: hole ? [.init(along: 18, rise: 7, diameter: 4)] : nil,
                                      windows: [opening] + [second].compactMap { $0 })])
        }
        XCTAssertNoThrow(try make())
        XCTAssertThrowsError(try make(hole: true))
        XCTAssertThrowsError(try make(base: true))
        XCTAssertThrowsError(try make(opening))
        XCTAssertThrowsError(try make(.init(along: 74, width: 7, baseDepth: 4, rise: 4)))
        XCTAssertThrowsError(try make(.init(along: 46, width: 7, baseDepth: 4, rise: 16)))
        XCTAssertThrowsError(try make(.init(along: 46, width: 7, baseDepth: 50, rise: 5)))
    }

    @MainActor func testSelectiveUnfoldUsesMeasuredAllowanceAndMovesDownstreamPunches() async throws {
        let service = geometry
        typealias Sheet = SheetMetalParameters
        let punch = Sheet.Punch(run: 3, along: 8, across: 10, diameter: 4)
        func make(_ open: [Int], flat: Bool = false) throws -> Sheet {
            try Sheet(width: 24, thickness: 2, insideRadius: 2, kFactor: 0.5, runs: [16, 36, 16],
                      bendDegrees: [90, 90], flat: flat, punches: [punch], bendAllowances: [5, nil], unfoldedBends: open)
        }
        for invalid in [[0], [3], [1, 1]] { XCTAssertThrowsError(try make(invalid)) }
        let firstOpen = try make([1])
        let reopened = try JSONDecoder().decode(Sheet.self, from: JSONEncoder().encode(firstOpen))
        XCTAssertEqual(firstOpen, reopened)
        XCTAssertEqual(try firstOpen.flatDXF(includeBends: true), try make([]).flatDXF(includeBends: true))
        let equivalent = try Sheet(width: 24, thickness: 2, insideRadius: 2, kFactor: 0.5, runs: [57, 16],
                                   bendDegrees: [90], punches: [.init(run: 2, along: 8, across: 10, diameter: 4)])
        for (a, b) in [(reopened, equivalent), (try make([2, 1]), try make([], flat: true))] {
            let s = try await a.makeSolid(id: CADID(), using: service)
            let t = try await b.makeSolid(id: CADID(), using: service)
            let forward = try await service.materialDifference(s, minus: t, includeMesh: false)
            let reverse = try await service.materialDifference(t, minus: s, includeMesh: false)
            XCTAssertEqual(forward.volume + reverse.volume, 0, accuracy: 1e-6)
        }
        var draft = SheetMetalDraft(try make([2]), unit: .mm)
        draft.removeBend(draft.bends[0].id)
        let shifted = try draft.parameters(thickness: 2, unit: .mm)
        XCTAssertEqual(shifted.unfoldedBends, [1])
        XCTAssertEqual(shifted.punchSeeds.first?.run, 2)
    }

    @MainActor func testUnfoldedTrayKeepsBaseAndOtherWallsFixedWithoutChangingBlank() async throws {
        typealias Sheet = SheetMetalParameters
        func tray(_ open: [Sheet.Edge], flat: Bool = false) throws -> Sheet {
            try Sheet(width: 50, thickness: 2, insideRadius: 2, kFactor: 0.5, runs: [100], bendDegrees: [],
                      flat: flat, flanges: [
                       .init(edge: .front, height: 16, relief: 5, holes: [.init(along: 30, rise: 7, diameter: 4)],
                             degrees: -60, endRelief: 15),
                       .init(edge: .right, height: 20, relief: 2)], unfoldedEdges: open)
        }
        XCTAssertThrowsError(try tray([.front, .front]))
        XCTAssertThrowsError(try tray([.left]))
        let staged = try tray([.front])
        let service = geometry
        let original = try tray([])
        XCTAssertEqual(staged.flatSVG(includeBends: true), original.flatSVG(includeBends: true))
        XCTAssertEqual(staged.punchCSV(), original.punchCSV())
        XCTAssertEqual(staged.bendCSV(), original.bendCSV())
        for (form, minimum, height) in [(staged, -16 - Double.pi, 24.0),
                                        (try tray([.front, .right]), -16 - Double.pi, 2.0),
                                        (try tray([.front], flat: true), 0.0, 2.0)] {
            let solid = try await form.makeSolid(id: CADID(), using: service)
            let p = try await service.properties(of: solid)
            XCTAssertEqual(p.minimum.y, minimum, accuracy: 1e-7)
            XCTAssertEqual(p.maximum.z, height, accuracy: 1e-7)
            let expected = 5000 + 80 * (16 + Double.pi) + 46 * (20 + 1.5 * Double.pi) - 4 * Double.pi
            XCTAssertEqual(p.volume, expected * 2, accuracy: 1e-5)
        }
        var draft = SheetMetalDraft(try tray([.front], flat: true), unit: .mm)
        draft.flat = false
        XCTAssertEqual(try draft.parameters(thickness: 2, unit: .mm), staged)
    }

    @MainActor func testFlangeFormulasStayOnTheirEdgesThroughUnitChangesDeletionAndRebuild() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        func values(_ h: Int, _ angle: Int) throws -> [DocumentParameter] {
            try [.init(name: "leg", kind: .length, formula: .init("\(h) mm", unit: .mm)),
                 .init(name: "fold", kind: .angle, formula: .init("\(angle) deg", unit: .mm)),
                 .init(name: "neutral", kind: .number, formula: .init("0.4", unit: .mm))]
        }
        document.applyParameters(try values(20, 65), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        document.beginCommand(.sheetMetal)
        await document.applyCommand {
            $0.sheet.tray = true
            $0.sheet.firstRun = "110"
            $0.sheet.flanges = [.init(edge: .right, height: 12, relief: 2),
                                .init(edge: .back, height: 15, relief: 1, endRelief: 3, insideRadius: 2, kFactor: 0.3)]
            $0.sheet.flangeInputs = [.flange(.right, .height): "leg", .flange(.back, .degrees): "-fold",
                                     .flange(.back, .height): "leg + 2", .flange(.back, .relief): "leg / 10",
                                     .flange(.back, .endRelief): "leg / 5", .flange(.back, .insideRadius): "leg / 8",
                                     .flange(.back, .kFactor): "neutral"]
        }
        let id = try document.firstBody().version.featureId
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.editFeature(id)
        await document.applyCommand {
            XCTAssertEqual($0.sheet.flangeInputs[.flange(.back, .degrees)], "-fold")
            $0.sheet.flanges.removeFirst()
            $0.sheet.flat = true
        }
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        XCTAssertEqual(feature.expressions.count, 6)
        XCTAssertEqual(feature.expressions.first { $0.field == .flange(.back, .height) }?.formula.lengthUnit, .mm)
        document.applyParameters(try values(24, 75), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        let result = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .sheetMetal(let sheet) = result.parameters else { return XCTFail() }
        let side = try XCTUnwrap(sheet.flanges?.first)
        XCTAssertEqual(side.edge, .back)
        XCTAssertEqual(side.height, 26)
        XCTAssertEqual(side.degrees, -75, accuracy: 1e-7)
        XCTAssertEqual(side.relief, 2.4)
        XCTAssertEqual(side.endRelief, 4.8)
        XCTAssertEqual(side.insideRadius, 3)
        XCTAssertEqual(side.kFactor, 0.4)
        XCTAssertEqual(sheet.blankWidth, sheet.width + 26 + (3 + sheet.thickness * 0.4) * .pi * 75 / 180, accuracy: 1e-7)
    }

    @MainActor func testSignedPartialFlangesKeepNormalHolesAndDevelopAtLocalRadius() async throws {
        typealias Flange = SheetMetalParameters.Flange
        let front = Flange(edge: .front, height: 16, relief: 2, holes: [.init(along: 65, rise: 9, diameter: 4)],
                           degrees: 60, endRelief: 8, insideRadius: 4, kFactor: 0.5)
        let back = Flange(edge: .back, height: 20, relief: 2, holes: [.init(along: 30, rise: 6, diameter: 4)], degrees: -45)
        let folded = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                              runs: [80], bendDegrees: [], flat: false, flanges: [front, back])
        let saved = try JSONDecoder().decode(SheetMetalParameters.self, from: JSONEncoder().encode(folded))
        XCTAssertEqual(saved, folded)
        var draft = SheetMetalDraft(saved, unit: .inch)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .inch)
        let first = 16 + 5 * Double.pi / 3, last = 20 + Double.pi
        let volume = 2 * (3200 + 70 * first + 76 * last - 8 * Double.pi)
        XCTAssertEqual(flat.blankWidth, 40 + first + last, accuracy: 1e-7)
        let a = flat.flangeLayout[0], b = flat.flangeLayout[1]
        XCTAssertEqual(a.start.x, 2)
        XCTAssertEqual(a.end.x, 72)
        XCTAssertEqual(a.holes[0].y, 7, accuracy: 1e-7)
        XCTAssertEqual(b.holes[0].x, 50)
        XCTAssertEqual(b.holes[0].y, flat.blankWidth - 14, accuracy: 1e-7)
        let csv = String(decoding: flat.bendCSV(), as: UTF8.self)
        XCTAssertTrue(csv.contains("front,Up,60,") && csv.contains("back,Down,45,"))
        let svg = String(decoding: flat.flatSVG(includeBends: true), as: UTF8.self)
        XCTAssertTrue(svg.contains("BEND_UP") && svg.contains("BEND_DOWN"))
        for shape in [folded, flat] {
            let (body, _) = try await addBody(.sheetMetal(shape), inputs: [], to: makeHistory())
            let p = body.scene.properties
            XCTAssertEqual(p.volume, volume, accuracy: 1e-5)
            if !shape.flat {
                let s = sin(Double.pi / 3), c = cos(Double.pi / 4)
                XCTAssertEqual(p.minimum.y, -(6 * s + 8), accuracy: 1e-6)
                XCTAssertEqual(p.maximum.z, 4 + 16 * s, accuracy: 1e-6)
                XCTAssertEqual(p.minimum.z, -3 + 3 * c - 20 * c, accuracy: 1e-6)
            }
        }
        draft.flanges[0].kFactor = 0.2
        let adjusted = try draft.parameters(thickness: 2, unit: .inch)
        XCTAssertEqual(adjusted.blankWidth - flat.blankWidth, -0.6 * Double.pi / 3, accuracy: 1e-7)
        draft.flanges[0].endRelief = 14
        XCTAssertThrowsError(try draft.parameters(thickness: 2, unit: .inch))
    }

    @MainActor func testOverbentWallsCannotPassThroughOneAnotherInEitherForm() async throws {
        let service = geometry
        for flat in [false, true] {
            func make(_ h: Double) throws -> SheetMetalParameters {
                let sides: [SheetMetalParameters.Flange] = [.front, .back].map {
                    .init(edge: $0, height: h, relief: 2, degrees: 135)
                }
                return try SheetMetalParameters(width: 24, thickness: 1.5, insideRadius: 2, kFactor: 0.4,
                                                runs: [48], bendDegrees: [], flat: flat, flanges: sides)
            }
            _ = try await make(12).makeSolid(id: CADID(), using: service)
            do {
                _ = try await make(32).makeSolid(id: CADID(), using: service)
                XCTFail("Crossing return flanges were accepted")
            } catch let failure as ModelInputError {
                XCTAssertTrue(failure.localizedDescription.contains("meet when folded"))
            }
        }
    }

    @MainActor func testTrayEditorChangesOnlyTheSelectedEdge() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        document.beginCommand(.sheetMetal)
        await document.applyCommand {
            $0.sheet.tray = true
            $0.sheet.firstRun = "90"
            $0.sheet.flanges[0].holes = [.init(along: 15, rise: 7, diameter: 4)]
        }
        let folded = try document.firstBody()
        document.editFeature(folded.version.featureId)
        await document.applyCommand {
            $0.sheet.flanges.removeAll { $0.edge == .left }
            $0.sheet.flat = true
        }
        let flat = try document.firstBody()
        XCTAssertEqual(flat.id, folded.id)
        XCTAssertEqual(flat.scene.properties.maximum.x, 106 + 2.63 * .pi / 2, accuracy: 1e-6)
        XCTAssertEqual(flat.scene.properties.maximum.y, 92 + 2.63 * .pi, accuracy: 1e-6)
    }

    func testEdgeFlangeValidationAndSingleSideBlank() throws {
        func stock(_ sides: [SheetMetalParameters.Flange]) throws -> SheetMetalParameters {
            try SheetMetalParameters(width: 30, thickness: 1, insideRadius: 1, kFactor: 0.4,
                                     runs: [50], bendDegrees: [], flat: false, flanges: sides)
        }
        var side = SheetMetalParameters.Flange(edge: .right, height: 10, relief: 1)
        XCTAssertEqual(try stock([side]).blankWidth, 30); XCTAssertThrowsError(try stock([side, side]))
        for angle in [0, 0.9, -180, 180, 270] {
            side.degrees = angle
            XCTAssertThrowsError(try stock([side]))
        }
        side.degrees = 90
        side.holes = [.init(along: 3, rise: 5, diameter: 4)]
        XCTAssertThrowsError(try stock([side]))
        side.holes = [.init(along: 10, rise: 1, diameter: 4)]
        XCTAssertThrowsError(try stock([side]))
        side.holes = [.init(along: 10, rise: 5, diameter: 4), .init(along: 13, rise: 5, diameter: 4)]
        XCTAssertThrowsError(try stock([side]))
    }
}
