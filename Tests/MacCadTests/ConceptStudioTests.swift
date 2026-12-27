import SwiftUI
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ConceptStudioTests: XCTestCase {
    // HIST-26. Verify the numerical recipes, whole-count stepping and precedence
    // of named sizes. These are the inputs to both the sheet and the MCP tool.
    @MainActor func testConfigurationRecipesAndExplicitDrivers() async throws {
        let history = makeHistory()
        try await setParameters([
            .init(name: "diameter", kind: .length, formula: try .init("20 mm", unit: .mm)),
            .init(name: "count", kind: .number, formula: try .init("5", unit: .mm))
        ], in: history)
        try await edit(history) { package in
            for width in [16, 18, 22, 24] {
                let title = "Size \(width)"
                let size = try package.manifest.captureConfiguration(name: title)
                let id = try XCTUnwrap(package.manifest.parameterIdentity(named: "diameter"))
                try package.manifest.editConfiguration(size.id, name: title, overriding: [
                    id: try ParameterFormula("\(width) mm", unit: .mm)
                ])
            }
        }
        let base = history.current
        let studio = try ConceptStudio(base.package.manifest)
        let sizes = try studio.generate(base, axes: nil, spread: 15, palettes: false)
        XCTAssertEqual(sizes.source, "configurations")
        XCTAssertEqual(sizes.options.map(\.name), ["Size 16", "Size 18", "Size 22", "Size 24"])
        let widths = try sizes.options.map { option in
            try XCTUnwrap(option.edit(base).manifest.parameterValues()["diameter"]?.value)
        }
        XCTAssertEqual(widths, [16, 18, 22, 24])
        let counts = try studio.generate(base, axes: ["count"], spread: 1, palettes: false)
        XCTAssertEqual(counts.options.compactMap { $0.dimensions?.first?.value }, [3,4,6,7])
        let grid = try studio.generate(base, axes: ["diameter","count"], spread: 10, palettes: true)
        XCTAssertEqual(grid.options.compactMap { $0.dimensions?.map(\.value) }, [[18,4],[22,4],[18,6],[22,6]])
        XCTAssertThrowsError(try studio.generate(base, axes: ["count","count"], spread: 10, palettes: true))
        XCTAssertThrowsError(try studio.generate(base, axes: ["diameter"], spread: 60, palettes: false))
    }

    // HIST-26. Rejected designs remain visible as evidence, never selectable for
    // application. Refinement inherits the client check and consumes its review.
    @MainActor func testRefinementRerunsLimitsAndPreviewsOneUndo() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        try await setParameters([
            .init(name: "depth", kind: .length, formula: try .init("10 mm", unit: .mm)),
            .init(name: "doubleDepth", kind: .length, formula: try .init("2 * depth", unit: .mm))
        ], in: h)
        let profile = try await add(Feature.rectSketch(.zero, Point2(10, 6)), to: h)
        var extrusion = Feature.extrude(profile.id, distance: 10)
        extrusion.expressions = [.init(field: .amount, formula: try .init("depth", unit: .mm))]
        try await append(extrusion, to: h)
        let doc = try await openDocument(copyOf: h.current.package)
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest, client = MacCadMCP(application: Application())
        let schema = try XCTUnwrap(MacCadMCP.tools.first { $0.name == "maccad_concept_studio" })
        func call(_ fields: Object) async throws -> Object {
            var request = fields
            request["revision"] = before.revision
            XCTAssertTrue(schema.accepts(request, excluding: ["document"]))
            let (answer, images) = try await client.conceptStudio(.init(values: request), in: doc)
            XCTAssertTrue(images.isEmpty)
            return answer
        }
        let info = try await call(["action": "drivers"])
        XCTAssertEqual((info["drivers"] as? [Object])?.compactMap { $0["name"] as? String }, ["depth"])
        let stock: Object = ["name": "Stock", "constraints": [["metric": "heightMM", "maximum": 10] as Object]]
        let result = try await call(["includeImage": false, "requirements": [stock]])
        let rows = try XCTUnwrap(result["alternatives"] as? [Object])
        XCTAssertEqual(rows.compactMap { $0["eligible"] as? Bool }, [true, true, false, false])
        XCTAssertEqual(result["ranking"] as? [String], ["Midnight", "Glacier"])
        XCTAssertEqual(result["leader"] as? String, "Midnight")
        XCTAssertEqual(result["eligibleCount"] as? Int, 2)
        XCTAssertEqual(ConceptStudio.Goal.volume.leader(rows), "Midnight")
        XCTAssertNil(ConceptStudio.Goal.footprint.leader(rows))
        XCTAssertEqual(try XCTUnwrap(rows[0]["scoreDelta"] as? Double), -90, accuracy: 1e-6)
        let token = try XCTUnwrap(result["reviewID"] as? String)
        do {
            _ = try await call(["action": "preview", "name": "Ember", "reviewID": token])
            XCTFail("A failed size must not stage.")
        } catch is MCPFailure { }
        let refined = try await call(["action": "refine", "name": "Glacier", "reviewID": token,
                                      "includeImage": false, "spreadPercent": 10])
        let variants = try XCTUnwrap(refined["alternatives"] as? [Object])
        XCTAssertEqual(variants.last?["failed"] as? [String], ["Stock"])
        XCTAssertEqual(refined["ranking"] as? [String], ["Concept 1","Concept 2","Concept 3"])
        do {
            _ = try await call(["action": "preview", "name": "Glacier", "reviewID": token])
            XCTFail("The old review should be stale.")
        } catch is MCPFailure { }
        let latest = try XCTUnwrap(refined["reviewID"] as? String)
        _ = try await call(["action": "preview", "reviewID": latest, "name": "Concept 1"])
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(plan.phase, .ready, plan.issue ?? "")
        XCTAssertEqual(doc.part.package.manifest, before)
        XCTAssertFalse(doc.canUndo)
        try doc.applyModelingPlan(id: plan.id)
        let values = try doc.part.package.manifest.parameterValues()
        XCTAssertEqual(try XCTUnwrap(values["doubleDepth"]?.value), 17.1, accuracy: 1e-8)
        XCTAssertEqual(doc.part.package.manifest.bodies.first?.appearance, .brushedTitanium)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.parameters, before.parameters)
        XCTAssertEqual(doc.part.package.manifest.bodies, before.bodies)
        XCTAssertFalse(doc.canUndo)
        _ = await doc.discardRecovery()
    }

    // HIST-26. A matched image is all or nothing. Hitting its budget partway
    // through must never turn a passing engineering check into a rejection.
    @MainActor func testImageBudgetLeavesTheEntireReviewUsable() async throws {
        typealias Object = MacCadMCP.Object
        let (doc, _) = try await openExampleDocument("01 First Plate")
        defer { doc.cancelOperations() }
        let part = doc.part
        let studio = try ConceptStudio(part.package.manifest)
        let setup = try studio.generate(part, axes: nil, spread: 15, palettes: false)
        let review = try DesignOptionReview(part, additional: [])
        let vertices = part.visibleAssembledBodies.reduce(0) { $0 + $1.scene.mesh.vertices.count }
        let (data, photos) = try await review.compare(setup.options, in: doc, preset: .cinema, image: true,
                                                     presentation: .conceptSheet, vertexLimit: vertices * 2)
        XCTAssertTrue(photos.isEmpty)
        XCTAssertNotNil(data["imageIssue"])
        XCTAssertEqual(data["panelCount"] as? Int, 0)
        XCTAssertNil((data["original"] as? Object)?["panel"])
        let rows = try XCTUnwrap(data["alternatives"] as? [Object])
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.allSatisfy { $0["eligible"] as? Bool == true && $0["panel"] == nil && $0["error"] == nil })
        XCTAssertEqual(ConceptStudio.Goal.volume.ranking(rows).count, 4)
        let seed = try ConceptStudio.seed("Concept 4", from: review, in: part)
        XCTAssertEqual(seed.name, "Concept 4")
        XCTAssertEqual(doc.part.evaluationID, part.evaluationID)
    }

    // HIST-26. Regenerate the guide from the actual sheet only on an explicit capture run.
    @MainActor func testGalileoConceptSheet() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACCAD_GALILEO_CAPTURE"] == "1", "Opt-in native guide capture.")
        let (doc, _) = try await openExampleDocument("383 Galileo Observatory Mount")
        defer { doc.cancelOperations() }
        let size = CGSize(width: 1080, height: 760)
        var labels: [String]?
        let sheet = ConceptStudioSheet(document: doc, close: {}, onComparisonReady: { labels = $0 })
        let host = NSHostingView(rootView: sheet.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        let origin = NSPoint(x: -23000, y: -23000)
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(origin)
        panel.orderBack(nil)
        defer { panel.close() }
        try await waitUntil(iterations: 6000) { labels != nil }
        let photographed = try XCTUnwrap(labels)
        XCTAssertEqual(Set(photographed), Set(["Original","Expedition","Deep sky","Meridian","Survey"]))
        guard photographed.count == 5 else { return }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: repoRoot.appendingPathComponent("docs/screenshots/galileo-concepts.png"), options: .atomic)
    }
}
