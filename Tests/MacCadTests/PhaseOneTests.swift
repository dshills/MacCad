import Foundation
import Metal
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch

final class PhaseOneTests: XCTestCase {
    func testDimensionTextRoundTripsLocalizedDigitsAndSigns() throws {
        for identifier in ["en_US", "fr_FR", "ar_EG", "fa_IR", "sv_SE"] {
            let locale = Locale(identifier: identifier)
            let length = Dimensions.format(-12.5, unit: .cm, locale: locale)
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
        XCTAssertNil(Dimensions.integer("١٬٢٥٠"))
        XCTAssertNil(Dimensions.integer("١٫٢"))
    }

    func testUnitAwareDimensionExpressions() throws {
        let english = Locale(identifier: "en_US_POSIX")
        let french = Locale(identifier: "fr_FR")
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
        XCTAssertNil(Dimensions.integer("4.0"))
        for invalid in ["1 / 0", "2 mm + 3 deg", "4 mm * 2 mm", "4 mm / 2 mm", "1e309 mm",
                        "1 + (2", "2 cm 3", "2,000 mm", "2 (3)", String(repeating: "(", count: 65) + "1"] {
            XCTAssertThrowsError(try length(invalid), invalid)
        }
        XCTAssertThrowsError(try Dimensions.count("5 / 2", locale: english))
        XCTAssertThrowsError(try Dimensions.count("20 mm + 1", locale: english))
    }

    func testParameterRenameTargetsIdentifiersWithoutChangingNumericTokens() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        let formula = try ParameterFormula("e + 1e-3 + e_extra - e + 2 mm / 4 mm", unit: .cm, locale: locale)
        XCTAssertEqual(try formula.references(), ["e", "e_extra"])
        let updated = try formula.renamingReference("e", to: "factor")
        XCTAssertEqual(updated.text, "factor + 1e-3 + e_extra - factor + 2 mm / 4 mm")
        XCTAssertEqual(updated.lengthUnit, .cm)
        XCTAssertEqual(try updated.references(), ["factor", "e_extra"])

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
        manifest.setParameters(try [definition("3")])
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
        XCTAssertEqual(narrow.columns, 1)
        XCTAssertEqual(narrow.columnSpacing, 0)
        manifest.setParameters(try [definition("4")])
        try manifest.resolveParameters()
        guard case .extrude(let resolved) = manifest.features[0].parameters,
              case .rectangular(let expanded)? = resolved.pattern else { return XCTFail("Expected rectangular cut.") }
        XCTAssertEqual(expanded.columns, 4)
        XCTAssertEqual(expanded.columnSpacing, 21)
    }

    private var resources: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true)
    }

    private func temporaryFolder() throws -> URL {
        let folder = try TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testHostedRunUsesManagedScratch() throws {
        let folder = try temporaryFolder()
        let scratch = folder.deletingLastPathComponent().resolvingSymlinksInPath()
        XCTAssertEqual(scratch.deletingLastPathComponent().path, TestScratch.root.resolvingSymlinksInPath().path)
        XCTAssertTrue(scratch.lastPathComponent.hasPrefix("run-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.appendingPathComponent(".maccad-scratch-lock").path))
        if let inherited = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"] {
            XCTAssertEqual(scratch.path, URL(fileURLWithPath: inherited).resolvingSymlinksInPath().path)
        }
    }

    private func assertBox(_ properties: SolidProperties, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(properties.volume, 60_000, accuracy: 0.0001, file: file, line: line)
        for index in 0..<3 {
            XCTAssertEqual(properties.minimum[index], 0, accuracy: 0.00001, file: file, line: line)
            XCTAssertEqual(properties.maximum[index], [60, 40, 25][index], accuracy: 0.00001, file: file, line: line)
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
        let geometry = GeometryService(resources: resources)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/nurbs-unit-sphere.brep")
        let sphere = try await geometry.decodeBRep(Data(contentsOf: fixture), requiringSingleSolid: true)
        let offset = SIMD3<Double>(90_000, 91_000, 92_000)
        let moved = try await geometry.transform(sphere, by: .init(rotation: SIMD3(0.521, 0.634, 0.731), translation: offset))

        for (body, expectedCenter) in [(sphere, .zero), (moved, offset)] {
            let mesh = try await geometry.mesh(for: body)
            let faces = Set(mesh.faceKeys)
            XCTAssertEqual(faces.count, 1)
            let face = try XCTUnwrap(faces.first)
            let (area, center) = try await geometry.measure(body, key: "", kind: .area, meshOrdinal: face)
            XCTAssertEqual(area, 4 * .pi, accuracy: 3e-8)
            for axis in 0..<3 {
                XCTAssertEqual(center[axis], expectedCenter[axis], accuracy: 1e-9)
            }
            let reading = MeasurementReading(mode: .area, magnitude: area)
            XCTAssertEqual(reading.formatted(in: .mm, locale: Locale(identifier: "en_US")), "12.566371 mm²")
            XCTAssertEqual(reading.formatted(in: .cm, locale: Locale(identifier: "en_US")), "0.125664 cm²")
        }
    }

    func testEllipticRimMeasurementRetainsLengthAndCentroidAfterPlacement() async throws {
        let geometry = GeometryService(resources: resources)
        let stockAxis = SketchEntity(.line(.zero, Point2(0, 30)), construction: true)
        var profile = SketchDraft(entities: [stockAxis])
        try profile.rectangle(.zero, Point2(5, 30))
        let revolved = try await geometry.revolve(profile, frame: SketchFrame(.xz), axis: stockAxis.id, angle: 2 * .pi)
        let stock = try XCTUnwrap(revolved.first?.solid)
        let cutter = try await geometry.box(width: 100, depth: 100, height: 100)
        let slope = Double.pi / 3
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
                let spin = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1))
                let translation = angle == 0 ? .zero : placement
                let placed = angle == 0 ? body : try await geometry.transform(body, by: .init(rotation: SIMD3(0, 0, angle),
                                                                                              translation: translation))
                let mesh = try await geometry.mesh(for: placed)
                let rims = mesh.edges.filter { edge in
                    edge.points.count > 4 && mesh.edgePoints[edge.points].allSatisfy { local in
                        let p = spin.inverse.act(mesh.worldPoint(local) - translation)
                        return abs(sin(slope) * p.x + cos(slope) * (p.z - 15)) < 1e-7
                            && abs(hypot(p.x, p.y) - 5) < 1e-7
                    }
                }
                XCTAssertEqual(rims.count, 1)
                let rim = try XCTUnwrap(rims.first)
                let key = mesh.edgeReferences[rim.key] ?? ""
                let (length, center) = try await geometry.measure(placed, key: key, kind: .length, meshOrdinal: rim.key)
                XCTAssertEqual(length, expectedLength, accuracy: 1e-9)
                let expectedPosition = spin.act(expectedCenter) + translation
                for coordinate in 0..<3 {
                    XCTAssertEqual(center[coordinate], expectedPosition[coordinate], accuracy: 1e-9)
                }
            }
        }

        let mesh = try await geometry.mesh(for: full)
        let base = try XCTUnwrap(mesh.circularEdges.first {
            abs($0.radius - 5) < 1e-9 && abs(mesh.worldPoint($0.center).z) < 1e-9
        })
        let (circumference, center) = try await geometry.measure(full, key: "", kind: .length, meshOrdinal: base.key)
        XCTAssertEqual(circumference, 10 * .pi, accuracy: 1e-10)
        XCTAssertEqual(simd_length(center), 0, accuracy: 1e-10)
    }

    func testSplineRimsMeasureTheTrimmedCurveBeforeAndAfterPlacement() async throws {
        let geometry = GeometryService(resources: resources)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/trimmed-spline-profile.brep")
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
                    let worldCenter = spin.act(reference.centroid) + translation
                    for axis in 0..<3 {
                        XCTAssertEqual(centroid[axis], worldCenter[axis], accuracy: 1e-9)
                    }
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
        XCTAssertEqual(height, 8, accuracy: 1e-10)
        XCTAssertEqual(midpoint.z, 4, accuracy: 1e-10)
    }

    func testConicRimsMeasureParabolicAndHyperbolicCutsAfterPlacement() async throws {
        let geometry = GeometryService(resources: resources)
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
                let world = spin.act(sample.centroid) + shift
                for coordinate in 0..<3 {
                    XCTAssertEqual(centroid[coordinate], world[coordinate], accuracy: 1e-9)
                }
            }
        }
    }

    func testBridgeProducesClosedBoxMeshAndBRepRoundTrip() async throws {
        let geometry = GeometryService(resources: resources)
        XCTAssertEqual(geometry.version, "8.0.2")
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        let scene = try await geometry.scene(for: box)
        assertBox(scene.properties)
        XCTAssertEqual(scene.mesh.indices.count, 36)
        XCTAssertEqual(Set(scene.mesh.faceKeys).count, 6)
        XCTAssertEqual(Set(scene.mesh.edges.map(\.key)).count, 12)
        XCTAssertTrue(scene.mesh.indices.allSatisfy { Int($0) < scene.mesh.vertices.count })
        let data = try await geometry.encodeBRep(box)
        let replay = try await geometry.decodeBRep(data)
        try await assertBox(geometry.properties(of: replay))
    }

    func testBodyMassPropertiesRotateTheCentroidalTensorAndIgnoreTranslation() async throws {
        let geometry = GeometryService(resources: resources)
        let stock = try await geometry.box(width: 60, depth: 40, height: 25)
        let volume = 60_000.0
        let diagonal = volume / 12 * SIMD3<Double>(
            40 * 40 + 25 * 25, 60 * 60 + 25 * 25, 60 * 60 + 40 * 40
        )
        let angle = 0.37
        let sine = sin(angle), cosine = cos(angle)
        let translation = SIMD3<Double>(72_000, -56_000, 41_000)
        let rotated = try await geometry.transform(stock, by: .init(rotation: SIMD3(0, 0, angle)))
        let remote = try await geometry.transform(stock, by: .init(rotation: SIMD3(0, 0, angle),
                                                                  translation: translation))
        let properties = try await geometry.massProperties(of: stock)
        XCTAssertEqual(properties.volume, volume, accuracy: 1e-7)
        XCTAssertEqual(properties.surfaceArea, 9_800, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(properties.centroid, SIMD3(30, 20, 12.5)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(properties.inertiaDiagonal, diagonal), 0, accuracy: 1e-3)
        XCTAssertEqual(simd_length(properties.inertiaOffDiagonal), 0, accuracy: 1e-3)

        let rotatedCenter = SIMD3(30 * cosine - 20 * sine, 30 * sine + 20 * cosine, 12.5)
        let rotatedDiagonal = SIMD3(
            diagonal.x * cosine * cosine + diagonal.y * sine * sine,
            diagonal.x * sine * sine + diagonal.y * cosine * cosine,
            diagonal.z
        )
        let rotatedProducts = SIMD3((diagonal.x - diagonal.y) * sine * cosine, 0, 0)
        for (solid, offset) in [(rotated, SIMD3<Double>.zero), (remote, translation)] {
            let measured = try await geometry.massProperties(of: solid)
            XCTAssertEqual(measured.volume, volume, accuracy: 1e-7)
            XCTAssertEqual(measured.surfaceArea, 9_800, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(measured.centroid, rotatedCenter + offset), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(measured.inertiaDiagonal, rotatedDiagonal), 0, accuracy: 1e-3)
            XCTAssertEqual(simd_distance(measured.inertiaOffDiagonal, rotatedProducts), 0, accuracy: 1e-3)
            XCTAssertLessThan(measured.inertiaOffDiagonal.x, 0)
        }
    }

    func testBodyMassPropertiesSubtractAnOffCenterBoreAndIncludeItsInnerWall() async throws {
        let geometry = GeometryService(resources: resources)
        let height = 8.0
        let radius = 4.0
        let stock = try await geometry.box(width: 60, depth: 40, height: height)
        let holeAxis = Point2(43, 12)
        var profile = SketchDraft()
        try profile.positionedCircle(center: holeAxis, radius: radius)
        let tools = try await geometry.extrude(profile, frame: SketchFrame(.xy), start: -1, distance: height + 2)
        let bored = try await geometry.cut(stock, with: [XCTUnwrap(tools.first?.solid)])

        let stockCenter = SIMD3(30, 20, height / 2)
        let holeCenter = SIMD3(holeAxis.x, holeAxis.y, height / 2)
        let stockVolume = 60 * 40 * height
        let holeVolume = Double.pi * radius * radius * height
        let volume = stockVolume - holeVolume
        let centroid = (stockVolume * stockCenter - holeVolume * holeCenter) / volume
        let surfaceArea = 2 * (60 * 40 + (60 + 40) * height)
            - 2 * Double.pi * radius * radius + 2 * Double.pi * radius * height
        let stockDiagonal = stockVolume / 12 * SIMD3(
            40 * 40 + height * height, 60 * 60 + height * height, 60 * 60 + 40 * 40
        )
        let boreRadial = holeVolume * (3 * radius * radius + height * height) / 12
        let boreDiagonal = SIMD3(boreRadial, boreRadial, holeVolume * radius * radius / 2)
        let stockShift = parallelAxis(offset: stockCenter - centroid, volume: stockVolume)
        let boreShift = parallelAxis(offset: holeCenter - centroid, volume: holeVolume)
        let expectedDiagonal = stockDiagonal + stockShift.diagonal - boreDiagonal - boreShift.diagonal
        let expectedProducts = stockShift.offDiagonal - boreShift.offDiagonal

        let measured = try await geometry.massProperties(of: bored)
        XCTAssertEqual(measured.volume, volume, accuracy: 1e-7)
        XCTAssertEqual(measured.surfaceArea, surfaceArea, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(measured.centroid, centroid), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(measured.inertiaDiagonal, expectedDiagonal), 0, accuracy: 1e-3)
        XCTAssertEqual(simd_distance(measured.inertiaOffDiagonal, expectedProducts), 0, accuracy: 1e-3)
    }

    func testBodyMassPropertiesMatchTheCircularSlicesOfAnEccentricRuledLoft() async throws {
        let geometry = GeometryService(resources: resources)
        let startRadius = 3.0, endRadius = 5.0
        let height = 11.0
        let start = SIMD3<Double>(2, -4, 0)
        let end = SIMD3<Double>(9, -1, height)
        var first = SketchDraft()
        var last = SketchDraft()
        try first.positionedCircle(center: Point2(start.x, start.y), radius: startRadius)
        try last.positionedCircle(center: Point2(end.x, end.y), radius: endRadius)
        let frame = SketchFrame(.xy)
        let loft = try await geometry.loft([
            (CADID(), first, frame), (CADID(), last, frame.offsetAlongNormal(by: height))
        ], id: CADID())

        let radiusChange = endRadius - startRadius
        let areaIntegral = startRadius * startRadius + startRadius * radiusChange + radiusChange * radiusChange / 3
        let firstMoment = startRadius * startRadius / 2 + 2 * startRadius * radiusChange / 3
            + radiusChange * radiusChange / 4
        let centroid = start + (end - start) * (firstMoment / areaIntegral)
        // Three Gauss points integrate the fourth-degree slice moments exactly.
        let offset = sqrt(3.0 / 5) / 2
        let samples = [(0.5 - offset, 5.0 / 18), (0.5, 4.0 / 9), (0.5 + offset, 5.0 / 18)]
        var diagonal = SIMD3<Double>.zero
        var offDiagonal = SIMD3<Double>.zero
        for (t, weight) in samples {
            let center = start + (end - start) * t
            let radius = startRadius + radiusChange * t
            let volume = Double.pi * radius * radius * height * weight
            let radialMoment = volume * radius * radius / 4
            let shift = parallelAxis(offset: center - centroid, volume: volume)
            diagonal += SIMD3(radialMoment, radialMoment, 2 * radialMoment) + shift.diagonal
            offDiagonal += shift.offDiagonal
        }

        let measured = try await geometry.massProperties(of: loft)
        XCTAssertEqual(measured.volume, .pi * height * areaIntegral, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(measured.centroid, centroid), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(measured.inertiaDiagonal, diagonal), 0, accuracy: 1e-4)
        XCTAssertEqual(simd_distance(measured.inertiaOffDiagonal, offDiagonal), 0, accuracy: 1e-4)
    }

    private func parallelAxis(offset: SIMD3<Double>, volume: Double)
        -> (diagonal: SIMD3<Double>, offDiagonal: SIMD3<Double>) {
        let squares = offset * offset
        return (
            volume * SIMD3(squares.y + squares.z, squares.x + squares.z, squares.x + squares.y),
            -volume * SIMD3(offset.x * offset.y, offset.x * offset.z, offset.y * offset.z)
        )
    }

    func testRigidTurnsRespectTheExactModelingEnvelope() async throws {
        let geometry = GeometryService(resources: resources)
        var draft = SketchDraft()
        try draft.rectangle(Point2(99_990, 99_990), Point2(100_000, 100_000))
        let solids = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(solids.first?.solid)
        let originalMinimum = SIMD3(99_990.0, 99_990, 0)
        let originalMaximum = SIMD3(100_000.0, 100_000, 10)
        let turns: [(String, SIMD3<Double>, SIMD3<Double>)] = [
            ("90 deg", SIMD3(-100_000, 99_990, 0), SIMD3(-99_990, 100_000, 10)),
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
            XCTAssertEqual(properties.minimum, minimum, text)
            XCTAssertEqual(properties.maximum, maximum, text)
            XCTAssertEqual(properties.volume, 1_000, accuracy: 1e-8, text)
        }

        let composite = RigidTransform(rotation: SIMD3(repeating: .pi / 2), translation: SIMD3(3, -4, 2))
        let composed = try await geometry.transform(stock, by: composite)
        let placed = try await geometry.properties(of: composed)
        XCTAssertEqual(placed.minimum, SIMD3(3, 99_986, -99_998))
        XCTAssertEqual(placed.maximum, SIMD3(13, 99_996, -99_988))

        for offset in [-1e-8, 1e-8] {
            let angle = .pi / 2 + offset
            do {
                _ = try await geometry.transform(stock, by: RigidTransform(rotation: SIMD3(0, 0, angle)))
                XCTFail("A nearby angle extends past one edge of the envelope.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .invalidShape)
                XCTAssertEqual(failure.message, "The shape exceeds the modeling envelope.")
            }
            let shift = SIMD3(0.002, -0.002, -2)
            let moved = try await geometry.transform(stock, by: RigidTransform(rotation: SIMD3(0, 0, angle), translation: shift))
            let points = [99_990.0, 100_000].flatMap { x in
                [99_990.0, 100_000].map { y in
                    SIMD3(x * cos(angle) - y * sin(angle), x * sin(angle) + y * cos(angle), 0) + shift
                }
            }
            let measured = try await geometry.properties(of: moved)
            XCTAssertEqual(measured.minimum.x, try XCTUnwrap(points.map(\.x).min()), accuracy: 1e-8)
            XCTAssertEqual(measured.minimum.y, try XCTUnwrap(points.map(\.y).min()), accuracy: 1e-8)
            XCTAssertEqual(measured.maximum.x, try XCTUnwrap(points.map(\.x).max()), accuracy: 1e-8)
            XCTAssertEqual(measured.maximum.y, try XCTUnwrap(points.map(\.y).max()), accuracy: 1e-8)
        }
    }

    func testTranslatedBooleanPreservesShallowOverlapAndRetainedFaceProvenance() async throws {
        let geometry = GeometryService(resources: resources)
        let thickness = 0.2
        let overlap = 8.14e-6
        let commonArea = 2 * acos(0.5) - sqrt(3.0) / 2
        let frame = SketchFrame(.xy)
        let rotation = SIMD3(0.3, 0.5, 0.7)
        let remote = SIMD3(69_000.0, 23_456.0, 22_222.0)

        var targetProfile = SketchDraft()
        try targetProfile.positionedCircle(center: .zero, radius: 1)
        var toolProfile = SketchDraft()
        try toolProfile.positionedCircle(center: Point2(1, 0), radius: 1)
        let targets = try await geometry.extrude(targetProfile, frame: frame, distance: thickness)
        let tools = try await geometry.extrude(toolProfile, frame: frame, start: thickness - overlap, distance: thickness)
        let shallowTools = try await geometry.extrude(toolProfile, frame: frame, start: thickness - 2e-7, distance: thickness)
        let target = try XCTUnwrap(targets.first?.solid)
        let tool = try XCTUnwrap(tools.first?.solid)
        let shallowTool = try XCTUnwrap(shallowTools.first?.solid)
        XCTAssertGreaterThan(overlap * commonArea, 1e-6)
        XCTAssertLessThan(2e-7 * commonArea, 1e-6)

        for joining in [true, false] {
            let stockVolume = (joining ? 2 : 1) * .pi * thickness
            var retainedFace: String?
            for translation in [SIMD3<Double>.zero, remote] {
                let transform = RigidTransform(rotation: rotation, translation: translation)
                let placedTarget = try await geometry.transform(target, by: transform)
                let placedTool = try await geometry.transform(tool, by: transform)
                let result = try await geometry.cut(placedTarget, with: [placedTool], joining: joining)
                let properties = try await geometry.properties(of: result)
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(properties.volume, stockVolume - overlap * commonArea, accuracy: 2e-9)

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
                XCTAssertEqual(simd_distance(center, translation), 0, accuracy: 1e-7)
            }

            let transform = RigidTransform(rotation: rotation, translation: remote)
            let placedTarget = try await geometry.transform(target, by: transform)
            let placedTool = try await geometry.transform(shallowTool, by: transform)
            do {
                _ = try await geometry.cut(placedTarget, with: [placedTool], joining: joining)
                XCTFail("An overlap below the minimum volume must fail.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .noMaterialEffect)
            }
        }
    }

    func testBooleanCutRejectsCavityThatTouchesTheExteriorAtOneVertex() async throws {
        let geometry = GeometryService(resources: resources)
        let stock = try await geometry.box(width: 50, depth: 40, height: 5)
        let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 2)), construction: true)
        let arc = SketchEntity(.arc(center: .zero, radius: 2, startAngle: -.pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(Point2(0, 2), Point2(0, -2)))
        let profile = SketchDraft(entities: [axis, arc, chord])
        let tools = try await geometry.revolve(profile, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let sphere = try XCTUnwrap(tools.first?.solid)
        let sphereVolume = 32 * Double.pi / 3
        for clearance in [-0.01, 0, 0.01] {
            let tool = try await geometry.transform(sphere, by: .init(translation: SIMD3(12, 10, 2 + clearance)))
            if clearance == 0 {
                do {
                    _ = try await geometry.cut(stock, with: [tool])
                    XCTFail("The cavity and the outer surface cannot share a single vertex.")
                } catch let failure as GeometryFailure {
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertTrue(failure.message.contains("zero-thickness point"), failure.message)
                }
            } else {
                let result = try await geometry.cut(stock, with: [tool])
                let properties = try await geometry.properties(of: result)
                let capHeight = max(0, -clearance)
                let externalCap = Double.pi * capHeight * capHeight * (2 - capHeight / 3)
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(properties.volume, 10_000 - sphereVolume + externalCap, accuracy: 1e-8)
            }
        }
        let remainingStock = try await geometry.properties(of: stock)
        XCTAssertEqual(remainingStock.volume, 10_000, accuracy: 1e-8)
    }

    func testFullRevolveDistinguishesShallowOverlapFromCylindricalContact() async throws {
        let geometry = GeometryService(resources: resources)
        let frame = SketchFrame(.xy)
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        for clearance in [0.000005, 0, -0.000005] {
            var draft = SketchDraft(entities: [axis])
            try draft.rectangle(Point2(100, 0), Point2(200, 10))
            try draft.rectangle(Point2(-210, 0), Point2(-200 - clearance, 10))
            do {
                let solids = try await geometry.revolve(draft, frame: frame, axis: axis.id, angle: 2 * .pi)
                XCTAssertGreaterThanOrEqual(clearance, 0)
                XCTAssertEqual(solids.count, 2)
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
                XCTAssertLessThan(clearance, 0)
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.profile])
                XCTAssertTrue(failure.message.contains("overlap"))
            }
        }
    }

    func testExtrudeClosesProfileGapsWithinJoinTolerance() async throws {
        let geometry = GeometryService(resources: resources)
        let gap = 0.000004
        let entities = [
            SketchEntity(.line(Point2(gap, 0), Point2(60 - gap, 0))),
            SketchEntity(.line(Point2(60, 40 - gap), Point2(60, gap))),
            SketchEntity(.line(Point2(60 - gap, 40), Point2(gap, 40))),
            SketchEntity(.line(Point2(0, 40 - gap), Point2(0, gap)))
        ]
        let solids = try await geometry.extrude(SketchDraft(entities: entities), frame: SketchFrame(.xy), distance: 10)
        XCTAssertEqual(solids.count, 1)
        let solid = try XCTUnwrap(solids.first?.solid)
        let properties = try await geometry.properties(of: solid)
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(properties.volume, 24_000, accuracy: 0.01)
    }

    func testRevolveCutMeasuresSmallCircularNotchesAtEitherEndOfStock() async throws {
        let geometry = GeometryService(resources: resources)
        let radius = 5.0
        let thickness = 10.0
        let stockVolume = 24_000.0
        let minimumChange = stockVolume * 1e-9
        for cap in [0.000068, 0.000069, 0.0002] {
            let front = radius - cap
            var plate = SketchDraft()
            try plate.rectangle(Point2(0, front), Point2(60, front + 40))
            let stock = try await geometry.extrude(plate, frame: SketchFrame(.xy), distance: thickness)
            let body = try XCTUnwrap(stock.first?.solid)
            let before = try await geometry.properties(of: body)
            XCTAssertEqual(before.volume, stockVolume, accuracy: 1e-8)

            let angle = acos(1 - cap / radius)
            let expectedRemoval = thickness * radius * radius * (angle - sin(angle) * cos(angle))
            for x in [10.0, 55.0] {
                var profile = SketchDraft()
                try profile.rectangle(Point2(x, -1), Point2(x + radius, thickness))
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
        let geometry = GeometryService(resources: resources)
        var profile = SketchDraft()
        try profile.rectangle(.zero, Point2(60, 40))
        try profile.positionedCircle(center: Point2(30, 20), radius: 3)
        let bodies = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid)
        let stockMesh = try await geometry.mesh(for: stock)
        XCTAssertTrue(stockMesh.filletFaceKeys.isEmpty)
        let top = try XCTUnwrap(stockMesh.edges.first { edge in
            stockMesh.edgePoints[edge.points].map(stockMesh.worldPoint).allSatisfy {
                abs($0.y) < 1e-7 && abs($0.z - 10) < 1e-7
            }
        })
        let edge = try XCTUnwrap(stockMesh.edgeReferences[top.key])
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

    @MainActor
    func testChainedChamferKeepsItsBoundaryReferenceWhenTheFirstBevelChanges() async throws {
        let geometry = GeometryService(resources: resources)
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        func append(_ feature: Feature) async throws {
            var package = history.current.package
            package.manifest.features.append(feature)
            try history.commit(try await history.prepare(package, editing: feature.id))
        }
        func edge(in body: EvaluatedBody, y: Double, z: Double) throws -> String {
            let mesh = body.scene.mesh
            let match = try XCTUnwrap(mesh.edges.first { edge in
                !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                    abs($0.y - y) < 1e-7 && abs($0.z - z) < 1e-7
                }
            })
            return try XCTUnwrap(mesh.edgeReferences[match.key])
        }

        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)]))
        let stock = try XCTUnwrap(history.current.bodies.first)
        let first = Feature(.chamfer(1), inputs: [.target(stock.version), .edge(stock.version, try edge(in: stock, y: 0, z: 10))])
        try await append(first)
        let bevel = try XCTUnwrap(history.current.bodies.first)
        let upper = try edge(in: bevel, y: 1, z: 10)
        let lower = try edge(in: bevel, y: 0, z: 9)
        let retained = try edge(in: bevel, y: 0, z: 0)
        XCTAssertNotEqual(upper, lower)
        let second = Feature(.chamfer(0.2), inputs: [.target(bevel.version), .edge(bevel.version, upper)])
        try await append(second)
        let finished = try XCTUnwrap(history.current.bodies.first)
        let removed = 60 * 0.2 * 0.2 * sin(Double.pi / 4) / 2
        XCTAssertEqual(bevel.scene.properties.volume - finished.scene.properties.volume, removed, accuracy: 1e-8)

        var edited = history.current.package
        edited.manifest.features[2].parameters = .chamfer(2)
        let candidate = try await history.prepare(edited, editing: first.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        XCTAssertEqual(history.current.states[second.id], .valid)
        let enlarged = try XCTUnwrap(history.current.versions[bevel.version])
        XCTAssertEqual(try edge(in: enlarged, y: 2, z: 10), upper)
        XCTAssertEqual(try edge(in: enlarged, y: 0, z: 8), lower)
        XCTAssertEqual(try edge(in: enlarged, y: 0, z: 0), retained)
        let editedFinish = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(enlarged.scene.properties.volume - editedFinish.scene.properties.volume, removed, accuracy: 1e-8)
        XCTAssertEqual(editedFinish.version, finished.version)

        let file = try temporaryFolder().appendingPathComponent("Chained Chamfers.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let replay = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(replay.states[second.id], .valid)
        XCTAssertEqual(replay.package.manifest.features.last?.inputs.last, .edge(bevel.version, upper))
        let reopened = try XCTUnwrap(replay.bodies.first)
        XCTAssertEqual(reopened.version, editedFinish.version)
        XCTAssertEqual(reopened.scene.properties.volume, editedFinish.scene.properties.volume, accuracy: 1e-8)
    }

    func testEdgeFinishesRejectIntersectingCavityShells() async throws {
        let geometry = GeometryService(resources: resources)
        let frame = SketchFrame(.xy)
        var outline = SketchDraft()
        try outline.rectangle(.zero, Point2(10, 10))
        let stockBodies = try await geometry.extrude(outline, frame: frame, distance: 10)
        let stock = try XCTUnwrap(stockBodies.first?.solid)
        let center = 0.8, radius = 0.3, depth = 4.0
        var bore = SketchDraft()
        try bore.positionedCircle(center: Point2(center, center), radius: radius)
        let tools = try await geometry.extrude(bore, frame: frame, start: 3, distance: depth)
        let tool = try XCTUnwrap(tools.first?.solid)
        let hollow = try await geometry.cut(stock, with: [tool])
        let cavityVolume = .pi * radius * radius * depth

        func cornerEdge(_ solid: Solid) async throws -> String {
            let mesh = try await geometry.mesh(for: solid)
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                return points.count == 2 && points.allSatisfy { hypot($0.x, $0.y) < 1e-9 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let hollowEdge = try await cornerEdge(hollow)
        let stockEdge = try await cornerEdge(stock)

        for chamfer in [false, true] {
            let tangent = chamfer ? 2 * center - sqrt(2) * radius : (sqrt(2) * center - radius) / (sqrt(2) - 1)
            let factor = chamfer ? 0.5 : 1 - .pi / 4
            let clearance = tangent - 0.01
            let separated = try await geometry.fillet(hollow, edges: [hollowEdge], radius: clearance, chamfer: chamfer)
            let protected = try await geometry.properties(of: separated)
            XCTAssertEqual(protected.volume, 1_000 - cavityVolume - 10 * clearance * clearance * factor, accuracy: 1e-8)

            let crossing = tangent + 0.1
            for amount in [tangent, crossing] {
                do {
                    _ = try await geometry.fillet(hollow, edges: [hollowEdge], radius: amount, chamfer: chamfer)
                    XCTFail("The finish cannot leave an enclosed cavity touching or crossing the exterior.")
                } catch let failure as GeometryFailure {
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertEqual(failure.fields, [.amount])
                    XCTAssertTrue(failure.message.contains("cavity"), failure.message)
                }
            }

            let finishedStock = try await geometry.fillet(stock, edges: [stockEdge], radius: crossing, chamfer: chamfer)
            let opened = try await geometry.cut(finishedStock, with: [tool])
            let openVolume = try await geometry.properties(of: opened).volume
            let finishVolume = 1_000 - 10 * crossing * crossing * factor
            XCTAssertGreaterThan(openVolume, finishVolume - cavityVolume)
            XCTAssertLessThan(openVolume, finishVolume)

            let clearsCavity = try await geometry.fillet(hollow, edges: [hollowEdge], radius: 6, chamfer: chamfer)
            let finalVolume = try await geometry.properties(of: clearsCavity).volume
            XCTAssertEqual(finalVolume, 1_000 - 360 * factor, accuracy: 1e-8)
        }
    }

    func testFilletAndChamferRequireEveryTangentEdgeInTheContour() async throws {
        let geometry = GeometryService(resources: resources)
        let corners = [Point2(0, 0), Point2(20, 0), Point2(40, 0), Point2(60, 0),
                       Point2(60, 40), Point2(30, 40), Point2(0, 40)]
        let entities = corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]))
        }
        let bodies = try await geometry.extrude(SketchDraft(entities: entities), frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid)
        let before = try await geometry.properties(of: stock)
        let mesh = try await geometry.mesh(for: stock)
        let original = try await geometry.encodeBRep(stock)
        func topEdges(atY y: Double) -> [String] {
            mesh.edges.compactMap { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard points.allSatisfy({ abs($0.y - y) < 1e-7 && abs($0.z - 10) < 1e-7 }) else { return nil }
                return mesh.edgeReferences[edge.key]
            }
        }
        let chain = topEdges(atY: 0)
        let opposite = topEdges(atY: 40)
        XCTAssertEqual(chain.count, 3)
        XCTAssertEqual(opposite.count, 2)
        let first = try XCTUnwrap(chain.first)
        let oppositeSeed = try XCTUnwrap(opposite.first)
        let perpendicular = try XCTUnwrap(mesh.edges.first { edge in
            mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy { abs($0.x) < 1e-7 && abs($0.z - 10) < 1e-7 }
        })
        let independent = try XCTUnwrap(mesh.edgeReferences[perpendicular.key])

        for chamfer in [false, true] {
            do {
                _ = try await geometry.fillet(stock, edges: [independent, first, oppositeSeed], radius: 1, chamfer: chamfer)
                XCTFail("Finishing an incomplete tangent contour should fail.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.edges])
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

    @MainActor
    func testLegacyTangentFinishKeepsItsOriginalSelectionRuleUntilReselected() async throws {
        let geometry = GeometryService(resources: resources)
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let corners = [Point2(0, 0), Point2(30, 0), Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let entities = corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]))
        }
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: entities))),
                             inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)])
        let duplicate = Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)])
        var part = history.current.package
        part.manifest.features = [sketch, extrusion, duplicate]
        try history.commit(try await history.prepare(part))
        let stock = try XCTUnwrap(history.current.bodies.first)
        let other = try XCTUnwrap(history.current.bodies.last)
        let mesh = stock.scene.mesh
        func topEdges(atY y: Double) -> [String] {
            mesh.edges.compactMap { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard points.allSatisfy({ abs($0.y - y) < 1e-7 && abs($0.z - 10) < 1e-7 }) else { return nil }
                return mesh.edgeReferences[edge.key]
            }
        }
        let chain = topEdges(atY: 0)
        XCTAssertEqual(chain.count, 2)
        let first = try XCTUnwrap(chain.first)
        let second = try XCTUnwrap(chain.last)
        let opposite = try XCTUnwrap(topEdges(atY: 40).first)
        let folder = try temporaryFolder()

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

            let document = SceneDocument(geometry: geometry, recoveryRoot: folder)
            await document.openPart(file).value
            XCTAssertEqual(document.part.states[finish.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, false)
            let originalRemoval = 120 * (chamfer ? 0.5 : 1 - .pi / 4)
            let version = BodyVersion(stock.id, finish.id)
            let original = try XCTUnwrap(document.part.versions[version])
            XCTAssertEqual(stock.scene.properties.volume - original.scene.properties.volume, originalRemoval, accuracy: 1e-8)

            document.selectFeature(finish.id)
            document.editSelected()
            document.changeCommand {
                $0.amount = Dimensions.format(1.5, unit: document.unit)
                $0.edges.reverse()
            }
            document.previewCommand()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(document.canApplyPreview, document.error ?? "")
            document.applyPreview()
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, false)
            let edited = try XCTUnwrap(document.part.versions[version])
            XCTAssertEqual(stock.scene.properties.volume - edited.scene.properties.volume, originalRemoval * 2.25, accuracy: 1e-8)
            let saved = await document.savePart(to: file).value
            XCTAssertTrue(saved, document.error ?? "")
            let onDisk = try await NativePackage.open(file)
            XCTAssertEqual(onDisk.manifest.features.last, document.part.package.manifest.features.last)
            let reopened = try await history.prepareOpen(onDisk)
            XCTAssertEqual(reopened.states[finish.id], .valid)
            let restored = try XCTUnwrap(reopened.versions[version])
            XCTAssertEqual(restored.scene.properties.volume, edited.scene.properties.volume, accuracy: 1e-8)

            document.selectFeature(finish.id)
            document.editSelected()
            document.changeCommand { $0.edges = [second, opposite] }
            document.previewCommand()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertEqual(document.inputIssue?.message, "Select all tangent edges in this contour.")

            document.setCommandBody(other.version, for: .target)
            document.changeCommand { $0.edges = [first, opposite] }
            document.previewCommand()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertEqual(document.inputIssue?.message, "Select all tangent edges in this contour.")

            document.setCommandBody(stock.version, for: .target)
            document.addMissingTangentEdges()
            XCTAssertEqual(document.command?.edges, [first, opposite])
            document.changeCommand { $0.edges = [second, opposite] }
            document.previewCommand()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertEqual(document.command?.edges, [second, opposite])
            XCTAssertEqual(document.inputIssue?.missingTangentEdges, [first])
            XCTAssertEqual(document.missingTangentEdgeCount, 1)
            let revision = document.part.package.manifest.revision
            document.addMissingTangentEdges()
            for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(document.command?.edges, [second, opposite, first])
            XCTAssertEqual(document.part.package.manifest.revision, revision)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "")
            document.applyPreview()
            XCTAssertEqual(document.part.states[finish.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.last?.requiresExplicitTangentEdges, true)
            XCTAssertEqual(document.part.package.manifest.features.last?.inputs,
                           [.target(stock.version), .edge(stock.version, second),
                            .edge(stock.version, opposite), .edge(stock.version, first)])
            document.cancelOperations()
        }
    }

    @MainActor
    func testInternalTangencyCanReverseDrivenContainmentAndRejectIncompatibleEdits() async throws {
        let solver = SketchSolver()
        let first = SketchEntity(.circle(center: .zero, radius: 10), construction: true)
        let second = SketchEntity(.circle(center: Point2(6, 0), radius: 4))
        let gauge = SketchEntity(.circle(center: Point2(20, 0), radius: 4), construction: true)
        let firstRef = SketchRef(first.id, .entity)
        let secondRef = SketchRef(second.id, .entity)
        let gaugeRef = SketchRef(gauge.id, .entity)
        let center = SketchRef(second.id, .center)
        let radius = SketchConstraint(.radius, [firstRef], .scalar(10))
        let draft = SketchDraft(entities: [first, second, gauge], constraints: [
            radius,
            SketchConstraint(.fixPoint, [SketchRef(first.id, .center)], .point(.zero)),
            SketchConstraint(.radius, [gaugeRef], .scalar(4)),
            SketchConstraint(.equalRadius, [secondRef, gaugeRef]),
            SketchConstraint(.tangentInside, [firstRef, secondRef])
        ])
        let initial = try solver.solve(draft)
        XCTAssertTrue(initial.status.accepted)
        var sameContainment = initial.sketch
        sameContainment.constraints[0].value = .scalar(8)
        let compatible = try solver.solve(sameContainment)
        XCTAssertTrue(compatible.status.accepted)
        XCTAssertEqual(try XCTUnwrap(compatible.sketch.point(center)).x, 4, accuracy: 1e-5)

        let service = GeometryService(resources: resources)
        let document = SceneDocument(geometry: service, recoveryRoot: try temporaryFolder())
        let session = SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: compatible.sketch,
                                    status: compatible.status, degreesOfFreedom: compatible.degreesOfFreedom)
        document.showSketch(session)
        var reversed = radius
        reversed.value = .scalar(3)
        document.replaceSketchConstraint(radius.id, with: reversed, scrubbing: false)
        for _ in 0..<200 where document.sketch?.draft.constraints[0].value != .scalar(3)
            && document.rejectedSketchEdit == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(document.error)
        let flipped = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(flipped.constraints[0].value, .scalar(3))
        let flippedCenter = try XCTUnwrap(flipped.point(center))
        XCTAssertEqual(flippedCenter.x, 1, accuracy: 1e-5)
        XCTAssertEqual(flippedCenter.y, 0, accuracy: 1e-5)

        var equal = radius
        equal.value = .scalar(4)
        document.replaceSketchConstraint(radius.id, with: equal, scrubbing: false)
        for _ in 0..<200 where document.rejectedSketchEdit == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.sketch?.draft, flipped)
        XCTAssertEqual(document.rejectedSketchEdit?.constraints, [radius.id])
        XCTAssertEqual(document.error, "Internal tangency requires different radii.")
        document.clearRejectedSketchEdit(for: radius.id)

        let incompatible = SketchConstraint(.fixPoint, [center], .point(Point2(6, 0)))
        document.editSketch { $0.constraints.append(incompatible) }
        for _ in 0..<200 where document.rejectedSketchEdit?.constraints.contains(incompatible.id) != true {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(document.sketch?.draft, flipped)
        XCTAssertEqual(document.rejectedSketchEdit?.constraints, [incompatible.id])
        XCTAssertFalse(document.dirty)

        document.finishSketch()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let finished = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch)
        let solids = try await service.extrude(finished, frame: SketchFrame(.xy), distance: 2)
        let solid = try XCTUnwrap(solids.first?.solid)
        XCTAssertEqual(solids.count, 1)
        let properties = try await service.properties(of: solid)
        XCTAssertEqual(properties.volume, 32 * .pi, accuracy: 1e-6)
        document.cancelOperations()
    }

    func testBRepSectionMeasuresMaterialAndLeavesTheBoreOpen() async throws {
        let geometry = GeometryService(resources: resources)
        var sketch = SketchDraft()
        try sketch.rectangle(.zero, Point2(60, 40))
        try sketch.positionedCircle(center: Point2(30, 20), radius: 5)
        let stock = try await geometry.extrude(sketch, frame: SketchFrame(.xy), distance: 8)
        let solid = try XCTUnwrap(stock.first?.solid)
        let slice = try await geometry.section(of: solid, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        let section = try XCTUnwrap(slice)
        XCTAssertEqual(section.area, 2_400 - 25 * .pi, accuracy: 1e-6)
        XCTAssertFalse(section.mesh.indices.isEmpty)
        let points = section.mesh.vertices.map { section.mesh.worldPoint($0.position) }
        XCTAssertTrue(points.allSatisfy { abs($0.z - 4) < 1e-5 })
        XCTAssertTrue(points.allSatisfy { hypot($0.x - 30, $0.y - 20) >= 4.999 })
        XCTAssertTrue(section.mesh.faceReferences.isEmpty)
        let miss = try await geometry.section(of: solid, origin: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
        XCTAssertNil(miss)
    }

    func testSectionDistinguishesCounterboreStepsCloserThanBooleanTolerance() async throws {
        let service = GeometryService(resources: resources)
        let stock = try await service.box(width: 60, depth: 40, height: 8)
        let frame = SketchFrame(origin: SIMD3(15, 20, 8), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let grid = try CutPattern.rectangular(.init(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                      entrance: .counterbore(diameter: 8, depth: 2), pattern: grid)
        let tool = try await service.holeTool(hole, frame: frame, length: 9, id: CADID())
        let cut = try await service.cut(stock, with: [tool], pattern: grid, frame: frame)
        let rise = 92_000.0
        let moved = try await service.transform(cut, by: .init(rotation: SIMD3(0, 0, 0.37),
                                                               translation: SIMD3(90_000, 91_000, rise)))
        let step = try temporaryFolder().appendingPathComponent("Stepped Plate.step")
        try await service.writeSTEP(moved, to: step)
        let imported = try await service.importSTEP(step)
        XCTAssertTrue(imported.skipped.isEmpty)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        let reopened = try await service.decodeBRep(payload, requiringSingleSolid: true)
        let shaftArea = 2_400 - 8 * Double.pi
        let seatArea = 2_400 - 32 * Double.pi
        let epsilon = 1e-8

        for (body, base) in [(cut, 0.0), (moved, rise), (reopened, rise)] {
            let before = try await service.encodeBRep(body)
            let bounds = try await service.properties(of: body)
            XCTAssertEqual(bounds.maximum.z, base + 8, accuracy: 1e-10)
            for direction in [1.0, -1.0] {
                let normal = SIMD3(0, 0, direction)
                for (height, expected) in [(6 - epsilon, shaftArea), (6 + epsilon, seatArea), (8 - epsilon, seatArea)] {
                    let offset = base + height
                    let slice = try await service.section(of: body, origin: SIMD3(0, 0, offset), normal: normal)
                    let section = try XCTUnwrap(slice)
                    XCTAssertEqual(section.area, expected, accuracy: 1e-6)
                    XCTAssertFalse(section.mesh.indices.isEmpty)
                    XCTAssertTrue(section.mesh.faceReferences.isEmpty)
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
        let service = GeometryService(resources: resources)
        let box = try await service.box(width: 60, depth: 40, height: 8)
        let zNormal = SIMD3<Double>(0, 0, 1)
        for height in [-1e-8, 8 + 1e-8] {
            let outside = try await service.section(of: box, origin: SIMD3(0, 0, height), normal: zNormal)
            XCTAssertNil(outside)
        }
        for height in [0, 1e-8, 8 - 1e-8, 8] {
            let cut = try await service.section(of: box, origin: SIMD3(0, 0, height), normal: zNormal)
            let section = try XCTUnwrap(cut)
            XCTAssertEqual(section.area, 2_400, accuracy: 1e-8)
            XCTAssertTrue(section.mesh.vertices.allSatisfy {
                abs(section.mesh.worldPoint($0.position).z - height) < 1e-12
            })
        }

        let axis = SketchEntity(.line(.zero, Point2(0, 8)), construction: true)
        var radialProfile = SketchDraft()
        try radialProfile.rectangle(.zero, Point2(5, 8))
        radialProfile.entities.append(axis)
        let solids = try await service.revolve(radialProfile, frame: SketchFrame(.xz), axis: axis.id, angle: 2 * .pi)
        let cylinder = try XCTUnwrap(solids.first?.solid)
        let moved = try await service.transform(cylinder, by: .init(rotation: SIMD3(0, 0, 0.37),
                                                                    translation: SIMD3(90_000, 91_000, 92_000)))
        let xNormal = SIMD3<Double>(1, 0, 0)
        for (body, centerX) in [(cylinder, 0.0), (moved, 90_000)] {
            let original = try await service.encodeBRep(body)
            let offset = centerX + 4.9999999
            let distance = offset - centerX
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
        let service = GeometryService(resources: resources)
        let axis = SketchEntity(.line(.zero, Point2(0, 8)), construction: true)
        var profile = SketchDraft()
        try profile.rectangle(Point2(3, 0), Point2(5, 8))
        profile.entities.append(axis)
        let solids = try await service.revolve(profile, frame: SketchFrame(.xz), axis: axis.id, angle: 2 * .pi)
        let tube = try XCTUnwrap(solids.first?.solid)
        let shift = SIMD3<Double>(80_000, 30_000, 20_000)
        let roll = 0.35
        let moved = try await service.transform(tube, by: .init(rotation: SIMD3(roll, 0, 0), translation: shift))
        let cuts: [Double] = [0, 3 - 1e-7, 3, 3 + 1e-7, 5 - 1e-7, 5 - 5e-8]
        let unitX = SIMD3<Double>(1, 0, 0)

        for (body, center, angle) in [(tube, .zero, 0.0), (moved, shift, roll)] {
            let before = try await service.encodeBRep(body)
            let transverse = SIMD3(0, cos(angle), sin(angle))
            for sign in [-1.0, 1.0] {
                let normal = sign * unitX
                for cut in cuts {
                    let x = center.x + sign * cut
                    let distance = abs(x - center.x)
                    let width = { (r: Double) in sqrt(max(0, (r - distance) * (r + distance))) }
                    let inner = width(3)
                    let pieces = inner > 0 ? 2 : 1
                    let expected = 16 * (width(5) - inner)
                    let slice = try await service.section(of: body, origin: SIMD3(x, 0, 0), normal: normal)
                    let section = try XCTUnwrap(slice)
                    let mesh = section.mesh
                    XCTAssertEqual(section.area, expected, accuracy: 1e-11)
                    XCTAssertEqual(mesh.planarFaceKeys.count, pieces)
                    XCTAssertEqual(mesh.indices.count, 6 * pieces)
                    XCTAssertEqual(mesh.edges.count, 4 * pieces)
                    XCTAssertEqual(mesh.edgePoints.count, 8 * pieces)
                    XCTAssertTrue(mesh.faceReferences.isEmpty)
                    XCTAssertTrue(mesh.edgeReferences.isEmpty)
                    for point in mesh.vertices.map(\.position) + mesh.edgePoints {
                        XCTAssertEqual(mesh.worldPoint(point).x, x)
                    }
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
        XCTAssertEqual(Set(annulus.mesh.circularEdges.map(\.radius)), [3, 5])

        let placed = try await service.transform(tube, by: .init(rotation: SIMD3(0, 0, 0.65), translation: shift))
        let step = try temporaryFolder().appendingPathComponent("Revolved Tube.step")
        try await service.writeSTEP(placed, to: step)
        let imported = try await service.importSTEP(step)
        XCTAssertTrue(imported.skipped.isEmpty)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        let reopened = try await service.decodeBRep(payload, requiringSingleSolid: true)
        let x = shift.x + 4.9999999
        let distance = x - shift.x
        let reopenedCut = try await service.section(of: reopened, origin: SIMD3(x, 0, 0), normal: unitX)
        let section = try XCTUnwrap(reopenedCut)
        XCTAssertEqual(section.area, 16 * sqrt((5 - distance) * (5 + distance)), accuracy: 1e-11)
        XCTAssertEqual(section.mesh.edges.count, 4)
    }

    func testTiltedBoxSectionKeepsTinyEdgeAndCornerCaps() async throws {
        let service = GeometryService(resources: resources)
        let box = try await service.box(width: 60, depth: 40, height: 8)
        let pitch = 0.15
        for translation in [SIMD3<Double>.zero, SIMD3(90_000, 90_000, 90_000)] {
            for roll in [0.0, 0.21] {
                let solid = try await service.transform(box, by: .init(rotation: SIMD3(roll, pitch, 0.37), translation: translation))
                let original = try await service.encodeBRep(solid)
                let bounds = try await service.properties(of: solid)
                let top = bounds.maximum.z
                let vertexCount = roll == 0 ? 4 : 3
                for sign in [-1.0, 1.0] {
                    let normal = SIMD3(0, 0, sign)
                    for depth in [1e-7, 1e-8] {
                        let offset = top - depth
                        let delta = top - offset
                        let expected: Double
                        if roll == 0 {
                            // At the high edge the cap is a 40 mm strip.
                            expected = 40 * delta / (sin(pitch) * cos(pitch))
                        } else {
                            // At the high corner, dV/dz of the clipped tetrahedron gives the cap area.
                            expected = delta * delta / (2 * sin(pitch) * cos(pitch) * sin(roll) * cos(pitch) * cos(roll))
                        }
                        let clipped = try await service.section(of: solid, origin: SIMD3(0, 0, offset), normal: normal)
                        let section = try XCTUnwrap(clipped)
                        let mesh = section.mesh
                        XCTAssertEqual(section.area, expected, accuracy: expected * 1e-7)
                        XCTAssertEqual(mesh.vertices.count, vertexCount)
                        XCTAssertEqual(mesh.indices.count, 3 * (vertexCount - 2))
                        XCTAssertEqual(mesh.edges.count, vertexCount)
                        XCTAssertEqual(mesh.edgePoints.count, 2 * vertexCount)
                        XCTAssertTrue(mesh.faceReferences.isEmpty)
                        for p in mesh.vertices.map(\.position) + mesh.edgePoints {
                            XCTAssertEqual(mesh.worldPoint(p).z, offset)
                        }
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
        let service = GeometryService(resources: resources)
        let frame = SketchFrame(.xy)
        func sphere(radius: Double) async throws -> Solid {
            let a = Point2(0, -radius), b = Point2(0, radius)
            let axis = SketchEntity(.line(a, b), construction: true)
            let arc = SketchEntity(.arc(center: .zero, radius: radius, startAngle: -.pi / 2, sweep: .pi))
            let profile = SketchDraft(entities: [axis, arc, SketchEntity(.line(b, a))])
            let result = try await service.revolve(profile, frame: frame, axis: axis.id, angle: 2 * .pi)
            return try XCTUnwrap(result.first?.solid)
        }

        let radius = 25.0
        let full = try await sphere(radius: radius)
        let shift = SIMD3<Double>(90_000, 91_000, 92_000)
        let remote = try await service.transform(full, by: .init(rotation: SIMD3(0.52, 0.63, 0.73), translation: shift))
        for (body, centerZ) in [(full, 0.0), (remote, shift.z)] {
            let before = try await service.encodeBRep(body)
            for sign in [-1.0, 1.0] {
                let normal = SIMD3(0, 0, sign)
                for inset in [2e-7, 1e-7, 5e-8, 1e-8] {
                    let offset = centerZ + sign * (radius - inset)
                    let distance = abs(offset - centerZ)
                    let squareRadius = (radius - distance) * (radius + distance)
                    let slice = try await service.section(of: body, origin: SIMD3(0, 0, offset), normal: normal)
                    let section = try XCTUnwrap(slice)
                    XCTAssertEqual(section.area, .pi * squareRadius, accuracy: 1e-13)
                    XCTAssertFalse(section.mesh.indices.isEmpty)
                    XCTAssertEqual(section.mesh.edges.count, 1)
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

        let interior = try await sphere(radius: 10)
        let hollow = try await service.cut(full, with: [interior])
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
        let service = GeometryService(resources: resources)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/nurbs-unit-sphere.brep")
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
                XCTAssertFalse(section.mesh.indices.isEmpty)
                XCTAssertTrue(section.mesh.faceReferences.isEmpty)
                XCTAssertTrue(section.mesh.vertices.allSatisfy {
                    abs(section.mesh.worldPoint($0.position).z - origin.z) < 1e-8
                })
            }
            let tangent = try await service.section(of: body, origin: SIMD3(0, 0, centerZ + 1), normal: normal)
            XCTAssertNil(tangent)
            let afterSection = try await service.encodeBRep(body)
            XCTAssertEqual(afterSection, original)
        }
    }

    @MainActor
    func testDisplayHoleRimsRespectAngularAndLinearDeflection() async throws {
        let geometry = GeometryService(resources: resources)
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        func append(_ feature: Feature) async throws {
            var package = history.current.package
            package.manifest.features.append(feature)
            try history.commit(try await history.prepare(package, editing: feature.id))
        }

        let frame = SketchFrame(.xy)
        var outline = SketchDraft()
        try outline.rectangle(.zero, Point2(2.5, 2))
        let sketch = Feature(.sketch(.init(frame: frame, draft: outline)), inputs: [.datum(.xy)])
        try await append(sketch)
        try await append(Feature(.extrude(.init(distance: 0.5)), inputs: [.profile(sketch.id)]))
        let stock = try XCTUnwrap(history.current.bodies.first)
        var support: (String, SketchFrame)?
        for key in stock.scene.mesh.planarFaceKeys.sorted().compactMap({ stock.scene.mesh.faceReferences[$0] }) {
            let face = try await geometry.frame(of: key, on: stock.scene.solid)
            if face.normal.z > 0.9 && abs(face.origin.z - 0.5) < 1e-7 {
                support = (key, face)
                break
            }
        }

        let (key, top) = try XCTUnwrap(support)
        let radius = 0.1
        let parameters = try HoleParameters(frame: top, center: Point2(1.25, 1), diameter: 2 * radius, depth: .throughAll)
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, key)])
        try await append(hole)
        let drilled = try XCTUnwrap(history.current.bodies.first?.scene.solid)
        let distant = try await geometry.transform(drilled, by: .init(translation: SIMD3(94_000, -95_000, 57_000)))

        for solid in [drilled, distant] {
            for (linear, angular) in [(0.1, 0.25), (0.0001, 0.5)] {
                let mesh = try await geometry.mesh(for: solid, linear: linear, angular: angular)
                XCTAssertEqual(mesh.circularEdges.count, 2)
                for rim in mesh.circularEdges {
                    XCTAssertEqual(rim.radius, radius, accuracy: 1e-10)
                    let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
                    let points = mesh.edgePoints[edge.points]
                    XCTAssertEqual(simd_distance(try XCTUnwrap(points.first), try XCTUnwrap(points.last)), 0, accuracy: 1e-9)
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

    func testDisplayMeshRetainsTinySolidAndSectionAtLargeWorldOffsets() async throws {
        let service = GeometryService(resources: resources)
        let dimensions = SIMD3<Double>(0.001, 0.02, 0.03)
        let offset = SIMD3<Double>(repeating: 90_000)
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

        let x = offset.x + dimensions.x / 2
        let plane = ViewportSection(axis: .x, offset: x)
        let surface = try await service.section(of: moved, origin: plane.origin, normal: plane.normal)
        let section = try XCTUnwrap(surface)
        XCTAssertEqual(section.area, dimensions.y * dimensions.z, accuracy: 1e-10)
        XCTAssertEqual(section.mesh.origin.x, x, accuracy: 1e-8)
        XCTAssertTrue(section.mesh.vertices.allSatisfy { abs(section.mesh.worldPoint($0.position).x - x) < 1e-8 })
        XCTAssertEqual(plane.equation(relativeTo: offset).w, -0.0005, accuracy: 1e-8)
    }

    func testWideSolidDisplayMeshPreservesThousandthMillimeterStep() async throws {
        let geometry = GeometryService(resources: resources)
        let far = 90_000.0
        let inset = far - 0.001
        let profile = [Point2.zero, Point2(far, 0), Point2(far, 20), Point2(inset, 20), Point2(inset, 10), Point2(0, 10)]
        let sketch = SketchDraft(entities: profile.indices.map { index in
            SketchEntity(.line(profile[index], profile[(index + 1) % profile.count]))
        })
        let outputs = try await geometry.extrude(sketch, frame: SketchFrame(.xy), distance: 8)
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
        let geometry = GeometryService(resources: resources)
        do {
            _ = try await geometry.box(width: .nan, depth: 40, height: 25)
            XCTFail("Expected typed input failure")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
        }
        do {
            _ = try await geometry.decodeBRep(Data("invalid B-rep".utf8))
            XCTFail("Expected typed shape failure")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape)
        }
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        try await assertBox(geometry.properties(of: box))
    }

    func testCanceledResultReleasesTheNativeShapeExactlyOnce() async {
        let entered = expectation(description: "Worker entered")
        let released = expectation(description: "Native shape released")
        released.assertForOverFulfill = true
        let proceed = DispatchSemaphore(value: 0)
        let geometry = GeometryService(resources: resources, didRelease: { released.fulfill() }, willRun: {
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
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await fulfillment(of: [released], timeout: 5)
    }

    @MainActor
    func testNativeDocumentSTEPWorkflowAndIndependentCameras() async throws {
        let geometry = GeometryService(resources: resources)
        let original = SceneDocument(geometry: geometry)
        let imported = SceneDocument(geometry: geometry)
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
        XCTAssertTrue(stepText.hasPrefix("ISO-10303-21"))
        XCTAssertTrue(stepText.contains("AP242"))

        await imported.openSTEP(step).value
        XCTAssertNil(imported.error)
        let reopened = try XCTUnwrap(imported.entry?.scene)
        assertBox(reopened.properties)
        XCTAssertEqual(reopened.mesh.indices.count, box.mesh.indices.count)
        XCTAssertEqual(Set(reopened.mesh.edges.map(\.key)).count, 12)
    }

    func testSTEPRoundTripsARotatedBracketAtTheModelingBoundary() async throws {
        let geometry = GeometryService(resources: resources)
        let directory = try temporaryFolder()
        var profile = SketchDraft()
        try profile.rectangle(.zero, Point2(60, 40))
        profile.entities.append(SketchEntity(.circle(center: Point2(34, 20), radius: 6)))
        let bodies = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(bodies.first?.solid)
        let rotation = SIMD3(0.143, 0.812, 0.07)
        let rotated = try await geometry.transform(stock, by: .init(rotation: rotation))
        let maximum = try await geometry.properties(of: rotated).maximum.x
        let placement = RigidTransform(rotation: rotation, translation: SIMD3(100_000 - maximum, 15, -43))
        let boundary = try await geometry.transform(stock, by: placement)
        let before = try await geometry.scene(for: boundary)
        XCTAssertEqual(before.properties.maximum.x, 100_000)

        let file = directory.appendingPathComponent("Boundary Bracket.step")
        try await geometry.writeSTEP([.init(solid: boundary, name: "Boundary Bracket")], to: file)
        let incoming = try await geometry.importSTEP(file)
        XCTAssertTrue(incoming.skipped.isEmpty)
        XCTAssertEqual(incoming.solids.count, 1)
        let payload = try XCTUnwrap(incoming.solids.first?.payload)
        let restored = try await geometry.decodeBRep(payload, requiringSingleSolid: true)
        let after = try await geometry.scene(for: restored)
        XCTAssertLessThanOrEqual(after.properties.maximum.x, 100_000)
        for axis in 0..<3 {
            XCTAssertEqual(after.properties.minimum[axis], before.properties.minimum[axis], accuracy: 5e-10)
            XCTAssertEqual(after.properties.maximum[axis], before.properties.maximum[axis], accuracy: 5e-10)
        }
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
        let originalAreas = try await faceAreas(before)
        let restoredAreas = try await faceAreas(after)
        XCTAssertEqual(originalAreas.count, 7)
        XCTAssertEqual(restoredAreas.count, originalAreas.count)
        for (actual, expected) in zip(restoredAreas, originalAreas) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }

        let assembly = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/colored-occurrences.step")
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
        let geometry = GeometryService(resources: resources)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/nurbs-micro-cylinder.step")
        let imported = try await geometry.importSTEP(fixture)
        XCTAssertTrue(imported.skipped.isEmpty)
        XCTAssertEqual(imported.solids.count, 1)
        let body = try XCTUnwrap(imported.solids.first)
        let nurbs = try await geometry.decodeBRep(body.payload, requiringSingleSolid: true)
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 0.001))])
        let analytic = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 0.1)
        let solids = [nurbs, try XCTUnwrap(analytic.first?.solid)]
        let directory = try temporaryFolder()
        let expectedVolume = Double.pi * 0.001 * 0.001 * 0.1

        struct Edge: Hashable {
            let start: SIMD3<Double>
            let end: SIMD3<Double>
        }

        for (index, solid) in solids.enumerated() {
            let scene = try await geometry.scene(for: solid)
            XCTAssertEqual(Set(scene.mesh.faceKeys).count, 3)
            XCTAssertEqual(scene.properties.volume, expectedVolume, accuracy: 1e-12)
            let destination = directory.appendingPathComponent("Cylinder \(index).stl")
            try await STEPDestination.write(to: destination) {
                try await geometry.writeSTL([.init(solid: solid, name: "Micro Cylinder")], to: $0)
            }
            let bytes = try Data(contentsOf: destination)
            guard bytes.count >= 84 else { return XCTFail("Expected a binary STL header.") }
            func word(_ offset: Int) -> UInt32 {
                bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            }
            func vector(_ offset: Int) -> SIMD3<Double> {
                SIMD3(Double(Float(bitPattern: word(offset))), Double(Float(bitPattern: word(offset + 4))),
                      Double(Float(bitPattern: word(offset + 8))))
            }
            let count = Int(word(80))
            guard count > 0, bytes.count == 84 + 50 * count else { return XCTFail("Expected complete binary STL facets.") }
            var edges: [Edge: Int] = [:]
            var volume = 0.0
            for offset in stride(from: 84, to: bytes.count, by: 50) {
                let a = vector(offset + 12), b = vector(offset + 24), c = vector(offset + 36)
                let cross = simd_cross(b - a, c - a)
                XCTAssertGreaterThan(simd_dot(vector(offset), cross), 0)
                volume += simd_dot(a, cross) / 6
                for (start, end) in [(a, b), (b, c), (c, a)] { edges[Edge(start: start, end: end), default: 0] += 1 }
            }
            XCTAssertTrue(edges.allSatisfy { edge, occurrences in
                occurrences == 1 && edges[Edge(start: edge.end, end: edge.start)] == 1
            })
            XCTAssertEqual(volume, expectedVolume, accuracy: expectedVolume * 0.01)
        }
    }

    func testSTLRejectsMergedSlotWallsWithoutOverwritingDestination() async throws {
        let geometry = GeometryService(resources: resources)
        let directory = try temporaryFolder()
        func plate(gap: Double) async throws -> Solid {
            var sketch = SketchDraft()
            try sketch.rectangle(Point2(-15, 0), Point2(15, 60))
            let side = gap / 2
            let slot = [Point2(-2, 5), Point2(2, 5), Point2(2, 20), Point2(side, 20), Point2(side, 40),
                        Point2(2, 40), Point2(2, 55), Point2(-2, 55), Point2(-2, 40), Point2(-side, 40),
                        Point2(-side, 20), Point2(-2, 20)]
            for (start, end) in zip(slot, slot.dropFirst() + slot.prefix(1)) {
                sketch.entities.append(SketchEntity(.line(start, end)))
            }
            let solids = try await geometry.extrude(sketch, frame: SketchFrame(.xy), distance: 5)
            XCTAssertEqual(solids.count, 1)
            return try XCTUnwrap(solids.first?.solid)
        }

        let stock = try await plate(gap: 0.001)
        let move = RigidTransform(translation: SIMD3(90_000, 0, 0))
        let distantStock = try await geometry.transform(stock, by: move)
        let widerStock = try await geometry.transform(plate(gap: 0.008), by: move)
        let destination = directory.appendingPathComponent("Stock.stl")
        let local = GeometryService.ExchangeBody(solid: stock, name: "Local Stock")
        let wider = GeometryService.ExchangeBody(solid: widerStock, name: "Wider Stock")
        // Two overlapping bodies remain independent export items.
        try await STEPDestination.write(to: destination) { try await geometry.writeSTL([local, local, wider], to: $0) }
        let previous = try Data(contentsOf: destination)
        XCTAssertEqual(previous.count, 84 + 3 * 64 * 50)

        do {
            try await STEPDestination.write(to: destination) {
                try await geometry.writeSTL([local, .init(solid: distantStock, name: "Distant Stock")], to: $0)
            }
            XCTFail("Float32 rounding must not merge the opposing walls of one slot.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .invalidShape)
            XCTAssertTrue(error.message.contains("STL precision would merge solid boundaries"))
        }
        XCTAssertEqual(try Data(contentsOf: destination), previous)

        let step = directory.appendingPathComponent("Distant Stock.step")
        try await geometry.writeSTEP([.init(solid: distantStock, name: "Distant Stock")], to: step)
        let imported = try await geometry.importSTEP(step)
        let restored = try await geometry.decodeBRep(XCTUnwrap(imported.solids.first).payload, requiringSingleSolid: true)
        let properties = try await geometry.properties(of: restored)
        XCTAssertEqual(properties.minimum.x, 89_985, accuracy: 1e-7)
        XCTAssertEqual(properties.volume, 8_399.9, accuracy: 1e-6)
    }

    func testFailedSTEPWritePreservesDestination() async throws {
        let folder = try temporaryFolder()
        let target = folder.appendingPathComponent("box.step")
        let original = Data("original".utf8)
        try original.write(to: target)
        do {
            try await STEPDestination.write(to: target) { staged in
                try Data("partial".utf8).write(to: staged)
                throw CocoaError(.fileWriteUnknown)
            }
            XCTFail("Expected write failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["box.step"])
    }

    @MainActor
    func testMetalDrawProducesSolidPixels() async throws {
        let geometry = GeometryService(resources: resources)
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        let scene = try await geometry.scene(for: box)
        let renderer = try ViewportRenderer()
        try renderer.setMesh(scene.mesh)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = 256
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size,
                                                                      height: size, mipmapped: false)
        colorDescriptor.storageMode = .shared
        colorDescriptor.usage = .renderTarget
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size,
                                                                      height: size, mipmapped: false)
        depthDescriptor.storageMode = .private
        depthDescriptor.usage = [.renderTarget, .shaderRead]
        let color = try XCTUnwrap(renderer.device.makeTexture(descriptor: colorDescriptor))
        let depth = try XCTUnwrap(renderer.device.makeTexture(descriptor: depthDescriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = ViewportRenderer.background
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        func render(split: Double? = nil, section: ViewportSection? = nil, light: Bool = false) async throws -> [UInt8] {
            let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            XCTAssertTrue(renderer.encode(on: command, pass: pass, camera: camera, aspect: 1, blueprintSplit: split,
                                          section: section, light: light))
            await withCheckedContinuation { continuation in
                command.addCompletedHandler { _ in continuation.resume() }
                command.commit()
            }
            XCTAssertEqual(command.status, .completed)
            XCTAssertNil(command.error)
            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            pixels.withUnsafeMutableBytes { destination in
                if let baseAddress = destination.baseAddress {
                    color.getBytes(baseAddress, bytesPerRow: size * 4,
                                   from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
                }
            }
            return pixels
        }
        func assertLenses(_ pixels: [UInt8], shaded: [UInt8], blueprint: [UInt8],
                          file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue((0..<size).allSatisfy { row in
                let left = row * size * 4
                let divider = left + size * 2
                let right = left + size * 4
                return pixels[left..<divider] == shaded[left..<divider]
                    && pixels[divider..<right] == blueprint[divider..<right]
            }, "Each half must match its own full-frame projection at the divider.", file: file, line: line)
        }
        let pixels = try await render()
        let solidPixels = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 1] > 60 }.count
        XCTAssertGreaterThan(solidPixels, 3_000, "The OCCT solid must appear in the Metal color buffer.")
        XCTAssertLessThan(solidPixels, size * size - 3_000, "The fitted camera must leave visible background.")
        let center = (size / 2 * size + size / 2) * 4
        XCTAssertGreaterThan(pixels[center + 1], 60, "The fitted solid must cover the viewport center.")
        camera.interpolateProjection(to: .perspective, from: 0, progress: 0.5)
        let midpoint = try await render()
        let midpointSplit = try await render(split: 0.5)
        camera.projection = .perspective
        let perspective = try await render()
        let perspectiveSplit = try await render(split: 0.5)
        XCTAssertNotEqual(midpoint, pixels)
        XCTAssertNotEqual(midpoint, perspective)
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
        let normal = try await render()
        let section = try await render(split: 0.5, section: plane)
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
        let perspectiveSection = try await render(split: 0.5, section: plane)
        let uncutPerspective = try await render()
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
        let probe = SIMD2<Float>(128, 128)
        let dimensions = CGSize(width: size, height: size)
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
            let p = camera.matrix(aspect: 1) * SIMD4(world, 1)
            let x = Int((p.x / p.w + 1) * Float(size) / 2)
            let y = Int((1 - p.y / p.w) * Float(size) / 2)
            let index = (y * size + x) * 4
            return index..<index + 4
        }
        let stockPixel = pixel(at: scene.properties)
        let resultPixel = pixel(at: rightScene.properties)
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
        let slotPreview = try await render(split: 0.5)
        let background = clippedAway[0..<4]
        for side in [-1, 1] {
            let open = center + side * 5 * 4
            let material = center + side * 20 * 4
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
        let sphere = try XCTUnwrap(spheres.first?.solid)
        let sphereScene = try await geometry.scene(for: sphere)
        XCTAssertFalse(sphereScene.mesh.edges.contains { $0.role == .feature })
        try renderer.setMesh(sphereScene.mesh)
        renderer.bodyAppearance = .init()
        camera = Camera()
        camera.fit(minimum: sphereScene.properties.minimum, maximum: sphereScene.properties.maximum)

        func matches(_ pixels: [UInt8], at offset: Int, rgb: SIMD3<Int>) -> Bool {
            abs(Int(pixels[offset + 2]) - rgb.x) <= 1
                && abs(Int(pixels[offset + 1]) - rgb.y) <= 1
                && abs(Int(pixels[offset]) - rgb.z) <= 1
        }
        func inkPixels(_ pixels: [UInt8], rgb: SIMD3<Int>) -> [Int] {
            (0..<size * size).filter { $0 % size >= size / 2 && matches(pixels, at: $0 * 4, rgb: rgb) }
        }
        let sphereShaded = try await render()
        let sphereBlueprint = try await render(split: 0.5)
        let darkInk = SIMD3(122, 191, 230)
        let outline = inkPixels(sphereBlueprint, rgb: darkInk)
        XCTAssertGreaterThan(outline.count, 80, "A smooth sphere needs visible ink along its projected contour.")
        XCTAssertTrue(outline.allSatisfy { pixel in
            [pixel - 1, pixel + 1, pixel - size, pixel + size].contains { adjacent in
                adjacent >= 0 && adjacent < size * size && sphereShaded[(adjacent * 4)..<(adjacent * 4 + 4)] == background
            }
        }, "Only pixels beside the real silhouette receive ink.")
        XCTAssertTrue((0..<size).allSatisfy { row in
            let start = row * size * 4
            let left = start..<(start + size * 2)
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

    @MainActor
    func testComparisonPicksUseTheVisibleLensAndDrawableDivider() async throws {
        let geometry = GeometryService(resources: resources)
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        let scene = try await geometry.scene(for: box)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 512, height: 512)
        func screen(_ world: SIMD3<Float>, projection: Camera.Projection) -> SIMD2<Float> {
            let clip = camera.matrix(aspect: 1, projection: projection) * SIMD4(world, 1)
            return SIMD2(clip.x, clip.y) / clip.w * 256 + SIMD2(repeating: 256)
        }
        let shadedCorner = screen(SIMD3(0, 0, 25), projection: .perspective)
        let blueprintVertex = SIMD3<Float>(60, 40, 25)
        let blueprintCorner = screen(blueprintVertex, projection: .orthographic)
        let ghostCorner = screen(blueprintVertex, projection: .perspective)

        let expectedBlueprint = try XCTUnwrap(ViewportPick.find(point: blueprintCorner, size: size, camera: camera,
                                                               bodies: [body], kind: .vertex, target: nil))
        camera.projection = .perspective
        let expectedShaded = try XCTUnwrap(ViewportPick.find(point: shadedCorner, size: size, camera: camera,
                                                            bodies: [body], kind: .vertex, target: nil))
        func pickCorner(_ point: SIMD2<Float>) -> SceneDocument.Pick? {
            ViewportPick.find(point: point, size: size, camera: camera, bodies: [body],
                              kind: .vertex, target: nil, split: 0.5)
        }
        XCTAssertEqual(pickCorner(shadedCorner)?.key, expectedShaded.key)
        XCTAssertEqual(pickCorner(blueprintCorner)?.key, expectedBlueprint.key)
        XCTAssertNil(pickCorner(ghostCorner))

        func sketch(_ x: Double) -> ViewportSketchPath {
            .init(reference: .init(profile: CADID(), entity: CADID(), isAxis: false),
                  points: [SIMD3(x, 10, 12.5), SIMD3(x, 30, 12.5)])
        }
        let shadedSketch = sketch(29.5)
        let blueprintSketch = sketch(30.5)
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

    @MainActor
    func testPicksRetainSubmillimeterWorldCoordinatesFarFromOrigin() async throws {
        let geometry = GeometryService(resources: resources)
        var rectangle = SketchDraft()
        try rectangle.rectangle(.zero, Point2(8, 6))
        let extruded = try await geometry.extrude(rectangle, frame: SketchFrame(.xy), distance: 4)
        let stock = try XCTUnwrap(extruded.first?.solid)
        let placement = SIMD3<Double>(95_000.3735, -93_000.125375, 91_000.501875)
        let solid = try await geometry.transform(stock, by: .init(translation: placement))
        let scene = try await geometry.scene(for: solid)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = CGSize(width: 512, height: 512)
        let pointOnTop = placement + SIMD3(2.203125, 1.8125, 4)

        func cursor(for world: SIMD3<Double>) -> SIMD2<Float> {
            let clip = camera.matrix(aspect: 1, relativeTo: placement) * SIMD4(SIMD3<Float>(world - placement), 1)
            return (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        }

        for projection in [Camera.Projection.orthographic, .perspective] {
            camera.projection = projection
            let pick = try XCTUnwrap(ViewportPick.find(point: cursor(for: pointOnTop), size: size, camera: camera,
                                                       bodies: [body], kind: .face, target: nil, planarFacesOnly: true))
            XCTAssertEqual(pick.version, body.version)
            let location = try XCTUnwrap(pick.location)
            XCTAssertLessThan(simd_distance(location, pointOnTop), 0.00005)
        }

        camera.projection = .orthographic
        let section = ViewportSection(axis: .z, offset: placement.z + 2.25, keepPositive: false)
        let bottom = try XCTUnwrap(ViewportPick.find(point: cursor(for: pointOnTop), size: size, camera: camera,
                                                     bodies: [body], kind: .face, target: nil, section: section))
        XCTAssertEqual(try XCTUnwrap(bottom.location).z, placement.z, accuracy: 0.00005)
        let surface = try await geometry.section(of: solid, origin: section.origin, normal: section.normal)
        let slices = [ViewportSectionGeometry.Slice(body: body.version, surface: try XCTUnwrap(surface))]
        XCTAssertNil(ViewportPick.find(point: cursor(for: pointOnTop), size: size, camera: camera,
                                       bodies: [body], kind: .face, target: nil, section: section, sectionSurfaces: slices))
        XCTAssertEqual(ViewportPick.find(point: cursor(for: pointOnTop), size: size, camera: camera,
                                         bodies: [body], kind: .body, target: nil, section: section, sectionSurfaces: slices)?.version,
                       body.version)

        let sketch = ViewportSketchPath(reference: .init(profile: CADID(), entity: CADID(), isAxis: false),
                                        points: [pointOnTop - SIMD3(0, 0.75, 0), pointOnTop + SIMD3(0, 0.75, 0)])
        XCTAssertEqual(ViewportPick.findSelection(point: cursor(for: pointOnTop), size: size, camera: camera,
                                                  bodies: [], sketches: [sketch], sketchesOnly: true), .sketch(sketch.reference))
    }

    @MainActor
    func testPicksNarrowStepOnAWideSolidWithPreciseSectionClipping() async throws {
        let geometry = GeometryService(resources: resources)
        let left = 89_999.9999
        let right = 90_000.0014
        let outline = [Point2.zero, Point2(right, 0), Point2(right, 2), Point2(left, 2), Point2(left, 1), Point2(0, 1)]
        let draft = SketchDraft(entities: outline.indices.map { index in
            SketchEntity(.line(outline[index], outline[(index + 1) % outline.count]))
        })
        let extruded = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 4)
        let scene = try await geometry.scene(for: XCTUnwrap(extruded.first?.solid))
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        let center = SIMD3((left + right) / 2, 1.65, 4)
        let fitOffset = SIMD3<Double>(repeating: 0.004)
        camera.fit(minimum: center - fitOffset, maximum: center + fitOffset)
        let size = CGSize(width: 512, height: 512)

        func pick(at world: SIMD3<Double>, section: ViewportSection? = nil) -> SceneDocument.Pick? {
            let transform = camera.matrix(aspect: 1, relativeTo: camera.center)
            let clip = transform * SIMD4(SIMD3<Float>(world - camera.center), 1)
            let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            return ViewportPick.find(point: cursor, size: size, camera: camera, bodies: [body], kind: .face,
                                     target: nil, section: section, planarFacesOnly: true)
        }

        let inside = center + SIMD3(0.00045, 0.0002, 0)
        let hit = try XCTUnwrap(pick(at: inside))
        XCTAssertEqual(hit.version, body.version)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(hit.location), inside), 0.000001)
        XCTAssertNil(pick(at: SIMD3(left - 0.0006, center.y, center.z)))

        let section = ViewportSection(axis: .x, offset: center.x, keepPositive: true)
        let clipped = center - SIMD3(0.00045, 0, 0)
        XCTAssertNotNil(pick(at: clipped))
        XCTAssertNil(pick(at: clipped, section: section))
        XCTAssertEqual(pick(at: inside, section: section)?.key, hit.key)
    }
}
