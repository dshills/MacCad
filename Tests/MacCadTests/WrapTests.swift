import simd
import XCTest
import MacCadPersistence
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class WrapTests: XCTestCase {
    @MainActor func testGraduatedScaleKeepsRegistrationOverOmissionsAndEdits() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([disk,.extrude(disk.id,distance:14)],to:history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        var scale = WrapEdit(version:stock.version,key:key,source:.detail,depth:0.5,raised:false)
        scale.detail.majorEvery = 3
        scale.detail.minorRatio = 0.5
        scale.layout.copies = 12
        scale.pattern.omitted = [4,7]
        let applied = try await scale.run(in:doc,revision:doc.part.package.manifest.revision,preview:false)
        // Two remaining full-size 0.5×4 marks and eight half-size marks.
        XCTAssertEqual(applied.change,-12*0.5*(1-0.25/20),accuracy:1e-5)
        scale = try XCTUnwrap(WrapEdit.existing(scale.id,in:doc.part))
        XCTAssertEqual(scale.source,.detail)
        XCTAssertEqual(scale.detail.majorEvery,3)
        let revision = doc.part.package.manifest.revision
        scale.detail.majorEvery = 2
        let preview = try await scale.run(in:doc, revision:revision, preview:true)
        XCTAssertEqual(preview.change,-15*0.5*(1-0.25/20),accuracy:1e-5)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
        scale.detail.majorEvery = 0
        XCTAssertThrowsError(try scale.detail.outline())
        scale.detail.majorEvery = nil
        scale.detail.minorRatio = nil
        scale.layout.copies = 3
        scale.pattern.omitted = []
        for kind in WrappedRelief.Detail.Kind.allCases where kind != .scale {
            scale.detail.kind = kind
            let result = try await scale.run(in:doc, revision:revision, preview:true)
            XCTAssertLessThan(result.change,0)
        }
    }

    @MainActor func testStaggeredDiamondsInterlockAndSeamContactFailsWithoutEditing() async throws {
        let history = makeHistory()
        let disk = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        try await append([disk, .extrude(disk.id, distance: 14)], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.cylindricalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        var mark = WrapEdit(version: stock.version, key: key, source: .loops,
                            loops: [[[-3,0],[0,-2],[3,0],[0,2]]], angle: 359, depth: 0.4)
        mark.layout.copies = 3
        mark.pattern.pitchDegrees = -20
        mark.pattern.rows = 3
        mark.pattern.rowStep = 2.5
        mark.pattern.stagger = true
        mark.pattern.omitted = [1,8]
        // Neighboring rows' bounding boxes intersect, but the actual diamonds are separate.
        let applied = try await mark.run(in: doc, revision: doc.part.package.manifest.revision, preview: false)
        XCTAssertEqual(applied.change, 7 * 12 * 0.4 * 1.01, accuracy: 0.0001)
        let saved = doc.part.package.manifest
        mark = try XCTUnwrap(WrapEdit.existing(mark.id, in: doc.part))
        XCTAssertEqual(mark.pattern.omitted, [1,8]); XCTAssertEqual(mark.pattern.pitchDegrees, -20)
        mark.pattern.stagger = false
        mark.pattern.rowPhase = 360
        for step in [2.5, 4.0] {
            mark.pattern.rowStep = step
            do {
                _ = try await mark.run(in: doc, revision: saved.revision, preview: false)
                XCTFail("Aligned diamonds overlap or touch across one complete turn.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("overlap"), error.localizedDescription)
                XCTAssertEqual(doc.part.package.manifest, saved)
            }
        }
    }

    @MainActor func testHelicalConicalRowsUseEachAnchorRadiusAndPreserveLayoutAfterSave() async throws {
        let history = makeHistory()
        let profile = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20))]))
        let taper = atan(0.25)
        let stockFeature = Feature(.extrude(.init(distance: 20, draftAngle: taper)), inputs: [.profile(profile.id)])
        try await append([profile, stockFeature], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let stock = try doc.firstBody(), mesh = stock.scene.mesh
        let key = try XCTUnwrap(mesh.conicalFaceKeys.first.flatMap { mesh.faceReferences[$0] })
        var mark = WrapEdit(version: stock.version, key: key, source: .loops,
                            loops: [[[-2,-1],[2,-1],[2,1],[-2,1]]], angle: 0, depth: 0.6, raised: false)
        mark.layout.copies = 3
        mark.layout.normalDepth = true
        mark.pattern.rows = 3
        mark.pattern.rowStep = -6
        mark.pattern.rowPhase = 35
        mark.pattern.rowRotation = 45
        mark.pattern.omitted = [1, 2, 4]
        let applied = try await mark.run(in: doc, revision: doc.part.package.manifest.revision, preview: false)
        var expected = 0.0
        for (index, radius) in [16.0, 17.5, 19.0].enumerated() {
            expected -= Double(index + 1) * 8 * 0.6 * (1 - 0.3 * cos(taper) / radius)
        }
        XCTAssertEqual(applied.change, expected, accuracy: 0.0001)
        let file = try temporaryFolder().appendingPathComponent("Spiral.maccad")
        try await NativePackage.save(doc.part.package, to: file)
        let restored = try await history.prepareOpen(NativePackage.open(file))
        let reopened = try XCTUnwrap(WrapEdit.existing(mark.id, in: restored))
        XCTAssertEqual(reopened.pattern, mark.pattern)
    }

    func testChangingCopiesKeepsOmittedRowsAndColumns() {
        var item = WrapEdit(version: BodyVersion(CADID(), CADID()), key: "wall")
        item.layout.copies = 10
        item.pattern.rows = 2
        item.pattern.omitted = [10, 12]
        item.setCopies(11)
        XCTAssertEqual(item.layout.copies, 11); XCTAssertEqual(item.pattern.omitted, [10, 13])
        item.setCopies(9)
        XCTAssertEqual(item.pattern.omitted, [11])
    }

    func testPatternLimitsAndLegacyLayout() throws {
        var relief = WrappedRelief(loops: [[[0,0],[1,0],[0,1]]])
        let legacy = #"{"copies":4,"scale":1,"mirrored":false,"reverseAxis":false,"normalDepth":false,"alignment":"origin","zeroReference":"automatic"}"#
        var layout = try JSONDecoder().decode(WrappedRelief.Layout.self, from: Data(legacy.utf8))
        XCTAssertNil(layout.pattern); XCTAssertEqual(layout.pitchDegrees, 90)
        var pattern = WrappedRelief.Layout.Pattern()
        pattern.rows = 30
        pattern.omitted = [64, 65, 120]
        layout.pattern = pattern
        relief.layout = layout
        XCTAssertNoThrow(try relief.validate()); XCTAssertEqual(layout.instanceCount, 117)
        for cells in [[0], [121], [4,4], Array(1...120)] {
            relief.layout?.pattern?.omitted = cells
            XCTAssertThrowsError(try relief.validate())
        }
        relief.layout = layout
        relief.layout?.pattern?.rows = Int.max
        XCTAssertThrowsError(try relief.validate())
        relief.layout = layout
        relief.layout?.pattern?.pitchDegrees = -120
        XCTAssertThrowsError(try relief.validate())
    }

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
        XCTAssertGreaterThan(preview.change, 0); XCTAssertEqual(before, doc.part.package.manifest)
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
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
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
