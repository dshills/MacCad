import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchDXFProfileExportTests: XCTestCase {
    @MainActor func testLensExportsTwoExactArcsAndReimportsInInches() async throws {
        var sketch = SketchDraft()
        _ = try sketch.positionedCircle(center: Point2(15, 20), radius: 10)
        _ = try sketch.positionedCircle(center: Point2(25, 20), radius: 10)
        let (document, profile) = try await openProfile(sketch, name: "Lens Outline")
        defer { document.cancelOperations() }
        let manifest = document.part.package.manifest
        let lens = try region(in: document, for: profile, containing: Point2(20, 20))
        let offered = await document.sketchDXFExportOptions()
        let options = try XCTUnwrap(offered)
        XCTAssertEqual(options.name, "Lens Outline")
        XCTAssertEqual(Set(options.regions.map(\.reference)).count, 3)
        XCTAssertTrue(options.regions.contains { $0.reference == lens.reference && !$0.title.isEmpty })
        let destination = try temporaryFolder().appendingPathComponent("Bounded Lens.dxf")

        try await document.exportSketchDXF(to: destination, unit: .inch, options: options, region: lens.reference)

        XCTAssertEqual(document.part.package.manifest, manifest)
        let bytes = try Data(contentsOf: destination)
        XCTAssertEqual(try SketchDXF.declaredUnit(in: bytes), .inch)
        XCTAssertEqual(dxfEntityTypes(bytes), ["ARC", "ARC"])
        let decoded = try SketchDXF.decode(bytes)
        XCTAssertEqual(decoded.entities.map(\.curve.kind), [.arc, .arc])
        XCTAssertEqual(decoded.constraints.count, 2)
        for entity in decoded.entities {
            guard case .arc(_, let radius, _, let sweep) = entity.curve else { return XCTFail("Expected an analytic arc.") }
            XCTAssertEqual(radius, 10, accuracy: 1e-8)
            XCTAssertEqual(sweep, 2 * .pi / 3, accuracy: 1e-8)
        }
        let screenshot = ProcessInfo.processInfo.environment["MACCAD_SKETCH_DXF_PROFILE_SCREENSHOT"]
        let solid = try await reimportAndExtrude(destination, distance: 6, screenshot: screenshot)
        let halfHeight = 5 * sqrt(3.0)
        XCTAssertEqual(solid.volume, 6 * (200 * .pi / 3 - 50 * sqrt(3.0)), accuracy: 1e-6)
        assertDistance(solid.minimum, SIMD3(15, 20 - halfHeight, 0), accuracy: 1e-6)
        assertDistance(solid.maximum, SIMD3(25, 20 + halfHeight, 6), accuracy: 1e-6)
    }

    @MainActor func testBoundedProfileExportPreservesTheInnerLoopAndOmitsSeparateContours() async throws {
        let center = Point2(16, 16)
        let sketch = SketchDraft(entities: [.init(.circle(center: center, radius: 12)),
                                           .init(.circle(center: center, radius: 3)),
                                           .init(.circle(center: Point2(36, 16), radius: 1))])
        let (document, profile) = try await openProfile(sketch, name: "Bushing Profile")
        defer { document.cancelOperations() }
        let annulus = try region(in: document, for: profile, containing: Point2(22, 16))
        XCTAssertEqual(annulus.boundaries.count, 2)
        let offered = await document.sketchDXFExportOptions()
        let options = try XCTUnwrap(offered)
        XCTAssertTrue(options.regions.contains { $0.reference == annulus.reference })
        let destination = try temporaryFolder().appendingPathComponent("Bushing Profile.dxf")

        try await document.exportSketchDXF(to: destination, unit: .mm, options: options, region: annulus.reference)

        let bytes = try Data(contentsOf: destination)
        XCTAssertEqual(dxfEntityTypes(bytes), ["CIRCLE", "CIRCLE"])
        let curves = try SketchDXF.decode(bytes).entities.map(\.curve)
        XCTAssertEqual(curves.compactMap(\.radius).sorted(), [3, 12])
        XCTAssertTrue(curves.allSatisfy { $0.point(.center) == center })
        let solid = try await reimportAndExtrude(destination, distance: 4)
        XCTAssertEqual(solid.volume, 4 * (144 - 9) * .pi, accuracy: 1e-6)
        assertDistance(solid.minimum, SIMD3(4, 4, 0), accuracy: 1e-6)
        assertDistance(solid.maximum, SIMD3(28, 28, 4), accuracy: 1e-6)
    }

    @MainActor func testChangedLiveSketchRejectsOldRegionOptionsWithoutOverwritingTheFile() async throws {
        let left = SketchEntity(.circle(center: Point2(15, 20), radius: 10))
        let right = SketchEntity(.circle(center: Point2(25, 20), radius: 10))
        let (document, profile) = try await openProfile(SketchDraft(entities: [left, right]), name: "Editable Lens")
        defer { document.cancelOperations() }
        let manifest = document.part.package.manifest
        let lens = try region(in: document, for: profile, containing: Point2(20, 20))
        document.editFeature(profile)
        let initialOptions = await document.sketchDXFExportOptions()
        let original = try XCTUnwrap(initialOptions)
        XCTAssertTrue(original.regions.contains { $0.reference == lens.reference })
        let destination = try temporaryFolder().appendingPathComponent("Existing Profile.dxf")
        let sentinel = try SketchDXF.encode([.circle(center: Point2(2, 2), radius: 1)], unit: .mm)
        try sentinel.write(to: destination)

        document.editSketch { draft in
            let index = try XCTUnwrap(draft.entities.firstIndex { $0.id == right.id })
            draft.entities[index].curve = .circle(center: Point2(25, 20), radius: 12)
        }
        try await waitUntil { !document.isSolvingSketchDraft }
        XCTAssertFalse(document.isSolvingSketchDraft)
        let draft = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(draft.entities.first { $0.id == right.id }?.curve.radius, 12)
        let currentOptions = await document.sketchDXFExportOptions()
        let fresh = try XCTUnwrap(currentOptions)
        XCTAssertTrue(fresh.regions.contains { $0.reference == lens.reference }, "The trim kept the same stable region identity.")

        do {
            try await document.exportSketchDXF(to: destination, unit: .mm, options: original, region: lens.reference)
            XCTFail("Options captured before the radius edit must expire even when the region identity survives.")
        } catch {
            XCTAssertEqual(try Data(contentsOf: destination), sentinel)
        }
        try await document.exportSketchDXF(to: destination, unit: .mm, options: fresh, region: lens.reference)
        let curves = try SketchDXF.decode(Data(contentsOf: destination)).entities.map(\.curve)
        let radii = curves.compactMap(\.radius).sorted()
        XCTAssertEqual(radii.count, 2)
        if radii.count == 2 {
            XCTAssertEqual(radii[0], 10, accuracy: 1e-8)
            XCTAssertEqual(radii[1], 12, accuracy: 1e-8)
        }
        XCTAssertEqual(document.part.package.manifest, manifest)
    }

    @MainActor private func openProfile(_ draft: SketchDraft, name: String) async throws -> (SceneDocument, CADID) {
        let history = makeHistory()
        let feature = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)], name: name)
        try await append(feature, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.selectFeature(feature.id)
        return (document, feature.id)
    }

    @MainActor private func region(in document: SceneDocument, for profile: CADID, containing point: Point2) throws -> SketchRegion {
        let draft = try XCTUnwrap(document.part.sketches[profile]?.solution.sketch)
        return try XCTUnwrap(SketchRegions.find(in: draft).first { $0.contains(point) })
    }

    private func dxfEntityTypes(_ bytes: Data) -> [String] {
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        let structural: Set<Substring> = ["SECTION", "ENDSEC", "EOF"]
        return stride(from: 0, to: lines.count - 1, by: 2).compactMap { index in
            let value = lines[index + 1]
            return lines[index] == "0" && !structural.contains(value) ? String(value) : nil
        }
    }

    @MainActor private func reimportAndExtrude(_ url: URL, distance: Double, screenshot: String? = nil) async throws -> SolidProperties {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let operation = try XCTUnwrap(document.importSketchDXF(url, plane: .xy))
        await operation.value
        XCTAssertNil(document.error)
        XCTAssertNotNil(document.sketch)
        if let screenshot {
            let request = try document.imageExportRequest(for: .sketch)
            let output = URL(fileURLWithPath: screenshot)
            let export = try XCTUnwrap(document.exportImage(request, resolution: .hd, to: output, replacingExisting: true))
            await export.value
            XCTAssertNil(document.error)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        }
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        document.beginCommand(.extrude) { $0.amount = "\(distance) mm" }
        await document.previewAndAssert()
        document.applyPreview()
        XCTAssertNil(document.error)
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.solidCount, 1)
        return body.scene.properties
    }
}
