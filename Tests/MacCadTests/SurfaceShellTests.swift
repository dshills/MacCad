import simd
import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class SurfaceShellTests: XCTestCase {
    @MainActor func testSplittingLinkedSymmetricThicknessKeepsTheFitAndBothExpressions() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let key = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let gauge = try DocumentParameter(name: "gauge", kind: .length, formula: .init("6 mm", unit: .mm))
        try await setParameters([gauge], in: history)
        let layer = Feature(.shell(try ShellParameters(thickness: 6, method: .thickenSymmetric)),
                            inputs: [.target(stock.version), .face(stock.version, key)],
                            expressions: [.init(field: .amount, formula: try .init("gauge", unit: .mm))])
        try await append([layer], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.editFeature(layer.id)
        var toggled = try XCTUnwrap(doc.command)
        let original = toggled.amount
        toggled.setShellDirection(.twoSided, unit: .mm)
        toggled.setShellDirection(.symmetric, unit: .mm)
        XCTAssertEqual(toggled.amount, original); XCTAssertTrue(toggled.shellOutwardThickness.isEmpty)
        await doc.applyCommand { $0.setShellDirection(.twoSided, unit: .mm) }
        let split = try XCTUnwrap(doc.part.package.manifest.features.first { $0.id == layer.id })
        XCTAssertEqual(InlineSolidDimension.fields(of: split.parameters).map { $0.0 }, [.amount, .outwardThickness])
        XCTAssertEqual(Set(split.expressions.map(\.field)), [.amount, .outwardThickness])
        let result = try doc.firstBody()
        XCTAssertEqual(result.scene.properties.minimum.z, 9, accuracy: 1e-5)
        XCTAssertEqual(result.scene.properties.maximum.z, 15, accuracy: 1e-5)
        doc.editFeature(layer.id)
        doc.setShellMode(.general)
        XCTAssertTrue(doc.command?.shellOutwardThickness.isEmpty == true)
        XCTAssertEqual(doc.command?.shellDirection, .inward)
    }

    @MainActor func testTwoSidedBoreUsesMaterialDirectionAndReportsTheCollapsingSide() async throws {
        let history = makeHistory()
        let ring = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                        SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([ring, .extrude(ring.id, distance: 12)], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let boreTriangle = try XCTUnwrap(mesh.faceKeys.indices.first { i in
            let v = mesh.vertices[Int(mesh.indices[i * 3])], p = mesh.worldPoint(v.position)
            return mesh.cylindricalFaceKeys.contains(mesh.faceKeys[i]) && hypot(p.x, p.y) < 11
        })
        let key = try XCTUnwrap(mesh.faceReferences[mesh.faceKeys[boreTriangle]])
        // On the inside face, inward grows into the metal and outward into the bore.
        let solid = try await geometry.shell(stock.scene.solid, opening: key, frame: nil, thickness: 3,
                                             method: .thickenTwoSided, outwardThickness: 1, id: CADID())
        let spans = try await geometry.properties(of: solid)
        XCTAssertEqual(spans.maximum.x, 13, accuracy: 1e-5)
        XCTAssertEqual(spans.volume, 12 * (169 - 81) * .pi, accuracy: 1e-4)
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: key, frame: nil, thickness: 3,
                                         method: .thickenTwoSided, outwardThickness: 10, id: CADID())
            XCTFail("Outward offset reached the bore axis")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape); XCTAssertEqual(failure.fields, [.outwardThickness])
        }
    }

    @MainActor func testTwoSidedLoftRetainsIndependentDimensionsThroughEditAndReopen() async throws {
        let history = try await guidedStock(round: true), stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.freeformFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.thickenFace = true
        command.shellOpening = key
        command.setShellDirection(.twoSided, unit: .mm)
        command.shellOutwardThickness = "1"
        let layer = try command.feature(unit: .mm)
        try await append([layer], to: history)
        let reopened = try await roundTrip(history), doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(layer.id)
        XCTAssertEqual(doc.command?.shellDirection, .twoSided)
        XCTAssertEqual(doc.command?.amountLabel, "Inward thickness")
        let before = try doc.firstBody(), origin = SIMD3<Double>(0, 0, 15), up = SIMD3<Double>(0, 0, 1)
        let first = try await geometry.section(of: before.scene.solid, origin: origin, normal: up)
        XCTAssertEqual(try XCTUnwrap(first).area, 33 * .pi, accuracy: 0.001)
        // A 3 mm inward step would fold at the steep end of this guide.
        await doc.changeAndWait { $0.amount = "3" }
        XCTAssertFalse(doc.canApplyPreview); XCTAssertEqual(try doc.firstBody().version, before.version)
        await doc.applyCommand { $0.amount = "1.5" }
        let after = try doc.firstBody()
        let second = try await geometry.section(of: after.scene.solid, origin: origin, normal: up)
        XCTAssertEqual(try XCTUnwrap(second).area, (49 - 4.5 * 4.5) * .pi, accuracy: 0.001)
        XCTAssertEqual(after.scene.properties.maximum.x, 16, accuracy: 1e-4); XCTAssertEqual(after.id, before.id)
    }

    @MainActor private func guidedStock(round: Bool) async throws -> PartHistory {
        let history = makeHistory()
        let sections = try [0.0, 30.0].map { z in
            if round { return Feature.sketch(.circleDraft(radius: 6), offset: z) }
            return try Feature.rectSketch(Point2(-6, -4), Point2(6, 4), offset: z)
        }
        let rail = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10), control2: Point2(18, 20), end: Point2(6, 30)))
        ]), on: .xz)
        var loft = ModelCommand(kind: .loft, amount: "")
        loft.loftProfiles = sections.map(\.id)
        loft.loftGuide = rail.id
        try await append(sections + [rail, loft.feature(unit: .mm)], to: history)
        return history
    }

    @MainActor func testBezierLoftFaceSelectionOffsetAndCurvatureLimit() async throws {
        let history = try await guidedStock(round: false)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let triangle = try XCTUnwrap(mesh.faceKeys.indices.first { i in
            mesh.freeformFaceKeys.contains(mesh.faceKeys[i]) && mesh.vertices[Int(mesh.indices[i * 3])].normal.x > 0.5
        })
        let key = try XCTUnwrap(mesh.faceReferences[mesh.faceKeys[triangle]])
        doc.selectFace(stock, key: key)
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.thickenFace == true); XCTAssertEqual(doc.command?.shellOpening, key)
        XCTAssertTrue(doc.shellOpeningLabel(key, on: stock.version).hasPrefix("Freeform"))
        doc.setShellMode(.general)
        XCTAssertNil(doc.command?.shellOpening)
        XCTAssertFalse(doc.shellOpeningChoices(for: stock.version).contains { $0.key == key })
        doc.setShellMode(.surface)
        doc.setShellOpening(key)
        await doc.applyCommand { $0.amount = "2"; $0.outwardShell = true }
        let result = try doc.firstBody()
        XCTAssertEqual(result.scene.properties.maximum.x, 17, accuracy: 1e-4)
        XCTAssertEqual(result.scene.properties.maximum.z, 30 + 2 * 1.2 / hypot(1, 1.2), accuracy: 1e-4)
        // At the crown x(z) = 15 - 0.04 (z - 15)², so an inward offset folds at 12.5 mm.
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: key, frame: nil, thickness: 13,
                                         method: .thickenInward, id: CADID())
            XCTFail("A folded patch must not become a solid")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.kind, .invalidShape) }
    }

    @MainActor func testGuidedBSplineSkinSurvivesReopenAndKeepsItsOuterRadius() async throws {
        let history = try await guidedStock(round: true), stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.freeformFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "1")
        command.offsetShell = true
        command.thickenFace = true
        command.shellOpening = key
        try await append([command.feature(unit: .mm)], to: history)
        let reopened = try await roundTrip(history), result = try firstBody(in: reopened)
        XCTAssertEqual(result.scene.properties.maximum.x, 15, accuracy: 1e-4)
        let section = try await geometry.section(of: result.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).area, .pi * 11, accuracy: 0.001)
    }

    @MainActor func testSymmetricWallKeepsBoreAndDownstreamSketchOnEachSkin() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                          SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.thickenFace = true
        command.shellDirection = .symmetric
        command.shellOpening = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let layer = try command.feature(unit: .mm)
        try await append([layer], to: history)
        let wall = try firstBody(in: history)
        // The rim walls can be ruled surfaces. Check the two loops and the
        // absence of a seam at the center plane independently of surface type.
        XCTAssertEqual(Set(wall.scene.mesh.faceKeys).count, 4)
        let cut = try await geometry.section(of: wall.scene.solid, origin: SIMD3(0, 0, 12), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(cut).area, 300 * .pi, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(cut?.perimeter), 60 * .pi, accuracy: 1e-4)
        var witnesses: [Feature] = []
        for sign in [-1.0, 1.0] {
            let face = try await wall.planarFace(normal: SIMD3(0, 0, sign), offset: 12 * sign + 1, geometry: geometry)
            let frame = try await geometry.frame(of: face, on: wall.scene.solid)
            witnesses.append(Feature(.sketch(.init(frame: frame, draft: .circleDraft(radius: 1))),
                                     inputs: [.face(wall.version, face)]))
        }
        try await append(witnesses, to: history)
        try await editFeature(layer.id, in: history, checkDownstream: true) {
            $0.parameters = .shell(try ShellParameters(thickness: 6, method: .thickenSymmetric))
        }
        let reopened = try await roundTrip(history), result = try firstBody(in: reopened)
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(result.scene.properties.volume, 1800 * .pi, accuracy: 1e-5)
        for (sketch, z) in zip(witnesses, [9.0, 15.0]) {
            XCTAssertEqual(try XCTUnwrap(reopened.sketches[sketch.id]).frame.origin.z, z, accuracy: 1e-6)
        }
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(layer.id)
        XCTAssertEqual(doc.command?.shellDirection, .symmetric)
        XCTAssertEqual(doc.command?.amountLabel, "Total thickness")
        doc.setShellMode(.general)
        XCTAssertEqual(doc.command?.shellDirection, .inward); XCTAssertEqual(doc.command?.shellMethod, .offset)
    }

    @MainActor func testSymmetricGuidedSleeveStraddlesTheOriginalSection() async throws {
        let history = try await guidedStock(round: true), stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.freeformFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let solid = try await geometry.shell(stock.scene.solid, opening: key, frame: nil, thickness: 2,
                                             method: .thickenSymmetric, id: CADID())
        let section = try await geometry.section(of: solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        // At the crown the two normal offsets of the 6 mm rim have radii 5 and 7.
        XCTAssertEqual(try XCTUnwrap(section).area, .pi * 24, accuracy: 0.001)
        let bounds = try await geometry.properties(of: solid)
        XCTAssertEqual(bounds.maximum.x, 16, accuracy: 1e-4)
    }

    @MainActor func testRetainedTrimmedFaceKeepsBoreAndChangesDirectionAfterReopening() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                          SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let body = try firstBody(in: history)
        var command = ModelCommand(kind: .shell, target: body.version, amount: "2")
        command.offsetShell = true
        command.thickenFace = true
        command.outwardShell = true
        command.shellOpening = try await body.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let layer = try command.feature(unit: .mm)
        try await append([layer], to: history)
        let reopened = try await roundTrip(history), result = try firstBody(in: reopened)
        XCTAssertEqual(result.scene.properties.volume, 600 * .pi, accuracy: 1e-5)
        XCTAssertEqual(result.scene.properties.maximum.z, 14, accuracy: 1e-5)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(layer.id)
        XCTAssertTrue(doc.command?.thickenFace == true)
        doc.changeCommand { $0.outwardShell = false }
        await doc.applyCommand { _ in }
        let changed = try doc.firstBody()
        XCTAssertEqual(changed.id, body.id); XCTAssertEqual(changed.scene.properties.minimum.z, 10, accuracy: 1e-5)
        XCTAssertEqual(changed.scene.properties.maximum.z, 12, accuracy: 1e-5)
    }

    @MainActor func testCylinderSkinAndCollapsedOffset() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let face = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.thickenFace = true
        command.shellOpening = face
        let skin = try command.feature(unit: .mm)
        try await append([skin], to: history)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 912 * .pi, accuracy: 1e-4)
        let centered = try await geometry.shell(stock.scene.solid, opening: face, frame: nil, thickness: 30,
                                                method: .thickenSymmetric, id: skin.id)
        let properties = try await geometry.properties(of: centered)
        XCTAssertEqual(properties.volume, 14400 * .pi, accuracy: 1e-4)
        XCTAssertEqual(properties.maximum.x, 35, accuracy: 1e-5)
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: face, frame: nil, thickness: 40,
                                         method: .thickenSymmetric, id: skin.id)
            XCTFail("A centered layer must stop when its inner radius reaches zero")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.kind, .invalidShape) }
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: face, frame: nil, thickness: 21,
                                         method: .thickenInward, id: skin.id)
            XCTFail("An inward offset must stop before the cylinder axis")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.kind, .invalidShape) }
    }

    @MainActor func testIndependentCylinderAndFloorRetainGaugeAcrossDirectionChanges() async throws {
        let history = makeHistory(), sketch = Feature.sketch(.circleDraft(.zero, radius: 20))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let side = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let base = try await stock.planarFace(normal: [0, 0, -1], geometry: geometry)
        let cap = try await stock.planarFace(normal: [0, 0, 1], geometry: geometry)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.shellOpening = cap
        command.addShellWall(side, thickness: 3, unit: .mm)
        command.addShellWall(base, thickness: 1, unit: .mm)
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        assertSolid(try firstBody(in: history).scene.properties, volume: (4800 - 289 * 11) * .pi, volumeAccuracy: 1e-4)
        try await editFeature(shell.id, in: history) {
            $0.inputs = [.target(stock.version), .face(stock.version, side)]
            $0.parameters = .shell(try .init(thickness: 2, method: .sealedOutward, wallThicknesses: [3]))
        }
        let reopened = try await roundTrip(history)
        assertSolid(try firstBody(in: reopened).scene.properties, volume: (529 * 16 - 4800) * .pi, volumeAccuracy: 1e-4)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        doc.changeCommand { $0.removeShellWall(side) }
        XCTAssertTrue(doc.independentShellWallChoices.contains { $0.key == side })
        let target = try XCTUnwrap(doc.command?.target), current = try XCTUnwrap(doc.part.versions[target]).scene.mesh
        let eligible = doc.shellOpeningChoices(for: target).map(\.key).filter { key in
            guard let ordinal = current.faceOrdinal(for: key) else { return false }
            return current.persistentPlanarFaceOrdinals.contains(ordinal) || current.isRoundWall(ordinal)
        }
        XCTAssertEqual(eligible.count, 3); XCTAssertEqual(doc.independentShellWallChoices.map(\.key), eligible)
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: cap, frame: nil, thickness: 2,
                                         method: .offset, walls: [side], wallThicknesses: [20], id: CADID())
            XCTFail("An independent wall must stop before the axis.")
        } catch is GeometryFailure {}
    }

    @MainActor func testDraftedConeThickensOnTheRequestedSide() async throws {
        let history = makeHistory(), sketch = Feature.sketch(.circleDraft(.zero, radius: 32))
        try await append([sketch, .extrude(sketch.id, distance: 48)], to: history)
        let blank = try firstBody(in: history)
        let bottom = try await blank.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let wall = try XCTUnwrap(blank.scene.mesh.cylindricalFaceKeys.compactMap { blank.scene.mesh.faceReferences[$0] }.first)
        let draft = Feature(.draft(try DraftParameters(angle: atan(0.25))),
                            inputs: [.target(blank.version), .face(blank.version, bottom), .face(blank.version, wall)])
        try await append([draft], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let cone = try XCTUnwrap(mesh.conicalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let top = try await stock.planarFace(normal: [0, 0, 1], geometry: geometry)
        let cup = try await geometry.shell(stock.scene.solid, opening: top, frame: nil, thickness: 2,
                                           method: .offset, walls: [cone], wallThicknesses: [3], id: CADID())
        let shape = try await geometry.properties(of: cup)
        let shifted = 3 / cos(atan(0.25)), r0 = 31.5 - shifted, r1 = 20 - shifted
        let cavity = Double.pi * 46 / 3 * (r0 * r0 + r0 * r1 + r1 * r1)
        assertSolid(shape, volume: stock.scene.properties.volume - cavity, volumeAccuracy: 1e-4)
        for method in [ShellParameters.Method.thickenInward, .thickenOutward, .thickenSymmetric] {
            let layer = try await geometry.shell(stock.scene.solid, opening: cone, frame: nil,
                                                 thickness: 1.25, method: method, id: CADID())
            let bounds = try await geometry.properties(of: layer)
            let radial = (method == .thickenSymmetric ? 0.625 : 1.25) * cos(atan(0.25))
            XCTAssertEqual(bounds.maximum.x, method == .thickenInward ? 32 : 32 + radial, accuracy: 1e-5)
        }
    }

    @MainActor func testRoundOutsideJoinsPreserveTheCavityAndDifferFromSharpCorners() async throws {
        let history = makeHistory(), sketch = try Feature.rectSketch(.zero, Point2(40, 30))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.outwardShell = true
        command.roundedShell = true
        command.shellOpening = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        let reopened = try await roundTrip(history), rounded = try firstBody(in: reopened)
        XCTAssertEqual(rounded.scene.properties.minimum.z, -2, accuracy: 1e-5)
        XCTAssertFalse(rounded.scene.mesh.cylindricalFaceKeys.isEmpty)
        XCTAssertLessThan(rounded.scene.properties.volume, 44 * 34 * 14 - 40 * 30 * 12)
        XCTAssertGreaterThan(rounded.scene.properties.volume, 5760.0)
    }
}

final class SurfaceShellPartBTests: XCTestCase {
    @MainActor private func sphericalStock(_ service: GeometryService, _ entities: [SketchEntity],
                                          origin: SIMD3<Double> = .zero) async throws -> (Solid, String) {
        let frame = SketchFrame(origin: origin, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let turned = try await service.revolve(SketchDraft(entities: entities), frame: frame,
                                               axis: (.zero, Point2(0, 12)), angle: 2 * .pi,
                                               mode: .newBody, outputs: [])
        let stock = try XCTUnwrap(turned.first?.solid), mesh = try await service.scene(for: stock).mesh
        let key = try XCTUnwrap(mesh.sphericalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        return (stock, key)
    }

    @MainActor func testSphericalCapThickeningPreservesTrimAngleAndPole() async throws {
        let service = geometry
        let (stock, key) = try await sphericalStock(service, [
            SketchEntity(.arc(center: .zero, radius: 10, startAngle: asin(0.6), sweep: acos(0.6))),
            SketchEntity(.line(Point2(0, 10), Point2(0, 6))), SketchEntity(.line(Point2(0, 6), Point2(8, 6)))
        ])
        // The cut follows the original radial rays, so the inner lip moves to y = 0.6 × 6.
        let cap = try await service.shell(stock, opening: key, frame: nil, thickness: 4, method: .thickenInward, id: CADID())
        let scene = try await service.scene(for: cap)
        assertSolid(scene.properties, volume: 0.8 * .pi * (1000 - 216) / 3)
        XCTAssertEqual(scene.properties.minimum.y, 3.6, accuracy: 1e-5)
        XCTAssertEqual(scene.mesh.sphericalFaceKeys.count, 2)
        let pole = try await service.wallThickness(of: cap, faceKey: key, at: SIMD3(0, 10, 0))
        XCTAssertEqual(pole.distance, 4, accuracy: 1e-5); XCTAssertEqual(pole.secondPoint.y, 6, accuracy: 1e-5)
    }

    @MainActor func testSphericalBeltThickensBothRimsAndKeepsReferencesAcrossEdits() async throws {
        let service = geometry
        let (stock, key) = try await sphericalStock(service, [
            SketchEntity(.arc(center: .zero, radius: 10, startAngle: -asin(0.6), sweep: 2 * asin(0.6))),
            SketchEntity(.line(Point2(8, 6), Point2(0, 6))), SketchEntity(.line(Point2(0, 6), Point2(0, -6))),
            SketchEntity(.line(Point2(0, -6), Point2(8, -6)))
        ])
        let seed = CADID()
        var references: Set<String>?
        for total in [2.0, 6.0] {
            let belt = try await service.shell(stock, opening: key, frame: nil, thickness: total,
                                               method: .thickenSymmetric, id: seed)
            let scene = try await service.scene(for: belt), outer = 10 + total / 2, inner = 10 - total / 2
            let sector = outer * outer * outer - inner * inner * inner
            assertSolid(scene.properties, volume: 0.8 * .pi * sector)
            XCTAssertEqual(scene.properties.minimum.y, -0.6 * outer, accuracy: 1e-5)
            XCTAssertEqual(scene.properties.maximum.y, 0.6 * outer, accuracy: 1e-5)
            let mesh = scene.mesh
            let faces = Set(mesh.sphericalFaceKeys.compactMap { mesh.faceReferences[$0] })
            XCTAssertEqual(faces.count, 2)
            if let references { XCTAssertEqual(faces, references) }
            references = faces
        }
        do {
            _ = try await service.shell(stock, opening: key, frame: nil, thickness: 20, method: .thickenSymmetric, id: seed)
            XCTFail("The inner radius reached zero")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape); XCTAssertEqual(failure.fields, [.amount])
        }
    }

    @MainActor func testWholeSphereKeepsClosedCavityAndReversesDirectionOnConcaveSkin() async throws {
        let service = geometry, center = SIMD3<Double>(48, -37, 25)
        let (stock, key) = try await sphericalStock(service, [
            SketchEntity(.arc(center: .zero, radius: 10, startAngle: -.pi / 2, sweep: .pi)),
            SketchEntity(.line(Point2(0, 10), Point2(0, -10)))
        ], origin: center)
        let shell = try await service.shell(stock, opening: key, frame: nil, thickness: 2, method: .thickenOutward, id: CADID())
        let scene = try await service.scene(for: shell), span = SIMD3<Double>(repeating: 12)
        assertSolid(scene.properties, volume: 4 * .pi * (1728 - 1000) / 3, min: center - span, max: center + span)
        let section = try await service.section(of: shell, origin: center, normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).area, 44 * .pi, accuracy: 1e-4)
        // The retained R10 skin faces the void. Inward grows toward R13, outward toward R9.
        let layer = try await service.shell(shell, opening: key, frame: nil, thickness: 3,
                                            method: .thickenTwoSided, outwardThickness: 1, id: CADID())
        let result = try await service.properties(of: layer)
        assertSolid(result, volume: 4 * .pi * (2197 - 729) / 3)
        do {
            _ = try await service.shell(shell, opening: key, frame: nil, thickness: 3,
                                        method: .thickenTwoSided, outwardThickness: 10, id: CADID())
            XCTFail("The concave wall passed through the sphere center")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape); XCTAssertEqual(failure.fields, [.outwardThickness])
        }
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testWholeTorusThickensIntoTwoClosedSkins() async throws {
        let service = geometry
        let frame = SketchFrame(origin: .zero, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let ring = SketchDraft(entities: [SketchEntity(.circle(center: Point2(20, 0), radius: 5))])
        let turned = try await service.revolve(ring, frame: frame, axis: (.zero, Point2(0, 12)), angle: 2 * .pi,
                                               mode: .newBody, outputs: [])
        let stock = try XCTUnwrap(turned.first?.solid), mesh = try await service.scene(for: stock).mesh
        let key = try XCTUnwrap(mesh.toroidalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let cases: [(ShellParameters.Method, Double, Double?, Double, Double)] = [
            (.thickenOutward, 1, nil, 5, 6), (.thickenInward, 1, nil, 4, 5), (.thickenTwoSided, 1, 2, 4, 7)
        ]
        for (method, thickness, outward, inner, outer) in cases {
            let skin = try await service.shell(stock, opening: key, frame: nil, thickness: thickness,
                                               method: method, outwardThickness: outward, id: CADID())
            let scene = try await service.scene(for: skin)
            assertSolid(scene.properties, volume: 40 * .pi * .pi * (outer * outer - inner * inner), volumeAccuracy: 1e-3)
            XCTAssertEqual(Set(scene.mesh.toroidalFaceKeys.compactMap { scene.mesh.faceReferences[$0] }).count, 2)
        }
    }

    @MainActor func testMoveFaceRejectsACornerThatOnlyTouchesAnotherPost() async throws {
        let (history, blank, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 5)
        let near = try Feature.rectSketch(Point2(5, 5), Point2(15, 15))
        let far = try Feature.rectSketch(Point2(25, 15), Point2(35, 25))
        try await append([near, .extrude(near.id, distance: 15, mode: .join, extraInputs: [.target(blank.version)])], to: history)
        let first = try firstBody(in: history)
        try await append([far, .extrude(far.id, distance: 15, mode: .join, extraInputs: [.target(first.version)])], to: history)
        let stock = try firstBody(in: history)
        let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), offset: 15, geometry: geometry)
        let clear = try await geometry.localFace(stock.scene.solid, key: side, parameters: .init(operation: .move, distance: 9), id: CADID())
        let moved = try await geometry.properties(of: clear)
        XCTAssertEqual(moved.volume - stock.scene.properties.volume, 900, accuracy: 1e-5)
        do {
            _ = try await geometry.localFace(stock.scene.solid, key: side, parameters: .init(operation: .move, distance: 10), id: CADID())
            XCTFail("The posts would share a single edge.")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.kind, .unsupportedTopology) }
    }

    @MainActor func testSpherePreselectionChoosesThickenWhileUnselectedStockDefaultsToSealed() async throws {
        let history = makeHistory()
        let profile = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.arc(center: .zero, radius: 10, startAngle: -.pi / 2, sweep: .pi)),
            SketchEntity(.line(Point2(0, 10), Point2(0, -10)))
        ]), on: .xz)
        try await append([profile], to: history)
        try await addBody(.revolve(.init(angle: 2 * .pi, axis: .sketchY)), inputs: [.profile(profile.id)], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.sphericalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.sealedShell == true)
        doc.cancelCommand()
        doc.selectCurrent(.init(kind: .face, version: stock.version, key: key))
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.thickenFace == true); XCTAssertEqual(doc.command?.shellOpening, key)
        XCTAssertTrue(doc.shellOpeningLabel(key, on: stock.version).hasPrefix("Sphere"))
        await doc.applyCommand { $0.amount = "2" }
        assertSolid(try doc.firstBody().scene.properties, volume: 4 * .pi * (1000 - 512) / 3)
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testReverseOpeningBossArrayAddsPostsAndCutsBlindPilots() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let key = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let mounts = ShellParameters.Mounts(pitchX: 32, pitchY: 20, ribLength: 0, pilotDepth: 9)
        let (body, feature) = try await addBody(.shell(try .init(thickness: 2, mounts: mounts)),
                                               inputs: [.target(stock.version), .face(stock.version, key)], to: history)
        let properties = try await geometry.properties(of: body.scene.solid)
        let posts = 4 * Double.pi * (16 * 8 - 2.25 * 9)
        XCTAssertEqual(properties.volume, 60 * 40 * 12 - 56 * 36 * 10 + posts, accuracy: 0.001)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.editFeature(feature.id)
        let draft = try XCTUnwrap(doc.command)
        XCTAssertTrue(draft.mountsEnabled); XCTAssertEqual(draft.mounts, mounts)
        await doc.applyCommand { $0.columnSpacing = "30"; $0.mounts.ribLength = 2 }
        XCTAssertGreaterThan(try doc.firstBody().scene.properties.volume, properties.volume)
        doc.editFeature(feature.id)
        let revised = try XCTUnwrap(doc.command)
        XCTAssertEqual(revised.mounts.pitchX, 30); XCTAssertEqual(revised.mounts.ribLength, 2)
        await doc.applyCommand { $0.mountsEnabled = false }
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, 60 * 40 * 12 - 56 * 36 * 10, accuracy: 0.001)
        XCTAssertThrowsError(try ShellParameters(thickness: 1, mounts: mounts))
        XCTAssertThrowsError(try ShellParameters(thickness: 2, mounts: .init(pitchX: 13)))
        XCTAssertThrowsError(try ShellParameters(thickness: 2, method: .thickenSymmetric, mounts: mounts))
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testLocalFaceEditsOnImportedRingPreviewReplayAndUndo() async throws {
        let history = makeHistory()
        let ring = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                        SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([ring, .extrude(ring.id, distance: 12)], to: history)
        let url = try temporaryFolder().appendingPathComponent("Ring.step")
        try await geometry.writeSTEP(firstBody(in: history).scene.solid, to: url)
        let input = try Data(contentsOf: url), doc = try await openSTEPDocument(at: url)
        defer { doc.cancelOperations() }
        let source = try doc.firstBody()
        let top = try await source.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let move = LocalFaceEdit(id: CADID(), version: source.version, key: top, operation: .move, editing: false, distance: -2)
        let start = doc.part.package.manifest.revision
        var outward = move
        outward.distance = 2
        let longer = try await outward.run(in: doc, revision: start, preview: true)
        XCTAssertEqual(longer.change, 600 * .pi, accuracy: 0.0001)
        let proof = try await move.run(in: doc, revision: start, preview: true)
        XCTAssertEqual(proof.change, -600 * .pi, accuracy: 0.0001)
        XCTAssertEqual(doc.part.package.manifest.revision, start)
        let moved = try await move.run(in: doc, revision: start, preview: false).body, mesh = moved.scene.mesh
        func wall(inner: Bool) throws -> String {
            let i = try XCTUnwrap(mesh.faceKeys.indices.first { i in
                let p = mesh.worldPoint(mesh.vertices[Int(mesh.indices[i * 3])].position)
                return mesh.cylindricalFaceKeys.contains(mesh.faceKeys[i]) && (hypot(p.x, p.y) < 11) == inner
            })
            return try XCTUnwrap(mesh.faceReferences[mesh.faceKeys[i]])
        }
        let exterior = LocalFaceEdit(id: CADID(), version: moved.version, key: try wall(inner: false), operation: .heal,
                                     editing: false, distance: nil)
        let revision = doc.part.package.manifest.revision
        do {
            _ = try await exterior.run(in: doc, revision: revision, preview: false)
            XCTFail("An outside cylinder is not a hole")
        } catch { XCTAssertEqual(doc.part.package.manifest.revision, revision) }
        let heal = LocalFaceEdit(id: CADID(), version: moved.version, key: try wall(inner: true), operation: .heal,
                                 editing: false, distance: nil)
        let filled = try await heal.run(in: doc, revision: revision, preview: false)
        XCTAssertEqual(filled.change, 1000 * .pi, accuracy: 0.0001)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 4000 * .pi, accuracy: 0.0001)
        doc.undo()
        await doc.waitUntilIdle()
        XCTAssertEqual(try doc.firstBody().version, moved.version); XCTAssertEqual(try Data(contentsOf: url), input)
    }

    func testSTLReferenceScaleBoundaryAndSection() throws {
        let ascii = Data("""
        solid wedge
        facet normal 0 0 0
        outer loop
        vertex 0 0 0
        vertex 1 0 0
        vertex 0 0 1
        endloop
        endfacet
        endsolid wedge
        """.utf8)
        let mesh = try MeshReference(data: ascii, scale: 25.4, offset: SIMD3(1,2,3))
        XCTAssertEqual(mesh.open.count, 3); XCTAssertEqual(mesh.maximum, SIMD3(26.4,2,28.4))
        let line = try XCTUnwrap(mesh.section(z: 15.7).first)
        XCTAssertEqual(simd_distance(line.a, line.b), 12.7, accuracy: 1e-10)
        XCTAssertThrowsError(try MeshReference(data: ascii, scale: 0))
        var binary = Data("solid".utf8) + Data(repeating: 0, count: 129)
        binary[80] = 1
        binary[110] = 128
        binary[111] = 63
        binary[130] = 128
        binary[131] = 63
        XCTAssertEqual(try MeshReference(data: binary, scale: 25.4, offset: SIMD3(1,2,3)).points, mesh.points)
        var malformed = binary
        malformed.replaceSubrange(84..<88, with: [0, 0, 128, 127]) // infinite normal
        XCTAssertThrowsError(try MeshReference(data: malformed, scale: 1))
        binary.removeLast()
        XCTAssertThrowsError(try MeshReference(data: binary, scale: 1))
    }

    func testSTLSectionAtRidgeAndCoplanarPatch() throws {
        func section(_ z: Int) throws -> [InspectionLine] {
            let ascii = """
            solid patch
            facet normal 0 0 0
            outer loop
            vertex 0 0 0
            vertex 3 4 0
            vertex 0 4 \(z)
            endloop
            endfacet
            facet normal 0 0 0
            outer loop
            vertex 3 4 0
            vertex 0 0 0
            vertex 3 0 \(z)
            endloop
            endfacet
            endsolid patch
            """
            return try MeshReference(data: Data(ascii.utf8), scale: 1).section(z: 0)
        }
        for side in [-1, 1] {
            let ridge = try section(side)
            XCTAssertEqual(ridge.count, 1)
            XCTAssertEqual(ridge.map { simd_distance($0.a, $0.b) }, [5])
        }
        let boundary = try section(0)
        XCTAssertEqual(boundary.map { simd_distance($0.a, $0.b) }.sorted(), [3, 3, 4, 4])
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testDeleteImportedFilletsAndKeepSourceImmutable() async throws {
        let (_, blank, _) = try await makeStockHistory(thickness: 8)
        let sides = blank.edgeKeys { points in
            points.allSatisfy { abs($0.z - 8) < 1e-4 } && abs(points.first!.x - points.last!.x) < 1e-4
        }
        XCTAssertEqual(sides.count, 2)
        let rounded = try await geometry.fillet(blank.scene.solid, edges: sides, radius: 2)
        let url = try temporaryFolder().appendingPathComponent("Blend.step")
        try await geometry.writeSTEP(rounded, to: url)
        let doc = try await openSTEPDocument(at: url)
        defer { doc.cancelOperations() }
        let source = try doc.firstBody(), mesh = source.scene.mesh
        let faces = mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }
        XCTAssertEqual(faces.count, 2)
        let rev = doc.part.package.manifest.revision
        var edit = LocalFaceEdit(id: CADID(), version: source.version, key: try XCTUnwrap(faces.first),
                                 operation: .remove, editing: false, additional: Array(faces.dropFirst()))
        let preview = try await edit.run(in: doc, revision: rev, preview: true)
        XCTAssertEqual(preview.body.scene.properties.volume, 60 * 40 * 8, accuracy: 1e-5)
        XCTAssertEqual(try doc.firstBody().version, source.version)
        edit.additional = [edit.key]
        do {
            _ = try await edit.run(in: doc, revision: rev, preview: false)
            XCTFail("Repeated face keys cannot remove two fillets")
        } catch { XCTAssertEqual(doc.part.package.manifest.revision, rev) }
        edit.additional = Array(faces.dropFirst())
        let applied = try await edit.run(in: doc, revision: rev, preview: false)
        XCTAssertEqual(applied.change, 2 * 40 * (4 - .pi), accuracy: 1e-4)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        XCTAssertTrue(try reopened.firstBody().scene.mesh.cylindricalFaceKeys.isEmpty)
    }

    @MainActor func testCrossingReplaceFaceFollowsOffsetGuideAndBlendsAtAcuteCorner() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry).key
        let plan = try Feature.rectSketch(Point2(70, 0), Point2(80, 40))
        let other = Feature.extrude(plan.id, distance: 8)
        try await append([plan, other], to: history)
        let guide = try bodyFor(other.id, in: history)
        let cap = try await guide.topFace(at: 8, geometry: geometry).key
        let angle = atan(0.1)
        let tilt = Feature(.localFace(try .init(operation: .tilt, tilt: .init(angle: angle, heading: .pi / 2))),
                           inputs: [.target(guide.version), .face(guide.version, cap)])
        try await append([tilt], to: history)
        let tilted = try bodyFor(tilt.id, in: history)
        let normal = SIMD3<Double>(0, sin(angle), cos(angle))
        let key = try await tilted.planarFace(normal: normal, geometry: geometry)
        let replace = Feature(.localFace(try .init(operation: .replace, distance: cos(angle))),
                              inputs: [.target(stock.version), .face(stock.version, top), .face(tilted.version, key)])
        try await append([replace], to: history)
        let reshaped = try bodyFor(replace.id, in: history)
        XCTAssertEqual(reshaped.scene.properties.maximum.z, 11, accuracy: 1e-5)
        XCTAssertEqual(reshaped.scene.properties.volume, 2400 * 9, accuracy: 1e-5)
        let newTop = try await reshaped.planarFace(normal: normal, geometry: geometry)
        let side = try await reshaped.planarFace(normal: [0, -1, 0], geometry: geometry)
        let blend = Feature(.localFace(try .init(operation: .curvatureBlend, distance: 2, secondSetback: 3, endScale: 1.5)),
                            inputs: [.target(reshaped.version), .face(reshaped.version, newTop), .face(reshaped.version, side)])
        try await append([blend], to: history)
        try await editFeature(other.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 7)) }
        let reopened = try await roundTrip(history)
        let edited = try bodyFor(blend.id, in: reopened)
        let loss = 151.0 / 720 * 360 * cos(angle) * (4.75 / 3)
        XCTAssertEqual(edited.scene.properties.volume, 19_200 - loss, accuracy: 1e-4)
    }

    @MainActor func testReplaceCylinderLinksInsideAndOutsideGuidesWithSignedAllowance() async throws {
        let (history, blank, _) = try await makeStockHistory(thickness: 8)
        _ = try await addHole(on: blank, at: [30, 20, 8], diameter: 10, in: history)
        let stock = try firstBody(in: history)
        let profile = Feature.sketch(.circleDraft(Point2(30, 20), radius: 4))
        let extrusion = Feature.extrude(profile.id, distance: 22)
        try await append([profile, extrusion], to: history)
        let shaft = try bodyFor(extrusion.id, in: history)
        func key(_ body: EvaluatedBody) throws -> String {
            let mesh = body.scene.mesh
            return try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        }
        let wall = try key(stock), guide = try key(shaft)
        let offset = try LocalFaceParameters(operation: .replace, distance: 0.25)
        let fit = Feature(.localFace(offset), inputs: [.target(stock.version), .face(stock.version, wall), .face(shaft.version, guide)])
        try await append([fit], to: history)
        let reopened = try await roundTrip(history)
        let matched = try bodyFor(fit.id, in: reopened)
        assertSolid(matched.scene.properties, volume: 19200 - 8 * .pi * 4.25 * 4.25, volumeAccuracy: 1e-4)
        let pin = try await geometry.localFace(shaft.scene.solid, key: guide, parameters: offset, additional: [wall],
                                               reference: stock.scene.solid, id: CADID())
        let pinProps = try await geometry.properties(of: pin)
        assertSolid(pinProps, volume: 22 * .pi * 4.75 * 4.75, volumeAccuracy: 1e-4)
        let shifted = try await geometry.transform(shaft.scene.solid, by: .init(translation: [0.1, 0, 0]))
        do {
            _ = try await geometry.localFace(stock.scene.solid, key: wall, parameters: offset, additional: [guide],
                                             reference: shifted, id: CADID())
            XCTFail("Skew or offset axes must not resize the stock.")
        } catch let failure as GeometryFailure {
            XCTAssertTrue(failure.message.contains("share an axis"), failure.message)
        }
    }

    @MainActor func testMoveStepAndReplaceWithLinkedPlane() async throws {
        let (history, blank, _) = try await makeStockHistory(thickness: 8)
        let step = try Feature.rectSketch(Point2(10, 10), Point2(30, 20))
        try await append([step, .extrude(step.id, distance: 11, mode: .join, extraInputs: [.target(blank.version)])], to: history)
        let stock = try firstBody(in: history), top = try await stock.topFace(at: 11, geometry: geometry).key
        let move = Feature(.localFace(try .init(operation: .move, distance: 2)),
                           inputs: [.target(stock.version), .face(stock.version, top)])
        try await append([move], to: history)
        let moved = try firstBody(in: history)
        XCTAssertEqual(moved.scene.properties.volume - stock.scene.properties.volume, 400, accuracy: 1e-5)
        let raised = try await moved.topFace(at: 13, geometry: geometry).key
        let plane = try Feature.rectSketch(Point2(80, 0), Point2(90, 12))
        let other = Feature.extrude(plane.id, distance: 16)
        try await append([plane, other], to: history)
        let reference = try bodyFor(other.id, in: history)
        let guide = try await reference.topFace(at: 16, geometry: geometry).key
        let replace = Feature(.localFace(try .init(operation: .replace, distance: -1)),
                              inputs: [.target(moved.version), .face(moved.version, raised), .face(reference.version, guide)])
        try await append([replace], to: history)
        let checked = try await roundTrip(history), edited = try bodyFor(replace.id, in: checked)
        XCTAssertEqual(edited.scene.properties.maximum.z, 15, accuracy: 1e-5)
        XCTAssertEqual(edited.scene.properties.volume, 60 * 40 * 8 + 20 * 10 * 7, accuracy: 1e-5)
        try await editFeature(other.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 11)) }
        let trimmed = try bodyFor(replace.id, in: history)
        XCTAssertEqual(trimmed.scene.properties.maximum.z, 10, accuracy: 1e-5)
        XCTAssertEqual(trimmed.scene.properties.volume, 60 * 40 * 8 + 20 * 10 * 2, accuracy: 1e-5)

        // A history reorder can retire the guide version before Replace Face.
        // Reusing the old result must give the same diagnostic as reopening.
        let source = try bodyFor(other.id, in: history)
        let sourceTop = try await source.topFace(at: 11, geometry: geometry).key
        let shift = Feature(.localFace(try .init(operation: .move, distance: 2)),
                            inputs: [.target(source.version), .face(source.version, sourceTop)])
        try await append([shift], to: history)
        var reordered = history.current.package
        let last = reordered.manifest.features.count - 1
        reordered.manifest.features.swapAt(last - 1, last)
        let reopened = try await history.prepareOpen(reordered)
        let incremental = try await history.prepareParameterEdit(reordered).result
        XCTAssertNotNil(reopened.states[replace.id]?.message)
        XCTAssertEqual(incremental.states[replace.id], reopened.states[replace.id])
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testSealedWallOverridesRoundTripAndRejectCollapse() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let base = try await stock.planarFace(normal: [0, 0, -1], geometry: geometry)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.sealedShell = true
        command.addShellWall(base, thickness: 1, unit: .mm)
        let shell = try command.feature(unit: .mm)
        XCTAssertEqual(shell.inputs, [.target(stock.version), .face(stock.version, base)])
        try await append([shell], to: history)
        let inward = try firstBody(in: history)
        assertSolid(inward.scene.properties, volume: 19_200 - 56 * 36 * 5, volumeAccuracy: 1e-5)
        try await editFeature(shell.id, in: history) {
            $0.parameters = .shell(try .init(thickness: 2, method: .sealedOutward, wallThicknesses: [1]))
        }
        let reopened = try await roundTrip(history)
        let outward = try firstBody(in: reopened)
        assertSolid(outward.scene.properties, volume: 64 * 44 * 11 - 19_200, volumeAccuracy: 1e-5)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        XCTAssertNil(doc.command?.shellOpening)
        XCTAssertEqual(doc.command?.shellWalls.count, 1)
        doc.changeCommand { $0.outwardShell = false }
        await doc.applyCommand { _ in }
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, inward.scene.properties.volume, accuracy: 1e-5)
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: nil, frame: nil, thickness: 2,
                                         method: .sealedInward, walls: [base], wallThicknesses: [7.5], id: CADID())
            XCTFail("The heavy floor leaves no space below the 2 mm roof.")
        } catch is GeometryFailure {}
    }

    @MainActor func testUnequalCurvatureSetbacksTaperAndRoundTrip() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let end = try await stock.planarFace(normal: [1, 0, 0], geometry: geometry)
        let side = try await stock.planarFace(normal: [0, 1, 0], geometry: geometry)
        let p = try LocalFaceParameters(operation: .curvatureBlend, distance: 6, secondSetback: 3, endScale: 0.5)
        let feature = Feature(.localFace(p), inputs: [.target(stock.version), .face(stock.version, end), .face(stock.version, side)])
        try await append([feature], to: history)
        let reopened = try await roundTrip(history)
        let expected = 2400.0 * 8 - (151.0 / 720) * 18 * 8 * (7.0 / 12)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, expected, accuracy: 1e-4)
        XCTAssertThrowsError(try LocalFaceParameters(operation: .curvatureBlend, distance: 6, endScale: -1))
        XCTAssertThrowsError(try LocalFaceParameters(operation: .faceBlend, distance: 6, secondSetback: 1))
    }

    @MainActor func testCurvatureBlendTracksSetbackAndRejectsOverreach() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let end = try await stock.planarFace(normal: [1, 0, 0], geometry: geometry)
        let side = try await stock.planarFace(normal: [0, 1, 0], geometry: geometry)
        let p = try LocalFaceParameters(operation: .curvatureBlend, distance: 6)
        let feature = Feature(.localFace(p), inputs: [.target(stock.version), .face(stock.version, end), .face(stock.version, side)])
        try await append([feature], to: history)
        let area = 2400.0 - (151.0 / 720) * 36
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, area * 8, accuracy: 1e-4)
        try await editFeature(stock.version.featureId, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 12)) }
        let reopened = try await roundTrip(history)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, area * 12, accuracy: 1e-4)
        let large = try LocalFaceParameters(operation: .curvatureBlend, distance: 45)
        do {
            _ = try await geometry.localFace(stock.scene.solid, key: end, parameters: large, additional: [side], id: CADID())
            XCTFail("The setback exceeds the shorter support.")
        } catch is GeometryFailure {}
    }

    @MainActor func testFaceBlendTracksSharedBoundaryAndRejectsSeparatedPlanes() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let end = try await stock.planarFace(normal: [1, 0, 0], geometry: geometry)
        let side = try await stock.planarFace(normal: [0, 1, 0], geometry: geometry)
        let opposite = try await stock.planarFace(normal: [-1, 0, 0], geometry: geometry)
        let p = try LocalFaceParameters(operation: .faceBlend, distance: 3)
        do {
            _ = try await geometry.localFace(stock.scene.solid, key: end, parameters: p, additional: [opposite], id: CADID())
            XCTFail("Disjoint faces cannot be blended.")
        } catch let error as GeometryFailure { XCTAssertEqual(error.kind, .unsupportedTopology) }
        let feature = Feature(.localFace(p), inputs: [.target(stock.version), .face(stock.version, end), .face(stock.version, side)])
        try await append([feature], to: history)
        let area = 60.0 * 40 - (1 - Double.pi / 4) * 9
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, area * 8, accuracy: 1e-5)
        try await editFeature(stock.version.featureId, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 12)) }
        let reopened = try await roundTrip(history)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, area * 12, accuracy: 1e-5)
        XCTAssertThrowsError(try LocalFaceParameters(operation: .faceBlend, distance: -1))
    }

    @MainActor func testFullRoundTracksThicknessAndRejectsNonAdjacentOrConsumedWalls() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let end = try await stock.planarFace(normal:[1,0,0], geometry:geometry)
        let top = try await stock.planarFace(normal:[0,0,1], geometry:geometry)
        let opposite = try await stock.planarFace(normal:[-1,0,0], geometry:geometry)
        let p = try LocalFaceParameters(operation:.fullRound)
        for pair in [(end,opposite), (top,end)] {
            do {
                _ = try await geometry.localFace(stock.scene.solid, key:pair.0, parameters:p,
                                                 additional:[pair.1], id:CADID())
                XCTFail("A full round requires adjacent faces and enough side length.")
            } catch let error as GeometryFailure { XCTAssertEqual(error.kind,.unsupportedTopology) }
        }
        let feature = Feature(.localFace(p),inputs:[.target(stock.version),.face(stock.version,end),.face(stock.version,top)])
        try await append([feature], to:history)
        let round = try firstBody(in:history)
        XCTAssertEqual(round.scene.properties.volume, 60*40*8 - (2 - Double.pi/2)*16*40, accuracy:1e-5)
        XCTAssertEqual(round.scene.mesh.cylindricalFaceKeys.count,1)
        try await editFeature(stock.version.featureId, in:history, checkDownstream:true) { $0.parameters = .extrude(.init(distance:12)) }
        let reopened = try await roundTrip(history)
        let changed = try firstBody(in:reopened)
        XCTAssertEqual(changed.scene.properties.volume,60*40*12 - (2 - Double.pi/2)*36*40,accuracy:1e-5)
        XCTAssertEqual(changed.version.bodyId,stock.version.bodyId)
        XCTAssertThrowsError(try LocalFaceParameters(operation:.fullRound, distance:1))
    }

    @MainActor func testInclinedFaceReplacementSpansBothSidesAndRejectsExcessTilt() async throws {
        let (_, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry).key
        let guide = try await geometry.rotate(stock.scene.solid, origin: SIMD3(10, 0, 10), normal: SIMD3(0, 1, 0), angle: atan(0.2))
        let offset = 3 / sqrt(1.04)
        let result = try await geometry.localFace(stock.scene.solid, key: top,
                                                  parameters: .init(operation: .replace, distance: offset),
                                                  additional: [top], reference: guide, id: CADID())
        let properties = try await geometry.properties(of: result)
        XCTAssertEqual(properties.maximum.z, 15, accuracy: 1e-5)
        XCTAssertEqual(properties.volume, 20 * 10 * 13, accuracy: 1e-5)
        let crossing = try await geometry.localFace(stock.scene.solid, key: top, parameters: .init(operation: .replace),
                                                    additional: [top], reference: guide, id: CADID())
        let bothSides = try await geometry.properties(of: crossing)
        XCTAssertEqual(bothSides.maximum.z, 12, accuracy: 1e-5)
        XCTAssertEqual(bothSides.volume, 20 * 10 * 10, accuracy: 1e-5)
        let steep = try await geometry.rotate(stock.scene.solid, origin: [10, 0, 10], normal: [0, 1, 0], angle: .pi * 0.4)
        do {
            _ = try await geometry.localFace(stock.scene.solid, key: top, parameters: .init(operation: .replace),
                                             additional: [top], reference: steep, id: CADID())
            XCTFail("A crossing plane above 60° must not produce a partial replacement.")
        } catch let error as GeometryFailure { XCTAssertEqual(error.kind, .invalidInput) }
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testImportedCylinderSizePreservesOppositeWallAndDownstreamEdit() async throws {
        let history = makeHistory()
        let ring = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                        SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([ring, .extrude(ring.id, distance: 12)], to: history)
        let file = try temporaryFolder().appendingPathComponent("Sleeve.step")
        try await geometry.writeSTEP(firstBody(in: history).scene.solid, to: file)
        let doc = try await openSTEPDocument(at: file)
        defer { doc.cancelOperations() }
        let source = try doc.firstBody(), mesh = source.scene.mesh
        var walls: [Int: String] = [:]
        for ordinal in mesh.cylindricalFaceKeys {
            let key = try XCTUnwrap(mesh.faceReferences[ordinal])
            let size = try await geometry.diameter(of: source.scene.solid, key: key, source: .face)
            walls[Int(size.rounded())] = key
        }
        let rev = doc.part.package.manifest.revision
        let wall = try XCTUnwrap(walls[40])
        doc.select(.init(kind: .face, version: source.version, key: wall), additive: false, generation: doc.viewportGeneration)
        await doc.resolveFaceEdit()?.value
        let tools = try XCTUnwrap(doc.canvasFaceTools(for: XCTUnwrap(doc.selectedCanvasPartTarget)))
        XCTAssertFalse(tools.actions.contains(.dimension), "An imported wall has no driving feature")
        XCTAssertTrue(doc.runCanvasFaceTool(.diameter, from: tools))
        var outer = try XCTUnwrap(doc.localFaceEditor)
        doc.localFaceEditor = nil
        XCTAssertEqual(outer.key, mesh.preferredFaceReference(wall))
        XCTAssertEqual(outer.operation, .diameter)
        outer.diameter = 44
        let preview = try await outer.run(in: doc, revision: rev, preview: true)
        XCTAssertEqual(preview.change, 84 * 12 * .pi, accuracy: 1e-5)
        XCTAssertEqual(try doc.firstBody().version, source.version)
        outer.diameter = 18
        do {
            _ = try await outer.run(in: doc, revision: rev, preview: false)
            XCTFail("The new boss diameter crosses the existing bore.")
        } catch { XCTAssertEqual(doc.part.package.manifest.revision, rev) }
        outer.diameter = 36
        let resized = try await outer.run(in: doc, revision: rev, preview: false).body
        XCTAssertEqual(resized.scene.properties.volume, 224 * 12 * .pi, accuracy: 1e-5)
        let size = try await geometry.diameter(of: resized.scene.solid, key: outer.key, source: .face)
        XCTAssertEqual(size, 36, accuracy: 1e-6)
        var inner = LocalFaceEdit(id: CADID(), version: resized.version, key: try XCTUnwrap(walls[20]),
                                  operation: .diameter, editing: false, diameter: 16)
        let smaller = try await inner.run(in: doc, revision: doc.part.package.manifest.revision, preview: true)
        XCTAssertEqual(smaller.change, 36 * 12 * .pi, accuracy: 1e-5)
        inner.diameter = 24
        let larger = try await inner.run(in: doc, revision: doc.part.package.manifest.revision, preview: false)
        XCTAssertEqual(larger.body.scene.properties.volume, 180 * 12 * .pi, accuracy: 1e-5)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        var revise = try XCTUnwrap(LocalFaceEdit.existing(outer.id, in: reopened.part))
        revise.diameter = 42
        _ = try await revise.run(in: reopened, revision: reopened.part.package.manifest.revision, preview: false)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 297 * 12 * .pi, accuracy: 1e-5)
        reopened.undo()
        await reopened.waitUntilIdle()
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 180 * 12 * .pi, accuracy: 1e-5)
    }

    @MainActor func testTiltFaceAboutCentroidOrOffsetWithArbitraryHeading() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let rev = document.part.package.manifest.revision
        var edit = LocalFaceEdit(id: CADID(), version: stock.version, key: top, operation: .tilt,
                                 editing: false, tilt: .init(angle: atan(0.1)))
        let center = try await edit.run(in: document, revision: rev, preview: true)
        XCTAssertEqual(center.change, 0, accuracy: 1e-5)
        XCTAssertEqual(center.body.scene.properties.maximum.z, 13, accuracy: 1e-5)
        edit.tilt = .init(angle: atan(0.1), heading: .pi / 2, pivotOffset: -20)
        let side = try await edit.run(in: document, revision: rev, preview: false)
        XCTAssertEqual(side.change, -4_800, accuracy: 1e-5)
        XCTAssertEqual(side.body.scene.properties.maximum.z, 10, accuracy: 1e-5)
        let reopened = try await openDocument(copyOf: document.part.package)
        defer { reopened.cancelOperations() }
        var revised = try XCTUnwrap(LocalFaceEdit.existing(edit.id, in: reopened.part))
        XCTAssertEqual(revised.tilt, edit.tilt)
        revised.tilt = .init(angle: -atan(0.1), heading: .pi / 2, pivotOffset: -20)
        let reversed = try await revised.run(in: reopened, revision: reopened.part.package.manifest.revision, preview: false)
        XCTAssertEqual(reversed.change, 4_800, accuracy: 1e-5)
        XCTAssertEqual(reversed.body.scene.properties.maximum.z, 14, accuracy: 1e-5)
        XCTAssertThrowsError(try LocalFaceParameters(operation: .tilt, tilt: .init(angle: .pi / 2)))
        XCTAssertThrowsError(try LocalFaceParameters(operation: .diameter, diameter: -2))
    }
}

extension SurfaceShellPartBTests {
    @MainActor private func importedBlindSeat() async throws -> SceneDocument {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let pilot = Feature.sketch(try .circle(center: Point2(30, 20), radius: 3))
        try await append([pilot, .extrude(pilot.id, distance: 8, mode: .cut, extraInputs: [.target(stock.version)])], to: history)
        let shoulder = Feature.sketch(try .circle(center: Point2(30, 20), radius: 6))
        let previous = try firstBody(in: history)
        try await append([shoulder, .extrude(shoulder.id, distance: 3, mode: .cut, extraInputs: [.target(previous.version)])], to: history)
        let file = try temporaryFolder().appendingPathComponent("Seat.step")
        try await geometry.writeSTEP(firstBody(in: history).scene.solid, to: file)
        return try await openSTEPDocument(at: file)
    }

    @MainActor func testConnectedBoreFollowsCountersinkAndDrillPointAfterSTEP() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let support = try await stock.topFace(at: 12, geometry: geometry)
        let center = SIMD3<Double>(30, 20, 12) - support.frame.origin
        let hole = try HoleParameters(frame: support.frame,
            center: .init(simd_dot(center, support.frame.xDirection), simd_dot(center, support.frame.yDirection)),
            diameter: 4, depth: .blind(6), entrance: .countersink(diameter: 8, angle: .pi / 2), drillPointAngle: .pi / 2)
        try await append(Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)]), to: history)
        let file = try temporaryFolder().appendingPathComponent("Countersunk.step")
        try await geometry.writeSTEP(firstBody(in: history).scene.solid, to: file)
        let doc = try await openSTEPDocument(at: file)
        defer { doc.cancelOperations() }
        let seat = try doc.firstBody(), mesh = seat.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let revision = doc.part.package.manifest.revision
        let remove = try await LocalFaceEdit(id: CADID(), version: seat.version, key: key, operation: .remove,
                                             editing: false).includingConnectedBore(in: doc)
        XCTAssertEqual(Set(remove.additional), Set(mesh.conicalFaceKeys.compactMap { mesh.faceReferences[$0] }))
        XCTAssertEqual(remove.additional.count, 2)
        let healed = try await remove.run(in: doc, revision: revision, preview: true)
        XCTAssertEqual(healed.body.scene.properties.volume, 28800, accuracy: 1e-5)
        var row = try await LocalFaceEdit(id: CADID(), version: seat.version, key: key, operation: .boreLayout,
                                          editing: false).includingConnectedBore(in: doc)
        row.bore = .init(copies: 2, pitch: [7, 0, 0])
        do {
            _ = try await row.run(in: doc, revision: revision, preview: false)
            XCTFail("Overlapping countersinks must fail even when the shafts are clear.")
        } catch { XCTAssertEqual(doc.part.package.manifest.revision, revision) }
        row.bore = .init(copies: 2, pitch: [12, 0, 0])
        let copied = try await row.run(in: doc, revision: revision, preview: false)
        XCTAssertEqual(copied.change, -healed.change, accuracy: 1e-5)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().scene.mesh.conicalFaceKeys.count, 4)
    }

    @MainActor func testConnectedBoreRepairStopsAtPlateAndPersistsExactStepSet() async throws {
        let doc = try await importedBlindSeat()
        defer { doc.cancelOperations() }
        let seat = try doc.firstBody(), mesh = seat.scene.mesh
        let keys = mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }
        XCTAssertEqual(keys.count, 2)
        let candidates = try await geometry.recognizeFeatures(in: seat.scene)
        let bores = candidates.filter { $0.kind == .bore }
        XCTAssertEqual(Set(bores.compactMap(\.reference)), Set(keys))
        XCTAssertEqual(Set(bores.map(\.family)).count, 2)
        XCTAssertTrue(candidates.contains { $0.kind == .floor && $0.depth > 0 })
        let rev = doc.part.package.manifest.revision
        for (index, key) in keys.enumerated() {
            let single = LocalFaceEdit(id: CADID(), version: seat.version, key: key, operation: .remove, editing: false)
            let full = try await single.includingConnectedBore(in: doc)
            XCTAssertEqual(full.additional.count, 3)
            let result = try await full.run(in: doc, revision: rev, preview: index == 0)
            XCTAssertEqual(result.change, 153 * .pi, accuracy: 1e-5)
            if index == 0 { XCTAssertEqual(doc.part.package.manifest.revision, rev) }
        }
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.features.last?.inputs.count, 5)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 28_800, accuracy: 1e-5)
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testMoveAndPatternOneImportedStepSelectionPreservesDepthsAndFaceReferences() async throws {
        let doc = try await importedBlindSeat()
        defer { doc.cancelOperations() }
        let body = try doc.firstBody(), mesh = body.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let rev = doc.part.package.manifest.revision
        var edit = try await LocalFaceEdit(id: CADID(), version: body.version, key: key, operation: .boreLayout,
                                           editing: false).includingConnectedBore(in: doc)
        let stacked = edit.additional
        edit.bore = .init(offset: [2, -3, 0])
        let moved = try await edit.run(in: doc, revision: rev, preview: true)
        XCTAssertEqual(moved.change, 0, accuracy: 1e-5)
        let before = try await geometry.measure(body.scene.solid, key: key, kind: .area).1
        let after = try await geometry.measure(moved.body.scene.solid, key: key, kind: .area).1
        XCTAssertLessThan(simd_distance(after - before, SIMD3(2, -3, 0)), 1e-6)
        for invalid: LocalFaceParameters.BoreLayout in [.init(offset: [0, 0, 1]), .init(offset: [25, 0, 0]),
                                                         .init(copies: 3, pitch: [11, 0, 0])] {
            edit.bore = invalid
            do {
                _ = try await edit.run(in: doc, revision: rev, preview: false)
                XCTFail("An axial shift, breakout or overlapping counterbore must not commit")
            } catch { XCTAssertEqual(doc.part.package.manifest.revision, rev) }
        }
        edit.bore = .init(offset: [-16, 0, 0], copies: 3, pitch: [16, 0, 0])
        edit.additional = []
        do {
            _ = try await edit.run(in: doc, revision: rev, preview: false)
            XCTFail("Do not silently rediscover a different set of bore steps")
        } catch { XCTAssertEqual(doc.part.package.manifest.revision, rev) }
        edit.additional = stacked
        let row = try await edit.run(in: doc, revision: rev, preview: false)
        XCTAssertEqual(row.change, -306 * .pi, accuracy: 1e-5)
        XCTAssertEqual(row.body.scene.mesh.cylindricalFaceKeys.count, 6)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        var revise = try XCTUnwrap(LocalFaceEdit.existing(edit.id, in: reopened.part))
        XCTAssertEqual(revise.bore, edit.bore)
        revise.bore?.copies = 2
        let updated = try await revise.run(in: reopened, revision: reopened.part.package.manifest.revision, preview: false)
        XCTAssertEqual(updated.change, -153 * .pi, accuracy: 1e-5)
    }

    @MainActor func testFullCircleAndPartialBoreLayoutOnThroughHole() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let pilot = Feature.sketch(try .circle(center: Point2(43, 20), radius: 2))
        try await append([pilot, .extrude(pilot.id, distance: 9, mode: .cut, extraInputs: [.target(stock.version)])], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let body = try doc.firstBody(), mesh = body.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        var edit = LocalFaceEdit(id: CADID(), version: body.version, key: key, operation: .boreLayout, editing: false)
        let rev = doc.part.package.manifest.revision
        for (count, angle) in [(4, 2 * Double.pi), (3, -Double.pi)] {
            edit.bore = .init(copies: count, pivot: [30, 20, 0], sweep: angle)
            let array = try await edit.run(in: doc, revision: rev, preview: count == 4)
            XCTAssertEqual(array.change, -Double(count - 1) * 32 * .pi, accuracy: 1e-5)
            let faces = array.body.scene.mesh
            var centers: [SIMD3<Double>] = []
            for ordinal in faces.cylindricalFaceKeys {
                let face = try XCTUnwrap(faces.faceReferences[ordinal])
                centers.append(try await geometry.measure(array.body.scene.solid, key: face, kind: .area).1)
            }
            XCTAssertEqual(centers.count, count)
            for point: SIMD3<Double> in [[43,20,4], [30,7,4], [17,20,4]] {
                XCTAssertTrue(centers.contains { simd_distance($0, point) < 1e-6 })
            }
        }
        XCTAssertThrowsError(try LocalFaceParameters(operation: .boreLayout, bore: .init(copies: 33, sweep: .pi)))
        XCTAssertThrowsError(try LocalFaceParameters(operation: .boreLayout, bore: .init(copies: 2, pitch: [8,0,0], sweep: .pi)))
    }
}

extension SurfaceShellPartBTests {
    @MainActor func testEnclosureRimTracksOpeningAndSharesDimensionsAcrossMatingSides() async throws {
        for sign in [-1.0, 1] {
            let (history, stock, _) = try await makeStockHistory(thickness: 12)
            let key = try await stock.planarFace(normal: SIMD3(0, 0, sign), geometry: geometry)
            let rim = ShellParameters.Rim(kind: .lip, width: 1, height: 2)
            let (body, feature) = try await addBody(.shell(try .init(thickness: 3, rim: rim)),
                inputs: [.target(stock.version), .face(stock.version, key)], to: history)
            let base = 60.0 * 40 * 12 - 54 * 34 * 9
            // The centerline is a 57 × 37 rectangle.
            XCTAssertEqual(body.scene.properties.volume, base + 188 * 2, accuracy: 0.0001)
            XCTAssertEqual(body.scene.properties.maximum.z, sign > 0 ? 14 : 12, accuracy: 0.0001)
            XCTAssertEqual(body.scene.properties.minimum.z, sign > 0 ? 0 : -2, accuracy: 0.0001)
            let copy = try await roundTrip(history, to: temporaryFolder().appendingPathComponent("Case.maccad"))
            let doc = try await openDocument(copyOf: copy.package)
            defer { doc.cancelOperations() }
            doc.editFeature(feature.id)
            XCTAssertEqual(doc.command?.rimKind, .lip)
            XCTAssertEqual(doc.command?.rimEnabled, true)
            await doc.applyCommand { $0.rimKind = .groove }
            XCTAssertEqual(try doc.firstBody().scene.properties.volume, base - 188 * 1.4 * 2.2, accuracy: 0.0001)
            await doc.editFeatureAndApply(feature.id) { $0.rimEnabled = false }
            XCTAssertEqual(try doc.firstBody().scene.properties.volume, base, accuracy: 0.0001)
        }
    }

    func testEnclosureRimRejectsBreakoutAndUnusedClearance() throws {
        typealias Rim = ShellParameters.Rim
        let lip = Rim(kind: .lip, width: 1, height: 2)
        XCTAssertThrowsError(try ShellParameters(thickness: 3, method: .offset, rim: lip))
        XCTAssertThrowsError(try ShellParameters(thickness: 1, rim: lip))
        XCTAssertThrowsError(try ShellParameters(thickness: 3, rim: .init(kind: .lip, width: 1, height: 2, clearance: 0.1)))
        XCTAssertThrowsError(try ShellParameters(thickness: 3, rim: .init(kind: .groove, width: 1, height: 2, clearance: 1)))
        XCTAssertThrowsError(try ShellParameters(thickness: 3, rim: .init(kind: .groove, width: 1, height: 2, endClearance: -0.1)))
    }
}
