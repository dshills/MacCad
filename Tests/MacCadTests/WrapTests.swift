import simd
import XCTest
import MacCadPersistence
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class WrapTests: XCTestCase {
    @MainActor func testConicalPatternKeepsNormalDepthAndRegistrationThroughEdits() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        let taper = atan(0.25)
        let cone = Feature(.extrude(.init(distance: 16, draftAngle: taper)), inputs: [.profile(disk.id)])
        try await append([disk, cone], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.conicalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        var mark = WrapEdit(version: stock.version, key: key, source: .loops,
                            loops: [[[1,2],[5,2],[5,4],[1,4]]], angle: 0, offset: 2, depth: 0.5)
        mark.layout.scale = 1.5
        mark.layout.alignment = .center
        mark.layout.mirrored = true
        mark.layout.normalDepth = true
        mark.layout.zeroReference = .y
        mark.layout.copies = 3
        let applied = try await mark.run(in: doc, revision: doc.part.package.manifest.revision, preview: false)
        let r = 20 - (8.0 + 2) * tan(taper)
        XCTAssertEqual(applied.change, 3 * 18 * 0.5 * (1 + 0.25 * cos(taper) / r), accuracy: 0.0001)
        let file = try temporaryFolder().appendingPathComponent("Crown.maccad")
        try await NativePackage.save(doc.part.package, to: file)
        let restored = try await history.prepareOpen(NativePackage.open(file))
        var edit = try XCTUnwrap(WrapEdit.existing(mark.id, in: restored))
        XCTAssertEqual(edit.layout, mark.layout)
        edit.layout.copies = 1
        edit.layout.normalDepth = false
        edit.raised = false
        let cut = try await edit.run(in: doc, revision: doc.part.package.manifest.revision, preview: false)
        XCTAssertEqual(cut.change, -18 * 0.5 * cos(taper) * (1 - 0.25 / r), accuracy: 0.0001)
        doc.undo()
        await doc.waitUntilIdle()
        XCTAssertEqual(WrapEdit.existing(mark.id, in: doc.part)?.layout, mark.layout)
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, stock.scene.properties.volume + applied.change, accuracy: 0.0001)
        let before = doc.part.package.manifest
        edit.layout.copies = 36
        do {
            _ = try await edit.run(in: doc, revision: before.revision, preview: true)
            XCTFail("The copies overlap.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("overlap"), error.localizedDescription)
            XCTAssertEqual(before, doc.part.package.manifest)
        }
    }

    @MainActor func testLetteringPreviewAndOverhangingEditAreNonmutating() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([disk, .extrude(disk.id, distance: 12)], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let body = try doc.firstBody(), mesh = body.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        var mark = WrapEdit(version: body.version, key: key, label: .init(text: "A", height: 5))
        let before = doc.part.package.manifest
        let preview = try await mark.run(in: doc, revision: before.revision, preview: true)
        XCTAssertGreaterThan(preview.change, 0)
        XCTAssertEqual(before, doc.part.package.manifest)
        let applied = try await mark.run(in: doc, revision: before.revision, preview: false)
        XCTAssertEqual(applied.change, preview.change, accuracy: 0.00001)
        mark = try XCTUnwrap(WrapEdit.existing(mark.id, in: doc.part))
        let after = doc.part.package.manifest
        mark.offset = 5
        do {
            _ = try await mark.run(in: doc, revision: after.revision, preview: false)
            XCTFail("The letter crosses the top rim.")
        } catch { XCTAssertEqual(after, doc.part.package.manifest) }
    }

    @MainActor func testLinkedOutlineRebuildsAfterSavedSketchChanges() async throws {
        let history = makeHistory()
        let stockSketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        let logo = try Feature.rectSketch([-4, -2], [4, 2])
        try await append([stockSketch, .extrude(stockSketch.id, distance: 12), logo], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        let relief = WrappedRelief(loops: [[[-4,-2],[4,-2],[4,2],[-4,2]]], depth: 1)
        let wrap = Feature(.localFace(try LocalFaceParameters(operation: .wrap, relief: relief)),
                           inputs: [.target(stock.version), .face(stock.version, key), .profile(logo.id)])
        try await append([wrap], to: history)
        let file = try temporaryFolder().appendingPathComponent("Wrapped.maccad")
        try await NativePackage.save(history.current.package, to: file)
        var package = try await NativePackage.open(file)
        package.manifest.features[2].parameters = try Feature.rectSketch([-6, -2], [6, 2]).parameters
        try history.commit(try await history.prepare(package, editing: logo.id))
        let result = try firstBody(in: history)
        XCTAssertEqual(result.scene.properties.volume - stock.scene.properties.volume, 48 * 1.025, accuracy: 0.001)
    }

    @MainActor func testRadialVolumeAndCountersAcrossSeam() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([disk, .extrude(disk.id, distance: 12)], to: history)
        let stock = try firstBody(in: history)
        let mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        let outline: [[Point2]] = [[[-5,-4],[5,-4],[5,4],[-5,4]], [[-2,-1],[2,-1],[2,1],[-2,1]]]
        for d in [1.0, -1.0] {
            let params = try LocalFaceParameters(operation: .wrap, relief: .init(loops: outline, angle: 0, rotation: 8, depth: d))
            let wrap = Feature(.localFace(params), inputs: [.target(stock.version), .face(stock.version, key)])
            try await append([wrap], to: history)
            let volume = try firstBody(in: history).scene.properties.volume
            XCTAssertEqual(volume - stock.scene.properties.volume, d * 72 * (1 + d / 40), accuracy: 0.001)
            history.undo()
        }
    }
}
