import XCTest
import MacCadSketch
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
}
