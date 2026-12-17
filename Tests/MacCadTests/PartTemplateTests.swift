import AppKit
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class PartTemplateTests: XCTestCase {
    @MainActor func testParametricBoxStartsFreshAndEditsIndependently() async throws {
        let first = try makeDocument(), second = try makeDocument()
        defer { first.cancelOperations(); second.cancelOperations() }
        await first.openTemplate(.parametricBox).value
        await second.openTemplate(.parametricBox).value
        let original = first.part.package.manifest
        let fresh = second.part.package.manifest
        XCTAssertNil(first.error)
        XCTAssertNil(second.error)
        XCTAssertNil(first.url)
        XCTAssertNil(second.url)
        XCTAssertTrue(first.dirty)
        XCTAssertTrue(second.dirty)
        XCTAssertFalse(first.canUndo)
        XCTAssertFalse(second.canUndo)
        XCTAssertNotEqual(original.documentId, fresh.documentId)
        XCTAssertTrue(Set(original.features.map(\.id)).isDisjoint(with: fresh.features.map(\.id)))
        XCTAssertTrue(Set(original.bodies.map(\.id)).isDisjoint(with: fresh.bodies.map(\.id)))
        let firstSketch = try XCTUnwrap(first.part.sketches.values.first)
        let secondSketch = try XCTUnwrap(second.part.sketches.values.first)
        XCTAssertTrue(Set(firstSketch.solution.sketch.entities.map(\.id)).isDisjoint(with: secondSketch.solution.sketch.entities.map(\.id)))
        XCTAssertEqual(first.documentParameters.map(\.name), ["width", "height", "depth"])
        let body = try first.firstBody()
        assertSolid(body.scene.properties, volume: 80_000, min: SIMD3(-40, -25, 0), max: SIMD3(40, 25, 20))

        let proposal = try parameterEdit(first, changes: ["width": "100 mm", "depth": "width / 4"])
        first.beginParameterEditing()
        await first.previewParametersAndWait(proposal)
        XCTAssertTrue(first.canApplyParameterPreview(proposal), first.error ?? "")
        let displayed = try XCTUnwrap(first.visibleGeometry.first)
        XCTAssertEqual(displayed.id, body.id)
        assertSolid(displayed.scene.properties, volume: 125_000,
                    min: SIMD3(-50, -25, 0), max: SIMD3(50, 25, 25))
        first.applyParameterPreview(proposal)
        XCTAssertEqual(try first.firstBody().id, body.id)
        XCTAssertEqual(second.part.package.manifest, fresh)
        assertSolid(try second.firstBody().scene.properties, volume: 80_000)
        first.undo()
        assertSolid(try first.firstBody().scene.properties, volume: 80_000)
        XCTAssertFalse(first.canUndo)
        first.redo()
        assertSolid(try first.firstBody().scene.properties, volume: 125_000)
    }

    @MainActor func testNativeFileMenuCreatesEditableMountingPlateWithLiveDrawingCallouts() async throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let file = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        let submenu = try XCTUnwrap(file.item(withTitle: "New from Template")?.submenu)
        XCTAssertEqual(submenu.items.map(\.title), ["Parametric Box", "Mounting Plate", "Stepped Shaft", "Bearing Cartridge",
                                                    "Shaft Hardware", "Change Gear Train", "Precision Shaft",
                                                    "Straight Knurl", "Diamond Knurl"])

        func choose(_ item: NSMenuItem) throws -> DocumentWindow {
            let openWindows = Set(application.mcpWindows.map(\.automationID))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            let opened = application.mcpWindows.filter { !openWindows.contains($0.automationID) }
            XCTAssertEqual(opened.count, 1)
            return try XCTUnwrap(opened.first)
        }

        let blank = try choose(XCTUnwrap(file.item(withTitle: "New")))
        defer { blank.window?.close() }
        XCTAssertTrue(blank.sceneDocument.part.package.manifest.features.isEmpty)
        XCTAssertTrue(blank.sceneDocument.documentParameters.isEmpty)
        XCTAssertFalse(blank.sceneDocument.dirty)

        let plate = try choose(XCTUnwrap(submenu.item(withTitle: "Mounting Plate")))
        defer { plate.window?.close() }
        let document = plate.sceneDocument
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(plate.window?.title, "Untitled Mounting Plate — MacCad")
        XCTAssertNil(document.url)
        XCTAssertTrue(document.dirty)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.documentParameters.map(\.name),
                       ["plate_width", "plate_height", "plate_thickness", "hole_diameter", "hole_offset_x", "hole_offset_y"])
        let baseline = document.part.package.manifest
        let body = try document.firstBody()
        XCTAssertEqual(document.part.package.manifest.bodies.first?.name, "Mounting Plate")
        try assertPlate(in: document.part, width: 80, depth: 5, insetX: 10, diameter: 3.2)

        let proposal = try parameterEdit(document, changes: [
            "plate_width": "100 mm", "plate_thickness": "6 mm", "hole_diameter": "4 mm", "hole_offset_x": "15 mm"
        ])
        document.beginParameterEditing()
        await document.previewParametersAndWait(proposal)
        XCTAssertTrue(document.canApplyParameterPreview(proposal), document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        let candidate = try XCTUnwrap(document.preview?.result)
        try assertPlate(in: candidate, width: 100, depth: 6, insetX: 15, diameter: 4)

        document.applyParameterPreview(proposal)
        XCTAssertEqual(try document.firstBody().id, body.id)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), baseline.features.map(\.id))
        document.undo()
        try assertPlate(in: document.part, width: 80, depth: 5, insetX: 10, diameter: 3.2)
        XCTAssertFalse(document.canUndo)
        document.redo()
        try assertPlate(in: document.part, width: 100, depth: 6, insetX: 15, diameter: 4)

        let saved = try await saveAndReopenDocument(document, named: "Mounting Plate.maccad")
        defer { saved.document.cancelOperations() }
        let reopened = try saved.document.firstBody()
        try assertPlate(in: saved.document.part, width: 100, depth: 6, insetX: 15, diameter: 4)
        XCTAssertEqual(reopened.id, body.id)
        XCTAssertEqual(saved.document.documentParameters, document.documentParameters)
        let sheet = try await ShopDrawingSheet.prepare(for: reopened, sectionPosition: .fraction(0.5),
                                                       in: saved.document.part, geometry: saved.document.geometry)
        let callout = try XCTUnwrap(sheet.holes.first)
        XCTAssertEqual(callout.centers.count, 4)
        XCTAssertNil(callout.issue)
        XCTAssertEqual(callout.entranceRadius, 2, accuracy: 1e-8)
        XCTAssertEqual(sheet.visibleEntries[.top]?.count, 4)
    }

    @MainActor func testRecoverTurnedShaftWithBoreTapersAndUndercutsAfterPlacement() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.steppedShaft).value
        let shaft = try doc.firstBody()
        let moved = try await doc.geometry.transform(shaft.scene.solid, by: .init(
            rotation: SIMD3(0.13, -0.18, 0.32), translation: SIMD3(100, 20, -300)))
        let profile = try await doc.geometry.recognizeTurning(moved)
        XCTAssertEqual(profile.points.count, 24)
        XCTAssertEqual(profile.points.map(\.x).max(), 128)
        XCTAssertEqual(profile.points.map(\.y).min(), 8)
        XCTAssertEqual(profile.points.map(\.y).max(), 34)
        XCTAssertEqual(profile.volume, shaft.scene.properties.volume, accuracy: 1e-4)
        let block = try await doc.geometry.box(width: 10, depth: 10, height: 10)
        do {
            _ = try await doc.geometry.recognizeTurning(block)
            XCTFail("A square block cannot be recovered as a turning")
        } catch { XCTAssertTrue(error.localizedDescription.contains("cylindrical"), error.localizedDescription) }
    }

    @MainActor func testSteppedShaftRebuildsJournalAndThroughBore() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.steppedShaft).value
        XCTAssertNil(document.error)
        let shaft = try document.firstBody()
        assertDistance(shaft.scene.properties.minimum, SIMD3(-48, -34, -34), accuracy: 1e-5)
        assertDistance(shaft.scene.properties.maximum, SIMD3(80, 34, 34), accuracy: 1e-5)
        let edit = try parameterEdit(document, changes: ["journal_diameter": "46 mm", "journal_length": "48 mm",
                                                          "taper_length": "20 mm", "bore_diameter": "20 mm"])
        document.beginParameterEditing()
        await document.previewParametersAndWait(edit)
        XCTAssertTrue(document.canApplyParameterPreview(edit), document.error ?? "")
        document.applyParameterPreview(edit)
        let rebuilt = try document.firstBody()
        XCTAssertEqual(shaft.id, rebuilt.id)
        assertDistance(rebuilt.scene.properties.maximum, SIMD3(88, 37, 37), accuracy: 1e-5)
        let pilot = try await document.geometry.box(width: 100, depth: 1, height: 1)
        let clearance = try await document.geometry.clearance(between: rebuilt.scene.solid, and: pilot)
        XCTAssertEqual(clearance.distance, 10 - sqrt(2.0), accuracy: 1e-5)
        XCTAssertEqual(clearance.overlapVolume, 0)
    }

    @MainActor func testMCPBearingTemplatePreservesRaceClearancesThroughEditAndReopen() async throws {
        let application = try XCTUnwrap(NSApp.delegate as? Application)
        let mcp = MacCadMCP(application: application)
        let request = ["template": "Bearing Cartridge"]
        let tool = try XCTUnwrap(MacCadMCP.tools.first { $0.name == "maccad_new_document" })
        XCTAssertTrue(tool.accepts(request))
        XCTAssertFalse(tool.accepts(["template": "Missing"]))
        let response = try await mcp.call(tool.name, request).value
        let window = try XCTUnwrap(application.mcpWindows.first { $0.automationID == response["id"] as? String })
        defer { window.window?.close() }
        let document = window.sceneDocument
        let original = document.part.bodies.map(\.id)
        XCTAssertEqual(original.count, 38)
        let edit = try parameterEdit(document, changes: ["journal_diameter": "46 mm", "journal_length": "48 mm",
                                                          "seat_clearance": "0.08 mm", "coverage": "360 deg"])
        document.beginParameterEditing()
        await document.previewParametersAndWait(edit)
        XCTAssertTrue(document.canApplyParameterPreview(edit), document.error ?? "")
        document.applyParameterPreview(edit)
        let saved = try await saveAndReopenDocument(document, named: "Bearing Cartridge.maccad")
        defer { saved.document.cancelOperations() }
        let part = saved.document.part
        XCTAssertEqual(part.bodies.map(\.id), original)
        func solid(_ name: String) throws -> Solid {
            let record = try XCTUnwrap(part.package.manifest.bodies.first { $0.name == name })
            return try XCTUnwrap(part.bodies.first { $0.id == record.id }).scene.solid
        }
        for (a, b, gap) in [("Stepped shaft", "Inner race", 0.08), ("Roller", "Inner race", 0.06),
                              ("Roller", "Outer race", 0.06), ("Roller", "Rear cage", 0.2)] {
            let check = try await saved.document.geometry.clearance(between: solid(a), and: solid(b))
            XCTAssertEqual(check.distance, gap, accuracy: 1e-5, "\(a) to \(b)")
            XCTAssertEqual(check.overlapVolume, 0)
        }
    }

    @MainActor func testShaftHardwareTracksDriveLengthAndRadialSeatEdits() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.shaftHardware).value
        XCTAssertNil(document.error)
        let before = document.part.bodies
        XCTAssertEqual(before.count, 6)
        let edit = try parameterEdit(document, changes: ["drive_length": "56 mm", "journal_diameter": "46 mm",
                                                         "slot_width": "7 mm", "ring_gap": "48 deg"])
        document.beginParameterEditing()
        await document.previewParametersAndWait(edit)
        XCTAssertTrue(document.canApplyParameterPreview(edit), document.error ?? "")
        let next = try XCTUnwrap(document.preview?.result)
        XCTAssertEqual(next.bodies.map(\.id), before.map(\.id))
        for feature in next.package.manifest.features { XCTAssertEqual(next.states[feature.id], .valid, feature.name) }
        let shaft = try firstBody(in: next)
        for (name, travel, gap) in [("Lip seal", 0.0, 0.08), ("Retaining ring", 16.0, 0.06), ("Locknut blank", 16.0, 0.10)] {
            let id = try XCTUnwrap(next.package.manifest.bodies.first { $0.name == name }?.id)
            let original = try XCTUnwrap(before.first { $0.id == id })
            let moved = try XCTUnwrap(next.bodies.first { $0.id == id })
            XCTAssertEqual(moved.scene.properties.minimum.x - original.scene.properties.minimum.x, travel, accuracy: 1e-5, name)
            let check = try await document.geometry.clearance(between: shaft.scene.solid, and: moved.scene.solid)
            XCTAssertEqual(check.distance, gap, accuracy: 1e-5, name)
            XCTAssertEqual(check.overlapVolume, 0)
        }
    }

    func testChangeGearTrainMaintainsMeshAndTimingThroughModuleAndAngleEdit() async throws {
        let service = geometry
        var package = try await PartTemplate.changeGearTrain.makePackage(using: service)
        let initial = package.manifest.bodies.map(\.id)
        XCTAssertEqual(initial.count, 12)
        try edit(&package, changes: ["gear_module": "2.5 mm", "input_angle": "90 deg"])
        let next = try await PartEvaluator(geometry: service).evaluate(package)
        for feature in package.manifest.features { XCTAssertEqual(next.states[feature.id], .valid, feature.name) }
        XCTAssertEqual(next.bodies.map(\.id), initial)
        func part(_ name: String) throws -> EvaluatedBody {
            let id = try XCTUnwrap(next.package.manifest.bodies.first { $0.name == name }?.id)
            return try XCTUnwrap(next.bodies.first { $0.id == id })
        }
        // Check physical mark positions relative to the axes, including the
        // opposite sense of the idler and the two-to-one output reduction.
        for (label, x, teeth, degrees) in [("Input", -75.0, 20.0, 90.0), ("Idler", -12.5, 30.0, -60.0),
                                            ("Output", 75.0, 40.0, 45.0)] {
            let mark = try part(label + " timing mark").scene.properties
            let radius = teeth * 2.5 * 0.32, angle = degrees * .pi / 180
            assertDistance((mark.maximum + mark.minimum) / 2,
                           SIMD3(x - radius * sin(angle), radius * cos(angle), 10.3), accuracy: 1e-5)
        }
        for end in ["Input gear", "Output gear"] {
            let gap = try await service.clearance(between: part(end).scene.solid,
                                                  and: part("Idler gear").scene.solid, includeOverlapMesh: false)
            XCTAssertEqual(gap.overlapVolume, 0)
            XCTAssertGreaterThan(gap.distance, 0)
            XCTAssertLessThan(gap.distance, 0.25)
        }
    }

    func testPrecisionShaftTaperKeepsEditedSeatGrooveAndThreadRunout() async throws {
        let service = geometry
        var package = try await PartTemplate.precisionShaft.makePackage(using: service)
        let ids = package.manifest.bodies.map(\.id)
        let changes = ["seat_length": "30 mm", "groove_depth": "2 mm", "thread_diameter": "30 mm", "runout_width": "4 mm"]
        try edit(&package, changes: changes)
        let taper = try XCTUnwrap(package.manifest.configurations.first { $0.name == "Taper 7:24" })
        try package.manifest.applyConfiguration(taper.id)
        let part = try await PartEvaluator(geometry: service).evaluate(package)
        for feature in package.manifest.features { XCTAssertEqual(part.states[feature.id], .valid, feature.name) }
        XCTAssertEqual(part.bodies.map(\.id), ids)
        let shaft = try XCTUnwrap(part.bodies.first), ring = try XCTUnwrap(part.bodies.last)
        // Sections through the taper, bearing seat, snap groove and thread relief all share a 16 mm bore.
        for (x, r) in [(-36.0, 23.0 - 70.0 / 24.0), (29, 20), (31, 18), (41.5, 13.5)] {
            let section = try await service.section(of: shaft.scene.solid, origin: SIMD3(x, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(section).area, Double.pi * (r * r - 64), accuracy: 1e-5)
        }
        let gap = try await service.clearance(between: shaft.scene.solid, and: ring.scene.solid, includeOverlapMesh: false)
        XCTAssertEqual(gap.distance, 0.1, accuracy: 1e-6)
        XCTAssertEqual(shaft.scene.properties.maximum.x, 64.2, accuracy: 1e-6)
    }

    func testKnurlsRebuildAsSingleSolidsWithCutGroovesAndRaisedTeeth() async throws {
        let service = geometry
        for template in [PartTemplate.straightKnurl, .diamondKnurl] {
            var package = try await template.makePackage(using: service)
            let stock = try XCTUnwrap(package.manifest.bodies.first?.id)
            var changes = ["grip_length": "24 mm", "root_diameter": "34 mm"]
            if template == .straightKnurl { changes["flutes"] = "54" }
            try edit(&package, changes: changes)
            let part = try await PartEvaluator(geometry: service).evaluate(package)
            for feature in package.manifest.features { XCTAssertEqual(part.states[feature.id], .valid, feature.name) }
            XCTAssertEqual(part.bodies.map(\.id), [stock])
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.scene.properties.maximum.z, 31, accuracy: 1e-6)
            // The mid-plane cuts every straight groove, or the third row of 20 raised diamonds.
            let slice = try await service.section(of: body.scene.solid, origin: SIMD3(0, 0, 12), normal: SIMD3(0, 0, 1))
            let area = try XCTUnwrap(slice).area
            let rootArea = Double.pi * (253.0)
            XCTAssertGreaterThan(area, rootArea)
            if template == .straightKnurl {
                XCTAssertLessThan(area, Double.pi * (288.0))
            } else {
                XCTAssertGreaterThan(area, Double.pi * (288.0))
                XCTAssertLessThan(area, Double.pi * (19.4 * 19.4 - 36))
            }
        }
    }

    private func edit(_ package: inout PartPackage, changes: [String: String]) throws {
        package.manifest.setParameters(try (package.manifest.parameters ?? []).map { parameter in
            guard let value = changes[parameter.name] else { return parameter }
            return .init(name: parameter.name, kind: parameter.kind, formula: try ParameterFormula(value, unit: .mm))
        })
    }

    @MainActor private func parameterEdit(_ document: SceneDocument, changes: [String: String]) throws -> PartManifest {
        var manifest = document.part.package.manifest
        manifest.setParameters(try document.documentParameters.map { parameter in
            guard let replacement = changes[parameter.name] else { return parameter }
            return .init(name: parameter.name, kind: parameter.kind, formula: try ParameterFormula(replacement, unit: .mm))
        })
        return manifest
    }

    private func assertPlate(in part: PartEvaluation, width: Double, depth: Double, insetX: Double, diameter: Double,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        for feature in part.package.manifest.features {
            XCTAssertEqual(part.states[feature.id], .valid, file: file, line: line)
        }
        XCTAssertEqual(part.bodies.count, 1, file: file, line: line)
        let body = try firstBody(in: part, file: file, line: line), radius = diameter / 2
        assertSolid(body.scene.properties, volume: (width * 50 - 4 * .pi * radius * radius) * depth,
                    min: SIMD3(-width / 2, -25, 0), max: SIMD3(width / 2, 25, depth), file: file, line: line)
        let x = width / 2 - insetX
        let centers = [Point2(-x, -15), Point2(x, -15), Point2(x, 15), Point2(-x, 15)]
        for height in [0, depth] {
            let rims = try centers.map { try body.holeRim(center: $0, height: height, radius: radius, file: file, line: line) }
            XCTAssertEqual(Set(rims).count, 4, file: file, line: line)
        }
    }
}

extension PartTemplateTests {
    @MainActor func testMCPNumericBoundsAndStructuredReplyMatchText() async throws {
        typealias Object = MCPServer.Object
        let tool = MCPServer.Tool("check", "Check", [
            "side": ["type": "integer", "enum": [-1, 1]] as Object,
            "count": ["type": "integer", "minimum": 1, "maximum": 4] as Object,
            "density": MacCadMCP.densitySchema
        ])
        XCTAssertTrue(tool.accepts(["side": -1, "count": 4, "density": 0.01]))
        for fields: Object in [["side": 0], ["side": true], ["count": 0], ["count": 5], ["density": 0]] {
            XCTAssertFalse(tool.accepts(fields))
        }
        for version in ["2025-11-25", "2024-11-05"] {
            let id = "☀️ \"quoted\"\n}\\"
            let value: Object = ["key": [id, "a/b"], "nothing": NSNull(), "numbers": [1, 2, -3]]
            var encoded = value
            encoded["key"] = try MCPServer.EncodedMember([id, "a/b"])
            let server = MCPServer(tools: [tool]) { _, _ in .init(value: encoded, pngs: [Data([0, 255])]) }
            func send(_ method: String, params: Object, notify: Bool = false) async throws -> Data? {
                var request: Object = ["jsonrpc": "2.0", "method": method, "params": params]
                if !notify { request["id"] = id }
                return await server.respond(to: try JSONSerialization.data(withJSONObject: request))
            }
            _ = try await send("initialize", params: ["protocolVersion": version])
            _ = try await send("notifications/initialized", params: [:], notify: true)
            let response = try await send("tools/call", params: ["name": "check"])
            let frame = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(response)) as? Object)
            XCTAssertEqual(frame["id"] as? String, id)
            let result = try XCTUnwrap(frame["result"] as? Object)
            let parts = try XCTUnwrap(result["content"] as? [[String: String]])
            let text = try XCTUnwrap(parts.first?["text"])
            XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary, value as NSDictionary)
            XCTAssertEqual(parts.last?["data"], "AP8=")
            XCTAssertEqual(result["structuredContent"] as? NSDictionary, version == "2025-11-25" ? value as NSDictionary : nil)
        }
    }
}
