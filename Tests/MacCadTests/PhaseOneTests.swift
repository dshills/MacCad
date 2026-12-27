import CoreGraphics
import Foundation
import Metal
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch

final class PhaseOneTests: XCTestCase {
    func testCADIDRequiresCanonicalLowercaseUUID() throws {
        let valid = "a1234567-89ab-cdef-0123-456789abcdef"
        XCTAssertEqual(try CADID(validating:valid).description, valid)
        for value in [valid.uppercased(), valid + "\0", String(valid.dropLast()), "g" + valid.dropFirst(),
                      valid.replacingOccurrences(of:"7-8",with:"-78"), "é" + valid.dropFirst(2)] {
            XCTAssertThrowsError(try JSONDecoder().decode(CADID.self, from:JSONEncoder().encode(value)))
        }
    }

    func testDimensionTextRoundTripsLocalizedDigitsAndSigns() throws {
        for identifier in ["en_US", "fr_FR", "ar_EG", "fa_IR", "sv_SE"] {
            let locale = Locale(identifier: identifier), length = Dimensions.format(-12.5, unit: .cm, locale: locale)
            let angle = (-90).formatted(.number.grouping(.never).locale(locale))
            let count = 12.formatted(.number.grouping(.never).locale(locale))
            XCTAssertEqual(try Dimensions.length(length, unit: .cm, locale: locale), -12.5, accuracy: 1e-10, identifier)
            XCTAssertEqual(try Dimensions.length("\(length) cm", unit: .mm, locale: locale), -12.5, accuracy: 1e-10, identifier)
            XCTAssertEqual(try Dimensions.angle("\(angle) deg", locale: locale), -.pi / 2, accuracy: 1e-12, identifier)
            XCTAssertEqual(Dimensions.integer(count), 12, identifier)
            let zero = Dimensions.format(0, unit: .mm, locale: locale)
            XCTAssertEqual(Dimensions.format(-0.0, unit: .mm, locale: locale), zero, identifier)
            XCTAssertEqual(Dimensions.format(-0.00000049, unit: .mm, locale: locale), zero, identifier)
            XCTAssertEqual(Dimensions.formatAngle(-0.00000049 / 180 * .pi, locale: locale), zero, identifier)
            let negative = Dimensions.format(-0.00000051, unit: .mm, locale: locale)
            XCTAssertEqual(try Dimensions.length(negative, unit: .mm, locale: locale), -0.000001, identifier)
        }
        let arabic = Locale(identifier: "ar_EG")
        for invalid in ["١٬٢٥٠٫٠١", "١٫٢٫٥", "١٢.٥", "١٢٫٥ parsecs", "①", "١-"] {
            XCTAssertThrowsError(try Dimensions.length(invalid, unit: .mm, locale: arabic), invalid)
        }
        XCTAssertNil(Dimensions.integer("١٬٢٥٠")); XCTAssertNil(Dimensions.integer("١٫٢"))
    }

    func testUnitAwareDimensionExpressions() throws {
        let english = Locale(identifier: "en_US_POSIX"), french = Locale(identifier: "fr_FR")
        let arabic = Locale(identifier: "ar_EG")
        func length(_ text: String, unit: LengthUnit = .mm, locale: Locale = Locale(identifier: "en_US_POSIX")) throws -> Double {
            try Dimensions.length(text, unit: unit, locale: locale)
        }
        XCTAssertEqual(try length("1 in / 2 − 4 mm"), 8.7, accuracy: 1e-12)
        XCTAssertEqual(try length("(1 / 8) in"), 3.175, accuracy: 1e-12)
        XCTAssertEqual(try length("1 in + 2"), 27.4, accuracy: 1e-12)
        XCTAssertEqual(try length("1 in + 2", unit: .inch), 76.2, accuracy: 1e-12)
        XCTAssertEqual(try length("2 + 3 * 4", unit: .cm), 140)
        XCTAssertEqual(try length("-(2 + 3) × 2,5 cm", locale: french), -125)
        XCTAssertEqual(try length("١-٢", locale: arabic), -1)
        XCTAssertEqual(try length("(٦٫٤ ÷ ٢) mm", locale: arabic), 3.2, accuracy: 1e-12)
        XCTAssertEqual(try length("1e-8 mm * 2"), 2e-8, accuracy: 1e-20)
        XCTAssertEqual(try length("20 mm * 30 mm / 1 cm"), 60)
        XCTAssertEqual(try Dimensions.angle("360° / 4 + 0.25 rad", locale: english), .pi / 2 + 0.25, accuracy: 1e-12)
        XCTAssertEqual(try Dimensions.angle("360° * (3 mm / 12 mm)", locale: english), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(try Dimensions.count("(2 + 2) * 3", locale: english), 12)
        XCTAssertEqual(try Dimensions.count("30 mm / 5 mm", locale: english), 6)
        XCTAssertEqual(try Dimensions.count("0.3 mm / 0.1 mm", locale: english), 3)
        XCTAssertEqual(try Dimensions.count("0,3 in / 0,1 in", locale: french), 3)
        XCTAssertThrowsError(try Dimensions.count("3 + 1e-10", locale: english))
        XCTAssertNil(Dimensions.integer("4.0"))
        for invalid in ["1 / 0", "2 mm + 3 deg", "4 mm * 2 mm", "4 mm / 2 mm", "1e309 mm",
                        "1 + (2", "2 cm 3", "2,000 mm", "2 (3)", String(repeating: "(", count: 65) + "1"] {
            XCTAssertThrowsError(try length(invalid), invalid)
        }
        XCTAssertThrowsError(try Dimensions.count("5 / 2", locale: english))
        XCTAssertThrowsError(try Dimensions.count("20 mm + 1", locale: english))
    }

    func testDimensionFunctionsEvaluateUnitsAndQuadrants() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        func length(_ text: String) throws -> Double { try Dimensions.length(text, unit: .cm, locale: locale) }
        XCTAssertEqual(try length("sqrt(3 mm * 3 mm + 0.4 cm * 0.4 cm)"), 5, accuracy: 1e-12)
        XCTAssertEqual(try length("sqrt(81)"), 90)
        XCTAssertEqual(try length("abs(-2 in) * cos(60)"), 25.4, accuracy: 1e-12)
        XCTAssertEqual(try length("8 mm * sin (0.5235987755982988 rad)"), 4, accuracy: 1e-12)
        XCTAssertEqual(try length("5 mm * tan(atan(6 mm / 5 mm))"), 6, accuracy: 1e-12)
        XCTAssertEqual(try length("2 mm * (sin(-180 deg) + cos(270°) + tan(540))"), 0)
        XCTAssertEqual(try Dimensions.angle("asin(0.5) + acos(0.5)", locale: locale), .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(try Dimensions.angle("sqrt(30° * 30°)", locale: locale), .pi / 6, accuracy: 1e-12)
        XCTAssertEqual(try Dimensions.count("sqrt(16) + abs(-3)"), 7)
        XCTAssertFalse(Dimensions.isDimensionLiteral("sqrt(16)", kind: .length, unit: .mm))
        XCTAssertEqual(try Dimensions.length("abs(−٢٫٥ mm) × sin(٣٠)", unit: .mm, locale: Locale(identifier: "ar_EG")),
                       1.25, accuracy: 1e-12)
    }

    func testDimensionFunctionsRejectInvalidDomainsAndUnsafeNesting() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let deep = String(repeating: "abs(", count: 65) + "1" + String(repeating: ")", count: 65)
        for text in ["sqrt(-1)", "tan(90)", "tan(-270°)", "tan(1.5707963267948966 rad)",
                     "sin(3 mm)", "abs()", "sqrt(4, 9)", "sine(30)", deep] {
            XCTAssertThrowsError(try Dimensions.evaluateFormula(text, kind: .number, unit: .mm, locale: locale) { _ in
                XCTFail("A function call should not resolve as a parameter.")
                return .init(kind: .number, value: 0)
            }, text)
        }
        XCTAssertThrowsError(try Dimensions.length("2 mm / cos(90)", unit: .mm))
        XCTAssertThrowsError(try Dimensions.length("sqrt(3 mm)", unit: .mm))
        XCTAssertThrowsError(try Dimensions.length("20 * sin(30)", unit: .mm))
        XCTAssertThrowsError(try Dimensions.angle("atan(10 deg)"))
        XCTAssertThrowsError(try Dimensions.angle("asin(1.001)", locale: locale))
        XCTAssertThrowsError(try Dimensions.angle("acos(-2)"))
        XCTAssertThrowsError(try ParameterFormula(deep, unit: .mm).references())
        XCTAssertEqual(try ParameterFormula("sqrt(height - width) + sin (tilt)", unit: .mm).references(),
                       ["height", "width", "tilt"])
    }

    func testDimensionFunctionsBindRenameAndRebuildNamedFeature() throws {
        func parameter(_ name: String, _ kind: ParameterKind, _ text: String) throws -> DocumentParameter {
            try .init(name: name, kind: kind, formula: .init(text, unit: .mm))
        }
        var manifest = PartManifest(occt: "8.0.2")
        let tilt = try parameter("tilt", .angle, "atan(rise / 4 mm)"), stock = try parameter("sin", .length, "10 mm")
        let rise = try parameter("rise", .length, "3 mm")
        manifest.setParameters([tilt, stock, rise])
        let expression = FeatureExpression(field: .amount, formula: try .init("sin * sin(tilt)", unit: .mm))
        manifest.features = [.extrude(CADID(), distance: 1, expressions: [expression])]
        try manifest.resolveParameters()
        guard case .extrude(let first) = manifest.features[0].parameters else { return XCTFail() }
        XCTAssertEqual(first.distance, 6, accuracy: 1e-12)
        let identity = try XCTUnwrap(manifest.parameterIdentity(named: "sin"))
        try manifest.renameParameter("sin", to: "stock")
        let renamed = try XCTUnwrap(manifest.features.first?.expressions.first?.formula)
        XCTAssertEqual(renamed.text, "stock * sin(tilt)")
        XCTAssertEqual(renamed.parameterBindings?["stock"], identity)
        XCTAssertEqual(try renamed.references(), ["stock", "tilt"])
        XCTAssertEqual(try JSONDecoder().decode(ParameterFormula.self, from: JSONEncoder().encode(renamed)), renamed)
        manifest.setParameters(try [tilt, parameter("stock", .length, "10 mm"), parameter("rise", .length, "4 mm")])
        try manifest.resolveParameters()
        guard case .extrude(let changed) = manifest.features[0].parameters else { return XCTFail() }
        XCTAssertEqual(changed.distance, sqrt(50.0), accuracy: 1e-12)
        XCTAssertThrowsError(try DocumentParameter.values(of: [parameter("sin", .number, "abs(sin)")]))
    }

    func testDimensionFunctionsPreserveAuthoringUnitsWhenCopied() throws {
        let french = Locale(identifier: "fr_FR"), wire = Locale(identifier: "en_US_POSIX")
        let formula = try ParameterFormula("abs(base + 0,5) * sin(tilt + 15) + sqrt(4)", unit: .inch, locale: french)
        XCTAssertEqual(formula.localized(locale: french), "abs(base + 0,5) * sin(tilt + 15) + sqrt(4)")
        func resolve(_ name: String) throws -> ParameterValue {
            switch name {
            case "base": .init(kind: .length, value: 12.7)
            case "tilt": .init(kind: .angle, value: .pi / 12)
            default: throw SketchError.invalid("Unexpected symbol.")
            }
        }
        let copied = try Dimensions.explicitLengthFormula(formula.text, unit: .inch, locale: wire, resolve: resolve)
        XCTAssertEqual(copied, "abs(base + (0.5) in) * sin(tilt + 15) + (sqrt(4)) in")
        let evaluated = try Dimensions.evaluateFormula(copied, kind: .length, unit: .mm, locale: wire, resolve: resolve)
        XCTAssertTrue(evaluated.usesParameters); XCTAssertEqual(evaluated.value, 63.5, accuracy: 1e-12)
    }

    func testParameterRenameTargetsIdentifiersWithoutChangingNumericTokens() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let formula = try ParameterFormula("e + 1e-3 + e_extra - e + 2 mm / 4 mm", unit: .cm, locale: locale)
        XCTAssertEqual(try formula.references(), ["e", "e_extra"])
        let updated = try formula.renamingReference("e", to: "factor")
        XCTAssertEqual(updated.text, "factor + 1e-3 + e_extra - factor + 2 mm / 4 mm")
        XCTAssertEqual(updated.lengthUnit, .cm); XCTAssertEqual(try updated.references(), ["factor", "e_extra"])
        let stock = try DocumentParameter(name: "stock", kind: .length, formula: .init("60 mm", unit: .mm))
        let wall = try DocumentParameter(name: "wall", kind: .length, formula: .init("stock + unbound", unit: .mm))
        var manifest = PartManifest(occt: "8.0.2")
        manifest.setParameters([stock, wall])
        for invalid in ["wall", "unbound", "cm", "width\n"] {
            XCTAssertThrowsError(try manifest.renameParameter("stock", to: invalid), invalid)
            XCTAssertEqual(manifest.parameters, [stock, wall])
        }
    }

    func testLinkedPatternRestoresItsCustomSpacingAfterAnAxisCollapses() throws {
        func definition(_ expression: String) throws -> DocumentParameter {
            try .init(name: "quantity", kind: .number, formula: .init(expression, unit: .mm))
        }
        XCTAssertThrowsError(try ParameterFormula("1.000 mm", unit: .mm, locale: Locale(identifier: "de_DE")))
        var manifest = PartManifest(occt: "8.0.2")
        manifest.setParameters(try [definition("0.3 mm / 0.1 mm")])
        var draft = ModelCommand(kind: .cut, profile: CADID(), target: BodyVersion(CADID(), CADID()), amount: "4")
            .usingParameters(try manifest.parameterValues())
        draft.patternKind = .rectangular
        draft.patternColumns = "quantity"
        draft.patternRows = "2"
        draft.columnSpacing = "21 mm"
        let feature = try draft.feature(unit: .mm)
        XCTAssertEqual(feature.expressions.map(\.field), [.columns, .columnSpacing])
        manifest.features = [feature]
        manifest.setParameters(try [definition("1")])
        try manifest.resolveParameters()
        guard case .extrude(let collapsed) = manifest.features[0].parameters,
              case .rectangular(let narrow)? = collapsed.pattern else { return XCTFail("Expected rectangular cut.") }
        XCTAssertEqual(narrow.columns, 1); XCTAssertEqual(narrow.columnSpacing, 0)
        manifest.setParameters(try [definition("0.3 mm / 0.1 mm + 1")])
        try manifest.resolveParameters()
        guard case .extrude(let resolved) = manifest.features[0].parameters,
              case .rectangular(let expanded)? = resolved.pattern else { return XCTFail("Expected rectangular cut.") }
        XCTAssertEqual(expanded.columns, 4); XCTAssertEqual(expanded.columnSpacing, 21)
    }

    func testHostedRunUsesManagedScratch() throws {
        let folder = try temporaryFolder(), scratch = folder.deletingLastPathComponent().resolvingSymlinksInPath()
        XCTAssertEqual(scratch.deletingLastPathComponent().path, TestScratch.root.resolvingSymlinksInPath().path)
        XCTAssertTrue(scratch.lastPathComponent.hasPrefix("run-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.appendingPathComponent(".maccad-scratch-lock").path))
        if let inherited = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"] {
            XCTAssertEqual(scratch.path, URL(fileURLWithPath: inherited).resolvingSymlinksInPath().path)
        }
    }

    func testMeasurementReadoutsPreserveSmallNonzeroValues() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(Dimensions.formatMeasurement(18571.681, fractionDigits: 3, locale: locale), "18,571.681")
        XCTAssertEqual(Dimensions.formatMeasurement(0, fractionDigits: 3, locale: locale), "0")
        XCTAssertEqual(Dimensions.formatMeasurement(-0.0, fractionDigits: 3, locale: locale), "0")
        XCTAssertEqual(Dimensions.formatMeasurement(6e-7, fractionDigits: 3, locale: locale), "6E-7")
        let volume = MeasurementReading(mode: .volume, magnitude: 6e-7)
        XCTAssertEqual(volume.formatted(in: .mm, locale: locale), "6E-7 mm³")
    }

    func testSplineFaceMeasurementRetainsAreaAndCentroidAfterPlacement() async throws {
        let fixture = fixtures.appendingPathComponent("Exchange/nurbs-unit-sphere.brep")
        let sphere = try await geometry.decodeBRep(Data(contentsOf: fixture), requiringSingleSolid: true)
        let offset = SIMD3<Double>(90_000, 91_000, 92_000)
        let moved = try await geometry.transform(sphere, by: .init(rotation: SIMD3(0.521, 0.634, 0.731), translation: offset))
        for (body, expectedCenter) in [(sphere, .zero), (moved, offset)] {
            let mesh = try await geometry.mesh(for: body), faces = Set(mesh.faceKeys)
            XCTAssertEqual(faces.count, 1)
            let face = try XCTUnwrap(faces.first)
            let (area, center) = try await geometry.measure(body, key: "", kind: .area, meshOrdinal: face)
            XCTAssertEqual(area, 4 * .pi, accuracy: 3e-8)
            assertVector(center, expectedCenter, accuracy: 1e-9)
            let reading = MeasurementReading(mode: .area, magnitude: area)
            XCTAssertEqual(reading.formatted(in: .mm, locale: Locale(identifier: "en_US")), "12.566371 mm²")
            XCTAssertEqual(reading.formatted(in: .cm, locale: Locale(identifier: "en_US")), "0.125664 cm²")
        }
    }

    func testEllipticRimMeasurementRetainsLengthAndCentroidAfterPlacement() async throws {
        let stockAxis = SketchEntity(.line(.zero, Point2(0, 30)), construction: true)
        var profile = SketchDraft(entities: [stockAxis])
        try profile.rectangle(.zero, Point2(5, 30))
        let revolved = try await geometry.revolve(profile, frame: SketchFrame(.xz), axis: stockAxis.id, angle: 2 * .pi)
        let stock = try XCTUnwrap(revolved.first?.solid)
        let cutter = try await geometry.box(width: 100, depth: 100, height: 100), slope = Double.pi / 3
        let bevel = try await geometry.transform(cutter, by: .init(rotation: SIMD3(0, slope, 0),
                                                                   translation: SIMD3(-50 * cos(slope), -50, 15 + 50 * sin(slope))))
        let full = try await geometry.cut(stock, with: [bevel])
        let yBlock = try await geometry.box(width: 60, depth: 31.2, height: 60)
        let xBlock = try await geometry.box(width: 27, depth: 60, height: 60)
        let blockShift = RigidTransform(translation: SIMD3(-30, -30, -5))
        let yClip = try await geometry.transform(yBlock, by: blockShift)
        let xClip = try await geometry.transform(xBlock, by: blockShift)
        let partial = try await geometry.cut(full, with: [yClip, xClip])
        // Integrals of the ellipse with semiaxes 10 and 5. Its trimmed rim
        // starts at asin(1.2 / 5) and ends at acos(-3 / 5).
        let fullCenter = SIMD3<Double>(0, 0, 15)
        let partialCenter = SIMD3(1.123271299700227, 4.155662198305294, 13.05443703823528)
        let samples = [(full, 48.442241102738386, fullCenter), (partial, 16.97868576680326, partialCenter)]
        let placement = SIMD3<Double>(80_000, 30_000, 20_000)
        for (body, expectedLength, expectedCenter) in samples {
            for angle in [0.0, 0.37] {
                let spin = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1)), translation = angle == 0 ? .zero : placement
                let placed = angle == 0 ? body : try await geometry.transform(body, by: .init(rotation: SIMD3(0, 0, angle),
                                                                                              translation: translation))
                let mesh = try await geometry.mesh(for: placed)
                let rims = mesh.edges.filter { edge in
                    edge.points.count > 4 && mesh.edgePoints[edge.points].allSatisfy { local in
                        let p = spin.inverse.act(mesh.worldPoint(local) - translation)
                        return abs(sin(slope) * p.x + cos(slope) * (p.z - 15)) < 1e-7 && abs(hypot(p.x, p.y) - 5) < 1e-7
                    }
                }
                XCTAssertEqual(rims.count, 1)
                let rim = try XCTUnwrap(rims.first), key = mesh.edgeReferences[rim.key] ?? ""
                let (length, center) = try await geometry.measure(placed, key: key, kind: .length, meshOrdinal: rim.key)
                XCTAssertEqual(length, expectedLength, accuracy: 1e-9)
                assertVector(center, spin.act(expectedCenter) + translation, accuracy: 1e-9)
            }
        }
        let mesh = try await geometry.mesh(for: full)
        let base = try XCTUnwrap(mesh.circularEdges.first { abs($0.radius - 5) < 1e-9 && abs(mesh.worldPoint($0.center).z) < 1e-9 })
        let (circumference, center) = try await geometry.measure(full, key: "", kind: .length, meshOrdinal: base.key)
        XCTAssertEqual(circumference, 10 * .pi, accuracy: 1e-10)
        XCTAssertEqual(simd_length(center), 0, accuracy: 1e-10)
    }

    func testSplineRimsMeasureTheTrimmedCurveBeforeAndAfterPlacement() async throws {
        let fixture = fixtures.appendingPathComponent("Exchange/trimmed-spline-profile.brep")
        let plate = try await geometry.decodeBRep(Data(contentsOf: fixture), requiringSingleSolid: true)
        let file = try temporaryFolder().appendingPathComponent("Trimmed Spline Plate.step")
        try await geometry.writeSTEP(plate, to: file)
        let imported = try await geometry.importSTEP(file)
        XCTAssertTrue(imported.skipped.isEmpty)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        let exchanged = try await geometry.decodeBRep(payload, requiringSingleSolid: true)
        // Simpson integrals of the cubic Bézier rim and the two cubic spans
        // of the B-spline rim. The B-spline crosses a C0 knot at 0.30 and
        // runs from 0.07 to 0.87, inside its first and last parameter spans.
        let expected: [(length: Double, centroid: SIMD3<Double>)] = [
            (80.73340582159106, SIMD3(22.058713792523484, 8.09655998567037, 0)),
            (93.70375061809759, SIMD3(26.240547342888565, -125.70492699710984, 0))
        ]
        for body in [plate, exchanged] {
            for angle in [0.0, 0.37] {
                let spin = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1))
                let translation: SIMD3<Double> = angle == 0 ? .zero : SIMD3(80_000, 30_000, 20_000)
                let placed = angle == 0 ? body : try await geometry.transform(body, by: .init(rotation: SIMD3(0, 0, angle),
                                                                                             translation: translation))
                let mesh = try await geometry.mesh(for: placed)
                let rims = mesh.edges.filter { edge in
                    edge.points.count > 5 && mesh.edgePoints[edge.points].allSatisfy {
                        abs(spin.inverse.act(mesh.worldPoint($0) - translation).z) < 1e-7
                    }
                }
                XCTAssertEqual(rims.count, 2)
                let ordered = rims.sorted {
                    spin.inverse.act(mesh.worldPoint(mesh.edgePoints[$0.points.lowerBound]) - translation).y >
                        spin.inverse.act(mesh.worldPoint(mesh.edgePoints[$1.points.lowerBound]) - translation).y
                }
                for (edge, reference) in zip(ordered, expected) {
                    let (length, centroid) = try await geometry.measure(placed, key: "", kind: .length, meshOrdinal: edge.key)
                    XCTAssertEqual(length, reference.length, accuracy: 1e-9)
                    assertVector(centroid, spin.act(reference.centroid) + translation, accuracy: 1e-9)
                }
            }
        }
        let mesh = try await geometry.mesh(for: plate)
        let vertical = try XCTUnwrap(mesh.edges.first { edge in
            guard edge.points.count == 2 else { return false }
            let start = mesh.edgePoints[edge.points.lowerBound], end = mesh.edgePoints[edge.points.upperBound - 1]
            return abs(start.x - end.x) < 1e-10 && abs(start.y - end.y) < 1e-10
        })
        let (height, midpoint) = try await geometry.measure(plate, key: "", kind: .length, meshOrdinal: vertical.key)
        XCTAssertEqual(height, 8, accuracy: 1e-10); XCTAssertEqual(midpoint.z, 4, accuracy: 1e-10)
    }

    func testConicRimsMeasureParabolicAndHyperbolicCutsAfterPlacement() async throws {
        let tip = Point2.zero, rim = Point2(24, 24), center = Point2(0, 24)
        let axis = SketchEntity(.line(tip, center), construction: true)
        let profile = SketchDraft(entities: [axis, SketchEntity(.line(tip, rim)),
                                             SketchEntity(.line(rim, center)), SketchEntity(.line(center, tip))])
        let solids = try await geometry.revolve(profile, frame: SketchFrame(.xz), axis: axis.id, angle: 2 * .pi)
        let cone = try XCTUnwrap(solids.first?.solid)
        let cutter = try await geometry.box(width: 200, depth: 200, height: 200)
        // Independently integrate x = slope*z - 1 on the cone x² + y² = z².
        // The plane is parallel to a generator for slope 1.
        let cases: [(slope: Double, length: Double, centroid: SIMD3<Double>)] = [
            (1, 68.91895498039158, SIMD3(10.950954958210641, 0, 11.950954958210641)),
            (0.98, 68.7734127692792, SIMD3(10.714864018624178, 0, 11.95394287614712))
        ]
        for sample in cases {
            let tilt = atan2(-1, sample.slope)
            let tool = try await geometry.transform(cutter, by: .init(rotation: SIMD3(0, tilt, 0),
                                                                     translation: SIMD3(-1 - 100 * cos(tilt), -100, 100 * sin(tilt))))
            let cut = try await geometry.cut(cone, with: [tool])
            for angle in [0.0, 0.37] {
                let spin = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1))
                let shift: SIMD3<Double> = angle == 0 ? .zero : SIMD3(80_000, 30_000, 20_000)
                let placed = angle == 0 ? cut : try await geometry.transform(cut, by: .init(rotation: SIMD3(0, 0, angle),
                                                                                           translation: shift))
                let mesh = try await geometry.mesh(for: placed)
                let rims = mesh.edges.filter { edge in
                    edge.points.count > 4 && mesh.edgePoints[edge.points].allSatisfy { local in
                        let p = spin.inverse.act(mesh.worldPoint(local) - shift)
                        return abs(p.x - sample.slope * p.z + 1) < 1e-7 && abs(hypot(p.x, p.y) - p.z) < 1e-7
                    }
                }
                XCTAssertEqual(rims.count, 1)
                let edge = try XCTUnwrap(rims.first)
                let (length, centroid) = try await geometry.measure(placed, key: mesh.edgeReferences[edge.key] ?? "",
                                                                    kind: .length, meshOrdinal: edge.key)
                XCTAssertEqual(length, sample.length, accuracy: 1e-9)
                assertVector(centroid, spin.act(sample.centroid) + shift, accuracy: 1e-9)
            }
        }
    }

    func testBridgeProducesClosedBoxMeshAndBRepRoundTrip() async throws {
        XCTAssertEqual(geometry.version, "8.0.2")
        let box = try await geometry.box(width: 60, depth: 40, height: 25), scene = try await geometry.scene(for: box)
        assertBox(scene.properties)
        XCTAssertEqual(scene.mesh.indices.count, 36); XCTAssertEqual(Set(scene.mesh.faceKeys).count, 6)
        XCTAssertEqual(Set(scene.mesh.edges.map(\.key)).count, 12)
        XCTAssertTrue(scene.mesh.indices.allSatisfy { Int($0) < scene.mesh.vertices.count })
        let data = try await geometry.encodeBRep(box), replay = try await geometry.decodeBRep(data)
        try await assertBox(geometry.properties(of: replay))
    }

    private func asymmetricMassPair(_ service: GeometryService, at offset: SIMD3<Double>) async throws -> [Solid] {
        let first = try await service.box(width: 2, depth: 3, height: 4)
        let second = try await service.box(width: 8, depth: 3, height: 2), rotation = SIMD3<Double>(0, 0, .pi / 4)
        let rotatedCenter = SIMD3(2.5 / sqrt(2.0), 5.5 / sqrt(2.0), 1), separation = SIMD3<Double>(12, -9, 6)
        let a = try await service.transform(first, by: .init(translation: offset - SIMD3(1, 1.5, 2)))
        let b = try await service.transform(second, by: .init(rotation: rotation, translation: offset + separation - rotatedCenter))
        return [a, b]
    }

    func testPhysicalMassPropertiesUseEachDensityAndMetricDisplacements() async throws {
        let service = geometry, offset = SIMD3<Double>(72_000, -56_000, 41_000)
        let pair = try await asymmetricMassPair(service, at: offset)
        let combined = try await service.combinedMassProperties(of: pair)
        let mixed = try await service.physicalMassProperties(of: pair, densitiesKgM3: [4000, 1000])
        XCTAssertEqual(mixed.volume, combined.volume, accuracy: 1e-7)
        XCTAssertEqual(mixed.surfaceArea, combined.surfaceArea, accuracy: 1e-7)
        // The smaller box now weighs twice as much as the larger one. The
        // parallel-axis contribution uses a reduced mass of 32 milligrams.
        XCTAssertEqual(mixed.mass, 0.000144, accuracy: 1e-13)
        assertDistance(mixed.centroid, offset + SIMD3(4, -3, 2))
        assertDistance(mixed.diagonal, SIMD3<Double>(4106, 6082, 7596) * 1e-12, accuracy: 1e-16)
        assertDistance(mixed.offDiagonal, SIMD3<Double>(3346, -2304, 1728) * 1e-12, accuracy: 1e-16)
        let uniform = try await service.physicalMassProperties(of: pair, densitiesKgM3: [7800, 7800])
        let expected = try XCTUnwrap(combined.weighted(densityKgM3: 7800))
        XCTAssertEqual(uniform.mass, expected.mass, accuracy: 1e-15)
        assertDistance(uniform.centroid, combined.centroid)
        assertDistance(uniform.diagonal, expected.diagonal, accuracy: 1e-17)
        assertDistance(uniform.offDiagonal, expected.offDiagonal, accuracy: 1e-17)
        let shared = try await service.physicalMassProperties(of: [pair[0], pair[0]], densitiesKgM3: [1000, 4000])
        XCTAssertEqual(shared.mass, 0.00012, accuracy: 1e-13)
        assertDistance(shared.diagonal, SIMD3<Double>(50, 40, 26) * 5e-12, accuracy: 1e-17)
    }

    func testPhysicalMassPropertiesValidateCoverageAndNumericRange() async throws {
        let service = geometry
        func reject(_ solids: [Solid], _ densities: [Double], line: UInt = #line) async throws {
            do {
                _ = try await service.physicalMassProperties(of: solids, densitiesKgM3: densities)
                XCTFail("Expected invalid mass inputs to fail.", line: line)
            } catch is GeometryFailure {}
        }
        let cube = try await service.box(width: 800, depth: 800, height: 800)
        try await reject([], [])
        try await reject([cube], [])
        try await reject([cube], [1000, 2000])
        try await reject([cube, cube], [1000])
        for invalid in [0.0, -1, .nan, .infinity, .leastNonzeroMagnitude] { try await reject([cube, cube], [1000, invalid]) }
        // Each 0.512 m³ cube is measurable. The sum can overflow, and so
        // can the shifted inertia even if the mass itself remains finite.
        let high = Double.greatestFiniteMagnitude
        let one = try await service.physicalMassProperties(of: [cube], densitiesKgM3: [high])
        XCTAssertTrue(one.mass.isFinite)
        try await reject([cube, cube], [high, high])
        let near = try await service.transform(cube, by: .init(translation: SIMD3(1000, 0, 0)))
        let finite = try await service.physicalMassProperties(of: [cube, near], densitiesKgM3: [high / 2, high / 2])
        assertDistance(finite.centroid, SIMD3(900, 400, 400))
        let far = try await service.transform(cube, by: .init(translation: SIMD3(10_000, 0, 0)))
        try await reject([cube, far], [high / 2, high / 2])
    }

    func testCombinedMassPropertiesPreserveCentroidAndSignedTensorFarFromOrigin() async throws {
        let service = geometry
        for offset in [SIMD3<Double>.zero, SIMD3(72_000, -56_000, 41_000)] {
            let pair = try await asymmetricMassPair(service, at: offset)
            let measured = try await service.combinedMassProperties(of: pair)
            XCTAssertEqual(measured.volume, 72, accuracy: 1e-7)
            XCTAssertEqual(measured.surfaceArea, 144, accuracy: 1e-7)
            assertDistance(measured.centroid, offset + SIMD3(8, -6, 4))
            // The two volumes give reduced mass 16. Rotating the second box
            // adds −110 to Ixy in addition to the parallel-axis contribution.
            let diagonal = SIMD3<Double>(2084, 3082, 3918), products = SIMD3<Double>(1618, -1152, 864)
            assertDistance(measured.inertiaDiagonal, diagonal, accuracy: 1e-5)
            assertDistance(measured.inertiaOffDiagonal, products, accuracy: 1e-5)
            let weighted = try XCTUnwrap(measured.weighted(densityKgM3: 7800))
            XCTAssertEqual(weighted.mass, 0.0005616, accuracy: 1e-12)
            assertDistance(weighted.diagonal, diagonal * 7.8e-12, accuracy: 1e-16)
            assertDistance(weighted.offDiagonal, products * 7.8e-12, accuracy: 1e-16)
        }
    }

    func testCombinedMassPropertiesValidateDensitySelectionAndCancellation() async throws {
        let service = geometry
        do {
            _ = try await service.combinedMassProperties(of: [])
            XCTFail("An empty selection has no center of mass.")
        } catch let error as GeometryFailure { XCTAssertEqual(error.kind, .missingInput) }
        let box = try await service.box(width: 10, depth: 12, height: 14)
        let single = try await service.massProperties(of: box)
        let unchanged = try await service.combinedMassProperties(of: [box])
        XCTAssertEqual(unchanged, single)
        for density in [0.0, -1, .nan, .infinity, .leastNonzeroMagnitude] {
            XCTAssertNil(single.weighted(densityKgM3: density))
        }
        // Repeated instances count once each, even with coincident geometry.
        let copies = Array(repeating: box, count: 257)
        let combined = try await service.combinedMassProperties(of: copies)
        XCTAssertEqual(combined.volume, single.volume * 257, accuracy: 1e-7)
        XCTAssertEqual(combined.surfaceArea, single.surfaceArea * 257, accuracy: 1e-7)
        assertDistance(combined.centroid, single.centroid)
        assertDistance(combined.inertiaDiagonal, single.inertiaDiagonal * 257, accuracy: 1e-6)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.combinedMassProperties(of: copies)
        }
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled measurement should not return properties.")
        } catch is CancellationError {}
    }

    func testBodyMassPropertiesOfQuarterTurnExtrudedBracket() async throws {
        let service = geometry, profile = try SketchDraft.rectangle(Point2(3, 2), Point2(23, 12))
        let parts = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 4)
        let bracket = try XCTUnwrap(parts.first?.solid)
        let pose = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(40, 10, 3))
        let placed = try await service.transform(bracket, by: pose)
        let properties = try await service.massProperties(of: placed)
        XCTAssertEqual(properties.volume, 800, accuracy: 1e-7)
        XCTAssertEqual(properties.surfaceArea, 640, accuracy: 1e-7)
        assertDistance(properties.centroid, SIMD3(33, 23, 5))
        assertDistance(properties.inertiaDiagonal, SIMD3<Double>(416, 116, 500) * (800.0 / 12), accuracy: 1e-6)
        assertDistance(properties.inertiaOffDiagonal, .zero, accuracy: 1e-6)
    }

    func testBodyMassPropertiesRotateTheCentroidalTensorAndIgnoreTranslation() async throws {
        let stock = try await geometry.box(width: 60, depth: 40, height: 25), volume = 60_000.0
        let diagonal = volume / 12 * SIMD3<Double>(40 * 40 + 25 * 25, 60 * 60 + 25 * 25, 60 * 60 + 40 * 40)
        let angle = 0.37, sine = sin(angle), cosine = cos(angle), translation = SIMD3<Double>(72_000, -56_000, 41_000)
        let rotated = try await geometry.transform(stock, by: .init(rotation: SIMD3(0, 0, angle)))
        let remote = try await geometry.transform(stock, by: .init(rotation: SIMD3(0, 0, angle), translation: translation))
        let properties = try await geometry.massProperties(of: stock)
        XCTAssertEqual(properties.volume, volume, accuracy: 1e-7)
        XCTAssertEqual(properties.surfaceArea, 9_800, accuracy: 1e-7)
        assertDistance(properties.centroid, SIMD3(30, 20, 12.5), accuracy: 1e-8)
        assertDistance(properties.inertiaDiagonal, diagonal, accuracy: 1e-3)
        XCTAssertEqual(simd_length(properties.inertiaOffDiagonal), 0, accuracy: 1e-3)
        let rotatedCenter = SIMD3(30 * cosine - 20 * sine, 30 * sine + 20 * cosine, 12.5)
        let rotatedDiagonal = SIMD3(diagonal.x * cosine * cosine + diagonal.y * sine * sine,
                                    diagonal.x * sine * sine + diagonal.y * cosine * cosine, diagonal.z)
        let rotatedProducts = SIMD3((diagonal.x - diagonal.y) * sine * cosine, 0, 0)
        for (solid, offset) in [(rotated, SIMD3<Double>.zero), (remote, translation)] {
            let measured = try await geometry.massProperties(of: solid)
            XCTAssertEqual(measured.volume, volume, accuracy: 1e-7)
            XCTAssertEqual(measured.surfaceArea, 9_800, accuracy: 1e-7)
            assertDistance(measured.centroid, rotatedCenter + offset, accuracy: 1e-8)
            assertDistance(measured.inertiaDiagonal, rotatedDiagonal, accuracy: 1e-3)
            assertDistance(measured.inertiaOffDiagonal, rotatedProducts, accuracy: 1e-3)
            XCTAssertLessThan(measured.inertiaOffDiagonal.x, 0)
        }
    }

    func testBodyMassPropertiesSubtractAnOffCenterBoreAndIncludeItsInnerWall() async throws {
        let height = 8.0, radius = 4.0, holeAxis = Point2(43, 12)
        let stock = try await geometry.box(width: 60, depth: 40, height: height)
        let tools = try await geometry.extrude(try .circle(center: holeAxis, radius: radius, positioned: true),
                                               frame: SketchFrame(.xy), start: -1, distance: height + 2)
        let bored = try await geometry.cut(stock, with: [XCTUnwrap(tools.first?.solid)])
        let stockCenter = SIMD3(30, 20, height / 2), holeCenter = SIMD3(holeAxis.x, holeAxis.y, height / 2)
        let stockVolume = 60 * 40 * height, holeVolume = Double.pi * radius * radius * height
        let volume = stockVolume - holeVolume, centroid = (stockVolume * stockCenter - holeVolume * holeCenter) / volume
        let surfaceArea = 2 * (60 * 40 + (60 + 40) * height) - 2 * .pi * radius * radius + 2 * .pi * radius * height
        let stockDiagonal = stockVolume / 12 * SIMD3(40 * 40 + height * height, 60 * 60 + height * height, 60 * 60 + 40 * 40)
        let boreRadial = holeVolume * (3 * radius * radius + height * height) / 12
        let boreDiagonal = SIMD3(boreRadial, boreRadial, holeVolume * radius * radius / 2)
        let stockShift = parallelAxis(offset: stockCenter - centroid, volume: stockVolume)
        let boreShift = parallelAxis(offset: holeCenter - centroid, volume: holeVolume)
        // MOD-156. Calculate the sampled study before the metrology cache is warm.
        let study = try await geometry.physicalMassProperties(of: [bored], densitiesKgM3: [2700], study: true)
        XCTAssertEqual(study.mass, volume * 2.7e-6, accuracy: 1e-10)
        assertDistance(study.centroid, centroid, accuracy: 1e-7)
        let measured = try await geometry.massProperties(of: bored)
        assertDistance(study.diagonal, measured.inertiaDiagonal * 2.7e-12, accuracy: 1e-11)
        assertDistance(study.offDiagonal, measured.inertiaOffDiagonal * 2.7e-12, accuracy: 1e-11)
        XCTAssertEqual(measured.volume, volume, accuracy: 1e-7)
        XCTAssertEqual(measured.surfaceArea, surfaceArea, accuracy: 1e-7)
        assertDistance(measured.centroid, centroid, accuracy: 1e-8)
        assertDistance(measured.inertiaDiagonal, stockDiagonal + stockShift.diagonal - boreDiagonal - boreShift.diagonal, accuracy: 1e-3)
        assertDistance(measured.inertiaOffDiagonal, stockShift.offDiagonal - boreShift.offDiagonal, accuracy: 1e-3)
    }

    func testMassOfAngledFabricaStockWithAndWithoutATaperOrBore() async throws {
        // SCR-06. Fabrica's coolant hose used to take minutes in the projected
        // integrator. Check closed-form frustum integrals independently of the
        // kernel's quadrature, including every signed product of inertia.
        let origin = SIMD3<Double>(163.1, 64, 127)
        let axis = simd_normalize(SIMD3<Double>(-1, 2, 3)), length = 11.0
        let path = SpatialSketch([.init(origin), .init(origin + axis * length)], smooth: false)
        func integrals(_ a: Double, _ b: Double) -> SIMD4<Double> {
            let aa = a*a, ab = a*b, bb = b*b
            let fourth = (aa*aa + aa*ab + aa*bb + ab*bb + bb*bb) / 5
            return SIMD4((aa + ab + bb) / 3, (aa + 2*ab + 3*bb) / 12, (aa + 3*ab + 6*bb) / 30, fourth)
        }
        for (taper, wall) in [(1.0, 0.0), (0.71, 0.0), (1.0, 0.25), (1.25, 2.0)] {
            let a = 11.0, b = a * taper
            let design = SpatialLoft(profile: .circle, width: 2*a, height: 2*a, endScale: taper, wall: wall)
            let body = try await geometry.spatialLoft(design, paths: [path], id: CADID())
            let result = try await geometry.massProperties(of: body)
            let c = wall == 0 ? 0 : a - wall, d = wall == 0 ? 0 : b - wall
            let q = (integrals(a, b) - integrals(c, d)) * (Double.pi * length)
            let axial = q.w / 2
            let transverse = axial / 2 + length * length * (q.z - q.y * q.y / q.x)
            let area = a*a + b*b - c*c - d*d + (a + b + c + d) * hypot(length, b - a)
            let cross = SIMD3(axis.x * axis.y, axis.x * axis.z, axis.y * axis.z)
            XCTAssertEqual(result.volume, q.x, accuracy: 1e-7)
            XCTAssertEqual(result.surfaceArea, .pi * area, accuracy: 1e-7)
            assertDistance(result.centroid, origin + axis * (length * q.y / q.x), accuracy: 1e-8)
            assertDistance(result.inertiaDiagonal, SIMD3(repeating: transverse) + axis * axis * (axial - transverse), accuracy: 1e-5)
            assertDistance(result.inertiaOffDiagonal, cross * (axial - transverse), accuracy: 1e-5)
        }
    }

    func testEccentricAndBlindBoresKeepTheirShiftedCentroids() async throws {
        let frame = SketchFrame(.xy)
        func cylinder(_ x: Double, _ radius: Double, _ extra: Double) async throws -> Solid {
            let disk = try SketchDraft.circle(center: Point2(x, 0), radius: radius, positioned: true)
            let bodies = try await geometry.extrude(disk, frame: frame, start: -extra, distance: 10 + 2 * extra)
            return try XCTUnwrap(bodies.first?.solid)
        }
        let stock = try await cylinder(0, 10, 0), drill = try await cylinder(4, 3, 1)
        let bored = try await geometry.cut(stock, with: [drill])
        let result = try await geometry.massProperties(of: bored)
        assertDistance(result.centroid, SIMD3(-36.0 / 91, 0, 5), accuracy: 1e-8)
        XCTAssertEqual(result.volume, .pi * 910, accuracy: 1e-7)
        // A blind bore introduces a third cap. Projecting the front profile
        // through the entire stock would remove an extra 5 mm of material.
        let lifted = try await geometry.transform(drill, by: .init(translation: SIMD3(0, 0, 6)))
        let blind = try await geometry.cut(stock, with: [lifted])
        let partial = try await geometry.massProperties(of: blind)
        let center = (1000 * SIMD3<Double>(0, 0, 5) - 45 * SIMD3<Double>(4, 0, 7.5)) / 955
        assertDistance(partial.centroid, center, accuracy: 1e-8)
        XCTAssertEqual(partial.volume, .pi * 955, accuracy: 1e-7)
    }

    func testBodyMassPropertiesMatchTheCircularSlicesOfAnEccentricRuledLoft() async throws {
        let startRadius = 3.0, endRadius = 5.0, height = 11.0
        let start = SIMD3<Double>(2, -4, 0), end = SIMD3<Double>(9, -1, height)
        let first = try SketchDraft.circle(center: Point2(start.x, start.y), radius: startRadius, positioned: true)
        let last = try SketchDraft.circle(center: Point2(end.x, end.y), radius: endRadius, positioned: true)
        let frame = SketchFrame(.xy)
        let loft = try await geometry.loft([(CADID(), first, frame), (CADID(), last, frame.offsetAlongNormal(by: height))], id: CADID())
        let radiusChange = endRadius - startRadius
        let areaIntegral = startRadius * startRadius + startRadius * radiusChange + radiusChange * radiusChange / 3
        let firstMoment = startRadius * startRadius / 2 + 2 * startRadius * radiusChange / 3 + radiusChange * radiusChange / 4
        let centroid = start + (end - start) * (firstMoment / areaIntegral)
        // Three Gauss points integrate the fourth-degree slice moments exactly.
        let offset = sqrt(3.0 / 5) / 2, samples = [(0.5 - offset, 5.0 / 18), (0.5, 4.0 / 9), (0.5 + offset, 5.0 / 18)]
        var diagonal = SIMD3<Double>.zero, offDiagonal = SIMD3<Double>.zero
        for (t, weight) in samples {
            let center = start + (end - start) * t, radius = startRadius + radiusChange * t
            let volume = Double.pi * radius * radius * height * weight, radialMoment = volume * radius * radius / 4
            let shift = parallelAxis(offset: center - centroid, volume: volume)
            diagonal += SIMD3(radialMoment, radialMoment, 2 * radialMoment) + shift.diagonal
            offDiagonal += shift.offDiagonal
        }
        let measured = try await geometry.massProperties(of: loft)
        XCTAssertEqual(measured.volume, .pi * height * areaIntegral, accuracy: 1e-7)
        assertDistance(measured.centroid, centroid, accuracy: 1e-8)
        assertDistance(measured.inertiaDiagonal, diagonal, accuracy: 1e-4)
        assertDistance(measured.inertiaOffDiagonal, offDiagonal, accuracy: 1e-4)
    }

    func testBodyMassPropertiesOfSabikMatchSixfoldSectionIntegrals() async throws {
        let service = geometry, frame = SketchFrame(.xy), angle = Double.pi / 6
        var hex = SketchDraft()
        try hex.positionedRegularPolygon(center: .zero, radius: 22 / cos(angle), sides: 6, angle: angle)
        let sections = [(CADID(), hex, frame), (CADID(), SketchDraft.circleDraft(radius: 22), frame.offsetAlongNormal(by: 92))]
        let rails = SketchDraft(entities: [1.0, -1.0].map { sign in
            SketchEntity(.spline(start: Point2(22 * sign, 0), control1: Point2(6 * sign, 28),
                                 control2: Point2(6 * sign, 64), end: Point2(22 * sign, 92)))
        })
        let duct = try await service.loft(sections, id: CADID(), wallThickness: 2, rail: (rails, SketchFrame(.xz)))

        // Seven Gauss nodes integrate the degree-12 height moments exactly.
        // Reuse them over a 30° half-sector for the angular integrals.
        var samples = [(0.5, 0.4179591836734694 / 2)]
        for (node, weight) in [(0.4058451513773972, 0.3818300505051189),
                               (0.7415311855993945, 0.2797053914892766),
                               (0.9491079123427585, 0.1294849661688697)] {
            samples.append(((1 - node) / 2, weight / 2))
            samples.append(((1 + node) / 2, weight / 2))
        }
        var volume = 0.0, first = 0.0, second = 0.0, polar = 0.0
        for (t, weight) in samples {
            let z = t * (84 + t * (24 - 16 * t)), dz = weight * (84 + 48 * t * (1 - t)), span = 22 - 48 * t * (1 - t)
            let outer = span * span, inner = (span - 2) * (span - 2), breadth = (1 - t) / cos(angle) + t
            for (fraction, angularWeight) in samples {
                // Blend a unit-apothem flat and unit arc at matching chord
                // fractions. By Green's theorem dA = (x dy − y dx) / 2,
                // and the polar second moment uses (x² + y²) dA / 2.
                let theta = fraction * angle, x = 1 - t + t * cos(theta), y = breadth * sin(theta)
                let jacobian = breadth * ((1 - t) * cos(theta) + t)
                let unit = 12 * angle * angularWeight * jacobian * dz / 2, dv = unit * (outer - inner)
                volume += dv
                first += z * dv
                second += z * z * dv
                polar += unit * (x * x + y * y) * (outer * outer - inner * inner) / 2
            }
        }
        let center = first / volume, transverse = second - first * center + polar / 2
        let measured = try await service.massProperties(of: duct)
        XCTAssertEqual(measured.volume, volume, accuracy: 1e-6)
        assertDistance(measured.centroid, SIMD3(0, 0, center), accuracy: 1e-8)
        assertDistance(measured.inertiaDiagonal, SIMD3(transverse, transverse, polar), accuracy: 1e-3)
        assertDistance(measured.inertiaOffDiagonal, .zero, accuracy: 1e-3)
    }

    private func parallelAxis(offset: SIMD3<Double>, volume: Double) -> (diagonal: SIMD3<Double>, offDiagonal: SIMD3<Double>) {
        let s = offset * offset
        return (volume * SIMD3(s.y + s.z, s.x + s.z, s.x + s.y), -volume * SIMD3(offset.x * offset.y, offset.x * offset.z, offset.y * offset.z))
    }

    func testRigidTurnsRespectTheExactModelingEnvelope() async throws {
        let solids = try await geometry.extrude(try .rectangle(Point2(99_990, 99_990), Point2(100_000, 100_000)),
                                                frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(solids.first?.solid)
        let originalMinimum = SIMD3(99_990.0, 99_990, 0), originalMaximum = SIMD3(100_000.0, 100_000, 10)
        let turns: [(String, SIMD3<Double>, SIMD3<Double>)] = [("90 deg", SIMD3(-100_000, 99_990, 0), SIMD3(-99_990, 100_000, 10)),
            ("-90 deg", SIMD3(99_990, -100_000, 0), SIMD3(100_000, -99_990, 10)),
            ("180 deg", SIMD3(-100_000, -100_000, 0), SIMD3(-99_990, -99_990, 10)),
            ("270 deg", SIMD3(99_990, -100_000, 0), SIMD3(100_000, -99_990, 10)),
            ("360 deg", originalMinimum, originalMaximum),
            ("-720 deg", originalMinimum, originalMaximum),
            ("450 deg", SIMD3(-100_000, 99_990, 0), SIMD3(-99_990, 100_000, 10)),
            ("2340 deg", SIMD3(-100_000, -100_000, 0), SIMD3(-99_990, -99_990, 10))
        ]
        for (text, minimum, maximum) in turns {
            let angle = try Dimensions.angle(text, locale: Locale(identifier: "en_US"))
            let moved = try await geometry.transform(stock, by: RigidTransform(rotation: SIMD3(0, 0, angle)))
            let properties = try await geometry.properties(of: moved)
            XCTAssertEqual(properties.minimum, minimum, text); XCTAssertEqual(properties.maximum, maximum, text)
            XCTAssertEqual(properties.volume, 1_000, accuracy: 1e-8, text)
        }
        let composite = RigidTransform(rotation: SIMD3(repeating: .pi / 2), translation: SIMD3(3, -4, 2))
        let composed = try await geometry.transform(stock, by: composite)
        let placed = try await geometry.properties(of: composed)
        XCTAssertEqual(placed.minimum, SIMD3(3, 99_986, -99_998))
        XCTAssertEqual(placed.maximum, SIMD3(13, 99_996, -99_988))
        for offset in [-1e-8, 1e-8] {
            let angle = .pi / 2 + offset
            try await expectGeometryFailure("A nearby angle extends past one edge of the envelope.") {
                _ = try await geometry.transform(stock, by: RigidTransform(rotation: SIMD3(0, 0, angle)))
            } verify: { failure in
                XCTAssertEqual(failure.kind, .invalidShape)
                XCTAssertEqual(failure.message, "The shape exceeds the modeling envelope.")
            }
            let shift = SIMD3(0.002, -0.002, -2)
            let moved = try await geometry.transform(stock, by: RigidTransform(rotation: SIMD3(0, 0, angle), translation: shift))
            let points = [99_990.0, 100_000].flatMap { x in
                [99_990.0, 100_000].map { y in SIMD3(x * cos(angle) - y * sin(angle), x * sin(angle) + y * cos(angle), 0) + shift }
            }
            let measured = try await geometry.properties(of: moved)
            assertXY(measured.minimum, try XCTUnwrap(points.map(\.x).min()), try XCTUnwrap(points.map(\.y).min()), accuracy: 1e-8)
            assertXY(measured.maximum, try XCTUnwrap(points.map(\.x).max()), try XCTUnwrap(points.map(\.y).max()), accuracy: 1e-8)
        }
    }

    func testTranslatedBooleanPreservesShallowOverlapAndRetainedFaceProvenance() async throws {
        let thickness = 0.2, overlap = 8.14e-6, commonArea = 2 * acos(0.5) - sqrt(3.0) / 2, frame = SketchFrame(.xy)
        let rotation = SIMD3(0.3, 0.5, 0.7), remote = SIMD3(69_000.0, 23_456.0, 22_222.0)
        let targetProfile = try SketchDraft.circle(center: .zero, radius: 1, positioned: true)
        let toolProfile = try SketchDraft.circle(center: Point2(1, 0), radius: 1, positioned: true)
        let targets = try await geometry.extrude(targetProfile, frame: frame, distance: thickness)
        let tools = try await geometry.extrude(toolProfile, frame: frame, start: thickness - overlap, distance: thickness)
        let shallowTools = try await geometry.extrude(toolProfile, frame: frame, start: thickness - 2e-7, distance: thickness)
        let target = try XCTUnwrap(targets.first?.solid), tool = try XCTUnwrap(tools.first?.solid)
        let shallowTool = try XCTUnwrap(shallowTools.first?.solid)
        XCTAssertGreaterThan(overlap * commonArea, 1e-6); XCTAssertLessThan(2e-7 * commonArea, 1e-6)
        for joining in [true, false] {
            let stockVolume = (joining ? 2 : 1) * .pi * thickness
            var retainedFace: String?
            for translation in [SIMD3<Double>.zero, remote] {
                let transform = RigidTransform(rotation: rotation, translation: translation)
                let placedTarget = try await geometry.transform(target, by: transform)
                let placedTool = try await geometry.transform(tool, by: transform)
                let result = try await geometry.cut(placedTarget, with: [placedTool], joining: joining)
                let properties = try await geometry.properties(of: result)
                assertSolid(properties, volume: stockVolume - overlap * commonArea, volumeAccuracy: 2e-9)
                if retainedFace == nil {
                    let mesh = try await geometry.mesh(for: result)
                    for key in Set(mesh.faceReferences.values) {
                        let (area, center) = try await geometry.measure(result, key: key, kind: .area)
                        if abs(area - .pi) < 1e-8 && simd_length(center) < 1e-8 { retainedFace = key }
                    }
                }
                let key = try XCTUnwrap(retainedFace)
                let (area, center) = try await geometry.measure(result, key: key, kind: .area)
                XCTAssertEqual(area, .pi, accuracy: 2e-8)
                assertDistance(center, translation, accuracy: 1e-7)
            }
            let transform = RigidTransform(rotation: rotation, translation: remote)
            let placedTarget = try await geometry.transform(target, by: transform)
            let placedTool = try await geometry.transform(shallowTool, by: transform)
            try await expectGeometryFailure("An overlap below the minimum volume must fail.") {
                _ = try await geometry.cut(placedTarget, with: [placedTool], joining: joining)
            } verify: { XCTAssertEqual($0.kind, .noMaterialEffect) }
        }
    }

    func testCellPartitionSelectsExactMaterialAndExplainsMissingOverlap() async throws {
        let stock = try await geometry.box(width: 20, depth: 20, height: 20)
        let cutter = try await geometry.box(width: 10, depth: 8, height: 10)
        let left = try await geometry.transform(cutter, by: .init(translation: [8, 2, 14]))
        let right = try await geometry.transform(cutter, by: .init(translation: [14, 2, 14]))
        for (op, expected) in [(BooleanOperation.union, 8704.0), (.cut, 7424), (.intersect, 192)] {
            for partition in [false, true] {
                let result = try await geometry.combine(stock, tools: [left, right], operation: op, partition: partition)
                let props = try await geometry.properties(of: result)
                assertSolid(props, volume: expected, volumeAccuracy: 1e-5)
            }
        }
        for offset in [20.0, 23.5] {
            let miss = try await geometry.transform(cutter, by: .init(translation: [offset, 2, 14]))
            try await expectGeometryFailure("An intersect must include every tool.") {
                _ = try await geometry.combine(stock, tools: [left, miss], operation: .intersect, partition: true)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .noMaterialEffect)
                XCTAssertEqual(failure.inputIndex, 1)
                XCTAssertTrue(failure.message.contains(offset == 20 ? "touches" : "3.5 mm"), failure.message)
            }
        }
    }

    func testBooleanCutRejectsTwoOpenPocketsTouchingAtOneVertex() async throws {
        let stock = try await geometry.box(width: 20, depth: 20, height: 20)
        let cutter = try await geometry.box(width: 8, depth: 8, height: 11)
        let low = try await geometry.transform(cutter, by: .init(translation: [2, 2, -1]))
        for gap in [-0.02, 0, 0.02] {
            let high = try await geometry.transform(cutter, by: .init(translation: SIMD3(repeating: 10 + gap)))
            if gap == 0 {
                try await expectGeometryFailure("Opposite pockets cannot share just one vertex in a single shell.") {
                    _ = try await geometry.cut(stock, with: [low, high])
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertTrue(failure.message.contains("zero-thickness point"), failure.message)
                }
            } else {
                let result = try await geometry.cut(stock, with: [low, high])
                let overlap = pow(max(0, -gap), 3)
                let measured = try await geometry.properties(of: result)
                XCTAssertEqual(measured.volume, 8000 - 64 * (20 - gap) + overlap, accuracy: 1e-6)
            }
        }
    }

    func testBooleanCutRejectsCavityThatTouchesTheExteriorAtOneVertex() async throws {
        let stock = try await geometry.box(width: 50, depth: 40, height: 5)
        let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 2)), construction: true)
        let arc = SketchEntity(.arc(center: .zero, radius: 2, startAngle: -.pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(Point2(0, 2), Point2(0, -2))), profile = SketchDraft(entities: [axis, arc, chord])
        let tools = try await geometry.revolve(profile, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let sphere = try XCTUnwrap(tools.first?.solid), sphereVolume = 32 * Double.pi / 3
        for clearance in [-0.01, 0, 0.01] {
            let tool = try await geometry.transform(sphere, by: .init(translation: SIMD3(12, 10, 2 + clearance)))
            if clearance == 0 {
                try await expectGeometryFailure("The cavity and the outer surface cannot share a single vertex.") {
                    _ = try await geometry.cut(stock, with: [tool])
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertTrue(failure.message.contains("zero-thickness point"), failure.message)
                }
            } else {
                let result = try await geometry.cut(stock, with: [tool])
                let properties = try await geometry.properties(of: result)
                let capHeight = max(0, -clearance), externalCap = Double.pi * capHeight * capHeight * (2 - capHeight / 3)
                assertSolid(properties, volume: 10_000 - sphereVolume + externalCap, volumeAccuracy: 1e-8)
            }
        }
        let remainingStock = try await geometry.properties(of: stock)
        XCTAssertEqual(remainingStock.volume, 10_000, accuracy: 1e-8)
    }

    func testFullRevolveDistinguishesShallowOverlapFromCylindricalContact() async throws {
        let frame = SketchFrame(.xy), axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        for clearance in [0.000005, 0, -0.000005] {
            var draft = SketchDraft(entities: [axis])
            try draft.rectangle(Point2(100, 0), Point2(200, 10))
            try draft.rectangle(Point2(-210, 0), Point2(-200 - clearance, 10))
            do {
                let solids = try await geometry.revolve(draft, frame: frame, axis: axis.id, angle: 2 * .pi)
                XCTAssertGreaterThanOrEqual(clearance, 0); XCTAssertEqual(solids.count, 2)
                var combinedVolume = 0.0
                for solid in solids {
                    let properties = try await geometry.properties(of: solid.solid)
                    XCTAssertEqual(properties.solidCount, 1)
                    combinedVolume += properties.volume
                }
                let innerRadius = 200 + clearance
                let expectedProfileArea = 200.0 * 200 - 100.0 * 100 + 210.0 * 210 - innerRadius * innerRadius
                let expected = 10 * .pi * expectedProfileArea
                XCTAssertEqual(combinedVolume, expected, accuracy: 1e-6)
            } catch let failure as GeometryFailure {
                XCTAssertLessThan(clearance, 0); XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.profile]); XCTAssertTrue(failure.message.contains("overlap"))
            }
        }
    }

    func testExtrudeClosesProfileGapsWithinJoinTolerance() async throws {
        let gap = 0.000004
        let entities = [SketchEntity(.line(Point2(gap, 0), Point2(60 - gap, 0))),
            SketchEntity(.line(Point2(60, 40 - gap), Point2(60, gap))),
            SketchEntity(.line(Point2(60 - gap, 40), Point2(gap, 40))), SketchEntity(.line(Point2(0, 40 - gap), Point2(0, gap)))
        ]
        let solids = try await geometry.extrude(SketchDraft(entities: entities), frame: SketchFrame(.xy), distance: 10)
        XCTAssertEqual(solids.count, 1)
        let solid = try XCTUnwrap(solids.first?.solid), properties = try await geometry.properties(of: solid)
        assertSolid(properties, volume: 24_000, volumeAccuracy: 0.01)
    }

}

final class PhaseOnePartBTests: XCTestCase {
    func testRevolveCutMeasuresSmallCircularNotchesAtEitherEndOfStock() async throws {
        let radius = 5.0, thickness = 10.0, stockVolume = 24_000.0, minimumChange = stockVolume * 1e-9
        for cap in [0.000068, 0.000069, 0.0002] {
            let front = radius - cap
            let stock = try await geometry.extrude(try .rectangle(Point2(0, front), Point2(60, front + 40)),
                                                   frame: SketchFrame(.xy), distance: thickness)
            let body = try XCTUnwrap(stock.first?.solid), before = try await geometry.properties(of: body)
            XCTAssertEqual(before.volume, stockVolume, accuracy: 1e-8)
            let angle = acos(1 - cap / radius)
            let expectedRemoval = thickness * radius * radius * (angle - sin(angle) * cos(angle))
            for x in [10.0, 55.0] {
                var profile = try SketchDraft.rectangle(Point2(x, -1), Point2(x + radius, thickness))
                let axis = SketchEntity(.line(Point2(x, -1), Point2(x, thickness)), construction: true)
                profile.entities.append(axis)
                let shapes = try await geometry.revolve(profile, frame: SketchFrame(.xz), axis: axis.id,
                                                        angle: 2 * .pi, mode: .cut, outputs: [])
                let cylinder = try XCTUnwrap(shapes.first?.solid)
                let cutter = try await geometry.properties(of: cylinder)
                XCTAssertEqual(cutter.volume, 275 * .pi, accuracy: 1e-8)
                do {
                    let cut = try await geometry.cut(body, with: [cylinder])
                    XCTAssertGreaterThan(expectedRemoval, minimumChange)
                    let after = try await geometry.properties(of: cut)
                    XCTAssertEqual(after.solidCount, 1)
                    XCTAssertEqual(before.volume - after.volume, expectedRemoval, accuracy: 2e-9)
                } catch let failure as GeometryFailure {
                    XCTAssertLessThanOrEqual(expectedRemoval, minimumChange, failure.message)
                    XCTAssertEqual(failure.kind, .noMaterialEffect)
                }
            }
        }
    }

    func testFilletMeshIdentifiesNewBlendFacesOnly() async throws {
        var profile = try SketchDraft.rectangle(.zero, Point2(60, 40))
        try profile.positionedCircle(center: Point2(30, 20), radius: 3)
        let bodies = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid), stockMesh = try await geometry.mesh(for: stock)
        XCTAssertTrue(stockMesh.filletFaceKeys.isEmpty)
        let edge = try stockMesh.edgeKey { $0.allSatisfy { abs($0.y) < 1e-7 && abs($0.z - 10) < 1e-7 } }
        let rounded = try await geometry.fillet(stock, edges: [edge], radius: 1)
        let roundMesh = try await geometry.mesh(for: rounded)
        let curvedFaces = Set(roundMesh.faceKeys).subtracting(roundMesh.planarFaceKeys)
        XCTAssertEqual(roundMesh.filletFaceKeys.count, 1)
        XCTAssertTrue(roundMesh.filletFaceKeys.isSubset(of: curvedFaces))
        XCTAssertEqual(curvedFaces.subtracting(roundMesh.filletFaceKeys).count, 1, "The original bore is curved but is not a fillet.")
        let blend = try XCTUnwrap(roundMesh.filletFaceKeys.first)
        let (area, _) = try await geometry.measure(rounded, key: "", kind: .area, meshOrdinal: blend)
        XCTAssertEqual(area, 30 * .pi, accuracy: 1e-6)
        let chamfered = try await geometry.fillet(stock, edges: [edge], radius: 1, chamfer: true)
        let chamferMesh = try await geometry.mesh(for: chamfered)
        XCTAssertTrue(chamferMesh.filletFaceKeys.isEmpty)
        XCTAssertEqual(Set(chamferMesh.faceKeys).subtracting(chamferMesh.planarFaceKeys).count, 1)
    }

    @MainActor func testChainedChamferKeepsItsBoundaryReferenceWhenTheFirstBevelChanges() async throws {
        let history = makeHistory()
        func edge(in body: EvaluatedBody, y: Double, z: Double) throws -> String {
            try body.edgeKey { !$0.isEmpty && $0.allSatisfy { abs($0.y - y) < 1e-7 && abs($0.z - z) < 1e-7 } }
        }
        let (stock, _) = try await makeStock(in: history, thickness: 10)
        let (bevel, first) = try await addBody(.chamfer(1), inputs: [.target(stock.version), .edge(stock.version, try edge(in: stock, y: 0, z: 10))], to: history)
        let upper = try edge(in: bevel, y: 1, z: 10), lower = try edge(in: bevel, y: 0, z: 9)
        let retained = try edge(in: bevel, y: 0, z: 0)
        XCTAssertNotEqual(upper, lower)
        let (finished, second) = try await addBody(.chamfer(0.2), inputs: [.target(bevel.version), .edge(bevel.version, upper)], to: history)
        let removed = 60 * 0.2 * 0.2 * sin(Double.pi / 4) / 2
        XCTAssertEqual(bevel.scene.properties.volume - finished.scene.properties.volume, removed, accuracy: 1e-8)
        try await edit(history, editing: first.id, checkDownstream: true) { $0.manifest.features[2].parameters = .chamfer(2) }
        XCTAssertEqual(history.current.states[second.id], .valid)
        let enlarged = try XCTUnwrap(history.current.versions[bevel.version])
        XCTAssertEqual(try edge(in: enlarged, y: 2, z: 10), upper)
        XCTAssertEqual(try edge(in: enlarged, y: 0, z: 8), lower)
        XCTAssertEqual(try edge(in: enlarged, y: 0, z: 0), retained)
        let editedFinish = try firstBody(in: history)
        XCTAssertEqual(enlarged.scene.properties.volume - editedFinish.scene.properties.volume, removed, accuracy: 1e-8)
        XCTAssertEqual(editedFinish.version, finished.version)
        let replay = try await roundTrip(history, named: "Chained Chamfers.maccad")
        XCTAssertEqual(replay.states[second.id], .valid)
        XCTAssertEqual(replay.package.manifest.features.last?.inputs.last, .edge(bevel.version, upper))
        let reopened = try firstBody(in: replay)
        XCTAssertEqual(reopened.version, editedFinish.version)
        XCTAssertEqual(reopened.scene.properties.volume, editedFinish.scene.properties.volume, accuracy: 1e-8)
    }

    func testEdgeFinishesRejectIntersectingCavityShells() async throws {
        let frame = SketchFrame(.xy)
        let stockBodies = try await geometry.extrude(try .rectangle(.zero, Point2(10, 10)), frame: frame, distance: 10)
        let stock = try XCTUnwrap(stockBodies.first?.solid), center = 0.8, radius = 0.3, depth = 4.0
        let tools = try await geometry.extrude(try .circle(center: Point2(center, center), radius: radius, positioned: true),
                                               frame: frame, start: 3, distance: depth)
        let tool = try XCTUnwrap(tools.first?.solid), hollow = try await geometry.cut(stock, with: [tool])
        let cavityVolume = .pi * radius * radius * depth
        func cornerEdge(_ solid: Solid) async throws -> String {
            try await geometry.mesh(for: solid).edgeKey { $0.count == 2 && $0.allSatisfy { hypot($0.x, $0.y) < 1e-9 } }
        }
        let hollowEdge = try await cornerEdge(hollow), stockEdge = try await cornerEdge(stock)
        for chamfer in [false, true] {
            let tangent = chamfer ? 2 * center - sqrt(2) * radius : (sqrt(2) * center - radius) / (sqrt(2) - 1)
            let factor = chamfer ? 0.5 : 1 - .pi / 4, clearance = tangent - 0.01
            let separated = try await geometry.fillet(hollow, edges: [hollowEdge], radius: clearance, chamfer: chamfer)
            let protected = try await geometry.properties(of: separated)
            XCTAssertEqual(protected.volume, 1_000 - cavityVolume - 10 * clearance * clearance * factor, accuracy: 1e-8)
            let crossing = tangent + 0.1
            for amount in [tangent, crossing] {
                try await expectGeometryFailure("The finish cannot leave an enclosed cavity touching or crossing the exterior.") {
                    _ = try await geometry.fillet(hollow, edges: [hollowEdge], radius: amount, chamfer: chamfer)
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .invalidShape); XCTAssertEqual(failure.fields, [.amount])
                    XCTAssertTrue(failure.message.contains("cavity"), failure.message)
                }
            }
            let finishedStock = try await geometry.fillet(stock, edges: [stockEdge], radius: crossing, chamfer: chamfer)
            let opened = try await geometry.cut(finishedStock, with: [tool])
            let openVolume = try await geometry.properties(of: opened).volume
            let finishVolume = 1_000 - 10 * crossing * crossing * factor
            XCTAssertGreaterThan(openVolume, finishVolume - cavityVolume); XCTAssertLessThan(openVolume, finishVolume)
            let clearsCavity = try await geometry.fillet(hollow, edges: [hollowEdge], radius: 6, chamfer: chamfer)
            let finalVolume = try await geometry.properties(of: clearsCavity).volume
            XCTAssertEqual(finalVolume, 1_000 - 360 * factor, accuracy: 1e-8)
        }
    }

    func testFilletAndChamferRequireEveryTangentEdgeInTheContour() async throws {
        let corners = [Point2(0, 0), Point2(20, 0), Point2(40, 0), Point2(60, 0), Point2(60, 40), Point2(30, 40), Point2(0, 40)]
        let bodies = try await geometry.extrude(.polygon(corners), frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid), before = try await geometry.properties(of: stock)
        let mesh = try await geometry.mesh(for: stock), original = try await geometry.encodeBRep(stock)
        func topEdges(atY y: Double) -> [String] { mesh.edgeKeys { $0.allSatisfy { abs($0.y - y) < 1e-7 && abs($0.z - 10) < 1e-7 } } }
        let chain = topEdges(atY: 0), opposite = topEdges(atY: 40)
        XCTAssertEqual(chain.count, 3); XCTAssertEqual(opposite.count, 2)
        let first = try XCTUnwrap(chain.first), oppositeSeed = try XCTUnwrap(opposite.first)
        let independent = try mesh.edgeKey { $0.allSatisfy { abs($0.x) < 1e-7 && abs($0.z - 10) < 1e-7 } }
        for chamfer in [false, true] {
            try await expectGeometryFailure("Finishing an incomplete tangent contour should fail.") {
                _ = try await geometry.fillet(stock, edges: [independent, first, oppositeSeed], radius: 1, chamfer: chamfer)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.edges])
                XCTAssertEqual(failure.inputIndex, 1)
                XCTAssertEqual(failure.message, "Select all tangent edges in this contour.")
                XCTAssertEqual(Set(failure.missingTangentEdges), Set(chain.dropFirst() + opposite.dropFirst()))
            }
            let afterRejection = try await geometry.encodeBRep(stock)
            XCTAssertEqual(afterRejection, original)
            let expectedRemoval = chamfer ? 30.0 : 60 * (1 - .pi / 4)
            for keys in [chain, opposite] {
                let finished = try await geometry.fillet(stock, edges: keys, radius: 1, chamfer: chamfer)
                let after = try await geometry.properties(of: finished)
                XCTAssertEqual(after.solidCount, 1)
                XCTAssertEqual(before.volume - after.volume, expectedRemoval, accuracy: 1e-8)
            }
        }
    }

    @MainActor func testLegacyTangentFinishKeepsItsOriginalSelectionRuleUntilReselected() async throws {
        let history = makeHistory(), corners = [Point2(0, 0), Point2(30, 0), Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let sketch = Feature.sketch(.polygon(corners)), extrusion = Feature.extrude(sketch.id, distance: 10)
        let duplicate = Feature.extrude(sketch.id, distance: 10)
        try await edit(history) { $0.manifest.features = [sketch, extrusion, duplicate] }
        let stock = try firstBody(in: history), other = try XCTUnwrap(history.current.bodies.last)
        func topEdges(atY y: Double) -> [String] { stock.edgeKeys { $0.allSatisfy { abs($0.y - y) < 1e-7 && abs($0.z - 10) < 1e-7 } } }
        let chain = topEdges(atY: 0)
        XCTAssertEqual(chain.count, 2)
        let first = try XCTUnwrap(chain.first), second = try XCTUnwrap(chain.last)
        let opposite = try XCTUnwrap(topEdges(atY: 40).first), folder = try temporaryFolder()
        for chamfer in [false, true] {
            let finish = Feature(chamfer ? .chamfer(1) : .fillet(1),
                                 inputs: [.target(stock.version), .edge(stock.version, first), .edge(stock.version, opposite)],
                                 outputs: [FeatureOutput(stock.id, .update, "target/\(stock.id)")])
            var legacy = history.current.package
            legacy.manifest.features.append(finish)
            let encoded = try JSONEncoder().encode(legacy.manifest)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            var features = try XCTUnwrap(json["features"] as? [[String: Any]])
            let index = features.count - 1
            var parameters = try XCTUnwrap(features[index]["parameters"] as? [String: Any])
            XCTAssertEqual(parameters.removeValue(forKey: "explicitTangentEdges") as? Bool, true)
            features[index]["parameters"] = parameters
            json["features"] = features
            legacy.manifest = try JSONDecoder().decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: json))
            let file = folder.appendingPathComponent("\(finish.name).maccad")
            try await NativePackage.save(legacy, to: file)
            let document = try await openDocument(at: file, recoveryRoot: folder, assertNoError: false)
            XCTAssertEqual(document.part.states[finish.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, false)
            let originalRemoval = 120 * (chamfer ? 0.5 : 1 - .pi / 4), version = BodyVersion(stock.id, finish.id)
            let original = try XCTUnwrap(document.part.versions[version])
            XCTAssertEqual(stock.scene.properties.volume - original.scene.properties.volume, originalRemoval, accuracy: 1e-8)
            await document.editFeatureAndApply(finish.id) {
                $0.amount = Dimensions.format(1.5, unit: document.unit)
                $0.edges.reverse()
            }
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, false)
            let edited = try XCTUnwrap(document.part.versions[version])
            XCTAssertEqual(stock.scene.properties.volume - edited.scene.properties.volume, originalRemoval * 2.25, accuracy: 1e-8)
            await document.saveAndAssert(to: file)
            let onDisk = try await NativePackage.open(file)
            XCTAssertEqual(onDisk.manifest.features.last, document.part.package.manifest.features.last)
            let reopened = try await history.prepareOpen(onDisk)
            XCTAssertEqual(reopened.states[finish.id], .valid)
            let restored = try XCTUnwrap(reopened.versions[version])
            XCTAssertEqual(restored.scene.properties.volume, edited.scene.properties.volume, accuracy: 1e-8)
            await document.editFeatureAndPreview(finish.id) { $0.edges = [second, opposite] }
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertEqual(document.inputIssue?.message, "Select all tangent edges in this contour.")
            document.setCommandBody(other.version, for: .target)
            await document.previewCommand { $0.edges = [first, opposite] }
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertEqual(document.inputIssue?.message, "Select all tangent edges in this contour.")
            document.setCommandBody(stock.version, for: .target)
            document.addMissingTangentEdges()
            XCTAssertEqual(document.command?.edges, [first, opposite])
            await document.previewCommand { $0.edges = [second, opposite] }
            XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.command?.edges, [second, opposite])
            XCTAssertEqual(document.inputIssue?.missingTangentEdges, [first])
            XCTAssertEqual(document.missingTangentEdgeCount, 1)
            let revision = document.part.package.manifest.revision
            document.addMissingTangentEdges()
            await document.waitUntilIdle()
            XCTAssertEqual(document.command?.edges, [second, opposite, first])
            XCTAssertEqual(document.part.package.manifest.revision, revision)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "")
            document.applyPreview()
            XCTAssertEqual(document.part.states[finish.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, true)
            XCTAssertEqual(document.part.package.manifest.features.last?.inputs, [.target(stock.version), .edge(stock.version, second),
                            .edge(stock.version, opposite), .edge(stock.version, first)])
            document.cancelOperations()
        }
    }

    @MainActor func testInternalTangencyCanReverseDrivenContainmentAndRejectIncompatibleEdits() async throws {
        let solver = SketchSolver(), first = SketchEntity(.circle(center: .zero, radius: 10), construction: true)
        let second = SketchEntity(.circle(center: Point2(6, 0), radius: 4))
        let gauge = SketchEntity(.circle(center: Point2(20, 0), radius: 4), construction: true)
        let firstRef = SketchRef(first.id, .entity), secondRef = SketchRef(second.id, .entity)
        let gaugeRef = SketchRef(gauge.id, .entity), center = SketchRef(second.id, .center)
        let radius = SketchConstraint(.radius, [firstRef], .scalar(10))
        let draft = SketchDraft(entities: [first, second, gauge], constraints: [radius,
            SketchConstraint(.fixPoint, [SketchRef(first.id, .center)], .point(.zero)),
            SketchConstraint(.radius, [gaugeRef], .scalar(4)),
            SketchConstraint(.equalRadius, [secondRef, gaugeRef]), SketchConstraint(.tangentInside, [firstRef, secondRef])
        ])
        let initial = try solver.solve(draft)
        XCTAssertTrue(initial.status.accepted)
        var sameContainment = initial.sketch
        sameContainment.constraints[0].value = .scalar(8)
        let compatible = try solver.solve(sameContainment)
        XCTAssertTrue(compatible.status.accepted)
        XCTAssertEqual(try XCTUnwrap(compatible.sketch.point(center)).x, 4, accuracy: 1e-5)
        let document = try makeDocument(), session = document.showSketch(draft: compatible.sketch, solved: compatible)
        var reversed = radius
        reversed.value = .scalar(3)
        document.replaceSketchConstraint(radius.id, with: reversed, scrubbing: false)
        try await waitUntil { document.sketch?.draft.constraints[0].value == .scalar(3) || document.rejectedSketchEdit != nil }
        XCTAssertNil(document.error)
        let flipped = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(flipped.constraints[0].value, .scalar(3))
        let flippedCenter = try XCTUnwrap(flipped.point(center))
        assertXY(flippedCenter, 1, 0, accuracy: 1e-5)
        var equal = radius
        equal.value = .scalar(4)
        document.replaceSketchConstraint(radius.id, with: equal, scrubbing: false)
        try await waitUntil { document.rejectedSketchEdit != nil }
        XCTAssertEqual(document.sketch?.draft, flipped)
        XCTAssertEqual(document.rejectedSketchEdit?.constraints, [radius.id])
        XCTAssertEqual(document.error, "Internal tangency requires different radii.")
        document.clearRejectedSketchEdit(for: radius.id)
        let incompatible = SketchConstraint(.fixPoint, [center], .point(Point2(6, 0)))
        document.editSketch { $0.constraints.append(incompatible) }
        try await waitUntil { document.rejectedSketchEdit?.constraints.contains(incompatible.id) == true }
        XCTAssertEqual(document.sketch?.draft, flipped)
        XCTAssertEqual(document.rejectedSketchEdit?.constraints, [incompatible.id]); XCTAssertFalse(document.dirty)
        await document.finishSketchAndWait()
        let finished = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch)
        let solids = try await geometry.extrude(finished, frame: SketchFrame(.xy), distance: 2)
        let solid = try XCTUnwrap(solids.first?.solid)
        XCTAssertEqual(solids.count, 1)
        let properties = try await geometry.properties(of: solid)
        XCTAssertEqual(properties.volume, 32 * .pi, accuracy: 1e-6)
        document.cancelOperations()
    }

    func testMagnifiedSectionKeepsPinProfileWithinHalfAPixel() async throws {
        let service = geometry, sketch = try SketchDraft.circle(center: .zero, radius: 2, positioned: true)
        let pins = try await service.extrude(sketch, frame: SketchFrame(.xy), distance: 4)
        let pin = try XCTUnwrap(pins.first?.solid), origin = SIMD3<Double>(0, 0, 2), normal = SIMD3<Double>(0, 0, 1)
        let normalCut = try await service.section(of: pin, origin: origin, normal: normal), width = 0.75
        let zoomed = try await service.section(of: pin, origin: origin, normal: normal, displayDeflection: width / 2048)
        let detail = try XCTUnwrap(zoomed)
        XCTAssertEqual(detail.area, try XCTUnwrap(normalCut).area, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(detail.perimeter), try XCTUnwrap(normalCut?.perimeter), accuracy: 1e-10)
        XCTAssertFalse(detail.mesh.edges.isEmpty)
        var error = 0.0
        for edge in detail.mesh.edges {
            detail.mesh.forEachDisplaySegment(of: edge) { a, b in
                let midpoint = detail.mesh.worldPoint((a + b) / 2)
                error = max(error, abs(2 - hypot(midpoint.x, midpoint.y)))
            }
        }
        XCTAssertLessThan(error * 764 / width, 0.5)
    }

    func testBRepSectionMeasuresMaterialAndLeavesTheBoreOpen() async throws {
        var sketch = try SketchDraft.rectangle(.zero, Point2(60, 40))
        try sketch.positionedCircle(center: Point2(15, 12), radius: 5)
        let stock = try await geometry.extrude(sketch, frame: SketchFrame(.xy), distance: 8)
        let solid = try XCTUnwrap(stock.first?.solid)
        let slice = try await geometry.section(of: solid, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        let section = try XCTUnwrap(slice)
        XCTAssertEqual(section.area, 2_400 - 25 * .pi, accuracy: 1e-6)
        let moments = try XCTUnwrap(section.moments), removedArea = 25 * Double.pi
        let reducedArea = 2400 * removedArea / section.area, ix = 320_000 - 625 * Double.pi / 4 - reducedArea * 64
        let iy = 720_000 - 625 * Double.pi / 4 - reducedArea * 225, gap = hypot(ix - iy, 2 * reducedArea * 120)
        XCTAssertEqual(moments.polar, ix + iy, accuracy: 1e-5)
        XCTAssertEqual(moments.minimum, (ix + iy - gap) / 2, accuracy: 1e-5)
        XCTAssertEqual(moments.maximum, (ix + iy + gap) / 2, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(section.perimeter), 200 + 10 * .pi, accuracy: 1e-8)
        let expected = (SIMD3<Double>(30, 20, 4) * 2400 - SIMD3<Double>(15, 12, 4) * (25 * .pi)) / section.area
        XCTAssertLessThan(simd_distance(section.centroid, expected), 1e-8)
        XCTAssertFalse(section.mesh.indices.isEmpty)
        let points = section.mesh.vertices.map { section.mesh.worldPoint($0.position) }
        XCTAssertTrue(points.allSatisfy { abs($0.z - 4) < 1e-5 })
        XCTAssertTrue(points.allSatisfy { hypot($0.x - 15, $0.y - 12) >= 4.999 })
        XCTAssertTrue(section.mesh.faceReferences.isEmpty)
        let miss = try await geometry.section(of: solid, origin: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
        XCTAssertNil(miss)
    }

    func testRectangularPocketWitnessUsesNativeFloorEdgesEntryAndOcclusion() async throws {
        let service = geometry, stock = try await service.box(width: 40, depth: 30, height: 12)
        let profile = try SketchDraft.rectangle(Point2(9, 8), Point2(22, 18))
        let cutter = try await service.extrude(profile, frame: SketchFrame(.xy), start: 7, distance: 8)
        let open = try await service.cut(stock, with: cutter.map(\.solid))
        let corners: [Point2] = [Point2(22, 18), Point2(22, 8), Point2(9, 8), Point2(9, 18)]
        let floor = corners.map { SIMD3($0.x, $0.y, 7.0) }
        let entry = floor.map { $0 + SIMD3(0, 0, 5) }
        func inspect(_ solid: Solid) async throws -> GeometryService.RectangularPocketWitness? {
            try await service.rectangularPocketWitness(of: solid, entryCorners: entry, floorCorners: floor)
        }
        let original = try await inspect(open), witness = try XCTUnwrap(original)
        XCTAssertTrue(witness.hasIntactEntry)
        assertDistance(witness.entryCenter, SIMD3(15.5, 13, 12), accuracy: 1e-8)
        assertDistance(witness.floorCenter, SIMD3(15.5, 13, 7), accuracy: 1e-8)
        XCTAssertEqual(witness.floorEdges.count, 4)
        for (index, edge) in witness.floorEdges.enumerated() {
            assertDistance(edge.start, floor[index], accuracy: 1e-8)
            assertDistance(edge.end, floor[(index + 1) % floor.count], accuracy: 1e-8)
            XCTAssertTrue(edge.isVisibleEndOn, "Expected the exact floor side at index \(index).")
        }
        let blank = try await inspect(stock)
        XCTAssertNil(blank)

        func drill(_ solid: Solid, from center: SIMD3<Double>) async throws -> Solid {
            let frame = SketchFrame(origin: center, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let parameters = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .blind(2))
            let tool = try await service.holeTool(parameters, frame: frame, length: 2, id: CADID())
            return try await service.cut(solid, with: [tool])
        }
        let notched = try await inspect(drill(open, from: SIMD3(9, 13, 12))), notchedFloor = try XCTUnwrap(notched)
        XCTAssertFalse(notchedFloor.hasIntactEntry, "The original mouth wire now crosses the shallow Hole.")
        XCTAssertTrue(notchedFloor.floorEdges.allSatisfy(\.isVisibleEndOn))
        let damaged = try await inspect(drill(open, from: SIMD3(15.5, 13, 7)))
        XCTAssertNil(damaged, "A floor with a second inner wire is not the finite rectangular floor.")

        let plate = try await service.box(width: 40, depth: 30, height: 2)
        let lid = try await service.transform(plate, by: .init(translation: SIMD3(0, 0, 11)))
        let covered = try await service.cut(open, with: [lid], joining: true), evidence = try await inspect(covered)
        let hidden = try XCTUnwrap(evidence)
        XCTAssertFalse(hidden.hasIntactEntry)
        XCTAssertTrue(hidden.floorEdges.allSatisfy { !$0.isVisibleEndOn })

        let rotation = simd_quatd(angle: 0.37, axis: SIMD3(0, 0, 1)), offset = SIMD3(90_000.0, -90_000, 200)
        let moved = try await service.transform(open, by: .init(rotation: SIMD3(0, 0, 0.37), translation: offset))
        let movedEntry = entry.reversed().map { rotation.act($0) + offset }
        let movedFloor = floor.reversed().map { rotation.act($0) + offset }
        let movedWitness = try await service.rectangularPocketWitness(of: moved, entryCorners: movedEntry, floorCorners: movedFloor)
        let movedSide = try XCTUnwrap(movedWitness?.floorEdges.first)
        XCTAssertTrue(movedWitness?.hasIntactEntry == true); XCTAssertTrue(movedSide.isVisibleEndOn)
        assertDistance(movedSide.start, movedFloor[0], accuracy: 1e-7)
        assertDistance(movedSide.end, movedFloor[1], accuracy: 1e-7)
    }

    func testSectionDistinguishesCounterboreStepsCloserThanBooleanTolerance() async throws {
        let service = geometry, stock = try await service.box(width: 60, depth: 40, height: 8)
        let frame = SketchFrame(origin: SIMD3(15, 20, 8), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                      entrance: .counterbore(diameter: 8, depth: 2), pattern: grid)
        let tool = try await service.holeTool(hole, frame: frame, length: 9, id: CADID())
        let cut = try await service.cut(stock, with: [tool], pattern: grid, frame: frame), rise = 92_000.0
        let moved = try await service.transform(cut, by: .init(rotation: SIMD3(0, 0, 0.37), translation: SIMD3(90_000, 91_000, rise)))
        let step = try temporaryFolder().appendingPathComponent("Stepped Plate.step")
        try await service.writeSTEP(moved, to: step)
        let imported = try await service.importSTEP(step)
        XCTAssertTrue(imported.skipped.isEmpty)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        let reopened = try await service.decodeBRep(payload, requiringSingleSolid: true)
        let shaftArea = 2_400 - 8 * Double.pi, seatArea = 2_400 - 32 * Double.pi, epsilon = 1e-8
        for (body, base) in [(cut, 0.0), (moved, rise), (reopened, rise)] {
            let before = try await service.encodeBRep(body), bounds = try await service.properties(of: body)
            XCTAssertEqual(bounds.maximum.z, base + 8, accuracy: 1e-10)
            for direction in [1.0, -1.0] {
                let normal = SIMD3(0, 0, direction)
                for (height, expected) in [(6 - epsilon, shaftArea), (6 + epsilon, seatArea), (8 - epsilon, seatArea)] {
                    let offset = base + height
                    let slice = try await service.section(of: body, origin: SIMD3(0, 0, offset), normal: normal)
                    let section = try XCTUnwrap(slice)
                    XCTAssertEqual(section.area, expected, accuracy: 1e-6)
                    XCTAssertFalse(section.mesh.indices.isEmpty); XCTAssertTrue(section.mesh.faceReferences.isEmpty)
                    for vertex in section.mesh.vertices {
                        XCTAssertEqual(section.mesh.worldPoint(vertex.position).z, offset, accuracy: 1e-11)
                    }
                }
                let outside = try await service.section(of: body, origin: SIMD3(0, 0, base + 8 + epsilon), normal: normal)
                XCTAssertNil(outside)
            }
            let after = try await service.encodeBRep(body)
            XCTAssertEqual(after, before)
        }
    }

    func testAnalyticSectionsDistinguishCloseBoundariesWithoutMovingThePlane() async throws {
        let service = geometry, box = try await service.box(width: 60, depth: 40, height: 8)
        let zNormal = SIMD3<Double>(0, 0, 1)
        for height in [-1e-8, 8 + 1e-8] {
            let outside = try await service.section(of: box, origin: SIMD3(0, 0, height), normal: zNormal)
            XCTAssertNil(outside)
        }
        for height in [0, 1e-8, 8 - 1e-8, 8] {
            let cut = try await service.section(of: box, origin: SIMD3(0, 0, height), normal: zNormal)
            let section = try XCTUnwrap(cut)
            XCTAssertEqual(section.area, 2_400, accuracy: 1e-8)
            XCTAssertTrue(section.mesh.vertices.allSatisfy { abs(section.mesh.worldPoint($0.position).z - height) < 1e-12 })
        }
        let axis = SketchEntity(.line(.zero, Point2(0, 8)), construction: true)
        var radialProfile = try SketchDraft.rectangle(.zero, Point2(5, 8))
        radialProfile.entities.append(axis)
        let solids = try await service.revolve(radialProfile, frame: SketchFrame(.xz), axis: axis.id, angle: 2 * .pi)
        let cylinder = try XCTUnwrap(solids.first?.solid)
        let moved = try await service.transform(cylinder, by: .init(rotation: SIMD3(0, 0, 0.37),
                                                                    translation: SIMD3(90_000, 91_000, 92_000)))
        let xNormal = SIMD3<Double>(1, 0, 0)
        for (body, centerX) in [(cylinder, 0.0), (moved, 90_000)] {
            let original = try await service.encodeBRep(body)
            let offset = centerX + 4.9999999, distance = offset - centerX
            let cut = try await service.section(of: body, origin: SIMD3(offset, 0, 0), normal: xNormal)
            let section = try XCTUnwrap(cut)
            XCTAssertEqual(section.area, 16 * sqrt((5 - distance) * (5 + distance)), accuracy: 1e-8)
            XCTAssertFalse(section.mesh.indices.isEmpty)
            XCTAssertTrue(section.mesh.vertices.allSatisfy { abs(section.mesh.worldPoint($0.position).x - offset) < 1e-10 })
            for planeX in [centerX + 5, centerX + 5.00000001] {
                let contact = try await service.section(of: body, origin: SIMD3(planeX, 0, 0), normal: xNormal)
                XCTAssertNil(contact)
            }
            let afterSection = try await service.encodeBRep(body)
            XCTAssertEqual(afterSection, original)
        }
    }

    func testParallelTubeSectionRetainsNearTangentStockAndTheOpenBore() async throws {
        let service = geometry, axis = SketchEntity(.line(.zero, Point2(0, 8)), construction: true)
        var profile = try SketchDraft.rectangle(Point2(3, 0), Point2(5, 8))
        profile.entities.append(axis)
        let solids = try await service.revolve(profile, frame: SketchFrame(.xz), axis: axis.id, angle: 2 * .pi)
        let tube = try XCTUnwrap(solids.first?.solid), shift = SIMD3<Double>(80_000, 30_000, 20_000), roll = 0.35
        let moved = try await service.transform(tube, by: .init(rotation: SIMD3(roll, 0, 0), translation: shift))
        let cuts: [Double] = [0, 3 - 1e-7, 3, 3 + 1e-7, 5 - 1e-7, 5 - 5e-8], unitX = SIMD3<Double>(1, 0, 0)
        for (body, center, angle) in [(tube, .zero, 0.0), (moved, shift, roll)] {
            let before = try await service.encodeBRep(body), transverse = SIMD3(0, cos(angle), sin(angle))
            for sign in [-1.0, 1.0] {
                let normal = sign * unitX
                for cut in cuts {
                    let x = center.x + sign * cut, distance = abs(x - center.x)
                    let width = { (r: Double) in sqrt(max(0, (r - distance) * (r + distance))) }
                    let inner = width(3), pieces = inner > 0 ? 2 : 1, expected = 16 * (width(5) - inner)
                    let slice = try await service.section(of: body, origin: SIMD3(x, 0, 0), normal: normal)
                    let section = try XCTUnwrap(slice), mesh = section.mesh
                    XCTAssertEqual(section.area, expected, accuracy: 1e-11)
                    let ij = try XCTUnwrap(section.moments)
                    let along = expected * (width(5) * width(5) + width(5) * inner + inner * inner) / 3
                    let across = expected * 64 / 12
                    XCTAssertEqual(ij.maximum, max(along, across), accuracy: 1e-8)
                    XCTAssertEqual(ij.minimum, min(along, across), accuracy: 1e-8)
                    let boundary = 16 * Double(pieces) + 4 * (width(5) - inner)
                    XCTAssertEqual(try XCTUnwrap(section.perimeter), boundary, accuracy: 1e-10)
                    let mid = SIMD3(x, center.y - 4 * sin(angle), center.z + 4 * cos(angle))
                    XCTAssertLessThan(simd_distance(section.centroid, mid), 1e-9)
                    XCTAssertEqual(mesh.planarFaceKeys.count, pieces); XCTAssertEqual(mesh.indices.count, 6 * pieces)
                    XCTAssertEqual(mesh.edges.count, 4 * pieces); XCTAssertEqual(mesh.edgePoints.count, 8 * pieces)
                    XCTAssertTrue(mesh.faceReferences.isEmpty); XCTAssertTrue(mesh.edgeReferences.isEmpty)
                    for point in mesh.vertices.map(\.position) + mesh.edgePoints { XCTAssertEqual(mesh.worldPoint(point).x, x) }
                    var triangleArea = 0.0
                    for first in stride(from: 0, to: mesh.indices.count, by: 3) {
                        let points = mesh.indices[first..<(first + 3)].map { mesh.vertices[Int($0)].position }
                        let triangle = simd_dot(simd_cross(points[1] - points[0], points[2] - points[0]), normal) / 2
                        XCTAssertGreaterThan(triangle, 0)
                        triangleArea += triangle
                        if inner > 0 {
                            let positions = points.map { simd_dot(mesh.worldPoint($0) - center, transverse) }
                            XCTAssertTrue(positions.allSatisfy { $0 >= inner - 1e-10 }
                                || positions.allSatisfy { $0 <= -inner + 1e-10 })
                        }
                    }
                    XCTAssertEqual(triangleArea, expected, accuracy: 1e-11)
                }
                for cut in [5.0, 5 + 1e-7] {
                    let tangent = try await service.section(of: body, origin: SIMD3(center.x + sign * cut, 0, 0), normal: normal)
                    XCTAssertNil(tangent)
                }
            }
            let after = try await service.encodeBRep(body)
            XCTAssertEqual(after, before)
        }
        let transverseCut = try await service.section(of: tube, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        let annulus = try XCTUnwrap(transverseCut)
        XCTAssertEqual(annulus.area, 16 * .pi, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(annulus.perimeter), 16 * .pi, accuracy: 1e-9)
        XCTAssertEqual(Set(annulus.mesh.circularEdges.map(\.radius)), [3, 5])
        let placed = try await service.transform(tube, by: .init(rotation: SIMD3(0, 0, 0.65), translation: shift))
        let step = try temporaryFolder().appendingPathComponent("Revolved Tube.step")
        try await service.writeSTEP(placed, to: step)
        let imported = try await service.importSTEP(step)
        XCTAssertTrue(imported.skipped.isEmpty)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        let reopened = try await service.decodeBRep(payload, requiringSingleSolid: true)
        let x = shift.x + 4.9999999, distance = x - shift.x
        let reopenedCut = try await service.section(of: reopened, origin: SIMD3(x, 0, 0), normal: unitX)
        let section = try XCTUnwrap(reopenedCut)
        XCTAssertEqual(section.area, 16 * sqrt((5 - distance) * (5 + distance)), accuracy: 1e-11)
        XCTAssertEqual(section.mesh.edges.count, 4)
    }

    func testSectionMomentsKeepPrincipalValuesOnRotatedAndObliqueCuts() async throws {
        let box = try await geometry.box(width: 20, depth: 10, height: 40), angle = 0.32
        let rotated = try await geometry.transform(box, by: .init(rotation: SIMD3(0, angle, 0.73)))
        let horizontal = try await geometry.section(of: rotated, origin: SIMD3(0, 0, 12), normal: SIMD3(0, 0, 1))
        let oblique = try await geometry.section(of: box, origin: SIMD3(0, 0, 12), normal: SIMD3(-sin(angle), 0, cos(angle)))
        let width = 20 / cos(angle), expected = [SIMD3(cos(0.73), sin(0.73), 0), SIMD3(cos(angle), 0, sin(angle))]
        for (cut, direction) in zip([horizontal, oblique], expected) {
            let moments = try XCTUnwrap(cut?.moments), axes = try XCTUnwrap(moments.principalAxes)
            XCTAssertEqual(abs(simd_dot(axes.minimum, direction)), 1, accuracy: 1e-9)
            XCTAssertEqual(simd_dot(axes.minimum, axes.maximum), 0, accuracy: 1e-9)
            let normal = simd_cross(moments.u, moments.v)
            XCTAssertEqual(simd_dot(axes.maximum, normal), 0, accuracy: 1e-9)
            XCTAssertEqual(simd_length(axes.maximum), 1, accuracy: 1e-9)
            XCTAssertEqual(moments.minimum, width * 1000 / 12, accuracy: 1e-5)
            XCTAssertEqual(moments.maximum, 10 * width * width * width / 12, accuracy: 1e-5)
        }
    }

    func testTiltedBoxSectionKeepsTinyEdgeAndCornerCaps() async throws {
        let service = geometry, box = try await service.box(width: 60, depth: 40, height: 8)
        let pitch = 0.15
        for translation in [SIMD3<Double>.zero, SIMD3(90_000, 90_000, 90_000)] {
            for roll in [0.0, 0.21] {
                let solid = try await service.transform(box, by: .init(rotation: SIMD3(roll, pitch, 0.37), translation: translation))
                let original = try await service.encodeBRep(solid), bounds = try await service.properties(of: solid)
                let top = bounds.maximum.z, vertexCount = roll == 0 ? 4 : 3
                for sign in [-1.0, 1.0] {
                    let normal = SIMD3(0, 0, sign)
                    for depth in [1e-7, 1e-8] {
                        let offset = top - depth, delta = top - offset
                        let expected: Double
                        if roll == 0 {
                            // At the high edge the cap is a 40 mm strip.
                            expected = 40 * delta / (sin(pitch) * cos(pitch))
                        } else {
                            // At the high corner, dV/dz of the clipped tetrahedron gives the cap area.
                            expected = delta * delta / (2 * sin(pitch) * cos(pitch) * sin(roll) * cos(pitch) * cos(roll))
                        }
                        let clipped = try await service.section(of: solid, origin: SIMD3(0, 0, offset), normal: normal)
                        let section = try XCTUnwrap(clipped), mesh = section.mesh
                        XCTAssertEqual(section.area, expected, accuracy: expected * 1e-7)
                        if roll == 0 { XCTAssertEqual(try XCTUnwrap(section.perimeter), 80 + expected / 20, accuracy: 1e-8) }
                        let vertices = mesh.vertices.map { mesh.worldPoint($0.position) }
                        // These sections are triangles or rectangles, so vertex means give independent centroids.
                        let mean = vertices.reduce(SIMD3<Double>.zero, +) / Double(vertexCount)
                        XCTAssertLessThan(simd_distance(section.centroid, mean), 2e-6)
                        XCTAssertEqual(mesh.vertices.count, vertexCount)
                        XCTAssertEqual(mesh.indices.count, 3 * (vertexCount - 2))
                        XCTAssertEqual(mesh.edges.count, vertexCount)
                        XCTAssertEqual(mesh.edgePoints.count, 2 * vertexCount)
                        XCTAssertTrue(mesh.faceReferences.isEmpty)
                        for p in mesh.vertices.map(\.position) + mesh.edgePoints { XCTAssertEqual(mesh.worldPoint(p).z, offset) }
                        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                            let a = mesh.vertices[Int(mesh.indices[i])].position
                            let b = mesh.vertices[Int(mesh.indices[i + 1])].position
                            let c = mesh.vertices[Int(mesh.indices[i + 2])].position
                            XCTAssertGreaterThan(simd_dot(simd_cross(b - a, c - a), normal), 0)
                        }
                    }
                    for offset in [top, top + 1e-8] {
                        let contact = try await service.section(of: solid, origin: SIMD3(0, 0, offset), normal: normal)
                        XCTAssertNil(contact)
                    }
                }
                let after = try await service.encodeBRep(solid)
                XCTAssertEqual(after, original)
            }
        }
    }

    func testAnalyticSphereSectionKeepsBothNearPoleCapsAndLeavesVoidsOpen() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        func sphere(radius: Double) async throws -> Solid {
            let a = Point2(0, -radius), b = Point2(0, radius), axis = SketchEntity(.line(a, b), construction: true)
            let arc = SketchEntity(.arc(center: .zero, radius: radius, startAngle: -.pi / 2, sweep: .pi))
            let profile = SketchDraft(entities: [axis, arc, SketchEntity(.line(b, a))])
            let result = try await service.revolve(profile, frame: frame, axis: axis.id, angle: 2 * .pi)
            return try XCTUnwrap(result.first?.solid)
        }
        let radius = 25.0, full = try await sphere(radius: radius)
        let shift = SIMD3<Double>(90_000, 91_000, 92_000)
        let remote = try await service.transform(full, by: .init(rotation: SIMD3(0.52, 0.63, 0.73), translation: shift))
        for (body, centerZ) in [(full, 0.0), (remote, shift.z)] {
            let before = try await service.encodeBRep(body)
            for sign in [-1.0, 1.0] {
                let normal = SIMD3(0, 0, sign)
                for inset in [2e-7, 1e-7, 5e-8, 1e-8] {
                    let offset = centerZ + sign * (radius - inset), distance = abs(offset - centerZ)
                    let squareRadius = (radius - distance) * (radius + distance)
                    let slice = try await service.section(of: body, origin: SIMD3(0, 0, offset), normal: normal)
                    let section = try XCTUnwrap(slice)
                    XCTAssertEqual(section.area, .pi * squareRadius, accuracy: 1e-13)
                    let moments = try XCTUnwrap(section.moments)
                    XCTAssertEqual(moments.polar, .pi * squareRadius * squareRadius / 2, accuracy: 1e-18)
                    XCTAssertEqual(moments.minimum, moments.maximum, accuracy: 1e-18)
                    let mid = centerZ == 0 ? SIMD3(0, 0, offset) : SIMD3(shift.x, shift.y, offset)
                    XCTAssertLessThan(simd_distance(section.centroid, mid), 1e-9)
                    XCTAssertEqual(try XCTUnwrap(section.perimeter), 2 * .pi * sqrt(squareRadius), accuracy: 1e-11)
                    XCTAssertFalse(section.mesh.indices.isEmpty); XCTAssertEqual(section.mesh.edges.count, 1)
                    let rim = try XCTUnwrap(section.mesh.circularEdges.first)
                    XCTAssertEqual(rim.radius, sqrt(squareRadius), accuracy: 1e-12)
                    XCTAssertFalse(section.mesh.edgePoints.isEmpty)
                    XCTAssertEqual(section.mesh.edgePoints.first, section.mesh.edgePoints.last)
                    for p in section.mesh.vertices.map(\.position) + section.mesh.edgePoints {
                        XCTAssertEqual(section.mesh.worldPoint(p).z, offset)
                    }
                    XCTAssertTrue(section.mesh.faceReferences.isEmpty)
                }
                for distance in [radius, radius + 1e-8] {
                    let tangent = try await service.section(of: body, origin: SIMD3(0, 0, centerZ + sign * distance), normal: normal)
                    XCTAssertNil(tangent)
                }
            }
            let after = try await service.encodeBRep(body)
            XCTAssertEqual(after, before)
        }
        let interior = try await sphere(radius: 10), hollow = try await service.cut(full, with: [interior])
        let normal = SIMD3<Double>(0, 0, 1)
        let hollowSlice = try await service.section(of: hollow, origin: .zero, normal: normal)
        let annulus = try XCTUnwrap(hollowSlice)
        XCTAssertEqual(annulus.area, (25 * 25 - 10 * 10) * .pi, accuracy: 1e-8)
        XCTAssertEqual(Set(annulus.mesh.circularEdges.map(\.radius)), [10, 25])
        let box = try await service.box(width: 60, depth: 60, height: 30)
        let cutter = try await service.transform(box, by: .init(translation: SIMD3(-30, -30, -30)))
        let hemisphere = try await service.cut(full, with: [cutter])
        let below = try await service.section(of: hemisphere, origin: SIMD3(0, 0, -5), normal: normal)
        XCTAssertNil(below)
    }

    func testSplineSphereSectionKeepsAccurateAreaAndATinyCapAfterMoving() async throws {
        let service = geometry, fixture = fixtures.appendingPathComponent("Exchange/nurbs-unit-sphere.brep")
        let sphere = try await service.decodeBRep(Data(contentsOf: fixture), requiringSingleSolid: true)
        let offset = SIMD3<Double>(90_000, 91_000, 92_000)
        let moved = try await service.transform(sphere, by: .init(rotation: SIMD3(0.521, 0.634, 0.731), translation: offset))
        let normal = SIMD3<Double>(0, 0, 1)
        for (body, centerZ) in [(sphere, 0.0), (moved, offset.z)] {
            let original = try await service.encodeBRep(body)
            for (height, tolerance) in [(0.65, 5e-8), (0.999999, 5e-10)] {
                let origin = SIMD3(0, 0, centerZ + height)
                let surface = try await service.section(of: body, origin: origin, normal: normal)
                let section = try XCTUnwrap(surface)
                XCTAssertEqual(section.area, .pi * (1 - height * height), accuracy: tolerance)
                XCTAssertFalse(section.mesh.indices.isEmpty); XCTAssertTrue(section.mesh.faceReferences.isEmpty)
                XCTAssertTrue(section.mesh.vertices.allSatisfy { abs(section.mesh.worldPoint($0.position).z - origin.z) < 1e-8 })
            }
            let tangent = try await service.section(of: body, origin: SIMD3(0, 0, centerZ + 1), normal: normal)
            XCTAssertNil(tangent)
            let afterSection = try await service.encodeBRep(body)
            XCTAssertEqual(afterSection, original)
        }
    }

    @MainActor func testDisplayHoleRimsRespectAngularAndLinearDeflection() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(2.5, 2), thickness: 0.5)
        let (key, top) = try await stock.topFace(at: 0.5, geometry: geometry)
        let radius = 0.1
        let parameters = try HoleParameters(frame: top, center: Point2(1.25, 1), diameter: 2 * radius, depth: .throughAll)
        try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, key)], to: history)
        let drilled = try firstBody(in: history).scene.solid
        let distant = try await geometry.transform(drilled, by: .init(translation: SIMD3(94_000, -95_000, 57_000)))
        for solid in [drilled, distant] {
            for (linear, angular) in [(0.1, 0.25), (0.0001, 0.5)] {
                let mesh = try await geometry.mesh(for: solid, linear: linear, angular: angular)
                XCTAssertEqual(mesh.circularEdges.count, 2)
                for rim in mesh.circularEdges {
                    XCTAssertEqual(rim.radius, radius, accuracy: 1e-10)
                    let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
                    let points = mesh.edgePoints[edge.points]
                    assertDistance(try XCTUnwrap(points.first), try XCTUnwrap(points.last), accuracy: 1e-9)
                    XCTAssertGreaterThanOrEqual(points.count, Int(ceil(2 * .pi / angular)) + 1)
                    let maxSagitta = min(linear, radius * (1 - cos(angular / 2)))
                    for (a, b) in zip(points, points.dropFirst()) {
                        XCTAssertEqual(simd_distance(a, rim.center), radius, accuracy: 1e-9)
                        XCTAssertLessThanOrEqual(radius - simd_distance((a + b) / 2, rim.center), maxSagitta + 1e-9)
                    }
                    let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
                    let (length, _) = try await geometry.measure(solid, key: key, kind: .length)
                    XCTAssertEqual(length, 2 * .pi * radius, accuracy: 1e-9)
                }
            }
        }
    }

    @MainActor func testCloseUpDisplayMeshReducesPackedRimSagAndKeepsPersistentFacePicks() async throws {
        let service = geometry, outerRadius = 32.0, boreRadius = 4.0, thickness = 8.0
        let profile = SketchDraft(entities: [
            SketchEntity(.circle(center: .zero, radius: outerRadius)), SketchEntity(.circle(center: .zero, radius: boreRadius))
        ])
        let results = try await service.extrude(profile, frame: SketchFrame(.xy), distance: thickness)
        XCTAssertEqual(results.count, 1)
        let solid = try XCTUnwrap(results.first?.solid), original = try await service.scene(for: solid)
        let closeUp = try await service.refinedDisplayMesh(for: solid, linear: 0.00625, angular: 0.075,
                                                          maximumTriangleCount: 50_000)
        let mesh = try XCTUnwrap(closeUp), coarseMesh = original.mesh
        XCTAssertGreaterThan(mesh.indices.count, coarseMesh.indices.count)
        XCTAssertEqual(mesh.faceReferences, coarseMesh.faceReferences)
        XCTAssertEqual(mesh.edgeReferences, coarseMesh.edgeReferences)
        XCTAssertEqual(mesh.vertexReferences, coarseMesh.vertexReferences)
        XCTAssertEqual(mesh.edges.map(\.key), coarseMesh.edges.map(\.key))
        XCTAssertEqual(mesh.edges.map(\.role), coarseMesh.edges.map(\.role))

        func topRim(in mesh: DisplayMesh, radius: Double) throws -> DisplayMesh.CircularEdge {
            try XCTUnwrap(mesh.circularEdges.first { rim in
                abs(rim.radius - radius) < 1e-8 && abs(mesh.worldPoint(rim.center).z - thickness) < 1e-8
            })
        }
        func largestChordError(in mesh: DisplayMesh, rim: DisplayMesh.CircularEdge) throws -> (sag: Double, midpoint: SIMD3<Double>) {
            let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
            XCTAssertGreaterThan(edge.displayIndices.count, 2)
            var maximum: (Double, SIMD3<Double>)?
            mesh.forEachDisplaySegment(of: edge) { a, b in
                let midpoint = (a + b) / 2, sag = rim.radius - simd_distance(midpoint, rim.center)
                if sag > (maximum?.0 ?? 0) { maximum = (sag, midpoint) }
            }
            return try XCTUnwrap(maximum)
        }

        let coarseOuter = try topRim(in: coarseMesh, radius: outerRadius)
        let coarseError = try largestChordError(in: coarseMesh, rim: coarseOuter)
        let refinedOuter = try topRim(in: mesh, radius: outerRadius)
        XCTAssertEqual(refinedOuter.key, coarseOuter.key)
        let refinedError = try largestChordError(in: mesh, rim: refinedOuter)
        XCTAssertLessThanOrEqual(refinedError.sag, 0.00625 + 1e-8)
        XCTAssertLessThan(refinedError.sag, coarseError.sag / 4)

        let coarseBore = try topRim(in: coarseMesh, radius: boreRadius)
        let refinedBore = try topRim(in: mesh, radius: boreRadius)
        XCTAssertEqual(refinedBore.key, coarseBore.key)
        let coarseBoreSag = try largestChordError(in: coarseMesh, rim: coarseBore).sag
        XCTAssertLessThan(try largestChordError(in: mesh, rim: refinedBore).sag, coarseBoreSag / 4)

        func unordered(_ a: UInt32, _ b: UInt32) -> SIMD2<UInt32> { SIMD2(min(a, b), max(a, b)) }
        var triangleSides: Set<SIMD2<UInt32>> = []
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.indices[i], b = mesh.indices[i + 1], c = mesh.indices[i + 2]
            triangleSides.formUnion([unordered(a, b), unordered(b, c), unordered(c, a)])
        }
        for edge in mesh.edges where edge.role != .seam {
            let outline = mesh.edgeDisplayIndices[edge.displayIndices]
            XCTAssertGreaterThanOrEqual(outline.count, 2)
            XCTAssertTrue(zip(outline, outline.dropFirst()).allSatisfy { pair in
                triangleSides.contains(unordered(pair.0, pair.1))
            },
                          "Refined rim \(edge.key) must follow the same chords as its surface triangles.")
        }

        // Probe actual stock between the coarse chord and the improved silhouette.
        let direction = simd_normalize(coarseError.midpoint - coarseOuter.center)
        let targetRadius = outerRadius - (coarseError.sag + refinedError.sag) / 2
        let target = coarseMesh.worldPoint(coarseOuter.center + direction * targetRadius)
        let size = CGSize(width: 640, height: 640)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: target - SIMD3(repeating: 1), maximum: target + SIMD3(repeating: 1))
        let centeredCursor = SIMD2<Float>(320, 320), version = BodyVersion(CADID(), CADID())
        func pick(_ scene: SolidScene, cursor: SIMD2<Float>) -> ViewportPick.Selection? {
            ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                       bodies: [EvaluatedBody(version: version, scene: scene)], kind: .face,
                                       split: 0.35, planarFacesOnly: true, persistentFacesOnly: true, radius: 0)
        }
        let refinedScene = original.replacingDisplayMesh(with: mesh)
        XCTAssertTrue(refinedScene.solid === solid)
        XCTAssertEqual(refinedScene.properties.volume, original.properties.volume)
        XCTAssertNil(pick(original, cursor: centeredCursor))
        guard case .solid(let hit)? = pick(refinedScene, cursor: centeredCursor) else {
            return XCTFail("Expected the top face under the refined silhouette.")
        }
        let insidePoint = target - direction * (2 * coarseError.sag)
        let insideCursor = camera.screenPoint(insidePoint, in: size)
        guard case .solid(let originalHit)? = pick(original, cursor: insideCursor) else {
            return XCTFail("Expected the same top face inside the default silhouette.")
        }
        XCTAssertEqual(hit.version, version); XCTAssertEqual(hit.key, originalHit.key)
        XCTAssertEqual(try XCTUnwrap(hit.location).z, thickness, accuracy: 1e-7)
    }

    @MainActor func testBlueprintDiameterLeaderUsesTheRefinedCylindricalSilhouette() async throws {
        let radius = 32.0, thickness = 8.0, history = makeHistory()
        let sketch = try await add(Feature.sketch(.circle(center: .zero, radius: radius)), to: history)
        let (body, _) = try await addBody(.extrude(.init(distance: thickness)), inputs: [.profile(sketch.id)], to: history)
        let coarse = body.scene.mesh
        let refined = try await geometry.refinedDisplayMesh(for: body.scene.solid, linear: 0.00625, angular: 0.075,
                                                            maximumTriangleCount: 50_000)
        let detail = try XCTUnwrap(refined), displayed = body.usingDisplayMesh(in: [coarse.id: detail])
        let face = try XCTUnwrap(coarse.cylindricalFaceKeys.first)
        let faceKey = try XCTUnwrap(coarse.faceReferences[face])
        XCTAssertEqual(detail.faceReferences[face], faceKey)
        let selection = SceneDocument.Pick(kind: .face, version: body.version, key: faceKey)
        let source = try XCTUnwrap(BlueprintDiameterSelection(pick: selection, body: body))
        let measured = await source.callout(using: geometry), callout = try XCTUnwrap(measured)
        XCTAssertEqual(callout.diameter, 2 * radius, accuracy: 1e-8)

        let rim = try XCTUnwrap(coarse.circularEdges.first { abs(coarse.worldPoint($0.center).z - thickness) < 1e-8 })
        let edge = try XCTUnwrap(coarse.edges.first { $0.key == rim.key })
        var furthestInset: (distance: Double, midpoint: SIMD3<Double>)?
        coarse.forEachDisplaySegment(of: edge) { a, b in
            let midpoint = (a + b) / 2 - rim.center, inset = radius - simd_length(midpoint)
            if inset > (furthestInset?.distance ?? 0) { furthestInset = (inset, midpoint) }
        }
        let radial = simd_normalize(try XCTUnwrap(furthestInset).midpoint), tangent = SIMD3(-radial.y, radial.x, 0)
        let coarseLimit = try XCTUnwrap(coarse.vertices.map { simd_dot(coarse.worldPoint($0.position), radial) }.max())
        var focus: SIMD3<Double>?
        var protrusion = 0.0
        for (triangle, ordinal) in detail.faceKeys.enumerated() where ordinal == face {
            let offset = triangle * 3
            let points = detail.indices[offset..<(offset + 3)].map { detail.vertices[Int($0)].position }
            let world = detail.worldPoint((points[0] + points[1] + points[2]) / 3)
            let distance = simd_dot(world, radial) - coarseLimit
            if simd_dot(world, tangent) > 0, distance > protrusion {
                protrusion = distance
                focus = world
            }
        }
        XCTAssertGreaterThan(protrusion, 0.005, "The camera must isolate a visible patch beyond the coarse silhouette.")
        let target = try XCTUnwrap(focus), extent = SIMD3<Double>(repeating: protrusion / 8)
        let size = CGSize(width: 801, height: 601), center = CGPoint(x: size.width / 2, y: size.height / 2)
        var camera = Camera()
        camera.angles = Camera.angles(facing: tangent)
        camera.fit(minimum: target - extent, maximum: target + extent)
        let occluder = try await geometry.box(width: 1, depth: protrusion / 8, height: 1)
        let coverOrigin = target + tangent * (protrusion / 8) - radial / 2 - SIMD3(0, 0, 0.5)
        let moved = try await geometry.transform(occluder, by: .init(rotation: SIMD3(0, 0, atan2(radial.y, radial.x)),
                                                                   translation: coverOrigin))
        let cover = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await geometry.scene(for: moved))

        for scale: CGFloat in [1, 2] {
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.42, size: size, displayScale: scale))
            XCTAssertNil(projection.pick(at: center, kind: .face, in: [body]))
            XCTAssertNil(callout.visiblePoint(in: projection, on: body.version, bodies: [body]))
            XCTAssertEqual(projection.pick(at: center, kind: .face, in: [displayed])?.key, faceKey)
            let anchor = try XCTUnwrap(callout.visiblePoint(in: projection, on: body.version, bodies: [displayed]))
            let hit = try XCTUnwrap(projection.pick(at: anchor, kind: .face, in: [displayed]))
            XCTAssertEqual(hit.version, body.version); XCTAssertEqual(hit.key, faceKey)
            XCTAssertEqual(projection.pick(at: anchor, kind: .face, in: [displayed, cover])?.version, cover.version)
            XCTAssertNil(callout.visiblePoint(in: projection, on: body.version, bodies: [displayed, cover]))
        }
    }

    func testCloseUpDisplayMeshHonorsTriangleBudgetAndPreservesDefaultMesh() async throws {
        let service = geometry, profile = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 8))])
        let outputs = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 12)
        let solid = try XCTUnwrap(outputs.first?.solid), originalBRep = try await service.encodeBRep(solid)
        let originalMesh = try await service.mesh(for: solid)
        let detailed = try await service.refinedDisplayMesh(for: solid, linear: 0.00625, angular: 0.075,
                                                            maximumTriangleCount: 50_000)
        let triangleCount = try XCTUnwrap(detailed).indices.count / 3
        XCTAssertGreaterThan(triangleCount, originalMesh.indices.count / 3)

        let declined = try await service.refinedDisplayMesh(for: solid, linear: 0.00625, angular: 0.075,
                                                            maximumTriangleCount: triangleCount - 1)
        XCTAssertNil(declined)
        let fits = try await service.refinedDisplayMesh(for: solid, linear: 0.00625, angular: 0.075,
                                                        maximumTriangleCount: triangleCount)
        XCTAssertEqual(try XCTUnwrap(fits).indices.count / 3, triangleCount)

        let laterDefault = try await service.mesh(for: solid)
        XCTAssertEqual(laterDefault.indices, originalMesh.indices)
        XCTAssertEqual(laterDefault.vertices.map(\.position), originalMesh.vertices.map(\.position))
        XCTAssertEqual(laterDefault.edgeDisplayIndices, originalMesh.edgeDisplayIndices)
        let laterBRep = try await service.encodeBRep(solid)
        XCTAssertEqual(laterBRep, originalBRep)
    }

    func testDisplayMeshRetainsTinySolidAndSectionAtLargeWorldOffsets() async throws {
        let service = geometry, dimensions = SIMD3<Double>(0.001, 0.02, 0.03), offset = SIMD3<Double>(repeating: 90_000)
        let stock = try await service.box(width: dimensions.x, depth: dimensions.y, height: dimensions.z)
        let moved = try await service.transform(stock, by: .init(translation: offset))
        let mesh = try await service.mesh(for: moved)
        XCTAssertLessThan(simd_distance(mesh.origin, offset + dimensions / 2), 1e-8)
        for points in [mesh.vertices.map(\.position), mesh.edgePoints, mesh.corners] {
            let world = points.map(mesh.worldPoint)
            for axis in 0..<3 {
                let minimum = try XCTUnwrap(world.map { $0[axis] }.min())
                let maximum = try XCTUnwrap(world.map { $0[axis] }.max())
                XCTAssertEqual(minimum, offset[axis], accuracy: 1e-7)
                XCTAssertEqual(maximum - minimum, dimensions[axis], accuracy: 1e-7)
            }
        }
        let x = offset.x + dimensions.x / 2, plane = ViewportSection(axis: .x, offset: x)
        let surface = try await service.section(of: moved, origin: plane.origin, normal: plane.normal)
        let section = try XCTUnwrap(surface)
        XCTAssertEqual(section.area, dimensions.y * dimensions.z, accuracy: 1e-10)
        XCTAssertEqual(section.mesh.origin.x, x, accuracy: 1e-8)
        XCTAssertTrue(section.mesh.vertices.allSatisfy { abs(section.mesh.worldPoint($0.position).x - x) < 1e-8 })
        XCTAssertEqual(plane.equation(relativeTo: offset).w, -0.0005, accuracy: 1e-8)
    }

    func testWideSolidDisplayMeshPreservesThousandthMillimeterStep() async throws {
        let far = 90_000.0, inset = far - 0.001
        let profile = [Point2.zero, Point2(far, 0), Point2(far, 20), Point2(inset, 20), Point2(inset, 10), Point2(0, 10)]
        let outputs = try await geometry.extrude(.polygon(profile), frame: SketchFrame(.xy), distance: 8)
        XCTAssertEqual(outputs.count, 1)
        let mesh = try await geometry.mesh(for: XCTUnwrap(outputs.first?.solid))
        XCTAssertEqual(mesh.origin.x, far / 2, accuracy: 1e-8)
        for samples in [mesh.vertices.map(\.position), mesh.edgePoints, mesh.corners] {
            let world = samples.map(mesh.worldPoint)
            let near = try XCTUnwrap(world.first { simd_distance($0, SIMD3(inset, 20, 0)) < 1e-8 })
            let outer = try XCTUnwrap(world.first { simd_distance($0, SIMD3(far, 20, 0)) < 1e-8 })
            XCTAssertEqual(outer.x - near.x, 0.001, accuracy: 1e-8)
        }
        let beyondStock = SIMD4<Double>(1, 0, 0, -(far - mesh.origin.x + 0.00025))
        XCTAssertFalse(mesh.pickIndex.bounds.intersects([beyondStock]))
    }

    func testInvalidInputsLeaveWorkerUsable() async throws {
        try await expectGeometryFailure("Expected typed input failure") {
            _ = try await geometry.box(width: .nan, depth: 40, height: 25)
        } verify: { XCTAssertEqual($0.kind, .invalidInput) }
        try await expectGeometryFailure("Expected typed shape failure") {
            _ = try await geometry.decodeBRep(Data("invalid B-rep".utf8))
        } verify: { XCTAssertEqual($0.kind, .invalidShape) }
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        try await assertBox(geometry.properties(of: box))
    }

    func testCanceledResultReleasesTheNativeShapeExactlyOnce() async {
        let entered = expectation(description: "Worker entered")
        let released = expectation(description: "Native shape released")
        released.assertForOverFulfill = true
        let proceed = DispatchSemaphore(value: 0)
        let geometry = GeometryService(resources: testResources, didRelease: { released.fulfill() }, willRun: {
            entered.fulfill()
            _ = proceed.wait(timeout: .now() + 10)
        })
        let task = Task { try await geometry.box(width: 60, depth: 40, height: 25) }
        await fulfillment(of: [entered], timeout: 5)
        task.cancel()
        proceed.signal()
        do {
            _ = try await task.value
            XCTFail("Canceled geometry must be discarded")
        } catch is CancellationError {
        } catch { XCTFail("Unexpected error: \(error)") }
        await fulfillment(of: [released], timeout: 5)
    }

    @MainActor func testNativeDocumentSTEPWorkflowAndIndependentCameras() async throws {
        let original = SceneDocument(geometry: geometry), imported = SceneDocument(geometry: geometry)
        await original.showBox().value
        let box = try XCTUnwrap(original.entry?.scene)
        assertBox(box.properties)
        original.camera.projection = .perspective
        XCTAssertEqual(imported.camera.projection, .orthographic)
        let step = try temporaryFolder().appendingPathComponent("round trip.step")
        let export = try XCTUnwrap(original.exportSTEP(to: step))
        await export.value
        XCTAssertNil(original.error)
        let stepText = try String(contentsOf: step, encoding: .utf8)
        XCTAssertTrue(stepText.hasPrefix("ISO-10303-21")); XCTAssertTrue(stepText.contains("AP242"))
        await imported.openSTEP(step).value
        XCTAssertNil(imported.error)
        let reopened = try XCTUnwrap(imported.entry?.scene)
        assertBox(reopened.properties)
        XCTAssertEqual(reopened.mesh.indices.count, box.mesh.indices.count)
        XCTAssertEqual(Set(reopened.mesh.edges.map(\.key)).count, 12)
    }

    @MainActor func testSTEPReportsUntransferredSolidItemsInEachPlacedPart() async throws {
        let directory = try temporaryFolder()
        let original = try String(contentsOf: fixtures.appendingPathComponent("Exchange/solid-and-surface.step"), encoding: .utf8)
        let openSurface = try XCTUnwrap(original.range(of: "#351 = SHAPE_DEFINITION_REPRESENTATION"))
        // Keep one product with both a valid solid and a named solid whose outer shell is missing.
        let representation = original[..<openSurface.lowerBound].replacingOccurrences(of: "(#11,#15),#345",
                                                                                       with: "(#11,#15,#351),#345")
        let source = directory.appendingPathComponent("Plate and Broken Stud.step")
        let text = representation + "#351 = MANIFOLD_SOLID_BREP('Broken Stud',$);\nENDSEC;\nEND-ISO-10303-21;\n"
        try Data(text.utf8).write(to: source)
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let before = document.part.package.manifest
        for accept in [false, true] {
            await document.openSTEP(source).value
            XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 1)
            XCTAssertEqual(document.importIssues, ["Plate / Broken Stud (unresolved geometry)"])
            XCTAssertEqual(document.part.package.manifest, before)
            document.resolveImport(accept: accept)
        }
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate", "Plate"])
        let plate = try XCTUnwrap(document.part.bodies.last)
        XCTAssertEqual(plate.scene.properties.volume, 200, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, before.features)
        XCTAssertEqual(document.part.package.manifest.bodies, before.bodies)

        let assembly = try String(contentsOf: fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step"),
                                  encoding: .utf8)
        let inserted = assembly.replacingOccurrences(of: "(#11,#64),#394", with: "(#11,#64,#501),#394")
            .replacingOccurrences(of: "ENDSEC;\nEND-ISO-10303-21;",
                                  with: "#501 = MANIFOLD_SOLID_BREP('Broken Stud',$);\nENDSEC;\nEND-ISO-10303-21;")
        let placed = directory.appendingPathComponent("Three Placed Parts with Broken Studs.step")
        try Data(inserted.utf8).write(to: placed)
        let imported = try await geometry.importSTEP(placed)
        XCTAssertEqual(imported.solids.map(\.name), ["Stock Child", "Stock Child", "Stock Child"])
        XCTAssertEqual(imported.skipped, ["Carrier A", "Carrier B", "Carrier C"].map {
            "\($0) / Stock Child / Broken Stud (unresolved geometry)"
        })

        let unresolved = directory.appendingPathComponent("Only Broken Stud.step")
        try Data(text.replacingOccurrences(of: "(#11,#15,#351),#345", with: "(#11,#351),#345").utf8).write(to: unresolved)
        do {
            _ = try await geometry.importSTEP(unresolved)
            XCTFail("An untransferred STEP solid published a result.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.message, "The STEP file contains no supported closed solids. Skipped Plate (empty shape).")
        }
    }

    func testSTEPReaderRejectsSameLengthInPlaceChanges() throws {
        let source = try temporaryFolder().appendingPathComponent("In-place edit.step")
        let original = Data("ISO-10303-21; ORIGINAL".utf8)
        let edited = Data("ISO-10303-21; REPLACED".utf8)
        XCTAssertEqual(original.count, edited.count)
        try original.write(to: source)
        let originalDate = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: source.path)
        let fileNumber = try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
        XCTAssertNotNil(fileNumber); XCTAssertEqual(try GeometryService.readBoundedSTEP(source), original)

        XCTAssertThrowsError(try GeometryService.readBoundedSTEP(source) { handle, count in
            let bytes = try handle.read(upToCount: count), writer = try FileHandle(forWritingTo: source)
            defer { try? writer.close() }
            try writer.write(contentsOf: edited)
            try FileManager.default.setAttributes([.modificationDate: originalDate.addingTimeInterval(10)],
                                                  ofItemAtPath: source.path)
            return bytes
        }) { error in
            XCTAssertEqual((error as? GeometryFailure)?.kind, .file)
            XCTAssertTrue(error.localizedDescription.contains("STEP file changed"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: source), edited)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber, fileNumber)
    }

}

final class PhaseOnePartCTests: XCTestCase {
    func testSTEPReaderRejectsReplacedOrRemovedSources() throws {
        let directory = try temporaryFolder()
        let original = Data("ISO-10303-21; REMAINS".utf8)
        for removal in [false, true] {
            let source = directory.appendingPathComponent(removal ? "Removed.step" : "Replacement.step")
            try original.write(to: source)
            let originalDate = Date(timeIntervalSince1970: 1_000_000_000)
            try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: source.path)
            let fileNumber = try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
            XCTAssertNotNil(fileNumber)

            XCTAssertThrowsError(try GeometryService.readBoundedSTEP(source) { handle, count in
                let bytes = try handle.read(upToCount: count)
                if removal {
                    try FileManager.default.removeItem(at: source)
                } else {
                    try original.write(to: source, options: .atomic)
                    try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: source.path)
                }
                return bytes
            }) { error in
                XCTAssertEqual((error as? GeometryFailure)?.kind, .file)
                XCTAssertTrue(error.localizedDescription.contains("STEP file changed"), error.localizedDescription)
            }
            if removal {
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
            } else {
                let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
                XCTAssertNotEqual(attributes[.systemFileNumber] as? NSNumber, fileNumber)
                XCTAssertEqual(attributes[.modificationDate] as? Date, originalDate)
                XCTAssertEqual(try Data(contentsOf: source), original)
            }
        }
    }

    func testSTEPImportCanCancelBeforeTheSourcePresenterReleasesTheFile() async throws {
        let source = try temporaryFolder().appendingPathComponent("Coordinated.step")
        let fixture = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        try FileManager.default.copyItem(at: fixture, to: source)
        let service = geometry, requested = expectation(description: "STEP import requested coordinated access")
        let completed = expectation(description: "STEP import canceled while access is pending")
        let relinquished = expectation(description: "Presenter relinquished the source")
        let proceed = DispatchSemaphore(value: 0)
        let presenter = STEPReadPresenter(source: source) { allow in
            requested.fulfill()
            _ = proceed.wait(timeout: .now() + 15)
            allow(nil)
            relinquished.fulfill()
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { proceed.signal(); NSFileCoordinator.removeFilePresenter(presenter) }

        let importing = Task {
            defer { completed.fulfill() }
            return try await service.importSTEP(source)
        }
        await fulfillment(of: [requested], timeout: 4)
        importing.cancel()
        await fulfillment(of: [completed], timeout: 4)
        proceed.signal()
        await fulfillment(of: [relinquished], timeout: 4)
        do {
            _ = try await importing.value
            XCTFail("Expected cancellation before reading the source.")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, received \(error).")
        }
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: fixture))
    }

    func testSTEPExportCanCancelBeforeTheDestinationPresenterReleasesTheFile() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Coordinated.step")
        let original = Data("previous export".utf8)
        try original.write(to: destination)
        let requested = expectation(description: "STEP export requested coordinated replacement")
        let completed = expectation(description: "STEP export canceled while access is pending")
        let relinquished = expectation(description: "Presenter relinquished the destination")
        let proceed = DispatchSemaphore(value: 0)
        let presenter = STEPWritePresenter(destination: destination) { allow in
            requested.fulfill()
            _ = proceed.wait(timeout: .now() + 15)
            allow(nil)
            relinquished.fulfill()
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { proceed.signal(); NSFileCoordinator.removeFilePresenter(presenter) }

        let exporting = Task {
            defer { completed.fulfill() }
            try await STEPDestination.write(to: destination, afterReplacement: {
                XCTFail("Replacement must not start while the presenter holds the file.")
            }) { stagedFile in
                try Data("replacement export".utf8).write(to: stagedFile)
            }
        }
        await fulfillment(of: [requested], timeout: 4)
        exporting.cancel()
        await fulfillment(of: [completed], timeout: 4)
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [destination.lastPathComponent])

        proceed.signal()
        await fulfillment(of: [relinquished], timeout: 4)
        do {
            try await exporting.value
            XCTFail("Expected cancellation before replacing the destination.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }

    func testModeledThreadsFitAndRespectTheInternalEndLimit() async throws {
        let frame = SketchFrame(.xy), pitch = 1.5, length = 6.0
        let shaftProfile = try SketchDraft.circle(center: .zero, radius: 5, positioned: true)
        var nutProfile = try SketchDraft.circle(center: .zero, radius: 9, positioned: true)
        nutProfile.entities.append(SketchEntity(.circle(center: .zero, radius: 4.25)))

        func extrude(_ profile: SketchDraft, by depth: Double) async throws -> Solid {
            let extruded = try await geometry.extrude(profile, frame: frame, distance: depth)
            return try XCTUnwrap(extruded.first?.solid)
        }
        func support(_ solid: Solid, diameter: Double, depth: Double, internalThread: Bool) async throws -> (String, String) {
            let mesh = try await geometry.mesh(for: solid)
            for ordinal in mesh.cylindricalFaceKeys {
                let wall = try XCTUnwrap(mesh.faceReferences[ordinal])
                let size = try await geometry.diameter(of: solid, key: wall, source: .face)
                guard abs(size - diameter) < 1e-7 else { continue }
                let rims = Set(try await geometry.threadRims(solid, wall: wall))
                XCTAssertEqual(rims.count, 2)
                let entry = try XCTUnwrap(mesh.circularEdges.first {
                    rims.contains($0.key) && abs(mesh.worldPoint($0.center).z) < 1e-7
                })
                let start = try XCTUnwrap(mesh.edgeReferences[entry.key])
                let resolved = try await geometry.threadSupport(solid, wall: wall, start: start)
                XCTAssertEqual(resolved.isInternal, internalThread)
                XCTAssertEqual(resolved.stockDiameter, diameter, accuracy: 1e-7)
                XCTAssertEqual(resolved.availableLength, depth, accuracy: 1e-7)
                return (wall, start)
            }
            throw GeometryFailure(.reference, "Expected an exact cylindrical support.")
        }

        let shaft = try await extrude(shaftProfile, by: length)
        let (shaftWall, shaftRim) = try await support(shaft, diameter: 10, depth: length, internalThread: false)
        let stud = try await geometry.thread(shaft, wall: shaftWall, start: shaftRim, nominalDiameter: 10,
                                             pitch: pitch, length: length, id: CADID())
        let studProperties = try await geometry.properties(of: stud)
        XCTAssertEqual(studProperties.volume, Double.pi * 25 * length - 83.9075640312, accuracy: 0.02)

        let throughBlank = try await extrude(nutProfile, by: length)
        let (throughWall, throughRim) = try await support(throughBlank, diameter: 8.5, depth: length, internalThread: true)
        let through = try await geometry.thread(throughBlank, wall: throughWall, start: throughRim, nominalDiameter: 10,
                                                pitch: pitch, length: length, id: CADID())
        let throughProperties = try await geometry.properties(of: through)
        let annularArea = Double.pi * (9 * 9 - 4.25 * 4.25), internalRemoval = 61.3417780984
        XCTAssertEqual(throughProperties.volume, annularArea * length - internalRemoval, accuracy: 0.02)
        let fit = try await geometry.clearance(between: stud, and: through)
        XCTAssertEqual(fit.overlapVolume, 0, accuracy: 1e-6)

        let deeper = try await extrude(nutProfile, by: 8)
        let (deepWall, deepRim) = try await support(deeper, diameter: 8.5, depth: 8, internalThread: true)
        let partial = try await geometry.thread(deeper, wall: deepWall, start: deepRim, nominalDiameter: 10,
                                                pitch: pitch, length: length, id: CADID())
        let envelope = try await geometry.properties(of: partial)
        XCTAssertEqual(envelope.volume, annularArea * 8 - internalRemoval, accuracy: 0.02)
        let cutSlice = try await geometry.section(of: partial, origin: .init(0, 0, 3), normal: .init(0, 0, 1))
        let untouchedSlice = try await geometry.section(of: partial, origin: .init(0, 0, 7), normal: .init(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(cutSlice).area, annularArea - internalRemoval / length, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(untouchedSlice).area, annularArea, accuracy: 1e-6)

        let file = try temporaryFolder().appendingPathComponent("Modeled Internal Thread.step")
        try await geometry.writeSTEP(through, to: file)
        let imported = try await geometry.importSTEP(file)
        XCTAssertTrue(imported.skipped.isEmpty); XCTAssertEqual(imported.solids.count, 1)
        let exchanged = try await geometry.decodeBRep(try XCTUnwrap(imported.solids.first?.payload), requiringSingleSolid: true)
        let exchangedProperties = try await geometry.properties(of: exchanged)
        XCTAssertEqual(exchangedProperties.volume, throughProperties.volume, accuracy: 0.02)

        do {
            _ = try await geometry.thread(deeper, wall: deepWall, start: deepRim, nominalDiameter: 10,
                                          pitch: pitch, length: 9, id: CADID())
            XCTFail("Thread must stop within the selected wall")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.threadLength])
        }
    }

    func testSTEPRoundTripsARotatedBracketAtTheModelingBoundary() async throws {
        let directory = try temporaryFolder()
        var profile = try SketchDraft.rectangle(.zero, Point2(60, 40))
        profile.entities.append(SketchEntity(.circle(center: Point2(34, 20), radius: 6)))
        let bodies = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid), rotation = SIMD3(0.143, 0.812, 0.07)
        let rotated = try await geometry.transform(stock, by: .init(rotation: rotation))
        let maximum = try await geometry.properties(of: rotated).maximum.x
        let placement = RigidTransform(rotation: rotation, translation: SIMD3(100_000 - maximum, 15, -43))
        let boundary = try await geometry.transform(stock, by: placement)
        let before = try await geometry.scene(for: boundary)
        XCTAssertEqual(before.properties.maximum.x, 100_000)
        let file = directory.appendingPathComponent("Boundary Bracket.step")
        try await geometry.writeSTEP([.init(solid: boundary, name: "Boundary Bracket")], to: file)
        let incoming = try await geometry.importSTEP(file)
        XCTAssertTrue(incoming.skipped.isEmpty); XCTAssertEqual(incoming.solids.count, 1)
        let payload = try XCTUnwrap(incoming.solids.first?.payload)
        let restored = try await geometry.decodeBRep(payload, requiringSingleSolid: true)
        let after = try await geometry.scene(for: restored)
        XCTAssertLessThanOrEqual(after.properties.maximum.x, 100_000)
        assertBounds(after.properties, min: before.properties.minimum, max: before.properties.maximum, accuracy: 5e-10)
        XCTAssertEqual(after.properties.volume, 24_000 - 360 * Double.pi, accuracy: 1e-6)
        XCTAssertEqual(after.mesh.planarFaceKeys.count, 6)
        func faceAreas(_ scene: SolidScene) async throws -> [Double] {
            var areas: [Double] = []
            for face in Set(scene.mesh.faceKeys) {
                let (area, _) = try await geometry.measure(scene.solid, key: "", kind: .area, meshOrdinal: face)
                areas.append(area)
            }
            return areas.sorted()
        }
        let originalAreas = try await faceAreas(before), restoredAreas = try await faceAreas(after)
        XCTAssertEqual(originalAreas.count, 7); XCTAssertEqual(restoredAreas.count, originalAreas.count)
        for (actual, expected) in zip(restoredAreas, originalAreas) { XCTAssertEqual(actual, expected, accuracy: 1e-6) }
        let assembly = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let text = try String(contentsOf: assembly, encoding: .utf8)
        let outside = text.replacingOccurrences(of: "(20.,-7.,0.)", with: "(99990.000001,-7.,0.)")
        XCTAssertNotEqual(outside, text)
        let outsideFile = directory.appendingPathComponent("Outside Occurrence.step")
        try Data(outside.utf8).write(to: outsideFile)
        let remaining = try await geometry.importSTEP(outsideFile)
        XCTAssertEqual(remaining.solids.count, 2)
        XCTAssertEqual(remaining.skipped, ["Override Blue (invalid solid)"])
    }

    func testMicronRadiusCylindersDisplayAndExportClosedSTL() async throws {
        let service = geometry, fixture = fixtures.appendingPathComponent("Exchange/nurbs-micro-cylinder.step")
        let imported = try await service.importSTEP(fixture)
        XCTAssertTrue(imported.skipped.isEmpty); XCTAssertEqual(imported.solids.count, 1)
        let body = try XCTUnwrap(imported.solids.first)
        let nurbs = try await service.decodeBRep(body.payload, requiringSingleSolid: true)
        let analytic = try await service.extrude(try .circle(radius: 0.001), frame: SketchFrame(.xy), distance: 0.1)
        let solids = [nurbs, try XCTUnwrap(analytic.first?.solid)], directory = try temporaryFolder()
        let expectedVolume = Double.pi * 0.001 * 0.001 * 0.1
        struct Edge: Hashable {
            let start: SIMD3<Double>
            let end: SIMD3<Double>
        }
        for (index, solid) in solids.enumerated() {
            let scene = try await service.scene(for: solid)
            XCTAssertEqual(Set(scene.mesh.faceKeys).count, 3)
            XCTAssertEqual(scene.properties.volume, expectedVolume, accuracy: 1e-12)
            let destination = directory.appendingPathComponent("Cylinder \(index).stl")
            try await STEPDestination.write(to: destination) {
                try await service.writeSTL([.init(solid: solid, name: "Micro Cylinder")], to: $0)
            }
            let stl = try BinarySTL(contentsOf: destination)
            XCTAssertGreaterThan(stl.facets.count, 0)
            var edges: [Edge: Int] = [:]
            var volume = 0.0
            for facet in stl.facets {
                let cross = simd_cross(facet.b - facet.a, facet.c - facet.a)
                XCTAssertGreaterThan(simd_dot(facet.normal, cross), 0)
                volume += simd_dot(facet.a, cross) / 6
                for (start, end) in [(facet.a, facet.b), (facet.b, facet.c), (facet.c, facet.a)] {
                    edges[Edge(start: start, end: end), default: 0] += 1
                }
            }
            XCTAssertTrue(edges.allSatisfy { edge, occurrences in
                occurrences == 1 && edges[Edge(start: edge.end, end: edge.start)] == 1
            })
            XCTAssertEqual(volume, expectedVolume, accuracy: expectedVolume * 0.01)
        }
    }

    func testSTLRejectsMergedSlotWallsWithoutOverwritingDestination() async throws {
        let service = geometry, directory = try temporaryFolder()
        func plate(gap: Double) async throws -> Solid {
            var sketch = try SketchDraft.rectangle(Point2(-15, 0), Point2(15, 60))
            let side = gap / 2
            let slot = [Point2(-2, 5), Point2(2, 5), Point2(2, 20), Point2(side, 20), Point2(side, 40),
                        Point2(2, 40), Point2(2, 55), Point2(-2, 55), Point2(-2, 40), Point2(-side, 40),
                        Point2(-side, 20), Point2(-2, 20)]
            sketch.entities += SketchDraft.polygon(slot).entities
            let solids = try await service.extrude(sketch, frame: SketchFrame(.xy), distance: 5)
            XCTAssertEqual(solids.count, 1)
            return try XCTUnwrap(solids.first?.solid)
        }
        let stock = try await plate(gap: 0.001), move = RigidTransform(translation: SIMD3(90_000, 0, 0))
        let distantStock = try await service.transform(stock, by: move)
        let widerStock = try await service.transform(plate(gap: 0.008), by: move)
        let destination = directory.appendingPathComponent("Stock.stl")
        let local = GeometryService.ExchangeBody(solid: stock, name: "Local Stock")
        let wider = GeometryService.ExchangeBody(solid: widerStock, name: "Wider Stock")
        // Two overlapping bodies remain independent export items.
        try await STEPDestination.write(to: destination) { try await service.writeSTL([local, local, wider], to: $0) }
        let previous = try Data(contentsOf: destination)
        XCTAssertEqual(previous.count, 84 + 3 * 64 * 50)
        try await expectGeometryFailure("Float32 rounding must not merge the opposing walls of one slot.") {
            try await STEPDestination.write(to: destination) {
                try await service.writeSTL([local, .init(solid: distantStock, name: "Distant Stock")], to: $0)
            }
        } verify: { error in
            XCTAssertEqual(error.kind, .invalidShape)
            XCTAssertTrue(error.message.contains("STL precision would merge solid boundaries"))
        }
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        let step = directory.appendingPathComponent("Distant Stock.step")
        try await service.writeSTEP([.init(solid: distantStock, name: "Distant Stock")], to: step)
        let imported = try await service.importSTEP(step)
        let restored = try await service.decodeBRep(XCTUnwrap(imported.solids.first).payload, requiringSingleSolid: true)
        let properties = try await service.properties(of: restored)
        XCTAssertEqual(properties.minimum.x, 89_985, accuracy: 1e-7)
        XCTAssertEqual(properties.volume, 8_399.9, accuracy: 1e-6)
    }

    func testFailedSTEPWritePreservesDestination() async throws {
        let folder = try temporaryFolder()
        let target = folder.appendingPathComponent("box.step"), original = Data("original".utf8)
        try original.write(to: target)
        do {
            try await STEPDestination.write(to: target) { staged in
                try Data("partial".utf8).write(to: staged)
                throw CocoaError(.fileWriteUnknown)
            }
            XCTFail("Expected write failure")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["box.step"])
    }

    @MainActor func testBodyAppearanceUpdatesViewportWithoutUploadingMeshes() async throws {
        let history = makeHistory(), sketch = try Feature.rectSketch(.zero, Point2(60, 40))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let body = try firstBody(in: history)
        let document = try await saveAndOpenDocument(history, named: "Preset Plate.maccad")
        let viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        let uploads = viewport.meshUploadCount
        XCTAssertGreaterThan(uploads, 0)
        let trial = try BodyFinish(hex: "#FFA811", metallic: 0.9, roughness: 0.27)
        document.finishPreview = (body.id, trial)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.displayedFinishes[0], .custom(trial))
        XCTAssertEqual(document.bodyAppearance(for: body.id), .default)
        document.finishPreview = nil
        viewport.update(increasedContrast: false, light: false)
        XCTAssertNil(viewport.displayedFinishes[0]); XCTAssertEqual(viewport.meshUploadCount, uploads)
        for preset in [BodyAppearancePreset.plastic, .steel, .aluminum, .custom(trial), .default] {
            document.setBodyAppearance(preset, for: body.id)
            viewport.update(increasedContrast: false, light: false)
            XCTAssertEqual(viewport.meshUploadCount, uploads)
        }
    }

    @MainActor func testExplodedBodyOffsetsDrawSurfacesAndEdgesFromSharedMeshOrigins() async throws {
        let service = geometry, solid = try await service.box(width: 8, depth: 5, height: 4)
        let placed = try await service.transform(solid, by: .init(translation: SIMD3(90_000, -90_000, 0)))
        let scene = try await service.scene(for: placed)
        let offsets: [SIMD3<Double>] = [SIMD3(-15, 4, 0), SIMD3(15, -4, 0)]
        let colors: [SIMD3<Float>?] = [SIMD3(0.75, 0.22, 0.24), SIMD3(0.20, 0.68, 0.85)]
        let renderer = try ViewportRenderer()
        // Two occurrences can share vertex and edge data while using different world origins.
        try renderer.setMeshes([scene.mesh, scene.mesh], colors: colors)
        let target = try ViewportPixelTarget(device: renderer.device, size: 320)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum - SIMD3(20, 10, 0), maximum: scene.properties.maximum + SIMD3(20, 10, 0))
        camera.angles = Camera.Orientation.isometric.angles
        let assembled = try await target.render(renderer, camera: camera)
        renderer.setBodyOffsets(offsets)
        let exploded = try await target.render(renderer, camera: camera)
        XCTAssertTrue(exploded != assembled, "The two offsets must visibly separate the coincident bodies.")
        renderer.setBodyOffsets([])
        let restored = try await target.render(renderer, camera: camera)
        XCTAssertTrue(restored == assembled)

        var referenceMeshes: [DisplayMesh] = []
        for offset in offsets {
            let moved = try await service.transform(placed, by: .init(translation: offset))
            referenceMeshes.append(try await service.scene(for: moved).mesh)
        }
        try renderer.setMeshes(referenceMeshes, colors: colors)
        let reference = try await target.render(renderer, camera: camera)
        XCTAssertTrue(exploded == reference, "Translated cached surfaces and edges must match the Metal image at their actual coordinates.")
    }

    @MainActor func testCameraDetailSharesTranslatedBuffersAndRestoresExactPixels() async throws {
        let service = geometry
        let cylinders = try await service.extrude(.circleDraft(.zero, radius: 12), frame: SketchFrame(.xy), distance: 9)
        let scene = try await service.scene(for: XCTUnwrap(cylinders.first).solid)
        let right = try await service.translatedScene(of: scene, by: SIMD3(34, 0, 0))
        let bodies = [right, scene].map { EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: $0) }
        let options = try await NavigationMesh.prepare(Array(repeating: bodies, count: 10).flatMap { $0 }, using: service)
        XCTAssertEqual(options.count, 1)
        let reduced = try XCTUnwrap(options[scene.mesh.bufferID])
        XCTAssertLessThan(reduced.mesh.faceKeys.count, scene.mesh.faceKeys.count)
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([right.mesh, scene.mesh])
        let target = try ViewportPixelTarget(device: renderer.device, size: 384)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: right.properties.maximum)
        let resting = try await target.render(renderer, camera: camera)
        await renderer.prepareNavigationMeshes(options)
        let builds = renderer.meshBuildCount
        let moving = try await target.render(renderer, camera: camera, navigating: true)
        XCTAssertTrue(moving != resting)
        let restored = try await target.render(renderer, camera: camera)
        XCTAssertTrue(restored == resting)
        XCTAssertEqual(renderer.meshBuildCount, builds)
        // A reduced buffer generated from the right occurrence must also
        // appear at the left occurrence's world origin.
        let reference = try ViewportRenderer()
        try reference.setMeshes([reduced.mesh, reduced.mesh])
        reference.setBodyOffsets([.zero, SIMD3(-34, 0, 0)])
        let expected = try await target.render(reference, camera: camera)
        XCTAssertTrue(moving == expected)
        try renderer.setMesh(scene.mesh)
        XCTAssertFalse(renderer.hasNavigationMeshes)
    }

    @MainActor func testCameraDetailSettlesAndPreservesCloseUpForExport() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let circle = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 16))]))
        try await append([circle, .extrude(circle.id, distance: 8)], to: history)
        let document = try await saveAndOpenDocument(history, named: "Detail.maccad")
        defer { document.cancelOperations() }
        let body = try XCTUnwrap(document.visibleGeometry.first)
        let result = try await ViewportDetailCache().refining([body], to: .fine, using: service)
        let meshes = try XCTUnwrap(result?.meshes), viewport = try DrawableViewport(document: document)
        viewport.frame = CGRect(x: 0, y: 0, width: 900, height: 720)
        viewport.drawableSize = viewport.frame.size
        func update() { viewport.update(increasedContrast: false, light: false, refinements: meshes) }
        update()
        try await waitUntil { viewport.navigationTriangleCount > 0 }
        XCTAssertEqual(viewport.navigationTriangleCount, body.scene.mesh.faceKeys.count)
        document.camera.orbit(horizontal: 17, vertical: 8)
        update()
        XCTAssertTrue(viewport.usingNavigationMeshes)
        let snapshot = try viewport.pngSnapshot()
        XCTAssertEqual(snapshot.bodies.first?.mesh.id, meshes[body.scene.mesh.id]?.id)
        try await waitUntil { !viewport.usingNavigationMeshes }
        document.camera.orbit(horizontal: -17, vertical: -8)
        update()
        XCTAssertTrue(viewport.usingNavigationMeshes)
        document.adaptiveDetail = false
        update()
        XCTAssertFalse(viewport.usingNavigationMeshes); XCTAssertEqual(viewport.navigationTriangleCount, 0)
        XCTAssertEqual(document.visibleGeometry.first?.scene.mesh.id, body.scene.mesh.id)
    }

    @MainActor func testZoomedAssemblyCullsOffscreenOccurrencesWithoutChangingMetalPixels() async throws {
        let service = geometry, solid = try await service.box(width: 8, depth: 5, height: 4)
        let scene = try await service.scene(for: solid), renderer = try ViewportRenderer()
        let target = try ViewportPixelTarget(device: renderer.device, size: 240)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        try renderer.setMesh(scene.mesh)
        let single = try await target.render(renderer, camera: camera, split: 0.5, scale: 2)
        // Only the last occurrence is on screen. Changing the camera must reveal
        // a previously culled occurrence without uploading another mesh.
        let offsets = (0..<100).map { SIMD3(Double(99 - $0) * 50, 0, 0) }
        try renderer.setMeshes(Array(repeating: scene.mesh, count: offsets.count))
        renderer.setBodyOffsets(offsets)
        let distant = try XCTUnwrap(offsets.first)
        for shift in [.zero, distant] {
            camera.fit(minimum: scene.properties.minimum + shift, maximum: scene.properties.maximum + shift)
            let zoomed = try await target.render(renderer, camera: camera, split: 0.5, scale: 2)
            XCTAssertEqual(renderer.submittedBodyCount, 1)
            XCTAssertTrue(zoomed == single, "Surfaces and Blueprint edges must match the isolated occurrence.")
        }
        camera.projection = .perspective
        let perspective = try await target.render(renderer, camera: camera)
        XCTAssertEqual(renderer.submittedBodyCount, 1)
        try renderer.setMesh(scene.mesh)
        renderer.setBodyOffsets([distant])
        let reference = try await target.render(renderer, camera: camera)
        XCTAssertTrue(perspective == reference)
    }

    @MainActor func testPresentationCaptureProjectsColoredVisibleAnchorsWithDepthAndAlpha() async throws {
        let service = geometry, stock = try await service.box(width: 8, depth: 5, height: 4)
        let placed = try await service.transform(stock, by: .init(translation: SIMD3(90_000, -90_000, 400)))
        let scene = try await service.scene(for: placed)
        let origin = (scene.properties.minimum + scene.properties.maximum) / 2
        let orientation = ShopDrawingSheet.View.isometric, frontOffset = 14 * orientation.towardViewer
        let exploded = SIMD2<Double>(-11, 10)
        let explodedOffset = frontOffset + exploded.x * orientation.right + exploded.y * orientation.up
        let view = ViewportRenderer.PresentationView(origin: origin, right: orientation.right, towardViewer: orientation.towardViewer,
                                                     bounds: CGRect(x: -24, y: -20, width: 48, height: 40),
                                                     depth: -6...20, width: 385, height: 320)
        let renderer = try ViewportRenderer()
        func capture(placing front: SIMD3<Double>, anchors: Bool = true) async throws -> ViewportRenderer.PresentationImage {
            try await renderer.capturePresentation([
                .init(mesh: scene.mesh, offset: front, color: SIMD3(0.88, 0.27, 0.15)),
                .init(mesh: scene.mesh, offset: .zero, color: SIMD3(0.14, 0.62, 0.85)),
            ], view: view, includesAnchors: anchors)
        }
        // Submit the distant occurrence last. It must lose the depth test where the two projections coincide.
        let overlapping = try await capture(placing: frontOffset)
        XCTAssertNotNil(overlapping.visibleAnchors[0]); XCTAssertNil(overlapping.visibleAnchors[1])
        let separated = try await capture(placing: explodedOffset)
        XCTAssertEqual(separated.image.width, 385); XCTAssertEqual(separated.image.height, 320)
        XCTAssertEqual(separated.bounds.width / 385, separated.bounds.height / 320, accuracy: 1e-12)

        func pixel(in capture: ViewportRenderer.PresentationImage, at point: SIMD2<Double>) throws -> SIMD4<UInt8> {
            let image = capture.image, bounds = capture.bounds
            let x = Int((point.x - Double(bounds.minX)) / Double(bounds.width) * Double(image.width))
            let y = Int((Double(bounds.maxY) - point.y) / Double(bounds.height) * Double(image.height))
            XCTAssertTrue((0..<image.width).contains(x) && (0..<image.height).contains(y))
            let data = try XCTUnwrap(image.dataProvider?.data) as Data, base = y * image.bytesPerRow + x * 4
            return SIMD4(data[base + 2], data[base + 1], data[base], data[base + 3])
        }
        let front = try pixel(in: separated, at: exploded), back = try pixel(in: separated, at: .zero)
        XCTAssertGreaterThan(front.x, front.z); XCTAssertGreaterThan(back.z, back.x)
        XCTAssertEqual(front.w, 255); XCTAssertEqual(back.w, 255)
        XCTAssertEqual(try pixel(in: separated, at: SIMD2(23, -19)), .zero)
        let frontAnchor = try XCTUnwrap(separated.visibleAnchors[0]), backAnchor = try XCTUnwrap(separated.visibleAnchors[1])
        XCTAssertGreaterThan(frontAnchor.x, exploded.x); XCTAssertGreaterThan(frontAnchor.y, backAnchor.y + 5)
        let frontEdge = try pixel(in: separated, at: frontAnchor), backEdge = try pixel(in: separated, at: backAnchor)
        XCTAssertGreaterThan(frontEdge.x, frontEdge.z); XCTAssertGreaterThan(backEdge.z, backEdge.x)

        let repeated = try await capture(placing: explodedOffset, anchors: false)
        XCTAssertEqual(repeated.visibleAnchors, [nil, nil])
        XCTAssertEqual(try XCTUnwrap(repeated.image.dataProvider?.data) as Data,
                       try XCTUnwrap(separated.image.dataProvider?.data) as Data)
    }

    @MainActor func testExplodedViewportRetainsItsBuffersAndDisablesSectionAtZeroOffset() async throws {
        let (history, body, _) = try await makeStockHistory(size: Point2(8, 5), thickness: 4)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document), section = ViewportSection(axis: .y, offset: 2)
        let assembledCamera = document.camera, manifest = document.part.package.manifest
        let meshID = try XCTUnwrap(document.visibleGeometry.first).scene.mesh.id
        viewport.update(increasedContrast: false, light: false, section: section)
        let uploads = viewport.meshUploadCount
        XCTAssertGreaterThan(uploads, 0); XCTAssertEqual(viewport.fittingSection, section)

        document.beginExplodedView()
        XCTAssertTrue(document.isShowingExplodedView); XCTAssertTrue(document.explodedPreviewOffsets.isEmpty)
        viewport.update(increasedContrast: false, light: false, section: section)
        XCTAssertNil(viewport.fittingSection, "Section uses assembled B-rep coordinates even when the current preview offset is zero.")
        for distance in [15.0, 35.0, 0.0] {
            let group = try ExplodedViewLayout.Group(name: "Plate", bodyIDs: [body.id], direction: SIMD3(1, 0, 0), distance: distance)
            document.updateExplodedDraft(try .init(groups: [group]))
            document.camera.orbit(horizontal: 10, vertical: -4)
            viewport.update(increasedContrast: false, light: false, section: section)
            XCTAssertEqual(viewport.meshUploadCount, uploads)
            XCTAssertEqual(document.part.package.manifest, manifest)
            XCTAssertEqual(document.visibleGeometry.first?.scene.mesh.id, meshID)
        }
        document.closeExplodedEditor()
        XCTAssertEqual(document.camera, assembledCamera)
        viewport.update(increasedContrast: false, light: false, section: section)
        XCTAssertEqual(viewport.fittingSection, section); XCTAssertEqual(viewport.meshUploadCount, uploads)
    }

    func testBlueprintViewportControlsKeepLabelsAndLeadersClear() throws {
        let pane = CGRect(x: 200, y: 0, width: 260, height: 300)
        let trail = CGRect(x: 340, y: 228, width: 120, height: 60)
        let prompt = CGRect(x: 186, y: 249, width: 105, height: 39)
        let dimensions = CGRect(x: 343, y: 70, width: 100, height: 80), obstructions = [trail, prompt, dimensions]
        let size = CGSize(width: 110, height: 55), anchor = CGPoint(x: 316, y: 252)

        let preferred = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane))
        XCTAssertTrue(preferred.box.intersects(trail))
        let clear = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                     avoiding: obstructions))
        XCTAssertTrue(pane.contains(clear.box))
        let reserved = BlueprintCalloutPlacement.obstructionClearances(obstructions)
        XCTAssertFalse(reserved.contains(where: clear.box.intersects))
        for i in 0...20 {
            let t = CGFloat(i) / 20
            let point = CGPoint(x: anchor.x + (clear.contact.x - anchor.x) * t, y: anchor.y + (clear.contact.y - anchor.y) * t)
            XCTAssertFalse(reserved.contains { $0.contains(point) })
        }
        let coveredAnchor = CGPoint(x: trail.midX, y: trail.midY)
        XCTAssertNil(BlueprintCalloutPlacement.resolve(anchor: coveredAnchor, boxSize: size, in: pane, avoiding: obstructions))
    }

    @MainActor func testBlueprintRoundCalloutUsesAnotherVisibleRimSampleWhenCovered() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 16))]))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let body = try firstBody(in: history), mesh = body.scene.mesh
        let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 8) < 1e-7 })
        let pick = SceneDocument.Pick(kind: .edge, version: body.version, key: mesh.edgeReferences[rim.key] ?? "",
                                      meshOrdinal: rim.key)
        let selection = try XCTUnwrap(BlueprintDiameterSelection(pick: pick, body: body))
        let resolved = await selection.callout(using: service), callout = try XCTUnwrap(resolved)
        var camera = Camera()
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 480, height: 360)
        func lens(avoiding frames: [CGRect] = []) throws -> BlueprintProjection {
            try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2, avoiding: frames))
        }
        let clean = try lens()
        let original = try XCTUnwrap(callout.visiblePoint(in: clean, on: body.version, bodies: [body]))
        let overlay = CGRect(x: original.x - 12, y: original.y - 12, width: 24, height: 24)
        let obstructed = try lens(avoiding: [overlay])
        let alternate = try XCTUnwrap(callout.visiblePoint(in: obstructed, on: body.version, bodies: [body]))
        XCTAssertNotEqual(alternate, original); XCTAssertFalse(overlay.insetBy(dx: -4, dy: -4).contains(alternate))
        let hit = try XCTUnwrap(obstructed.pick(at: alternate, kind: .edge, in: [body], radius: 0.05))
        XCTAssertEqual(hit.meshOrdinal, rim.key)
        XCTAssertNil(try callout.visiblePoint(in: lens(avoiding: [clean.pane]), on: body.version, bodies: [body]))
    }

    @MainActor func testCloseUpBlueprintReusesItsRefinementAcrossAnOrbit() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 16))]))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let document = try await saveAndOpenDocument(history, named: "Blueprint cylinder.maccad")
        let body = try XCTUnwrap(document.visibleGeometry.first), size = CGSize(width: 800, height: 800)
        var camera = Camera()
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)

        func density() -> Double { camera.orthographicPointsPerMillimeter(in: size, aspect: 1) }
        func request(canRefine: Bool = true) -> ViewportDetailCache.Request {
            ViewportDetailCache.request(for: [body], enabled: true, canRefine: canRefine, pixelsPerMillimeter: density())
        }
        func zoom(toDensity target: Double) {
            camera.zoom(Float(log(target / density())), anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        }
        XCTAssertEqual(request().level, .medium)
        zoom(toDensity: 60)
        let fineRequest = request()
        XCTAssertEqual(fineRequest.level, .fine); XCTAssertEqual(fineRequest.sources, [body.scene.mesh.id])
        camera.orbit(horizontal: 42, vertical: -16)
        XCTAssertEqual(request(), fineRequest); XCTAssertNil(request(canRefine: false).level)

        let initialCache = ViewportDetailCache()
        let cached = try await initialCache.refining([body], to: .fine, using: service)
        let fineCache = try XCTUnwrap(cached), refined = try XCTUnwrap(fineCache.meshes[body.scene.mesh.id])
        XCTAssertNotEqual(refined.id, body.scene.mesh.id)
        let duplicate = try await fineCache.refining([body], to: .fine, using: service)
        XCTAssertNil(duplicate, "An unchanged detail request reuses the completed mesh.")

        document.camera = camera
        let revision = document.part.package.manifest.revision, viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5)
        let uploads = viewport.meshUploadCount
        XCTAssertGreaterThan(uploads, 0)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, refinements: fineCache.meshes)
        XCTAssertEqual(viewport.meshUploadCount, uploads + 1)
        camera.orbit(horizontal: -25, vertical: 12)
        document.camera = camera
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, refinements: fineCache.meshes)
        XCTAssertEqual(viewport.meshUploadCount, uploads + 1)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.visibleGeometry.first?.scene.mesh.id, body.scene.mesh.id)

        zoom(toDensity: 180)
        XCTAssertEqual(request().level, .extraFine)
        // A tightly framed or very high density viewport can enlarge even the
        // extra-fine tessellation error to a visible pixel.
        let captureDensity = 1_200.0
        let closeRequest = ViewportDetailCache.request(for: [body], enabled: true, canRefine: true,
                                                       pixelsPerMillimeter: captureDensity)
        let prepared = try await fineCache.refining([body], to: XCTUnwrap(closeRequest.level), using: service)
        let closeMesh = try XCTUnwrap(prepared?.meshes[body.scene.mesh.id])
        let rim = try XCTUnwrap(closeMesh.circularEdges.first)
        let edge = try XCTUnwrap(closeMesh.edges.first { $0.key == rim.key })
        XCTAssertEqual(closeMesh.edgeReferences, refined.edgeReferences)
        XCTAssertGreaterThan(edge.displayIndices.count, 2)
        var worstDeviation = 0.0
        closeMesh.forEachDisplaySegment(of: edge) { a, b in
            let deviation = abs(rim.radius - simd_distance((a + b) / 2, rim.center))
            worstDeviation = max(worstDeviation, deviation * captureDensity)
        }
        XCTAssertLessThan(worstDeviation, 0.5, "The magnified arc must track the true rim within half a pixel.")
        zoom(toDensity: 8)
        XCTAssertNil(request().level)
    }

    @MainActor func testMetalDrawProducesSolidPixels() async throws {
        let box = try await geometry.box(width: 60, depth: 40, height: 25), scene = try await geometry.scene(for: box)
        let renderer = try ViewportRenderer()
        try renderer.setMesh(scene.mesh)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = 256, target = try ViewportPixelTarget(device: renderer.device, size: size)
        func render(split: Double? = nil, section: ViewportSection? = nil, light: Bool = false) async throws -> [UInt8] {
            try await target.render(renderer, camera: camera, split: split, section: section, light: light)
        }
        func assertLenses(_ pixels: [UInt8], shaded: [UInt8], blueprint: [UInt8], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue((0..<size).allSatisfy { row in
                let left = row * size * 4, divider = left + size * 2, right = left + size * 4
                return pixels[left..<divider] == shaded[left..<divider] && pixels[divider..<right] == blueprint[divider..<right]
            }, "Each half must match its own full-frame projection at the divider.", file: file, line: line)
        }
        let pixels = try await render()
        let solidPixels = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 1] > 60 }.count
        XCTAssertGreaterThan(solidPixels, 3_000, "The OCCT solid must appear in the Metal color buffer.")
        XCTAssertLessThan(solidPixels, size * size - 3_000, "The fitted camera must leave visible background.")
        let center = (size / 2 * size + size / 2) * 4
        XCTAssertGreaterThan(pixels[center + 1], 60, "The fitted solid must cover the viewport center.")
        camera.interpolateProjection(to: .perspective, from: 0, progress: 0.5)
        let midpoint = try await render(), midpointSplit = try await render(split: 0.5)
        camera.projection = .perspective
        let perspective = try await render(), perspectiveSplit = try await render(split: 0.5)
        XCTAssertNotEqual(midpoint, pixels); XCTAssertNotEqual(midpoint, perspective)
        XCTAssertGreaterThan(midpoint[center + 1], 60)
        camera.projection = .orthographic
        let blueprint = try await render(split: 0.5)
        assertLenses(midpointSplit, shaded: midpoint, blueprint: blueprint)
        assertLenses(perspectiveSplit, shaded: perspective, blueprint: blueprint)
        XCTAssertEqual(blueprint[center - 4], pixels[center - 4], "Shaded pixels stay unchanged at the left of the divider.")
        XCTAssertNotEqual(blueprint[center], pixels[center], "The Blueprint lens uses flat drafting colors.")
        let changed = stride(from: 0, to: pixels.count, by: 4).filter { blueprint[$0] != pixels[$0] }
        XCTAssertGreaterThan(changed.count, 1_000)
        XCTAssertTrue(changed.allSatisfy { ($0 / 4) % size >= size / 2 })

        try renderer.setMeshes([scene.mesh], colors: [SIMD3(0.72, 0.20, 0.25)])
        let imported = try await render(), importedBlueprint = try await render(split: 0.5)
        XCTAssertGreaterThan(imported[center + 2], imported[center])
        var materialSamples: Set<[UInt8]> = []
        for preset in [BodyAppearancePreset.plastic, .steel, .aluminum] {
            renderer.bodyAppearance.presets = [0: preset]
            let material = try await render(), materialSplit = try await render(split: 0.5)
            let sample = Array(material[center..<center + 4])
            XCTAssertNotEqual(sample, Array(imported[center..<center + 4]))
            materialSamples.insert(sample)
            assertLenses(materialSplit, shaded: material, blueprint: importedBlueprint)
        }
        XCTAssertEqual(materialSamples.count, 3)
        let originalAngles = camera.angles
        camera.angles = SIMD2(1, 1)
        renderer.bodyAppearance.presets = [0: .steel]
        let brightSteel = try await render()
        camera.angles.x += .pi
        let matteAngle = try await render()
        XCTAssertGreaterThan(Int(brightSteel[center + 2]), Int(matteAngle[center + 2]) + 25)
        renderer.bodyAppearance.presets = [0: .default]
        camera.angles = originalAngles
        let restored = try await render()
        XCTAssertEqual(restored, imported)
        renderer.bodyAppearance = .init()
        try renderer.setMesh(scene.mesh)

        renderer.bodyAppearance = .init(tools: IndexSet(integer: 0), showingRoles: true)
        let toolPixels = try await render()
        XCTAssertGreaterThan(toolPixels[center + 2], toolPixels[center])
        let toolBlueprint = try await render(split: 0.5)
        XCTAssertEqual(Array(toolBlueprint[center..<center + 4]), Array(blueprint[center..<center + 4]))
        renderer.bodyAppearance = .init(changedBodies: IndexSet(integer: 0))
        let preview = try await render()
        XCTAssertGreaterThan(preview[center + 2], preview[center])
        renderer.bodyAppearance = .init()
        let originalColors = try await render()
        XCTAssertEqual(originalColors, pixels)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        let pick = try XCTUnwrap(ViewportPick.find(point: SIMD2(128, 128), size: CGSize(width: size, height: size),
                                                    camera: camera, bodies: [body], kind: .face, target: nil))
        try renderer.setSelection([pick], in: [body], light: false, increasedContrast: false)
        let selected = try await render()
        XCTAssertGreaterThan(selected[center], selected[center + 2] + 80)
        try renderer.setSelection([], in: [], light: false, increasedContrast: false)
        camera.angles = Camera.Orientation.top.angles
        let plane = ViewportSection(axis: .z, offset: 12, keepPositive: false)
        let sliced = try await geometry.section(of: box, origin: plane.origin, normal: plane.normal)
        let cap = try XCTUnwrap(sliced)
        try renderer.setSection(ViewportSectionGeometry(surfaces: [.init(body: body.version, surface: cap)]))
        let normal = try await render(), section = try await render(split: 0.5, section: plane)
        XCTAssertEqual(Array(section[center - 4..<center]), Array(normal[center - 4..<center]))
        XCTAssertGreaterThan(section[center + 2], section[center] + 40, "The exact cut face should render in ochre.")
        renderer.focusedSectionBody = body.version
        let focusedSection = try await render(split: 0.5, section: plane)
        XCTAssertGreaterThan(focusedSection[center], focusedSection[center + 2] + 40)
        XCTAssertTrue((0..<size).allSatisfy { row in
            let start = row * size * 4
            return focusedSection[start..<start + size * 2] == section[start..<start + size * 2]
        }, "Focusing a cut must leave the shaded pane alone.")
        renderer.focusedSectionBody = BodyVersion(CADID(), CADID())
        let staleFocus = try await render(split: 0.5, section: plane)
        XCTAssertEqual(staleFocus, section)
        renderer.focusedSectionBody = nil
        camera.projection = .perspective
        let perspectiveSection = try await render(split: 0.5, section: plane), uncutPerspective = try await render()
        assertLenses(perspectiveSection, shaded: uncutPerspective, blueprint: section)
        camera.projection = .orthographic
        try renderer.setSection(nil)
        let clippedAway = try await render(section: ViewportSection(axis: .z, offset: -5, keepPositive: false))
        XCTAssertEqual(clippedAway[center..<center + 4], clippedAway[0..<4])
        let foreground = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        try renderer.setMeshes([scene.mesh, scene.mesh], colors: [SIMD3(0.72, 0.2, 0.25), SIMD3(0.2, 0.72, 0.25)])
        let overlap = try await render()
        XCTAssertGreaterThan(overlap[center + 1], overlap[center + 2], "The visible body's own color should win the equal-depth tie.")
        renderer.bodyAppearance = .init(changedBodies: IndexSet(integer: 0))
        let obscuredPreview = try await render()
        XCTAssertEqual(obscuredPreview[center..<center + 4], overlap[center..<center + 4])
        renderer.bodyAppearance = .init()
        let probe = SIMD2<Float>(128, 128), dimensions = CGSize(width: size, height: size)
        let obscured = try XCTUnwrap(ViewportPick.find(point: probe, size: dimensions, camera: camera,
                                                       bodies: [body], kind: .face, target: nil))
        try renderer.setSelection([obscured], in: [body, foreground], light: false, increasedContrast: false)
        let obscuredSelection = try await render()
        XCTAssertEqual(obscuredSelection[center..<center + 4], overlap[center..<center + 4])
        let exposed = try XCTUnwrap(ViewportPick.find(point: probe, size: dimensions, camera: camera,
                                                     bodies: [body, foreground], kind: .face, target: nil))
        try renderer.setSelection([exposed], in: [body, foreground], light: false, increasedContrast: false)
        let exposedSelection = try await render()
        XCTAssertNotEqual(exposedSelection[center..<center + 4], overlap[center..<center + 4])
        let shifted = try await geometry.transform(box, by: .init(translation: SIMD3(75, 0, 0)))
        let rightScene = try await geometry.scene(for: shifted)
        camera.fit(minimum: scene.properties.minimum, maximum: rightScene.properties.maximum)
        try renderer.setMeshes([scene.mesh, rightScene.mesh], colors: [SIMD3(0.2, 0.72, 0.25), SIMD3(0.19, 0.52, 0.8)])
        try renderer.setSelection([], in: [], light: false, increasedContrast: false)
        func pixel(at properties: SolidProperties) -> Range<Int> {
            let world = SIMD3<Float>((properties.minimum + properties.maximum) * 0.5)
            let p = camera.matrix(aspect: 1) * SIMD4(world, 1), x = Int((p.x / p.w + 1) * Float(size) / 2)
            let y = Int((1 - p.y / p.w) * Float(size) / 2), index = (y * size + x) * 4
            return index..<index + 4
        }
        let stockPixel = pixel(at: scene.properties), resultPixel = pixel(at: rightScene.properties)
        for split: Double? in [nil, 0.5] {
            renderer.bodyAppearance = .init()
            let original = try await render(split: split)
            renderer.bodyAppearance = .init(changedBodies: IndexSet(integer: 1))
            let result = try await render(split: split)
            XCTAssertEqual(result[stockPixel], original[stockPixel])
            XCTAssertNotEqual(result[resultPixel], original[resultPixel])
            XCTAssertGreaterThan(result[resultPixel.lowerBound + 2], result[resultPixel.lowerBound])
        }
        let thinSolid = try await geometry.box(width: 0.001, depth: 0.02, height: 0.03)
        let nearThin = try await geometry.scene(for: thinSolid)
        let translatedThin = try await geometry.transform(thinSolid, by: .init(translation: SIMD3(90_000, 0, 0)))
        let farThin = try await geometry.scene(for: translatedThin)
        camera.angles = Camera.Orientation.isometric.angles
        camera.projection = .perspective
        renderer.bodyAppearance = .init()
        try renderer.setMesh(nearThin.mesh)
        camera.fit(minimum: nearThin.properties.minimum, maximum: nearThin.properties.maximum)
        let nearThinPixels = try await render(split: 0.5)
        try renderer.setMeshes([nearThin.mesh, farThin.mesh])
        camera.fit(minimum: farThin.properties.minimum, maximum: farThin.properties.maximum)
        let farThinPixels = try await render(split: 0.5)
        XCTAssertGreaterThan(stride(from: 0, to: nearThinPixels.count, by: 4).filter { nearThinPixels[$0 + 1] > 35 }.count,
                             3_000, "The near render must contain visible solid geometry.")
        assertLenses(farThinPixels, shaded: nearThinPixels, blueprint: nearThinPixels)
        camera.orbit(horizontal: 14, vertical: -12)
        let orbited = try await render(split: 0.5)
        XCTAssertTrue(orbited != farThinPixels, "The translated mesh remains drawable with the same buffers after orbiting.")
        // The slot is part of one wide solid. Rebasing only by the solid's
        // midpoint would round its two X coordinates to the same Float32 value.
        let wideStock = try await geometry.box(width: 90_000, depth: 0.02, height: 1)
        let smallCutter = try await geometry.box(width: 0.001, depth: 0.008, height: 1.02)
        let slotTool = try await geometry.transform(smallCutter, by: .init(translation: SIMD3(89_999.988, 0.006, -0.01)))
        let slottedStock = try await geometry.cut(wideStock, with: [slotTool])
        let wideMesh = try await geometry.mesh(for: wideStock)
        let slottedMesh = try await geometry.mesh(for: slottedStock)
        camera.angles = Camera.Orientation.top.angles
        camera.projection = .perspective
        camera.fit(minimum: SIMD3(89_999.9875, 0.005, 1), maximum: SIMD3(89_999.9895, 0.015, 1))
        try renderer.setMesh(wideMesh)
        let uncutWidePixels = try await render(split: 0.5)
        try renderer.setMesh(slottedMesh)
        let slottedWidePixels = try await render(split: 0.5)
        renderer.bodyAppearance = .init(changedBodies: IndexSet(integer: 0))
        let slotPreview = try await render(split: 0.5), background = clippedAway[0..<4]
        for side in [-1, 1] {
            let open = center + side * 5 * 4, material = center + side * 20 * 4
            XCTAssertNotEqual(uncutWidePixels[open..<open + 4], background)
            XCTAssertEqual(slottedWidePixels[open..<open + 4], background)
            XCTAssertEqual(slotPreview[open..<open + 4], background)
            XCTAssertNotEqual(slottedWidePixels[material..<material + 4], background)
            XCTAssertEqual(slottedWidePixels[material..<material + 4], uncutWidePixels[material..<material + 4])
            XCTAssertNotEqual(slotPreview[material..<material + 4], slottedWidePixels[material..<material + 4])
        }
        // The sphere's visible outline has no corresponding B-rep feature edge.
        let axis = SketchEntity(.line(Point2(0, -25), Point2(0, 25)), construction: true)
        let semicircle = SketchEntity(.arc(center: .zero, radius: 25, startAngle: -.pi / 2, sweep: .pi))
        let diameter = SketchEntity(.line(Point2(0, 25), Point2(0, -25)))
        let sphereProfile = SketchDraft(entities: [axis, semicircle, diameter])
        let spheres = try await geometry.revolve(sphereProfile, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let sphere = try XCTUnwrap(spheres.first?.solid), sphereScene = try await geometry.scene(for: sphere)
        XCTAssertFalse(sphereScene.mesh.edges.contains { $0.role == .feature })
        try renderer.setMesh(sphereScene.mesh)
        renderer.bodyAppearance = .init()
        camera = Camera()
        camera.fit(minimum: sphereScene.properties.minimum, maximum: sphereScene.properties.maximum)
        func matches(_ pixels: [UInt8], at offset: Int, rgb: SIMD3<Int>) -> Bool {
            abs(Int(pixels[offset + 2]) - rgb.x) <= 1 && abs(Int(pixels[offset + 1]) - rgb.y) <= 1
                && abs(Int(pixels[offset]) - rgb.z) <= 1
        }
        func inkPixels(_ pixels: [UInt8], rgb: SIMD3<Int>) -> [Int] {
            (0..<size * size).filter { $0 % size >= size / 2 && matches(pixels, at: $0 * 4, rgb: rgb) }
        }
        let sphereShaded = try await render(), sphereBlueprint = try await render(split: 0.5)
        let darkInk = SIMD3(122, 191, 230), outline = inkPixels(sphereBlueprint, rgb: darkInk)
        XCTAssertGreaterThan(outline.count, 80, "A smooth sphere needs visible ink along its projected contour.")
        XCTAssertTrue(outline.allSatisfy { pixel in
            let x = pixel % size, y = pixel / size
            return (max(0, y - 3)...min(size - 1, y + 3)).contains { row in
                (max(0, x - 3)...min(size - 1, x + 3)).contains { column in
                    let adjacent = (row * size + column) * 4
                    return sphereShaded[adjacent..<(adjacent + 4)] == background
                }
            }
        }, "Only pixels within the silhouette stroke and its antialiasing fringe receive ink.")
        XCTAssertTrue((0..<size).allSatisfy { row in
            let start = row * size * 4, left = start..<(start + size * 2)
            return sphereBlueprint[left] == sphereShaded[left]
        }, "The shaded pane stays unchanged.")
        let darkPaper = SIMD3(20, 36, 51)
        for row in (size / 2 - 15)...(size / 2 + 15) {
            let atDivider = (row * size + size / 2) * 4
            XCTAssertTrue(matches(sphereBlueprint, at: atDivider, rgb: darkPaper), "The divider is not a solid boundary.")
        }
        let lightBlueprint = try await render(split: 0.5, light: true)
        XCTAssertGreaterThan(inkPixels(lightBlueprint, rgb: SIMD3(33, 79, 135)).count, 80)
        camera.angles = Camera.Orientation.top.angles
        let sphereCut = ViewportSection(axis: .z, offset: 0, keepPositive: false)
        let cutSphere = try await geometry.section(of: sphere, origin: sphereCut.origin, normal: sphereCut.normal)
        try renderer.setSection(ViewportSectionGeometry(surfaces: [.init(body: body.version, surface: XCTUnwrap(cutSphere))]))
        let sphereSection = try await render(split: 0.5, section: sphereCut)
        XCTAssertGreaterThan(sphereSection[center + 2], sphereSection[center] + 40, "The native section cap keeps its hatch.")
        XCTAssertTrue(inkPixels(sphereSection, rgb: darkInk).isEmpty, "Section uses its own outlines.")
    }

    @MainActor func testBlueprintSmallDetailsKeepAntialiasedPointWidthsAtFitAndCloseZoom() async throws {
        let service = geometry, stock = try await service.box(width: 60, depth: 40, height: 6)
        let slotStart = Point2(16, 11), slotEnd = Point2(39, 19), slotVector = slotEnd - slotStart
        let slotOffset = simd_normalize(Point2(-slotVector.y, slotVector.x)) * 0.4
        let slot = SketchDraft.polygon([slotStart + slotOffset, slotEnd + slotOffset,
                                        slotEnd - slotOffset, slotStart - slotOffset])
        let pocketCenter = Point2(38, 29), pocketRadius = 1.35
        let pocket = SketchDraft(entities: [.init(.circle(center: pocketCenter, radius: pocketRadius))])
        let cuttingFrame = SketchFrame(.xy).offsetAlongNormal(by: 4)
        let slotTools = try await service.extrude(slot, frame: cuttingFrame, distance: 3)
        let pocketTools = try await service.extrude(pocket, frame: cuttingFrame, distance: 3)
        let body = try await service.cut(stock, with: (slotTools + pocketTools).map(\.solid))
        let scene = try await service.scene(for: body), renderer = try ViewportRenderer()
        try renderer.setMesh(scene.mesh)

        var fit = Camera()
        fit.angles = Camera.Orientation.top.angles
        fit.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let points = 320, viewport = CGSize(width: 320, height: 320)
        var close = fit
        close.zoom(log(1.65), anchoredAt: CGPoint(x: viewport.width / 2, y: viewport.height / 2), in: viewport)
        let fitDensity = fit.orthographicPointsPerMillimeter(in: viewport, aspect: 1)
        let closeDensity = close.orthographicPointsPerMillimeter(in: viewport, aspect: 1)
        XCTAssertEqual(closeDensity / fitDensity, 1.65, accuracy: 0.001)
        let split = 0.18
        let paperGreen: UInt8 = 36, silhouetteGreen: UInt8 = 191

        func point(_ p: Point2, camera: Camera, pixels: Int) throws -> Point2 {
            let size = CGSize(width: pixels, height: pixels)
            let matrix = camera.matrix(aspect: 1, projection: .orthographic, relativeTo: camera.center)
            let world = SIMD3<Double>(p.x, p.y, 6)
            let location = try XCTUnwrap(camera.screenPoint(world, matrix: matrix, size: size))
            let interior = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
            return try XCTUnwrap(interior.contains(location) ? Point2(location.x, location.y) : nil,
                                  "The projected fixture probe must be inside the drawable.")
        }

        func green(_ image: [UInt8], x: Int, y: Int, width: Int) -> UInt8 { image[(y * width + x) * 4 + 1] }
        func ink(_ value: UInt8) -> Double {
            max(0, Double(value) - Double(paperGreen)) / Double(silhouetteGreen - paperGreen)
        }

        func stroke(_ image: [UInt8], start: Point2, end: Point2, scale: Int, pixels: Int,
                    stripHalfWidth: Double) -> (width: Double, levels: Set<UInt8>) {
            let padding = stripHalfWidth * Double(scale), length = simd_distance(start, end)
            let direction = (end - start) / length, normal = Point2(-direction.y, direction.x)
            let xRange = Int(floor(min(start.x, end.x) - padding))...Int(ceil(max(start.x, end.x) + padding))
            let yRange = Int(floor(min(start.y, end.y) - padding))...Int(ceil(max(start.y, end.y) + padding))
            var coverage = 0.0, levels: Set<UInt8> = []
            for y in yRange {
                for x in xRange {
                    let offset = Point2(Double(x) + 0.5, Double(y) + 0.5) - start
                    let advance = simd_dot(offset, direction)
                    guard advance >= 0, advance < length, abs(simd_dot(offset, normal)) <= padding else { continue }
                    let value = green(image, x: x, y: y, width: pixels)
                    if value > paperGreen + 5 { levels.insert(value) }
                    coverage += ink(value)
                }
            }
            return (coverage / (length * Double(scale)), levels)
        }

        var widths: [Double] = []
        // Force the same single-sample path used by UHD PNGs on a small target.
        for (scale, multisampling) in [(1, true), (2, true), (1, false), (2, false)] {
            let pixels = points * scale
            let target = try ViewportPixelTarget(device: renderer.device, size: pixels, multisampling: multisampling)
            for camera in [fit, close] {
                let image = try await target.render(renderer, camera: camera, split: split, scale: scale)
                let start = try point(slotStart + slotOffset + slotVector * 0.22, camera: camera, pixels: pixels)
                let end = try point(slotEnd + slotOffset - slotVector * 0.22, camera: camera, pixels: pixels)
                let slotWall = stroke(image, start: start, end: end, scale: scale, pixels: pixels, stripHalfWidth: 1.4)
                widths.append(slotWall.width)
                XCTAssertGreaterThan(slotWall.levels.count, 2, "A diagonal slot wall needs partial-coverage samples.")
                XCTAssertGreaterThan(slotWall.width, 0.57, "The narrow-slot wall stays legible at \(scale)× backing scale.")
                XCTAssertLessThan(slotWall.width, 1.1, "The narrow-slot wall remains a fine stroke.")
                let otherStart = try point(slotStart - slotOffset + slotVector * 0.22, camera: camera, pixels: pixels)
                let otherEnd = try point(slotEnd - slotOffset - slotVector * 0.22, camera: camera, pixels: pixels)
                let otherWall = stroke(image, start: otherStart, end: otherEnd, scale: scale, pixels: pixels, stripHalfWidth: 1.4)
                XCTAssertEqual(otherWall.width, slotWall.width, accuracy: 0.18)
                let gap = simd_distance(start, otherStart) / Double(scale)
                XCTAssertEqual(gap, 0.8 * camera.orthographicPointsPerMillimeter(in: viewport, aspect: 1), accuracy: 0.001)
                let centerBand = stroke(image, start: (start + otherStart) / 2, end: (end + otherEnd) / 2,
                                        scale: scale, pixels: pixels, stripHalfWidth: 0.45)
                XCTAssertLessThan(centerBand.width, min(slotWall.width, otherWall.width) * 0.20,
                                  "A narrow slot needs a clear band between its two edge strokes.")
                if camera.scale < fit.scale {
                    XCTAssertTrue(centerBand.levels.isEmpty, "The middle of the enlarged slot resolves to paper.")
                }

                let outerStart = try point(Point2(22, 40), camera: camera, pixels: pixels)
                let outerEnd = try point(Point2(37, 40), camera: camera, pixels: pixels)
                let outline = stroke(image, start: outerStart, end: outerEnd, scale: scale, pixels: pixels, stripHalfWidth: 3)
                XCTAssertGreaterThan(outline.width, slotWall.width * 1.25, "Silhouettes carry more weight than interior edges.")

                let center = try point(pocketCenter, camera: camera, pixels: pixels)
                let rimPoint = try point(pocketCenter + Point2(pocketRadius, 0), camera: camera, pixels: pixels)
                let radius = simd_distance(center, rimPoint), fringe = 1.35 * Double(scale)
                var sectors = IndexSet(), rimLevels: Set<UInt8> = []
                let prefix = radius + fringe
                for y in Int(center.y - prefix)...Int(center.y + prefix) {
                    for x in Int(center.x - prefix)...Int(center.x + prefix) {
                        let delta = Point2(Double(x) + 0.5, Double(y) + 0.5) - center
                        guard abs(simd_length(delta) - radius) <= fringe else { continue }
                        let value = green(image, x: x, y: y, width: pixels)
                        if value > paperGreen + 5 {
                            let angle = atan2(delta.y, delta.x) + .pi
                            sectors.insert(Int(angle / (.pi / 4)) % 8)
                            rimLevels.insert(value)
                        }
                    }
                }
                XCTAssertEqual(sectors.count, 8, "The small circular rim remains visible around the opening.")
                XCTAssertGreaterThan(rimLevels.count, 2, "The small curved rim needs partial-coverage samples.")
                XCTAssertEqual(green(image, x: Int(center.x), y: Int(center.y), width: pixels), paperGreen)
            }

            let shaded = try await target.render(renderer, camera: fit)
            let divided = try await target.render(renderer, camera: fit, split: 0.5, scale: scale)
            let leftWidth = pixels / 2 * 4
            XCTAssertTrue((0..<pixels).allSatisfy { y in
                let row = y * pixels * 4
                return divided[row..<(row + leftWidth)] == shaded[row..<(row + leftWidth)]
            }, "Blueprint must never draw into the shaded pane.")
            let dividerOnPaper = try point(Point2(30, 32), camera: fit, pixels: pixels)
            XCTAssertEqual(green(divided, x: pixels / 2, y: Int(dividerOnPaper.y), width: pixels), paperGreen,
                           "The comparison boundary should not leave ink on a flat face.")

            var back = fit
            back.angles = Camera.Orientation.bottom.angles
            let obscured = try await target.render(renderer, camera: back, split: split, scale: scale)
            let backRim = try point(pocketCenter + Point2(pocketRadius, 0), camera: back, pixels: pixels)
            let backSlot = try point((slotStart + slotEnd) / 2 + slotOffset, camera: back, pixels: pixels)
            for sample in [backRim, backSlot] {
                let x = Int(sample.x), y = Int(sample.y)
                XCTAssertTrue((y - scale...y + scale).allSatisfy { row in
                    (x - scale...x + scale).allSatisfy { column in
                        green(obscured, x: column, y: row, width: pixels) == paperGreen
                    }
                }, "Hidden pocket and slot rims must stay behind the stock.")
            }
        }
        XCTAssertLessThan(try XCTUnwrap(widths.max()) - XCTUnwrap(widths.min()), 0.20,
                          "Stroke width is in screen points and does not depend on zoom or backing scale.")
    }

    @MainActor func testBlueprintFilletTangentKeepsItsWeightInSingleSampleExports() async throws {
        let service = geometry
        // Extruded sketch edges carry the persistent references required by Fillet.
        let profile = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(solids.first?.solid), mesh = try await service.mesh(for: stock)
        let edge = try mesh.edgeKey { $0.allSatisfy { abs($0.y) < 1e-7 && abs($0.z - 10) < 1e-7 } }
        let rounded = try await service.fillet(stock, edges: [edge], radius: 1), renderer = try ViewportRenderer()
        try renderer.setMesh(try await service.mesh(for: rounded))
        let join = SIMD3<Double>(30, 1, 10)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: join - SIMD3(repeating: 4), maximum: join + SIMD3(repeating: 4))
        for scale in [1, 2] {
            let pixels = 256 * scale
            let target = try ViewportPixelTarget(device: renderer.device, size: pixels, multisampling: false)
            func ink(_ image: [UInt8]) -> Double {
                var sum = 0.0
                for row in (pixels / 2 - 3 * scale)...(pixels / 2 + 3 * scale) {
                    let green = image[(row * pixels + pixels / 2) * 4 + 1]
                    sum += (Double(green) - 36) / (117 - 36)
                }
                return sum / Double(scale)
            }
            renderer.bodyAppearance.showsTangentEdges = false
            let hidden = try await target.render(renderer, camera: camera, split: 0.2, scale: scale)
            XCTAssertEqual(ink(hidden), 0)
            renderer.bodyAppearance.showsTangentEdges = true
            let visible = try await target.render(renderer, camera: camera, split: 0.2, scale: scale)
            XCTAssertEqual(ink(visible), 0.70, accuracy: 0.06, "The smooth join remains a fine stroke at both backing scales.")
        }
    }

    @MainActor func testBlueprintRefinedCountersinkStaysVisibleThroughOrbitAt2xBackingScale() async throws {
        let service = geometry
        let gallery = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples", isDirectory: true)
        let flange = gallery.appendingPathComponent("03 Steel Bolt-Circle Flange.maccad", isDirectory: true)
        let package = try await NativePackage.open(flange)
        let body = try firstBody(in: await makeHistory(geometry: service).prepareOpen(package))
        let original = body.scene.mesh, top = body.scene.properties.maximum.z
        let bottom = body.scene.properties.minimum.z, mouth = SIMD3<Double>(22, 0, top)
        let bore = SIMD3<Double>(mouth.x, mouth.y, bottom), pixels = 640, scale = 2, openLens = 0.12
        let size = CGSize(width: pixels, height: pixels), center = CGPoint(x: size.width / 2, y: size.height / 2)
        let paperGreen: UInt8 = 36
        let renderer = try ViewportRenderer(), target = try ViewportPixelTarget(device: renderer.device, size: pixels)

        func cameraRequest(_ camera: Camera) -> ViewportDetailCache.Request {
            ViewportDetailCache.request(for: [body], enabled: true, canRefine: true,
                                        pixelsPerMillimeter: camera.orthographicPointsPerMillimeter(in: size, aspect: 1))
        }
        func projected(_ world: SIMD3<Double>, camera: Camera) throws -> CGPoint {
            let matrix = camera.matrix(aspect: 1, projection: .orthographic, relativeTo: camera.center)
            return try XCTUnwrap(camera.screenPoint(world, matrix: matrix, size: size))
        }
        func greenNear(_ world: SIMD3<Double>, in image: [UInt8], camera: Camera, divider: Int) throws -> [UInt8] {
            let point = try projected(world, camera: camera), x = Int(point.x), y = Int(point.y)
            guard x >= divider + 2, x < pixels - 2, y >= 2, y < pixels - 2 else {
                XCTFail("The rim probe must be inside the Blueprint pane.")
                return []
            }
            return (y - 2...y + 2).flatMap { row in
                (x - 2...x + 2).map { column in image[(row * pixels + column) * 4 + 1] }
            }
        }
        func checkRim(at worldCenter: SIMD3<Double>, radius: Double, in image: [UInt8],
                      camera: Camera, split: Double, visible: Bool) throws {
            let divider = try XCTUnwrap(ViewportDivider(split, drawableWidth: pixels)).column
            for sector in 0..<12 {
                let angle = Double(sector) * .pi / 6
                let sample = worldCenter + SIMD3(radius * cos(angle), radius * sin(angle), 0)
                let values = try greenNear(sample, in: image, camera: camera, divider: divider)
                if visible {
                    XCTAssertTrue(values.contains { $0 > 80 }, "Missing rim ink in sector \(sector) at camera \(camera.angles).")
                } else {
                    XCTAssertEqual(Set(values), Set([paperGreen]), "The underside must occlude the countersink entrance.")
                }
            }
        }

        var fit = Camera()
        fit.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        fit.angles = Camera.Orientation.top.angles
        XCTAssertNil(cameraRequest(fit).level)
        try renderer.setMesh(original)
        let fitted = try await target.render(renderer, camera: fit, split: 0.5, scale: scale)
        try checkRim(at: mouth, radius: 4, in: fitted, camera: fit, split: 0.5, visible: true)

        var close = fit
        let focus = (mouth + bore) / 2, framing = SIMD3<Double>(24, 24, 12)
        close.fit(minimum: focus - framing, maximum: focus + framing)
        let initialDensity = close.orthographicPointsPerMillimeter(in: size, aspect: 1)
        close.zoom(Float(log(54 / initialDensity)), anchoredAt: center, in: size)
        let request = cameraRequest(close)
        XCTAssertEqual(request.level, .fine)
        let prepared = try await ViewportDetailCache().refining([body], to: XCTUnwrap(request.level), using: service)
        let refined = try XCTUnwrap(try XCTUnwrap(prepared).meshes[original.id])
        let entrance = try XCTUnwrap(refined.circularEdges.first { rim in
            abs(rim.radius - 4) < 1e-8 && simd_distance(refined.worldPoint(rim.center), mouth) < 1e-8
        })
        let edge = try XCTUnwrap(refined.edges.first { $0.key == entrance.key })
        let originalEdge = try XCTUnwrap(original.edges.first { $0.key == edge.key })
        XCTAssertGreaterThan(edge.displayIndices.count, originalEdge.displayIndices.count)
        let rimKey = try XCTUnwrap(original.edgeReferences[edge.key])
        XCTAssertEqual(refined.edgeReferences[edge.key], rimKey)
        func undirected(_ a: UInt32, _ b: UInt32) -> SIMD2<UInt32> { SIMD2(min(a, b), max(a, b)) }
        var triangleSides: Set<SIMD2<UInt32>> = []
        for index in stride(from: 0, to: refined.indices.count, by: 3) {
            let a = refined.indices[index], b = refined.indices[index + 1], c = refined.indices[index + 2]
            triangleSides.formUnion([undirected(a, b), undirected(b, c), undirected(c, a)])
        }
        let wire = refined.edgeDisplayIndices[edge.displayIndices]
        XCTAssertTrue(zip(wire, wire.dropFirst()).allSatisfy { triangleSides.contains(undirected($0.0, $0.1)) })
        try renderer.setMesh(refined)

        let initialAngles = SIMD2<Float>(-.pi / 2, .pi / 2), finalAngles = SIMD2<Float>(-0.65, .pi * 0.44)
        var previous: [UInt8]?
        for step in 0...5 {
            close.angles = Camera.turn(from: initialAngles, to: finalAngles, progress: Float(step) / 5)
            XCTAssertEqual(cameraRequest(close), request)
            let image = try await target.render(renderer, camera: close, split: openLens, scale: scale)
            if let previous { XCTAssertFalse(image == previous, "Every camera step should reach the Metal output.") }
            previous = image
            try checkRim(at: mouth, radius: 4, in: image, camera: close, split: openLens, visible: true)
        }

        close.angles = Camera.Orientation.bottom.angles
        let underside = try await target.render(renderer, camera: close, split: openLens, scale: scale)
        try checkRim(at: mouth, radius: 4, in: underside, camera: close, split: openLens, visible: false)
        try checkRim(at: bore, radius: 2, in: underside, camera: close, split: openLens, visible: true)

        close.angles = Camera.Orientation.top.angles
        let shaded = try await target.render(renderer, camera: close, scale: scale)
        let clipped = try await target.render(renderer, camera: close, split: 0.5, scale: scale)
        XCTAssertTrue((0..<pixels).allSatisfy { y in
            let start = y * pixels * 4, end = start + pixels / 2 * 4
            return shaded[start..<end] == clipped[start..<end]
        }, "Moving the divider across the rim must preserve the shaded pixels on its left.")
        for angle in [-Double.pi / 3, 0, Double.pi / 3] {
            let onRim = mouth + SIMD3(4 * cos(angle), 4 * sin(angle), 0)
            let values = try greenNear(onRim, in: clipped, camera: close, divider: pixels / 2)
            XCTAssertTrue(values.contains { $0 > 80 }, "The remaining half of the clipped rim must stay readable.")
        }
        let solidAtDivider = try projected(mouth + SIMD3(0, 5, 0), camera: close)
        let probe = (Int(solidAtDivider.y) * pixels + pixels / 2) * 4
        XCTAssertEqual(clipped[probe + 1], paperGreen, "Clipping the plate at the divider must not create an ink edge.")
    }

    @MainActor func testBlueprintRoundedEnclosureRimsStayDistinctAcrossZoomAndOrbit() async throws {
        let service = geometry
        let gallery = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples", isDirectory: true)
        let enclosure = gallery.appendingPathComponent("04 Rounded Aluminum Enclosure.maccad", isDirectory: true)
        let package = try await NativePackage.open(enclosure)
        let body = try firstBody(in: await makeHistory(geometry: service).prepareOpen(package))
        let original = body.scene.mesh, top = body.scene.properties.maximum.z, corner = SIMD3<Double>(76, 46, top)
        let renderer = try ViewportRenderer()
        let points = 320, size = CGSize(width: points, height: points), openLens = 0.08
        let paperGreen: UInt8 = 36
        let radii = [5.0, 8.0]
        let keys = try radii.map { radius in
            let edge = try XCTUnwrap(original.circularEdges.first {
                abs($0.radius - radius) < 1e-7 && simd_distance(original.worldPoint($0.center), corner) < 1e-7
            })
            return try XCTUnwrap(original.edgeReferences[edge.key])
        }
        var fit = Camera()
        fit.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        fit.angles = Camera.Orientation.top.angles
        var close = fit
        let focus = corner + SIMD3(4, 4, -1), framing = SIMD3<Double>(repeating: 10)
        close.fit(minimum: focus - framing, maximum: focus + framing)
        let density = close.orthographicPointsPerMillimeter(in: size, aspect: 1)
        close.zoom(Float(log(27 / density)), anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)

        func onLip(_ radius: Double, sector: Int) -> SIMD3<Double> {
            let angle = Double(sector) * .pi / 12
            return corner + SIMD3(radius * cos(angle), radius * sin(angle), 0)
        }

        for scale in [1, 2] {
            let pixels = points * scale, drawable = CGSize(width: pixels, height: pixels)
            let target = try ViewportPixelTarget(device: renderer.device, size: pixels)
            func projection(_ camera: Camera, split: Double? = nil) throws -> BlueprintProjection {
                try XCTUnwrap(BlueprintProjection(camera: camera, split: split ?? openLens, size: size, displayScale: CGFloat(scale)))
            }
            func green(_ world: SIMD3<Double>, in image: [UInt8], lens: BlueprintProjection, fringe: Int = 0) throws -> [UInt8] {
                let point = try XCTUnwrap(lens.projectedPoint(world)), margin = CGFloat(fringe + 1) / CGFloat(scale)
                let interior = lens.pane.insetBy(dx: margin, dy: margin)
                let inside = try XCTUnwrap(interior.contains(point) ? point : nil, "The lip probe must be inside the Blueprint pane.")
                let x = Int(inside.x * CGFloat(scale)), y = Int(inside.y * CGFloat(scale))
                return (y - fringe...y + fringe).flatMap { row in
                    (x - fringe...x + fringe).map { column in image[(row * pixels + column) * 4 + 1] }
                }
            }
            func verifyLips(_ image: [UInt8], lens: BlueprintProjection, displayed: EvaluatedBody, sectors: ClosedRange<Int>) throws {
                for (index, radius) in radii.enumerated() {
                    for sector in sectors {
                        let world = onLip(radius, sector: sector)
                        let ink = try green(world, in: image, lens: lens, fringe: scale)
                        XCTAssertGreaterThan(ink.max() ?? 0, 80, "Missing R\(radius) rim ink at \(scale)×, sector \(sector).")
                    }
                    let point = try XCTUnwrap(lens.projectedPoint(onLip(radius, sector: sectors.lowerBound)))
                    let hit = try XCTUnwrap(lens.pick(at: point, kind: .edge, in: [displayed], radius: 0.9))
                    XCTAssertEqual(hit.version, body.version); XCTAssertEqual(hit.key, keys[index])
                }
                let gap = try green(onLip(6.5, sector: sectors.lowerBound), in: image, lens: lens)
                XCTAssertEqual(gap, [paperGreen], "The inner and outer strokes must leave the intervening lip clear.")
            }
            func request(_ camera: Camera) -> ViewportDetailCache.Request {
                ViewportDetailCache.request(for: [body], enabled: true, canRefine: true,
                                            pixelsPerMillimeter: camera.orthographicPointsPerMillimeter(in: drawable, aspect: 1))
            }

            XCTAssertNil(request(fit).level)
            try renderer.setMesh(original)
            let fitted = try await target.render(renderer, camera: fit, split: openLens, scale: scale)
            try verifyLips(fitted, lens: projection(fit), displayed: body, sectors: 1...5)

            let closeRequest = request(close)
            XCTAssertEqual(closeRequest.level, scale == 1 ? .medium : .fine)
            let refinement = try await ViewportDetailCache().refining([body], to: XCTUnwrap(closeRequest.level), using: service)
            let cache = try XCTUnwrap(refinement), mesh = try XCTUnwrap(cache.meshes[original.id])
            XCTAssertEqual(mesh.edgeReferences, original.edgeReferences)
            try renderer.setMesh(mesh)
            let displayed = body.usingDisplayMesh(in: cache.meshes)
            let repeatRefinement = try await cache.refining([body], to: XCTUnwrap(closeRequest.level), using: service)
            XCTAssertNil(repeatRefinement)

            var orbit = close, previous: [UInt8]?
            let turnedAngles = SIMD2<Float>(-1.42, .pi * 0.47)
            for step in 0...5 {
                orbit.angles = Camera.turn(from: close.angles, to: turnedAngles, progress: Float(step) / 5)
                XCTAssertEqual(request(orbit), closeRequest)
                let image = try await target.render(renderer, camera: orbit, split: openLens, scale: scale)
                if let previous { XCTAssertNotEqual(image, previous, "Every orbit frame should reach the drawable.") }
                previous = image
                try verifyLips(image, lens: projection(orbit), displayed: displayed, sectors: 1...5)
            }

            orbit.angles = Camera.Orientation.bottom.angles
            let underside = try await target.render(renderer, camera: orbit, split: openLens, scale: scale)
            let bottomLens = try projection(orbit)
            for sector in 1...5 {
                let hidden = try green(onLip(5, sector: sector), in: underside, lens: bottomLens, fringe: scale)
                XCTAssertEqual(Set(hidden), [paperGreen], "The bottom must occlude the inner lip.")
            }

            let shaded = try await target.render(renderer, camera: close, scale: scale)
            let clipped = try await target.render(renderer, camera: close, split: 0.5, scale: scale)
            XCTAssertTrue((0..<pixels).allSatisfy { y in
                let row = y * pixels * 4, left = row..<(row + pixels * 2)
                return clipped[left] == shaded[left]
            }, "Moving the divider through the corner must preserve the shaded pane.")
            try verifyLips(clipped, lens: projection(close, split: 0.5), displayed: displayed, sectors: 1...2)
        }
    }

    @MainActor func testBlueprintCloseUpPicksRespectTheDepthOfRenderedRims() async throws {
        let service = geometry, stock = try await service.box(width: 60, depth: 40, height: 6)
        let pocket = SketchDraft(entities: [.init(.circle(center: Point2(38, 20), radius: 1.35))])
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 4)
        let tools = try await service.extrude(pocket, frame: frame, distance: 3)
        let solid = try await service.cut(stock, with: tools.map(\.solid))
        let original = try await service.scene(for: solid)
        let refinement = try await service.refinedDisplayMesh(for: solid, linear: 0.00625, angular: 0.075,
                                                              maximumTriangleCount: 50_000)
        let mesh = try XCTUnwrap(refinement)
        let body = EvaluatedBody(version: .init(CADID(), CADID()), scene: original.replacingDisplayMesh(with: mesh))
        let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 6) < 1e-8 })
        let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
        let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
        XCTAssertGreaterThan(edge.displayIndices.count, 2)
        var rimMidpoint: SIMD3<Double>?
        mesh.forEachDisplaySegment(of: edge) { a, b in
            if rimMidpoint == nil, simd_distance(a, b) > 1e-8 { rimMidpoint = mesh.worldPoint((a + b) / 2) }
        }
        let probe = try XCTUnwrap(rimMidpoint)

        let plate = try await service.box(width: 6, depth: 6, height: 0.0015)
        let cover = try await service.transform(plate, by: .init(translation: probe + SIMD3(-3, -3, 0.0075)))
        let coverScene = try await service.scene(for: cover)
        let blocker = EvaluatedBody(version: .init(CADID(), CADID()), scene: coverScene)
        let gap = coverScene.properties.maximum.z - probe.z
        XCTAssertEqual(gap, 0.009, accuracy: 1e-8)

        let points = 512, size = CGSize(width: points, height: points), split = 0.38
        let focus = probe - SIMD3<Double>(0.5, 0, 0), framing = SIMD3<Double>(30, 20, 3)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: focus - framing, maximum: focus + framing)
        let density = camera.orthographicPointsPerMillimeter(in: size, aspect: 1)
        camera.zoom(Float(log(70 / density)), anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        XCTAssertEqual(camera.orthographicPointsPerMillimeter(in: size, aspect: 1), 70, accuracy: 0.001)
        XCTAssertLessThan(gap / (5 * Double(camera.radius)), 0.00008,
                          "The cover must fall inside the legacy fixed normalized pick tolerance.")

        let renderer = try ViewportRenderer()
        for scale in [1, 2] {
            let pixels = points * scale, target = try ViewportPixelTarget(device: renderer.device, size: pixels)
            let lens = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: CGFloat(scale)))
            let point = try XCTUnwrap(lens.projectedPoint(probe))
            XCTAssertTrue(lens.pane.insetBy(dx: 8, dy: 8).contains(point))
            func greenNear(_ image: [UInt8]) -> Set<UInt8> {
                let x = Int(point.x * CGFloat(scale)), y = Int(point.y * CGFloat(scale))
                return Set((y - 2...y + 2).flatMap { row in
                    (x - 2...x + 2).map { column in image[(row * pixels + column) * 4 + 1] }
                })
            }

            try renderer.setMeshes([mesh, coverScene.mesh])
            let covered = try await target.render(renderer, camera: camera, split: split, scale: scale)
            XCTAssertEqual(greenNear(covered), [36], "The covering face hides the rim ink at \(scale)×.")
            XCTAssertNil(lens.pick(at: point, kind: .edge, in: [body, blocker], radius: 0.1),
                         "The picker must reject the covered rim at \(scale)×.")

            try renderer.setMesh(mesh)
            let exposed = try await target.render(renderer, camera: camera, split: split, scale: scale)
            XCTAssertGreaterThan(greenNear(exposed).max() ?? 0, 80, "Removing the cover reveals rim ink at \(scale)×.")
            let hit = try XCTUnwrap(lens.pick(at: point, kind: .edge, in: [body], radius: 0.1))
            XCTAssertEqual(hit.version, body.version); XCTAssertEqual(hit.key, key)
        }
    }

    func testSolidViewportFitsTheVisibleSplineExtentWhenSectioned() throws {
        let curve = Curve.spline(start: .zero, control1: Point2(100.0 / 3, 120),
                                 control2: Point2(200.0 / 3, 120), end: Point2(100, 0))
        let reference = ViewportSketchPath.Reference(profile: CADID(), entity: CADID(), isAxis: false)
        let sketch = ViewportSketch(reference: reference, curve: curve, frame: SketchFrame(.xy))
        XCTAssertEqual(try XCTUnwrap(sketch.extentPoints.map(\.y).max()), 90, accuracy: 1e-10)

        let cut = ViewportSection(axis: .y, offset: 87), exposed = sketch.extentPoints(in: cut)
        let halfWidth = 100 * sqrt(3.0 / 360)
        XCTAssertEqual(try XCTUnwrap(exposed.map(\.x).min()), 50 - halfWidth, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(exposed.map(\.x).max()), 50 + halfWidth, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(exposed.map(\.y).min()), 87, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(exposed.map(\.y).max()), 90, accuracy: 1e-9)
        let reversed = sketch.extentPoints(in: .init(axis: .y, offset: cut.offset, keepPositive: false))
        XCTAssertEqual(try XCTUnwrap(reversed.map(\.x).min()), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(reversed.map(\.x).max()), 100, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(reversed.map(\.y).max()), 87, accuracy: 1e-9)
        XCTAssertTrue(sketch.extentPoints(in: .init(axis: .y, offset: 100)).isEmpty,
                      "A cut beyond the curve must hide it even when the controls cross the plane.")

        let frame = SketchFrame(origin: SIMD3(95_000, -90_000, 80_000), xDirection: SIMD3(1, 0, 0),
                                yDirection: SIMD3(0, 0.6, 0.8))
        let placed = ViewportSketch(reference: reference, curve: curve, frame: frame)
        let tangentCut = ViewportSection(plane: .face(origin: frame.origin, inward: frame.yDirection), offset: 90)
        let tangent = placed.extentPoints(in: tangentCut)
        XCTAssertFalse(tangent.isEmpty, "The point touching a tangent section remains visible.")
        XCTAssertTrue(tangent.allSatisfy { simd_distance($0, frame.world(Point2(50, 90))) < 1e-8 })
        XCTAssertEqual(sketch.extentPoints(in: .init(axis: .z, offset: 0)), sketch.extentPoints,
                       "A coplanar section retains the entire curve.")
    }

    @MainActor func testFitSelectionFramesOnlyTheVisibleSpline() async throws {
        let history = makeHistory(), profile = try Feature.rectSketch(.zero, Point2(100, 135))
        let curve = Curve.spline(start: .zero, control1: Point2(100.0 / 3, 270),
                                 control2: Point2(200.0 / 3, 0), end: Point2(100, 0))
        let spline = Feature.sketch(.init(entities: [SketchEntity(curve)]), offset: 10, name: "Spline over stock")
        try await append([profile, .extrude(profile.id, distance: 8), spline], to: history)
        let document = try await saveAndOpenDocument(history), viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        document.selectFeature(spline.id)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        XCTAssertEqual(document.camera.center.y, 60, accuracy: 1e-8)

        // The apex is at t = 1/3. Neither adjacent 1/64 sample reaches this section.
        viewport.update(increasedContrast: false, light: false, section: .init(axis: .y, offset: 119.99))
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        XCTAssertEqual(document.camera.center.x, 100.0 / 3, accuracy: 0.001)
        XCTAssertEqual(document.camera.center.y, 119.995, accuracy: 1e-8)
        XCTAssertLessThan(document.camera.radius, 1)

        let clipped = ViewportSection(axis: .y, offset: 125)
        viewport.update(increasedContrast: false, light: false, section: clipped)
        XCTAssertFalse(document.canFitSelection)
        let cameraBeforeFit = document.camera
        document.fitSelection()
        XCTAssertEqual(document.camera, cameraBeforeFit)

        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: clipped)
        XCTAssertTrue(document.canFitSelection, "The uncut comparison lens still shows the spline.")
        document.fitSelection()
        XCTAssertEqual(document.camera.center.y, 60, accuracy: 1e-8)
    }

    @MainActor func testComparisonPicksUseTheVisibleLensAndDrawableDivider() async throws {
        let box = try await geometry.box(width: 60, depth: 40, height: 25), scene = try await geometry.scene(for: box)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 512, height: 512)
        let shadedCorner = camera.screenPoint(SIMD3<Float>(0, 0, 25), in: size, projection: .perspective)
        let blueprintVertex = SIMD3<Float>(60, 40, 25)
        let blueprintCorner = camera.screenPoint(blueprintVertex, in: size, projection: .orthographic)
        let ghostCorner = camera.screenPoint(blueprintVertex, in: size, projection: .perspective)
        let expectedBlueprint = try XCTUnwrap(ViewportPick.find(point: blueprintCorner, size: size, camera: camera,
                                                               bodies: [body], kind: .vertex, target: nil))
        camera.projection = .perspective
        let expectedShaded = try XCTUnwrap(ViewportPick.find(point: shadedCorner, size: size, camera: camera,
                                                            bodies: [body], kind: .vertex, target: nil))
        func pickCorner(_ point: SIMD2<Float>) -> SceneDocument.Pick? {
            ViewportPick.find(point: point, size: size, camera: camera, bodies: [body], kind: .vertex, target: nil, split: 0.5)
        }
        XCTAssertEqual(pickCorner(shadedCorner)?.key, expectedShaded.key)
        XCTAssertEqual(pickCorner(blueprintCorner)?.key, expectedBlueprint.key); XCTAssertNil(pickCorner(ghostCorner))
        func sketch(_ x: Double) -> ViewportSketchPath {
            .init(reference: .init(profile: CADID(), entity: CADID(), isAxis: false), points: [SIMD3(x, 10, 12.5), SIMD3(x, 30, 12.5)])
        }
        let shadedSketch = sketch(29.5), blueprintSketch = sketch(30.5)
        func pickSketch(at x: Float, path: ViewportSketchPath) -> ViewportPick.Selection? {
            ViewportPick.findSelection(point: SIMD2(x, 256), size: size, camera: camera, bodies: [],
                                       sketches: [path], sketchesOnly: true, split: 0.5019,
                                       drawableSize: CGSize(width: 1_024, height: 1_024))
        }
        // The divider is pixel 513, or 256.5 points. Both probes are within the line pick radius.
        XCTAssertEqual(pickSketch(at: 256.4, path: shadedSketch), .sketch(shadedSketch.reference))
        XCTAssertNil(pickSketch(at: 256.6, path: shadedSketch))
        XCTAssertEqual(pickSketch(at: 256.6, path: blueprintSketch), .sketch(blueprintSketch.reference))
        XCTAssertNil(pickSketch(at: 256.4, path: blueprintSketch))
    }

    @MainActor func testPicksRetainSubmillimeterWorldCoordinatesFarFromOrigin() async throws {
        let extruded = try await geometry.extrude(try .rectangle(.zero, Point2(8, 6)), frame: SketchFrame(.xy), distance: 4)
        let stock = try XCTUnwrap(extruded.first?.solid)
        let placement = SIMD3<Double>(95_000.3735, -93_000.125375, 91_000.501875)
        let solid = try await geometry.transform(stock, by: .init(translation: placement))
        let scene = try await geometry.scene(for: solid)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 512, height: 512), pointOnTop = placement + SIMD3(2.203125, 1.8125, 4)
        for projection in [Camera.Projection.orthographic, .perspective] {
            camera.projection = projection
            let pick = try XCTUnwrap(ViewportPick.find(point: camera.screenPoint(pointOnTop, in: size), size: size, camera: camera,
                                                       bodies: [body], kind: .face, target: nil, planarFacesOnly: true))
            XCTAssertEqual(pick.version, body.version)
            let location = try XCTUnwrap(pick.location)
            XCTAssertLessThan(simd_distance(location, pointOnTop), 0.00005)
        }
        camera.projection = .orthographic
        let section = ViewportSection(axis: .z, offset: placement.z + 2.25, keepPositive: false)
        let cursor = camera.screenPoint(pointOnTop, in: size)
        let bottom = try XCTUnwrap(ViewportPick.find(point: cursor, size: size, camera: camera,
                                                     bodies: [body], kind: .face, target: nil, section: section))
        XCTAssertEqual(try XCTUnwrap(bottom.location).z, placement.z, accuracy: 0.00005)
        let surface = try await geometry.section(of: solid, origin: section.origin, normal: section.normal)
        let slices = [ViewportSectionGeometry.Slice(body: body.version, surface: try XCTUnwrap(surface))]
        XCTAssertNil(ViewportPick.find(point: cursor, size: size, camera: camera,
                                       bodies: [body], kind: .face, target: nil, section: section, sectionSurfaces: slices))
        XCTAssertEqual(ViewportPick.find(point: cursor, size: size, camera: camera,
                                         bodies: [body], kind: .body, target: nil, section: section, sectionSurfaces: slices)?.version,
                       body.version)
        let sketch = ViewportSketchPath(reference: .init(profile: CADID(), entity: CADID(), isAxis: false),
                                        points: [pointOnTop - SIMD3(0, 0.75, 0), pointOnTop + SIMD3(0, 0.75, 0)])
        XCTAssertEqual(ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                  bodies: [], sketches: [sketch], sketchesOnly: true), .sketch(sketch.reference))
    }

    @MainActor func testPicksNarrowStepOnAWideSolidWithPreciseSectionClipping() async throws {
        let left = 89_999.9999, right = 90_000.0014
        let outline = [Point2.zero, Point2(right, 0), Point2(right, 2), Point2(left, 2), Point2(left, 1), Point2(0, 1)]
        let extruded = try await geometry.extrude(.polygon(outline), frame: SketchFrame(.xy), distance: 4)
        let scene = try await geometry.scene(for: XCTUnwrap(extruded.first?.solid))
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        let center = SIMD3((left + right) / 2, 1.65, 4), fitOffset = SIMD3<Double>(repeating: 0.004)
        camera.fit(minimum: center - fitOffset, maximum: center + fitOffset)
        let size = CGSize(width: 512, height: 512)
        func pick(at world: SIMD3<Double>, section: ViewportSection? = nil) -> SceneDocument.Pick? {
            ViewportPick.find(point: camera.screenPoint(world, in: size), size: size, camera: camera, bodies: [body],
                              kind: .face, target: nil, section: section, planarFacesOnly: true)
        }
        let inside = center + SIMD3(0.00045, 0.0002, 0), hit = try XCTUnwrap(pick(at: inside))
        XCTAssertEqual(hit.version, body.version)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(hit.location), inside), 0.000001)
        XCTAssertNil(pick(at: SIMD3(left - 0.0006, center.y, center.z)))
        let section = ViewportSection(axis: .x, offset: center.x, keepPositive: true)
        let clipped = center - SIMD3(0.00045, 0, 0)
        XCTAssertNotNil(pick(at: clipped)); XCTAssertNil(pick(at: clipped, section: section))
        XCTAssertEqual(pick(at: inside, section: section)?.key, hit.key)
    }
}

private extension XCTestCase {
    func assertBox(_ properties: SolidProperties, file: StaticString = #filePath, line: UInt = #line) {
        assertSolid(properties, volume: 60_000, min: .zero, max: SIMD3(60, 40, 25),
                    volumeAccuracy: 0.0001, boundsAccuracy: 0.00001, file: file, line: line)
    }
}

private final class STEPReadPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    typealias Reader = @Sendable ((@Sendable () -> Void)?) -> Void

    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let beforeRead: @Sendable (Reader) -> Void

    init(source: URL, beforeRead: @escaping @Sendable (Reader) -> Void) {
        presentedItemURL = source
        self.beforeRead = beforeRead
    }

    func relinquishPresentedItem(toReader reader: @escaping Reader) {
        beforeRead(reader)
    }
}

private final class STEPWritePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    typealias Writer = @Sendable ((@Sendable () -> Void)?) -> Void

    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let beforeWrite: @Sendable (Writer) -> Void

    init(destination: URL, beforeWrite: @escaping @Sendable (Writer) -> Void) {
        presentedItemURL = destination
        self.beforeWrite = beforeWrite
    }

    func relinquishPresentedItem(toWriter writer: @escaping Writer) {
        beforeWrite(writer)
    }
}

@MainActor private struct ViewportPixelTarget {
    let size: Int
    private let multisampling: Bool
    private let color: MTLTexture
    private let pass = MTLRenderPassDescriptor()

    init(device: MTLDevice, size: Int, multisampling: Bool = true) throws {
        self.size = size
        self.multisampling = multisampling
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size,
                                                                       height: size, mipmapped: false)
        colorDescriptor.storageMode = .shared
        colorDescriptor.usage = .renderTarget
        color = try XCTUnwrap(device.makeTexture(descriptor: colorDescriptor))
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size,
                                                                       height: size, mipmapped: false)
        depthDescriptor.storageMode = .private
        depthDescriptor.usage = [.renderTarget, .shaderRead]
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = ViewportRenderer.background
        pass.depthAttachment.texture = try XCTUnwrap(device.makeTexture(descriptor: depthDescriptor))
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
    }

    func render(_ renderer: ViewportRenderer, camera: Camera, split: Double? = nil, section: ViewportSection? = nil,
                light: Bool = false, scale: Int = 1, navigating: Bool = false) async throws -> [UInt8] {
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        XCTAssertTrue(renderer.encode(on: command, pass: pass, camera: camera, aspect: 1, blueprintSplit: split,
                                      section: section, light: light, contourWidth: scale, allowsBlueprintMultisampling: multisampling,
                                      navigating: navigating))
        await withCheckedContinuation { continuation in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        XCTAssertEqual(command.status, .completed); XCTAssertNil(command.error)
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        pixels.withUnsafeMutableBytes { destination in
            if let address = destination.baseAddress {
                color.getBytes(address, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
            }
        }
        return pixels
    }
}
