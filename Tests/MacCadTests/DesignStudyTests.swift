import AppKit
import Foundation
import MacCadSketch
import MacCadPersistence
import XCTest
@testable import MacCad
@testable import MacCadCore

final class DesignStudyTests: XCTestCase {
    func testTurningSetupRejectsUndersizeBlanksAndFlagsGaugingAndReach() throws {
        let shape = TurningProfile([Point2(0,10),Point2(10,10),Point2(10,8),Point2(12,8),
                                    Point2(12,10),Point2(30,10),Point2(30,4),Point2(0,4)])
        var tools = TurningSetup.sample(shape)
        tools.swingMM = 18
        let land = try XCTUnwrap(shape.diameters.first { $0.value == 20 }?.key)
        let readings = [20.01,20.02].map { TurningSetup.Reading(dimension:land,actualMM:$0,lowerMM:0,upperMM:0.01) }
        let result = try TurningSetup.plan(shape,volume:1000,tooling:tools,readings:readings)
        XCTAssertEqual(result.inspection.map(\.passed),[true,false])
        XCTAssertTrue(result.operations.contains { $0.operation == "Groove" && $0.issue != nil })
        XCTAssertTrue(result.operations.contains { $0.operation == "Bore land" && $0.side == "Review" })
        XCTAssertTrue(result.warnings.contains { $0.contains("swing") })
        XCTAssertEqual(result.removalMM3,Double.pi*121*34-1000,accuracy:1e-8)
        let quote = try XCTUnwrap(result.quoted(.init()).estimate)
        XCTAssertTrue(quote.tooling.contains { $0.contains("2 mm") })
        XCTAssertTrue(quote.tooling.contains { $0.contains("Ø8 mm") })
        XCTAssertEqual(quote.review,result.warnings)
        XCTAssertEqual(quote.screening,"inspectionFailed")
        // A narrow entry at the left forces the boring bar to enter from the right.
        let restricted = TurningProfile([Point2(0,10),Point2(15,10),Point2(15,9),Point2(30,9),
            Point2(30,6),Point2(8,6),Point2(8,5),Point2(3,5),Point2(3,2),Point2(0,2)])
        var tooling = TurningSetup.sample(restricted)
        tooling.barDiameterMM = 6
        let estimate = try TurningSetup.plan(restricted,volume:1000,tooling:tooling).quoted(.init()).estimate
        XCTAssertTrue(try XCTUnwrap(estimate).tooling.contains { $0.contains("27 mm reach") })
        tools.stockDiameterMM = 19
        XCTAssertThrowsError(try TurningSetup.plan(shape,volume:1000,tooling:tools))
    }

    func testAdapterChecksBothRimsAndRejectsIncompatibleRecesses() throws {
        let first = PlateRecipe.Ring(count: 12, diameter: 78, phase: 15, cutRadius: 5.25, pitchName: "p", phaseName: "a", holeDiameter: 5.5)
        let second = PlateRecipe.Ring(count: 12, diameter: 84, phase: 12, cutRadius: 5.25, pitchName: "p", phaseName: "a", holeDiameter: 5.5)
        let cb = AdapterRing.Seat(diameterMM: 10.5, depthMM: 5.5)
        func design(outside: Double = 100, bore: Double = 52, fixed: Bool = false, recess: Bool = false) throws -> PlateAdapter {
            try PlateAdapter(front: .init(source: first, seat: cb), back: .init(source: second, seat: recess ? cb : nil),
                             outside: outside, bore: bore, thickness: 12, web: 2, rotate: !fixed)
        }
        let bad = try design(fixed: true)
        XCTAssertFalse(bad.feasible); XCTAssertLessThan(bad.chosenWeb, 0)
        XCTAssertEqual(bad.windows.count, 2)
        let cleared = try design()
        XCTAssertTrue(cleared.feasible); XCTAssertEqual(cleared.chosenWeb, 2.983032053, accuracy: 1e-8)
        XCTAssertEqual(cleared.turn(to: cleared.phase), -12, accuracy: 1e-8)
        XCTAssertEqual(cleared.volume, 57773.8889, accuracy: 1e-4); XCTAssertFalse(try design(outside: 93).feasible)
        XCTAssertFalse(try design(bore: 64).feasible); XCTAssertTrue(try design(recess: true).windows.isEmpty)
        XCTAssertThrowsError(try design(bore: 101))
        let inner = PlateRecipe.Ring(count: 12, diameter: 70, phase: 15, cutRadius: 7, pitchName: "p", phaseName: "a", holeDiameter: 5.5)
        let wide = try PlateAdapter(front: .init(source: first, seat: cb), back: .init(source: inner, seat: .init(diameterMM: 14, depthMM: 5)),
                                    outside: 100, bore: 40, thickness: 12, web: 2, rotate: false)
        XCTAssertEqual(try XCTUnwrap(wide.report["maximumBoreDiameterMM"] as? Double), 52, accuracy: 1e-9)
    }

    func testBoltCircleToleranceCatchesAnInteriorMinimumAndClosesTheLastWindow() throws {
        let ring = PlateRecipe.Ring(count: 12, diameter: 80, phase: 15, cutRadius: 4, pitchName: "pitch", phaseName: "angle", holeDiameter: 8)
        let fixed = [PlateRecipe.Cut(center: SIMD2(106, 65), radius: 3, ring: nil)], phase = Double.pi / 12
        var fit = PlateClocking(center: SIMD2(65, 65), ring: ring, fixed: fixed, radius: 40)
        for radius in [36.0, 44.0] {
            let endpoint = PlateClocking(center: fit.center, ring: ring, fixed: fixed, radius: radius)
            XCTAssertGreaterThan(endpoint.measure(phase).web, 4)
        }
        fit.radiusTolerance = 4
        let worst = fit.measure(phase)
        XCTAssertEqual(worst.web, 41 * sin(phase) - 7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(worst.witness["atDiameterMM"] as? Double), 82 * cos(phase), accuracy: 1e-9)
        XCTAssertTrue(fit.windows(web: 4).isEmpty); XCTAssertFalse(fit.windows(web: 3.5).isEmpty)
        fit.phaseTolerance = Double.pi / 180
        XCTAssertTrue(fit.windows(web: 3.5).isEmpty)
        XCTAssertEqual(fit.measure(phase).web, 41 * sin(phase - fit.phaseTolerance) - 7, accuracy: 1e-9)
    }

    func testClockingFindsNarrowWindowsAndExplainsBlockedRotations() throws {
        let ring = PlateRecipe.Ring(count: 12, diameter: 80, phase: 0, cutRadius: 4, pitchName: "pitch", phaseName: "angle", holeDiameter: 8)
        let edge = PlateClocking(center: SIMD2(80, 45), ring: ring, fixed: [], radius: 40)
        let best = edge.optimum(near: 0)
        XCTAssertEqual(best, .pi / 12, accuracy: 1e-8)
        let gap = 45 - 4 - 40 * cos(Double.pi / 12)
        XCTAssertEqual(edge.measure(best).web, gap, accuracy: 1e-8)
        let tiny = edge.windows(web: gap - 1e-7)
        XCTAssertEqual(tiny.count, 1); XCTAssertTrue(tiny[0].contains(best))
        XCTAssertLessThan(tiny[0].upperBound - tiny[0].lowerBound, 1e-6)
        XCTAssertTrue(edge.windows(web: gap + 1e-7).isEmpty)
        let center = SIMD2(65.0, 65.0)
        let fixed = [PlateRecipe.Cut(center: SIMD2(106, 68), radius: 3, ring: nil),
                     PlateRecipe.Cut(center: center, radius: 34, ring: nil)]
        let fit = PlateClocking(center: center, ring: ring, fixed: fixed, radius: 40)
        XCTAssertTrue(fit.windows(web: 2.01).isEmpty)
        let spans = fit.windows(web: 2), nearest = try XCTUnwrap(fit.nearest(in: spans, to: 0))
        XCTAssertGreaterThan(nearest, fit.pitch / 2); XCTAssertEqual(fit.measure(nearest).web, 2, accuracy: 1e-9)
        for i in 0..<360 {
            let phase = fit.pitch * Double(i) / 360
            XCTAssertEqual(spans.contains { $0.contains(phase) }, fit.measure(phase).web >= 2 - 1e-10)
        }
    }

    func testBoltCircleRequiresEveryHoleAndHandlesPhaseAcrossZero() throws {
        let center = SIMD2(90.0, 60.0)
        for phase in [0.0, 15, 29.75] {
            var points = (0..<12).map { i in
                let angle = (phase + 30 * Double(i)) * Double.pi / 180
                return center + SIMD2(cos(angle), sin(angle)) * 39
            }
            let ring = try XCTUnwrap(PlateRecipe.boltCircle(points.reversed(), about: center))
            XCTAssertEqual(ring.phase, phase, accuracy: 1e-7); XCTAssertEqual(ring.diameter, 78, accuracy: 1e-7)
            XCTAssertEqual(ring.ordered, points)
            XCTAssertNil(PlateRecipe.boltCircle(Array(points.dropLast()), about: center))
            points[2].y += 0.005
            XCTAssertNil(PlateRecipe.boltCircle(points, about: center))
        }
    }

    @MainActor func testRepairPrefersFewerStepsThenFewerEditsWithinCheckBudget() throws {
        typealias Object = MacCadMCP.Object
        var m = PartManifest(occt: "tests")
        let names = ["width", "pitch", "depth"]
        m.setParameters(try names.map { DocumentParameter(name: $0, kind: .length, formula: try .init("10 mm", unit: .mm)) })
        let checks = try DesignRequirements(.init(values: ["requirements": [["name": "Fit", "assembly": [:]] as Object]]))
        let drivers = names.map { ["name": $0, "step": 0.25, "decrease": 2, "increase": 2] as Object }
        func search(_ inputs: [Object]) throws -> RepairSearch {
            try RepairSearch(.init(values: ["drivers": inputs, "maxTrials": 32]), in: m, checks: checks)
        }
        let r = try search(drivers)
        XCTAssertEqual(r.space, 125)
        XCTAssertEqual(r.candidates.map(\.offsets), [[0,0,0], [-1,0,0], [1,0,0], [0,-1,0], [0,1,0], [0,0,-1], [0,0,1], [-2,0,0]])
        let joint = try search([["name": "depth", "step": 0.4, "increase": 0, "decrease": 1],
                                ["name": "width", "step": 0.1, "increase": 1, "decrease": 0]])
        XCTAssertEqual(joint.candidates.last?.values, [9.6, 10.1]); XCTAssertEqual(joint.candidates.last?.steps, 2)
        XCTAssertTrue(r.edits(at: 0).isEmpty); XCTAssertEqual(r.edits(at: 7).first?["to"] as? Double, 9.5)
        for (key, value) in [("increase", 17.0), ("decrease", -1.0), ("step", 0.0), ("step", 1e-22)] {
            var bad = drivers[0]
            bad[key] = value
            XCTAssertThrowsError(try search([bad]))
        }
        XCTAssertThrowsError(try search([drivers[0], drivers[0]]))
        XCTAssertThrowsError(try search([["name": "width", "step": 1, "decrease": 0, "increase": 0]]))
    }

    @MainActor func testStoredDesignChecksFollowParameterIdentityAndRejectUnknownFields() throws {
        var part = PartManifest(occt: "tests")
        let width = DocumentParameter(name: "width", kind: .length, formula: try .init("14 mm", unit: .mm))
        part.setParameters([width])
        let json = Data(#"[{"name":"Fits","assembly":{},"deviations":[{"name":"width","lower":-0.1,"upper":0.2}]}]"#.utf8)
        let saved = try SavedDesignChecks(json: json, in: part)
        part.designRequirements = saved
        let copy = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(part))
        XCTAssertEqual(part, copy)
        try part.renameParameter("width", to: "key_width")
        let rules = try MacCadMCP.storedChecks(part)
        let bands = try XCTUnwrap(rules.first?["deviations"] as? [MacCadMCP.Object])
        XCTAssertEqual(bands.first?["name"] as? String, "key_width")
        part.setParameters([])
        XCTAssertThrowsError(try MacCadMCP.storedChecks(part))
        part.setParameters([width])
        XCTAssertNotEqual(part.parameterIdentity(named: "width"), copy.parameterIdentity(named: "width"))
        XCTAssertThrowsError(try MacCadMCP.storedChecks(part))
        let unsupported = Data(#"[{"name":"Check","assembly":{},"command":"unknown"}]"#.utf8)
        part.designRequirements = try SavedDesignChecks(json: unsupported, in: part)
        XCTAssertThrowsError(try MacCadMCP.storedChecks(part))
        part.designRequirements = nil
        XCTAssertThrowsError(try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: part))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(part), as: UTF8.self).contains("designRequirements"))
    }

    @MainActor func testToleranceBudgetBracketsAsymmetricBandsAndWithholdsUnverifiedResults() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        let thickness = DocumentParameter(name: "thickness", kind: .length, formula: try .init("4 mm", unit: .mm))
        try await setParameters([thickness], in: h)
        let sketch = try await add(Feature.rectSketch(.zero, Point2(10, 6)), to: h)
        var feature = Feature.extrude(sketch.id, distance: 4)
        feature.expressions = [.init(field: .amount, formula: try .init("thickness", unit: .mm))]
        try await append(feature, to: h)
        let before = h.current.evaluationID
        let source = MacCadMCP.InspectionSource(part: h.current, details: [:], validate: {})
        let service = geometry
        func search(_ ceiling: Double, lower: Double = -0.01) async throws -> Object {
            let budget = try ToleranceBudget(.init(values: [
                "name": "Stock", "maxMultiple": 7,
                "increments": [["name": "thickness", "lower": lower, "upper": 0.05] as Object],
                "constraints": [["metric": "heightMM", "maximum": ceiling] as Object]
            ]))
            return try await budget.run(source, geometry: service)
        }
        let sweep: Object = ["motionID": "wheel", "unit": "rad", "start": 0, "target": 1]
        var study: Object = ["axes": [["name": "thickness", "values": Array(1...9)] as Object],
                             "objective": "volumeMM3", "requirements": [["name": "Arc", "travel": sweep] as Object]]
        XCTAssertThrowsError(try DesignStudy(.init(values: study), part: h.current))
        let band: Object = ["name": "thickness", "lower": -0.01, "upper": 0.01]
        let check: Object = ["name": "Stock", "constraints": [["metric": "heightMM", "maximum": 12] as Object],
                             "deviations": [band]]
        study["requirements"] = [check]
        _ = try DesignStudy(.init(values: study), part: h.current)
        study["constraints"] = check["constraints"]
        study["deviations"] = [band]
        XCTAssertThrowsError(try DesignStudy(.init(values: study), part: h.current))
        let result = try await search(4.25)
        XCTAssertEqual(result["passingMultiple"] as? Int, 5); XCTAssertEqual(result["failingMultiple"] as? Int, 6)
        let test = try DesignRequirements(.init(values: result))
        let replay = try await test.verify(source, geometry: service, requirePass: true)
        XCTAssertEqual(replay["passed"] as? Bool, true)
        let limited = try await search(5)
        XCTAssertEqual(limited["status"] as? String, "atLimit"); XCTAssertNil(limited["failingMultiple"])
        for (limit, lower, reason) in [(3.9, -0.01, "nominalFailed"), (4.02, -0.01, "firstStepFailed"), (5.0, -1.0, "inconclusive")] {
            let stopped = try await search(limit, lower: lower)
            XCTAssertEqual(stopped["status"] as? String, reason); XCTAssertNil(stopped["requirements"])
        }
        XCTAssertEqual(h.current.evaluationID, before)
    }

    @MainActor func testRequirementsShareCornerBudgetAndRejectAmbiguousNames() throws {
        typealias Object = MacCadMCP.Object
        let limit: Object = ["metric": "heightMM", "maximum": 12]
        let bands = (0..<5).map { ["name": "d\($0)", "lower": -1, "upper": 1] as Object }
        let first: Object = ["name": "Envelope", "constraints": [limit], "deviations": bands]
        var second: Object = ["name": "Height", "constraints": [limit]]
        func parse() throws {
            _ = try DesignRequirements(.init(values: ["requirements": [first, second]]))
        }
        try parse()
        second["deviations"] = [bands[0]]
        XCTAssertThrowsError(try parse())
        second["deviations"] = nil
        second["name"] = " envelope "
        XCTAssertThrowsError(try parse())
        let nominal: Object = ["passed": false, "metrics": ["problems": [String]()]]
        XCTAssertTrue(DesignChecksSheet.passed(nominal))
        let failed: Object = ["passed": false, "metrics": ["problems": ["Gap is too small."]]]
        XCTAssertFalse(DesignChecksSheet.passed(failed))
        XCTAssertEqual(DesignChecksSheet.summary(failed), "Gap is too small.")
        let apply = try XCTUnwrap(MacCadMCP.tools.first { $0.name == "maccad_apply_plan" })
        let path: Object = ["motionID": "motion", "start": 3, "target": 12, "unit": "mm"]
        let motion: Object = ["name": "Feed", "travel": path]
        func accepts(_ row: Object) -> Bool {
            apply.accepts(["document": "doc", "planId": "id", "requirements": [first, row]])
        }
        XCTAssertTrue(accepts(motion))
        let inside = ["minimumMM": [-1, -1, 0], "maximumMM": [1, 1, 10]]
        let envelope = path.merging(["inside": inside]) { _, value in value }
        XCTAssertTrue(accepts(["name": "Stroke", "envelope": envelope]))
        XCTAssertFalse(accepts(["name": "Stroke", "envelope": path]))
        XCTAssertFalse(accepts(["name": "Stroke", "travel": envelope]))
        XCTAssertFalse(accepts(["name": "Stroke", "envelope": envelope, "travel": path]))
        let pathWithBands = motion.merging(["deviations": Array(bands.prefix(2))]) { _, v in v }
        XCTAssertTrue(accepts(pathWithBands))
        XCTAssertFalse(accepts(motion.merging(["deviations": Array(bands.prefix(3))]) { _, v in v }))
        let other = motion.merging(["name": "Return", "deviations": [bands[0]]]) { _, v in v }
        let bounded = try DesignRequirements(.init(values: ["requirements": [pathWithBands, other]]))
        XCTAssertEqual(bounded.travelCount, 8); XCTAssertEqual(bounded.cornerCount, 6)
        second = motion.merging(["name": "Step"]) { _, v in v }
        XCTAssertThrowsError(try DesignRequirements(.init(values: ["requirements": [pathWithBands, other, second]])))
        XCTAssertThrowsError(try DesignRequirements(.init(values: ["requirements": [first, other]])))
        XCTAssertFalse(accepts(["name": "Quick", "travel": path.merging(["adaptive": false]) { _, value in value }]))
        XCTAssertFalse(accepts(["name": "Mixed", "travel": path, "constraints": [limit]]))
        XCTAssertFalse(accepts(["name": "No units", "travel": path.filter { $0.key != "unit" }]))
        for bad in [[], [["name": "Empty"]], [first.merging(["requirePass": false]) { _, v in v }]] as [[Object]] {
            XCTAssertFalse(apply.accepts(["document": "doc", "planId": "id", "requirements": bad]))
        }
    }

    func testStackCountsOverlapsOnceAndExcludesExteriorSpace() {
        let end = SIMD3<Double>(0, 0, 30)
        func layer(_ a: Double, _ b: Double) -> MaterialStack.Layer {
            .init(body: CADID(), name: "Part", range: a...b)
        }
        let stack = MaterialStack(start: .zero, end: end, layers: [
            layer(20, 21), layer(5, 10), layer(2, 6), layer(9, 14), layer(4, 7), layer(21, 24)
        ])
        XCTAssertEqual(stack.material, 16); XCTAssertEqual(stack.overlap, 4)
        XCTAssertEqual(stack.gaps, [14...20]); XCTAssertEqual(stack.layers.first?.range, 2...6)
        XCTAssertTrue(MaterialStack.intersects(.zero, .one, from: end, to: .zero))
        XCTAssertFalse(MaterialStack.intersects(.zero, .one, from: end, to: SIMD3(0, 0, 2)))
        XCTAssertFalse(MaterialStack.intersects(.one, SIMD3(repeating: 4), from: end, to: .zero))
    }

    func testPassageSearchChecksInteriorVerticesRimIntersectionsAndEndCaps() {
        let end = SIMD3<Double>(10, 0, 0)
        var interior = PassageSearch(start: .zero, end: end, radius: 0.6)
        let center = SIMD3<Double>(0, 0.1, -0.2)
        for i in 0..<3 {
            let angle = Double(i) * 2 * .pi / 3
            interior.observe(center + SIMD3(5, 2 * cos(angle), 2 * sin(angle)))
        }
        let vertex = interior.next()
        XCTAssertEqual(vertex.upperRadius, 2, accuracy: 1e-9)
        XCTAssertEqual(vertex.offset.y, center.y, accuracy: 1e-9)
        XCTAssertEqual(vertex.offset.z, center.z, accuracy: 1e-9)

        var rim = PassageSearch(start: .zero, end: end, radius: 1)
        rim.observe(SIMD3(-3, 1, 0))
        let cap = rim.next()
        XCTAssertEqual(cap.upperRadius, sqrt(13), accuracy: 1e-9); XCTAssertEqual(cap.offset, SIMD3(0, -1, 0))
        rim.observe(SIMD3(13, -1, 0))
        let bisector = rim.next()
        XCTAssertEqual(bisector.upperRadius, sqrt(11), accuracy: 1e-9)
        XCTAssertEqual(abs(bisector.offset.z), 1, accuracy: 1e-9)
    }

}

final class DesignStudyPartBTests: XCTestCase {
    func testPassageChecksMidspanAndBothEndsOfTheFiniteSegment() async throws {
        let service = geometry, block = try await service.box(width: 10, depth: 6, height: 3)
        let start = SIMD3<Double>(-4, -3, 1), end = SIMD3<Double>(14, -3, 1)
        let side = try await service.segmentClearance(of: block, from: start, to: end)
        XCTAssertEqual(side.distance, 3, accuracy: 1e-7); XCTAssertEqual(side.axis.y, -3, accuracy: 1e-7)
        XCTAssertEqual(side.wall.y, 0, accuracy: 1e-7)
        let far = start + SIMD3(0, -1, 0)
        for pair in [(start, far), (far, start)] {
            let tip = try await service.segmentClearance(of: block, from: pair.0, to: pair.1)
            XCTAssertEqual(tip.distance, 5, accuracy: 1e-7); XCTAssertEqual(tip.axis, start)
        }
        let through = try await service.segmentClearance(of: block, from: start, to: SIMD3(14, 9, 1))
        XCTAssertEqual(through.distance, 0, accuracy: 1e-7)
        let embedded = try await service.segmentClearance(of: block, from: SIMD3(2, 1, 1), to: SIMD3(3, 1, 1))
        XCTAssertEqual(embedded.distance, 0, accuracy: 1e-7)
    }

    func testLineProbeHandlesTwoWallsClippedRaysAndBoundaryAmbiguity() async throws {
        let service = geometry, block = try await service.box(width: 10, depth: 6, height: 3)
        let core = try await service.box(width: 4, depth: 2, height: 5)
        let inset = try await service.transform(core, by: .init(translation: SIMD3(2, 2, -1)))
        let frame = try await service.cut(block, with: [inset])
        func spans(_ a: Double, _ b: Double, y: Double = 3) async throws -> [ClosedRange<Double>] {
            try await service.lineSpans(of: frame, from: SIMD3(a, y, 1), to: SIMD3(b, y, 1))
        }
        let both = try await spans(-1, 11)
        XCTAssertEqual(both, [1...3, 7...11])
        let clipped = try await spans(9, 1)
        XCTAssertEqual(clipped, [0...3, 7...8])
        let hole = try await spans(3, 5)
        XCTAssertTrue(hole.isEmpty)
        let solid = try await spans(7, 8)
        XCTAssertEqual(solid, [0...1])
        do {
            _ = try await spans(-1, 11, y: 0)
            XCTFail("A probe along a wall must not invent a thickness.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .unsupportedTopology)
        }
    }

    // A land can be flush on both faces and still lose stock on the far side
    // of the pin. One interior witness alone cannot establish containment.
    func testAnnularFixtureLandDetectsAnOppositeSidePocket() async throws {
        let service = geometry
        let plate = try await service.box(width: 20, depth: 20, height: 10)
        let sketch = SketchDraft(entities: [3.0, 5.0].map {
            SketchEntity(.circle(center: Point2(10, 10), radius: $0))
        })
        let tools = try await service.extrude(sketch, frame: SketchFrame(.xy), distance: 10)
        let land = try XCTUnwrap(tools.first?.solid)
        let supported = try await service.materialDifference(land, minus: plate, includeMesh: false)
        XCTAssertNil(supported.properties)

        let cutter = try await service.box(width: 0.5, depth: 0.5, height: 3)
        let pocket = try await service.transform(cutter, by: .init(translation: [5.75, 9.75, 8]))
        let relieved = try await service.cut(plate, with: [pocket])
        let missing = try await service.materialDifference(land, minus: relieved, includeMesh: true)
        XCTAssertEqual(missing.volume, 0.5, accuracy: 1e-8)
        XCTAssertNotNil(missing.mesh)
    }

    @MainActor func testMaterialDifferenceRetainsDisconnectedRegionsAndEmptyCuts() async throws {
        let service = geometry, block = try await service.box(width: 10, depth: 6, height: 3)
        let slab = try await service.box(width: 2, depth: 6, height: 3)
        let middle = try await service.transform(slab, by: .init(translation: SIMD3(4, 0, 0)))
        let ends = try await service.materialDifference(block, minus: middle, includeMesh: true)
        XCTAssertEqual(ends.volume, 144, accuracy: 1e-7); XCTAssertEqual(ends.properties?.solidCount, 2)
        XCTAssertNotNil(ends.mesh)
        let pieces = ends.regions.sorted { $0.minimum.x < $1.minimum.x }
        XCTAssertEqual(pieces.count, 2); XCTAssertEqual(try XCTUnwrap(pieces.first).maximum.x, 4, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(pieces.last).minimum.x, 6, accuracy: 1e-7)
        for shape in [middle, block] {
            let empty = try await service.materialDifference(shape, minus: block, includeMesh: true)
            XCTAssertEqual(empty.volume, 0); XCTAssertTrue(empty.regions.isEmpty)
            XCTAssertNil(empty.mesh)
        }
        let moved = try await service.transform(block, by: .init(translation: SIMD3(100, 0, 0)))
        let isolated = try await service.materialDifference(moved, minus: block, includeMesh: false)
        XCTAssertNil(isolated.mesh); XCTAssertEqual(isolated.volume, 180, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(isolated.properties).minimum.x, 100, accuracy: 1e-5)
    }

    @MainActor func testPairedGoalsRespectIndependentTargetsBoundsAndFailure() async throws {
        let history = makeHistory()
        try await setParameters(["a", "b"].map {
            DocumentParameter(name: $0, kind: .length, formula: try .init("4 mm", unit: .mm))
        }, in: history)
        func problem(upper: Double = 10, second: String = "depthMM") throws -> PairedGoal {
            let drivers = ["a", "b"].map { ["name": $0, "lower": 1, "upper": upper] as MacCadMCP.Object }
            let targets: [MacCadMCP.Object] = [["metric": "widthMM", "target": 13, "tolerance": 1e-6],
                                               ["metric": second, "target": 10, "tolerance": 1e-8]]
            return try PairedGoal(.init(values: ["drivers": drivers, "targets": targets]), in: history.current.package.manifest)
        }
        XCTAssertThrowsError(try problem(upper: 3)); XCTAssertThrowsError(try problem(second: "widthMM"))
        let base = DesignChecks.Reading(values: [.widthMM: 12, .depthMM: 12]), solve = try problem()
        var attempts = [[Double]]()
        let status = try await solve.solve(from: base, limit: 9) { v in
            attempts.append(v)
            return .init(values: [.widthMM: 2 * v[0] + v[1], .depthMM: v[0] + 2 * v[1]])
        }
        XCTAssertEqual(status, "converged")
        XCTAssertEqual(try XCTUnwrap(attempts.last?.first), 16.0 / 3, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(attempts.last?.last), 7.0 / 3, accuracy: 1e-6)
        let singular = try await solve.solve(from: base, limit: 9) { _ in base }
        XCTAssertEqual(singular, "singular")
        let invalid = try await solve.solve(from: base, limit: 9) { _ in nil }
        XCTAssertEqual(invalid, "invalidTrial")
        let stopped = try await problem(upper: 4.05).solve(from: base, limit: 3) { v in
            XCTAssertTrue(v.allSatisfy { (1...4.05).contains($0) })
            return .init(values: [.widthMM: 3 * v[0], .depthMM: 3 * v[1]])
        }
        XCTAssertEqual(stopped, "trialLimit")
    }

    @MainActor func testMCPPresentationIsFixedAtLaunchAndPreviewCannotTakeInput() async throws {
        XCTAssertEqual(try MCPMode.parse(["--mcp"]), .interactive)
        for mode in MCPMode.allCases {
            let args = ["--mcp", "--mcp-mode", mode.rawValue, "--mcp-tools", "studio"]
            XCTAssertEqual(try MCPMode.parse(args), mode)
            XCTAssertEqual(try MacCadMCP.Toolset.parse(args), [.studio])
        }
        XCTAssertEqual(try MCPMode.parse(["--mcp", "--mcp-mode=headless"]), .headless)
        XCTAssertEqual(MCPMode.allCases.count, 3)
        XCTAssertEqual(try MCPMode.parse(["--mcp-mode", "preview", "--mcp-review"]), .preview)
        for flags in [[], ["hidden"], ["collaborate"], ["headless", "--mcp-review"], ["preview", "--mcp-mode=headless"]] {
            XCTAssertThrowsError(try MCPMode.parse(["--mcp", "--mcp-mode"] + flags))
        }

        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let panel = MCPPreviewPanel(document: doc)
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        let host = try XCTUnwrap(panel.contentView)
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(host.hitTest(NSPoint(x: host.bounds.midX, y: host.bounds.midY)))
    }

    @MainActor func testMCPDisconnectKeepsUnsavedWorkInRecovery() async throws {
        let root = try temporaryFolder()
        func disconnect() async throws -> UInt64 {
            let doc = try makeDocument(recoveryRoot: root)
            await doc.openTemplate(.parametricBox).value
            try await doc.preserveMCPWork()
            XCTAssertTrue(doc.dirty)
            XCTAssertNil(doc.url)
            return doc.part.package.manifest.revision
        }
        let revision = try await disconnect()
        let offers = await RecoveryStore.offers(in: root)
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: root)
        let restored = try await claim.load()
        XCTAssertEqual(restored.manifest.revision, revision)
    }

    @MainActor func testFocusedCatalogsRetainSchemasAndLimitPlanCommands() throws {
        typealias Catalog = MacCadMCP.Toolset
        let all = MacCadMCP.tools
        XCTAssertEqual(MacCadMCP.catalog(try Catalog.parse(["--mcp"])).map(\.name), all.map(\.name))
        for arguments in [["--mcp-tools"], ["--mcp-tools", "stuido"], ["--mcp-tools", "inspect,"],
                          ["--mcp-tools", "studies", "--mcp-tools", "studio"]] {
            XCTAssertThrowsError(try Catalog.parse(arguments))
        }
        for group in Catalog.allCases {
            let catalog = MacCadMCP.catalog([group])
            XCTAssertEqual(Set(catalog.map(\.name)), Set(group.names.map { "maccad_" + $0 }))
            if group == .inspect {
                XCTAssertEqual(Set(catalog.filter { !$0.readOnly }.map(\.name)), ["maccad_open_document", "maccad_close_document"])
            }
            for tool in catalog where tool.name != "maccad_preview_plan" {
                let original = try XCTUnwrap(all.first { $0.name == tool.name })
                let readActions = ["maccad_help": ["search", "read", "context"],
                                   "maccad_examples": ["list", "read"], "maccad_tour": ["list", "read", "status"]]
                if group == .inspect, let actions = readActions[tool.name] {
                    XCTAssertTrue(tool.readOnly)
                    let schema = try XCTUnwrap(tool.properties["action"] as? MacCadMCP.Object)
                    XCTAssertEqual(schema["enum"] as? [String], actions)
                    XCTAssertTrue(actions.allSatisfy { tool.accepts(["action": $0]) })
                    XCTAssertFalse(tool.accepts(["action": "perform"]))
                } else {
                    XCTAssertEqual(tool.schema as NSDictionary, original.schema as NSDictionary)
                }
            }
        }
        let combined = try Catalog.parse(["--mcp", "--mcp-tools", "studies,studio"])
        let tools = MacCadMCP.catalog(combined)
        XCTAssertEqual(tools.filter { $0.name == "maccad_list_documents" }.count, 1)
        XCTAssertTrue(tools.contains { $0.name == "maccad_studio" })
        XCTAssertFalse(tools.contains { $0.name == "maccad_hole" })
        let plan = try XCTUnwrap(tools.first { $0.name == "maccad_preview_plan" })
        func accepts(_ command: String) -> Bool {
            plan.accepts(["document": "d", "revision": 1,
                          "steps": [["command": "maccad_" + command, "arguments": [:]] as MacCadMCP.Object]])
        }
        XCTAssertTrue(accepts("edit_parameter")); XCTAssertTrue(accepts("check_design"))
        XCTAssertFalse(accepts("hole"))
    }

    func testFrontierNeedsOneDesignBetterOnAtLeastOneGoalAndNoWorseOnEither() {
        let a = DesignStudy.Score(index: 0, score: 4, secondary: 6)
        let same = DesignStudy.Score(index: 1, score: 4, secondary: 6)
        let lighter = DesignStudy.Score(index: 2, score: 3, secondary: 6)
        let closer = DesignStudy.Score(index: 3, score: 5, secondary: 2)
        XCTAssertFalse(a.dominates(same)); XCTAssertTrue(lighter.dominates(a))
        XCTAssertFalse(closer.dominates(lighter)); XCTAssertFalse(lighter.dominates(closer))
    }

    @MainActor func testBriefPagesAreRevisionBoundAndMetricsIncludeEveryMatch() async throws {
        let h = makeHistory(), service = geometry
        _ = try await addImportedBody(service.box(width: 2, depth: 3, height: 4), name: "Bearing 1", to: h)
        let (second, _) = try await addImportedBody(service.box(width: 4, depth: 3, height: 4), name: "Bearing 2", to: h)
        try await edit(h) { package in
            package.manifest.bodies[1].visible = false
            package.manifest.bodies[0].densityKgM3 = 7800
        }
        let part = h.current
        func brief(_ values: MacCadMCP.Object) throws -> MacCadMCP.Object {
            try MacCadMCP.designBrief(.init(values: values), part: part)
        }
        let result = try brief(["query": "bEAR", "order": "largest", "limit": 1])
        XCTAssertEqual(result["matches"] as? Int, 2); XCTAssertEqual(result["nextOffset"] as? Int, 1)
        let page = try XCTUnwrap(result["items"] as? [MacCadMCP.Object])
        XCTAssertEqual(page.first?["id"] as? String, second.bodyId.description)
        let totals = try XCTUnwrap(result["scope"] as? MacCadMCP.Object)
        XCTAssertEqual(try XCTUnwrap(totals["volumeMM3"] as? Double), 72, accuracy: 1e-8)
        XCTAssertNil(totals["massGrams"])
        let visible = try XCTUnwrap(brief(["visibleOnly": true])["scope"] as? MacCadMCP.Object)
        XCTAssertEqual(try XCTUnwrap(visible["massGrams"] as? Double), 0.1872, accuracy: 1e-8)
        XCTAssertThrowsError(try brief(["offset": 1]))
        XCTAssertThrowsError(try brief(["offset": 1, "revision": part.package.manifest.revision + 1]))
        XCTAssertNil(try brief(["offset": 1, "revision": part.package.manifest.revision])["nextOffset"])
        XCTAssertNil(try brief(["query": "No such part"])["scope"])
        XCTAssertEqual(h.current.evaluationID, part.evaluationID)
    }

    // HIST-01 · combinations inherit checks and the exact live evaluation.
    @MainActor func testBranchUsesOnlySelectedMaterialsAndPreservesRevision() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let part = doc.part, body = try XCTUnwrap(part.visibleAssembledBodies.first?.id)
        let review = try DesignOptionReview(part, additional: [])
        let candidate = DesignOptionReview.Option(name: "Workshop", dimensions: nil,
            finishes: [.init(from: nil, bodies: [body], appearance: .blackLeather)])
        _ = try await review.compare([candidate], in: doc, preset: .gallery, image: false)
        func selection(_ id: CADID) -> DesignOptionReview.Branch {
            .init(name: "Detail", dimensionsFrom: nil, finishesFrom: "Workshop",
                  dimensions: nil, finishes: nil, onlyBodies: [id])
        }
        let mixed = try review.branch(selection(body), in: part)
        XCTAssertEqual(try mixed.edit(part).manifest.bodies.first?.appearance, .blackLeather)
        XCTAssertThrowsError(try review.branch(selection(CADID()), in: part))
        doc.setBodyAppearance(.turnedSteel, for: body)
        XCTAssertThrowsError(try review.branch(selection(body), in: doc.part))
    }

    // MOD-146. Compare five rebuilt alternatives in one call and keep a failing candidate out of preview.
    @MainActor func testWorkshopSweepReportsMassAndGuardsSelection() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        try await setParameters([.init(name: "wall", kind: .length, formula: try .init("4 mm", unit: .mm))], in: h)
        let sketch = try await add(Feature.rectSketch(.zero, Point2(10, 10)), to: h)
        var pad = Feature.extrude(sketch.id, distance: 4)
        pad.expressions = [.init(field: .amount, formula: try .init("wall", unit: .mm))]
        try await append(pad, to: h)
        try await edit(h) { package in
            package.manifest.bodies[0].densityKgM3 = 1000
            package.manifest.bodies[0].appearance = .steel
            var brief = WorkshopBrief(title: "Limit")
            brief.maxMassGrams = 0.65
            package.manifest.workshop = brief
        }
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        let base = doc.part.package.manifest, client = MacCadMCP(application: Application())
        let request: Object = ["revision": base.revision, "parameter": "wall",
                               "values": [2, 3, 5, 6, 7], "includeImage": false,
                               "loadCase": ["body": base.bodies[0].id.description, "fixedAxis": 0,
                                            "forceN": [0,0,-10], "alloy": "aluminum"] as Object]
        let schema = try XCTUnwrap(MacCadMCP.tools.first { $0.name == "maccad_explore_variants" })
        XCTAssertTrue(schema.accepts(request, excluding: ["document"]))
        let (result, _) = try await client.designOptions(.init(values: request), in: doc, explore: true)
        let rows = try XCTUnwrap(result["alternatives"] as? [Object])
        XCTAssertEqual(rows.compactMap { $0["eligible"] as? Bool }, [true,true,true,true,false])
        let stress = rows.compactMap { ($0["strength"] as? Object)?["maxStressMPa"] as? Double }
        XCTAssertEqual(stress.count, 5)
        XCTAssertGreaterThan(try XCTUnwrap(stress.first), try XCTUnwrap(stress.last))
        let last = try XCTUnwrap(rows.last?["workshop"] as? Object)
        XCTAssertEqual(try XCTUnwrap(last["massGrams"] as? Double), 0.7, accuracy: 0.0001)
        XCTAssertEqual(last["state"] as? String, "fail")
        XCTAssertEqual(doc.part.package.manifest, base)
        XCTAssertFalse(doc.canUndo)
    }

    @MainActor func testDesignOptionsCompareAndRecheckDimensionsAndFinishesAsOneUndo() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        try await setParameters([
            .init(name: "depth", kind: .length, formula: try .init("4 mm", unit: .mm)),
            .init(name: "twice", kind: .length, formula: try .init("2 * depth", unit: .mm))
        ], in: h)
        let profile = try await add(Feature.rectSketch(.zero, Point2(10, 6)), to: h)
        var extrusion = Feature.extrude(profile.id, distance: 4)
        extrusion.expressions = [.init(field: .amount, formula: try .init("depth", unit: .mm))]
        try await append(extrusion, to: h)
        try await edit(h) { package in
            let json = Data(#"[{"name":"Max height","constraints":[{"metric":"heightMM","maximum":7}]}]"#.utf8)
            package.manifest.designRequirements = try SavedDesignChecks(json: json, in: package.manifest)
            package.manifest.bodies[0].appearance = .brass
            package.manifest.bodies[0].densityKgM3 = 8400
        }
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest, client = MacCadMCP(application: Application())
        let appearance = ["from": "brass", "appearance": "polishedChrome"]
        func variant(_ title: String, _ parameter: String, _ value: Int) -> Object {
            ["name": title, "dimensions": [["name": parameter, "value": value] as Object], "finishes": [appearance]]
        }
        let request: Object = [
            "revision": before.revision, "includeImage": false,
            "requirements": [["name": "Stock", "constraints": [["metric": "heightMM", "minimum": 3] as Object]] as Object],
            "alternatives": [variant("Slim", "depth", 6), variant("Tall", "depth", 9), variant("Linked", "twice", 11)]
        ]
        let schema = try XCTUnwrap(MacCadMCP.tools.first { $0.name == "maccad_design_options" })
        XCTAssertTrue(schema.accepts(request, excluding: ["document"]))
        let (reply, images) = try await client.designOptions(.init(values: request), in: doc)
        let rows = try XCTUnwrap(reply["alternatives"] as? [Object])
        XCTAssertEqual(rows.compactMap { $0["eligible"] as? Bool }, [true, false, false])
        XCTAssertEqual(rows[1]["failed"] as? [String], ["Max height"])
        XCTAssertTrue((rows[2]["error"] as? String)?.contains("locked or linked") == true)
        let metrics = try XCTUnwrap(rows[0]["metrics"] as? Object)
        XCTAssertEqual(try XCTUnwrap(metrics["volumeDeltaMM3"] as? Double), 120, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(metrics["massGrams"] as? Double), 3.024, accuracy: 1e-6)
        XCTAssertTrue(images.isEmpty)
        XCTAssertEqual(doc.part.package.manifest, before)
        XCTAssertFalse(doc.canUndo)
        let token = try XCTUnwrap(reply["reviewID"] as? String)
        func choose(_ name: String) async throws {
            _ = try await client.designOptions(.init(values: ["revision": before.revision, "name": name, "reviewID": token]), in: doc)
        }
        do { try await choose("Tall"); XCTFail("Rejected option must not stage.") } catch is MCPFailure { }
        try await choose("Slim")
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(plan.phase, .ready, plan.issue ?? "")
        XCTAssertEqual(doc.part.package.manifest, before)
        XCTAssertEqual((plan.results.first?["checks"] as? [Object])?.count, 2)
        try doc.applyModelingPlan(id: plan.id)
        XCTAssertEqual(try doc.part.package.manifest.parameterValues()["twice"]?.value, 12)
        XCTAssertEqual(doc.part.package.manifest.bodies.first?.appearance, .polishedChrome)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.parameters, before.parameters)
        XCTAssertEqual(doc.part.package.manifest.bodies, before.bodies)
        XCTAssertFalse(doc.canUndo)
        do { try await choose("Slim"); XCTFail("Reviewed choice was already used.") } catch is MCPFailure { }
        _ = await doc.discardRecovery()
    }

    @MainActor func testDesignPaletteUsesOriginalBodyGroupsAndRejectsStaleReviews() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        _ = try await addImportedBody(geometry.box(width: 2, depth: 3, height: 4), name: "Base", to: h)
        _ = try await addImportedBody(geometry.box(width: 4, depth: 2, height: 1), name: "Dial", to: h)
        try await edit(h) { package in
            package.manifest.bodies[0].appearance = .brass
            package.manifest.bodies[1].appearance = .steel
        }
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest, client = MacCadMCP(application: Application())
        let swap = DesignOptionReview.Option(name: "Swap", dimensions: nil, finishes: [
            .init(from: .brass, bodies: nil, appearance: .steel),
            .init(from: .steel, bodies: nil, appearance: .brass)
        ])
        XCTAssertEqual(try swap.edit(doc.part).manifest.bodies.map(\.appearance), [.steel, .brass])
        let ambiguous = DesignOptionReview.Option(name: "Twice", dimensions: nil, finishes: [
            .init(from: .brass, bodies: nil, appearance: .steel),
            .init(from: nil, bodies: [before.bodies[0].id], appearance: .copper)
        ])
        XCTAssertThrowsError(try ambiguous.edit(doc.part))
        let request = MacCadMCP.Arguments(values: ["revision": before.revision, "includeImage": false])
        let (first, _) = try await client.designOptions(request, in: doc)
        let (second, _) = try await client.designOptions(request, in: doc)
        XCTAssertEqual((second["alternatives"] as? [Object])?.compactMap { $0["eligible"] as? Bool }, [true, true, true])
        let token = try XCTUnwrap(first["reviewID"] as? String)
        do {
            _ = try await client.designOptions(.init(values: ["revision": before.revision, "reviewID": token, "name": "Glacier"]), in: doc)
            XCTFail("A newer comparison invalidates an older one.")
        } catch is MCPFailure { }
        XCTAssertNil(doc.modelingPlan)
        XCTAssertEqual(doc.part.package.manifest, before)
    }

    @MainActor func testStudyRejectsInvalidRowsRanksClearanceAndPreviewsOneUndo() async throws {
        let h = makeHistory()
        let thickness = DocumentParameter(name: "thickness", kind: .length, formula: try .init("4 mm", unit: .mm))
        let linked = DocumentParameter(name: "dependent", kind: .length, formula: try .init("2 * thickness", unit: .mm))
        try await setParameters([thickness, linked], in: h)
        let profile = try await add(Feature.rectSketch(.zero, Point2(10, 6)), to: h)
        var extrusion = Feature.extrude(profile.id, distance: 4)
        extrusion.expressions = [.init(field: .amount, formula: try .init("thickness", unit: .mm))]
        try await append(extrusion, to: h)
        let stock = try firstBody(in: h), service = geometry
        let block = try await service.box(width: 10, depth: 6, height: 3)
        let roof = try await service.transform(block, by: .init(translation: SIMD3(0, 0, 10)))
        let (ceiling, _) = try await addImportedBody(roof, name: "Ceiling", to: h)
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        let request: MacCadMCP.Object = [
            "axes": [["name": "thickness", "values": [0, 4, 7, 9, 11]] as MacCadMCP.Object],
            "bodyIDs": [stock.id.description], "clearancePair": [stock.id.description, ceiling.bodyId.description],
            "objective": "volumeMM3", "direction": "maximize", "constraints": [["metric": "gapMM", "minimum": 2] as MacCadMCP.Object]
        ]
        func solve(target: Double, trials: Int = 24, minimum: Double = 0) async throws -> DesignStudy {
            let search = try DesignStudy(.init(values: [
                "parameter": "thickness", "lower": 2, "upper": 8, "tolerance": 0.0001, "maxTrials": trials,
                "target": target, "objective": "gapMM", "clearancePair": [stock.id.description, ceiling.bodyId.description],
                "constraints": [["metric": "gapMM", "minimum": minimum] as MacCadMCP.Object]
            ]), part: doc.part)
            search.start(in: doc)
            await search.task?.value
            return search
        }
        let converged = try await solve(target: 3.25).receipt(in: doc.part)
        XCTAssertEqual(converged["termination"] as? String, "converged")
        let winner = try XCTUnwrap((converged["rankedIndices"] as? [Int])?.first)
        let solution = try XCTUnwrap((converged["rows"] as? [MacCadMCP.Object])?.last)
        XCTAssertEqual(solution["index"] as? Int, winner)
        XCTAssertEqual(try XCTUnwrap((solution["values"] as? [Double])?.first), 6.75, accuracy: 0.0001)
        for (target, trials, minimum, reason) in [(0.5, 24, 0.0, "unbracketed"), (3.25, 2, 0, "trialLimit"),
                                                  (5, 24, 6, "constraintConflict")] {
            let run = try await solve(target: target, trials: trials, minimum: minimum)
            let result = run.receipt(in: doc.part)
            XCTAssertEqual(result["termination"] as? String, reason)
            XCTAssertEqual(result["rankedIndices"] as? [Int], []); XCTAssertThrowsError(try run.preview(0, in: doc))
        }
        func corners(_ low: Double, _ high: Double) throws -> DesignStudy {
            var options = request
            options.removeValue(forKey: "axes")
            options.removeValue(forKey: "direction")
            options["deviations"] = [["name": "thickness", "lower": low, "upper": high] as MacCadMCP.Object]
            return try DesignStudy(.init(values: options), part: doc.part)
        }
        XCTAssertThrowsError(try corners(1, 2)); XCTAssertThrowsError(try corners(-1, -0.1))
        XCTAssertThrowsError(try corners(0, 0))
        let limits = try corners(0, 5)
        limits.start(in: doc)
        await limits.task?.value
        let report = try XCTUnwrap(limits.receipt(in: doc.part)["corners"] as? MacCadMCP.Object)
        XCTAssertEqual(report["minimum"] as? Double ?? 0, 240, accuracy: 1e-6)
        XCTAssertEqual(report["maximum"] as? Double ?? 0, 540, accuracy: 1e-6)
        XCTAssertEqual(report["rejectedIndices"] as? [Int], [1])
        XCTAssertEqual(report["allSamplesPassed"] as? Bool, false)
        XCTAssertThrowsError(try limits.preview(0, in: doc))
        var competing = request
        competing["tradeoff"] = ["metric": "volumeMM3", "direction": "minimize"]
        XCTAssertThrowsError(try DesignStudy(.init(values: competing), part: doc.part))
        competing["tradeoff"] = ["metric": "gapMM", "direction": "target"]
        XCTAssertThrowsError(try DesignStudy(.init(values: competing), part: doc.part))
        competing["tradeoff"] = ["metric": "gapMM", "direction": "maximize"]
        let twoGoals = try DesignStudy(.init(values: competing), part: doc.part)
        twoGoals.start(in: doc)
        await twoGoals.task?.value
        XCTAssertEqual(twoGoals.receipt(in: doc.part)["frontierIndices"] as? [Int], [2, 1])
        let invalid = try corners(-4, 2)
        invalid.start(in: doc)
        await invalid.task?.value
        let incomplete = try XCTUnwrap(invalid.receipt(in: doc.part)["corners"] as? MacCadMCP.Object)
        XCTAssertEqual(incomplete["failedIndices"] as? [Int], [0])
        XCTAssertEqual(incomplete["complete"] as? Bool, false)
        XCTAssertEqual(incomplete["allSamplesPassed"] as? Bool, false); XCTAssertNil(incomplete["minimum"])
        XCTAssertNil(incomplete["effects"])
        func probe(_ step: Double) async throws -> (DesignStudy, MacCadMCP.Object) {
            let job = try DesignStudy(.init(values: ["stepMM": step, "objective": "gapMM",
                "clearancePair": [stock.id.description, ceiling.bodyId.description]]), part: doc.part, probing: true)
            job.start(in: doc)
            await job.task?.value
            let result = job.receipt(in: doc.part)
            XCTAssertEqual(result["axes"] as? [String], ["thickness"]); XCTAssertNil(result["rankedIndices"])
            return (job, try XCTUnwrap((result["effects"] as? [MacCadMCP.Object])?.first))
        }
        let (sweep, effect) = try await probe(0.25)
        XCTAssertEqual(try XCTUnwrap(effect["slope"] as? Double), -1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(effect["highChange"] as? Double), -0.25, accuracy: 1e-9)
        XCTAssertThrowsError(try sweep.preview(0, in: doc))
        let (_, badProbe) = try await probe(4)
        XCTAssertEqual(badProbe["complete"] as? Bool, false); XCTAssertNil(badProbe["slope"])

        // The 7 mm row meets the nominal gap but misses it at 8.25.
        // The 1 mm row must fail closed when its low corner cannot build.
        var guarded = request
        guarded["deviations"] = [["name": "thickness", "lower": -1, "upper": 1.25] as MacCadMCP.Object]
        guarded["axes"] = [["name": "thickness", "values": Array(1...17)] as MacCadMCP.Object]
        XCTAssertThrowsError(try DesignStudy(.init(values: guarded), part: doc.part))
        guarded["axes"] = [["name": "thickness", "values": [1, 5, 7]] as MacCadMCP.Object]
        let screened = try DesignStudy(.init(values: guarded), part: doc.part)
        screened.start(in: doc)
        await screened.task?.value
        let screenedResult = screened.receipt(in: doc.part)
        XCTAssertEqual(screenedResult["rankedIndices"] as? [Int], [1])
        let trials = try XCTUnwrap(screenedResult["rows"] as? [MacCadMCP.Object])
        let invalidCorners = try XCTUnwrap(trials[0]["corners"] as? [MacCadMCP.Object])
        XCTAssertNotNil(invalidCorners.first?["error"])
        let rejectedCorners = try XCTUnwrap(trials[2]["corners"] as? [MacCadMCP.Object])
        XCTAssertEqual(rejectedCorners.last?["values"] as? [Double], [8.25])
        XCTAssertEqual(rejectedCorners.last?["passed"] as? Bool, false)
        XCTAssertThrowsError(try screened.preview(2, in: doc))
        try screened.preview(1, in: doc)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let screenedPlan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(screenedPlan.phase, .ready, screenedPlan.issue ?? "")
        XCTAssertEqual((screenedPlan.results.first?["corners"] as? [MacCadMCP.Object])?.count, 2)
        try doc.cancelModelingPlan(id: screenedPlan.id)

        let study = try DesignStudy(.init(values: request), part: doc.part)
        study.start(in: doc)
        await study.task?.value
        let result = study.receipt(in: doc.part)
        XCTAssertEqual(result["state"] as? String, "completed", result["error"] as? String ?? "")
        XCTAssertEqual(result["rankedIndices"] as? [Int], [2, 1])
        let rows = try XCTUnwrap(result["rows"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows.compactMap { $0["status"] as? String }, ["failed", "feasible", "feasible", "rejected", "rejected"])
        let best = try XCTUnwrap(rows[2]["metrics"] as? MacCadMCP.Object)
        XCTAssertEqual(try XCTUnwrap(best["volumeMM3"] as? Double), 420, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(best["gapMM"] as? Double), 3, accuracy: 1e-6)
        XCTAssertEqual(doc.part.package.manifest, before); XCTAssertFalse(doc.canUndo)
        XCTAssertThrowsError(try study.preview(3, in: doc))
        try study.preview(2, in: doc)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(plan.phase, .ready, plan.issue ?? ""); XCTAssertEqual(doc.part.package.manifest, before)
        try doc.applyModelingPlan(id: plan.id)
        XCTAssertEqual(try doc.part.package.manifest.parameterValues()["dependent"]?.value, 14)
        XCTAssertThrowsError(try study.preview(2, in: doc))
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.parameters, before.parameters); XCTAssertFalse(doc.canUndo)
        _ = await doc.discardRecovery()
    }

    @MainActor func testStudyProtectsDriversAndHonorsCancellation() async throws {
        let h = makeHistory()
        try await setParameters([
            .init(name: "driver", kind: .length, formula: try .init("3 mm", unit: .mm)),
            .init(name: "fixed", kind: .length, formula: try .init("6 mm", unit: .mm)),
            .init(name: "linked", kind: .length, formula: try .init("2 * driver", unit: .mm))
        ], in: h)
        _ = try await addImportedBody(geometry.box(width: 2, depth: 3, height: 4), name: "Stock", to: h)
        try await edit(h) { try $0.manifest.setParameterLocked("fixed", locked: true) }
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        func study(_ name: String, _ values: [Double]) throws -> DesignStudy {
            try DesignStudy(.init(values: ["axes": [["name": name, "values": values] as MacCadMCP.Object],
                                             "objective": "volumeMM3"]), part: doc.part)
        }
        XCTAssertThrowsError(try study("driver", [1, 1]))
        XCTAssertThrowsError(try study("driver", (0...32).map(Double.init)))
        XCTAssertThrowsError(try study("fixed", [2])); XCTAssertThrowsError(try study("linked", [2]))
        func probes(_ name: String, _ step: Double) throws -> DesignStudy {
            try DesignStudy(.init(values: ["objective": "heightMM", "probes": [
                ["name": name, "step": step] as MacCadMCP.Object
            ]]), part: doc.part, probing: true)
        }
        XCTAssertThrowsError(try probes("fixed", 1)); XCTAssertThrowsError(try probes("linked", 1))
        XCTAssertThrowsError(try probes("driver", 0))
        XCTAssertThrowsError(try probes("driver", -.leastNonzeroMagnitude))
        let run = try study("driver", [4, 5])
        run.start(in: doc)
        run.cancel()
        await run.task?.value
        XCTAssertEqual(run.receipt(in: doc.part)["state"] as? String, "canceled")
        XCTAssertThrowsError(try run.preview(0, in: doc)); XCTAssertFalse(doc.canUndo)
    }
}

extension DesignStudyPartBTests {
    @MainActor func testBoundedSearchRespectsLimitsAndRefinesFeasibleRows() async throws {
        let axes = [DesignStudy.Axis(name:"gauge", values:[4,12]),DesignStudy.Axis(name:"span", values:[-5,5])]
        let search = try DesignStudy.Search(axes,trials:512)
        let points = (0..<512).map { search.point($0) }
        XCTAssertEqual(Set(points).count,512); XCTAssertEqual(points[3],[12,5])
        let local = search.point(500,around:[4,2])
        XCTAssertTrue((4...4.004).contains(local[0]) && abs(local[1] - 2) < 0.004)
        XCTAssertThrowsError(try DesignStudy.Search(axes,trials:513))
        XCTAssertThrowsError(try DesignStudy.Search([.init(name:"x",values:[8,2])],trials:32))
        let h = makeHistory()
        try await setParameters([.init(name:"gauge",kind:.length,formula:try .init("8 mm",unit:.mm))], in:h)
        let profile = try await add(Feature.rectSketch(.zero,Point2(10,6)),to:h)
        var extrude = Feature.extrude(profile.id,distance:8)
        extrude.expressions = [.init(field:.amount,formula:try .init("gauge",unit:.mm))]
        try await append(extrude,to:h)
        let doc = try await openDocument(copyOf:h.current.package)
        defer { doc.cancelOperations() }
        let request: MacCadMCP.Object = [
            "axes":[["name":"gauge","values":[4,12]] as MacCadMCP.Object],
            "searchTrials":32, "objective":"volumeMM3",
            "constraints":[["metric":"heightMM","minimum":6.25] as MacCadMCP.Object]]
        var monitored = request
        monitored["requirements"] = [["name":"Fits","assembly":[:] as MacCadMCP.Object] as MacCadMCP.Object]
        monitored["searchTrials"] = 512
        XCTAssertNoThrow(try DesignStudy(.init(values:monitored),part:doc.part))
        monitored["requirements"] = ["Fits","Seats"].map { ["name":$0,"assembly":[:] as MacCadMCP.Object] as MacCadMCP.Object }
        XCTAssertThrowsError(try DesignStudy(.init(values:monitored),part:doc.part))
        let study = try DesignStudy(.init(values:request),part:doc.part)
        study.start(in:doc)
        await study.task?.value
        let result = study.receipt(in:doc.part), winner = try XCTUnwrap(result["best"] as? MacCadMCP.Object)
        XCTAssertEqual(result["completed"] as? Int,32); XCTAssertEqual(winner["status"] as? String,"feasible")
        let value = try XCTUnwrap((winner["values"] as? [Double])?.first)
        XCTAssertTrue((6.25...6.5).contains(value))
        XCTAssertLessThan(try XCTUnwrap(result["feasibleCount"] as? Int),32); XCTAssertFalse(doc.canUndo)
    }
}

extension DesignStudyPartBTests {
    @MainActor func testLoadSearchRejectsUnknownClampAndStaleMetadataRevision() async throws {
        let history = makeHistory()
        let length = DocumentParameter(name: "depth", kind: .length, formula: try .init("4 mm", unit: .mm))
        try await setParameters([length], in: history)
        let profile = try await add(Feature.rectSketch(.zero, Point2(10,6)), to: history)
        var extrusion = Feature.extrude(profile.id, distance: 4)
        extrusion.expressions = [.init(field: .amount, formula: try .init("depth", unit: .mm))]
        try await append(extrusion, to: history)
        let stock = try firstBody(in: history), doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let request: MacCadMCP.Object = [
            "body": stock.id.description, "revision": doc.part.package.manifest.revision,
            "drivers": [["name":"depth","low":5,"high":6,"steps":2] as MacCadMCP.Object], "fixed":"middle", "loadsN":[[0,0,-10]]
        ]
        var images = [Data]()
        do {
            _ = try await MacCadMCP(application: Application()).optimizeLoads(.init(values:request), in:doc, pngs:&images)
            XCTFail("A misspelled clamp must not silently fix the minimum end.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("min or max"), error.localizedDescription) }
        var settings = LoadOptimization.Settings(body:stock.id, drivers:[.init(name:"depth",low:5,high:6,steps:2)])
        settings.loads = [[0,0,-10]]
        settings.divisions = 8
        let report = try await LoadOptimization.search(settings, in:doc), choice = try XCTUnwrap(report.best)
        let cache = doc.drawingProjections
        doc.setBodyVisibility(false, for:[stock.id])
        XCTAssertEqual(report.evaluation, doc.part.evaluationID)
        XCTAssertNotEqual(report.revision, doc.part.package.manifest.revision)
        XCTAssertFalse(cache === doc.drawingProjections); XCTAssertThrowsError(try report.preview(choice.id, in:doc))
        XCTAssertNil(doc.modelingPlan)
    }

    func testLoadGridAndParetoFrontRequireEveryLoadToPass() throws {
        typealias Study = LoadOptimization
        var s = Study.Settings(body: CADID(), drivers: [
            .init(name:"height",low:20,high:30,steps:3),.init(name:"depth",low:40,high:45,steps:2)
        ])
        XCTAssertEqual(try s.grid(), [[20,40],[20,45],[25,40],[25,45],[30,40],[30,45]])
        func reading(_ mass:Double, _ deflection:Double, _ margin:Double = 3) -> Study.Reading {
            .init(massG:mass,cases:[
                .init(stressMPa:10,displacementMM:0.05,safetyFactor:10,gridVolumeError:0),
                .init(stressMPa:25,displacementMM:deflection,safetyFactor:margin,gridVolumeError:0)
            ])
        }
        let samples = [reading(100,0.3),reading(60,0.45),reading(80,0.5),reading(40,0.1,1),reading(55,0.6)]
        let rows = samples.enumerated().map { Study.Row(id:$0.offset,dimensions:[],reading:$0.element) }
        let ranked = Study.rank(rows,against:samples[0],settings:s)
        XCTAssertEqual(ranked.first?.id,1); XCTAssertEqual(ranked.filter(\.pareto).map(\.id),[1,0])
        XCTAssertEqual(ranked.filter { $0.score == nil }.map(\.id),[3,4])
        s.massWeight = 0
        XCTAssertEqual(Study.rank(rows,against:samples[0],settings:s).first?.id,0)
        s.drivers[1].name = "height"
        XCTAssertThrowsError(try s.grid())
        s.drivers.removeLast()
        s.loads = [.zero]
        XCTAssertThrowsError(try s.grid())
    }
}
