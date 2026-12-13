import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class SurfaceShellTests: XCTestCase {
    @MainActor private func guidedStock(round: Bool) async throws -> PartHistory {
        let history = makeHistory()
        let sections = try [0.0, 30.0].map { z in
            if round { return Feature.sketch(.circleDraft(radius: 6), offset: z) }
            return try Feature.rectSketch(Point2(-6, -4), Point2(6, 4), offset: z)
        }
        let rail = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10),
                                 control2: Point2(18, 20), end: Point2(6, 30)))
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
        let stock = try doc.firstBody()
        let mesh = stock.scene.mesh
        let triangle = try XCTUnwrap(mesh.faceKeys.indices.first { i in
            mesh.freeformFaceKeys.contains(mesh.faceKeys[i]) && mesh.vertices[Int(mesh.indices[i * 3])].normal.x > 0.5
        })
        let key = try XCTUnwrap(mesh.faceReferences[mesh.faceKeys[triangle]])
        doc.select(.init(kind: .face, version: stock.version, key: key), additive: false, generation: doc.viewportGeneration)
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.thickenFace == true)
        XCTAssertEqual(doc.command?.shellOpening, key)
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
        let history = try await guidedStock(round: true)
        let stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.freeformFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "1")
        command.offsetShell = true
        command.thickenFace = true
        command.shellOpening = key
        try await append([command.feature(unit: .mm)], to: history)
        let reopened = try await roundTrip(history)
        let result = try firstBody(in: reopened)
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
        let reopened = try await roundTrip(history)
        let result = try firstBody(in: reopened)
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
        XCTAssertEqual(doc.command?.shellDirection, .inward)
        XCTAssertEqual(doc.command?.shellMethod, .offset)
    }

    @MainActor func testSymmetricGuidedSleeveStraddlesTheOriginalSection() async throws {
        let history = try await guidedStock(round: true)
        let stock = try firstBody(in: history)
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
        let reopened = try await roundTrip(history)
        let result = try firstBody(in: reopened)
        XCTAssertEqual(result.scene.properties.volume, 600 * .pi, accuracy: 1e-5)
        XCTAssertEqual(result.scene.properties.maximum.z, 14, accuracy: 1e-5)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(layer.id)
        XCTAssertTrue(doc.command?.thickenFace == true)
        doc.changeCommand { $0.outwardShell = false }
        await doc.applyCommand { _ in }
        let changed = try doc.firstBody()
        XCTAssertEqual(changed.id, body.id)
        XCTAssertEqual(changed.scene.properties.minimum.z, 10, accuracy: 1e-5)
        XCTAssertEqual(changed.scene.properties.maximum.z, 12, accuracy: 1e-5)
    }

    @MainActor func testCylinderSkinAndCollapsedOffset() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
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

    @MainActor func testDraftedConeThickensOnTheRequestedSide() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(.circleDraft(.zero, radius: 32))
        try await append([sketch, .extrude(sketch.id, distance: 48)], to: history)
        let blank = try firstBody(in: history)
        let bottom = try await blank.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let wall = try XCTUnwrap(blank.scene.mesh.cylindricalFaceKeys.compactMap { blank.scene.mesh.faceReferences[$0] }.first)
        let draft = Feature(.draft(try DraftParameters(angle: atan(0.25))),
                            inputs: [.target(blank.version), .face(blank.version, bottom), .face(blank.version, wall)])
        try await append([draft], to: history)
        let stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let cone = try XCTUnwrap(mesh.conicalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        for method in [ShellParameters.Method.thickenInward, .thickenOutward, .thickenSymmetric] {
            let layer = try await geometry.shell(stock.scene.solid, opening: cone, frame: nil,
                                                 thickness: 1.25, method: method, id: CADID())
            let bounds = try await geometry.properties(of: layer)
            let radial = (method == .thickenSymmetric ? 0.625 : 1.25) * cos(atan(0.25))
            XCTAssertEqual(bounds.maximum.x, method == .thickenInward ? 32 : 32 + radial, accuracy: 1e-5)
        }
    }

    @MainActor func testRoundOutsideJoinsPreserveTheCavityAndDifferFromSharpCorners() async throws {
        let history = makeHistory()
        let sketch = try Feature.rectSketch(.zero, Point2(40, 30))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.outwardShell = true
        command.roundedShell = true
        command.shellOpening = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        let reopened = try await roundTrip(history)
        let rounded = try firstBody(in: reopened)
        XCTAssertEqual(rounded.scene.properties.minimum.z, -2, accuracy: 1e-5)
        XCTAssertFalse(rounded.scene.mesh.cylindricalFaceKeys.isEmpty)
        XCTAssertLessThan(rounded.scene.properties.volume, 44 * 34 * 14 - 40 * 30 * 12)
        XCTAssertGreaterThan(rounded.scene.properties.volume, 5760.0)
    }
}
