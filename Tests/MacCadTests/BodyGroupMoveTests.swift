import AppKit
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore

final class BodyGroupMoveTests: XCTestCase {
    @MainActor func testSharedPivotNativePreviewApplyUndoAndReopen() async throws {
        let history = makeHistory()
        let (first, firstExtrusion) = try await makeStock(in: history, size: .init(20, 10), origin: .init(10, 20), thickness: 4)
        let (_, secondExtrusion) = try await makeStock(in: history, size: .init(10, 5), origin: .init(40, 20), thickness: 6)
        let second = try bodyFor(secondExtrusion.id, in: history)
        let (_, thirdExtrusion) = try await makeStock(in: history, size: .init(6, 6), origin: .init(-20, -20), thickness: 2)
        let third = try bodyFor(thirdExtrusion.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let base = document.part.package.manifest
        let move = try BodyGroupMovePanel.readTransform(
            translation: [Dimensions.format(7, unit: .cm), "−3 mm", "2 mm"], rotation: ["0", "0", "90"],
            pivot: ["1", "2", "0"], unit: .cm)
        let targets = [first.version, second.version]

        XCTAssertTrue(document.canBeginBodyGroupMove)
        document.selectBody(second.id)
        XCTAssertEqual(BodyGroupMovePanel.Request(document: document).suggested, [second.id])
        // MOD-64. Isolation changes selection eligibility without advancing the revision.
        document.isolateBodies([first.id, second.id])
        let request = BodyGroupMovePanel.Request(document: document)
        XCTAssertEqual(request.choices.filter { $0.issue == nil }.map(\.version), targets)
        XCTAssertNil(document.previewBodyGroupMove([first.version, third.version], transform: move, revision: base.revision))
        XCTAssertNil(document.previewBodyGroupMove([first.version, BodyVersion(second.id, CADID())],
                                                   transform: move, revision: base.revision))
        XCTAssertFalse(document.isPreparingBodyGroupMove)
        document.exitBodyIsolation()
        document.commandSearch = true
        XCTAssertEqual(CommandSearch.Command.search("Move Bodies", in: document).defaultCommand, .moveBodies)
        CommandSearch.Command.moveBodies.run(in: document)
        XCTAssertFalse(document.commandSearch); XCTAssertTrue(document.takeBodyGroupMoveRequest())
        XCTAssertFalse(document.takeBodyGroupMoveRequest())

        let preview = try XCTUnwrap(document.previewBodyGroupMove(targets, transform: move, revision: base.revision))
        await preview.value
        let candidate = try XCTUnwrap(document.confirmation, document.error ?? "")
        XCTAssertEqual(candidate.bodyGroupMoveCount, 2); XCTAssertEqual(document.part.package.manifest, base)
        func checkPose(_ part: PartEvaluation, firstThickness: Double = 4) throws {
            try assertBody(first.id, in: part, volume: 200 * firstThickness, min: SIMD3(7, 17, 2), max: SIMD3(17, 37, 2 + firstThickness))
            try assertBody(second.id, in: part, volume: 300, min: SIMD3(12, 47, 2), max: SIMD3(17, 57, 8))
            try assertBody(third.id, in: part, volume: 72, min: SIMD3(-20, -20, 0), max: SIMD3(-14, -14, 2))
            XCTAssertEqual(part.active[third.id], third.version)
        }
        try checkPose(document.displayPart)
        let placedA = try XCTUnwrap(candidate.result.active[first.id].flatMap(candidate.result.assembledBody))
        let placedB = try XCTUnwrap(candidate.result.active[second.id].flatMap(candidate.result.assembledBody))
        let clearance = try await geometry.clearance(between: placedA.scene.solid, and: placedB.scene.solid)
        XCTAssertEqual(clearance.distance, 10, accuracy: 1e-6)
        XCTAssertEqual(clearance.overlapVolume, 0, accuracy: 1e-6)
        try await captureReviewIfRequested(document)
        document.setReviewView(.current)
        XCTAssertEqual(document.displayPart.active[first.id], first.version)
        document.cancelCommand()
        XCTAssertNil(document.confirmation); XCTAssertEqual(document.part.package.manifest, base)
        XCTAssertFalse(document.canUndo)

        let retry = try XCTUnwrap(document.previewBodyGroupMove(targets, transform: move, revision: base.revision))
        await retry.value
        XCTAssertNotNil(document.confirmation, document.error ?? "")
        let url = try temporaryFolder().appendingPathComponent("Shared pose.maccad")
        await document.saveAndAssert(to: url, asCopy: true)
        XCTAssertNotEqual(document.part.package.manifest.documentId, base.documentId)
        XCTAssertEqual(document.confirmation?.bodyGroupMoveCount, 2)
        let copyBeforeApply = try await openDocument(at: url)
        defer { copyBeforeApply.cancelOperations() }
        XCTAssertEqual(copyBeforeApply.part.active[first.id], first.version)
        XCTAssertEqual(copyBeforeApply.part.active[second.id], second.version)
        document.keepChange()
        let movedVersions = document.part.active
        XCTAssertEqual(document.part.package.manifest.revision, base.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.count, base.features.count + 2)
        try checkPose(document.part)
        document.undo()
        XCTAssertEqual(document.part.active[first.id], first.version)
        XCTAssertEqual(document.part.active[second.id], second.version); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.active, movedVersions)
        try checkPose(document.part)

        await document.saveAndAssert(to: url)
        let reopened = try await openDocument(at: url)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active, movedVersions)
        try checkPose(reopened.part)
        await reopened.editFeatureAndApply(firstExtrusion.id) { $0.amount = "7 mm" }
        try checkPose(reopened.part, firstThickness: 7)
    }

    @MainActor func testFailedBatchLeavesBothBodiesAndUndoHistoryUntouched() async throws {
        let history = makeHistory()
        let (first, _) = try await makeStock(in: history, size: .init(10, 10), thickness: 4)
        let (_, lastExtrusion) = try await makeStock(in: history, size: .init(10, 10), origin: .init(99_980, 0), thickness: 6)
        let last = try bodyFor(lastExtrusion.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let base = document.part.package.manifest
        let request = try XCTUnwrap(document.previewBodyGroupMove([first.version, last.version],
            transform: .init(translation: SIMD3(20, 0, 0)), revision: base.revision))
        await request.value
        XCTAssertNotNil(document.error); XCTAssertNil(document.confirmation)
        XCTAssertFalse(document.isPreparingBodyGroupMove); XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest, base)
        XCTAssertEqual(Set(document.part.active.values), [first.version, last.version])
    }

    @MainActor func testRejectsStaleTargetsAndAssemblyEndpoints() async throws {
        let history = makeHistory()
        let (first, _) = try await makeStock(in: history, size: .init(10, 10), thickness: 4, direction: .reverse)
        let (_, extrusion) = try await makeStock(in: history, size: .init(10, 10), origin: .init(40, 0), thickness: 4)
        let second = try bodyFor(extrusion.id, in: history), transform = RigidTransform(translation: SIMD3(8, 0, 0))
        do {
            _ = try await history.prepareBodyGroupMove([BodyVersion(first.id, CADID()), second.version], transform: transform)
            XCTFail("A stale body version must fail the whole preview.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("current version")) }
        let firstFace = try await first.topFace(at: 0, geometry: geometry)
        let secondFace = try await second.topFace(at: 4, geometry: geometry)
        let joint = try AssemblyJoint(name: "Fixed fixture", kind: .fixed,
                                      parent: .init(bodyID: first.id, faceKey: firstFace.key),
                                      child: .init(bodyID: second.id, faceKey: secondFace.key))
        try history.commit(await history.prepareAssemblyJoints([joint]))
        XCTAssertEqual(history.current.bodyGroupMoveRestrictedIDs, [first.id, second.id])
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let issue = "This body participates in an assembly placement."
        XCTAssertEqual(BodyGroupMovePanel.Request(document: document).choices.map(\.issue), [issue, issue])
        do {
            _ = try await history.prepareBodyGroupMove([first.version, second.version], transform: transform)
            XCTFail("Moving a placement endpoint directly must fail.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("assembly placement")) }
    }

    @MainActor private func captureReviewIfRequested(_ document: SceneDocument) async throws {
        guard let output = ProcessInfo.processInfo.environment["MACCAD_BODY_MOVE_SCREENSHOT"] else { return }
        let window = MacCadWindow(contentRect: NSRect(x: 80, y: 100, width: 1_080, height: 650),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.sceneDocument = document
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in }, openShopDrawing: {},
            openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {}, chooseImageExport: { _ in },
            completeSaveOrExport: { _, _ in }, openReusablePart: {}, openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false },
            chooseConfigurationSTLArchive: { _ in }, chooseConfigurationFabricationPackage: { _ in }))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        try await captureLiveViewportHost(host, document: document).write(to: URL(fileURLWithPath: output))
    }

    private func assertBody(_ id: CADID, in evaluation: PartEvaluation, volume: Double,
                            min: SIMD3<Double>, max: SIMD3<Double>,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let version = try XCTUnwrap(evaluation.active[id], file: file, line: line)
        let properties = try XCTUnwrap(evaluation.assembledBody(version), file: file, line: line).scene.properties
        XCTAssertEqual(properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(properties.volume, volume, accuracy: 1e-6, file: file, line: line)
        for axis in 0..<3 {
            XCTAssertEqual(properties.minimum[axis], min[axis], accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(properties.maximum[axis], max[axis], accuracy: 1e-6, file: file, line: line)
        }
    }
}
