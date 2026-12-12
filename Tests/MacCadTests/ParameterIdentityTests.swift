import Foundation
import MacCadSketch
import XCTest
@testable import MacCadCore

final class ParameterIdentityTests: XCTestCase {
    func testWireRoundTripRetainsTokenIdentityAndExactAdjustedValue() throws {
        let originalID = CADID(), replacementID = CADID()
        let raw = try formula("stock + 1e-2 in", unit: .inch)
        let authored = try raw.bindingParameters(to: ["stock": originalID])
        let values = ["stock": ParameterValue(kind: .length, value: 90),
                      "plate_stock": ParameterValue(kind: .length, value: 5)]
        let ids = [originalID: "plate_stock", replacementID: "stock"]
        XCTAssertEqual(try authored.evaluate(as: .length, parameters: values, namesByID: ids), 5.254, accuracy: 1e-9)
        let linked = try authored.adjusted(from: 5.254, to: 6.754, as: .length)
        let reopened = try JSONDecoder().decode(ParameterFormula.self, from: JSONEncoder().encode(linked))
        XCTAssertEqual(reopened, linked)
        XCTAssertEqual(reopened.parameterBindings, ["stock": originalID])
        XCTAssertEqual(reopened.lengthUnit, .inch)
        XCTAssertEqual(try reopened.evaluate(as: .length, parameters: values, namesByID: ids), 6.754, accuracy: 1e-9)
        XCTAssertThrowsError(try reopened.evaluate(as: .length, parameters: values, namesByID: [replacementID: "stock"])) {
            XCTAssertEqual($0 as? MissingParameterBinding, .init(symbol: "stock", parameterID: originalID))
        }
        let unbound = try raw.bindingParameters(to: [:])
        XCTAssertEqual(try unbound.bindingParameters(to: ["stock": replacementID]), unbound)
        XCTAssertThrowsError(try unbound.evaluate(as: .length, parameters: values, namesByID: ids)) {
            XCTAssertFalse($0 is MissingParameterBinding)
        }
    }

    func testTokenRewriteSwapsNamesAndRemapsIDsAtomically() throws {
        let a = CADID(), b = CADID(), copiedA = CADID(), copiedB = CADID()
        let original = try formula("left + 2 * right + 1e-2 in").bindingParameters(to: ["left": a, "right": b])
        let swapped = try original.remappingReferences(["left": "right", "right": "left"], parameterIDs: [a: copiedA, b: copiedB])
        XCTAssertEqual(swapped.text, "right + 2 * left + 1e-2 in")
        XCTAssertEqual(swapped.parameterBindings, ["left": copiedB, "right": copiedA])
        XCTAssertEqual(try swapped.remappingReferences([:], parameterIDs: [copiedA: a]).parameterBindings,
                       ["left": copiedB, "right": a])
        XCTAssertThrowsError(try original.remappingReferences(["left": "right"]))
    }

    func testManifestRetiresLinkThroughNameReuseAndAcceptsExplicitRepair() throws {
        var part = PartManifest(occt: "test")
        let blank = try parameter("blank", "6 mm"), stock = try parameter("stock", "blank + 2 mm")
        part.setParameters([blank, stock])
        try part.bindParameterReferences()
        let initial = try XCTUnwrap(part.parameterIdentity(named: "blank"))
        let stockID = try XCTUnwrap(part.parameterIdentity(named: "stock"))
        try part.renameParameter("blank", to: "original_blank")
        XCTAssertEqual(part.parameterIdentity(named: "original_blank"), initial)
        XCTAssertEqual(part.parameters?.last?.formula.text, "original_blank + 2 mm")
        part.revision += 1
        part.setParameters([try stockWithCurrentLink(in: part)])
        part.revision += 1
        part.setParameters([try stockWithCurrentLink(in: part), try parameter("original_blank", "40 mm")])
        try part.bindParameterReferences()
        let newID = try XCTUnwrap(part.parameterIdentity(named: "original_blank"))
        XCTAssertNotEqual(initial, newID)
        XCTAssertEqual(part.parameterIdentity(named: "stock"), stockID)
        XCTAssertEqual(try part.missingParameterBindings(), [.init(symbol: "original_blank", parameterID: initial)])
        let reloaded = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(part))
        XCTAssertEqual(reloaded, part)
        XCTAssertThrowsError(try reloaded.parameterValues()) {
            XCTAssertEqual($0 as? MissingParameterBinding, .init(symbol: "original_blank", parameterID: initial))
        }
        var repaired = reloaded
        try repaired.rebindMissingParameter(initial, to: newID)
        XCTAssertTrue(try repaired.missingParameterBindings().isEmpty)
        XCTAssertEqual(try repaired.parameterValues()["stock"]?.value, 42)
        XCTAssertEqual(repaired.parameters?.first?.formula.parameterBindings, ["original_blank": newID])
        XCTAssertEqual(DependencyGraph(reloaded).trace(from: .parameter(stockID), in: .inputs).entries.first?.node.id, .parameter(initial))
        XCTAssertEqual(DependencyGraph(repaired).trace(from: .parameter(stockID), in: .inputs).entries.first?.node.id, .parameter(newID))
    }

    func testBindingLegacyManifestIsDeterministicAndCapturesBeforeDeletion() throws {
        var manifest = PartManifest(occt: "test")
        manifest.setParameters([try parameter("base_width", "12 mm"), try parameter("derived_width", "base_width + 1 mm")])
        let encoded = try JSONEncoder().encode(manifest)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["parameterIdentities"] = nil
        let legacy = try JSONDecoder().decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.parameterIdentity(named: "base_width"))
        XCTAssertNil(legacy.parameters?.last?.formula.parameterBindings)
        var first = legacy, second = legacy
        try first.bindParameterReferences()
        try second.bindParameterReferences()
        XCTAssertEqual(first, second)
        let original = try XCTUnwrap(first.parameterIdentity(named: "base_width"))
        XCTAssertEqual(first.parameters?.last?.formula.parameterBindings, ["base_width": original])
        second = legacy
        second.setParameters([try XCTUnwrap(legacy.parameters?.last)])
        XCTAssertEqual(try second.missingParameterBindings(), [.init(symbol: "base_width", parameterID: original)])
    }

    func testRepairRejectsDifferentStaleLinksThatWouldShareOneToken() throws {
        var part = PartManifest(occt: "test")
        let gap = try parameter("gap", "6 mm"), width = try parameter("width", "12 mm")
        let mixed = try parameter("mixed", "gap + width")
        part.setParameters([gap, width, mixed])
        try part.bindParameterReferences()
        let gapID = try XCTUnwrap(part.parameterIdentity(named: "gap"))
        let oldWidth = try XCTUnwrap(part.parameterIdentity(named: "width"))
        part.revision += 1
        // Deliberately pass the raw formula back in, as a client that staged its
        // parameters before loading the newly captured old links might do.
        part.setParameters([mixed])
        part.revision += 1
        part.setParameters([mixed, try parameter("width", "19 mm")])
        let replacement = try XCTUnwrap(part.parameterIdentity(named: "width"))
        let before = part
        XCTAssertThrowsError(try part.rebindMissingParameter(gapID, to: replacement))
        XCTAssertEqual(part, before)
        try part.rebindMissingParameter(oldWidth, to: replacement)
        try part.rebindMissingParameter(gapID, to: replacement)
        XCTAssertEqual(part.parameters?.first?.formula.text, "width + width")
        XCTAssertEqual(part.parameters?.first?.formula.parameterBindings, ["width": replacement])
        XCTAssertEqual(try part.parameterValues()["mixed"]?.value, 38)
    }

    func testWireRejectsBindingsToNonTokensAndNonParameterObjects() throws {
        let id = CADID()
        let raw = try formula("stock + 1e-2 in")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(raw)) as? [String: Any])
        json["parameterBindings"] = ["in": id.description]
        XCTAssertThrowsError(try JSONDecoder().decode(ParameterFormula.self, from: JSONSerialization.data(withJSONObject: json)))
        json["parameterBindings"] = NSNull()
        XCTAssertThrowsError(try JSONDecoder().decode(ParameterFormula.self, from: JSONSerialization.data(withJSONObject: json)))

        var part = PartManifest(occt: "test")
        let invalid = try raw.bindingParameters(to: ["stock": part.documentId])
        part.setParameters([.init(name: "offset", kind: .length, formula: invalid)])
        XCTAssertThrowsError(try part.validate()) {
            XCTAssertTrue($0.localizedDescription.contains("not a parameter"))
        }
    }

    func testInspectorDoesNotRetargetAnUnboundCapturedToken() throws {
        var part = PartManifest(occt: "test")
        let unbound = try formula("height + 1 mm").bindingParameters(to: [:])
        part.setParameters([try parameter("height", "7 mm"), .init(name: "offset", kind: .length, formula: unbound)])
        let graph = DependencyGraph(part)
        let realHeight = graph.parameter(named: "height")
        let fromOffset = graph.trace(from: graph.parameter(named: "offset"), in: .inputs).entries
        XCTAssertEqual(fromOffset.count, 1)
        XCTAssertEqual(fromOffset.first?.node.id, .unboundParameter("height"))
        XCTAssertEqual(fromOffset.first?.node.status, .missing)
        XCTAssertNotEqual(fromOffset.first?.node.id, realHeight)
        XCTAssertThrowsError(try part.parameterResolution()) { XCTAssertFalse($0 is MissingParameterBinding) }
    }

    private func parameter(_ name: String, _ text: String) throws -> DocumentParameter {
        try DocumentParameter(name: name, kind: .length, formula: formula(text))
    }

    private func formula(_ text: String, unit: LengthUnit = .mm) throws -> ParameterFormula {
        try ParameterFormula(text, unit: unit, locale: Locale(identifier: "en_US_POSIX"))
    }

    private func stockWithCurrentLink(in part: PartManifest, file: StaticString = #filePath, line: UInt = #line) throws -> DocumentParameter {
        try XCTUnwrap(part.parameters?.first { $0.name == "stock" }, file: file, line: line)
    }
}
