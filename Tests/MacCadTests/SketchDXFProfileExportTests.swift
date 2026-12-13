import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchDXFProfileExportTests: XCTestCase {
    @MainActor func testTBonePocketDXFPreservesTheChosenReliefAxisAndCutterArcs() async throws {
        var draft = SketchDraft()
        for (center, axis) in [(Point2(20, 15), SketchDraft.SlotAxis.horizontal), (Point2(60, 15), .vertical)] {
            _ = try draft.positionedTBoneRectangle(anchor: center, placement: .center,
                                                   width: 24, height: 16, radius: 3, axis: axis)
        }
        let (document, profile) = try await openProfile(draft, name: "Mortises")
        defer { document.cancelOperations() }
        let offered = await document.sketchDXFExportOptions()
        let options = try XCTUnwrap(offered)
        for (x, dx, dy) in [(20.0, 15.0, 8.0), (60.0, 12.0, 11.0)] {
            let slot = try region(in: document, for: profile, containing: Point2(x, 15))
            let url = try temporaryFolder().appendingPathComponent("Mortise-\(x).dxf")
            try await document.exportSketchDXF(to: url, unit: .inch, options: options, region: slot.reference)
            let types = dxfEntityTypes(try Data(contentsOf: url))
            XCTAssertEqual(types.sorted(), ["ARC", "ARC", "ARC", "ARC", "LINE", "LINE", "LINE", "LINE"])
            let solid = try await reimportAndExtrude(url, distance: 5)
            assertDistance(solid.minimum, SIMD3(x - dx, 15 - dy, 0), accuracy: 1e-6)
            assertDistance(solid.maximum, SIMD3(x + dx, 15 + dy, 5), accuracy: 1e-6)
            XCTAssertEqual(solid.volume, (24 * 16 + 18 * Double.pi) * 5, accuracy: 1e-5)
        }
    }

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

    @MainActor func testExplicitSketchExportCancelsDuringGeometryProofAndRetriesIndependentlyOfSelection() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(12))
        let (document, sketch, other) = try await openSketchesForExplicitExport(geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        let baseline = document.part.package.manifest
        let folder = try temporaryFolder()
        let destination = folder.appendingPathComponent("Existing.dxf")
        let original = Data("previous sketch export".utf8)
        try original.write(to: destination)

        gate.arm()
        let canceled = Task {
            try await document.exportSketchDXF(to: destination, unit: .inch, sketchID: sketch, revision: baseline.revision,
                                               curveIDs: nil, region: nil, overwrite: true)
        }
        defer { canceled.cancel() }
        _ = try await waitForObservation("DXF export begins exact profile validation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        XCTAssertEqual(try Data(contentsOf: destination), original)
        canceled.cancel()
        gate.signal()
        do {
            _ = try await canceled.value
            XCTFail("A canceled sketch DXF export must not install the file.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])

        document.selectFeature(sketch)
        gate.arm()
        let retry = Task {
            try await document.exportSketchDXF(to: destination, unit: .inch, sketchID: sketch, revision: baseline.revision,
                                               curveIDs: nil, region: nil, overwrite: true)
        }
        defer { retry.cancel() }
        _ = try await waitForObservation("DXF retry begins exact profile validation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        document.selectFeature(other)
        gate.signal()
        let curveCount = try await retry.value
        let data = try Data(contentsOf: destination)
        XCTAssertEqual(curveCount, 1)
        XCTAssertEqual(try SketchDXF.declaredUnit(in: data), .inch)
        let circle = try XCTUnwrap(SketchDXF.decode(data).entities.first?.curve.radius)
        XCTAssertEqual(circle, 12, accuracy: 1e-9)
        XCTAssertEqual(document.selectedFeature, other)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    @MainActor func testExplicitSketchExportRejectsRevisionChangeDuringGeometryProof() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(12))
        let (document, sketch, _) = try await openSketchesForExplicitExport(geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        let revision = document.part.package.manifest.revision
        let folder = try temporaryFolder()
        let destination = folder.appendingPathComponent("Existing.dxf")
        let original = Data("previous sketch export".utf8)
        try original.write(to: destination)

        gate.arm()
        let exporting = Task {
            try await document.exportSketchDXF(to: destination, unit: .mm, sketchID: sketch, revision: revision,
                                               curveIDs: nil, region: nil, overwrite: true)
        }
        defer { exporting.cancel() }
        _ = try await waitForObservation("DXF export begins exact profile validation", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        document.setUnits(.inch)
        await document.waitUntilIdle()
        XCTAssertGreaterThan(document.part.package.manifest.revision, revision)
        XCTAssertTrue(gate.geometry.isWorkerBusy)
        gate.signal()
        do {
            _ = try await exporting.value
            XCTFail("A sketch DXF export from an obsolete revision must not install the file.")
        } catch {
            XCTAssertFalse(error is CancellationError, "The export must reject the changed revision.")
        }
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    @MainActor func testMCPImportsDXFIntoAnIsolatedPlacedComponentInOneUndo() async throws {
        var outline = SketchDraft()
        try outline.positionedSlot(firstCenter: Point2(18, 12), centerDistance: 46, radius: 9, axis: .horizontal)
        outline.entities.append(.init(.circle(center: Point2(35, 12), radius: 4)))
        let source = try temporaryFolder().appendingPathComponent("Slotted Plate.dxf")
        try SketchDXF.encode(outline.entities.filter(\.contributesToProfile).map(\.curve), unit: .inch).write(to: source)

        let history = makeHistory()
        let rootSketch = try Feature.rectSketch(.zero, Point2(4, 4), name: "Root Layout")
        try await append(rootSketch, to: history)
        let (create, owner) = try await history.prepareCreateComponent(name: "Fixture")
        try history.commit(create)
        var stockSketch = try Feature.rectSketch(.zero, Point2(8, 4), name: "Fixture Base")
        stockSketch.componentID = owner
        var stock = Feature.extrude(stockSketch.id, distance: 2)
        stock.componentID = owner
        try await append([stockSketch, stock], to: history)
        let placement = ComponentPlacement(translation: SIMD3(25, -7, 4), rotation: SIMD3(0, 0, .pi / 2))
        try history.commit(await history.prepareComponentPlacement(owner, placement: placement))
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.activateComponent(owner)
        XCTAssertEqual(document.activeComponentID, owner)
        document.setComponentVisible(false, for: nil)
        document.isolateComponent(owner)
        XCTAssertTrue(document.showsBodyIsolation)
        let baseline = document.part.package.manifest
        XCTAssertFalse(document.canUndo)

        let plan = try MacCadModelingPlan(label: "Import the slotted plate", objects: [
            ["command": "maccad_import_sketch_dxf", "arguments": ["path": source.path, "plane": "XZ", "units": "file"]]
        ])
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)

        let planID = try XCTUnwrap(document.modelingPlan?.id)
        let proposed = try XCTUnwrap(document.displayPart.package.manifest.features.last)
        XCTAssertEqual(proposed.name, "Slotted Plate")
        XCTAssertEqual(proposed.componentID, owner)
        XCTAssertEqual(proposed.inputs, [.datum(.xz)])
        XCTAssertTrue(document.showsUncommittedGeometry)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == rootSketch.id })
        let proposedCurves = document.viewportSketches.filter { $0.reference.profile == proposed.id }
        XCTAssertEqual(proposedCurves.count, 5)
        let frame = try XCTUnwrap(proposedCurves.first?.frame)
        assertDistance(frame.origin, placement.translation)
        assertDistance(frame.xDirection, SIMD3<Double>(0, 1, 0))
        assertDistance(frame.yDirection, SIMD3<Double>(0, 0, 1))
        let capCount = proposedCurves.filter { $0.curve.kind == .arc }.count
        XCTAssertEqual(capCount, 2)
        let opening = try XCTUnwrap(proposedCurves.first { $0.curve.kind == .circle })
        XCTAssertEqual(try XCTUnwrap(opening.curve.radius), 4, accuracy: 1e-8)
        try await captureProposedDXFIfRequested(proposedCurves)

        document.setReviewView(.current)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == proposed.id })
        document.setReviewView(.proposed)
        try document.applyModelingPlan(id: planID)
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.last, proposed)
        XCTAssertEqual(document.part.sketches[proposed.id]?.frame, SketchFrame(.xz))
        XCTAssertTrue(document.viewportSketches.contains { $0.reference.profile == proposed.id })

        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.package.manifest.components, baseline.components)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == proposed.id })
        XCTAssertFalse(document.canUndo)
    }

    @MainActor private func captureProposedDXFIfRequested(_ sketches: [ViewportSketch]) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_MCP_DXF_SCREENSHOT"] else { return }
        let size = CGSize(width: 1100, height: 680)
        let points = sketches.flatMap(\.extentPoints)
        let first = try XCTUnwrap(points.first)
        let frame = try XCTUnwrap(sketches.first?.frame)
        var camera = Camera()
        camera.angles = Camera.angles(facing: frame.normal)
        camera.fit(minimum: points.reduce(first, simd_min), maximum: points.reduce(first, simd_max))
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: Float(size.width / size.height),
                                                  comparesBlueprint: false)
        let renderer = try ViewportRenderer()
        try renderer.setSketchPaths(sketches.map { $0.tessellated(in: projection) }, profile: sketches.first?.reference.profile)
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: Int(size.width), height: Int(size.height), camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor private func openSketchesForExplicitExport(geometry: GeometryService) async throws -> (SceneDocument, CADID, CADID) {
        func circle(_ radius: Double, name: String) -> Feature {
            let draft = SketchDraft(entities: [.init(.circle(center: .zero, radius: radius))])
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)], name: name)
        }
        let history = makeHistory(geometry: geometry)
        let first = circle(12, name: "Specified Sketch")
        let second = circle(3, name: "Selected Sketch")
        try await append([first, second], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        return (document, first.id, second.id)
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
