import AppKit
import ImageIO
import MacCadPersistence
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SaveOrExportTests: XCTestCase {
    @MainActor func testCommandSearchOpensNativePanelAndCancelKeepsDocumentUnchanged() async throws {
        let document = try makeDocument(), original = document.part.package.manifest
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil },
                                        attachWorkspace: true)
        defer { controller.close(); document.cancelOperations() }
        let window = try XCTUnwrap(controller.window)
        if Application.backgroundTests {
            // SwiftUI needs an ordered host to present its real sheets. Keep
            // the entire parent and sheet outside all attached displays.
            let right = NSScreen.screens.map { $0.frame.maxX }.max() ?? 0
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrameOrigin(NSPoint(x: right + window.frame.width, y: 0))
            window.orderBack(nil)
        } else {
            controller.showWindow(nil)
        }
        document.showCommandSearch()
        try await waitUntil(iterations: 600) { window.attachedSheet != nil }
        let search = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(CommandSearch.Command.matching("Save or Export", in: document).first, .saveOrExport)
        CommandSearch.Command.saveOrExport.run(in: document)
        try await waitUntil(iterations: 600) { document.saveOrExportRequest != nil && window.attachedSheet != nil && window.attachedSheet !== search }
        let request = try XCTUnwrap(document.saveOrExportRequest)
        XCTAssertNotNil(window.attachedSheet); XCTAssertTrue(request.allows(.save))
        XCTAssertTrue(request.drawings.isEmpty)
        XCTAssertTrue(request.allows(.library)); XCTAssertFalse(request.allows(.step)); XCTAssertFalse(request.allows(.iges))
        XCTAssertFalse(request.allows(.stl)); XCTAssertFalse(request.allows(.printStudio)); XCTAssertFalse(request.allows(.image(.viewport)))
        document.saveOrExportRequest = nil
        try await waitUntil(iterations: 600) { window.attachedSheet == nil }
        XCTAssertNil(window.attachedSheet); XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertNil(document.exportRequest); XCTAssertNil(document.url)
    }

    /// FILE-09, UI-36 · a print handoff retains the active body and never starts a mesh export.
    @MainActor func testNativeRoutesReuseVerifiedSTEPAndPrintingAndKeepLibraryTarget() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(24, 16), thickness: 5)
        let document = try await openDocument(copyOf: history.current.package), folder = try temporaryFolder()
        let project = folder.appendingPathComponent("Shop plate.maccad")
        let copy = folder.appendingPathComponent("Shop plate Copy.maccad")
        var saves = 0, copies = 0, libraryRequest: SceneDocument.PartLibraryRequest?
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, openPartLibrary: {
            libraryRequest = $0
        }, save: { saves += 1; return document.savePart(to: project) }, saveCopy: {
            copies += 1
            _ = document.savePart(to: copy, asCopy: true)
        })
        defer { controller.close(); document.cancelOperations() }
        controller.showWindow(nil)
        document.selectBody(stock.id)

        controller.completeSaveOrExport(.save, request: try takeRequest(for: document))
        try await waitUntil(iterations: 600) { !document.saving }
        XCTAssertEqual(saves, 1)
        let saved = try await NativePackage.open(project)
        XCTAssertEqual(saved.manifest.features.map(\.id), document.part.package.manifest.features.map(\.id))
        let copyRequest = try takeRequest(for: document)
        XCTAssertTrue(copyRequest.allows(.saveCopy))
        controller.completeSaveOrExport(.saveCopy, request: copyRequest)
        try await waitUntil(iterations: 600) { !document.saving }
        XCTAssertEqual(copies, 1)
        let copyPackage = try await NativePackage.open(copy)
        XCTAssertEqual(copyPackage.manifest.features.map(\.id), saved.manifest.features.map(\.id))
        XCTAssertEqual(document.url?.lastPathComponent, copy.lastPathComponent)
        XCTAssertNotEqual(copyPackage.manifest.documentId, saved.manifest.documentId)

        controller.completeSaveOrExport(.step, request: try takeRequest(for: document))
        let step = try XCTUnwrap(document.exportRequest)
        XCTAssertEqual(step.format, .step); XCTAssertEqual(step.scope.initialSelection, [stock.id])
        let proof = try await document.prepareSTEPExport(step, bodyIDs: [stock.id])
        document.exportRequest = nil
        let stepURL = folder.appendingPathComponent("Plate.step")
        let stepJob = SceneDocument.ExchangeSaveJob(request: step, bodyIDs: [stock.id], stlMode: .perBody,
                                                     review: nil, acknowledged: false, stepPreparation: proof)
        await (try XCTUnwrap(document.exportSelection(stepJob, to: stepURL))).value
        let reimported = try await geometry.readSTEP(stepURL)
        let properties = try await geometry.properties(of: reimported)
        XCTAssertEqual(properties.volume, 1_920, accuracy: 1e-8)

        controller.completeSaveOrExport(.printStudio, request: try takeRequest(for: document))
        XCTAssertTrue(document.printStudioOpen)
        XCTAssertEqual(document.exportScope().initialPrintSelection, [stock.id])
        document.printStudioOpen = false
        controller.completeSaveOrExport(.stl, request: try takeRequest(for: document))
        let stl = try XCTUnwrap(document.exportRequest)
        XCTAssertEqual(stl.format, .stl); XCTAssertEqual(stl.scope.initialSelection, [stock.id])
        document.exportRequest = nil
        let stlURL = folder.appendingPathComponent("Plate.stl")
        let stlJob = SceneDocument.ExchangeSaveJob(request: stl, bodyIDs: [stock.id], stlMode: .perBody,
                                                    review: nil, acknowledged: false)
        await (try XCTUnwrap(document.exportSelection(stlJob, to: stlURL))).value
        XCTAssertGreaterThan(try Data(contentsOf: stlURL).count, 84); XCTAssertNil(document.error)

        controller.completeSaveOrExport(.library, request: try takeRequest(for: document))
        XCTAssertEqual(libraryRequest, .browse)
    }

    @MainActor func testImageOffersNameTheCurrentScopeAndRejectAChangedViewOrSelection() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document)
        viewport.frame = CGRect(x: 0, y: 0, width: 520, height: 360)
        viewport.drawableSize = viewport.frame.size
        document.selectBody(stock.id)
        viewport.update(increasedContrast: false, light: false)
        let partRequest = try takeRequest(for: document)
        XCTAssertEqual(partRequest.preferredImage, .selectedPart)
        XCTAssertTrue(partRequest.allows(.image(.viewport))); XCTAssertTrue(partRequest.allows(.image(.selectedPart)))
        XCTAssertFalse(partRequest.allows(.image(.sketch)))
        XCTAssertTrue(document.canContinueSaveOrExport(.image(.selectedPart), from: partRequest))
        document.camera.orbit(horizontal: 15, vertical: 4)
        XCTAssertFalse(document.canContinueSaveOrExport(.image(.selectedPart), from: partRequest))

        let sketchID = try XCTUnwrap(document.part.package.manifest.features.first?.id)
        document.selectFeature(sketchID)
        XCTAssertFalse(document.canContinueSaveOrExport(.step, from: partRequest))
        XCTAssertFalse(document.canContinueSaveOrExport(.printStudio, from: partRequest))
        let request = try takeRequest(for: document)
        XCTAssertEqual(request.preferredImage, .sketch); XCTAssertTrue(request.allows(.image(.sketch)))
        XCTAssertTrue(document.canContinueSaveOrExport(.image(.sketch), from: request))
        let image = try document.imageExportRequest(for: .sketch)
        let output = try temporaryFolder().appendingPathComponent("Plate sketch.png")
        await (try XCTUnwrap(document.exportImage(image, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNotNil(CGImageSourceCreateWithURL(output as CFURL, nil))
    }

    @MainActor func testHandoffRejectsAChangedModelAndCannotOpenDuringSketchEditing() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let document = try await openDocument(copyOf: history.current.package)
        var libraryOpened = false
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in },
                                        openPartLibrary: { _ in libraryOpened = true }, save: { nil })
        defer { controller.close(); document.cancelOperations() }
        controller.showWindow(nil)
        let request = try takeRequest(for: document)
        document.setBodyVisibility(false, for: [stock.id])
        XCTAssertFalse(document.matchesSaveOrExport(.step, from: request))
        controller.completeSaveOrExport(.library, request: request)
        XCTAssertFalse(libraryOpened)
        XCTAssertTrue(document.error?.contains("document or selection changed") == true)

        document.beginSketch()
        XCTAssertFalse(document.canShowSaveOrExport)
        controller.showSaveOrExport()
        XCTAssertNil(document.saveOrExportRequest)
    }

    @MainActor func testRebuildIssuesKeepEditableSaveAndExplainUnavailableSolidImages() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let outline = try await add(.sketch(.init(frame: SketchFrame(.xy),
                                                 draft: SketchDraft.rectangle(Point2(100, 100), Point2(110, 110)))),
                                    inputs: [.datum(.xy)], to: history)
        var package = history.current.package
        let cut = Feature(.extrude(.init(distance: 6, mode: .cut)), inputs: [.profile(outline.id), .target(stock.version)],
                          outputs: [.updating(stock.id)])
        package.manifest.features.append(cut)
        let document = try await openDocument(copyOf: package, assertNoError: false)
        defer { document.cancelOperations() }
        XCTAssertNotNil(document.part.states[cut.id]?.message)
        let viewport = try DrawableViewport(document: document)
        viewport.frame = CGRect(x: 0, y: 0, width: 520, height: 360)
        viewport.drawableSize = viewport.frame.size
        viewport.update(increasedContrast: false, light: false)
        let request = try takeRequest(for: document)
        XCTAssertTrue(request.includesRebuildIssues); XCTAssertTrue(request.allows(.save))
        XCTAssertTrue(request.allows(.step)); XCTAssertTrue(request.allows(.iges)); XCTAssertFalse(request.allows(.image(.viewport)))
        XCTAssertTrue(request.imageOptions.first { $0.id == .viewport }?.detail.contains("rebuild issues") == true)
        let output = try temporaryFolder().appendingPathComponent("Repairable plate.maccad")
        await document.saveAndAssert(to: output)
        let saved = try await NativePackage.open(output)
        XCTAssertEqual(saved.manifest.features.last?.id, cut.id)
    }

    // FILE-09. Command search and file output must agree, including when
    // an exact but unavailable result sits above another valid command.
    @MainActor func testDrawingSearchAndOutputRequireTheCurrentModel() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectBody(stock.id)
        let request = try takeRequest(for: document)
        XCTAssertEqual(request.drawings, [.shop, .assembly])
        XCTAssertFalse(request.allows(.drawing(.exploded)))
        XCTAssertTrue(document.canContinueSaveOrExport(.drawing(.shop), from: request))
        XCTAssertEqual(CommandSearch.Command.matching("PDF", in: document).first, .drawing(.shop))
        XCTAssertNil(CommandSearch.Command.search("Exploded Assembly Drawing", in: document).defaultCommand)
        CommandSearch.Command.drawing(.exploded).run(in: document)
        XCTAssertNil(document.takeDrawingRequest())
        let controller = makeDocumentWindow(document, attachWorkspace: true)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        document.showCommandSearch()
        try await waitUntil(iterations: 600) { window.attachedSheet != nil }
        XCTAssertNotNil(window.attachedSheet)
        CommandSearch.Command.drawing(.shop).run(in: document)
        try await waitUntil(iterations: 600) { window.attachedSheet == nil && controller.drawingPanel != nil }
        let drawing = try XCTUnwrap(controller.drawingPanel)
        XCTAssertNil(document.takeDrawingRequest())
        drawing.close()
        controller.completeSaveOrExport(.drawing(.shop), request: request)
        XCTAssertNotNil(controller.drawingPanel)
        XCTAssertFalse(controller.drawingPanel === drawing)
        document.selectFeature(try XCTUnwrap(original.features.first?.id))
        XCTAssertFalse(document.canContinueSaveOrExport(.drawing(.shop), from: request))
        XCTAssertEqual(document.part.package.manifest, original)
    }

    @MainActor private func takeRequest(for document: SceneDocument) throws -> SceneDocument.SaveOrExportRequest {
        document.showSaveOrExport()
        let request = try XCTUnwrap(document.saveOrExportRequest)
        document.saveOrExportRequest = nil
        return request
    }
}
