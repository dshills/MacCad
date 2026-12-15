import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ModelingPlanTests: XCTestCase {
    @MainActor func testPatternedBooleanToolsAndSplitSidesShareOneReviewAndUndo() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(24, 12), origin: .zero, thickness: 8)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_create_sketch", "as": "circle",
             "arguments": ["shape": "circle", "plane": "XY", "origin": [4, 6], "radius": 2]],
            ["command": "maccad_extrude", "as": "tool", "arguments": ["sketch": "$circle", "distance": 10]],
            ["command": "maccad_body_pattern", "as": "copies", "arguments": [
                "target": "$tool.bodyID", "plane": "XY",
                "pattern": ["type": "rectangular", "columns": 3, "rows": 1, "columnSpacing": 8]]],
            ["command": "maccad_boolean", "as": "drilled", "arguments": [
                "target": stock.id.description, "operation": "cut",
                "tools": ["$tool.bodyID", "$copies.copyBodyIDs.0", "$copies.copyBodyIDs.1"]]],
            ["command": "maccad_split_body", "as": "halves", "arguments": [
                "target": "$drilled.bodyID", "featureID": "$drilled.featureID", "plane": "YZ", "offset": 8]],
            ["command": "maccad_set_body", "arguments": ["body": "$halves.positiveBodyID", "name": "Two holes"]]
        ]
        let server = MacCadMCP(application: Application())
        func guardedPlan(maximum: Double) throws -> MacCadModelingPlan {
            let check: MacCadMCP.Object = ["command": "maccad_check_design", "arguments": [
                "bodyIDs": ["$halves.positiveBodyID"],
                "constraints": [["metric": "volumeMM3", "minimum": 1300, "maximum": maximum] as MacCadMCP.Object]
            ]]
            return try MacCadModelingPlan(label: "Drill and split", objects: steps + [check])
        }
        // The two-hole half is about 1,335 mm³. A failed final check must
        // invalidate the entire private plan, even the earlier metadata edit.
        try server.beginPlan(guardedPlan(maximum: 1320), in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let failed = try XCTUnwrap(document.modelingPlan)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertTrue(failed.issue?.contains("volumeMM3") == true, failed.issue ?? "")
        XCTAssertEqual(failed.completedSteps, steps.count)
        XCTAssertThrowsError(try document.applyModelingPlan(id: failed.id))
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)

        try server.beginPlan(guardedPlan(maximum: 1350), in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.proposed)
        let halves = document.visibleGeometry
        XCTAssertEqual(halves.count, 2)
        let one = try XCTUnwrap(halves.first { $0.id == stock.id })
        let two = try XCTUnwrap(halves.first { $0.id != stock.id })
        let unitVolume = (8 * 12 - 4 * Double.pi) * 8
        XCTAssertEqual(one.scene.properties.volume, unitVolume, accuracy: 1e-6)
        XCTAssertEqual(two.scene.properties.volume, 2 * unitVolume, accuracy: 1e-6)
        document.keepChange()
        XCTAssertEqual(document.part.active[two.id], two.version)
        XCTAssertEqual(document.part.package.manifest.bodies.first { $0.id == two.id }?.name, "Two holes")
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
        document.redo()
        XCTAssertEqual(document.part.active, [one.id: one.version, two.id: two.version])
        await assertDiscardRecovery(document)
    }

    @MainActor func testTypedSketchAndEdgeFinishesShareTheNativePlanReview() async throws {
        let (history, roundStock, _) = try await makeStockHistory(size: Point2(20, 12), origin: Point2(0, 20), thickness: 8)
        let bevelProfile = try await add(Feature.rectSketch(Point2(0, -20), Point2(20, -8), on: .xy), to: history)
        let bevelExtrusion = try await add(Feature.extrude(bevelProfile.id, distance: 8), to: history)
        let bevelStock = try bodyFor(bevelExtrusion.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest

        func topEdge(_ body: EvaluatedBody, y: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                return edge.isStraight && !points.isEmpty && points.allSatisfy { abs($0.y - y) < 1e-7 && abs($0.z - 8) < 1e-7 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }

        let plan = try MacCadModelingPlan(label: "Compare Curved Profiles and Edge Finishes", objects: [
            ["command": "maccad_create_sketch_geometry", "as": "outline",
             "arguments": ["plane": "XY", "name": "Curved Profile", "entities": [
                ["id": "curve", "type": "spline", "start": [0, 0], "control1": [10, 20],
                 "control2": [20, 20], "end": [30, 0]],
                ["id": "base", "type": "line", "start": [30, 0], "end": [0, 0]]
             ]]],
            ["command": "maccad_extrude", "arguments": ["sketch": "$outline", "distance": 8]],
            ["command": "maccad_fillet",
             "arguments": ["target": roundStock.id.description, "edges": [try topEdge(roundStock, y: 20)], "radius": 3]],
            ["command": "maccad_chamfer",
             "arguments": ["target": bevelStock.id.description, "edges": [try topEdge(bevelStock, y: -20)],
                           "distance": 3, "otherDistance": 2,
                           "face": ["body": bevelStock.id.description, "cap": "end"]]]
        ])
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.current)
        XCTAssertEqual(document.visibleGeometry.count, 2)
        document.setReviewView(.proposed)
        let geometry = document.visibleGeometry
        XCTAssertEqual(geometry.count, 3)
        let rounded = try XCTUnwrap(geometry.first { $0.id == roundStock.id })
        let beveled = try XCTUnwrap(geometry.first { $0.id == bevelStock.id })
        let curved = try XCTUnwrap(geometry.first { $0.id != roundStock.id && $0.id != bevelStock.id })
        XCTAssertEqual(rounded.scene.properties.volume, 1920 - 180 * (1 - .pi / 4), accuracy: 1e-6)
        XCTAssertEqual(beveled.scene.properties.volume, 1860, accuracy: 1e-6)
        let bevelMesh = beveled.scene.mesh
        let corners = bevelMesh.corners.map(bevelMesh.worldPoint)
        for x in [0.0, 20] {
            XCTAssertTrue(corners.contains { simd_distance($0, SIMD3(x, -17, 8)) < 1e-8 })
            XCTAssertTrue(corners.contains { simd_distance($0, SIMD3(x, -20, 6)) < 1e-8 })
        }
        XCTAssertEqual(curved.scene.properties.volume, 2400, accuracy: 1e-6)
        try await captureEdgeFinishesIfRequested([rounded, curved, beveled])

        document.keepChange()
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.redo()
        XCTAssertEqual(document.part.active, Dictionary(uniqueKeysWithValues: geometry.map { ($0.id, $0.version) }))
        await assertDiscardRecovery(document)
    }

    @MainActor private func captureEdgeFinishesIfRequested(_ bodies: [EvaluatedBody]) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_MCP_EDGE_FINISH_SCREENSHOT"] else { return }
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh), colors: [SIMD3(0.3, 0.62, 0.82), SIMD3(0.57, 0.72, 0.52), SIMD3(0.87, 0.59, 0.33)])
        var camera = Camera()
        camera.angles = Camera.angles(facing: SIMD3(1.25, -1.75, 2.1))
        camera.fit(minimum: SIMD3(0, -20, 0), maximum: SIMD3(30, 32, 8))
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 720, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor func testStagedTopologyDiscoversAndChamfersANewBodyInOneUndo() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let endFace: MCPServer.Object = ["body": "$block.bodyID", "featureID": "$block.featureID", "cap": "end"]
        var steps: [MCPServer.Object] = [
            ["command": "maccad_create_sketch", "as": "outline",
             "arguments": ["plane": "XY", "shape": "rectangle", "width": 20, "height": 12]],
            ["command": "maccad_extrude", "as": "block", "arguments": ["sketch": "$outline", "distance": 8]],
            ["command": "maccad_get_topology", "as": "frontEdge",
             "arguments": ["body": "$block.bodyID", "featureID": "$block.featureID", "kind": "edge", "space": "authored",
                           "filter": ["curve": "line", "nearPointMM": [10, 0, 8], "withinMM": 0.000_01], "expectedCount": 1]],
            ["command": "maccad_get_topology", "as": "top",
             "arguments": ["body": "$block.bodyID", "kind": "face",
                           "filter": ["surface": "plane", "extrusionCap": "end"], "expectedCount": 1]],
            ["command": "maccad_get_planar_face", "as": "capFrame", "arguments": endFace]
        ]
        // Read-only steps after the extrusion must not spend the modeling edit allowance.
        steps += Array(repeating: ["command": "maccad_get_planar_face", "arguments": endFace],
                       count: MacCadModelingPlan.maximumModeledEdits)
        steps.append(["command": "maccad_chamfer", "arguments": ["target": "$block.bodyID", "featureID": "$block.featureID",
                      "edges": "$frontEdge.references", "face": "$top.items.0.selector", "distance": 3, "otherDistance": 1]])

        let plan = try MacCadModelingPlan(label: "Discover and chamfer a new block", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: 0)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let review = try XCTUnwrap(document.modelingPlan)
        XCTAssertEqual(review.phase, .ready, review.issue ?? "")
        XCTAssertEqual(review.completedSteps, steps.count)
        let results = review.results
        XCTAssertEqual(results.count, steps.count)
        let stockID = try XCTUnwrap(results.dropFirst().first?["bodyID"] as? String)
        let face = try XCTUnwrap(results.first { $0["as"] as? String == "capFrame" })
        XCTAssertEqual(face["normal"] as? [Double], [0, 0, 1])
        let centroid = try XCTUnwrap(face["centroidMM"] as? [Double])
        XCTAssertEqual(centroid.count, 3)
        for (coordinate, expected) in zip(centroid, [10.0, 6.0, 8.0]) {
            XCTAssertEqual(coordinate, expected, accuracy: 1e-8)
        }
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.dirty)
        document.setReviewView(.current)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.setReviewView(.proposed)
        XCTAssertEqual(document.visibleGeometry.count, 1)
        let beveled = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(beveled.id.description, stockID)
        XCTAssertEqual(beveled.scene.properties.volume, 1_890, accuracy: 1e-7)
        let mesh = beveled.scene.mesh
        let corners = mesh.corners.map(mesh.worldPoint)
        for x in [0.0, 20] {
            XCTAssertTrue(corners.contains { simd_distance($0, SIMD3(x, 3, 8)) < 1e-8 })
            XCTAssertTrue(corners.contains { simd_distance($0, SIMD3(x, 0, 7)) < 1e-8 })
        }
        try await captureBodyIfRequested(beveled, environmentKey: "MACCAD_MCP_TOPOLOGY_SCREENSHOT")

        document.keepChange()
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        XCTAssertEqual(document.part.package.manifest.features.count, 3)
        XCTAssertEqual(document.part.active, [beveled.id: beveled.version])
        document.undo()
        XCTAssertTrue(document.part.active.isEmpty)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.active, [beveled.id: beveled.version])
        let discardedRecovery = await document.discardRecovery()
        XCTAssertTrue(discardedRecovery)
    }

    @MainActor func testSavedSketchDimensionEditRebuildsTheSameSolidInOneUndo() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: .zero, width: 46, height: 26, radius: 4)
        let bore = try draft.positionedCircle(center: Point2(13, 13), radius: 3)
        try draft.positionedCircle(center: Point2(33, 13), radius: 4)
        let dimension = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(bore, .entity)] })
        try await setParameters([
            .init(name: "pilot_radius", kind: .length, formula: try ParameterFormula("3 mm", unit: .mm)),
            .init(name: "bore_radius", kind: .length, formula: try ParameterFormula("7.5 mm", unit: .mm))
        ], in: history)
        let outline = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                    name: "Bearing Plate Outline", expressions: [
                                        .init(field: .sketchDimension(.scalar(dimension.id)),
                                              formula: try ParameterFormula("pilot_radius", unit: .mm))
                                    ], to: history)
        let extrusion = try await add(Feature.extrude(outline.id, distance: 6), to: history)
        let saved = try await roundTrip(history, named: "Bearing Plate.maccad")
        let document = try await openDocument(copyOf: saved.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let stock = try document.firstBody()
        let plateArea = 46.0 * 26 - (4 - .pi) * 16
        func expectedVolume(_ radius: Double) -> Double { (plateArea - .pi * (radius * radius + 16)) * 6 }

        let plan = try MacCadModelingPlan(label: "Enlarge the bearing bore", objects: [
            ["command": "maccad_edit_sketch_geometry", "arguments": ["sketch": outline.id.description, "edits": [
                ["type": "setDimension", "constraint": dimension.id.description, "field": "scalar", "formula": "bore_radius"]
            ]]]
        ])
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.current)
        let current = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(current.version, stock.version)
        XCTAssertEqual(current.scene.properties.volume, expectedVolume(3), accuracy: 1e-6)
        document.setReviewView(.proposed)
        let proposed = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(proposed.version, stock.version)
        XCTAssertEqual(proposed.scene.properties.volume, expectedVolume(7.5), accuracy: 1e-6)
        try await captureBodyIfRequested(proposed, environmentKey: "MACCAD_MCP_SKETCH_EDIT_SCREENSHOT")

        document.keepChange()
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        let manifest = document.part.package.manifest
        XCTAssertEqual(manifest.revision, baseline.revision + 1)
        XCTAssertEqual(manifest.features.map(\.id), [outline.id, extrusion.id])
        let edited = try XCTUnwrap(manifest.features.first)
        guard case .sketch(let sketch) = edited.parameters else { return XCTFail("The edited outline must still be a sketch.") }
        XCTAssertEqual(sketch.draft.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(sketch.draft.constraints.map(\.id), draft.constraints.map(\.id))
        XCTAssertEqual(edited.expressions.first?.formula.text, "bore_radius")
        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, expectedVolume(3), accuracy: 1e-6)
        document.redo()
        XCTAssertEqual(try document.firstBody().version, stock.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, expectedVolume(7.5), accuracy: 1e-6)
        let discardedRecovery = await document.discardRecovery()
        XCTAssertTrue(discardedRecovery)
    }

    @MainActor private func captureBodyIfRequested(_ body: EvaluatedBody, environmentKey: String) async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else { return }
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([body.scene.mesh], colors: [SIMD3(0.87, 0.59, 0.33)])
        var camera = Camera()
        camera.angles = Camera.angles(facing: SIMD3(0.75, -1.75, 1.35))
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 720, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor func testNativeReviewComparesAndAppliesAllStepsInOneUndo() async throws {
        let document = try makeDocument()
        let plan = try platePlan()
        let sketch = try Feature.rectSketch(.zero, Point2(30, 20), on: .xy, dimensioned: true)
        let extrusion = Feature.extrude(sketch.id, distance: 4)
        try document.beginModelingPlan(plan, revision: 0) { history, progress in
            try await self.accept(sketch, in: history)
            progress(1)
            try await self.accept(extrusion, in: history)
            progress(2)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .ready }
        XCTAssertEqual(document.modelingPlan?.completedSteps, 2)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.dirty)
        XCTAssertTrue(document.showsUncommittedGeometry)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 2_400, accuracy: 1e-7)
        document.setReviewView(.current)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.setReviewView(.proposed)
        XCTAssertEqual(document.visibleGeometry.count, 1)
        document.keepChange()
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        await assertDiscardRecovery(document)
    }

    @MainActor func testCancelWhilePreparingDiscardsAnAlreadyAcceptedPrivateStep() async throws {
        let document = try makeDocument()
        var workerCanceled = false
        try document.beginModelingPlan(platePlan(), revision: 0) { history, progress in
            try await self.accept(Feature.rectSketch(.zero, Point2(30, 20), on: .xy), in: history)
            progress(1)
            do { try await Task.sleep(for: .seconds(30)) }
            catch is CancellationError { workerCanceled = true; throw CancellationError() }
            return []
        }
        try await waitUntil { document.modelingPlan?.completedSteps == 1 }
        document.cancelCommand()
        try await waitUntil { workerCanceled }
        XCTAssertEqual(document.modelingPlan?.phase, .canceled)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertNil(document.confirmation)
        XCTAssertTrue(document.canStartFeature)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testSelectionChangeInvalidatesAReadyPlanAndItsApplyToken() async throws {
        let source = makeHistory()
        let (_, extrusion) = try await makeStock(in: source, thickness: 5)
        let sketch = try XCTUnwrap(source.current.package.manifest.features.first)
        let document = try await openDocument(copyOf: source.current.package)
        let revision = document.part.package.manifest.revision
        try document.beginModelingPlan(platePlan(), revision: revision) { history, _ in
            try await self.accept(Feature.rectSketch(.zero, Point2(10, 20), on: .xy), in: history)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .ready }
        let planID = try XCTUnwrap(document.modelingPlan?.id)
        document.selectFeature(sketch.id)
        XCTAssertEqual(document.selectedFeature, sketch.id)
        XCTAssertEqual(document.modelingPlan?.phase, .invalidated)
        XCTAssertNil(document.confirmation)
        XCTAssertThrowsError(try document.applyModelingPlan(id: planID))
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        await assertDiscardRecovery(document)
    }

    @MainActor func testInvalidNativeStepCannotPublishPartOfThePlan() async throws {
        let document = try makeDocument()
        try document.beginModelingPlan(platePlan(), revision: 0) { history, progress in
            let sketch = try Feature.rectSketch(.zero, Point2(30, 20), on: .xy)
            try await self.accept(sketch, in: history)
            progress(1)
            try await self.accept(Feature.extrude(sketch.id, distance: 0), in: history)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .failed }
        XCTAssertEqual(document.modelingPlan?.completedSteps, 1)
        XCTAssertNotNil(document.modelingPlan?.issue)
        XCTAssertNil(document.confirmation)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testPlanarFacePocketMatchesInteractiveCutAndFollowsStockDepth() async throws {
        let (history, _, stockFeature) = try await makeStockHistory(size: Point2(40, 30), thickness: 12)
        let interactive = try await openDocument(copyOf: history.current.package)
        let stock = try interactive.firstBody()
        let top = try XCTUnwrap(interactive.part.shellOpenings(for: stock.version).end)
        interactive.select(.init(kind: .face, version: stock.version, key: top), additive: false,
                           generation: interactive.viewportGeneration)
        interactive.beginSketch(onFace: true)
        try await waitUntil { interactive.sketch != nil && !interactive.isWorking }
        let frame = try XCTUnwrap(interactive.sketch?.frame)
        let center = SIMD3<Double>(20, 15, 12) - frame.origin
        interactive.editSketch {
            try $0.positionedCircle(center: Point2(simd_dot(center, frame.xDirection), simd_dot(center, frame.yDirection)), radius: 3)
        }
        interactive.finishSketch()
        try await waitUntil { !interactive.editing }
        interactive.beginCommand(.cut)
        await interactive.applyCommand { $0.amount = "6"; $0.direction = .reverse }
        let expected = try interactive.firstBody().scene.properties.volume
        XCTAssertEqual(expected, 14_400 - 54 * .pi, accuracy: 1e-7)

        let document = try await openDocument(copyOf: history.current.package)
        let revision = document.part.package.manifest.revision
        let automation = MacCadMCP(application: Application())
        let objects: [MCPServer.Object] = [
            ["command": "maccad_create_face_sketch", "as": "outline",
             "arguments": ["shape": "circle", "radius": 3, "support": ["body": stock.id.description, "cap": "end"]]],
            ["command": "maccad_pocket", "as": "cut",
             "arguments": ["sketch": "$outline", "target": stock.id.description, "distance": 6]]
        ]
        let plan = try MacCadModelingPlan(label: "Pocket the stock", objects: objects)
        try automation.beginPlan(plan, in: document, revision: revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        let proposed = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(proposed.id, stock.id)
        XCTAssertEqual(proposed.scene.properties.volume, expected, accuracy: 1e-7)
        document.setReviewView(.current)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 14_400, accuracy: 1e-7)
        document.setReviewView(.proposed)
        document.keepChange()
        let faceSketch = try XCTUnwrap(document.part.package.manifest.features.dropFirst(2).first?.id)
        XCTAssertEqual(try XCTUnwrap(document.part.sketches[faceSketch]).frame.origin.z, 12, accuracy: 1e-7)

        let update = try MacCadModelingPlan(label: "Thicker stock", objects: [
            ["command": "maccad_set_extrusion_depth", "arguments": ["featureID": stockFeature.id.description, "distance": 14]]
        ])
        try automation.beginPlan(update, in: document, revision: document.part.package.manifest.revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        document.keepChange()
        XCTAssertEqual(try XCTUnwrap(document.part.sketches[faceSketch]).frame.origin.z, 14, accuracy: 1e-7)
        XCTAssertEqual(try document.firstBody().version, proposed.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 16_800 - 54 * .pi, accuracy: 1e-7)
        await assertDiscardRecovery(interactive)
        await assertDiscardRecovery(document)
    }

    @MainActor func testStartCapPocketCanCutThroughAndConvertToAnEditableBlindDepth() async throws {
        let (history, body, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 12)
        let document = try await openDocument(copyOf: history.current.package)
        let plan = try MacCadModelingPlan(label: "Start-cap through pocket", objects: [
            ["command": "maccad_create_face_sketch", "as": "opening",
             "arguments": ["shape": "rectangle", "width": 6, "height": 8, "support": ["body": body.id.description, "cap": "start"]]],
            ["command": "maccad_pocket", "as": "cut",
             "arguments": ["sketch": "$opening", "target": body.id.description, "throughAll": true]],
            ["command": "maccad_set_extrusion_depth", "arguments": ["featureID": "$cut.featureID", "distance": 3]]
        ])
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        let steps = try XCTUnwrap(document.modelingPlan?.results)
        let through = try XCTUnwrap((steps[1]["bodies"] as? [MCPServer.Object])?.first)
        XCTAssertEqual(try XCTUnwrap(through["volumeMM3"] as? Double), 14_400 - 48 * 12, accuracy: 1e-7)
        document.keepChange()
        let finished = try document.firstBody()
        XCTAssertEqual(finished.id, body.id)
        XCTAssertEqual(finished.version.featureId.description, steps[1]["featureID"] as? String)
        XCTAssertEqual(finished.scene.properties.volume, 14_400 - 48 * 3, accuracy: 1e-7)
        await assertDiscardRecovery(document)
    }

    private func platePlan() throws -> MacCadModelingPlan {
        try MacCadModelingPlan(label: "Build a plate", objects: [
            ["command": "maccad_create_sketch", "arguments": [:]],
            ["command": "maccad_extrude", "arguments": [:]]
        ])
    }

    @MainActor private func accept(_ feature: Feature, in history: PartHistory) async throws {
        let candidate = try await prepareEdit(history, editing: feature.id) { $0.manifest.features.append(feature) }
        try history.acceptModelingPlanStep(candidate)
    }
}
