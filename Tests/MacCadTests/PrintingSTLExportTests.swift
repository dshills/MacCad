import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd
import SwiftUI
import XCTest
@testable import MacCad

final class PrintingSTLExportTests: XCTestCase {
    @MainActor func testMCPModelExportPreservesDestinationWhenVisibilityChangesDuringWrite() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let history = makeHistory(geometry: gate.geometry)
        let box = try await addBox(10, at: .zero, name: "Box", to: history, geometry: gate.geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        let controller = makeDocumentWindow(document)
        defer { gate.signal(); controller.close(); document.cancelOperations() }
        let output = try temporaryFolder().appendingPathComponent("Existing.stl")
        let original = Data("previous model".utf8)
        try original.write(to: output)
        let mcp = MacCadMCP(application: Application())
        gate.arm()
        let pending = Task {
            _ = try await mcp.export(.init(values: ["format": "stl", "path": output.path, "overwrite": true]), from: controller)
        }
        _ = try await waitForObservation("MCP model tessellation", timeout: .seconds(5)) { gate.isEntered ? true : nil }
        document.setBodyVisibility(false, for: [box.bodyId])
        gate.signal()
        do {
            try await pending.value
            XCTFail("Exported an outdated body selection.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed"), error.localizedDescription) }
        XCTAssertEqual(try Data(contentsOf: output), original)
    }

    @MainActor func testHeadlessPrintingRejectsStaleSnapshotsAndReturnsOnlyInstalledReceipts() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let history = makeHistory(geometry: gate.geometry)
        let box = try await addBox(10, at: .zero, name: "Box", to: history, geometry: gate.geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelExport(); document.cancelOperations() }
        let output = try temporaryFolder().appendingPathComponent("Protected.stl")
        let original = Data("previous print".utf8)
        try original.write(to: output)

        let selected = document.exportScope().selectedBodies([box.bodyId])
        let evaluationID = document.part.evaluationID, revision = document.part.package.manifest.revision
        gate.arm()
        let pending = Task {
            try await document.writePrintingSTL(selected, evaluationID: evaluationID, revision: revision,
                                                mode: .perBody, quality: .fine, to: output, replacingExisting: true)
        }
        _ = try await waitForObservation("STL native work", timeout: .seconds(5)) { gate.isEntered ? true : nil }
        document.setBodyVisibility(false, for: [box.bodyId])
        gate.signal()
        do {
            _ = try await pending.value
            XCTFail("A stale staged file must not produce a receipt.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed during export")) }
        XCTAssertFalse(document.isExporting); XCTAssertEqual(try Data(contentsOf: output), original)

        let current = document.exportScope().selectedBodies([box.bodyId])
        let id = document.part.evaluationID, version = document.part.package.manifest.revision
        for (staleID, staleVersion) in [(UUID(), version), (id, version &+ 1)] {
            do {
                _ = try await document.writePrintingSTL(current, evaluationID: staleID, revision: staleVersion,
                                                        mode: .perBody, quality: .fine, to: output, replacingExisting: true)
                XCTFail("A stale snapshot must be rejected before writing.")
            } catch { XCTAssertTrue(error.localizedDescription.contains("model changed")) }
            XCTAssertEqual(try Data(contentsOf: output), original)
        }
        let receipt = try await document.writePrintingSTL(current, evaluationID: id, revision: version,
                                                         mode: .perBody, quality: .fine, to: output, replacingExisting: true)
        let mesh = try BinarySTL(contentsOf: output)
        XCTAssertEqual(receipt.fileCount, 1); XCTAssertEqual(receipt.triangleCount, mesh.facets.count)
        XCTAssertEqual(receipt.volumeMM3, mesh.signedVolume, accuracy: 1e-8)
        XCTAssertEqual(document.exportedName, output.path)
    }

    @MainActor func testNativeSTLQualityFollowsTheJobForEveryOutputMode() async throws {
        let history = makeHistory()
        for x in [0.0, 50] {
            let profile = try await add(Feature.sketch(.circleDraft(Point2(x, 0), radius: 20)), to: history)
            try await append(Feature.extrude(profile.id, distance: 10), to: history)
        }
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let folder = try temporaryFolder()
        document.chooseExport(.stl)
        let request = try XCTUnwrap(document.exportRequest), ids = request.scope.visibleBodies.map(\.id)
        let first = try XCTUnwrap(ids.first), review = try await document.inspectExportShells(request, bodyIDs: ids)
        document.exportRequest = nil

        var single = saveJob(request, ids: [first], mode: .perBody)
        single.stlQuality = .fine
        let fineURL = folder.appendingPathComponent("Fine.stl")
        try await save(single, with: document, to: fineURL)
        let fine = try BinarySTL(contentsOf: fineURL), standardURL = folder.appendingPathComponent("Default.stl")
        try await save(saveJob(request, ids: [first], mode: .perBody), with: document, to: standardURL)
        let standard = try BinarySTL(contentsOf: standardURL)
        XCTAssertGreaterThan(fine.facets.count, standard.facets.count)
        let nativeVolume = 4000 * Double.pi
        XCTAssertLessThan(abs(fine.signedVolume - nativeVolume), abs(standard.signedVolume - nativeVolume))

        // Both cylinders are identical and disjoint, so even native union retains both curved walls.
        for mode in PrintingSTLExport.Mode.allCases {
            var job = saveJob(request, ids: ids, mode: mode, review: review)
            job.stlQuality = .fine
            let url = folder.appendingPathComponent(mode.rawValue).appendingPathExtension(job.fileExtension)
            try await save(job, with: document, to: url)
            if mode == .perBody {
                let entries = try String(decoding: unzip(["-Z1", url.path]), as: UTF8.self).split(whereSeparator: \.isNewline)
                XCTAssertEqual(entries.count, 2)
                for name in entries {
                    let part = try BinarySTL(data: unzip(["-p", url.path, String(name)]))
                    XCTAssertEqual(part.facets.count, fine.facets.count)
                }
            } else if mode == .threeMF {
                XCTAssertEqual(job.fileExtension, "3mf")
                XCTAssertTrue(job.fileName.hasSuffix(".3mf"))
                let xml = try XMLDocument(data: unzip(["-p", url.path, "3D/3dmodel.model"]))
                XCTAssertEqual(xml.rootElement()?.attribute(forName: "unit")?.stringValue, "millimeter")
                let objects = try xml.nodes(forXPath: "//*[local-name()='object']")
                XCTAssertEqual(objects.count, 2)
                for (object, id) in zip(objects, ids) {
                    XCTAssertEqual((object as? XMLElement)?.attribute(forName: "partnumber")?.stringValue, id.description)
                    XCTAssertEqual(try object.nodes(forXPath: ".//*[local-name()='triangle']").count, fine.facets.count)
                }
            } else {
                let combined = try BinarySTL(contentsOf: url)
                XCTAssertEqual(combined.facets.count, 2 * fine.facets.count, mode.rawValue)
            }
        }
    }

    @MainActor func testNativeExportWritesEachVerifiedSTLAndKeepsWorldPoses() async throws {
        let geometry = geometry, history = makeHistory(geometry: geometry)
        let farBlank = try await geometry.box(width: 6, depth: 4, height: 5)
        let far = try await geometry.transform(farBlank, by: .init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(32, 3, 0)))
        let farBody = try await addImportedBody(far, name: "Cón", to: history, geometry: geometry).0
        let base = try await addBox(10, at: .zero, name: "con", to: history, geometry: geometry)
        let overlap = try await addBox(10, at: SIMD3(5, 0, 0), name: "Outer add", to: history, geometry: geometry)
        let contained = try await addBox(2, at: SIMD3(2, 2, 2), name: "Inside", to: history, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.setBodyVisibility(false, for: [farBody.bodyId])
        let ids = [farBody.bodyId, base.bodyId, overlap.bodyId, contained.bodyId], folder = try temporaryFolder()

        document.chooseExport(.stl)
        let request = try XCTUnwrap(document.exportRequest)
        XCTAssertFalse(request.scope.visibleBodies.contains { $0.id == farBody.bodyId })
        XCTAssertEqual(request.scope.selectedBodies(Set(ids)).map(\.id), ids)
        let zipJob = saveJob(request, ids: ids, mode: .perBody)
        XCTAssertEqual(zipJob.fileExtension, "zip"); XCTAssertTrue(zipJob.fileName.hasSuffix("-STL.zip"))
        XCTAssertEqual(saveJob(request, ids: [farBody.bodyId], mode: .perBody).fileExtension, "stl")
        document.exportRequest = nil
        let zipURL = folder.appendingPathComponent(zipJob.fileName)
        try await save(zipJob, with: document, to: zipURL)
        let entries = try String(decoding: unzip(["-Z1", zipURL.path]), as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(Set(entries.map { $0.lowercased() }).count, entries.count)
        XCTAssertEqual(Array(entries.prefix(2)).map { $0.lowercased() }, ["01-con.stl", "02-con.stl"])
        let rotated = try BinarySTL(data: unzip(["-p", zipURL.path, entries[0]]))
        XCTAssertEqual(rotated.signedVolume, 120, accuracy: 1e-8)
        assertDistance(rotated.bounds.minimum, SIMD3(28, 3, 0), accuracy: 1e-6)
        assertDistance(rotated.bounds.maximum, SIMD3(32, 9, 5), accuracy: 1e-6)

        document.chooseExport(.stl)
        let shellsRequest = try XCTUnwrap(document.exportRequest)
        let review = try await document.inspectExportShells(shellsRequest, bodyIDs: ids)
        XCTAssertEqual(review.report.findingCount, 2)
        XCTAssertEqual(review.report.sample.map(\.finding), [.overlap, .containment])
        let shellsURL = folder.appendingPathComponent("Shells.stl"), sentinel = Data("previous STL".utf8)
        try sentinel.write(to: shellsURL)
        document.exportRequest = nil
        let unacknowledged = saveJob(shellsRequest, ids: ids, mode: .separateShells, review: review)
        XCTAssertFalse(unacknowledged.hasCurrentShellReview)
        XCTAssertFalse(saveJob(shellsRequest, ids: ids, mode: .threeMF, review: review).hasCurrentShellReview)
        XCTAssertFalse(saveJob(shellsRequest, ids: ids, mode: .threeMF, acknowledged: true).hasCurrentShellReview)
        XCTAssertTrue(saveJob(shellsRequest, ids: ids, mode: .threeMF, review: review, acknowledged: true).hasCurrentShellReview)
        XCTAssertTrue(saveJob(shellsRequest, ids: [ids[0]], mode: .threeMF).hasCurrentShellReview)
        XCTAssertNil(document.exportSelection(unacknowledged, to: shellsURL))
        XCTAssertEqual(try Data(contentsOf: shellsURL), sentinel)
        let mismatched = saveJob(shellsRequest, ids: Array(ids.dropFirst()), mode: .separateShells, review: review, acknowledged: true)
        XCTAssertNil(document.exportSelection(mismatched, to: shellsURL))
        let reviewed = saveJob(shellsRequest, ids: ids, mode: .separateShells, review: review, acknowledged: true)
        try await save(reviewed, with: document, to: shellsURL)
        let shells = try BinarySTL(contentsOf: shellsURL)
        XCTAssertEqual(shells.facets.count, 48); XCTAssertEqual(shells.signedVolume, 2_128, accuracy: 1e-8)
        assertDistance(shells.bounds.maximum, SIMD3(32, 10, 10), accuracy: 1e-6)

        document.chooseExport(.stl)
        let unionRequest = try XCTUnwrap(document.exportRequest)
        document.exportRequest = nil
        let unionURL = folder.appendingPathComponent("Union.stl")
        try await save(saveJob(unionRequest, ids: ids, mode: .nativeUnion), with: document, to: unionURL)
        let union = try BinarySTL(contentsOf: unionURL)
        XCTAssertEqual(union.signedVolume, 1_620, accuracy: 1e-8)
        assertDistance(union.bounds.minimum, .zero, accuracy: 1e-6)
        assertDistance(union.bounds.maximum, SIMD3(32, 10, 10), accuracy: 1e-6)
        XCTAssertEqual(document.part.active.count, 4); XCTAssertEqual(document.part.active[farBody.bodyId], farBody)
    }

    @MainActor func testContactReviewAndNonManifoldUnionKeepAnExistingDestination() async throws {
        let geometry = geometry, history = makeHistory(geometry: geometry)
        let base = try await addBox(10, at: .zero, name: "Base", to: history, geometry: geometry)
        let touch = try await addBox(10, at: SIMD3(10, 10, 0), name: "Edge contact", to: history, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.chooseExport(.stl)
        let request = try XCTUnwrap(document.exportRequest), ids = [base.bodyId, touch.bodyId]
        let review = try await document.inspectExportShells(request, bodyIDs: ids)
        XCTAssertEqual(review.report.sample.map(\.finding), [.contact])
        XCTAssertEqual(review.report.sample.first?.second, "Edge contact")
        XCTAssertTrue(review.report.needsAcknowledgment)
        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Keep.stl")
        let existing = Data("previous print file".utf8)
        try existing.write(to: output)
        document.exportRequest = nil
        let failed = try XCTUnwrap(document.exportSelection(saveJob(request, ids: ids, mode: .nativeUnion), to: output))
        await failed.value
        XCTAssertNil(document.exportedName); XCTAssertNotNil(document.error)
        XCTAssertEqual(try Data(contentsOf: output), existing)
        try await save(saveJob(request, ids: ids, mode: .separateShells, review: review, acknowledged: true), with: document, to: output)
        XCTAssertEqual(try BinarySTL(contentsOf: output).signedVolume, 2_000, accuracy: 1e-8)
    }

    @MainActor func testCanceledAndStalePrintingJobsLeaveExistingFilesIntact() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let history = makeHistory(geometry: gate.geometry)
        let a = try await addBox(10, at: .zero, name: "First", to: history, geometry: gate.geometry)
        let b = try await addBox(10, at: SIMD3(20, 0, 0), name: "Second", to: history, geometry: gate.geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelExport(); document.cancelOperations() }
        let output = try temporaryFolder().appendingPathComponent("Protected.zip")
        let original = Data("previous archive".utf8)
        try original.write(to: output)
        let ids = [a.bodyId, b.bodyId]
        for cancel in [true, false] {
            document.chooseExport(.stl)
            let request = try XCTUnwrap(document.exportRequest), job = saveJob(request, ids: ids, mode: .perBody)
            document.exportRequest = nil
            gate.arm()
            let export = try XCTUnwrap(document.exportSelection(job, to: output))
            _ = try await waitForObservation("STL native work", timeout: .seconds(5)) { gate.isEntered ? true : nil }
            if cancel { document.cancelExport() }
            else { document.setBodyVisibility(false, for: [a.bodyId]) }
            gate.signal()
            await export.value
            XCTAssertFalse(document.isExporting); XCTAssertNil(document.exportedName)
            XCTAssertEqual(try Data(contentsOf: output), original)
            if !cancel {
                XCTAssertTrue(document.error?.contains("changed during export") == true)
                XCTAssertNil(document.exportSelection(job, to: output))
            }
        }
    }

    @MainActor func testPlateFitsFixtureWithGapsQuarterTurnsAndNoAssemblyEdit() async throws {
        let gallery = LearningGallery.shared, example = try XCTUnwrap(gallery.examples.first { $0.id == 6 })
        let folder = try temporaryFolder(), copy = try gallery.makeCopy(example, in: folder)
        let document = try await openDocument(at: copy)
        defer { document.cancelOperations() }
        document.chooseExport(.stl)
        let request = try XCTUnwrap(document.exportRequest), bodies = request.scope.visibleBodies
        document.exportRequest = nil
        let inputs = bodies.map(\.printingBody), ids = bodies.map(\.id)
        XCTAssertEqual(inputs.count, 13)
        var fields = PrintPlateFields(width: "118", depth: "160", height: "80", margin: "5", gap: "3")
        let plate = try fields.layout(bodies)
        XCTAssertEqual(plate.placements.map(\.body), ids)
        XCTAssertTrue(plate.placements[0].quarterTurn)
        XCTAssertEqual(plate.placements, try fields.layout(bodies).placements)
        for (i, p) in plate.placements.enumerated() {
            XCTAssertGreaterThanOrEqual(p.x, 5); XCTAssertGreaterThanOrEqual(p.y, 5)
            XCTAssertLessThanOrEqual(p.x + p.width, 113.00001)
            XCTAssertLessThanOrEqual(p.y + p.depth, 155.00001)
            for q in plate.placements.dropFirst(i + 1) {
                let dx = max(p.x - q.x - q.width, q.x - p.x - p.width)
                let dy = max(p.y - q.y - q.depth, q.y - p.y - p.depth)
                XCTAssertGreaterThanOrEqual(max(dx, dy), 2.99999)
            }
        }
        var job = saveJob(request, ids: ids, mode: .threeMF)
        XCTAssertFalse(job.hasCurrentShellReview)
        job.plate = plate
        XCTAssertTrue(job.hasCurrentShellReview)
        let url = folder.appendingPathComponent("Plate.3mf")
        try await save(job, with: document, to: url)
        let xml = try XMLDocument(data: unzip(["-p", url.path, "3D/3dmodel.model"]))
        let transforms = try xml.nodes(forXPath: "//*[local-name()='item']/@transform")
        XCTAssertEqual(transforms.count, 13)
        XCTAssertTrue(try XCTUnwrap(transforms.first?.stringValue).hasPrefix("0 1 0 -1 0 0 0 0 1 "))
        XCTAssertEqual(request.evaluationID, document.part.evaluationID)
        XCTAssertEqual(request.modelRevision, document.part.package.manifest.revision)
        if let path = ProcessInfo.processInfo.environment["MACCAD_PLATE_CAPTURE"] {
            let panel = PrintPlatePreview(fields: .constant(fields), result: .success(plate), items: bodies)
                .padding(18).frame(width: 450).background(Color(nsColor: .windowBackgroundColor))
            let view = NSHostingView(rootView: panel)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            try view.writePNG(toPath: path)
        }
        fields.rotate = false
        XCTAssertThrowsError(try fields.layout(bodies))
        fields.rotate = true
        fields.height = "21"
        XCTAssertThrowsError(try fields.layout(bodies))
        fields.height = "80"
        fields.gap = "nan"
        XCTAssertThrowsError(try fields.layout(bodies))
        fields.gap = "3"
        fields.margin = "60"
        XCTAssertThrowsError(try fields.layout(bodies))
    }

    func testPlateAcceptsMeshRoundingAwayFromTheOrigin() async throws {
        let service = geometry, box = try await service.box(width: 99.8, depth: 20, height: 10)
        let solid = try await service.transform(box, by: .init(translation: SIMD3(300.3, 0, 0)))
        let properties = try await service.properties(of: solid)
        let body = PrintingSTLExport.SelectedBody(id: CADID(), name: "Far", solid: solid, properties: properties)
        let mesh = try await service.verifiedSTL(for: solid)
        XCTAssertGreaterThan(mesh.maximum.x - mesh.minimum.x, properties.maximum.x - properties.minimum.x + 0.00001)
        let plate = try PrintPlate([body], settings: .init(width: 200, depth: 200, height: 200))
        let output = try temporaryFolder().appendingPathComponent("Far.3mf")
        let receipt = try await PrintingSTLExport.write([body], mode: .threeMF, to: output, geometry: service, plate: plate)
        XCTAssertEqual(receipt.triangleCount, 12)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
    }

    @MainActor private func addBox(_ size: Double, at origin: SIMD3<Double>, name: String, to history: PartHistory,
                                   geometry: GeometryService) async throws -> BodyVersion {
        let solid = try await geometry.box(width: size, depth: size, height: size)
        let placed = try await geometry.transform(solid, by: .init(translation: origin))
        return try await addImportedBody(placed, name: name, to: history, geometry: geometry).0
    }

    private func saveJob(_ request: SceneDocument.ExportRequest, ids: [CADID], mode: PrintingSTLExport.Mode,
                         review: SceneDocument.STLShellReview? = nil, acknowledged: Bool = false) -> SceneDocument.ExchangeSaveJob {
        .init(request: request, bodyIDs: ids, stlMode: mode, review: review, acknowledged: acknowledged)
    }

    @MainActor private func save(_ job: SceneDocument.ExchangeSaveJob, with document: SceneDocument, to url: URL) async throws {
        let operation = try XCTUnwrap(document.exportSelection(job, to: url), document.error ?? "")
        await operation.value
        XCTAssertNil(document.error); XCTAssertEqual(document.exportedName, url.path)
    }

    private func unzip(_ arguments: [String]) throws -> Data {
        let pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
        return output
    }
}
