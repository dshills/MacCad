import XCTest
import MacCadSketch
import MacCadPersistence
@testable import MacCadCore
@testable import MacCad

final class LinkedDimensionTests: XCTestCase {
    private func plate(_ name: String, _ value: String = "30 mm", kind: ParameterKind = .length) throws -> PartManifest {
        var m = PartManifest(occt: "8.0.2")
        m.setParameters([DocumentParameter(name: name, kind: kind, formula: try ParameterFormula(value, unit: .mm, locale: .init(identifier: "en_US")))])
        return m
    }

    func testLinkRetainsIdentityThroughRenameAndRejectsSilentRebinding() throws {
        var source = try plate("shaft", "1.25 in")
        var hub = try plate("bore")
        let target = try XCTUnwrap(hub.parameterIdentity(named: "bore"))
        let id = try XCTUnwrap(source.parameterIdentity(named: "shaft"))
        let first = try DimensionLink(target: target, source: source, parameter: id, offset: 0.06)
        try hub.updateDimensionLinks([first])
        XCTAssertTrue(hub.isParameterLocked("bore"))
        XCTAssertEqual(try XCTUnwrap(hub.parameterValues()["bore"]).value, 31.81, accuracy: 1e-8)
        XCTAssertThrowsError(try hub.setParameterLocked("bore", locked: false))
        try source.renameParameter("shaft", to: "journal")
        let link = try DimensionLink(target: target, source: source, parameter: id, offset: 0.06)
        XCTAssertEqual(link.sourceName, "journal")
        try hub.updateDimensionLinks([link])
        let data = try JSONEncoder().encode(hub)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: data), hub)
        source.setParameters([])
        source.setParameters(try plate("journal").parameters ?? [])
        XCTAssertNotEqual(source.parameterIdentity(named: "journal"), id)
        XCTAssertThrowsError(try DimensionLink(target: target, source: source, parameter: id))
        try hub.updateDimensionLinks([], detaching: [target])
        XCTAssertFalse(hub.isParameterLocked("bore"))
        XCTAssertEqual(try XCTUnwrap(hub.parameterValues()["bore"]).value, 31.81, accuracy: 1e-8)
        XCTAssertTrue(hub.dimensionLinks.isEmpty)
    }

    func testCrossDocumentChainRejectsCyclesAndCorruptCache() throws {
        var a = try plate("pitch", "15 deg", kind: .angle)
        var b = try plate("face", "0 deg", kind: .angle)
        var c = try plate("phase", "1 deg", kind: .angle)
        let x = try XCTUnwrap(a.parameterIdentity(named: "pitch"))
        let y = try XCTUnwrap(b.parameterIdentity(named: "face"))
        let z = try XCTUnwrap(c.parameterIdentity(named: "phase"))
        try b.updateDimensionLinks([DimensionLink(target: y, source: a, parameter: x, factor: -2, offset: 60)])
        try c.updateDimensionLinks([DimensionLink(target: z, source: b, parameter: y)])
        XCTAssertEqual(try XCTUnwrap(c.parameterValues()["phase"]).value, .pi / 6, accuracy: 1e-10)
        XCTAssertThrowsError(try a.updateDimensionLinks([DimensionLink(target: x, source: c, parameter: z)]))
        XCTAssertThrowsError(try a.updateDimensionLinks([DimensionLink(target: x, source: b, parameter: y)]))
        XCTAssertTrue(a.dimensionLinks.isEmpty)
        var corrupted = c
        corrupted.setParameters(try plate("phase", "90 deg", kind: .angle).parameters ?? [])
        XCTAssertThrowsError(try corrupted.validate())
        var wrong = try plate("distance")
        let length = try XCTUnwrap(wrong.parameterIdentity(named: "distance"))
        XCTAssertThrowsError(try wrong.updateDimensionLinks([DimensionLink(target: length, source: b, parameter: y)]))
    }

    @MainActor func testAssemblyReferencesMeasureBothBodiesAndKeepIdentities() async throws {
        let (history, a, _) = try await makeStockHistory(size: Point2(10, 8), thickness: 5)
        let (_, extrusion) = try await makeStock(in: history, size: Point2(6, 8), origin: Point2(16, 12), thickness: 7)
        let b = try bodyFor(extrusion.id, in: history)
        let part = history.current
        for (measure, expected) in [(AssemblyDimension.Measure.size, 10.0), (.minimum, 0), (.center, 5), (.maximum, 10),
                                    (.span, 22), (.gap, 6), (.pitch, 14), (.offset, 14)] {
            let ref = try AssemblyDimension(body: a.id, other: measure.needsPair ? b.id : nil, measure: measure, axis: .x)
            XCTAssertEqual(try ref.value(in: part), expected, accuracy: 1e-6)
        }
        let overlap = try AssemblyDimension(body: b.id, other: a.id, measure: .gap, axis: .z)
        XCTAssertEqual(try overlap.value(in: part), -5, accuracy: 1e-6)
        let radial = try AssemblyDimension(body: b.id, other: a.id, measure: .radialPitch, axis: .z)
        XCTAssertEqual(try radial.value(in: part), hypot(14.0, 12.0), accuracy: 1e-6)
        XCTAssertThrowsError(try AssemblyDimension(body: a.id, other: a.id, measure: .pitch, axis: .x))
        XCTAssertThrowsError(try AssemblyDimension(body: a.id, measure: .gap, axis: .x))
        XCTAssertThrowsError(try AssemblyDimension(body: CADID(), measure: .size, axis: .x).value(in: part))

        var cover = try plate("width")
        let id = try XCTUnwrap(cover.parameterIdentity(named: "width"))
        let link = try DimensionLink(target: id, source: part, geometry: radial, factor: 2, offset: 1)
        try cover.updateDimensionLinks([link])
        XCTAssertEqual(try XCTUnwrap(cover.parameterValues()["width"]).value, 2 * hypot(14.0, 12.0) + 1, accuracy: 1e-6)
        let decoded = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(cover))
        let saved = try XCTUnwrap(decoded.dimensionLink(for: id))
        XCTAssertEqual(try saved.refreshed(from: part), link)
        XCTAssertThrowsError(try saved.refreshed(from: PartEvaluation(package: PartPackage(manifest: cover))))
    }

    @MainActor func testShaftSpacingDrivesFixtureAcrossFiles() async throws {
        let folder = try temporaryFolder(), service = Application(documentRecoveryRoot: folder.appendingPathComponent("Recovery"))
        let client = MacCadMCP(application: service)
        let gears = try await openExampleDocument("205 Monarch Change Gear Train").document
        defer { gears.cancelOperations() }
        let m = gears.part.package.manifest
        let shafts = try AssemblyDimension(body: XCTUnwrap(m.bodies.first { $0.name == "Input shaft" }?.id),
                                           other: XCTUnwrap(m.bodies.first { $0.name == "Output shaft" }?.id),
                                           measure: .radialPitch, axis: .z)
        var fixture = try await NativePackage.open(copyExample("233 Chertan Fixture Plate", to: folder))
        let width = try XCTUnwrap(fixture.manifest.parameterIdentity(named: "blank_width"))
        let link = try DimensionLink(target: width, source: gears.part, geometry: shafts, offset: 60)
        try fixture.manifest.updateDimensionLinks([link])
        XCTAssertEqual(link.value, 180, accuracy: 1e-6)
        let target = try await openDocument(copyOf: fixture)
        defer { target.cancelOperations() }
        var replacement = gears.part.package
        let module = try docParam("gear_module", .length, "2.5 mm")
        replacement.manifest.setParameters((m.parameters ?? []).map { $0.name == module.name ? module : $0 })
        let revised = folder.appendingPathComponent("Revised gears.maccad")
        _ = try await NativePackage.save(replacement, to: revised)
        let peer = try await service.mcpOpen(revised)
        defer { peer.window?.close() }
        let report = try client.listDimensionLinks(target.part.package.manifest)
        let item = try XCTUnwrap((report["items"] as? [MacCadMCP.Object])?.first)
        XCTAssertEqual(item["status"] as? String, "changed")
        XCTAssertEqual(try XCTUnwrap(item["proposedValue"] as? Double), 210, accuracy: 1e-6)
        if let path = ProcessInfo.processInfo.environment["MACCAD_CONTEXT_SHOT"] {
            let panel = LinkedDimensionsSheet(document: target, client: client) {}
            try await captureHiddenPanel(panel, size: CGSize(width: 930, height: 730), toPath: path)
        }
    }
}
