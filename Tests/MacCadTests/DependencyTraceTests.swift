import MacCadSketch
import XCTest
@testable import MacCadCore

final class DependencyTraceTests: XCTestCase {
    @MainActor
    func testTracesNamedSketchAndRealBodyWithoutChangingTheEvaluatedPart() async throws {
        let history = makeHistory()
        try await setParameters([parameter("width", "40 mm"), parameter("wall", "width / 8")], in: history)
        var draft = SketchDraft()
        let dimensions = try draft.positionedRectangle(anchor: .zero, placement: .center, width: 40, height: 20)
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                   name: "Outline", expressions: [try expression(.sketchDimension(.scalar(dimensions.width)), "width")],
                                   to: history)
        let stock = try await add(.extrude(.init(distance: 5)), inputs: [.profile(sketch.id)],
                                  name: "Stock", expressions: [try expression(.amount, "wall")], to: history)
        let body = try bodyFor(stock.id, in: history)
        let before = history.current, manifest = before.package.manifest, undo = history.canUndo
        let graph = DependencyGraph(manifest)
        let width = graph.parameter(named: "width"), wall = graph.parameter(named: "wall")
        let entity = try XCTUnwrap(draft.entities.first?.id)

        XCTAssertEqual(graph.sketch(containing: entity), .feature(sketch.id))
        XCTAssertEqual(graph.node(.feature(sketch.id))?.kind, .sketch)
        XCTAssertEqual(graph.bodyWriter(for: body.id), .feature(stock.id))
        let inputs = graph.trace(from: .body(body.id), in: .inputs)
        XCTAssertEqual(inputs.entries.first?.node.id, .feature(stock.id))
        XCTAssertEqual(inputs.entries.first?.distance, 1)
        XCTAssertEqual(inputs.entries.first?.relationships, ["Latest body writer"])
        let tracedWidth = try XCTUnwrap(inputs.entries.first { $0.id == width })
        XCTAssertEqual(tracedWidth.distance, 3)
        XCTAssertEqual(Set(inputs.entries.map(\.id)), [.feature(stock.id), .feature(sketch.id), width, wall])
        XCTAssertFalse(inputs.returnsToRoot)
        let affected = graph.trace(from: width, in: .outputs)
        let outline = try XCTUnwrap(affected.entries.first { $0.id == .feature(sketch.id) })
        XCTAssertEqual(outline.relationships, ["Driving sketch dimension"])
        XCTAssertEqual(affected.entries.first { $0.id == .feature(stock.id) }?.distance, 2)
        XCTAssertEqual(affected.entries.first { $0.id == .body(body.id) }?.distance, 3)

        XCTAssertEqual(history.current.package.manifest, manifest)
        XCTAssertEqual(history.current.evaluationID, before.evaluationID)
        XCTAssertEqual(history.canUndo, undo)
        XCTAssertTrue(try bodyFor(stock.id, in: history).scene.solid === body.scene.solid)
        XCTAssertEqual(body.scene.properties.volume, 4_000, accuracy: 1e-7)
    }

    func testPreservesAuthoredVersionsAndReportsMissingSuppressedAndDownstreamOwners() throws {
        let body = CADID(), tool = CADID(), deleted = CADID(), lostOutput = CADID()
        let old = Feature(.extrude(.init(distance: 5)), inputs: [], name: "Stock",
                          outputs: [.init(body, .create, "stock")])
        let duplicate = Feature(.extrude(.init(distance: 5)), inputs: [], name: "Stock",
                                outputs: [.init(tool, .create, "tool")])
        let modifier = Feature(.fillet(1), inputs: [.target(BodyVersion(body, old.id)), .edge(BodyVersion(body, old.id), "edge/1")],
                               name: "Modifier", enabled: false, outputs: [.init(body, .update, "stock")])
        let early = Feature(.fillet(1), inputs: [.target(BodyVersion(body, modifier.id)),
                                               .edge(BodyVersion(body, deleted), "edge/1"),
                                               .edge(BodyVersion(lostOutput, old.id), "edge/2")], name: "Earlier feature")
        let combine = Feature(.boolean(.union), inputs: [.target(BodyVersion(body, old.id)), .tool(BodyVersion(tool, duplicate.id))],
                              name: "Combine", outputs: [.init(body, .update, "stock")])
        var manifest = PartManifest(occt: "7.9.0")
        manifest.features = [old, duplicate, early, modifier, combine]
        manifest.bodies = [BodyRecord(id: body, name: "Stock"), BodyRecord(id: tool, name: "Tool")]
        let graph = DependencyGraph(manifest)

        XCTAssertEqual(graph.bodyWriter(for: body), .feature(combine.id))
        XCTAssertNil(graph.bodyWriter(for: tool))
        XCTAssertEqual(graph.node(.body(tool))?.status, .consumed)
        XCTAssertEqual(graph.trace(from: .body(tool), in: .inputs).entries.first?.node.id, .feature(combine.id))
        let trace = graph.trace(from: .feature(early.id), in: .inputs)
        let authoredOwner = try XCTUnwrap(trace.entries.first { $0.id == .feature(modifier.id) })
        XCTAssertEqual(authoredOwner.node.status, .suppressed)
        XCTAssertEqual(authoredOwner.relationships, ["Target body · downstream owner"])
        XCTAssertEqual(trace.entries.first { $0.id == .feature(deleted) }?.node.status, .missing)
        XCTAssertEqual(trace.entries.first { $0.id == .bodyVersion(BodyVersion(lostOutput, old.id)) }?.node.status, .missing)
        XCTAssertEqual(trace.entries.first { $0.id == .feature(old.id) }?.distance, 2)
        XCTAssertFalse(trace.entries.contains { $0.id == .feature(duplicate.id) })
        XCTAssertFalse(trace.entries.contains { $0.id == .feature(combine.id) })
        let grouped = try XCTUnwrap(graph.trace(from: .feature(modifier.id), in: .inputs).entries.first)
        XCTAssertEqual(grouped.id, .feature(old.id))
        XCTAssertEqual(grouped.relationships, ["Edge reference", "Target body"])
    }

    @MainActor
    func testDormantSplitOutputRetainsItsWriterAndLacksAPublishedSolid() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let split = try await add(.bodySplit(.init(offset: 25, result: .keepNegative)),
                                  inputs: [.target(stock.version), .datum(.yz)], to: history)
        let result = history.current
        let record = try XCTUnwrap(result.package.manifest.features.first { $0.id == split.id })
        let reserved = try XCTUnwrap(record.outputs.first { $0.disposition == .create })
        XCTAssertNil(result.active[reserved.bodyId])
        let graph = DependencyGraph(result)
        XCTAssertEqual(graph.bodyWriter(for: reserved.bodyId), .feature(split.id))
        XCTAssertEqual(graph.node(.body(reserved.bodyId))?.status, .missing)
        XCTAssertEqual(graph.trace(from: .body(reserved.bodyId), in: .inputs).entries.first?.id, .feature(split.id))
        XCTAssertEqual(graph.node(.body(stock.id))?.status, .available)
    }

    func testSavedDrawingAndAssemblyLinksRetainTheirAuthoredRoles() throws {
        let stockBody = CADID(), nutBody = CADID()
        let stock = Feature(.extrude(.init(distance: 12)), inputs: [], name: "Base",
                            outputs: [.init(stockBody, .create, "base")])
        let nut = Feature(.extrude(.init(distance: 8)), inputs: [], name: "Upper",
                          outputs: [.init(nutBody, .create, "upper")])
        let cutID = CADID(), holeID = CADID()
        let holeCenter = ShopDrawingHoleCenter(featureID: holeID, position: .seed)
        let holeDimension = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: holeCenter)
        let pocketDimension = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: cutID)
        let drawing = try ShopDrawingSettings(bodyID: stockBody, sectionPosition: .coordinateFormula(formula("section_level")),
                                              dimensions: [holeDimension], pocketDimensions: [pocketDimension])
        let joint = try AssemblyJoint(name: "Mount", kind: .fixed, parent: .init(bodyID: stockBody, faceKey: "cap/top"),
                                      child: .init(bodyID: nutBody, faceKey: "cap/bottom"))
        var manifest = PartManifest(occt: "7.9.0")
        manifest.setParameters([try parameter("section_level", "6 mm")])
        manifest.features = [stock, nut]
        manifest.bodies = [BodyRecord(id: stockBody, name: "Base"), BodyRecord(id: nutBody, name: "Upper")]
        try manifest.setShopDrawing(drawing)
        try manifest.setAssemblyJoints([joint])
        let graph = DependencyGraph(manifest)

        let sheet = graph.trace(from: .drawing(stockBody), in: .inputs)
        XCTAssertEqual(sheet.entries.first { $0.id == graph.parameter(named: "section_level") }?.relationships, ["Section position"])
        XCTAssertEqual(sheet.entries.first { $0.id == .feature(holeID) }?.relationships, ["Hole dimension"])
        XCTAssertEqual(sheet.entries.first { $0.id == .feature(cutID) }?.relationships, ["Pocket Depth"])
        XCTAssertEqual(sheet.entries.first { $0.id == .feature(stock.id) }?.distance, 2)
        XCTAssertEqual(sheet.entries.first { $0.id == .feature(holeID) }?.node.status, .missing)
        let assembly = graph.trace(from: .joint(joint.id), in: .inputs)
        XCTAssertEqual(assembly.entries.first { $0.id == .body(stockBody) }?.relationships, ["Parent anchor"])
        XCTAssertEqual(assembly.entries.first { $0.id == .body(nutBody) }?.relationships, ["Child anchor"])
        XCTAssertEqual(graph.trace(from: .body(stockBody), in: .outputs).entries.map(\.id), [.drawing(stockBody), .joint(joint.id)])
    }

    func testSavedConfigurationFollowsRenamedUUIDAndKeepsRetiredDependencyAfterNameReuse() throws {
        var manifest = PartManifest(occt: "7.9.0")
        let width = try parameter("width", "20 mm"), clearance = try parameter("clearance", "2 mm")
        manifest.setParameters([width, clearance])
        let configuration = try manifest.captureConfiguration(name: "Offset")
        let widthID = try XCTUnwrap(manifest.parameterIdentity(named: width.name))
        let clearanceID = try XCTUnwrap(manifest.parameterIdentity(named: clearance.name))
        try manifest.editConfiguration(configuration.id, name: "Offset",
                                       overriding: [widthID: formula("clearance + 1 mm")])
        try manifest.renameParameter("clearance", to: "fit_allowance")
        let renamed = DependencyGraph(manifest)
        XCTAssertEqual(renamed.parameter(named: "fit_allowance"), .parameter(clearanceID))
        XCTAssertEqual(renamed.trace(from: .configuration(configuration.id), in: .inputs).entries.first {
            $0.id == .parameter(clearanceID)
        }?.node.title, "fit_allowance")

        manifest.setParameters([width])
        manifest.setParameters([width, clearance])
        let graph = DependencyGraph(manifest), current = graph.parameter(named: "clearance")
        XCTAssertNotEqual(current, .parameter(clearanceID))
        let inputs = graph.trace(from: .configuration(configuration.id), in: .inputs)
        let retired = try XCTUnwrap(inputs.entries.first { $0.id == .parameter(clearanceID) })
        XCTAssertEqual(retired.node.status, .missing)
        XCTAssertEqual(retired.relationships, ["Expression for width", "Overridden parameter"])
        XCTAssertFalse(inputs.entries.contains { $0.id == current })
    }

    func testIterativeTraversalReportsCyclesMissingNamesAndDeterministicPageBoundaries() throws {
        var manifest = PartManifest(occt: "7.9.0")
        manifest.setParameters([try parameter("root", "branch + unknown_name"), try parameter("branch", "root"),
                                try parameter("bad", "@")])
        let graph = DependencyGraph(manifest)
        let root = graph.parameter(named: "root")
        let cyclical = graph.trace(from: root, in: .inputs)
        XCTAssertTrue(cyclical.returnsToRoot)
        XCTAssertEqual(cyclical.entries.map(\.node.title), ["branch", "unknown_name"])
        XCTAssertEqual(cyclical.entries.last?.node.status, .missing)
        XCTAssertEqual(graph.node(graph.parameter(named: "bad"))?.status, .malformedExpression)

        let base = Feature(.extrude(.init(distance: 1)), inputs: [], name: "Base")
        let repeatParameters = try FeatureRepeatParameters(mode: .cut, arrangement: .linearX, count: 2, spacing: 10)
        let leaves = (100...210).map {
            Feature(.repeatFeature(repeatParameters),
                    inputs: [.featureSource(base.id)], name: "Dependent \($0)")
        }
        manifest.features = [base] + Array(leaves.reversed())
        let trace = DependencyGraph(manifest).trace(from: .feature(base.id), in: .outputs)
        XCTAssertFalse(trace.returnsToRoot)
        XCTAssertEqual(trace.pageCount, 3)
        XCTAssertEqual(trace.page(0).map(\.id), leaves[..<50].map { .feature($0.id) })
        XCTAssertEqual(trace.page(1).count, 50)
        XCTAssertEqual(trace.page(2).count, 11)
        XCTAssertTrue(trace.page(-1).isEmpty)
        XCTAssertTrue(trace.page(3).isEmpty)
    }

    private func parameter(_ name: String, _ source: String) throws -> DocumentParameter {
        DocumentParameter(name: name, kind: .length, formula: try formula(source))
    }

    private func expression(_ field: ModelInputError.Field, _ source: String) throws -> FeatureExpression {
        FeatureExpression(field: field, formula: try formula(source))
    }

    private func formula(_ source: String) throws -> ParameterFormula {
        try ParameterFormula(source, unit: .mm, locale: ParameterFormula.wireLocale)
    }
}
