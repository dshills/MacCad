import XCTest
import MacCadSketch
import MacCadPersistence
@testable import MacCadCore
@testable import MacCad

final class EngineeringProjectTests: XCTestCase {
    // MOD-120. Count a purchased multi-solid station once, including its hidden member.
    @MainActor func testSharedArrayInsertionPreservesStationsAndOrder() async throws {
        let service = geometry
        let (history, first, _) = try await makeStockHistory(size: .init(8, 4), thickness: 2, geometry: service)
        let copy = try await add(.bodyInstance(.init(translation: .init(10, 0, 0))), inputs: [.target(first.version)], to: history)
        let second = try bodyFor(copy.id, in: history)
        var buy = PartProcurement(code: "PAIR", source: .buy)
        buy.group = "pair"; buy.unitPrice = 12.50
        _ = try history.setProcurement(buy, for: [first.id, second.id])
        _ = try history.setBodyVisibility(false, for: [second.id])
        let top = try await first.topFace(at: 2, geometry: service)
        _ = try history.setFaceFinish(.brass, on: first.id, reference: top.key)
        var array = ComponentArray(bodies: [first.id, second.id], name: "Pair", columns: 3, rows: 1, columnMM: 30, rowMM: 0)
        let grid = try await history.prepareOpen(array.package(in: history.current))
        func verify(_ part: PartEvaluation) throws {
            let order = ProcurementList(part: part)
            XCTAssertTrue(order.complete)
            XCTAssertEqual(order.unassignedQuantity, 0)
            XCTAssertEqual(order.rows.first?.quantity, 3)
            XCTAssertEqual(order.pricedSubtotalUSD, 37.50)
            XCTAssertEqual(try ProjectDisplay(part, minimumSizeMM: 0).sharedOccurrences, 4)
            XCTAssertEqual(part.visibleAssembledBodies.map { $0.scene.properties.minimum.x.rounded() }.sorted(), [0, 30, 60])
        }
        try verify(grid)
        XCTAssertEqual(grid.package.manifest.bodies.filter { $0.faceFinishes[top.key] == .brass }.count, 3)
        array.bodies = [first.id]
        let partial = try await history.prepareOpen(array.package(in: history.current))
        XCTAssertEqual(ProcurementList(part: partial).unassignedQuantity, 2)
        let destination = makeHistory(geometry: service)
        try destination.commit(await destination.prepareNativeInsertion(grid, selection: .all))
        let reopened = try await roundTrip(destination)
        try verify(reopened)
        for body in reopened.visibleAssembledBodies {
            let record = try XCTUnwrap(reopened.package.manifest.bodies.first { $0.id == body.id })
            let topFace = try await body.topFace(at: 2, geometry: service)
            // A placed mesh publishes a world-space key and aliases the authored face.
            XCTAssertEqual(record.faceFinishes.count, 1)
            let coating = try XCTUnwrap(record.faceFinishes.first)
            XCTAssertEqual(body.scene.mesh.preferredFaceReference(coating.key), topFace.key)
            XCTAssertEqual(coating.value, .brass)
        }
        let families = Set(reopened.package.manifest.features.compactMap(\.instanceFamily))
        XCTAssertEqual(families.count, 1)
        XCTAssertTrue(families.isDisjoint(with: grid.package.manifest.features.compactMap(\.instanceFamily)))
    }

    @MainActor func testComponentArraySharesGeometryAndPersists() async throws {
        let dir = try temporaryFolder()
        let app = Application(documentRecoveryRoot: dir.appendingPathComponent("Recovery"))
        let root = try await app.mcpOpen(copyExample("01 First Plate", to: dir))
        defer { root.window?.close() }
        let doc = root.sceneDocument
        let id = try XCTUnwrap(doc.part.active.keys.first)
        var array = ComponentArray(bodies: [id], name: "Plate", columns: 3, rows: 2, columnMM: 83, rowMM: 55)
        let package = try array.package(in: doc.part)
        let result = try await doc.projectHistory.prepareOpen(package)
        XCTAssertEqual(result.active.count, 6)
        XCTAssertTrue(result.rebuildIssues.isEmpty)
        let cost = try ProjectDisplay(result, minimumSizeMM: 0)
        XCTAssertEqual(cost.definitions, 1)
        XCTAssertEqual(cost.sharedOccurrences, 5)
        XCTAssertEqual(try ProjectDisplay(result, minimumSizeMM: 0, every: 2).retained.count, 4)
        XCTAssertThrowsError(try ProjectDisplay(result, minimumSizeMM: 0, every: 0))
        let x = result.assembledBodies.map { $0.scene.properties.minimum.x }
        XCTAssertEqual(x.max()! - x.min()!, 166, accuracy: 1e-6)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(package.manifest)), package.manifest)
        array.rows = 10_000
        XCTAssertThrowsError(try array.package(in: doc.part))
        array.rows = 1
        array.centerMM = SIMD3(-120,0,0)
        let ring = try array.package(in: doc.part)
        XCTAssertEqual(ring.manifest.components[1].placement!.translation.x, -180, accuracy: 1e-6)
    }

    @MainActor func testLightweightSourcesValidateOnDemandAndRecover() async throws {
        let dir = try temporaryFolder()
        let app = Application(documentRecoveryRoot: dir.appendingPathComponent("Recovery"))
        let archive = dir.appendingPathComponent("Linked.maccadproject")
        let parent = try await app.mcpOpen(copyExample("234 Kraz Adapter", to: dir))
        let source = try await app.mcpOpen(copyExample("233 Chertan Fixture Plate", to: dir))
        let graph = try EngineeringProject.graph(parent.sceneDocument, in: app)
        let index = try await ProjectArchive.write(graph, to: archive, branch: "test", in: app)
        parent.window?.close()
        source.window?.close()
        let file = archive.appendingPathComponent(index.members[0].filename)
        let moved = dir.appendingPathComponent("Detached.maccad")
        try FileManager.default.moveItem(at: file, to: moved)
        let (_, root) = try await ProjectArchive.open(archive, in: app, lightweight: true)
        defer { for w in app.mcpWindows { w.window?.close() } }
        let doc = root.sceneDocument
        XCTAssertEqual(app.mcpWindows.count, 1)
        let display = try ProjectDisplay(doc.part, minimumSizeMM: 0)
        XCTAssertGreaterThan(display.triangles, 0)
        XCTAssertEqual(display.triangles, display.retainedTriangles)
        let original = PartsList.build(from: doc.part)
        try display.simplify(doc)
        XCTAssertEqual(PartsList.build(from: doc.part), original)
        doc.exitBodyIsolation()
        let session = try XCTUnwrap(app.engineeringProject.archives[doc.projectHistory.sessionId])
        do {
            _ = try await session.load([graph[0].id], in: app)
            XCTFail("Missing source accepted")
        } catch { XCTAssertEqual(session.missing(in: app).map(\.designID), [graph[0].id]) }
        try FileManager.default.moveItem(at: moved, to: file)
        _ = try await session.load([graph[0].id], in: app)
        XCTAssertTrue(session.missing(in: app).isEmpty)
        XCTAssertEqual(try EngineeringProject.graph(doc, in: app).map(\.id), graph.map(\.id))
    }

    @MainActor func testProjectSearchGridLimitsAndIdentity() throws {
        let values = try (1...8).map { try ParameterFormula("\($0) mm", unit: .mm) }
        let first = MacCadMCP.ProjectAxis(designID: CADID(), parameter: "bore", formulas: values)
        let second = MacCadMCP.ProjectAxis(designID: CADID(), parameter: "bore", formulas: values)
        let shared = MacCadMCP.ProjectAxis(designID: nil, parameter: "bore", formulas: values)
        let third = MacCadMCP.ProjectAxis(designID: nil, parameter: "length", formulas: values)
        let grid = try MacCadMCP.expandGrid([first, second])
        XCTAssertEqual(grid.count, 64)
        XCTAssertEqual(grid[7].changes.map { $0.formula?.text }, ["1 mm", "8 mm"])
        XCTAssertThrowsError(try MacCadMCP.expandGrid([first, shared]))
        XCTAssertThrowsError(try MacCadMCP.expandGrid([first, second, third]))
    }

    @MainActor func testWorkbenchReadsValuesInTheParameterUnit() throws {
        let inch = DocumentParameter(name: "width", kind: .length, formula: try .init("2", unit: .inch))
        XCTAssertEqual(try ProjectWorkbench.formula(" 3 ", for: "width", in: [inch]), try ParameterFormula("3", unit: .inch))
    }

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
        let search = try await service.regress(graph, in: app, change: change, minimumMM: nil)
        XCTAssertFalse(search.targetPassed)
        XCTAssertTrue(search.trials[0].passed)
        XCTAssertFalse(search.trials[1].passed)
        let repaired = try XCTUnwrap(search.selected)
        let alternative = try await service.preview(graph, in: app, changes: [repaired])
        XCTAssertTrue(alternative.ready)
        XCTAssertEqual(alternative.updates.count, 2)
        XCTAssertEqual(try doc.part.package.manifest.parameterValues()["front_pitch"]?.value, 78)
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
