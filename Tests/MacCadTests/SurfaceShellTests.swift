import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class SurfaceShellTests: XCTestCase {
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
        for method in [ShellParameters.Method.thickenInward, .thickenOutward] {
            let layer = try await geometry.shell(stock.scene.solid, opening: cone, frame: nil,
                                                 thickness: 1.25, method: method, id: CADID())
            let bounds = try await geometry.properties(of: layer)
            let radial = 1.25 * cos(atan(0.25))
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
