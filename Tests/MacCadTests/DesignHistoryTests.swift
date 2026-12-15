import AppKit
import PDFKit
import MacCadPersistence
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCadCore
@testable import MacCad

final class DesignHistoryTests: XCTestCase {
    @MainActor func testExternalWorkshopFiltersRestrictEveryRankAndRetainPlanetaryPatterns() throws {
        var request: MacCadMCP.Object = ["layout":"reverted","reduction":9,"moduleMM":1.5,"faceWidthMM":7,
                                         "boreDiameterMM":8,"objective":"mass","maxGearPatterns":2]
        let choices = try GearTrainSearch(.init(values:request)).solve().best
        let first = try XCTUnwrap(choices.first)
        XCTAssertEqual(first.reduction,9)
        XCTAssertTrue(choices.allSatisfy { $0.patterns == 2 })
        let masses = choices.filter { $0.reduction == 9 }.map(\.blankMass)
        XCTAssertEqual(masses,masses.sorted())
        request["maxBlankMassGrams"] = first.blankMass - 1
        XCTAssertEqual(try GearTrainSearch(.init(values:request)).solve().matching,0)
        request["maxGearPatterns"] = 6
        XCTAssertThrowsError(try GearTrainSearch(.init(values:request)))
        request.removeValue(forKey:"layout")
        request["twoStage"] = true
        XCTAssertNoThrow(try PlanetarySearch(.init(values:request)))
    }

    func testShaftStressVerifiesBothSidesOfShoulderAndPeakOnHollowCylinder() throws {
        let shaft = [Point2(0,5), Point2(100,5), Point2(100,10), Point2(0,10)]
        let map = try ShaftStress(points:shaft,frame:.init(.xy),loadN:1000,torqueNm:10,loadFraction:0.4)
        XCTAssertEqual(map.peak.stationMM, 40)
        let i = Double.pi * (10000-625)/4
        XCTAssertEqual(map.peak.bendingMPa, 240000/i, accuracy:1e-8)
        XCTAssertEqual(map.peak.shearMPa, 50000/i, accuracy:1e-8)
        let step = Array(shaft.prefix(3)) + [Point2(30,10), Point2(30,7), Point2(0,7)]
        let result = try ShaftStress(points:step,frame:.init(.xy),loadN:1000,torqueNm:10,loadFraction:0.4)
        XCTAssertEqual(result.peak.stationMM, 30)
        XCTAssertEqual(result.samples.filter { $0.stationMM == 30 }.map(\.outsideMM), [14,20])
        XCTAssertThrowsError(try ShaftStress(points:shaft,frame:.init(.xy),loadN:1000,torqueNm:-1,loadFraction:0.4))
    }

    @MainActor func testBranchGeometryMergesIndependentChangesAndRejectsDivergence() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 3)
        let base = history.current.package
        var live = base
        live.manifest.bodies[0].name = "Keep this label"
        try await makeStock(in: history, size: Point2(10, 20), origin: Point2(80, 0), thickness: 4)
        let branch = history.current.package
        let combined = try DesignBranch.merge(base: base, live: live, branch: branch)
        let reopened = try await history.prepareOpen(combined)
        XCTAssertEqual(reopened.active.count, 2)
        XCTAssertEqual(combined.manifest.bodies.first?.name, "Keep this label")
        XCTAssertTrue(reopened.rebuildIssues.isEmpty)
        XCTAssertEqual(combined.manifest.revision, live.manifest.revision)
        let repeated = try DesignBranch.merge(base: base, live: combined, branch: branch)
        XCTAssertEqual(repeated.manifest, combined.manifest)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: stock.id))
        XCTAssertThrowsError(try DesignBranch.merge(base: base, live: live, branch: history.current.package))
        var other = live
        other.manifest = PartManifest(occt: geometry.version)
        XCTAssertThrowsError(try DesignBranch.merge(base: base, live: live, branch: other))
    }

    @MainActor func testSnapshotsSurviveReopeningAndRestoreIndependentEditableCopies() async throws {
        let root = try temporaryFolder()
        let store = DesignHistoryStore(root: root)
        let (history, stock, _) = try await makeStockHistory(thickness: 3)
        let before = history.current.package
        let doc = before.manifest.documentId
        let saved = try await store.capture(before, name: "  Original plate  ")
        XCTAssertEqual(saved.name, "Original plate")
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: stock.id))
        try await makeStock(in: history, size: Point2(10, 20), origin: Point2(80, 0), thickness: 4)
        let latest = history.current
        let second = try await store.capture(latest.package, name: "With lug", parent:saved.id, rationale:"Fit second stop")
        let reopened = DesignHistoryStore(root: root)
        let rows = try await reopened.list(doc)
        XCTAssertEqual(rows, [second, saved])
        XCTAssertEqual(rows.first?.parent, saved.id)
        XCTAssertEqual(rows.first?.rationale, "Fit second stop")
        do {
            _ = try await store.capture(latest.package, name:"Invalid", parent:CADID())
            XCTFail("Missing parent")
        } catch {}
        let original = try await reopened.load(saved.id, in: doc)
        let review = try await DesignComparison.compare(original, with: latest, using: geometry, includeImages: false)
        XCTAssertEqual(review.report.changes.map(\.kind), ["changed", "added"])
        XCTAssertEqual(review.report.changes.first?.reasons, ["Finish"])
        XCTAssertEqual(review.report.current.volumeMM3 - review.report.snapshot.volumeMM3, 800, accuracy: 1e-6)
        let copy = try await openDocument(copyOf: original)
        defer { copy.cancelOperations() }
        XCTAssertNotEqual(copy.part.package.manifest.documentId, doc)
        XCTAssertNil(copy.url)
        XCTAssertTrue(copy.dirty)
        XCTAssertEqual(copy.part.package.manifest.features, before.manifest.features)
        XCTAssertEqual(history.current.package.manifest, latest.package.manifest)
        let isolated = try await reopened.list(copy.part.package.manifest.documentId)
        XCTAssertTrue(isolated.isEmpty)
        try await reopened.remove(saved.id, in: doc)
        let remaining = try await store.list(doc)
        XCTAssertEqual(remaining, [second])
    }

    @MainActor func testInvalidNamesForeignIDsAndChangedPackagesFailClosed() async throws {
        let root = try temporaryFolder()
        let store = DesignHistoryStore(root: root)
        let (history, _, _) = try await makeStockHistory(thickness: 3)
        let before = history.current.package
        let doc = before.manifest.documentId
        for name in ["   ", "a\nb", String(repeating: "a", count: 81)] {
            do { _ = try await store.capture(before, name: name); XCTFail("Accepted invalid name") } catch {}
        }
        let parent = try await store.capture(before, name: "Original")
        let plan = Data("[]".utf8)
        let saved = try await store.capture(before, name: "Test", parent: parent.id, replay: plan)
        let recorded = try await store.replay(saved.id, in: doc)
        XCTAssertEqual(recorded, plan)
        let recordedFile = root.appendingPathComponent("\(doc)/\(saved.id)/Steps.json")
        try Data("[{}]".utf8).write(to: recordedFile)
        do { _ = try await store.replay(saved.id, in: doc); XCTFail("Accepted altered plan") } catch {}
        do { _ = try await store.load(saved.id, in: CADID()); XCTFail("Cross-document access") } catch {}
        let file = root.appendingPathComponent("\(doc)/\(saved.id)/Design.maccad/manifest.json")
        var data = try Data(contentsOf: file)
        data.append(0x20)
        try data.write(to: file)
        do { _ = try await store.load(saved.id, in: doc); XCTFail("Replaced manifest") } catch {}
    }

    @MainActor func testSnapshotCarriesImportedGeometryAndNeverPublishesAPartialCopy() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try await NativePackage.open(root.appendingPathComponent("Examples/223 Chara Selector Plate.maccad"))
        XCTAssertFalse(source.geometry.isEmpty)
        let store = DesignHistoryStore(root: try temporaryFolder())
        let id = source.manifest.documentId
        let saved = try await store.capture(source, name: "Supplier")
        let restored = try await store.load(saved.id, in: id)
        XCTAssertEqual(restored.geometry, source.geometry)
        let doc = try await openDocument(copyOf: restored)
        defer { doc.cancelOperations() }
        XCTAssertNil(doc.part.featureRebuildIssue)
        XCTAssertEqual(doc.part.assembledBodies.count, 1)
        let incomplete = PartPackage(manifest: source.manifest)
        do { _ = try await store.capture(incomplete, name: "Missing import"); XCTFail("Saved incomplete data") } catch {}
        let entries = try await store.list(id)
        XCTAssertEqual(entries, [saved])
    }

    @MainActor func testMirzamSlideChangesPlacementWithoutChangingVolumeOrTheSource() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path = try temporaryFolder().appendingPathComponent("Copy.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/224 Mirzam Slotted Crank.maccad"), to: path)
        let doc = try await openDocument(at: path)
        defer { doc.cancelOperations() }
        let store = DesignHistoryStore(root: try temporaryFolder())
        let before = doc.part.package
        let entry = try await store.capture(before, name: "Long throw")
        let joint = try XCTUnwrap(doc.assemblyMotionJoints.first { $0.kind == .pinSlot })
        doc.beginMovingJoint()
        doc.selectMovingJoint(joint.id)
        doc.scrubJoint(to: -14, finish: true)
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        doc.applyAssemblyMotion()
        await doc.waitUntilIdle()
        let after = doc.part.package.manifest
        let saved = try await store.load(entry.id, in: before.manifest.documentId)
        let review = try await DesignComparison.compare(saved, with: doc.part, using: doc.geometry, includeImages: true)
        XCTAssertEqual(review.report.current.volumeMM3, review.report.snapshot.volumeMM3, accuracy: 1e-6)
        XCTAssertEqual(review.report.changes.count, 8)
        XCTAssertTrue(review.report.changes.allSatisfy { $0.reasons == ["Moved"] })
        XCTAssertEqual(try XCTUnwrap(review.report.changes.first?.translationMM).x, -28, accuracy: 1e-6)
        XCTAssertTrue(review.report.sections.contains("Assembly"))
        XCTAssertEqual(review.frames.count, 2)
        XCTAssertEqual(review.frames.first?.camera, review.frames.last?.camera)
        XCTAssertEqual(doc.part.package.manifest, after)
        XCTAssertTrue(doc.canUndo)
        if let shot = ProcessInfo.processInfo.environment["MACCAD_HISTORY_SHOT"] {
            let sheet = DesignHistorySheet(document: doc, store: store) { _ in }
            let host = NSHostingView(rootView: sheet.environment(\.colorScheme, .dark))
            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 920, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .darkAqua)
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(3))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: shot))
        }
    }

    @MainActor func testJanusReviewDistinguishesNominalFromToleranceLimitWithoutEditing() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "230 Janus Captive Slide.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let tools = MacCadMCP(application: Application())
        XCTAssertTrue(doc.canReviewChecks)
        let live = try await LiveDesignChecks.evaluate(doc, expected: doc.part.evaluationID)
        XCTAssertTrue(live.passed)
        do {
            _ = try await LiveDesignChecks.evaluate(doc, expected: UUID())
            XCTFail("A stale evaluation cannot publish a verdict")
        } catch is CancellationError {}
        let manifest = doc.part.package.manifest
        let source = try await tools.variedInspection(.init(values: [
            "revision": manifest.revision, "variation": [["name": "key_width", "value": 14.4] as MacCadMCP.Object]
        ]), in: doc)
        let checks = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: source.part.package.manifest)
        let result = try await checks.evaluate(source, geometry: doc.geometry, requirePass: false, detail: .summary)
        let row = try XCTUnwrap(result.rows.first)
        XCTAssertEqual(result.failed, ["Withdraw slide"])
        XCTAssertTrue(DesignChecksSheet.summary(row).contains("Keeper pin"))
        let corners = try XCTUnwrap(row["corners"] as? [MacCadMCP.Object])
        XCTAssertEqual(corners.map { $0["passed"] as? Bool }, [true, false])
        XCTAssertTrue(DesignChecksSheet.summary(corners[1]).contains("Cross key is blocked"))
        let replay = try XCTUnwrap(corners[1]["pullInspection"] as? MacCadMCP.Object)
        XCTAssertEqual(replay["direction"] as? String, "-y")
        let widths = try XCTUnwrap(replay["variation"] as? [MacCadMCP.Object])
        XCTAssertEqual(widths.first?["value"] as? Double, 14.55)
        XCTAssertEqual(doc.part.package.manifest, manifest)
        guard let shot = ProcessInfo.processInfo.environment["MACCAD_CHECKS_SHOT"] else { return }
        let view = DesignChecksSheet(document: doc, client: tools) {}
        try await captureSheet(view, size: NSSize(width: 1050, height: 750), path: shot)
    }

    @MainActor func testDiagnosticsMeasureCatalogJournalsOnAssembledAtlas() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = try temporaryFolder().appendingPathComponent("236 Atlas Bearing Cartridge.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + url.lastPathComponent), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let screen = try await DesignDiagnostics.evaluate(doc.part, previous: nil)
        XCTAssertEqual(screen.interfacesChecked, 2)
        XCTAssertFalse(screen.findings.isEmpty)
        XCTAssertTrue(screen.findings.allSatisfy { $0.kind == "extrusionThickness" && ($0.measuredMM ?? 1) < 1 })
        let custom = try await DesignDiagnostics.evaluate(doc.part, previous: nil, minimumWall: 0.1).findings
        XCTAssertTrue(custom.isEmpty)
        XCTAssertTrue(doc.saveAssemblyDrawing(AssemblyDrawingSettings()))
        let baseline = doc.part
        let first = try XCTUnwrap(baseline.package.manifest.features.first)
        guard case .sketch(let sketch) = first.parameters else { return XCTFail("Expected shaft profile") }
        let radius = try XCTUnwrap(sketch.constraints.first { $0.kind == .radius })
        let edit: MacCadMCP.Object = ["type": "setDimension", "constraint": radius.id.description,
                                      "field": "scalar", "value": 17.5]
        let args: MacCadMCP.Object = ["sketch": first.id.description, "edits": [edit]]
        let plan = try MacCadModelingPlan(label: "Resize spindle", objects: [
            ["command": "maccad_edit_sketch_geometry", "arguments": args]
        ])
        let client = MacCadMCP(application: Application())
        try client.beginPlan(plan, in: doc, revision: baseline.package.manifest.revision)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase == .ready }
        let id = try XCTUnwrap(doc.modelingPlan?.id)
        let proposal = try await client.designOverview(.init(values: [
            "revision": baseline.package.manifest.revision, "planId": id.uuidString, "diagnostics": true, "minimumWallMM": 0.1
        ]), in: doc)
        let alerts = try XCTUnwrap(proposal["diagnostics"] as? MacCadMCP.Object)
        XCTAssertEqual((alerts["findings"] as? [MacCadMCP.Object])?.count, 2)
        XCTAssertEqual(doc.part.evaluationID, baseline.evaluationID)
        try doc.applyModelingPlan(id: id)
        let changed = try await DesignDiagnostics.evaluate(doc.part, previous: doc.previousEvaluation)
        XCTAssertEqual(changed.findings.filter { $0.kind == "journal" }.map(\.alternatives), [["6207"], ["6207"]])
        XCTAssertEqual(changed.drawingReview, ["Assembly · Overview", "Section A–A"])
        XCTAssertEqual(changed.journalEdits.count,3)
        let trialID = doc.part.evaluationID
        for (i,edit) in changed.journalEdits.enumerated() {
            XCTAssertEqual(edit.diameterMM,40-0.02*Double(i),accuracy:0.0001)
            try edit.preview(in:doc,using:client,tolerance:0.05,minimumWall:1)
            try await waitUntil(iterations:600) { doc.modelingPlan?.phase != .preparing }
            XCTAssertEqual(doc.modelingPlan?.phase,.ready)
            doc.cancelEditing()
            XCTAssertEqual(doc.part.evaluationID,trialID)
        }
        if let shot = ProcessInfo.processInfo.environment["MACCAD_ADVISORY_SHOT"] {
            try await captureSheet(DiagnosticReview(report:changed,preview:{ _ in }),size:NSSize(width:350,height:570),path:shot)
        }
    }

    @MainActor func testJanusRepairFindsPassingEditWithoutApplyingIt() async throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "230 Janus Captive Slide.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at:root.appendingPathComponent("Examples/" + name),to:url)
        let doc = try await openDocument(at:url)
        defer { doc.cancelOperations() }
        let client = MacCadMCP(application:Application())
        let edit: MacCadMCP.Object = ["action":"set","name":"key_width","formula":["text":"14.4 mm","lengthUnit":"mm"]]
        let plan = try MacCadModelingPlan(label:"Widen", objects:[["command":"maccad_edit_parameter","arguments":edit]])
        try client.beginPlan(plan,in:doc,revision:doc.part.package.manifest.revision)
        try await waitUntil(iterations:600) { doc.modelingPlan?.phase == .ready }
        try doc.applyModelingPlan(id:XCTUnwrap(doc.modelingPlan?.id))
        let baseline = doc.part.package.manifest
        let review = try await LiveDesignChecks.evaluate(doc,expected:doc.part.evaluationID)
        XCTAssertFalse(review.passed)
        XCTAssertEqual(RepairSuggestions.drivers(in: baseline).map(\.name), ["key_width"])
        if let shot = ProcessInfo.processInfo.environment["MACCAD_REPAIR_SHOT"] {
            let view = DesignChecksSheet(document: doc, client: client) {}
            try await captureSheet(view, size: NSSize(width: 1050, height: 750), path: shot)
        }
        let study = try RepairSuggestions.search(doc,driver:"key_width",step:0.1)
        study.start(in:doc)
        await study.task?.value
        let receipt = study.receipt(in:doc.part)
        let editResult = try XCTUnwrap((receipt["edits"] as? [MacCadMCP.Object])?.first)
        XCTAssertEqual(editResult["to"] as? Double,14.3)
        let options = RepairSuggestions.options(receipt)
        XCTAssertEqual(options.map(\.value), [14.3, 14.2, 14.1])
        if let shot = ProcessInfo.processInfo.environment["MACCAD_REPAIR_OPTIONS"] {
            let (_, data) = try await study.render(indices: options.map(\.id), includeBaseline: true,
                                                   preset: .gallery, in: doc)
            try data.write(to: URL(fileURLWithPath: shot))
        }
        try study.preview(XCTUnwrap((receipt["rankedIndices"] as? [Int])?.first),in:doc)
        try await waitUntil(iterations:600) { doc.modelingPlan?.phase == .ready }
        XCTAssertEqual(doc.part.package.manifest,baseline)
        doc.cancelEditing()
        XCTAssertEqual(doc.part.package.manifest,baseline)
        if let shot = ProcessInfo.processInfo.environment["MACCAD_BRANCH_SHOT"] {
            let store = DesignHistoryStore(root: try temporaryFolder())
            let original = try XCTUnwrap(doc.previousEvaluation)
            let parent = try await store.capture(original.package, name: "Original key")
            _ = try await store.capture(doc.part.package, name: "Wider key", parent: parent.id,
                                        rationale: "Check withdrawal at the maximum key width.")
            doc.undo()
            defer { doc.redo() }
            let view = DesignHistorySheet(document: doc, store: store) { _ in }
            try await captureSheet(view, size: NSSize(width: 1040, height: 730), path: shot)
        }
    }

    @MainActor func testSavedFixtureRejectsBothPinObstructionsAndLostSurroundingStock() async throws {
        typealias Object = MacCadMCP.Object
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "233 Chertan Fixture Plate.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let tools = MacCadMCP(application: Application())
        let manifest = doc.part.package.manifest
        let checks = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: manifest)
        XCTAssertEqual(checks.pinCount, 16)
        for value in [4.8, 6.5, 5.8] {
            let source = try await tools.variedInspection(.init(values: [
                "revision": manifest.revision, "variation": [["name": "hole_4_diameter", "value": value] as Object]
            ]), in: doc)
            let result = try await checks.evaluate(source, geometry: doc.geometry, requirePass: false)
            if value == 5.8 {
                XCTAssertTrue(result.failed.isEmpty)
                XCTAssertTrue(DesignChecksSheet.summary(result.rows[0]).contains("12 pins"))
                continue
            }
            XCTAssertEqual(result.failed, ["Dial on twelve pins"])
            let test = try XCTUnwrap(result.rows[0]["fixture"] as? Object)
            let failed = try XCTUnwrap(test["failures"] as? [Object])
            XCTAssertEqual(failed.count, 12)
            XCTAssertTrue(DesignChecksSheet.summary(result.rows[0], page: 12).hasPrefix("Pin 12 "))
            XCTAssertNil(DesignChecksSheet.fixtureFailure(result.rows[0], page: 13))
            for row in failed {
                XCTAssertEqual(try XCTUnwrap(row["overlapMM3"] as? Double) > 0, value < 5)
                XCTAssertEqual(try XCTUnwrap(row["missingLandMM3"] as? Double) > 0, value > 6)
            }
        }
        XCTAssertEqual(doc.part.package.manifest, manifest)
        guard let shot = ProcessInfo.processInfo.environment["MACCAD_PIN_SHOT"] else { return }
        var proposal = manifest
        proposal.setParameters(try doc.documentParameters.map { parameter in
            guard parameter.name == "pitch_diameter_1" else { return parameter }
            return .init(name: parameter.name, kind: parameter.kind, formula: try ParameterFormula("79 mm", unit: .mm))
        })
        doc.beginParameterEditing()
        await doc.previewParametersAndWait(proposal)
        XCTAssertTrue(doc.canApplyParameterPreview(proposal), doc.error ?? "")
        doc.applyParameterPreview(proposal)
        let view = DesignChecksSheet(document: doc, client: tools) {}
        try await captureSheet(view, size: NSSize(width: 1050, height: 750), path: shot)
    }

    @MainActor func testLinkedKrazOpensWithCachedDimensionsAndFindsChertanByIdentity() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = try temporaryFolder()
        let app = Application(documentRecoveryRoot: dir.appendingPathComponent("Recovery"))
        let client = MacCadMCP(application: app)
        func copy(_ name: String) throws -> URL {
            let url = dir.appendingPathComponent(name + ".maccad")
            try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name + ".maccad"), to: url)
            return url
        }
        let doc = try await openDocument(at: copy("234 Kraz Adapter"))
        defer { doc.cancelOperations() }
        let manifest = doc.part.package.manifest
        XCTAssertTrue(doc.canLinkDimensions)
        XCTAssertEqual(manifest.dimensionLinks.count, 3)
        XCTAssertEqual(try XCTUnwrap(doc.part.assembledBodies.first?.scene.properties.volume), 57773.8889, accuracy: 0.0001)
        func states() throws -> [String] {
            let report = try client.listDimensionLinks(manifest)
            return try XCTUnwrap(report["items"] as? [MacCadMCP.Object]).compactMap { $0["status"] as? String }
        }
        XCTAssertEqual(try states(), ["closed", "closed", "closed"])
        let window = try await app.mcpOpen(copy("233 Chertan Fixture Plate"))
        defer { window.window?.close() }
        XCTAssertEqual(try states(), ["current", "current", "current"])
        if let path = ProcessInfo.processInfo.environment["MACCAD_LENS_SHOT"] {
            let stage = try await openDocument(at: copy("237 Dione Linear Stage"))
            defer { stage.cancelOperations() }
            let panel = AssemblyLensSheet(document: stage, close: {}, mode: .dependencies)
            try await captureSheet(panel, size: NSSize(width: 970, height: 710), path: path)
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_SPIN_SHOT"] {
            let wheel = try await openDocument(at: copy("226 Porrima Inertia Wheel"))
            defer { wheel.cancelOperations() }
            let panel = MechanicalDesignSheet(document:wheel,client:client,close:{},calculate:true,calculation:.spinUp)
            try await captureSheet(panel,size:NSSize(width:870,height:900),path:path)
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_MECHANICAL_SHOT"] {
            for calculate in [false,true] {
                let panel = MechanicalDesignSheet(document: doc, client: client, close: {}, calculate: calculate)
                try await captureSheet(panel, size: NSSize(width: 870, height: 585), path: path + (calculate ? "-life.png" : "-stock.png"))
            }
        }
        guard let shot = ProcessInfo.processInfo.environment["MACCAD_LINK_SHOT"] else { return }
        let source = window.sceneDocument
        var changed = source.part.package.manifest
        changed.setParameters(try (changed.parameters ?? []).map { item in
            guard item.name == "pitch_diameter_1" else { return item }
            return DocumentParameter(name: item.name, kind: .length, formula: try ParameterFormula("78.2 mm", unit: .mm, locale: .init(identifier: "en_US")))
        })
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            source.applyParameterChanges(changed, onReady: { result.resume() }, onError: { result.resume(throwing: MCPFailure($0)) })
        }
        XCTAssertEqual(try states().filter { $0 == "changed" }.count, 1)
        let view = LinkedDimensionsSheet(document: doc, client: client) {}
        try await captureSheet(view, size: NSSize(width: 860, height: 570), path: shot)
    }

    @MainActor func testMotorCaseAndLinkedRuleSharePreviewAndUndo() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "144 Mintaka Opposed Racks.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.closeMotor(); doc.cancelOperations() }
        let original = doc.part, manifest = original.package.manifest
        let client = MacCadMCP(application: Application())
        let motion = try XCTUnwrap(manifest.motorDrive).resolve(in: original)
        doc.beginMotor()
        let reading = try await MotorSpaceReading.measure(in: doc, motion: motion, caseID: nil, gap: 1)
        XCTAssertThrowsError(try client.previewMotorCase(reading, in: doc, wall: 0, track: true))
        XCTAssertNotNil(doc.motorEditorID)
        if let path = ProcessInfo.processInfo.environment["MACCAD_CASE_SHOT"] {
            let panel = MotorEditor(document: doc, tab: .space)
                .frame(width: 304, height: 760)
                .background(Color(nsColor: .windowBackgroundColor))
            try await captureSheet(panel, size: NSSize(width: 304, height: 760), path: path)
        }
        try client.previewMotorCase(reading, in: doc, wall: 4, track: true)
        XCTAssertNil(doc.motorEditorID)
        try await waitUntil(iterations: 4000) { doc.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(plan.phase, .ready, doc.error ?? "Enclosure plan not ready")
        XCTAssertEqual(doc.part.active.count, original.active.count)
        XCTAssertEqual(doc.part.package.manifest.designRequirements, manifest.designRequirements)
        let preview = try XCTUnwrap(doc.confirmation?.result)
        let rule = try XCTUnwrap(MotorSpaceReading.rules(preview.package.manifest).first)
        XCTAssertNil(original.active[rule.enclosure])
        let body = try XCTUnwrap(preview.active[rule.enclosure].flatMap(preview.assembledBody))
        let box = body.scene.properties, size = box.maximum - box.minimum
        XCTAssertEqual(size.x, 173.362818, accuracy: 1e-5)
        XCTAssertEqual(size.y, 96, accuracy: 1e-5)
        XCTAssertEqual(size.z, 35, accuracy: 1e-5)
        try doc.applyModelingPlan(id: plan.id)
        XCTAssertEqual(doc.part.active.count, original.active.count + 1)
        XCTAssertEqual(try MotorSpaceReading.rules(doc.part.package.manifest).first?.enclosure, rule.enclosure)
        XCTAssertEqual(doc.part.package.manifest.revision, manifest.revision + 1)
        doc.undo()
        XCTAssertEqual(doc.part.active.count, original.active.count)
        XCTAssertEqual(doc.part.package.manifest.parameters, manifest.parameters)
        XCTAssertEqual(doc.part.package.manifest.designRequirements, manifest.designRequirements)
    }

    @MainActor func testMintakaMotorSpaceTracksDraftAndUpdatesOnlyItsOwnCheck() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "240 Mintaka Travel Case.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.closeMotor(); doc.cancelOperations() }
        let manifest = doc.part.package.manifest
        let rule = try XCTUnwrap(MotorSpaceReading.rules(manifest).first)
        var draft = try XCTUnwrap(manifest.motorDrive)
        doc.beginMotor()
        let drive = try draft.resolve(in: doc.part)
        // Both racks move along X. The narrow Y gap between rack and rail
        // is invariant, but does not by itself prove a maximum distance.
        let source = MacCadMCP.InspectionSource(part: doc.part, details: [:], validate: {})
        let ids = try ["Rear rack", "Rear guide"].map { name in
            try XCTUnwrap(manifest.bodies.first { $0.name == name }).id.description
        }
        var args: MacCadMCP.Object = ["bodyIDs": ids, "samples": 2, "adaptive": true, "minimumClearanceMM": 0.25]
        let bounded = try await MacCadMCP.driveReport(.init(values: args), source: source, geometry: doc.geometry, includeSamples: false)
        XCTAssertEqual(bounded["driveStatus"] as? String, "clear")
        let fixed = try XCTUnwrap(bounded["fixedSeparation"] as? MacCadMCP.Object)
        XCTAssertEqual(fixed["axis"] as? String, "y")
        XCTAssertEqual(try XCTUnwrap(fixed["minimumMM"] as? Double), 0.3, accuracy: 1e-6)
        args["maximumClearanceMM"] = 0.31
        let limited = try await MacCadMCP.driveReport(.init(values: args), source: source, geometry: doc.geometry, includeSamples: false)
        XCTAssertEqual(limited["driveStatus"] as? String, "unresolved")
        let room = try await MotorSpaceReading.measure(in: doc, motion: drive, caseID: nil, gap: 2)
        XCTAssertNil(room.map.fit)
        XCTAssertEqual(room.map.bounds.size.x, 167.362818, accuracy: 1e-5)
        XCTAssertThrowsError(try doc.saveMotorCheck(room, name: "Missing case"))
        draft.turns *= 2
        let changed = try await MotorSpaceReading.measure(in: doc, motion: draft.resolve(in: doc.part),
                                                          caseID: rule.enclosure, gap: rule.gap)
        XCTAssertEqual(changed.map.fit?.status, "outside")
        XCTAssertThrowsError(try doc.saveMotorCheck(changed, name: "Draft"))
        if let path = ProcessInfo.processInfo.environment["MACCAD_SPACE_SHOT"] {
            let panel = MotorEditor(document: doc, tab: .space)
                .frame(width: 304, height: 760)
                .background(Color(nsColor: .windowBackgroundColor))
            try await captureSheet(panel, size: NSSize(width: 304, height: 760), path: path)
        }
        let tight = try await MotorSpaceReading.measure(in: doc, motion: drive, caseID: rule.enclosure, gap: 2.5)
        let fit = try XCTUnwrap(tight.map.fit)
        XCTAssertEqual(fit.status, "outside")
        XCTAssertEqual(fit.slack, -0.5, accuracy: 1e-6)
        XCTAssertThrowsError(try doc.saveMotorCheck(tight, name: "   "))
        try doc.saveMotorCheck(tight, name: "Service gap")
        XCTAssertNil(doc.motorEditorID)
        let saved = try MotorSpaceReading.rules(doc.part.package.manifest)
        XCTAssertEqual(saved.map(\.name), ["Service gap"])
        XCTAssertEqual(saved.first?.gap, 2.5)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.designRequirements, manifest.designRequirements)
        doc.beginMotor()
        XCTAssertThrowsError(try doc.saveMotorCheck(tight, name: "Stale"))
        doc.closeMotor()
        // A custom precision check on the same shell must survive adding a new rule.
        var custom = try MacCadMCP.storedChecks(manifest)
        var box = try XCTUnwrap(custom[0]["driveEnvelope"] as? MacCadMCP.Object)
        box["intervals"] = 12
        custom[0]["driveEnvelope"] = box
        let checks = try SavedDesignChecks(json: JSONSerialization.data(withJSONObject: custom), in: manifest)
        try doc.saveDesignChecks(checks)
        doc.beginMotor()
        let scan = try await MotorSpaceReading.measure(in: doc, motion: XCTUnwrap(manifest.motorDrive).resolve(in: doc.part),
                                                       caseID: rule.enclosure, gap: 1)
        XCTAssertThrowsError(try doc.saveMotorCheck(scan, name: rule.name))
        try doc.saveMotorCheck(scan, name: "Full stroke")
        let both = try MacCadMCP.storedChecks(doc.part.package.manifest)
        XCTAssertEqual(both.count, 2)
        XCTAssertEqual((both.first?["driveEnvelope"] as? MacCadMCP.Object)?["intervals"] as? Int, 12)
        doc.beginMotor()
        let motor = try XCTUnwrap(manifest.motorDrive).resolve(in: doc.part)
        let pair = try MacCadMCP.Arguments(values: args).required("bodyIDs") as [CADID]
        let guide = MotorPairReading.Rule(name: "Rack guide", pair: pair, minimum: 0.25, maximum: 20, budget: 9)
        let measured = try await MotorPairReading.measure(in: doc, motion: motor, settings: guide, original: nil, range: 0...1)
        try doc.saveMotorCheck(measured, name: guide.name)
        XCTAssertEqual(try MotorPairReading.Rule.editable(in: doc.part.package.manifest, motor: motor.drive), [guide])
        XCTAssertEqual(try MacCadMCP.storedChecks(doc.part.package.manifest).count, 3)
    }

    @MainActor func testPyxisSavedMotorRuleAndBetweenSampleFailureReplay() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "91 Pyxis Corner Gauge.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let part = doc.part, manifest = part.package.manifest
        let motion = try XCTUnwrap(manifest.motorDrive).resolve(in: part)
        let rule = try XCTUnwrap(MacCadMCP.storedChecks(manifest).first?["drive"] as? MacCadMCP.Object)
        let ids: [CADID] = try MacCadMCP.Arguments(values: rule).required("bodyIDs")
        let bodies = ids.compactMap { part.active[$0].flatMap(part.assembledBody) }
        XCTAssertEqual(bodies.count, 2)
        let saved = try DesignRequirements(.init(values: ["requirements": MacCadMCP.storedChecks(manifest)]))
        let source = MacCadMCP.InspectionSource(part: part, details: [:], validate: {})
        let verified = try await saved.evaluate(source, geometry: doc.geometry, requirePass: true)
        XCTAssertTrue(verified.failed.isEmpty)
        XCTAssertTrue(DesignChecksSheet.summary(try XCTUnwrap(verified.rows.first)).contains("Travel clear"))
        doc.beginMotor()
        defer { doc.closeMotor() }
        let original = try XCTUnwrap(MotorPairReading.Rule.editable(in: manifest, motor: motion.drive).first)
        var revised = original
        revised.minimum = 0.13
        let measurement = try await MotorPairReading.measure(in: doc, motion: motion, settings: revised, original: original, range: 0...1)
        let result = measurement.scan
        XCTAssertEqual(result.status, "violation")
        XCTAssertEqual(result.low.gap.distance, 0.12532, accuracy: 0.00001)
        XCTAssertEqual(result.low.degrees, 98.4375, accuracy: 0.0001)
        XCTAssertEqual(result.intervals.map(\.range.lowerBound), result.samples.dropLast().map(\.fraction))
        XCTAssertEqual(result.intervals.map(\.range.upperBound), result.samples.dropFirst().map(\.fraction))
        doc.positionMotor(motion, at: result.worst.fraction)
        XCTAssertEqual(doc.motorFraction, result.low.fraction)
        let cancelled = Task { @MainActor in
            try await DriveClearanceScan.run(motor: motion, first: bodies[0], second: bodies[1],
                start: 0, end: 1, minimum: 0, maximum: nil, count: 61, adaptive: true,
                geometry: doc.geometry, validate: { throw CancellationError() })
        }
        do { _ = try await cancelled.value; XCTFail("Expected cancelled scan") } catch is CancellationError {}
        doc.positionMotor(motion, at: 0.75)
        XCTAssertEqual(doc.motorFraction, 0.75)
        XCTAssertEqual(doc.part.package.manifest.revision, manifest.revision)
        if let path = ProcessInfo.processInfo.environment["MACCAD_GAP_SHOT"] {
            let panel = MotorEditor(document: doc, tab: .clearance)
                .frame(width: 304, height: 760)
                .background(Color(nsColor: .windowBackgroundColor))
            try await captureSheet(panel, size: NSSize(width: 304, height: 760), path: path)
        }
        let target = try temporaryFolder().appendingPathComponent("Pyxis clearance.pdf")
        try await measurement.exportPDF(in: doc, title: "Pin allowance", to: target)
        let bytes = try Data(contentsOf: target)
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(pdf.pageCount, 1)
        let content = try XCTUnwrap(pdf.string)
        XCTAssertTrue(content.contains("Pin allowance") && content.contains("VIOLATION"))
        XCTAssertTrue(content.contains("98.4375") && content.contains("Orbit pin"))
        XCTAssertEqual(doc.part.package.manifest.revision, manifest.revision)
        let partial = try await MotorPairReading.measure(in: doc, motion: motion, settings: revised,
                                                        original: original, range: 0...0.05)
        XCTAssertThrowsError(try doc.saveMotorCheck(partial, name: "Only 5%"))
        let duplicate = try await MotorPairReading.measure(in: doc, motion: motion, settings: revised,
                                                          original: nil, range: 0...1)
        XCTAssertThrowsError(try doc.saveMotorCheck(duplicate, name: "Over the shared budget"))
        try doc.saveMotorCheck(measurement, name: "Pin allowance")
        XCTAssertNil(doc.motorEditorID)
        let updated = try MotorPairReading.Rule.editable(in: doc.part.package.manifest, motor: motion.drive)
        XCTAssertEqual(updated.map(\.name), ["Pin allowance"])
        XCTAssertEqual(updated.first?.minimum, 0.13)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.designRequirements, manifest.designRequirements)
        doc.beginMotor()
        XCTAssertThrowsError(try doc.saveMotorCheck(measurement, name: "Stale"))
        do {
            try await measurement.exportPDF(in: doc, title: "Stale", to: target)
            XCTFail("Stale measurement replaced the exported report")
        } catch is MCPFailure {}
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    @MainActor func testPlateMapSelectsBothLayoutsAndTheRecoveredBoltCircle() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "233 Chertan Fixture Plate.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let body = try XCTUnwrap(doc.part.assembledBodies.first)
        let plate = try PlateRecipe(body.scene.mesh, linkMargins: true, inferCircles: true)
        XCTAssertEqual(plate.holeGroups.count, 7)
        let volume = body.scene.properties.volume
        var machine = MillSetup.sample(plate)
        let plan = try MillSetup.plan(plate, volume:volume, machine:machine, readings:[
            .init(dimension:"thickness",actualMM:plate.size.z+0.02,lowerMM:0,upperMM:0.02),
            .init(dimension:"thickness",actualMM:plate.size.z-0.01,lowerMM:0,upperMM:0.02)])
        XCTAssertEqual(plan.inspection.map(\.passed), [true,false])
        XCTAssertEqual(plan.setups, ["Prep","Top","Bottom"])
        XCTAssertEqual(plan.operations.reduce(0) { $0 + $1.removedMM3 }, plan.stockVolumeMM3-volume, accuracy:0.001)
        let quote = try XCTUnwrap(plan.quoted(.init()).estimate)
        XCTAssertEqual(quote.screening,"inspectionFailed")
        XCTAssertEqual(quote.setupCount,3)
        XCTAssertGreaterThan(quote.stationCount,plan.operations.count)
        XCTAssertTrue(quote.tooling.contains { $0.contains("end mill") })
        var rates = ShopEstimate.Rates()
        rates.quantity = 10
        let batch = try XCTUnwrap(plan.quoted(rates).estimate)
        XCTAssertEqual(quote.costPerPart - batch.costPerPart, 0.9 * 45 * 90 / 60,accuracy:1e-8)
        rates.removalCM3PerMinute = 0
        XCTAssertThrowsError(try plan.quoted(rates))
        machine.fluteMM = 1
        machine.travelXMM = 1
        machine.cutterMM = 25
        machine.holderMM = 30
        let hard = try MillSetup.plan(plate,volume:volume,machine:machine)
        XCTAssertTrue(hard.warnings.contains { $0.contains("XY") })
        XCTAssertTrue(hard.operations.flatMap(\.warnings).contains("Cut exceeds flute length."))
        XCTAssertTrue(hard.operations.flatMap(\.warnings).contains("Cutter wider than feature."))
        machine.stockYMM = plate.size.y - 1
        XCTAssertThrowsError(try MillSetup.plan(plate,volume:volume,machine:machine))
        if let shot = ProcessInfo.processInfo.environment["MACCAD_MILL_SHOT"] {
            try await captureSheet(MillPanel(plate:plate,volume:volume), size:NSSize(width:940,height:680), path:shot)
        }
        let plot = PlatePlot(plate: plate, size: CGSize(width: 640, height: 420))
        for (i, group) in plate.holeGroups.enumerated() {
            for cut in group.cuts { XCTAssertEqual(plot.pick(plot.point(cut.center)), i) }
        }
        XCTAssertNil(plot.pick(.zero))
        let circle = try XCTUnwrap(plate.holeGroups.first { $0.cuts.first?.ring != nil })
        XCTAssertEqual(circle.cuts.count, 12)
        XCTAssertTrue(circle.drill.top)
        let linear = try PlateRecipe(body.scene.mesh, linkMargins: false, inferCircles: false)
        XCTAssertTrue(linear.rings.isEmpty)
        XCTAssertGreaterThan(linear.parameters.count, plate.parameters.count)
        guard let shot = ProcessInfo.processInfo.environment["MACCAD_PLATE_SHOT"] else { return }
        let view = SolidRecoverySheet(kind: .plate, document: doc, client: MacCadMCP(application: Application())) { _, _ in }
        try await captureSheet(view, size: NSSize(width: 1030, height: 660), path: shot)
    }

    @MainActor func testProximaRecoveryHighlightsLinkedLandsAndPreservesSelectedRibWhenUnlinked() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "231 Proxima Spindle.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        XCTAssertTrue(doc.canRecoverSolid)
        let tools = MacCadMCP(application: Application())
        let manifest = doc.part.package.manifest
        let id = try XCTUnwrap(manifest.bodies.first?.id)
        let inspected = try await tools.inspectTurning(.init(values: ["revision": manifest.revision, "body": id.description]), in: doc)
        let linked = inspected.profile(linked: true)
        if let shot = ProcessInfo.processInfo.environment["MACCAD_LATHE_SHOT"] {
            try await captureSheet(TurningSetupSheet(profile:linked,volume:inspected.turning.volume),
                                   size:NSSize(width:800,height:635),path:shot)
        }
        let rows = linked.dimensions(stationsOnly: false)
        let ribs = try XCTUnwrap(rows.first { $0.id == "land_diameter_7" })
        XCTAssertEqual(ribs.title, "Outer land 7")
        XCTAssertEqual(ribs.indices.map { linked.points[$0].x }, [39, 41, 47, 49, 55, 57])
        let plot = TurningPlot(linked, size: CGSize(width: 752, height: 410))
        let top = CGPoint(x: plot.x0 + 56.4 * plot.scale, y: plot.cy - 33 * plot.scale)
        let chosen = try XCTUnwrap(plot.pick(top, rows: rows))
        XCTAssertEqual(chosen, ribs.indices.last)
        XCTAssertEqual(plot.pick(CGPoint(x: top.x, y: 2 * plot.cy - top.y), rows: rows), chosen)
        XCTAssertNil(plot.pick(CGPoint(x: top.x, y: plot.cy), rows: rows))
        let independent = inspected.profile(linked: false).dimensions(stationsOnly: false)
        let rib = try XCTUnwrap(independent.first { $0.indices.contains(chosen) })
        XCTAssertEqual(rib.indices.map { linked.points[$0].x }, [55, 57])
        let stations = linked.dimensions(stationsOnly: true)
        XCTAssertEqual(stations.map(\.value), linked.stations.values.sorted())
        XCTAssertEqual(stations.first(where: { $0.indices.contains(chosen) })?.value, 57)
        XCTAssertEqual(doc.part.package.manifest, manifest)
        guard let shot = ProcessInfo.processInfo.environment["MACCAD_TURNING_SHOT"] else { return }
        let view = SolidRecoverySheet(kind: .turning, document: doc, client: tools) { _, _ in }
        try await captureSheet(view, size: NSSize(width: 1030, height: 660), path: shot)
    }

    func testFamilySeparatesCoincidentSizesAndRejectsAmbiguousOrIncompatibleSections() throws {
        func part(_ radius: Double, _ length: Double) -> [Point2] {
            [Point2(0, 6), Point2(3, 6), Point2(3, 4), Point2(5, 4), Point2(5, radius),
             Point2(length, radius), Point2(length, 0), Point2(0, 0)]
        }
        let original = part(6, 8), altered = part(7, 12)
        let pair = try TurningProfile.Family(original, name: "A", variants: [("B", Array(altered.reversed()))], linked: true)
        XCTAssertEqual(pair.splitDiameters, ["land_diameter_1": ["land_diameter_1", "land_diameter_3"]])
        let changes = try XCTUnwrap(pair.configurations.last?["changesMM"] as? [String: Double])
        XCTAssertEqual(changes, ["land_diameter_3": 14, "station_3": 12])
        let lengthOnly = try TurningProfile.Family(original, name: "A", variants: [("B", part(6, 10))], linked: true)
        XCTAssertTrue(lengthOnly.splitDiameters.isEmpty)
        XCTAssertEqual(lengthOnly.base.diameters.count, 2)
        XCTAssertThrowsError(try TurningProfile.Family(original, name: "A", variants: [("a", altered)], linked: true))
        XCTAssertThrowsError(try TurningProfile.Family(original, name: "A", variants: [("B", original)], linked: true))
        XCTAssertThrowsError(try TurningProfile.Family(original, name: "A", variants: [("B", part(3, 8))], linked: true))
        var different = altered
        different[4] = Point2(6, 7)
        XCTAssertThrowsError(try TurningProfile.Family(original, name: "A", variants: [("B", different)], linked: false))
    }

    func testOffsetInferenceRequiresMotionAndKeepsGroupsLocal() throws {
        func shaft(_ shoulder: Double, _ end: Double, _ tip: Double, _ seat: Double) -> [Point2] {
            [Point2(0, 5), Point2(shoulder, 5), Point2(shoulder, 4), Point2(6, 4),
             Point2(6, seat), Point2(end - 1.25, seat), Point2(end, tip), Point2(end, 0), Point2(0, 0)]
        }
        let original = shaft(2, 10, 6, 7), next = shaft(3, 11, 7, 8)
        func infer(_ last: [Point2], enabled: Bool = true) throws -> [String: String] {
            try TurningProfile.Family(original, name: "A", variants: [("B", next), ("C", last)],
                                      linked: true, inferOffsets: enabled).inferredFormulas
        }
        let last = shaft(4, 12, 8, 9)
        XCTAssertEqual(try infer(last), ["station_3": "station_4 - 1.25 mm", "corner_diameter_1": "land_diameter_3 - 2 mm"])
        XCTAssertTrue(try infer(last, enabled: false).isEmpty)
        XCTAssertEqual(try infer(shaft(4, 12, 7.5, 9)), ["station_3": "station_4 - 1.25 mm"])
    }

    @MainActor func testShaulaRepairShowsSavedGeometryWithoutReplacingTheCurrentSize() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let name = "232 Shaula Mandrel Family.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let manifest = doc.part.package.manifest
        let size = try XCTUnwrap(manifest.configurations.first { $0.name == "Extended" })
        let recipe = try Data(contentsOf: root.appendingPathComponent("Examples/requirements/232-shaula-fixture.json"))
        var args = try XCTUnwrap(JSONSerialization.jsonObject(with: recipe) as? MacCadMCP.Object)
        args["configurationID"] = size.id.description
        args["drivers"] = [["name": "station_35", "step": 4, "decrease": 1, "increase": 0] as MacCadMCP.Object,
                           ["name": "land_diameter_8", "step": 4, "decrease": 0, "increase": 1]]
        let study = try DesignStudy(.init(values: args), part: doc.part, repairing: true)
        doc.designStudy = study
        study.start(in: doc)
        await study.task?.value
        let row = try XCTUnwrap((study.receipt(in: doc.part)["rankedIndices"] as? [Int])?.first)
        try study.preview(row, in: doc)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(ConfigurationRepairReview.size(plan, in: doc)?.id, size.id)
        let tools = MacCadMCP(application: Application())
        let pair = try await tools.comparisonPair(.init(values: ["revision": manifest.revision, "planId": plan.id.uuidString]), in: doc)
        let old = try XCTUnwrap(pair.0.assembledBodies.first)
        let new = try XCTUnwrap(pair.1.part.assembledBodies.first)
        XCTAssertEqual(old.scene.properties.maximum.x, 114, accuracy: 1e-6)
        XCTAssertEqual(new.scene.properties.maximum.x, 110, accuracy: 1e-6)
        XCTAssertEqual(doc.part.package.manifest, manifest)
        if let shot = ProcessInfo.processInfo.environment["MACCAD_SIZE_SHOT"] {
            let view = ConfigurationRepairReview(document: doc, plan: plan, size: size)
            try await captureSheet(view, size: NSSize(width: 850, height: 690), path: shot)
        }
        doc.cancelEditing()
        XCTAssertEqual(doc.part.package.manifest, manifest)
    }

    @MainActor private func captureSheet(_ view: some View, size: NSSize, path shot: String) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .seconds(5))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: shot))
    }
}
