import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class HardwareCatalogTests: XCTestCase {
    @MainActor func testAngledGridDrawingFindsTheRotatedRimsAndLabelsSignedSteps() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 80), thickness: 8, geometry: service)
        let top = try await stock.topFace(at: 8, geometry: service)
        let origin = SIMD3<Double>(40, 40, 8)
        let grid = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 12, rowSpacing: -14, angle: .pi / 6)
        let drill = try HoleParameters(frame: top.frame, center: local(origin, on: top.frame),
                                       diameter: 4, depth: .throughAll, pattern: .rectangular(grid),
                                       omittedPositions: [.rectangular(row: 1, column: 2)])
        let cut = try await add(.hole(drill), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let body = try bodyFor(cut.id, in: history)
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Diagonal grid", sectionFraction: 0.5,
                                                        in: history.current, geometry: service)
        let note = try XCTUnwrap(sheet.holes.first { $0.id == cut.id })
        XCTAssertNil(note.issue)
        XCTAssertTrue(note.lines.contains("Grid 3×2 · +30°"), "\(note.lines)")
        XCTAssertTrue(note.lines.contains("Col +12 mm · Row \(Dimensions.format(-14, unit: .mm)) mm"))
        XCTAssertEqual(note.centers.count, 5)
        let column = Point2(6 * sqrt(3.0), 6), row = Point2(7, -7 * sqrt(3.0))
        for displacement in [Point2.zero, column * 2, row, row + column, row + column * 2] {
            let position = top.frame.world(drill.center + displacement)
            let entry = try XCTUnwrap(note.centers.first { simd_distance($0.world, position) < 1e-6 })
            XCTAssertNotNil(sheet.visibleEntries[.top]?[entry.id])
        }
        let mirrored = BlueprintHoleAnnotation(hole: drill, unit: .mm, diagnostics: nil, angularSense: -1)
        XCTAssertTrue(mirrored.lines.contains("Grid 3×2 · \(Dimensions.formatAngle(-.pi / 6))°"))
    }

    @MainActor func testPointPatternDrawingKeepsTheSourceHoleAtTheTranslatedRim() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let top = try await stock.topFace(at: 12, geometry: service)
        let origin = SIMD3<Double>(20, 14, 12)
        let preset = HolePreset(size: .m6, kind: .socketHeadClearance)
        let drill = try HoleParameters(frame: top.frame, center: local(origin, on: top.frame),
                                       diameter: preset.diameter, depth: .throughAll,
                                       entrance: XCTUnwrap(preset.socketHeadEntrance), preset: preset)
        let cut = try await add(.hole(drill), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let source = try bodyFor(cut.id, in: history)
        // Neither the seed nor the sketch plane coincides with the original hole.
        let points = [SketchEntity(.point(Point2(-8, 3))), SketchEntity(.point(Point2(80, -11)))]
        let layout = try await add(Feature.sketch(SketchDraft(entities: points), offset: 40), to: history)
        let pattern = try await add(.pointPattern(.init(centers: points.map(\.id))),
                                    inputs: [.target(source.version), .profile(layout.id)], to: history)
        let replay = try await roundTrip(history, named: "Point pattern sheet.maccad")
        let copy = try XCTUnwrap(replay.bodies.first { $0.version.featureId == pattern.id })
        let sheet = try await ShopDrawingSheet.prepare(for: copy, named: "Plate", sectionFraction: 0.5,
                                                        in: replay, geometry: service)
        let hole = try XCTUnwrap(sheet.holes.first { $0.id == cut.id })
        XCTAssertNil(hole.issue)
        XCTAssertTrue(hole.lines.contains { $0.contains("Counterbore Ø10.6 mm") }, "\(hole.lines)")
        let opening = try XCTUnwrap(hole.centers.first)
        assertDistance(opening.world, origin + SIMD3(88, -14, 0), accuracy: 1e-6)
        XCTAssertNotNil(sheet.visibleEntries[.top]?[opening.id])
    }

    private func seatEdge(_ body: EvaluatedBody, z: Double, radius: Double) throws -> FeatureInput {
        let mesh = body.scene.mesh
        let rim = try XCTUnwrap(mesh.circularEdges.first {
            abs(mesh.worldPoint($0.center).z - z) < 1e-7 && abs($0.radius - radius) < 1e-7
        })
        return .edge(body.version, try XCTUnwrap(mesh.edgeReferences[rim.key]))
    }

    @MainActor func testSeatedFastenerFollowsCounterboreWithGapAndTwistThroughReplay() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let top = try await stock.topFace(at: 12, geometry: service)
        func bore(x: Double, depth: Double) throws -> Feature.Parameters {
            .hole(try .init(frame: top.frame, center: local(SIMD3(x, 20, 12), on: top.frame), diameter: 4.5,
                            depth: .throughAll, entrance: .counterbore(diameter: 7.5, depth: depth)))
        }
        let hole = try await add(bore(x: 20, depth: 4), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let support = try bodyFor(hole.id, in: history)
        let seat = try seatEdge(support, z: 8, radius: 3.75)
        try await setParameters([.init(name: "lift", kind: .length, formula: .init("1.5 mm", unit: .mm)),
                                 .init(name: "clocking", kind: .angle, formula: .init("30 deg", unit: .mm))], in: history)
        let blank = try SocketHeadFastenerParameters(size: .m4, length: 10, seatAlignment: .init(referenceKind: .circularEdge))
        let fastener = try await add(.socketHeadFastener(blank), inputs: [seat], expressions: [
            .init(field: .alignmentGap, formula: ParameterFormula("lift", unit: .mm)),
            .init(field: .alignmentTwist, formula: ParameterFormula("clocking", unit: .mm))
        ], to: history)
        let version = try bodyFor(fastener.id, in: history).version
        func verify(_ part: PartEvaluation, at origin: SIMD3<Double>) throws {
            XCTAssertEqual(part.active[support.id], support.version)
            XCTAssertEqual(part.active[version.bodyId], version)
            let posed = part.authoredPlacement(for: version)
            assertDistance(posed.translation, origin)
            assertDistance(posed.rotation.act(SIMD3(1, 0, 0)), SIMD3(sqrt(3.0) / 2, 0.5, 0))
            let bounds = try XCTUnwrap(part.versions[version]).scene.properties
            assertDistance(bounds.minimum, origin - SIMD3(3.5, 3.5, 10), accuracy: 1e-6)
            assertDistance(bounds.maximum, origin + SIMD3(3.5, 3.5, 4), accuracy: 1e-6)
        }
        try verify(history.current, at: SIMD3(20, 20, 9.5))
        try await editFeature(hole.id, in: history, checkDownstream: true) { $0.parameters = try bore(x: 32, depth: 6) }
        try verify(history.current, at: SIMD3(32, 20, 7.5))
        let replay = try await roundTrip(history, named: "Seated socket head.maccad")
        XCTAssertEqual(replay.package.manifest.features.last?.inputs, [seat])
        try verify(replay, at: SIMD3(32, 20, 7.5))

        // Inserting a new operation before the fastener consumes its saved
        // support version even when the plate and hole themselves are cached.
        var stale = replay.package
        let moved = Feature(.transform(.init(translation: SIMD3(4, 0, 0))), inputs: [.target(support.version)])
        let index = try XCTUnwrap(stale.manifest.features.firstIndex { $0.id == fastener.id })
        stale.manifest.features.insert(moved, at: index)
        let result = try await PartEvaluator(geometry: service).evaluate(stale, reusing: replay)
        let failure = try XCTUnwrap(result.geometryFailures[fastener.id])
        XCTAssertEqual(failure.blockingReference, BlockingReference(featureID: moved.id, field: .support, reason: .consumedBody))
        XCTAssertNil(result.active[version.bodyId])
    }

    @MainActor func testFastenerSeatFollowsComponentAndFlipsOnBottomRim() async throws {
        let history = makeHistory()
        let (creation, component) = try await history.prepareCreateComponent(name: "Sleeve")
        try history.commit(creation)
        var outline = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 12)),
                                                            SketchEntity(.circle(center: .zero, radius: 2.25))]))
        outline.componentID = component
        var sleeve = Feature.extrude(outline.id, distance: 6)
        sleeve.componentID = component
        try await append([outline, sleeve], to: history)
        let seat = try seatEdge(bodyFor(sleeve.id, in: history), z: 0, radius: 2.25)
        func fastener(_ facing: RigidTransform.FaceAlignment.NormalRelation) throws -> Feature.Parameters {
            let alignment = try RigidTransform.FaceAlignment(gap: 1, normalRelation: facing, referenceKind: .circularEdge)
            return .socketHeadFastener(try .init(size: .m4, length: 8, seatAlignment: alignment))
        }
        let blank = try await add(fastener(.opposed), inputs: [seat], to: history)
        let version = try bodyFor(blank.id, in: history).version
        let initial = history.current.authoredPlacement(for: version)
        assertDistance(initial.translation, SIMD3(0, 0, -1))
        assertDistance(initial.rotation.act(SIMD3(0, 0, 1)), SIMD3(0, 0, -1))
        let pose = ComponentPlacement(translation: SIMD3(5, 20, 30), rotation: SIMD3(.pi / 2, 0, 0))
        try history.commit(await history.prepareComponentPlacement(component, placement: pose))
        let moved = history.current.authoredPlacement(for: version)
        assertDistance(moved.translation, SIMD3(5, 21, 30))
        assertDistance(moved.rotation.act(SIMD3(0, 0, 1)), SIMD3(0, 1, 0))
        try await editFeature(blank.id, in: history) { $0.parameters = try fastener(.same) }
        let flipped = history.current.authoredPlacement(for: version)
        assertDistance(flipped.translation, moved.translation)
        assertDistance(flipped.rotation.act(SIMD3(0, 0, 1)), SIMD3(0, -1, 0))
        let body = try XCTUnwrap(history.current.versions[version])
        XCTAssertEqual(body.scene.properties.minimum.y, 17, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.maximum.y, 29, accuracy: 1e-6)
    }

    @MainActor func testFastenerSeatRejectsInvalidRolesAndLostEdges() async throws {
        let plain = try SocketHeadFastenerParameters(size: .m3, length: 6)
        let saved = try JSONEncoder().encode(plain)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertNil(record["seatAlignment"])
        XCTAssertEqual(try JSONDecoder().decode(SocketHeadFastenerParameters.self, from: saved), plain)
        XCTAssertThrowsError(try SocketHeadFastenerParameters(size: .m3, length: 6, seatAlignment: .init()))
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let placed = try SocketHeadFastenerParameters(size: .m3, length: 6, seatAlignment: .init(referenceKind: .circularEdge))
        let missing = FeatureInput.edge(stock.version, "missing-seat")
        for inputs: [FeatureInput] in [[], [.face(stock.version, "face")], [missing, missing], [.target(stock.version)]] {
            var manifest = history.current.package.manifest
            manifest.features.append(Feature(.socketHeadFastener(placed), inputs: inputs))
            XCTAssertThrowsError(try manifest.validateResolved())
        }
        var package = history.current.package
        package.manifest.features.append(Feature(.socketHeadFastener(plain), inputs: [missing]))
        XCTAssertThrowsError(try package.manifest.validateResolved())
        let feature = Feature(.socketHeadFastener(placed), inputs: [missing])
        package.manifest.features[package.manifest.features.count - 1] = feature
        let result = try await PartEvaluator(geometry: service).evaluate(package)
        let failure = try XCTUnwrap(result.geometryFailures[feature.id])
        XCTAssertEqual(failure.kind, .reference)
        XCTAssertEqual(failure.fields, [.support])
        XCTAssertEqual(failure.blockingReference?.featureID, stock.version.featureId)
        XCTAssertEqual(failure.blockingReference?.reason, .missingReference)
        XCTAssertEqual(result.active, history.current.active)
    }

    func testSocketHeadClearanceMatchesEveryCatalogFastener() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        for size in HolePreset.Size.allCases {
            let preset = HolePreset(size: size, kind: .socketHeadClearance)
            let shaft = HolePreset(size: size, kind: .clearance)
            XCTAssertNil(shaft.socketHeadEntrance)
            XCTAssertNil(HolePreset(size: size, kind: .tapDrill).socketHeadEntrance)
            XCTAssertEqual(preset.diameter, shaft.diameter)
            let entrance = try XCTUnwrap(preset.socketHeadEntrance)
            guard case .counterbore(let diameter, let depth) = entrance else { return XCTFail(size.label) }
            XCTAssertEqual(depth, size.socketHead.height)
            XCTAssertEqual(diameter - size.socketHead.diameter, shaft.diameter - size.nominalDiameter, accuracy: 1e-12)
            XCTAssertGreaterThan(diameter, size.socketHead.diameter)
            let hole = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: preset.diameter,
                                          depth: .throughAll, entrance: entrance, preset: preset)
            XCTAssertEqual(try decoder.decode(HoleParameters.self, from: encoder.encode(hole)), hole)
        }
    }

    func testSocketHeadClearanceRejectsStaleSeatsAndLockedExpressions() throws {
        let preset = HolePreset(size: .m4, kind: .socketHeadClearance)
        func hole(_ entrance: HoleParameters.Entrance, depth: Double = 12) throws -> HoleParameters {
            try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: preset.diameter,
                               depth: .blind(depth), entrance: entrance, preset: preset)
        }
        let seat = try XCTUnwrap(preset.socketHeadEntrance)
        XCTAssertThrowsError(try hole(.standard))
        XCTAssertThrowsError(try hole(.countersink(diameter: 7.5, angle: .pi / 2)))
        XCTAssertThrowsError(try hole(.counterbore(diameter: 7, depth: 4)))
        XCTAssertThrowsError(try hole(.counterbore(diameter: 7.5, depth: 4.1)))
        XCTAssertThrowsError(try hole(seat, depth: 4))
        let valid = try hole(seat)
        let data = try JSONEncoder().encode(valid)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for field in ["diameter", "entranceDiameter", "entranceDepth"] {
            var changed = record
            changed[field] = try XCTUnwrap(record[field] as? Double) + 0.1
            let stale = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try JSONDecoder().decode(HoleParameters.self, from: stale), field)
        }
        let parameters = Feature.Parameters.hole(valid)
        // Even expressions that happen to match today would become stale on a size change.
        let driven: [(ModelInputError.Field, String)] = [(.diameter, "4.5 mm"), (.entranceDiameter, "7.5 mm"), (.entranceDepth, "4 mm")]
        for (field, text) in driven {
            let expression = FeatureExpression(field: field, formula: try ParameterFormula(text, unit: .mm))
            XCTAssertThrowsError(try parameters.resolving([expression], parameters: [:])) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [field])
            }
        }
        let blind = FeatureExpression(field: .blindDepth, formula: try ParameterFormula("8 mm", unit: .mm))
        XCTAssertEqual(try parameters.resolving([blind], parameters: [:]), .hole(try hole(seat, depth: 8)))
    }

    @MainActor func testSocketHeadClearancePlateReplaysAndChangesSize() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let top = try await stock.topFace(at: 12, geometry: service)
        func hole(_ size: HolePreset.Size) throws -> HoleParameters {
            let preset = HolePreset(size: size, kind: .socketHeadClearance)
            return try HoleParameters(frame: top.frame, center: local(SIMD3(20, 20, 12), on: top.frame),
                                      diameter: preset.diameter, depth: .throughAll,
                                      entrance: XCTUnwrap(preset.socketHeadEntrance), preset: preset)
        }
        let feature = try await add(.hole(hole(.m6)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        func verify(_ part: PartEvaluation, shaft: Double, seat: Double, depth: Double) throws {
            let body = try XCTUnwrap(part.versions[BodyVersion(stock.id, feature.id)])
            let removed = Double.pi / 4 * (seat * seat * depth + shaft * shaft * (12 - depth))
            XCTAssertEqual(stock.scene.properties.volume - body.scene.properties.volume, removed, accuracy: 1e-6)
            let mesh = body.scene.mesh
            for (z, diameter) in [(12.0, seat), (12 - depth, seat), (12 - depth, shaft), (0.0, shaft)] {
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs(mesh.origin.z + $0.center.z - z) < 1e-7 && abs(2 * $0.radius - diameter) < 1e-7
                }, "Missing Ø\(diameter) rim at \(z) mm.")
            }
        }
        try verify(history.current, shaft: 6.6, seat: 10.6, depth: 6)
        let inch = try hole(.uncQuarter20)
        try await editFeature(feature.id, in: history, checkDownstream: true) { $0.parameters = .hole(inch) }
        let replay = try await roundTrip(history, named: "Flush socket head.maccad")
        XCTAssertEqual(replay.package.manifest.features.last?.parameters, .hole(inch))
        try verify(replay, shaft: 7.14375, seat: 10.31875, depth: 6.35)
    }

    func testCatalogPreservesExactMetricAndUnifiedUnitsAndStrictHoleWire() throws {
        let metric = HolePreset(size: .m3, kind: .clearance)
        let unc = HolePreset(size: .uncQuarter20, kind: .tapDrill)
        let unf = HolePreset(size: .unfQuarter28, kind: .tapDrill)
        XCTAssertEqual(HolePreset.Size.allCases.count, 16)
        XCTAssertEqual(metric.diameter, 3.4, accuracy: 1e-12)
        XCTAssertEqual(HolePreset(size: .m3, kind: .tapDrill).diameter, 2.5, accuracy: 1e-12)
        XCTAssertEqual(HolePreset(size: .uncQuarter20, kind: .clearance).diameter, 7.14375, accuracy: 1e-12)
        XCTAssertEqual(unc.diameter, 5.1054, accuracy: 1e-12)
        XCTAssertEqual(unf.diameter, 5.4102, accuracy: 1e-12)
        XCTAssertEqual(unc.size.nominalDiameter, unf.size.nominalDiameter, accuracy: 1e-12)
        XCTAssertEqual(unc.size.pitch, 1.27, accuracy: 1e-12)
        XCTAssertEqual(unf.size.pitch, 25.4 / 28, accuracy: 1e-12)

        let custom = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3.75, depth: .throughAll)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let customData = try encoder.encode(custom)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: customData) as? [String: Any])
        XCTAssertNil(legacy["preset"])
        XCTAssertEqual(try decoder.decode(HoleParameters.self, from: customData), custom)

        let hole = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: unc.diameter, depth: .throughAll, preset: unc)
        let saved = try encoder.encode(hole)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(try decoder.decode(HoleParameters.self, from: saved).preset, unc)
        for badPreset: Any in [NSNull(), ["size": "unknown", "kind": "tapDrill"], ["size": "1/4-20", "kind": "unknown"],
                               ["size": "1/4-20", "kind": "tapDrill", "extra": true]] {
            var invalid = record
            invalid["preset"] = badPreset
            XCTAssertThrowsError(try decoder.decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: invalid)))
        }
        var wrongDiameter = record
        wrongDiameter["diameter"] = 5.2
        XCTAssertThrowsError(try decoder.decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: wrongDiameter)))
    }

    @MainActor func testNativeHolePresetUsesExactBoreThroughEditAndReusableInsertion() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let top = try await stock.topFace(at: 10, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(16, 16, 10)),
                        additive: false, generation: document.viewportGeneration)
        await document.beginCommandAndWait(.hole)
        let preset = HolePreset(size: .uncQuarter20, kind: .tapDrill)
        document.setHolePreset(preset)
        await document.previewCommand {
            $0.hole?.depthKind = .throughAll
            $0.hole?.entrance = .counterbore
            $0.hole?.entranceDiameter = "9 mm"
            $0.hole?.entranceDepth = "2 mm"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        let removed = Double.pi * (8 * pow(preset.diameter / 2, 2) + 2 * pow(9.0 / 2, 2))
        XCTAssertEqual(preview.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-6)
        XCTAssertEqual(preview.id, stock.id)
        document.applyPreview()
        let drilled = try document.firstBody()
        let feature = try XCTUnwrap(document.selectedRecord)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a native Hole feature.") }
        XCTAssertEqual(hole.preset, preset)
        XCTAssertFalse(feature.expressions.contains { $0.field == .diameter })
        let labels = try await ShopDrawingHoles.resolve(for: drilled, in: document.part, using: service)
        XCTAssertTrue(labels.flatMap(\.lines).contains { $0.contains(preset.label) }, "\(labels.flatMap(\.lines))")

        let destination = makeHistory(geometry: service)
        let copied = try await destination.prepareNativeInsertion(document.part, selection: .all)
        try destination.commit(copied)
        let copiedHole = try XCTUnwrap(destination.current.package.manifest.features.compactMap { feature -> HoleParameters? in
            if case .hole(let value) = feature.parameters { return value }
            return nil
        }.first)
        XCTAssertEqual(copiedHole.preset, preset)
        XCTAssertNotEqual(try firstBody(in: destination).id, stock.id)
        let inserted = try firstBody(in: destination)
        let linked = try await add(.bodyInstance(.init(translation: SIMD3(70, 0, 0))),
                                   inputs: [.target(inserted.version)], to: destination)
        let existing = Set(destination.current.package.manifest.features.map(\.id))
        let independent = try await destination.prepareIndependentInstance(linked.id)
        let copiedPresets = independent.result.package.manifest.features.compactMap { feature -> HolePreset? in
            guard !existing.contains(feature.id), case .hole(let copy) = feature.parameters else { return nil }
            return copy.preset
        }
        XCTAssertEqual(copiedPresets, [preset])
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Unified pilot.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        reopened.editFeature(feature.id)
        let editor = try XCTUnwrap(reopened.command)
        XCTAssertEqual(editor.hole?.preset, preset)
        let diameter = try XCTUnwrap(reopened.numericInput(.diameter, for: editor))
        await reopened.changeAndWait { diameter.setExact(5.3, unit: .mm, in: &$0) }
        XCTAssertNil(reopened.command?.hole?.preset)
        reopened.setHolePreset(preset)
        reopened.setHolePreset(nil)
        let customEditor = try XCTUnwrap(reopened.command)
        XCTAssertNil(customEditor.hole?.preset)
        XCTAssertEqual(try XCTUnwrap(customEditor.hole).dimensionValue(.diameter, unit: .mm), preset.diameter, accuracy: 1e-12)
        reopened.setHolePreset(preset)
        await reopened.applyCommand { diameter.setText("5.4 mm", in: &$0) }
        guard case .hole(let edited)? = reopened.selectedRecord?.parameters else { return XCTFail("Expected an edited Hole.") }
        XCTAssertNil(edited.preset)
        XCTAssertEqual(edited.diameter, 5.4, accuracy: 1e-12)
        reopened.undo()
        guard case .hole(let reverted)? = reopened.part.package.manifest.features.last?.parameters else { return XCTFail("Undo must restore the Hole.") }
        XCTAssertEqual(reverted.preset, preset)
    }

    @MainActor func testDrawingLabelsNewPresetShaftsAndOmitsInheritedShaftForCounterbore() async throws {
        let service = geometry
        let preset = HolePreset(size: .m3, kind: .clearance)
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let oldCenter = SIMD3<Double>(25, 20, 12)
        let bottomKey = try await stock.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: service)
        let bottom = try await service.frame(of: bottomKey, on: stock.scene.solid)
        let first = try await add(.hole(.init(frame: bottom, center: local(SIMD3(25, 20, 0), on: bottom),
                                            diameter: preset.diameter, depth: .blind(8))),
                                  inputs: [.target(stock.version), .face(stock.version, bottomKey)], name: "Existing Bore", to: history)
        let prior = try bodyFor(first.id, in: history)
        let currentTop = try await prior.topFace(at: 12, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let next = try await add(.hole(.init(frame: currentTop.frame, center: local(oldCenter, on: currentTop.frame), diameter: preset.diameter, depth: .throughAll,
                                            entrance: .counterbore(diameter: 7, depth: 2), pattern: .rectangular(grid), preset: preset)),
                                 inputs: [.target(prior.version), .face(prior.version, currentTop.key)], name: "Counterbore Pattern", to: history)
        let after = try bodyFor(next.id, in: history)
        let callouts = try await ShopDrawingHoles.resolve(for: after, in: history.current, using: service)
        let callout = try XCTUnwrap(callouts.first { $0.id == next.id })
        XCTAssertNil(callout.issue)
        XCTAssertTrue(callout.lines.contains { $0.contains("Counterbore") })
        XCTAssertFalse(callout.lines.contains { $0.contains(preset.label) }, "A common label would misrepresent the inherited shaft.")
    }

    @MainActor func testSketchCenterPresetAndBlindCountersinkKeepVerifiedLabels() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let top = try await stock.topFace(at: 10, geometry: service)
        var draft = SketchDraft()
        let first = try draft.positionedCircle(center: Point2(14, 12), radius: 2)
        let second = try draft.positionedCircle(center: Point2(39, 25), radius: 2)
        let layout = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: 14)),
                                   inputs: [.datum(.xy)], to: history)
        let preset = HolePreset(size: .m3, kind: .clearance)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.select(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(14, 12, 10)),
                        additive: false, generation: document.viewportGeneration)
        await document.beginCommandAndWait(.hole)
        document.setUsesHoleSketchCenters(true)
        document.setHoleLayoutSketch(layout.id)
        document.setHoleSketchCenters([first, second])
        document.setHolePreset(preset)
        await document.previewCommand {
            $0.hole?.depthKind = .blind
            $0.hole?.depth = "7 mm"
            $0.hole?.entrance = .countersink
            $0.hole?.entranceDiameter = "7 mm"
            $0.hole?.entranceAngle = "90 deg"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let drilled = try document.firstBody()
        let record = try XCTUnwrap(document.selectedRecord)
        guard case .hole(let parameters) = record.parameters else { return XCTFail("Expected sketch-center Hole parameters.") }
        XCTAssertEqual(parameters.sketchCenters, [first, second])
        XCTAssertEqual(parameters.preset, preset)
        let drawing = try await ShopDrawingHoles.resolve(for: drilled, in: document.part, using: service)
        let callout = try XCTUnwrap(drawing.first)
        XCTAssertEqual(callout.centers.count, 2)
        XCTAssertTrue(callout.lines.contains { $0.contains(preset.label) }, "\(callout.lines)")
        XCTAssertTrue(callout.lines.contains { $0.contains("Countersink") })
    }

    @MainActor func testSocketHeadBlankStartsAnEmptyDocumentAndKeepsItsHeadDatumThroughReplay() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        try await setParameters([.init(name: "grip_length", kind: .length, formula: .init("0.5", unit: .inch))], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.beginCommand(.fastenerBlank)
        let draft = try XCTUnwrap(document.command)
        let length = try XCTUnwrap(document.numericInput(.amount, for: draft))
        await document.previewCommand {
            $0.fastenerSize = .uncQuarter20
            length.setText("grip_length", in: &$0)
        }
        let size = HolePreset.Size.uncQuarter20
        let preview = try document.firstPreviewBody()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(preview.scene.properties.minimum.z, -12.7, accuracy: 1e-7)
        XCTAssertEqual(preview.scene.properties.maximum.z, size.socketHead.height, accuracy: 1e-7)
        XCTAssertEqual(preview.scene.properties.volume, expectedVolume(size, length: 12.7), accuracy: 1e-6)
        await document.changeAndWait { length.setText("0.05 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.previewCommand { length.setText("grip_length", in: &$0) }
        let acceptedPreview = try document.firstPreviewBody()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let fastener = try document.firstBody()
        let feature = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(fastener.id, acceptedPreview.id)
        XCTAssertEqual(feature.expressions.first { $0.field == .amount }?.formula.text, "grip_length")
        let head = try await fastener.topFace(at: size.socketHead.height, geometry: service)
        let headMaterial = SIMD3(size.socketHead.diameter / 2 - 0.2, 0, size.socketHead.height)
        let containsSocketCenter = try await service.contains(SIMD3(0, 0, size.socketHead.height), onPlanarFace: head.key, of: fastener.scene.solid)
        let containsHeadMaterial = try await service.contains(headMaterial, onPlanarFace: head.key, of: fastener.scene.solid)
        XCTAssertFalse(containsSocketCenter)
        XCTAssertTrue(containsHeadMaterial)
        let throughSocket = try await service.section(of: fastener.scene.solid,
                                                     origin: SIMD3(0, 0, size.socketHead.height - size.socketHead.socketDepth / 2),
                                                     normal: SIMD3(0, 0, 1))
        let belowSocket = try await service.section(of: fastener.scene.solid,
                                                   origin: SIMD3(0, 0, (size.socketHead.height - size.socketHead.socketDepth) / 2),
                                                   normal: SIMD3(0, 0, 1))
        let fullHead = Double.pi * pow(size.socketHead.diameter / 2, 2)
        let socketArea = sqrt(3.0) / 2 * pow(size.socketHead.socketAcrossFlats, 2)
        XCTAssertEqual(try XCTUnwrap(throughSocket).area, fullHead - socketArea, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(belowSocket).area, fullHead, accuracy: 1e-7)
        let exchanged = try await roundTripSTEP(fastener.scene.solid, geometry: service)
        let stepProperties = try await service.properties(of: exchanged)
        XCTAssertEqual(stepProperties.volume, fastener.scene.properties.volume, accuracy: 1e-6)

        var edited = document.part.package.manifest
        edited.setParameters([.init(name: "grip_length", kind: .length, formula: try .init("0.75", unit: .inch))])
        document.beginParameterEditing()
        await document.previewParametersAndWait(edited)
        XCTAssertTrue(document.canApplyParameterPreview(edited), document.error ?? "")
        document.applyParameterPreview(edited)
        let longer = try document.firstBody()
        XCTAssertEqual(longer.version, fastener.version)
        XCTAssertEqual(longer.scene.properties.minimum.z, -19.05, accuracy: 1e-7)
        XCTAssertEqual(longer.scene.properties.volume, expectedVolume(size, length: 19.05), accuracy: 1e-6)
        let retainedHead = try await service.plane(ofFace: head.key, on: longer.scene.solid)
        XCTAssertEqual(retainedHead.origin.z, size.socketHead.height, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.minimum.z, -12.7, accuracy: 1e-7)
        document.redo()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Quarter-inch socket head.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, longer.version)
        reopened.editFeature(feature.id)
        XCTAssertEqual(reopened.command?.kind, .fastenerBlank)
        XCTAssertEqual(reopened.command?.fastenerSize, .uncQuarter20)
    }

    func testEveryCatalogBlankBuildsOneAnalyticSolid() async throws {
        let service = geometry
        for size in HolePreset.Size.allCases {
            let parameters = try SocketHeadFastenerParameters(size: size, length: 12)
            let solid = try await service.socketHeadFastener(parameters, id: CADID())
            let properties = try await service.properties(of: solid)
            XCTAssertEqual(properties.solidCount, 1, size.label)
            XCTAssertEqual(properties.volume, expectedVolume(size, length: 12), accuracy: 1e-6, size.label)
            XCTAssertEqual(properties.minimum.z, -12, accuracy: 1e-7, size.label)
            XCTAssertEqual(properties.maximum.z, size.socketHead.height, accuracy: 1e-7, size.label)
        }
        XCTAssertThrowsError(try SocketHeadFastenerParameters(size: .m3, length: 0.05))
        XCTAssertThrowsError(try SocketHeadFastenerParameters(size: .m3, length: 1001))
    }

    private func expectedVolume(_ size: HolePreset.Size, length: Double) -> Double {
        let head = size.socketHead
        let cylinders = Double.pi * (pow(size.nominalDiameter / 2, 2) * length + pow(head.diameter / 2, 2) * head.height)
        let socket = sqrt(3.0) / 2 * pow(head.socketAcrossFlats, 2) * head.socketDepth
        return cylinders - socket
    }

    private func local(_ point: SIMD3<Double>, on frame: SketchFrame) -> Point2 {
        let offset = point - frame.origin
        return Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
    }
}
