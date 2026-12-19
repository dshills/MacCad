import XCTest
import MacCadSketch
import MacCadPersistence
@testable import MacCadCore
@testable import MacCad

final class EngineeringProjectTests: XCTestCase {
    @MainActor func testAllHistoriesValidateBeforeFirstCommit() async throws {
        let a = makeHistory(), b = makeHistory()
        func set(_ history: PartHistory, _ text: String) async throws -> PartHistory.Candidate {
            var package = history.current.package
            package.manifest.setParameters([.init(name: "pitch", kind: .length, formula: try .init(text, unit: .mm))])
            return try await history.prepareParameterEdit(package)
        }
        let ca = try await set(a, "2 mm"), cb = try await set(b, "2 mm")
        let target = try a.projectResult(ca)
        XCTAssertEqual(target.package.manifest.revision, a.current.package.manifest.revision + 1)
        XCTAssertThrowsError(try PartHistory.commitProject([(a, ca),(a, ca)]))
        try b.commit(cb)
        XCTAssertThrowsError(try PartHistory.commitProject([(a, ca),(b, cb)]))
        XCTAssertFalse(a.canUndo)
        let fresh = try await set(b,"3 mm")
        try PartHistory.commitProject([(a, ca),(b, fresh)])
        XCTAssertEqual(a.current.package.manifest, target.package.manifest)
        XCTAssertEqual(try b.current.package.manifest.parameterValues()["pitch"]?.value, 3)
        XCTAssertThrowsError(try PartHistory.commitProject([(a,ca)]))
    }

    @MainActor func testProjectFollowsLockedDimensionsAndRejectsStaleSourcePreview() async throws {
        let dir = try temporaryFolder()
        let app = Application(documentRecoveryRoot: dir.appendingPathComponent("Recovery"))
        let adapter = try await app.mcpOpen(copyExample("234 Kraz Adapter", to: dir))
        defer { adapter.window?.close() }
        let doc = adapter.sceneDocument
        XCTAssertThrowsError(try EngineeringProject.graph(doc, in: app))
        let source = try await app.mcpOpen(copyExample("233 Chertan Fixture Plate", to: dir))
        defer { source.window?.close() }
        let service = app.engineeringProject
        let graph = try EngineeringProject.graph(doc, in: app)
        XCTAssertEqual(graph.count, 2)
        var change = EngineeringProject.Edit(designID: graph[0].id, parameter: "pitch_diameter_1",
                                              formula: try .init("76 mm", unit: .mm))
        let invalid = try await service.preview(graph, in: app, changes: [change])
        XCTAssertFalse(invalid.ready)
        XCTAssertEqual(invalid.issues.count, 2)
        service.stage(invalid)
        XCTAssertThrowsError(try service.apply(invalid.id, root: doc, in: app))
        change.formula = try .init("77.8 mm", unit: .mm)
        let plan = try await service.preview(graph, in: app, changes: [change])
        XCTAssertTrue(plan.ready, plan.issues.description)
        XCTAssertEqual(plan.updates.count, 2)
        XCTAssertEqual(try doc.part.package.manifest.parameterValues()["front_pitch"]?.value, 78)
        if let shot = ProcessInfo.processInfo.environment["MACCAD_PROJECT_SHOT"] {
            let panel = ProjectWorkbench(document: doc, client: MacCadMCP(application: app)) {}
            try await captureHiddenPanel(panel, size: CGSize(width: 970, height: 660), toPath: shot)
        }
        service.stage(plan)
        _ = try service.apply(plan.id, root: doc, in: app)
        XCTAssertEqual(try doc.part.package.manifest.parameterValues()["front_pitch"]?.value, 77.8)
        XCTAssertEqual(doc.part.package.manifest.dimensionLinks.first?.sourceRevision,
                       source.sceneDocument.part.package.manifest.revision)
        service.stage(plan)
        XCTAssertThrowsError(try service.apply(plan.id, root: doc, in: app))
    }
}
