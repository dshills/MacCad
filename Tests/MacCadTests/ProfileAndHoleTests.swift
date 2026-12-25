import AppKit
import CryptoKit
import Foundation
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence
import MacCadSketch
import os
import PDFKit
import QuartzCore
import simd
import SwiftUI
import XCTest

final class ProfileAndHoleTests: XCTestCase {
    func testExplodedViewLayoutWireValidationAndLegacyManifest() throws {
        typealias Group = ExplodedViewLayout.Group
        var manifest = PartManifest(occt: geometry.version)
        let oldData = try JSONEncoder().encode(manifest)
        XCTAssertNil(try JSONDecoder().decode(PartManifest.self, from: oldData).explodedView)
        let first = CADID(), second = CADID()
        let group = try Group(name: "  Carrier  ", bodyIDs: [first, second], direction: SIMD3(-3, 4, 0), distance: 50)
        let layout = try ExplodedViewLayout(groups: [group])
        manifest.explodedView = layout
        XCTAssertEqual(group.name, "Carrier")
        XCTAssertEqual(layout.offsets, [first: SIMD3(-30, 40, 0), second: SIMD3(-30, 40, 0)])

        let encoded = try JSONEncoder().encode(manifest)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let exploded = try XCTUnwrap(wire["explodedView"] as? [String: Any])
        let groups = try XCTUnwrap(exploded["groups"] as? [[String: Any]])
        XCTAssertEqual(groups[0]["bodyIds"] as? [String], [first.description, second.description])
        XCTAssertEqual(groups[0]["direction"] as? [Double], [-3, 4, 0])
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: encoded), manifest)

        func decodeReplacing(_ key: String, with value: Any) throws -> PartManifest {
            var invalid = wire, record = groups[0]
            record[key] = value
            invalid["explodedView"] = ["groups": [record]]
            return try JSONDecoder().decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: invalid))
        }
        XCTAssertThrowsError(try decodeReplacing("direction", with: [0, 1]))
        XCTAssertThrowsError(try decodeReplacing("direction", with: [0, 0, 0]))
        XCTAssertThrowsError(try decodeReplacing("distance", with: -1))
        XCTAssertThrowsError(try decodeReplacing("name", with: "Bad\nName"))
        XCTAssertThrowsError(try decodeReplacing("bodyIds", with: [first.description, first.description]))
        XCTAssertThrowsError(try decodeReplacing("bodyIds", with: [manifest.documentId.description]))
        let duplicateMember = try Group(name: "Duplicate member", bodyIDs: [second], direction: SIMD3(1, 0, 0), distance: 1)
        XCTAssertThrowsError(try ExplodedViewLayout(groups: [group, duplicateMember]))
        let duplicateID = try Group(id: group.id, name: "Duplicate ID", bodyIDs: [CADID()],
                                    direction: SIMD3(1, 0, 0), distance: 0)
        XCTAssertThrowsError(try ExplodedViewLayout(groups: [group, duplicateID]))
        XCTAssertThrowsError(try Group(name: "Blank direction", bodyIDs: [first], direction: SIMD3(.infinity, 0, 0), distance: 1))
        XCTAssertThrowsError(try Group(name: "Bad distance", bodyIDs: [first], direction: SIMD3(0, 1, 0), distance: .nan))
        let large = try Group(name: "Large direction", bodyIDs: [first],
                              direction: SIMD3(.greatestFiniteMagnitude, .greatestFiniteMagnitude, 0), distance: 10)
        XCTAssertEqual(simd_length(large.offset), 10, accuracy: 1e-12)
        let small = try Group(name: "Small direction", bodyIDs: [second],
                              direction: SIMD3(0, .leastNonzeroMagnitude, 0), distance: 10)
        XCTAssertEqual(small.offset, SIMD3(0, 10, 0))
        manifest.explodedView = try ExplodedViewLayout(groups: [])
        XCTAssertNil(manifest.explodedView)
        let cleared = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)) as? [String: Any]
        XCTAssertNil(cleared?["explodedView"])
    }

    @MainActor func testExplodedViewLayoutReopensAndUndoesWithoutChangingAssembledGeometry() async throws {
        let (history, first, _) = try await makeStockHistory(size: Point2(20, 15), thickness: 5)
        let (_, extrusion) = try await makeStock(in: history, size: Point2(15, 8), origin: Point2(27, 2), thickness: 3)
        let second = try bodyFor(extrusion.id, in: history), baseline = history.current, missing = CADID()
        let fixed = try ExplodedViewLayout.Group(name: "Housing", bodyIDs: [first.id], direction: SIMD3(0, 0, 1), distance: 0)
        let moved = try ExplodedViewLayout.Group(name: "Carrier", bodyIDs: [second.id, missing],
                                                 direction: SIMD3(0, -2, 0), distance: 50)
        let layout = try ExplodedViewLayout(groups: [fixed, moved])
        let clearance = try await geometry.clearance(between: first.scene.solid, and: second.scene.solid)
        XCTAssertEqual(clearance.distance, 7, accuracy: 1e-8)

        XCTAssertTrue(try history.saveExplodedView(layout)); XCTAssertFalse(try history.saveExplodedView(layout))
        XCTAssertEqual(history.current.package.manifest.revision, baseline.package.manifest.revision + 1)
        XCTAssertEqual(history.current.package.manifest.features, baseline.package.manifest.features)
        XCTAssertEqual(history.current.package.manifest.bodies, baseline.package.manifest.bodies)
        XCTAssertEqual(history.current.package.geometry, baseline.package.geometry)
        XCTAssertEqual(history.current.active, baseline.active)
        XCTAssertTrue(history.current.versions[first.version]?.scene.solid === first.scene.solid)
        XCTAssertTrue(history.current.versions[second.version]?.scene.solid === second.scene.solid)
        XCTAssertEqual(history.current.versions[second.version]?.scene.mesh.id, second.scene.mesh.id)

        history.undo()
        XCTAssertNil(history.current.package.manifest.explodedView)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.explodedView, layout)
        XCTAssertEqual(history.current.package.manifest.explodedView?.offsets[second.id], SIMD3(0, -50, 0))
        XCTAssertEqual(history.current.package.manifest.explodedView?.offsets[first.id], .zero)

        let reopened = try await roundTrip(history, named: "Exploded Assembly.maccad")
        XCTAssertEqual(reopened.package.manifest.explodedView, layout)
        XCTAssertEqual(reopened.package.manifest.features, baseline.package.manifest.features)
        XCTAssertEqual(reopened.active, baseline.active)
        let reopenedFirst = try XCTUnwrap(reopened.versions[first.version])
        let reopenedSecond = try XCTUnwrap(reopened.versions[second.version])
        let reopenedClearance = try await geometry.clearance(between: reopenedFirst.scene.solid, and: reopenedSecond.scene.solid)
        XCTAssertEqual(reopenedClearance.distance, clearance.distance, accuracy: 1e-8)
        XCTAssertEqual(reopenedFirst.scene.properties.volume, first.scene.properties.volume, accuracy: 1e-8)
        XCTAssertEqual(reopenedSecond.scene.properties.minimum, second.scene.properties.minimum)
        XCTAssertEqual(reopenedSecond.scene.properties.maximum, second.scene.properties.maximum)

        history.open(reopened)
        let suppression = try await prepareFeatureEdit(extrusion.id, in: history, deletingOrSuppressing: extrusion.id) {
            $0.enabled = false
        }
        try history.commit(suppression)
        XCTAssertNil(history.current.active[second.id])
        XCTAssertEqual(history.current.package.manifest.explodedView, layout)
        let suppressed = try await roundTrip(history, named: "Suppressed Assembly.maccad")
        XCTAssertNil(suppressed.active[second.id])
        XCTAssertEqual(suppressed.package.manifest.explodedView?.groups[1].bodyIDs, [second.id, missing])
        history.undo()
        XCTAssertEqual(history.current.active[second.id], second.version)
        XCTAssertTrue(try history.saveExplodedView(nil))
        XCTAssertFalse(try history.saveExplodedView(ExplodedViewLayout(groups: [])))
        XCTAssertNil(history.current.package.manifest.explodedView)
    }

    @MainActor func testPlacedComponentDrawingUsesWorldSectionAndRetainsLocalHoleCallout() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let face = try await stock.topFace(at: 5, geometry: geometry)
        let center = SIMD3<Double>(6, 3, 5), offset = center - face.frame.origin
        let parameters = try HoleParameters(frame: face.frame,
                                            center: Point2(simd_dot(offset, face.frame.xDirection), simd_dot(offset, face.frame.yDirection)),
                                            diameter: 2, depth: .throughAll)
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, face.key)])
        try await append(hole, to: history)
        let placement = ComponentPlacement(translation: SIMD3(40, 20, 2), rotation: SIMD3(0, 0, .pi / 2))
        try history.commit(await history.prepareComponentPlacement(nil, placement: placement))

        let sheet = try await ShopDrawingSheet.prepare(forBodyID: stock.id, sectionPosition: .coordinate(4),
                                                       in: history.current, geometry: geometry)
        assertDistance(sheet.origin, SIMD3<Double>(35, 30, 4.5), accuracy: 1e-7)
        assertDistance(sheet.size, SIMD3<Double>(10, 20, 5), accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(sheet.sectionCoordinate), 4, accuracy: 1e-7); XCTAssertNotNil(sheet.sectionMesh)
        let callout = try XCTUnwrap(sheet.holes.first { $0.id == hole.id })
        XCTAssertNil(callout.issue)
        assertDistance(try XCTUnwrap(callout.anchors.first), SIMD3<Double>(37, 26, 7), accuracy: 1e-7)
        XCTAssertTrue(callout.isEndOn(in: .top))
        let pdf = try ShopDrawingPDF.render(sheet)
        XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
        XCTAssertEqual(PDFDocument(data: pdf.data)?.pageCount, 1)
    }

    @MainActor func testSectionChangesInsideAPlacedComponentSurviveClosingTheEditor() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let placement = ComponentPlacement(translation: SIMD3(40, 20, 2), rotation: SIMD3(0, 0, .pi / 2))
        try history.commit(await history.prepareComponentPlacement(nil, placement: placement))
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let pose = document.part.package.manifest.componentPlacement(nil).rigidPose
        document.selectBody(stock.id)
        document.beginCommand(.transform)
        XCTAssertNotNil(document.command); XCTAssertNil(document.viewportSection)
        document.showSection(true)
        let local = try XCTUnwrap(document.viewportSection)
        document.cancelEditing()
        let world = try XCTUnwrap(document.viewportSection, "The section was opened during the edit.")
        assertDistance(world.origin, pose.point(local.origin), accuracy: 1e-7)
        assertDistance(world.normal, pose.rotation.act(local.normal), accuracy: 1e-7)

        document.selectBody(stock.id)
        document.beginCommand(.transform)
        document.cancelEditing()
        XCTAssertEqual(document.viewportSection, world, "An untouched section returns exactly.")
        document.selectBody(stock.id)
        document.beginCommand(.transform)
        document.showSection(false)
        document.cancelEditing()
        XCTAssertNil(document.viewportSection)
    }

    @MainActor func testProjectedEdgeMenuLabelsMatchTheUnhintedLookup() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.showSketch()
        document.beginSketchProjection()
        let options = document.sketchProjectionEdgeOptions(for: stock.version)
        XCTAssertFalse(options.isEmpty)
        for pick in options {
            XCTAssertNotNil(pick.meshOrdinal)
            XCTAssertEqual(document.sketchProjectionSourceLabel(pick), document.projectedEdgeLabel(pick.version, key: pick.key))
        }
    }

    @MainActor func testComponentProjectionReplaysWorldLinksAndPreservesLegacyDesignLinks() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let (create, owner) = try await history.prepareCreateComponent(name: "Layout")
        try history.commit(create)
        var edge: (key: String, curve: Curve)?
        for item in stock.scene.mesh.edges where item.isStraight {
            guard let key = stock.scene.mesh.edgeReferences[item.key],
                  case .line(let start, let end) = try await geometry.projectionGeometry(ofEdge: key, on: stock.scene.solid),
                  abs((end - start).z) < 1e-8 else { continue }
            edge = (key, .line(Point2(start.x, start.y), Point2(end.x, end.y)))
            break
        }
        let source = try XCTUnwrap(edge)
        func makeProjection(_ name: String, inWorldSpace: Bool) throws -> (Feature, CADID) {
            let entity = CADID()
            var draft = SketchDraft()
            try SketchProjection.add(source.curve, id: entity, to: &draft, construction: true)
            var parameters = SketchParameters(frame: SketchFrame(.xy), draft: draft)
            if inWorldSpace { parameters.worldProjectedEdgeIDs = [entity] }
            return (Feature(.sketch(parameters), inputs: [.datum(.xy), .projectedEdge(stock.version, source.key, entity)],
                            name: name, componentID: owner), entity)
        }
        let (world, worldEdge) = try makeProjection("Placed outline", inWorldSpace: true)
        let (legacy, legacyEdge) = try makeProjection("Design outline", inWorldSpace: false)
        try await append([world, legacy], to: history)
        let candidate = try await history.prepareComponentPlacement(nil, placement: .init(translation: SIMD3(12, 5, 0)))
        try history.commit(candidate)
        let reopened = try await roundTrip(history, named: "Placed Projection.maccad")
        let worldCurve = try XCTUnwrap(reopened.sketches[world.id]?.solution.sketch.entities.first { $0.id == worldEdge }?.curve)
        let legacyCurve = try XCTUnwrap(reopened.sketches[legacy.id]?.solution.sketch.entities.first { $0.id == legacyEdge }?.curve)
        guard case .line(let start, let end) = source.curve, case .line(let placedStart, let placedEnd) = worldCurve,
              case .line(let legacyStart, let legacyEnd) = legacyCurve else {
            XCTFail("The source and both projected curves should remain lines.")
            return
        }
        assertDistance(placedStart, start + Point2(12, 5))
        assertDistance(placedEnd, end + Point2(12, 5))
        assertDistance(legacyStart, start)
        assertDistance(legacyEnd, end)
    }

    @MainActor func testComponentPlacementRejectsAnObliqueCircularProjectionBeforeApply() async throws {
        let history = makeHistory()
        let profile = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 4))]))
        let extrusion = Feature.extrude(profile.id, distance: 5)
        try await append([profile, extrusion], to: history)
        let stock = try bodyFor(extrusion.id, in: history)
        let (create, owner) = try await history.prepareCreateComponent(name: "Layout")
        try history.commit(create)
        let ring = try XCTUnwrap(stock.scene.mesh.circularEdges.first)
        let key = try XCTUnwrap(stock.scene.mesh.edgeReferences[ring.key])
        let ringGeometry = try await geometry.projectionGeometry(ofEdge: key, on: stock.scene.solid)
        let curve = try SketchProjection.curve(ringGeometry, in: SketchFrame(.xy), coordinateSpace: .datum)
        let entity = CADID()
        var draft = SketchDraft()
        try SketchProjection.add(curve, id: entity, to: &draft, construction: true)
        var parameters = SketchParameters(frame: SketchFrame(.xy), draft: draft)
        parameters.worldProjectedEdgeIDs = [entity]
        let link = Feature(.sketch(parameters), inputs: [.datum(.xy), .projectedEdge(stock.version, key, entity)],
                           name: "Circular projection", componentID: owner)
        try await append(link, to: history)
        let manifest = history.current.package.manifest

        do {
            _ = try await history.prepareComponentPlacement(nil, placement: .init(rotation: SIMD3(.pi / 2, 0, 0)))
            XCTFail("The oblique circular projection should reject the candidate.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Circular projection"), error.localizedDescription)
        }
        XCTAssertEqual(history.current.package.manifest, manifest)
        XCTAssertEqual(history.current.states[link.id], .valid)
    }

    func testShopDrawingManifestPreservesMissingBodiesAndRejectsInvalidLayouts() throws {
        let manifest = PartManifest(occt: geometry.version), encoded = try JSONEncoder().encode(manifest)
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(base["shopDrawings"])
        XCTAssertTrue(try JSONDecoder().decode(PartManifest.self, from: encoded).shopDrawings.isEmpty)

        func record(_ id: CADID, fraction: Double = 0.25) -> [String: Any] {
            ["bodyId": id.description, "sectionFraction": fraction]
        }
        func decode(_ drawings: [[String: Any]]) throws -> PartManifest {
            var wire = base
            wire["shopDrawings"] = drawings
            return try JSONDecoder().decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: wire))
        }

        let missing = CADID(), saved = try decode([record(missing)])
        XCTAssertEqual(saved.shopDrawings, [try ShopDrawingSettings(bodyID: missing, sectionFraction: 0.25)])
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(saved)), saved)
        let legacy = try XCTUnwrap(saved.shopDrawings.first)
        XCTAssertEqual(legacy.sectionAxis, .z); XCTAssertFalse(legacy.sectionReversed)
        XCTAssertFalse(legacy.holeDimensionGuides); XCTAssertTrue(legacy.dimensions.isEmpty)
        XCTAssertEqual(legacy.sectionPosition, .fraction(0.25))
        let legacyWire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertEqual(Set(legacyWire.keys), ["bodyId", "sectionFraction"])

        let fixedBody = CADID()
        for coordinate in [-7.125, 0, 100_000.0] {
            let absolute = try ShopDrawingSettings(bodyID: fixedBody, sectionPosition: .coordinate(coordinate),
                                                    sectionAxis: .x, sectionReversed: true)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(absolute)) as? [String: Any])
            XCTAssertEqual(Set(wire.keys), ["bodyId", "sectionCoordinate", "sectionAxis", "sectionReversed"])
            XCTAssertEqual(wire["sectionCoordinate"] as? Double, coordinate)
            XCTAssertEqual(try decode([record(missing), wire]).shopDrawings, [legacy, absolute])
        }
        for invalid: [String: Any] in [
            ["bodyId": missing.description],
            ["bodyId": missing.description, "sectionFraction": 0.25, "sectionCoordinate": 0],
            ["bodyId": missing.description, "sectionFraction": 0.25, "sectionCoordinate": NSNull()],
            ["bodyId": missing.description, "sectionCoordinate": NSNull()],
            ["bodyId": missing.description, "sectionCoordinate": "0"],
            ["bodyId": missing.description, "sectionCoordinate": -100_000.001]
        ] {
            XCTAssertThrowsError(try decode([invalid]))
        }
        for coordinate in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try ShopDrawingSettings(bodyID: missing, sectionPosition: .coordinate(coordinate)))
        }

        for (axis, plane, index, reversed): (ShopDrawingSettings.SectionAxis, String, Int, Bool) in [
            (.x, "YZ", 0, true), (.y, "XZ", 1, false), (.z, "XY", 2, true)
        ] {
            XCTAssertEqual(axis.planeLabel, plane); XCTAssertEqual(axis.index, index)
            let oriented = try ShopDrawingSettings(bodyID: missing, sectionFraction: 0.25,
                                                   sectionAxis: axis, sectionReversed: reversed)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(oriented)) as? [String: Any])
            XCTAssertEqual(wire["sectionAxis"] as? String, axis == .z ? nil : axis.rawValue)
            XCTAssertEqual(wire["sectionReversed"] as? Bool, reversed ? true : nil)
            XCTAssertEqual(try decode([wire]).shopDrawings, [oriented])
        }
        var invalidAxis = record(missing)
        invalidAxis["sectionAxis"] = "oblique"
        XCTAssertThrowsError(try decode([invalidAxis]))
        var invalidDirection = record(missing)
        invalidDirection["sectionReversed"] = "reverse"
        XCTAssertThrowsError(try decode([invalidDirection]))
        XCTAssertThrowsError(try decode([record(missing, fraction: 1)]))
        XCTAssertThrowsError(try decode([record(missing), record(missing)]))
        XCTAssertThrowsError(try decode([record(manifest.documentId)]))
        XCTAssertThrowsError(try decode((0...ShopDrawingSettings.maximumCount).map { _ in record(CADID()) }))
    }

    func testShopDrawingPocketDimensionWireAndValidation() throws {
        typealias Pocket = ShopDrawingPocketDimension
        let body = CADID(), cut = CADID(), edge = CADID(), legacy = try ShopDrawingSettings(bodyID: body)
        let encoder = JSONEncoder(), decoder = JSONDecoder(), legacyData = try encoder.encode(legacy)
        let legacyWire = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        XCTAssertNil(legacyWire["pocketDimensions"])
        XCTAssertTrue(try decoder.decode(ShopDrawingSettings.self, from: legacyData).pocketDimensions.isEmpty)

        let tolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.12, lower: 0.05)
        let width = try Pocket(view: .top, kind: .width, cutID: cut, edgeID: edge, tolerance: tolerance)
        let depth = try Pocket(view: .right, kind: .depth, cutID: cut)
        let settings = try ShopDrawingSettings(bodyID: body, pocketDimensions: [width, depth])
        let encoded = try encoder.encode(settings)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let definitions = try XCTUnwrap(wire["pocketDimensions"] as? [[String: Any]])
        XCTAssertEqual(Set(definitions[0].keys), ["id", "view", "kind", "cutId", "edgeId", "tolerance"])
        XCTAssertEqual(definitions[0]["cutId"] as? String, cut.description)
        XCTAssertEqual(definitions[0]["edgeId"] as? String, edge.description)
        XCTAssertEqual(definitions[0]["tolerance"] as? [String: Double], ["upper": 0.12, "lower": 0.05])
        XCTAssertEqual(Set(definitions[1].keys), ["id", "view", "kind", "cutId"])
        XCTAssertEqual(try decoder.decode(ShopDrawingSettings.self, from: encoded), settings)

        func decode(_ definitions: Any) throws -> ShopDrawingSettings {
            var wire = legacyWire
            wire["pocketDimensions"] = definitions
            return try decoder.decode(ShopDrawingSettings.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        var missingEdge = definitions[0]
        missingEdge.removeValue(forKey: "edgeId")
        XCTAssertThrowsError(try decode([missingEdge]))
        var depthWithEdge = definitions[1]
        depthWithEdge["edgeId"] = edge.description
        XCTAssertThrowsError(try decode([depthWithEdge]))
        depthWithEdge["edgeId"] = NSNull()
        XCTAssertThrowsError(try decode([depthWithEdge]))
        for (key, value): (String, Any) in [("cutId", "invalid"), ("view", "section"), ("kind", "length"),
                                             ("tolerance", ["upper": -0.5, "lower": 0.5]), ("extra", true)] {
            var invalid = definitions[0]
            invalid[key] = value
            XCTAssertThrowsError(try decode([invalid]), key)
        }
        XCTAssertThrowsError(try decode(NSNull())); XCTAssertThrowsError(try decode([definitions[0], definitions[0]]))
        let empty = try decode([] as [[String: Any]])
        XCTAssertEqual(empty, legacy)
        let emptyWire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(empty)) as? [String: Any])
        XCTAssertNil(emptyWire["pocketDimensions"])

        let oversized = try (0...ShopDrawingSettings.maximumPocketDimensionCount).map { _ in
            try Pocket(view: .front, kind: .depth, cutID: cut)
        }
        XCTAssertThrowsError(try ShopDrawingSettings(bodyID: body, pocketDimensions: oversized))
        let hole = try ShopDrawingDimension(id: width.id, view: .top, kind: .fromLeft,
                                             first: ShopDrawingHoleCenter(featureID: CADID(), position: .seed))
        XCTAssertThrowsError(try ShopDrawingSettings(bodyID: body, dimensions: [hole], pocketDimensions: [width]))
    }

    @MainActor func testShopDrawingPocketDimensionsReopenWithStableReferencesAndUndo() async throws {
        let (history, first, _) = try await makeStockHistory(size: Point2(30, 24), thickness: 10)
        let (_, secondExtrusion) = try await makeStock(in: history, origin: Point2(40, 0), thickness: 6)
        let second = try bodyFor(secondExtrusion.id, in: history)
        var draft = SketchDraft()
        let edges = try draft.rectangle(Point2(6, 5), Point2(16, 12)), edge = try XCTUnwrap(edges.sorted().first)
        let profile = Feature.sketch(draft, offset: 10, name: "Pocket Profile")
        let cut = Feature.extrude(profile.id, distance: 3, direction: .reverse, mode: .cut,
                                  extraInputs: [.target(first.version)], name: "Blind Pocket")
        try await append([profile, cut], to: history)
        assertValid(history.current, cut.id)
        let pocketBody = try bodyFor(cut.id, in: history)
        XCTAssertEqual(pocketBody.id, first.id)
        XCTAssertEqual(pocketBody.scene.properties.volume, 6990, accuracy: 1e-7)

        let width = try ShopDrawingPocketDimension(view: .top, kind: .width, cutID: cut.id, edgeID: edge,
                                                   tolerance: .init(upper: 0.08, lower: 0.04))
        let depth = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: cut.id)
        let other = try ShopDrawingSettings(bodyID: second.id, sectionFraction: 0.25)
        let measured = try ShopDrawingSettings(bodyID: first.id, sectionFraction: 0.7, pocketDimensions: [width, depth])
        XCTAssertTrue(try history.saveShopDrawing(other))
        let revision = history.current.package.manifest.revision
        XCTAssertTrue(try history.saveShopDrawing(measured)); XCTAssertFalse(try history.saveShopDrawing(measured))
        XCTAssertEqual(history.current.package.manifest.revision, revision + 1)
        XCTAssertTrue(try bodyFor(cut.id, in: history).scene.solid === pocketBody.scene.solid)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [other])
        history.redo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [other, measured])

        let suppression = try await prepareFeatureEdit(cut.id, in: history, deletingOrSuppressing: cut.id) { $0.enabled = false }
        try history.commit(suppression)
        let reopened = try await roundTrip(history, named: "Saved Pocket Drawing.maccad")
        XCTAssertEqual(reopened.active[first.id], first.version); XCTAssertNotNil(reopened.active[second.id])
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [other, measured])
        history.open(reopened)
        try await editFeature(cut.id, in: history) { $0.enabled = true }
        assertValid(history.current, cut.id)
        XCTAssertEqual(history.current.active[first.id], pocketBody.version)
        let retained = try XCTUnwrap(history.current.package.manifest.shopDrawings.first { $0.bodyID == first.id })
        XCTAssertEqual(retained.pocketDimensions, [width, depth])
    }

    func testShopDrawingDetailWireValidationAndLegacyDefault() throws {
        typealias Detail = ShopDrawingSettings.DetailView
        let body = CADID(), encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = try ShopDrawingSettings(bodyID: body), legacyData = try encoder.encode(legacy)
        let legacyRecord = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        XCTAssertNil(legacyRecord["detailView"])
        XCTAssertNil(try decoder.decode(ShopDrawingSettings.self, from: legacyData).detailView)

        for (view, magnification) in zip(ShopDrawingDimension.View.allCases, Detail.Magnification.allCases) {
            let detail = try Detail(view: view, centerX: 0, centerY: 1, magnification: magnification)
            let settings = try ShopDrawingSettings(bodyID: body, detailView: detail)
            let encoded = try encoder.encode(settings)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let record = try XCTUnwrap(wire["detailView"] as? [String: Any])
            XCTAssertEqual(Set(record.keys), ["view", "centerX", "centerY", "magnification"])
            XCTAssertEqual(record["view"] as? String, view.rawValue); XCTAssertEqual(record["centerX"] as? Double, 0)
            XCTAssertEqual(record["centerY"] as? Double, 1)
            XCTAssertEqual(record["magnification"] as? Int, magnification.rawValue)
            XCTAssertEqual(try decoder.decode(ShopDrawingSettings.self, from: encoded), settings)
        }

        let record: [String: Any] = ["view": "front", "centerX": 0.25, "centerY": 0.8, "magnification": 3]
        func decode(detail: Any) throws -> ShopDrawingSettings {
            var wire = legacyRecord
            wire["detailView"] = detail
            return try decoder.decode(ShopDrawingSettings.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        XCTAssertThrowsError(try decode(detail: NSNull()))
        XCTAssertThrowsError(try decode(detail: ["view": "front", "centerX": 0.5, "magnification": 3]))
        for (key, value): (String, Any) in [("view", "section"), ("centerX", -0.01), ("centerY", 1.01),
                                             ("centerY", "0.8"), ("magnification", 5), ("extra", true)] {
            var invalid = record
            invalid[key] = value
            XCTAssertThrowsError(try decode(detail: invalid), key)
        }
        for invalid in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try Detail(view: .right, centerX: invalid, centerY: 0.5, magnification: .two))
            XCTAssertThrowsError(try Detail(view: .right, centerX: 0.5, centerY: invalid, magnification: .two))
        }
    }

    @MainActor func testShopDrawingDetailReopensAndUndoesByBodyIdentity() async throws {
        typealias Detail = ShopDrawingSettings.DetailView
        let (history, first, firstExtrusion) = try await makeStockHistory(size: Point2(30, 20), thickness: 12)
        let (_, secondExtrusion) = try await makeStock(in: history, origin: Point2(40, 10), thickness: 5)
        let second = try bodyFor(secondExtrusion.id, in: history)
        let height = try DocumentParameter(name: "stock_height", kind: .length, formula: ParameterFormula("12 mm", unit: .mm))
        try await setParameters([height], in: history)

        let baseline = history.current
        let firstDetail = try Detail(view: .top, centerX: 0.35, centerY: 0.9, magnification: .three)
        let secondDetail = try Detail(view: .right, centerX: 0.8, centerY: 0.1, magnification: .four)
        let section = try ParameterFormula("stock_height / 2", unit: .mm)
        let firstLayout = try ShopDrawingSettings(bodyID: first.id, sectionPosition: .coordinateFormula(section),
                                                 detailView: firstDetail)
        let secondLayout = try ShopDrawingSettings(bodyID: second.id, sectionFraction: 0.3, detailView: secondDetail)
        XCTAssertTrue(try history.saveShopDrawing(firstLayout))
        XCTAssertFalse(try history.saveShopDrawing(firstLayout))
        XCTAssertTrue(try history.saveShopDrawing(secondLayout))
        XCTAssertFalse(try history.saveShopDrawing(secondLayout))
        XCTAssertEqual(history.current.package.manifest.revision, baseline.package.manifest.revision + 2)
        XCTAssertEqual(history.current.active, baseline.active)
        XCTAssertTrue(history.current.versions[first.version]?.scene.solid === baseline.versions[first.version]?.scene.solid)
        let expectedSection = try section.bindingParameters(to: baseline.package.manifest.parameterIDsByName)
        let expectedFirst = try ShopDrawingSettings(bodyID: first.id, sectionPosition: .coordinateFormula(expectedSection),
                                                   detailView: firstDetail)
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [expectedFirst, secondLayout])

        history.undo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [expectedFirst])
        history.redo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [expectedFirst, secondLayout])

        try await edit(history) { try $0.manifest.renameParameter("stock_height", to: "plate_height") }
        let renamed = try XCTUnwrap(history.current.package.manifest.shopDrawings.first)
        XCTAssertEqual(renamed.bodyID, first.id); XCTAssertEqual(renamed.detailView, firstDetail)
        let expectedRenamed = try ParameterFormula("plate_height / 2", unit: .mm)
            .bindingParameters(to: history.current.package.manifest.parameterIDsByName)
        XCTAssertEqual(renamed.sectionPosition, .coordinateFormula(expectedRenamed))

        let suppression = try await prepareFeatureEdit(firstExtrusion.id, in: history, deletingOrSuppressing: firstExtrusion.id) {
            $0.enabled = false
        }
        try history.commit(suppression)
        let reopened = try await roundTrip(history, named: "Saved Detail Views.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [renamed, secondLayout])
        XCTAssertNil(reopened.active[first.id]); XCTAssertNotNil(reopened.active[second.id])
        history.open(reopened)
        try await editFeature(firstExtrusion.id, in: history) { $0.enabled = true }
        XCTAssertEqual(history.current.active[first.id], first.version)
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [renamed, secondLayout])
    }

    func testShopDrawingHoleDimensionWirePreservesAuthoredPositions() throws {
        let body = CADID(), feature = CADID(), entity = CADID()
        let seed = ShopDrawingHoleCenter(featureID: feature, position: .seed)
        let grid = ShopDrawingHoleCenter(featureID: feature, position: .rectangular(row: 2, column: 3))
        let circle = ShopDrawingHoleCenter(featureID: feature, position: .circular(instance: 4))
        let sketch = ShopDrawingHoleCenter(featureID: CADID(), position: .sketchCenter(entity))
        let dimensions = [
            try ShopDrawingDimension(view: .top, kind: .fromLeft, first: seed),
            try ShopDrawingDimension(view: .front, kind: .fromBottom, first: grid),
            try ShopDrawingDimension(view: .right, kind: .centerSpacing, first: circle, second: sketch),
            try ShopDrawingDimension(view: .top, kind: .fromRight, first: circle),
            try ShopDrawingDimension(view: .right, kind: .fromTop, first: sketch)
        ]
        let layout = try ShopDrawingSettings(bodyID: body, holeDimensionGuides: true, dimensions: dimensions)
        let encoded = try JSONEncoder().encode(layout)
        let layoutObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(layoutObject["holeDimensionGuides"] as? Bool, true)
        let records = try XCTUnwrap(layoutObject["dimensions"] as? [[String: Any]])
        func position(in record: [String: Any], endpoint: String = "first") throws -> [String: Any] {
            let reference = try XCTUnwrap(record[endpoint] as? [String: Any])
            return try XCTUnwrap(reference["position"] as? [String: Any])
        }
        XCTAssertEqual(try position(in: records[0])["kind"] as? String, "seed"); XCTAssertNil(records[0]["second"])
        XCTAssertEqual(try position(in: records[1])["row"] as? Int, 2)
        XCTAssertEqual(try position(in: records[1])["column"] as? Int, 3)
        XCTAssertEqual(try position(in: records[2])["instance"] as? Int, 4)
        XCTAssertEqual(try position(in: records[2], endpoint: "second")["entityId"] as? String, entity.description)
        XCTAssertEqual(records[3]["kind"] as? String, "fromRight"); XCTAssertNil(records[3]["second"])
        XCTAssertEqual(records[4]["kind"] as? String, "fromTop"); XCTAssertNil(records[4]["second"])
        XCTAssertEqual(try JSONDecoder().decode(ShopDrawingSettings.self, from: encoded), layout)
        var invalidGuides = layoutObject
        invalidGuides["holeDimensionGuides"] = "on"
        XCTAssertThrowsError(try JSONDecoder().decode(ShopDrawingSettings.self,
                                                      from: JSONSerialization.data(withJSONObject: invalidGuides)))

        func decode(_ dimensions: [[String: Any]]) throws -> ShopDrawingSettings {
            var wire = layoutObject
            wire["dimensions"] = dimensions
            return try JSONDecoder().decode(ShopDrawingSettings.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        var missingEndpoint = records[2]
        missingEndpoint.removeValue(forKey: "second")
        XCTAssertThrowsError(try decode([missingEndpoint]))
        var invalidEndpoint = try XCTUnwrap(records[2]["first"] as? [String: Any])
        invalidEndpoint["position"] = ["kind": "circular", "instance": 0]
        var invalidCenter = records[2]
        invalidCenter["first"] = invalidEndpoint
        XCTAssertThrowsError(try decode([invalidCenter]))
        var nullEndpoint = records[0]
        nullEndpoint["second"] = NSNull()
        XCTAssertThrowsError(try decode([nullEndpoint])); XCTAssertThrowsError(try decode([records[0], records[0]]))

        let oversized = try (0...ShopDrawingSettings.maximumDimensionCount).map { _ in
            try ShopDrawingDimension(view: .top, kind: .fromLeft, first: seed)
        }
        XCTAssertThrowsError(try ShopDrawingSettings(bodyID: body, dimensions: oversized))
        XCTAssertThrowsError(try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: seed, second: seed))
        for kind: ShopDrawingDimension.Kind in [.fromLeft, .fromRight, .fromBottom, .fromTop] {
            XCTAssertThrowsError(try ShopDrawingDimension(view: .top, kind: kind, first: grid, second: sketch))
        }
    }

    func testShopDrawingSectionFormulaWireKeepsItsAuthoringUnitAndPositionExclusivity() throws {
        let body = CADID()
        let formula = try ParameterFormula("stock_height / 2 - 0.125", unit: .inch, locale: Locale(identifier: "en_US_POSIX"))
        let layout = try ShopDrawingSettings(bodyID: body, sectionPosition: .coordinateFormula(formula),
                                             sectionAxis: .y, sectionReversed: true)
        let encoded = try JSONEncoder().encode(layout)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(wire.keys), ["bodyId", "sectionFormula", "sectionAxis", "sectionReversed"])
        let section = try XCTUnwrap(wire["sectionFormula"] as? [String: Any])
        XCTAssertEqual(section["text"] as? String, formula.text)
        XCTAssertEqual(section["lengthUnit"] as? String, "in")
        XCTAssertEqual(try JSONDecoder().decode(ShopDrawingSettings.self, from: encoded), layout)

        func decode(overriding fields: [String: Any]) throws -> ShopDrawingSettings {
            let merged = wire.merging(fields) { _, replacement in replacement }
            return try JSONDecoder().decode(ShopDrawingSettings.self, from: JSONSerialization.data(withJSONObject: merged))
        }
        XCTAssertThrowsError(try decode(overriding: ["sectionFraction": 0.5]))
        XCTAssertThrowsError(try decode(overriding: ["sectionCoordinate": 3.175]))
        XCTAssertThrowsError(try decode(overriding: ["sectionFormula": NSNull(), "sectionCoordinate": 3.175]))
        XCTAssertThrowsError(try decode(overriding: ["sectionFormula": ["text": formula.text]]))
        XCTAssertThrowsError(try decode(overriding: ["sectionFormula": ["text": formula.text, "lengthUnit": "degrees"]]))
    }

    func testShopDrawingHoleDimensionWirePreservesJoinedBodyCopyPaths() throws {
        let source = CADID(), hole = CADID(), pattern = CADID(), mirror = CADID()
        let original = ShopDrawingHoleCenter(featureID: hole, position: .seed)
        let patternCopy = ShopDrawingHoleCenter.Copy(featureID: pattern, key: "pattern/\(source)/rectangular/0/1")
        let mirrorCopy = ShopDrawingHoleCenter.Copy(featureID: mirror, key: "mirror/\(source)")
        let patterned = ShopDrawingHoleCenter(featureID: hole, position: .seed, copies: [patternCopy])
        let mirrored = ShopDrawingHoleCenter(featureID: hole, position: .seed, copies: [patternCopy, mirrorCopy])
        let dimension = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: patterned, second: mirrored)
        let encoder = JSONEncoder(), decoder = JSONDecoder()

        let originalData = try encoder.encode(original)
        let originalWire = try XCTUnwrap(JSONSerialization.jsonObject(with: originalData) as? [String: Any])
        XCTAssertEqual(Set(originalWire.keys), ["featureId", "position"])
        XCTAssertEqual(try decoder.decode(ShopDrawingHoleCenter.self, from: originalData).copies, [])

        let encoded = try encoder.encode(dimension)
        XCTAssertEqual(try decoder.decode(ShopDrawingDimension.self, from: encoded), dimension)
        let joinedWire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(mirrored)) as? [String: Any])
        let steps = try XCTUnwrap(joinedWire["copies"] as? [[String: String]])
        XCTAssertEqual(steps, [["featureId": pattern.description, "key": patternCopy.key],
                               ["featureId": mirror.description, "key": mirrorCopy.key]])

        func decode(copies: Any) throws -> ShopDrawingHoleCenter {
            var wire = originalWire
            wire["copies"] = copies
            return try decoder.decode(ShopDrawingHoleCenter.self, from: JSONSerialization.data(withJSONObject: wire))
        }
        XCTAssertThrowsError(try decode(copies: NSNull()))
        XCTAssertThrowsError(try decode(copies: [steps[0], steps[0]]))
        XCTAssertThrowsError(try decode(copies: [["featureId": pattern.description, "key": String(repeating: "a", count: 257)]]))
    }

    @MainActor func testShopDrawingSettingsUndoAndReopenByBodyIdentity() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 14)
        let directory = try temporaryFolder(), drawingFile = directory.appendingPathComponent("Drawing Part.maccad")
        let document = try await saveAndOpenDocument(history, in: directory, named: drawingFile.lastPathComponent)
        defer { document.cancelOperations() }
        let originalSolid = try document.firstBody().scene.solid
        let baseRevision = document.part.package.manifest.revision
        let danglingCenter = ShopDrawingHoleCenter(featureID: CADID(), position: .circular(instance: 4))
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: danglingCenter)
        let settings = try ShopDrawingSettings(bodyID: stock.id, sectionFraction: 0.32,
                                               sectionAxis: .x, sectionReversed: true,
                                               holeDimensionGuides: true, dimensions: [dimension])

        XCTAssertTrue(document.saveShopDrawing(settings), document.error ?? "")
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [settings])
        XCTAssertEqual(document.part.package.manifest.revision, baseRevision + 1); XCTAssertTrue(document.dirty)
        XCTAssertTrue(try document.firstBody().scene.solid === originalSolid)
        XCTAssertTrue(document.saveShopDrawing(settings))
        XCTAssertEqual(document.part.package.manifest.revision, baseRevision + 1)
        document.undo()
        XCTAssertTrue(document.part.package.manifest.shopDrawings.isEmpty)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [settings])

        let exact = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinate(7.125),
                                            sectionAxis: .x, sectionReversed: true,
                                            holeDimensionGuides: true, dimensions: [dimension])
        let revisionBeforeExact = document.part.package.manifest.revision
        XCTAssertTrue(document.saveShopDrawing(exact), document.error ?? "")
        XCTAssertEqual(document.part.package.manifest.revision, revisionBeforeExact + 1)
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [exact])
        document.undo()
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [settings])
        document.redo()
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [exact])

        let available = try XCTUnwrap(ShopDrawingBodyOption.options(in: document, retaining: nil).first)
        XCTAssertEqual(available.id, stock.id); XCTAssertTrue(available.isAvailable)
        XCTAssertTrue(available.hasSavedLayout); XCTAssertTrue(available.matches("saved layout"))
        document.selectFeature(extrusion.id)
        document.toggleSuppressed()
        await waitForWorker(document)
        XCTAssertNil(document.part.active[stock.id])
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [exact])
        let unavailable = try XCTUnwrap(ShopDrawingBodyOption.options(in: document, retaining: stock.id).first)
        XCTAssertEqual(unavailable.id, stock.id); XCTAssertFalse(unavailable.isAvailable)
        XCTAssertTrue(unavailable.hasSavedLayout); XCTAssertTrue(unavailable.matches("unavailable"))
        XCTAssertFalse(document.saveShopDrawing(exact))
        await document.saveAndAssert(to: drawingFile)

        let reopened = try await openDocument(at: drawingFile)
        defer { reopened.cancelOperations() }
        XCTAssertNil(reopened.part.active[stock.id])
        XCTAssertEqual(reopened.part.package.manifest.shopDrawings, [exact])
        reopened.selectFeature(extrusion.id)
        reopened.toggleSuppressed()
        await waitForWorker(reopened)
        XCTAssertEqual(try reopened.firstBody().id, stock.id)
        let changed = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: settings.sectionPosition,
                                              sectionAxis: .y, dimensions: [dimension])
        XCTAssertTrue(reopened.saveShopDrawing(changed), reopened.error ?? "")
        XCTAssertEqual(reopened.part.package.manifest.shopDrawings, [changed])
    }

    func testPositionedRectanglesKeepTheirChosenAnchorThroughDimensionEdits() throws {
        let radius = 2.0, firstAnchor = Point2(21, -11), secondAnchor = Point2(-21, 17)
        for placement in [SketchDraft.RectanglePlacement.lowerLeft, .center] {
            var draft = SketchDraft()
            let rectangle = try draft.positionedRectangle(anchor: firstAnchor, placement: placement, width: 12, height: 8)
            let rounded = try draft.positionedRoundedRectangle(anchor: secondAnchor, placement: placement,
                                                                 width: 8, height: 10, radius: radius)
            let original = draft, outside = Point2(draft.coordinateSpace.coordinateLimit, 0)
            XCTAssertThrowsError(try draft.positionedRectangle(anchor: outside, placement: placement, width: 12, height: 8))
            XCTAssertThrowsError(try draft.positionedRoundedRectangle(anchor: outside, placement: placement,
                                                                     width: 8, height: 10, radius: radius))
            XCTAssertEqual(draft, original)
            func lowerLeft(_ anchor: Point2, width: Double, height: Double) -> Point2 {
                placement == .center ? anchor - Point2(width, height) / 2 : anchor
            }
            func verify(_ solution: SketchSolution, first: Point2, second: Point2,
                        width: Double, height: Double, roundedWidth: Double, roundedHeight: Double,
                        radius: Double) throws {
                XCTAssertEqual(solution.status, .fullyConstrained); XCTAssertEqual(solution.degreesOfFreedom, 0)
                XCTAssertEqual(solution.sketch.entities.map(\.id), original.entities.map(\.id))
                XCTAssertFalse(solution.sketch.entities.contains { $0.construction && $0.curve.kind == .circle })
                for (id, expectedPoint) in [(rectangle.anchor, first), (rounded.anchor, second)] {
                    let constraint = try XCTUnwrap(solution.sketch.constraints.first { $0.id == id })
                    XCTAssertEqual(constraint.kind, .fixPoint)
                    let ref = try XCTUnwrap(constraint.refs.first)
                    let actual: Point2
                    if placement == .center {
                        XCTAssertEqual(ref.role, .entity)
                        let diagonal = try XCTUnwrap(solution.sketch.entities.first { $0.id == ref.entityId })
                        XCTAssertTrue(diagonal.construction); XCTAssertEqual(diagonal.curve.kind, .line)
                        actual = try XCTUnwrap(solution.sketch.fixPointLocation(ref))
                    } else { XCTAssertEqual(ref.role, .start); actual = try XCTUnwrap(solution.sketch.point(ref)) }
                    assertDistance(actual, expectedPoint, accuracy: 1e-7)
                }
                let points = try rectangle.edgeIDs.flatMap { id in
                    let entity = try XCTUnwrap(solution.sketch.entities.first { $0.id == id })
                    XCTAssertFalse(entity.construction)
                    return entity.curve.points
                }
                let low = lowerLeft(first, width: width, height: height)
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).min()), low.x, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).min()), low.y, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).max()), low.x + width, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).max()), low.y + height, accuracy: 1e-7)
                try assertRoundedRectangle(solution, dimensions: rounded,
                                           lowerLeft: lowerLeft(second, width: roundedWidth, height: roundedHeight),
                                           width: roundedWidth, height: roundedHeight, radius: radius)
            }
            let solved = try SketchSolver().solve(draft)
            try verify(solved, first: firstAnchor, second: secondAnchor, width: 12, height: 8,
                       roundedWidth: 8, roundedHeight: 10, radius: radius)
            let newFirstAnchor = Point2(23, -9), newSecondAnchor = Point2(-28, 19)
            var edited = solved.sketch
            let edits: [(CADID, SketchConstraint.Value)] = [(rectangle.anchor, .point(newFirstAnchor)), (rectangle.width, .scalar(16)),
                (rectangle.height, .scalar(5)), (rounded.anchor, .point(newSecondAnchor)),
                (rounded.width, .scalar(15)), (rounded.height, .scalar(9)), (rounded.radius, .scalar(3))
            ]
            for (id, value) in edits {
                let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
                edited.constraints[index].value = value
            }
            let revised = try SketchSolver().solve(edited)
            try verify(revised, first: newFirstAnchor, second: newSecondAnchor,
                       width: 16, height: 5, roundedWidth: 15, roundedHeight: 9, radius: 3)
            if placement == .center {
                let source = revised.sketch, copy = try source.clipboardGeometry(for: Set(source.entities.map(\.id)))
                let offset = Point2(70, 50), pasted = try SketchDraft().pasting(copy, at: copy.anchor + offset)
                let solvedCopy = try SketchSolver().solve(pasted.draft)
                XCTAssertEqual(solvedCopy.status, .fullyConstrained)
                for (id, expectedPoint) in [(rectangle.anchor, newFirstAnchor), (rounded.anchor, newSecondAnchor)] {
                    let copiedID = try XCTUnwrap(pasted.constraintIDs[id])
                    let reference = try XCTUnwrap(solvedCopy.sketch.constraints.first { $0.id == copiedID }?.refs.first)
                    let actual = try XCTUnwrap(solvedCopy.sketch.fixPointLocation(reference))
                    assertDistance(actual, expectedPoint + offset, accuracy: 1e-7)
                }
            }
        }
    }

    func testCenterAnchoredRectangleRemainsConstrainedAtTheMinimumSideLength() throws {
        let center = Point2(23, -19), minimum = SketchConstraint.linearDimensionRange.lowerBound
        var draft = SketchDraft()
        let dimensions = try draft.positionedRectangle(anchor: center, placement: .center, width: 1.2, height: 1.5)
        let widthIndex = try XCTUnwrap(draft.constraints.firstIndex { $0.id == dimensions.width })
        let heightIndex = try XCTUnwrap(draft.constraints.firstIndex { $0.id == dimensions.height })
        let fixedCenter = try XCTUnwrap(draft.constraints.first { $0.id == dimensions.anchor }?.refs.first)
        for (width, height) in [(minimum, 1.5), (minimum, minimum), (2, minimum)] {
            draft.constraints[widthIndex].value = .scalar(width)
            draft.constraints[heightIndex].value = .scalar(height)
            let solved = try SketchSolver().solve(draft)
            XCTAssertEqual(solved.status, .fullyConstrained)
            draft = solved.sketch
            let actualCenter = try XCTUnwrap(draft.fixPointLocation(fixedCenter))
            assertDistance(actualCenter, center, accuracy: 1e-7)
            let points = draft.entities.filter { !$0.construction }.flatMap(\.curve.points)
            XCTAssertEqual(try XCTUnwrap(points.map(\.x).min()), center.x - width / 2, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(points.map(\.x).max()), center.x + width / 2, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(points.map(\.y).min()), center.y - height / 2, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(points.map(\.y).max()), center.y + height / 2, accuracy: 1e-7)
        }
    }

    func testRoundedRectangleKeepsExactTangentCornersAndRejectsInvalidPlacementAtomically() throws {
        var draft = SketchDraft()
        let origin = Point2(-12, -8)
        let first = try draft.positionedRoundedRectangle(lowerLeft: origin, width: 40, height: 24, radius: 6)
        let original = draft
        for (point, width, height, radius) in [(origin, 40.0, 24.0, 6.0), (origin, 40, 24, 12),
                                               (origin, 40, 24, 0), (origin, Double.infinity, 24, 1),
                                               (Point2(draft.coordinateSpace.coordinateLimit, 0), 40, 24, 1)] {
            XCTAssertThrowsError(try draft.positionedRoundedRectangle(lowerLeft: point, width: width, height: height, radius: radius))
            XCTAssertEqual(draft, original)
        }
        let otherOrigin = Point2(40, -25)
        let second = try draft.positionedRoundedRectangle(lowerLeft: otherOrigin, width: 12, height: 18, radius: 5)
        let solved = try SketchSolver().solve(draft)
        try assertRoundedRectangle(solved, dimensions: first, lowerLeft: origin, width: 40, height: 24, radius: 6)
        try assertRoundedRectangle(solved, dimensions: second, lowerLeft: otherOrigin, width: 12, height: 18, radius: 5)
        var edited = solved.sketch
        for (id, value) in [(first.width, 48.0), (first.height, 20.0), (first.radius, 7.0)] {
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
        }
        let anchor = try XCTUnwrap(edited.constraints.firstIndex { $0.id == first.anchor })
        let moved = origin + Point2(3, 1)
        edited.constraints[anchor].value = .point(moved)
        let revised = try SketchSolver().solve(edited)
        try assertRoundedRectangle(revised, dimensions: first, lowerLeft: moved, width: 48, height: 20, radius: 7)
        try assertRoundedRectangle(revised, dimensions: second, lowerLeft: otherOrigin, width: 12, height: 18, radius: 5)
    }

    @MainActor func testNamedRoundedRectangleDrivesAnEditableEnclosureThroughUndoAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        let dimensions = try draft.positionedRoundedRectangle(lowerLeft: .zero, width: 60, height: 40, radius: 6)
        let expressions = try [(dimensions.width, "case_width"), (dimensions.height, "case_height"),
                               (dimensions.radius, "corner_radius")].map { id, name in
            FeatureExpression(field: .sketchDimension(.scalar(id)), formula: try .init(name, unit: .mm))
        }
        let outline = Feature.sketch(draft, name: "Enclosure Profile", expressions: expressions)
        let extrusion = Feature.extrude(outline.id, distance: 12, name: "Enclosure Blank")
        func parameters(width: Int, height: Int, radius: Int) throws -> [DocumentParameter] {
            try [("case_width", width), ("case_height", height), ("corner_radius", radius)].map { name, value in
                .init(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }
        try await self.edit(history, editing: extrusion.id) {
            $0.manifest.setParameters(try parameters(width: 60, height: 40, radius: 6))
            $0.manifest.features += [outline, extrusion]
        }
        let source = try firstBody(in: history)
        let opening = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let shell = try await add(.shell(try .init(thickness: 2, floorThickness: 3)),
                            inputs: [.target(source.version), .face(source.version, opening)], name: "Enclosure Shell", to: history)
        let version = BodyVersion(source.id, shell.id), initialShell = try XCTUnwrap(history.current.versions[version])
        let floorKey = try await initialShell.planarFace(normal: SIMD3(0, 0, 1), offset: 3, geometry: service)
        func check(_ part: PartEvaluation, width: Double, height: Double, radius: Double) async throws {
            let solution = try XCTUnwrap(part.sketches[outline.id]?.solution)
            try assertRoundedRectangle(solution, dimensions: dimensions, lowerLeft: .zero, width: width, height: height, radius: radius)
            let profile = try XCTUnwrap(part.package.manifest.features.first { $0.id == outline.id })
            XCTAssertEqual(profile.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            XCTAssertEqual(part.active, [source.id: version]); XCTAssertEqual(part.states[shell.id], .valid)
            let result = try XCTUnwrap(part.versions[version]), properties = result.scene.properties
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(simd_length(properties.minimum), 0, accuracy: 1e-7)
            assertDistance(properties.maximum, SIMD3(width, height, 12), accuracy: 1e-7)
            let cornerArea = 4 - Double.pi, outside = width * height - cornerArea * radius * radius
            let cavity = (width - 4) * (height - 4) - cornerArea * (radius - 2) * (radius - 2)
            let blank = try XCTUnwrap(part.versions[source.version])
            XCTAssertEqual(blank.scene.properties.volume, outside * 12, accuracy: 1e-5)
            XCTAssertEqual(properties.volume, outside * 12 - cavity * 9, accuracy: 1e-5)
            let (floorArea, _) = try await service.measure(result.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(floorArea, cavity, accuracy: 1e-6)
        }
        try await check(history.current, width: 60, height: 40, radius: 6)
        try await edit(history, editing: outline.id, checkDownstream: true) {
            $0.manifest.setParameters(try parameters(width: 66, height: 38, radius: 8))
        }
        try await check(history.current, width: 66, height: 38, radius: 8)
        let baseline = history.current.package.manifest, lastSolid = history.current.versions[version]?.scene.solid
        var collapsed = history.current.package
        collapsed.manifest.setParameters(try parameters(width: 66, height: 38, radius: 20))
        try await assertFailure(SketchError.self, "A radius larger than half the height should not replay the rounded profile.") {
            _ = try await history.prepare(collapsed, editing: outline.id)
        } verify: { _ in XCTAssertEqual(history.current.package.manifest, baseline); XCTAssertTrue(history.current.versions[version]?.scene.solid === lastSolid) }
        let root = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: root, assertNoError: false)
        document.beginParameterEditing()
        let committed = document.part.package.manifest
        var largerCorners = committed
        largerCorners.setParameters(try parameters(width: 66, height: 38, radius: 9))
        await document.previewParametersAndWait(largerCorners)
        XCTAssertTrue(document.canApplyParameterPreview(largerCorners), document.error ?? "")
        let lastPreview = try XCTUnwrap(document.preview?.result.versions[version]?.scene.solid)
        var invalidCorners = committed
        invalidCorners.setParameters(try parameters(width: 66, height: 38, radius: 20))
        await document.previewParametersAndWait(invalidCorners)
        XCTAssertFalse(document.canApplyParameterPreview(invalidCorners))
        XCTAssertTrue(document.error?.contains("Enclosure Profile") == true, document.error ?? "")
        XCTAssertTrue(document.preview?.result.versions[version]?.scene.solid === lastPreview)
        XCTAssertEqual(document.part.package.manifest, committed)
        document.cancelEditing()
        history.undo()
        try await check(history.current, width: 60, height: 40, radius: 6)
        history.redo()
        try await check(history.current, width: 66, height: 38, radius: 8)
        let reopened = try await roundTrip(history, named: "Rounded Enclosure.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == shell.id }?.inputs, shell.inputs)
        try await check(reopened, width: 66, height: 38, radius: 8)
    }

    private func assertRoundedRectangle(_ solution: SketchSolution, dimensions: SketchDraft.RoundedRectangleDimensions,
                                        lowerLeft: Point2, width: Double, height: Double, radius: Double) throws {
        let tolerance = SketchSolver.linearTolerance, angularTolerance = SketchSolver.angularTolerance
        XCTAssertEqual(solution.status, .fullyConstrained); XCTAssertEqual(solution.degreesOfFreedom, 0)
        XCTAssertEqual(Set(dimensions.edgeIDs).count, 8)
        let curves = try dimensions.edgeIDs.map { id in
            let item = try XCTUnwrap(solution.sketch.entities.first { $0.id == id })
            XCTAssertFalse(item.construction)
            return item.curve
        }
        let points = curves.flatMap(\.points)
        XCTAssertEqual(try XCTUnwrap(points.map(\.x).min()), lowerLeft.x, accuracy: tolerance)
        XCTAssertEqual(try XCTUnwrap(points.map(\.y).min()), lowerLeft.y, accuracy: tolerance)
        XCTAssertEqual(try XCTUnwrap(points.map(\.x).max()), lowerLeft.x + width, accuracy: tolerance)
        XCTAssertEqual(try XCTUnwrap(points.map(\.y).max()), lowerLeft.y + height, accuracy: tolerance)
        for side in 0..<4 {
            let line = curves[2 * side], arc = curves[2 * side + 1], next = curves[(2 * side + 2) % curves.count]
            guard case .line(let start, let end) = line, case .line(let nextStart, let nextEnd) = next,
                  case .arc(_, let actualRadius, let startAngle, let sweep) = arc else {
                XCTFail("Expected four alternating straight sides and analytic corner arcs.")
                return
            }
            let arcStart = try XCTUnwrap(arc.point(.start)), arcEnd = try XCTUnwrap(arc.point(.end))
            assertDistance(end, arcStart, accuracy: tolerance)
            assertDistance(arcEnd, nextStart, accuracy: tolerance)
            XCTAssertEqual(simd_distance(start, end), (side.isMultiple(of: 2) ? width : height) - 2 * radius, accuracy: tolerance)
            XCTAssertEqual(actualRadius, radius, accuracy: tolerance)
            XCTAssertEqual(sweep, .pi / 2, accuracy: angularTolerance)
            let startTangent = Point2(-sin(startAngle), cos(startAngle)), endAngle = startAngle + sweep
            let endTangent = Point2(-sin(endAngle), cos(endAngle))
            assertDistance(simd_normalize(end - start), startTangent, accuracy: angularTolerance)
            assertDistance(endTangent, simd_normalize(nextEnd - nextStart), accuracy: angularTolerance)
        }
    }

    func testRegularPolygonSolvesExactlyAcrossSideCountsAndRejectsInvalidPlacementAtomically() throws {
        let center = Point2(20, 25), radius = 9.0
        for count in [3, 6, 16] {
            for orientation in SketchDraft.PolygonOrientation.allCases {
                var draft = SketchDraft()
                let dimensions = try draft.positionedRegularPolygon(center: center, radius: radius, sides: count,
                                                                      orientation: orientation)
                XCTAssertNil(dimensions.angle); XCTAssertTrue(draft.angledRegularPolygons().isEmpty)
                let solved = try SketchSolver().solve(draft)
                let edges = try regularPolygonEdges(dimensions.edgeIDs, in: solved.sketch)
                assertRegularPolygon(solved, edges: edges, center: center, radius: radius, count: count)
                if orientation == .flatBottom {
                    XCTAssertEqual(edges[0].0.y, edges[0].1.y, accuracy: 1e-7)
                    XCTAssertEqual(edges.map { $0.0.y }.min() ?? .infinity, center.y - radius * cos(.pi / Double(count)), accuracy: 1e-7)
                } else {
                    XCTAssertEqual(edges.map { $0.0.x }.max() ?? -.infinity, center.x + radius, accuracy: 1e-7)
                    XCTAssertTrue(edges.contains { simd_distance($0.0, center + Point2(radius, 0)) < 1e-7 })
                }
            }
        }
        var draft = SketchDraft()
        _ = try draft.positionedCircle(center: .zero, radius: 2)
        let initial = draft
        for (center, radius, sides) in [(center, 9.0, 2), (center, 9.0, 17), (center, 0.001, 16),
                                        (Point2(draft.coordinateSpace.coordinateLimit, 0), 9.0, 6)] {
            XCTAssertThrowsError(try draft.positionedRegularPolygon(center: center, radius: radius, sides: sides,
                                                                      orientation: .vertexRight))
            XCTAssertEqual(draft, initial)
        }
    }

    func testAngledRegularPolygonReseedsEverySideCountAndKeepsMirroredWinding() throws {
        for count in SketchDraft.polygonSideRange {
            var draft = SketchDraft()
            let ids = try draft.positionedRegularPolygon(center: .zero, radius: 4, sides: count, angle: 0.01)
            let angleID = try XCTUnwrap(ids.angle), center = Point2(750, -600), radius = 27.0
            let angle = count.isMultiple(of: 2) ? Double.pi : 2 * .pi - 0.01
            let values: [CADID: SketchConstraint.Value] = [
                ids.anchor: .point(center), ids.radius: .scalar(radius), angleID: .scalar(angle)
            ]
            draft.constraints.reverse()
            draft.entities.reverse()
            draft.setConstraints(values)
            let solved = try SketchSolver().solve(draft)
            XCTAssertEqual(solved.sketch.angledRegularPolygons(), [ids])
            let edges = try regularPolygonEdges(ids.edgeIDs, in: solved.sketch)
            assertRegularPolygon(solved, edges: edges, center: center, radius: radius, count: count)
            for (i, edge) in edges.enumerated() {
                let turn = angle + 2 * .pi * Double(i) / Double(count)
                assertDistance(edge.0, center + radius * Point2(cos(turn), sin(turn)))
            }
        }
        var draft = SketchDraft()
        let ids = try draft.positionedRegularPolygon(center: Point2(-40, 20), radius: 6, sides: 5, angle: .pi / 6)
        let initial = draft
        for angle in [0.0, -0.1, .infinity, .nan, 2 * .pi, .pi / 6] {
            // The last case duplicates every edge of the existing polygon.
            XCTAssertThrowsError(try draft.positionedRegularPolygon(center: Point2(-40, 20), radius: 6, sides: 5, angle: angle))
            XCTAssertEqual(draft, initial)
        }
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var mirrored = copy.draft
        let originalAngle = try XCTUnwrap(ids.angle), mapped = try XCTUnwrap(copy.constraintIDs[originalAngle])
        let index = try XCTUnwrap(mirrored.constraints.firstIndex { $0.id == mapped })
        mirrored.constraints[index].value = .scalar(.pi / 2)
        let result = try SketchSolver().solve(mirrored)
        XCTAssertTrue(result.status.accepted)
        let other = try XCTUnwrap(result.sketch.angledRegularPolygons().first { $0.angle == mapped })
        let edges = try regularPolygonEdges(other.edgeIDs, in: result.sketch)
        assertDistance(edges[0].0, Point2(14, -40))
        XCTAssertGreaterThan(edges[0].1.y, -40)
        mirrored.constraints[index].value = .scalar(2 * .pi)
        XCTAssertThrowsError(try SketchSolver().solve(mirrored))
    }

    @MainActor func testNamedPolygonBearingDrivesExtrusionThroughReopen() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        let ids = try draft.positionedRegularPolygon(center: .zero, radius: 12, sides: 7, angle: .pi / 6)
        let angle = try XCTUnwrap(ids.angle)
        let expressions: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(angle)), formula: .init("phase", unit: .mm)),
            .init(field: .sketchDimension(.scalar(ids.radius)), formula: .init("span / 2", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(ids.anchor, 0)), formula: .init("span", unit: .mm))
        ]
        func parameters(_ degrees: Int, _ width: Int) throws -> [DocumentParameter] {
            try [.init(name: "phase", kind: .angle, formula: .init("\(degrees) deg", unit: .mm)),
                 .init(name: "span", kind: .length, formula: .init("\(width) mm", unit: .mm))]
        }
        try await setParameters(try parameters(30, 24), in: history)
        let polygon = Feature.sketch(draft, expressions: expressions)
        let solid = Feature.extrude(polygon.id, distance: 4)
        try await append([polygon, solid], to: history)
        let before = try firstBody(in: history)
        try await setParameters(try parameters(231, 50), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Polygon Bearing.maccad")
        let solved = try XCTUnwrap(saved.sketches[polygon.id]?.solution)
        let edges = try regularPolygonEdges(ids.edgeIDs, in: solved.sketch)
        assertRegularPolygon(solved, edges: edges, center: Point2(50, 0), radius: 25, count: 7)
        let turn = 231 * Double.pi / 180
        assertDistance(edges[0].0, Point2(50, 0) + 25 * Point2(cos(turn), sin(turn)))
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, before.id)
        XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), Set(before.scene.mesh.faceReferences.values))
        XCTAssertEqual(body.scene.properties.volume, 14 * 625 * sin(2 * Double.pi / 7), accuracy: 1e-5)
    }

    @MainActor func testNamedRegularPolygonDrivesAStableHexPocketThroughUndoAndReopen() async throws {
        let history = makeHistory(), stockOutline = try Feature.rectSketch(.zero, Point2(60, 40), name: "Plate Outline")
        let stock = Feature.extrude(stockOutline.id, distance: 8, name: "Plate Stock")
        try await append([stockOutline, stock], to: history)
        let target = try firstBody(in: history), flatsToRadius = 2 * cos(Double.pi / 6)
        var profile = SketchDraft()
        let dimensions = try profile.positionedRegularPolygon(center: Point2(30, 20), radius: 24 / flatsToRadius,
                                                                sides: 6, orientation: .flatBottom)
        let expressions = try [FeatureExpression(field: .sketchDimension(.coordinate(dimensions.anchor, 0)),
                              formula: .init("hex_center_x", unit: .mm)),
            FeatureExpression(field: .sketchDimension(.scalar(dimensions.radius)),
                              formula: .init("hex_flats / \(flatsToRadius)", unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        ]
        let polygon = Feature.sketch(profile, offset: 8, name: "Socket Profile", expressions: expressions)
        let pocket = Feature.extrude(polygon.id, distance: 3, direction: .reverse, mode: .cut, extraInputs: [.target(target.version)], name: "Hex Pocket")
        let version = BodyVersion(target.id, pocket.id)
        func parameters(flats: Double, x: Double) throws -> [DocumentParameter] {
            try [("hex_flats", flats), ("hex_center_x", x)].map { name, value in
                DocumentParameter(name: name, kind: .length,
                                  formula: try .init("\(value) mm", unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
            }
        }
        try await self.edit(history, editing: pocket.id) {
            $0.manifest.features += [polygon, pocket]
            $0.manifest.setParameters(try parameters(flats: 24, x: 30))
        }
        func check(_ part: PartEvaluation, flats: Double, x: Double) throws -> Set<String> {
            let solved = try XCTUnwrap(part.sketches[polygon.id]?.solution), radius = flats / flatsToRadius
            let edges = try regularPolygonEdges(dimensions.edgeIDs, in: solved.sketch)
            assertRegularPolygon(solved, edges: edges, center: Point2(x, 20), radius: radius, count: 6)
            let heights = edges.map { $0.0.y }
            XCTAssertEqual(try XCTUnwrap(heights.max()) - XCTUnwrap(heights.min()), flats, accuracy: 1e-7)
            XCTAssertEqual(part.active, [target.id: version]); XCTAssertEqual(part.states[pocket.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == polygon.id }?.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            let result = try XCTUnwrap(part.versions[version]), pocketArea = 3 * sqrt(3.0) * radius * radius / 2
            XCTAssertEqual(result.scene.properties.volume, 19_200 - 3 * pocketArea, accuracy: 1e-5)
            return Set(result.scene.mesh.faceReferences.values)
        }
        let originalReferences = try check(history.current, flats: 24, x: 30)
        try await edit(history, editing: polygon.id, checkDownstream: true) {
            $0.manifest.setParameters(try parameters(flats: 19, x: 32))
        }
        XCTAssertEqual(try check(history.current, flats: 19, x: 32), originalReferences)
        history.undo()
        XCTAssertEqual(try check(history.current, flats: 24, x: 30), originalReferences)
        history.redo()
        let reopened = try await roundTrip(history, named: "Hex Pocket.maccad")
        XCTAssertEqual(try check(reopened, flats: 19, x: 32), originalReferences)
    }

    private func regularPolygonEdges(_ ids: [CADID], in draft: SketchDraft) throws -> [(Point2, Point2)] {
        try ids.map { id in
            let entity = try XCTUnwrap(draft.entities.first { $0.id == id })
            XCTAssertFalse(entity.construction)
            guard case .line(let start, let end) = entity.curve else {
                XCTFail("Expected a straight polygon edge.")
                throw CocoaError(.fileReadCorruptFile)
            }
            return (start, end)
        }
    }

    private func assertRegularPolygon(_ solved: SketchSolution, edges: [(Point2, Point2)], center: Point2, radius: Double, count: Int) {
        XCTAssertEqual(solved.status, .fullyConstrained); XCTAssertEqual(solved.degreesOfFreedom, 0)
        XCTAssertEqual(edges.count, count)
        let edgeLength = 2 * radius * sin(.pi / Double(count))
        for (index, edge) in edges.enumerated() {
            XCTAssertEqual(simd_distance(edge.0, center), radius, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(edge.0, edge.1), edgeLength, accuracy: 1e-7)
            assertDistance(edge.1, edges[(index + 1) % count].0, accuracy: 1e-7)
        }
    }

    func testNavigatorFilterMatchesNamesAndStatesAcrossWords() {
        XCTAssertTrue(NavigatorFilter("  ").matches("Any feature")); XCTAssertFalse(NavigatorFilter("  ").isActive)
        XCTAssertTrue(NavigatorFilter("FInish blocked").matches("Corner Finish", "Fillet", "Blocked"))
        XCTAssertFalse(NavigatorFilter("finish valid").matches("Corner Finish", "Fillet", "Blocked"))
        XCTAssertTrue(NavigatorFilter("plate 02 hidden").matches("Plate-r06-c02", "Hidden"))
        XCTAssertFalse(NavigatorFilter("plate 02 hidden").matches("Plate-r06-c02", "Visible"))
        XCTAssertTrue(NavigatorFilter("alesage").matches("Alésage"))
        let filter = NavigatorFilter("alesage 02 steel visible")
        let row = filter.rowMatcher()
        for finish in ["Steel","Brass"] {
            for state in ["Hidden","Visible"] {
                for name in ["Alésage 02","Alésage 01","Steel Alésage 02","Pin 02"] {
                    XCTAssertEqual(row(name,[finish,state]),filter.matches(name,finish,state))
                }
            }
        }
    }

    @MainActor func testFeatureReferencesFollowExactProducersAndKeepDanglingInputsVisible() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let stockLayout = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(.zero, Point2(30, 20)))),
                                  inputs: [.datum(.xy)], name: "Layout", to: history)
        let (original, extrusion) = try await addBody(.extrude(.init(distance: 8)), inputs: [.profile(stockLayout.id)], name: "Form", to: history)
        let pocketLayout = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(Point2(5, 5), Point2(12, 12)))),
                                   inputs: [.datum(.xy)], name: "Layout", to: history)
        let (result, cut) = try await addBody(.extrude(.init(distance: 5, mode: .cut)),
                          inputs: [.profile(pocketLayout.id), .target(original.version)], name: "Form", to: history)
        let move = try await add(.transform(.init(translation: SIMD3(1, 0, 0))), inputs: [.target(result.version)], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let revision = document.part.package.manifest.revision, references = FeatureReferences(cut, in: document.part)
        XCTAssertEqual(references.inputs.map(\.label), ["Profile", "Target body"])
        XCTAssertEqual(references.inputs.compactMap(\.producer?.id), [pocketLayout.id, extrusion.id])
        XCTAssertEqual(references.inputs.compactMap(\.producer?.title), ["Layout · Feature 3", "Form · Feature 2"])
        XCTAssertEqual(references.inputs[1].detail, document.bodyDisplayNames.label(for: original.id))
        XCTAssertEqual(references.dependents.map(\.id), [move.id])
        XCTAssertEqual(references.dependents.first?.roles, ["Target body"])
        XCTAssertEqual(document.part.active[original.id]?.featureId, move.id)
        let profileLink = try XCTUnwrap(references.inputs.first?.producer)
        document.selectFeature(profileLink.id)
        XCTAssertEqual(document.selectedRecord?.id, pocketLayout.id)
        let profileReferences = FeatureReferences(pocketLayout, in: document.part)
        XCTAssertEqual(profileReferences.inputs.first?.detail, "XY datum")
        XCTAssertEqual(profileReferences.dependents.map(\.id), [cut.id]); XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        document.deleteSelected()
        await document.waitUntilIdle()
        let review = try XCTUnwrap(document.confirmation, document.error ?? "")
        XCTAssertEqual(review.downstreamProblems.map(\.id), [cut.id, move.id])
        document.keepChange()
        let broken = FeatureReferences(cut, in: document.part)
        XCTAssertTrue(broken.inputs[0].missingProducer); XCTAssertNil(broken.inputs[0].producer)
        XCTAssertEqual(broken.inputs[1].producer?.id, extrusion.id)
        XCTAssertEqual(broken.dependents.first?.feature.state?.title, "Blocked")
        document.undo()
        let restored = FeatureReferences(cut, in: document.part)
        XCTAssertEqual(restored.inputs[0].producer?.id, pocketLayout.id)
        XCTAssertEqual(restored.dependents.first?.feature.state, .valid)
        XCTAssertEqual(document.part.active[original.id]?.featureId, move.id)
    }

    @MainActor func testDifferentExtrusionContoursReuseOneSketchThroughNamedEditsAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let stockOutline = try Feature.rectSketch(Point2(-5, -5), Point2(45, 30))
        let stock = Feature.extrude(stockOutline.id, distance: 8)
        try await append([stockOutline, stock], to: history)
        let originalStock = try firstBody(in: history)
        var draft = SketchDraft()
        let outline = try draft.rectangle(Point2(4, 4), Point2(24, 24), dimensioned: true)
        let bore = try draft.positionedCircle(center: Point2(14, 14), radius: 3)
        let cutter = try draft.positionedCircle(center: Point2(35, 14), radius: 2)
        draft.entities.append(SketchEntity(.line(Point2(0, 28), Point2(40, 28))))
        let boreDimension = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(bore, .entity)] })
        let formula = try ParameterFormula("bore_radius", unit: .mm)
        let layout = Feature.sketch(draft, expressions: [.init(field: .sketchDimension(.scalar(boreDimension.id)), formula: formula)])
        let plate = Feature.extrude(layout.id, distance: 5, startOffset: 12, profileCurveIDs: outline + [bore])
        let cut = Feature.extrude(layout.id, distance: 8, mode: .cut, extent: .throughAll, extraInputs: [.target(originalStock.version)], profileCurveIDs: [cutter])
        func radius(_ value: String) throws -> DocumentParameter {
            .init(name: "bore_radius", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }
        var package = history.current.package
        package.manifest.setParameters(try [radius("3 mm")])
        package.manifest.features += [layout, plate, cut]
        let setup = try await history.prepare(package, editing: cut.id)
        XCTAssertEqual(setup.result.states[plate.id], .valid)
        try history.commit(setup)
        let originalPlate = try bodyFor(plate.id, in: history), cutStock = BodyVersion(originalStock.id, cut.id)
        let cutResult = try XCTUnwrap(history.current.versions[cutStock])
        let stockVolume = 14_000 - 32 * Double.pi, plateVolume = (400 - 9 * Double.pi) * 5
        XCTAssertEqual(cutResult.scene.properties.volume, stockVolume, accuracy: 1e-7)
        XCTAssertEqual(originalPlate.scene.properties.volume, plateVolume, accuracy: 1e-7)
        let cap = try await originalPlate.planarFace(normal: SIMD3(0, 0, 1), offset: 17, geometry: service)
        let capFrame = try await service.frame(of: cap, on: originalPlate.scene.solid)
        let attachment = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(Point2(5, 5), Point2(6, 6)))),
                                 inputs: [.face(originalPlate.version, cap)], to: history)
        var revised = history.current.package
        revised.manifest.setParameters(try [radius("4 mm")])
        let update = try await history.prepare(revised, editing: layout.id)
        XCTAssertTrue(update.downstreamProblems.isEmpty, update.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(update)
        let revisedPlateVolume = (400 - 16 * Double.pi) * 5
        let active = [originalPlate.id: originalPlate.version, originalStock.id: cutStock]
        func check(_ part: PartEvaluation, expectedPlate: Double) async throws {
            XCTAssertEqual(part.active, active); XCTAssertEqual(part.states[attachment.id], .valid)
            let plateBody = try XCTUnwrap(part.versions[originalPlate.version])
            let stockBody = try XCTUnwrap(part.versions[cutStock])
            XCTAssertEqual(plateBody.scene.properties.volume, expectedPlate, accuracy: 1e-7)
            XCTAssertEqual(stockBody.scene.properties.volume, stockVolume, accuracy: 1e-7)
            let plane = try await service.plane(ofFace: cap, on: plateBody.scene.solid)
            XCTAssertEqual(plane.origin.z, 17, accuracy: 1e-8)
        }
        try await check(history.current, expectedPlate: revisedPlateVolume)
        history.undo()
        try await check(history.current, expectedPlate: plateVolume)
        history.redo()
        try await check(history.current, expectedPlate: revisedPlateVolume)
        let reopened = try await roundTrip(history, named: "Shared Profile.maccad")
        try await check(reopened, expectedPlate: revisedPlateVolume)
        for (feature, expected) in [(plate, Set(outline + [bore])), (cut, Set([cutter]))] {
            let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == feature.id })
            guard case .extrude(let parameters) = restored.parameters else { return XCTFail("Expected an extrusion.") }
            XCTAssertEqual(restored.inputs.first, .profile(layout.id))
            XCTAssertEqual(Set(try XCTUnwrap(parameters.profileCurveIDs)), expected)
        }
    }

    @MainActor func testExtrusionContourPickerRepairsADeletedNestedBoundary() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        var draft = SketchDraft()
        let outline = try draft.rectangle(Point2(2, 2), Point2(22, 18))
        let bore = try draft.positionedCircle(center: Point2(12, 10), radius: 2)
        let spare = try draft.positionedCircle(center: Point2(32, 10), radius: 3)
        let open = SketchEntity(.line(Point2(2, 26), Point2(30, 26)))
        draft.entities.append(open)
        let layout = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        defer { document.cancelOperations() }
        document.selectFeature(layout.id)
        document.beginCommand(.extrude)
        await document.previewCommand { $0.amount = "6 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.setUsesSelectedContours(true)
        let choices = document.profileContourOptions
        let outer = try XCTUnwrap(choices.first { Set($0.entities) == Set(outline) })
        let inner = try XCTUnwrap(choices.first { $0.entities == [bore] })
        XCTAssertTrue(choices.contains { $0.entities == [spare] })
        XCTAssertFalse(choices.contains { $0.entities.contains(open.id) })
        document.toggleProfileContourPicking()
        XCTAssertTrue(document.isPickingProfileContour)
        let edge = try XCTUnwrap(outer.entities.first)
        document.selectSketchPath(.init(profile: layout.id, entity: edge, isAxis: false), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(outline))
        if document.isPickingProfileContour { document.toggleProfileContourPicking() }
        document.toggleProfileContour(inner.id)
        await document.waitUntilIdle()
        await document.previewAndAssert()
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.scene.properties.volume, (320 - 4 * .pi) * 6, accuracy: 1e-7)
        document.applyPreview()
        let extrusion = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()
        let cap = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 6, geometry: service)
        try await history.reopen(document.part.package)
        var edited = history.current.package
        let index = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == layout.id })
        draft.delete(bore)
        edited.manifest.features[index].parameters = .sketch(.init(frame: frame, draft: draft))
        let blocked = try await history.prepare(edited, editing: layout.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [extrusion.id])
        XCTAssertEqual(blocked.result.states[extrusion.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.blockingReference(for: extrusion.id),
                       BlockingReference(featureID: layout.id, field: .profile, reason: .missingReference))
        try history.commit(blocked)
        await document.openCopy(history.current.package).value
        document.editFeature(extrusion.id)
        XCTAssertEqual(document.unavailableProfileCurves(among: document.profileContourOptions), [bore])
        document.removeUnavailableProfileCurves()
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(outline))
        XCTAssertTrue(document.unavailableProfileCurves(among: document.profileContourOptions).isEmpty)
        XCTAssertEqual(document.part.states[extrusion.id]?.title, "Blocked")
        await document.applyAndWait()
        let repaired = try document.firstBody()
        XCTAssertEqual(repaired.version, original.version)
        XCTAssertEqual(repaired.scene.properties.volume, 1_920, accuracy: 1e-7)
        let recoveredCap = try await service.plane(ofFace: cap, on: repaired.scene.solid)
        XCTAssertEqual(recoveredCap.origin.z, 6, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.part.states[extrusion.id]?.title, "Blocked")
        document.redo()
        XCTAssertEqual(document.part.states[extrusion.id], .valid)

        var brokenOutline = history.current.package
        let edgeIndex = try XCTUnwrap(draft.entities.firstIndex { $0.id == edge })
        draft.entities[edgeIndex].construction = true
        brokenOutline.manifest.features[index].parameters = .sketch(.init(frame: frame, draft: draft))
        await document.openCopy(brokenOutline).value
        document.editFeature(extrusion.id)
        XCTAssertEqual(document.unavailableProfileCurves(among: document.profileContourOptions), Set(outline + [bore]))
        document.removeUnavailableProfileCurves()
        XCTAssertEqual(document.command?.profileCurveIDs, [], "No other contour should be inferred from the unselected geometry.")
        document.cancelEditing()

        brokenOutline.manifest.features[index].enabled = false
        await document.openCopy(brokenOutline).value
        document.editFeature(extrusion.id)
        XCTAssertTrue(document.unavailableProfileCurves(among: document.profileContourOptions).isEmpty)
        document.removeUnavailableProfileCurves()
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(outline + [bore]))
    }

    @MainActor func testExtrusionContourPickerIgnoresAttachedOpenBranchesAndRepairsTheSelectedLoop() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        let outline = try draft.rectangle(Point2(2, 2), Point2(22, 18))
        let spare = try draft.rectangle(Point2(32, 2), Point2(42, 12))
        let spurBase = SketchEntity(.line(Point2(2, 18), Point2(2, 23)))
        let spurTip = SketchEntity(.line(Point2(2, 23), Point2(-3, 25)))
        let connector = SketchEntity(.line(Point2(22, 18), Point2(32, 12)))
        draft.entities += [spurBase, spurTip, connector]
        let layout = try await add(Feature.sketch(draft, name: "Branched Profile Layout"), to: history)
        let branchIDs = Set([spurBase.id, spurTip.id, connector.id])
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        defer { document.cancelOperations() }
        document.selectFeature(layout.id)
        document.beginCommand(.extrude)
        await document.previewCommand { $0.amount = "6 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertTrue(document.part.bodies.isEmpty)

        document.setUsesSelectedContours(true)
        let choices = document.profileContourOptions
        XCTAssertEqual(Set(choices.map { Set($0.entities) }), Set([Set(outline), Set(spare)]))
        let spareContour = try XCTUnwrap(choices.first { Set($0.entities) == Set(spare) })
        document.toggleProfileContour(spareContour.id)
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(spare))
        document.toggleProfileContour(spareContour.id)
        document.toggleProfileContourPicking()
        XCTAssertTrue(document.isPickingProfileContour)
        XCTAssertEqual(Set(document.viewportPickableProfileContours.map(\.entity)), Set(outline + spare))
        document.selectSketchPath(.init(profile: layout.id, entity: connector.id, isAxis: false), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.profileCurveIDs, [])
        document.selectSketchPath(.init(profile: layout.id, entity: outline[2], isAxis: false), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(outline))
        document.toggleProfileContourPicking()
        await document.waitUntilIdle()
        await document.applyAndWait()
        let extrusion = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()

        func check(_ part: PartEvaluation, contour: Set<CADID>, tip: Point2, version: BodyVersion) throws {
            assertValid(part, layout.id, extrusion.id)
            XCTAssertEqual(part.active, [version.bodyId: version])
            XCTAssertEqual(try XCTUnwrap(part.versions[version]).scene.properties.volume, 1_920, accuracy: 1e-7)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == extrusion.id })
            guard case .extrude(let parameters) = saved.parameters else { return XCTFail("Expected an extrusion.") }
            XCTAssertEqual(Set(try XCTUnwrap(parameters.profileCurveIDs)), contour)
            let sketch = try XCTUnwrap(part.sketches[layout.id]?.solution.sketch)
            XCTAssertEqual(Set(sketch.entities.filter { branchIDs.contains($0.id) && !$0.construction }.map(\.id)), branchIDs)
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(spurBase.id, .start))), Point2(2, 18))
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(spurBase.id, .end))), Point2(2, 23))
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(spurTip.id, .start))), Point2(2, 23))
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(spurTip.id, .end))), tip)
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(connector.id, .start))), Point2(22, 18))
            assertDistance(try XCTUnwrap(sketch.point(SketchRef(connector.id, .end))), Point2(32, 12))
        }
        try check(document.part, contour: Set(outline), tip: Point2(-3, 25), version: original.version)

        try await history.reopen(document.part.package)
        let tipIndex = try XCTUnwrap(draft.entities.firstIndex { $0.id == spurTip.id })
        let revisedTip = Point2(-5, 26)
        draft.entities[tipIndex].curve = .line(Point2(2, 23), revisedTip)
        try await editFeature(layout.id, in: history, checkDownstream: true) { $0.parameters = .sketch(.init(frame: SketchFrame(.xy), draft: draft)) }
        try check(history.current, contour: Set(outline), tip: revisedTip, version: original.version)

        let oldEdge = outline[2]
        let replacement = SketchEntity(try XCTUnwrap(draft.entities.first { $0.id == oldEdge }).curve)
        draft.delete(oldEdge)
        draft.entities.append(replacement)
        draft.constraints += [
            .init(.coincident, [SketchRef(outline[1], .end), SketchRef(replacement.id, .start)]),
            .init(.coincident, [SketchRef(replacement.id, .end), SketchRef(outline[3], .start)]),
            .init(.horizontal, [SketchRef(replacement.id, .entity)])
        ]
        let blocked = try await prepareFeatureEdit(layout.id, in: history) { $0.parameters = .sketch(.init(frame: SketchFrame(.xy), draft: draft)) }
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [extrusion.id])
        XCTAssertEqual(blocked.result.blockingReference(for: extrusion.id),
                       BlockingReference(featureID: layout.id, field: .profile, reason: .missingReference))
        try history.commit(blocked)
        await document.openCopy(history.current.package).value
        document.editFeature(extrusion.id)
        let repairedContour = Set(outline).subtracting([oldEdge]).union([replacement.id])
        XCTAssertEqual(Set(document.profileContourOptions.map { Set($0.entities) }), Set([repairedContour, Set(spare)]))
        XCTAssertEqual(document.unavailableProfileCurves(among: document.profileContourOptions), Set(outline))
        document.removeUnavailableProfileCurves()
        let contour = try XCTUnwrap(document.profileContourOptions.first { Set($0.entities) == repairedContour })
        document.toggleProfileContour(contour.id)
        await document.applyAndWait()
        let repaired = try document.firstBody()
        // The replacement changes the New Body feature's outer-loop provenance.
        XCTAssertNotEqual(repaired.id, original.id); XCTAssertEqual(repaired.version.featureId, extrusion.id)
        try check(document.part, contour: repairedContour, tip: revisedTip, version: repaired.version)
        try await reopenSaved(document, named: "Repaired Branched Profile.maccad")
        try check(document.part, contour: repairedContour, tip: revisedTip, version: repaired.version)
    }

    func testContourPickerKeepsSimpleLoopsAndChecksActualEndpointGaps() throws {
        var draft = SketchDraft()
        let first = try draft.rectangle(.zero, Point2(10, 10))
        let second = try draft.rectangle(Point2(10, 10), Point2(20, 20))
        let chord = SketchEntity(.line(Point2(30, 0), Point2(40, 0)))
        let arc = SketchEntity(.arc(center: Point2(35, 0), radius: 5, startAngle: 0, sweep: .pi))
        draft.entities += [chord, arc]
        XCTAssertEqual(ProfileContour.closed(in: draft).map(\.entities), [first, second, [chord.id, arc.id]])

        let diagonal = SketchEntity(.line(.zero, Point2(10, 10)))
        draft.entities.append(diagonal)
        XCTAssertEqual(ProfileContour.closed(in: draft).map(\.entities), [second, [chord.id, arc.id]])

        let gap = 1.5 * SketchSolver.linearTolerance
        let almostClosed = [
            SketchEntity(.line(.zero, Point2(10, 0))),
            SketchEntity(.line(Point2(10, 0), Point2(10, 10))),
            SketchEntity(.line(Point2(10, 10), Point2(0, 10))), SketchEntity(.line(Point2(0, 10), Point2(gap, 0)))
        ]
        let spur = SketchEntity(.line(Point2(gap / 2, 0), Point2(-5, 0)))
        var chained = SketchDraft(entities: almostClosed + [spur])
        XCTAssertTrue(ProfileContour.closed(in: chained).isEmpty)
        chained.entities[3].curve = .line(Point2(0, 10), Point2(gap / 2, 0))
        XCTAssertEqual(ProfileContour.closed(in: chained).map(\.entities), [almostClosed.map(\.id)])

        var neighboring = SketchDraft()
        let left = try neighboring.rectangle(Point2(-10, 0), Point2(0, 10))
        let right = try neighboring.rectangle(Point2(gap, 0), Point2(10 + gap, 10))
        neighboring.entities += [
            SketchEntity(.line(Point2(gap / 2, 0), Point2(gap / 2, -5))),
            SketchEntity(.line(Point2(gap / 2, 10), Point2(gap / 2, 15)))
        ]
        XCTAssertEqual(ProfileContour.closed(in: neighboring).map(\.entities), [left, right])
    }

    @MainActor func testRectangularJoinPatternKeepsARepeatedBossAndItsHoleEditable() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        var profile = SketchDraft()
        try profile.positionedCircle(center: Point2(12, 9), radius: 3)
        let boss = try await add(.sketch(.init(frame: frame, draft: profile)), inputs: [.datum(.xy)], name: "Boss Profile", to: history)
        func columnPitch(_ text: String) throws -> DocumentParameter {
            .init(name: "boss_pitch", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters(try [columnPitch("15 mm")])
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: setup, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.selectFeature(boss.id)
        document.beginCommand(.extrude)
        XCTAssertEqual(document.command?.supportsProfilePattern, false)
        document.changeCommand {
            $0.mode = .join
            $0.amount = "8"
            $0.setUsesStartOffset(true, unit: .mm)
            $0.startOffset = "6"
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "3"
            $0.patternRows = "2"
            $0.columnSpacing = "boss_pitch"
            $0.rowSpacing = "12"
        }
        document.setCommandBody(stock.version, for: .target)
        let layout = try XCTUnwrap(document.viewportSketchPatternLayout)
        XCTAssertEqual(layout.frame.origin.z, 6, accuracy: 1e-8)
        XCTAssertEqual(layout.pattern, .rectangular(try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 15, rowSpacing: 12)))
        await document.previewAndAssert()
        let preview = try document.firstPreviewBody(), addition = 324 * Double.pi
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(preview.scene.properties.volume, 19_200 + addition, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), addition, accuracy: 1e-7)
        XCTAssertNil(document.previewRemovedVolume)
        await document.changeAndWait { $0.columnSpacing = "100" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        XCTAssertNil(document.previewAddedVolume)
        await document.changeAndApply { $0.columnSpacing = "boss_pitch" }
        let joined = try XCTUnwrap(document.selectedRecord), version = BodyVersion(stock.id, joined.id)
        document.editSelected()
        XCTAssertEqual(document.command?.mode, .join); XCTAssertEqual(document.command?.columnSpacing, "boss_pitch")
        document.cancelEditing()
        try await history.reopen(document.part.package)
        let joinedBody = try XCTUnwrap(history.current.versions[version])
        let mesh = joinedBody.scene.mesh, center = SIMD3<Double>(27, 21, 14)
        var cap: String?
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let (_, centroid) = try await service.measure(joinedBody.scene.solid, key: key, kind: .area)
            if simd_distance(center, centroid) < 1e-7 { cap = key; break }
        }
        let capKey = try XCTUnwrap(cap, "Expected the cap of a non-seed boss.")
        let capFrame = try await service.frame(of: capKey, on: joinedBody.scene.solid)
        let hole = try Feature(.hole(.init(frame: capFrame, center: .zero, diameter: 2, depth: .blind(2),
                                         placementOrigin: .faceCentroid)),
                               inputs: [.target(version), .face(version, capKey)])
        try await append(hole, to: history)
        let drilledVersion = BodyVersion(stock.id, hole.id)
        let original = try XCTUnwrap(history.current.versions[drilledVersion])
        XCTAssertEqual(original.scene.properties.volume, 19_200 + 322 * .pi, accuracy: 1e-7)
        var changed = history.current.package
        changed.manifest.setParameters(try [columnPitch("16.5 mm")])
        let index = try XCTUnwrap(changed.manifest.features.firstIndex { $0.id == joined.id })
        guard case .extrude(var parameters) = changed.manifest.features[index].parameters else {
            return XCTFail("Expected a patterned extrusion.")
        }
        parameters.pattern = .rectangular(try RectangularCutPattern(columns: 3, rows: 3, columnSpacing: 15, rowSpacing: 12))
        changed.manifest.features[index].parameters = .extrude(parameters)
        let expanded = try await history.prepare(changed, editing: joined.id)
        XCTAssertTrue(expanded.downstreamProblems.isEmpty, expanded.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(expanded)
        let updated = try XCTUnwrap(history.current.versions[drilledVersion])
        XCTAssertEqual(updated.scene.properties.volume, 19_200 + 484 * .pi, accuracy: 1e-7)
        let shiftedCenter = SIMD3<Double>(28.5, 21, 14)
        let resolvedHole = try XCTUnwrap(history.current.holeLayoutFrames[hole.id])
        assertDistance(resolvedHole.origin, shiftedCenter, accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.versions[drilledVersion]?.scene.properties.volume, original.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[drilledVersion]?.scene.properties.volume, updated.scene.properties.volume)
        let reopened = try await roundTrip(history, in: directory, named: "Drilled Boss Array.maccad")
        XCTAssertEqual(reopened.active[stock.id], drilledVersion); XCTAssertEqual(reopened.states[hole.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, hole.inputs)
        let restored = try XCTUnwrap(reopened.holeLayoutFrames[hole.id])
        assertDistance(restored.origin, shiftedCenter, accuracy: 1e-7)
    }

    @MainActor func testThreadRepairsStartRimWithoutReplacingTheWallOrDimensions() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var annulus = SketchDraft()
        _ = try annulus.positionedCircle(center: .zero, radius: 5)
        _ = try annulus.positionedCircle(center: .zero, radius: 2.5)
        let profile = Feature.sketch(annulus), blank = Feature.extrude(profile.id, distance: 9)
        let length = try ParameterFormula("engagement", unit: .mm)
        try await setParameters([DocumentParameter(name: "engagement", kind: .length,
                                                   formula: .init("4.5 mm", unit: .mm))], in: history)
        try await append([profile, blank], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        var outside: (wall: String, rim: String)?, inside: String?
        for ordinal in mesh.cylindricalFaceKeys.sorted() {
            let wall = try XCTUnwrap(mesh.faceReferences[ordinal])
            let rims = try await service.threadRims(stock.scene.solid, wall: wall)
            for ordinal in rims {
                let rim = try XCTUnwrap(mesh.edgeReferences[ordinal])
                let support = try await service.threadSupport(stock.scene.solid, wall: wall, start: rim)
                if support.isInternal { inside = rim }
                else if support.startCenter.z > 8 { outside = (wall, rim) }
            }
        }
        let outer = try XCTUnwrap(outside), innerRim = try XCTUnwrap(inside)
        let parameters = try ThreadParameters(nominalDiameter: 10, pitch: 1.5, length: 4.5)
        let thread = try await add(.thread(parameters), inputs: [.target(stock.version), .face(stock.version, outer.wall),
                                                                .edge(stock.version, outer.rim)],
                                   expressions: [.init(field: .threadLength, formula: length)], to: history)
        let expectedVolume = try firstBody(in: history).scene.properties.volume
        let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == thread.id })
        let unavailable = "shape/" + String(repeating: "0", count: 64)
        let cap = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        for (wall, rim, field, pick): (String, String, ModelInputError.Field, ModelCommand.ThreadReference) in [
            (outer.wall, unavailable, .edges, .rim), (outer.wall, innerRim, .edges, .rim), (cap, outer.rim, .faces, .wall)
        ] {
            var package = history.current.package
            package.manifest.features[index].inputs = [.target(stock.version), .face(stock.version, wall), .edge(stock.version, rim)]
            let document = try await openDocument(copyOf: package, geometry: service, assertNoError: false)
            defer { document.cancelOperations() }
            XCTAssertEqual(document.part.blockedInput(for: thread.id)?.fields, [field])
            XCTAssertEqual(document.part.blockingReference(for: thread.id),
                           .init(featureID: blank.id, field: field, reason: .missingReference))
            XCTAssertEqual(document.part.active[stock.id], stock.version)
            document.selectFeature(thread.id)
            document.editSelected()
            XCTAssertEqual(document.inputIssue?.fields, [field]); XCTAssertEqual(document.threadReferencePick, pick)
            XCTAssertEqual(document.command?.threadWall, wall); XCTAssertFalse(document.canApplyPreview)
            if pick == .wall { document.setThreadReference(.wall, key: outer.wall) }
            let request = try XCTUnwrap(document.threadWallRequest)
            await document.loadThreadRims(request)
            XCTAssertEqual(document.threadRimChoices.count, 2)
            XCTAssertFalse(document.threadRimChoices.contains { $0.key == innerRim })
            document.setThreadReference(.rim, key: outer.rim)
            XCTAssertNil(document.threadReferencePick); XCTAssertEqual(document.command?.threadWall, outer.wall)
            await document.previewAndAssert()
            XCTAssertEqual(document.part.active[stock.id], stock.version)
            await document.applyAndWait()
            XCTAssertEqual(document.selectedRecord?.inputs, thread.inputs)
            XCTAssertEqual(document.selectedRecord?.parameters, thread.parameters)
            XCTAssertEqual(document.selectedRecord?.expressions, try capturedTestExpressions(thread.expressions, in: document.part.package.manifest))
            XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, thread.id))
            XCTAssertEqual(try document.firstBody().scene.properties.volume, expectedVolume, accuracy: 1e-5)
            document.undo()
            XCTAssertEqual(document.part.blockedInput(for: thread.id)?.fields, [field])
            document.redo()
            XCTAssertEqual(document.part.states[thread.id], .valid)
            if rim == unavailable {
                let reopened = try await saveAndReopenDocument(document, named: "Repaired Shaft.maccad", geometry: service).document
                XCTAssertEqual(reopened.part.states[thread.id], .valid)
                XCTAssertEqual(reopened.part.package.manifest.features.last?.inputs, thread.inputs)
            }
        }
    }

    @MainActor func testThreadCommandReplaysNamedLengthOnTheSameShaftAndExportsSTEP() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var circle = SketchDraft()
        _ = try circle.positionedCircle(center: .zero, radius: 5)
        let profile = Feature.sketch(circle), blank = Feature.extrude(profile.id, distance: 8)
        func engagement(_ value: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "engagement", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([engagement(4.5)], in: history)
        try await append([profile, blank], to: history)
        let shaft = try firstBody(in: history)
        let baseCap = try XCTUnwrap(history.current.shellOpenings(for: shaft.version).start)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectBody(shaft.id)
        XCTAssertTrue(document.canBegin(.thread))
        XCTAssertEqual(CommandSearch.Command.matching("Thread", in: document).first, .modeling(.thread))
        document.beginCommand(.thread)
        let request = try XCTUnwrap(document.threadWallRequest)
        await document.loadThreadRims(request)
        XCTAssertEqual(document.threadRimChoices.count, 2, document.threadRimIssue ?? "")
        let start = try XCTUnwrap(document.threadRimChoices.max { $0.center.z < $1.center.z })
        XCTAssertFalse(start.isInternal); XCTAssertEqual(start.stockDiameter, 10, accuracy: 1e-7)
        XCTAssertEqual(start.availableLength, 8, accuracy: 1e-7)
        document.setThreadReference(.rim, key: start.key)
        let command = try XCTUnwrap(document.command)
        let input = try XCTUnwrap(ModelNumericInput(.threadLength, for: command, sketchSpace: .datum))
        document.changeCommand { input.setText("engagement", in: &$0) }
        await document.previewAndAssert()
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.id, shaft.id)
        XCTAssertGreaterThan(shaft.scene.properties.volume - preview.scene.properties.volume, 5)
        await document.changeAndWait { input.setText("25 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.threadLength])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.changeAndApply { input.setText("engagement", in: &$0) }
        let thread = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(thread.inputs, [.target(shaft.version), .face(shaft.version, request.wall), .edge(shaft.version, start.key)])
        XCTAssertEqual(thread.expressions.map(\.field), [.threadLength])
        let initial = try document.firstBody()
        func checkDrawing(_ body: EvaluatedBody, in part: PartEvaluation, length: String,
                          file: StaticString = #filePath, line: UInt = #line) async throws {
            let drawing = try await ShopDrawingSheet.prepare(for: body, named: "Threaded Shaft", sectionFraction: 0.5,
                                                            in: part, geometry: service)
            XCTAssertEqual(drawing.threads.map(\.id), [thread.id], file: file, line: line)
            let note = try XCTUnwrap(drawing.threads.first, file: file, line: line)
            XCTAssertNil(note.issue, file: file, line: line)
            let entry = try XCTUnwrap(note.entry, file: file, line: line)
            assertDistance(entry.center, SIMD3(0, 0, 8), accuracy: 1e-7, file: file, line: line)
            let output = try ShopDrawingPDF.render(drawing)
            XCTAssertTrue(output.issues.isEmpty, output.issues.joined(separator: "\n"), file: file, line: line)
            let pdf = try XCTUnwrap(PDFDocument(data: output.data), file: file, line: line)
            XCTAssertEqual(pdf.pageCount, 1, file: file, line: line)
            let text = try XCTUnwrap(pdf.page(at: 0)?.string, file: file, line: line)
            for label in ["Thread callouts", "M10 × 1.5", "External", "Right-hand", "Threaded length \(length) mm", "Start X 0 mm"] {
                XCTAssertTrue(text.contains(label), label, file: file, line: line)
            }
        }

        try await checkDrawing(initial, in: document.part, length: "4.5")
        var manifest = document.part.package.manifest
        manifest.setParameters([try engagement(6)])
        document.beginParameterEditing()
        await document.previewParametersAndWait(manifest)
        XCTAssertTrue(document.canApplyParameterPreview(manifest), document.error ?? "")
        document.applyParameterPreview(manifest)
        let longer = try document.firstBody()
        XCTAssertEqual(longer.version, initial.version)
        XCTAssertLessThan(longer.scene.properties.volume, initial.scene.properties.volume)
        let retainedBase = try await service.plane(ofFace: baseCap, on: longer.scene.solid)
        XCTAssertEqual(retainedBase.origin.z, 0, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, initial.scene.properties.volume, accuracy: 1e-6)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Threaded Shaft.maccad").document
        XCTAssertEqual(try reopened.firstBody().version, longer.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, longer.scene.properties.volume, accuracy: 1e-4)
        try await checkDrawing(reopened.firstBody(), in: reopened.part, length: "6")
        reopened.selectFeature(thread.id)
        reopened.replaceSelectedFace()
        XCTAssertEqual(reopened.threadReferencePick, .wall); XCTAssertFalse(reopened.isPickingModelPlaneFace)
        reopened.cancelCommand()
        reopened.cancelEditing()
        let step = try temporaryFolder().appendingPathComponent("Threaded Shaft.step")
        try await service.writeSTEP(longer.scene.solid, to: step)
        let importedDocument = try makeDocument(geometry: service)
        await importedDocument.openSTEP(step).value
        let imported = try importedDocument.firstBody(), exportedProperties = imported.scene.properties
        XCTAssertEqual(exportedProperties.volume, longer.scene.properties.volume, accuracy: 0.05)
        XCTAssertEqual(exportedProperties.minimum.z, 0, accuracy: 1e-4)
        XCTAssertEqual(exportedProperties.maximum.z, 8, accuracy: 1e-4)
        let importedSheet = try await ShopDrawingSheet.prepare(for: imported, named: "Imported Threaded Shaft",
                                                               sectionFraction: 0.5, sectionAxis: .y,
                                                               includesHiddenEdges: true, includesIsometricView: true,
                                                               in: importedDocument.part, geometry: service)
        XCTAssertTrue(importedSheet.usesFacetedVisibility); XCTAssertTrue(importedSheet.threads.isEmpty)
        XCTAssertNotNil(importedSheet.sectionMesh)
        XCTAssertFalse(try XCTUnwrap(importedSheet.hiddenOutlines?[.front]).isEmpty)
        XCTAssertFalse(try XCTUnwrap(importedSheet.isometricOutlines).isEmpty)
        let output = try ShopDrawingPDF.render(importedSheet, hiddenEdges: true, isometricView: true)
        XCTAssertTrue(output.issues.isEmpty, output.issues.joined(separator: "\n"))
        let text = try XCTUnwrap(PDFDocument(data: output.data)?.page(at: 0)?.string)
        XCTAssertTrue(text.contains("Views use sampled linework")); XCTAssertFalse(text.contains("M10 × 1.5"))
    }

}

final class ProfileAndHolePartBTests: XCTestCase {
    @MainActor func testTwoSidedExtrusionKeepsIndependentNamedDepthsAndCapReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try Feature.rectSketch(.zero, Point2(20, 10))
        func depths(forward: Int, reverse: Int) throws -> [DocumentParameter] {
            try [("above", forward), ("below", reverse)].map {
                DocumentParameter(name: $0.0, kind: .length, formula: try .init("\($0.1) mm", unit: .mm))
            }
        }
        try await setParameters(depths(forward: 8, reverse: 3), in: history)
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.setSweepDirection(.twoSides)
        XCTAssertEqual(document.command?.reverseDistance, "4")
        document.setUsesStartOffset(true)
        document.changeCommand { $0.amount = "above"; $0.reverseDistance = "below" }
        XCTAssertEqual(Set(document.viewportExtrusionEndGuides.map { $0.frame.origin.z }), [2, 13])
        await document.previewAndAssert()
        let original = try document.firstPreviewBody()
        XCTAssertEqual(original.scene.properties.minimum.z, 2, accuracy: 1e-7)
        XCTAssertEqual(original.scene.properties.maximum.z, 13, accuracy: 1e-7)
        XCTAssertEqual(original.scene.properties.volume, 2_200, accuracy: 1e-7)
        await document.changeAndWait { $0.reverseDistance = "0" }
        XCTAssertEqual(document.inputIssue?.fields, [.reverseDistance]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        await document.changeAndWait { $0.reverseDistance = "100000" }
        XCTAssertEqual(Set(document.inputIssue?.fields ?? []), [.amount, .reverseDistance])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        await document.changeAndApply { $0.reverseDistance = "below" }
        let extrusion = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(Set(extrusion.expressions.map(\.field)), [.amount, .reverseDistance])
        document.editSelected()
        XCTAssertEqual(document.command?.direction, .twoSides)
        XCTAssertEqual(document.command?.reverseDistance, "below")
        document.setSweepExtent(.toFace)
        XCTAssertEqual(document.command?.direction, .normal)
        document.setSweepExtent(.distance)
        document.setSweepDirection(.twoSides)
        XCTAssertEqual(document.command?.reverseDistance, "below")
        document.cancelEditing()

        try await history.reopen(document.part.package)
        let body = try firstBody(in: history), openings = history.current.shellOpenings(for: body.version)
        let bottom = try XCTUnwrap(openings.start), top = try XCTUnwrap(openings.end)
        XCTAssertEqual(history.current.shellExtrusionDepth(for: body.version), 11)
        let bottomSketch = try Feature(.sketch(.init(frame: await service.frame(of: bottom, on: body.scene.solid),
                                                   draft: SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                       inputs: [.face(body.version, bottom)])
        let topSketch = try Feature(.sketch(.init(frame: await service.frame(of: top, on: body.scene.solid),
                                                draft: SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                    inputs: [.face(body.version, top)])
        try await append([bottomSketch, topSketch], to: history)
        try await setParameters(depths(forward: 10, reverse: 6), in: history, checkDownstream: true)
        XCTAssertEqual(try firstBody(in: history).version, body.version)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 3_200, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[bottomSketch.id]).frame.origin.z, -1, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[topSketch.id]).frame.origin.z, 15, accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(try firstBody(in: history).scene.properties.minimum.z, 2, accuracy: 1e-7)
        history.redo()
        let reopened = try await roundTrip(history, named: "Two Sides Stock.maccad")
        XCTAssertEqual(reopened.active[body.id], body.version)
        XCTAssertEqual(try XCTUnwrap(reopened.sketches[bottomSketch.id]).frame.origin.z, -1, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(reopened.sketches[topSketch.id]).frame.origin.z, 15, accuracy: 1e-7)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == extrusion.id }?.expressions, extrusion.expressions)
    }

    @MainActor func testTwoSidedPatternedCutUsesBothDepthsFromItsOffsetPlane() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let stockSketch = try Feature.rectSketch(.zero, Point2(25, 20))
        let stock = Feature.extrude(stockSketch.id, distance: 12, direction: .symmetric)
        try await append([stockSketch, stock], to: history)
        let body = try firstBody(in: history), end = try await body.topFace(at: 6, geometry: service)
        var pocket = SketchDraft()
        try pocket.positionedCircle(center: Point2(6, 8), radius: 2)
        let circle = Feature.sketch(pocket)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 9, rowSpacing: 0))
        let reverseDepth = try DocumentParameter(name: "reverse_depth", kind: .length, formula: .init("3 mm", unit: .mm))
        let binding = FeatureExpression(field: .reverseDistance, formula: try .init("reverse_depth", unit: .mm))
        try await setParameters([reverseDepth], in: history)
        let cut = Feature(.extrude(.init(distance: 6, direction: .twoSides, mode: .cut,
                                        pattern: pattern, startOffset: 2, reverseDistance: 3)),
                          inputs: [.profile(circle.id), .target(body.version)], name: "Offset Two Sides Cut", expressions: [binding])
        try await append([circle, cut], to: history)
        let result = try firstBody(in: history)
        XCTAssertEqual(result.id, body.id)
        XCTAssertEqual(result.scene.properties.volume, 6_000 - 56 * .pi, accuracy: 1e-6)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.editFeature(cut.id)
        await document.waitUntilIdle()

        func checkCut(_ part: PartEvaluation, direction: ExtrudeParameters.Direction, expectedReverse: Double?,
                      file: StaticString = #filePath, line: UInt = #line) throws {
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == cut.id }, file: file, line: line)
            guard case .extrude(let parameters) = feature.parameters else { return XCTFail("Expected the edited cut.", file: file, line: line) }
            XCTAssertEqual(parameters.direction, direction, file: file, line: line)
            XCTAssertEqual(parameters.reverseDistance, expectedReverse, file: file, line: line)
            let expression = feature.expressions.first { $0.field == .reverseDistance }
            let savedBinding = try binding.formula.bindingParameters(to: part.package.manifest.parameterIDsByName)
            XCTAssertEqual(expression, expectedReverse == nil ? nil : .init(field: .reverseDistance, formula: savedBinding), file: file, line: line)
        }

        func checkPreview(removing coefficient: Double, file: StaticString = #filePath, line: UInt = #line) async throws {
            await document.previewAndAssert(file: file, line: line)
            let preview = try document.firstPreviewBody(file: file, line: line)
            XCTAssertEqual(preview.version, result.version, file: file, line: line)
            XCTAssertEqual(preview.scene.properties.volume, 6_000 - coefficient * .pi, accuracy: 1e-6, file: file, line: line)
        }

        document.setSweepExtent(.throughAll)
        XCTAssertEqual(document.command?.direction, .symmetric)
        XCTAssertNil(try document.command?.feature(unit: .mm).expressions.first { $0.field == .reverseDistance })
        try await checkPreview(removing: 96)
        document.setSweepExtent(.distance)
        XCTAssertEqual(document.command?.direction, .twoSides)
        XCTAssertEqual(document.command?.reverseDistance, "reverse_depth")
        try await checkPreview(removing: 56)

        document.setSweepExtent(.toFace)
        XCTAssertEqual(document.command?.direction, .normal)
        document.setSweepEndFace(body.version, key: end.key)
        try await checkPreview(removing: 32)
        document.setSweepExtent(.distance)
        XCTAssertEqual(document.command?.direction, .twoSides)
        try await checkPreview(removing: 56)

        document.setSweepExtent(.throughAll)
        document.setSweepDirection(.reverse)
        XCTAssertEqual(document.command?.direction, .reverse)
        document.setSweepExtent(.distance)
        XCTAssertEqual(document.command?.direction, .reverse)
        XCTAssertEqual(document.command?.reverseDistance, "reverse_depth")
        try await checkPreview(removing: 48)
        try checkCut(XCTUnwrap(document.preview?.result), direction: .reverse, expectedReverse: nil)

        document.setSweepDirection(.twoSides)
        document.setSweepExtent(.throughAll)
        document.setSweepExtent(.distance)
        XCTAssertEqual(document.command?.direction, .twoSides)
        try await checkPreview(removing: 56)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.applyPreview()
        try checkCut(document.part, direction: .twoSides, expectedReverse: 3)
        XCTAssertEqual(try document.firstBody().version, result.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 6_000 - 56 * .pi, accuracy: 1e-6)

        let (reopened, _) = try await saveAndReopenDocument(document, named: "Retained Two Sides Depth.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        try checkCut(reopened.part, direction: .twoSides, expectedReverse: 3)
        XCTAssertEqual(try reopened.firstBody().version, result.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 6_000 - 56 * .pi, accuracy: 1e-6)
        await reopened.editFeatureAndApply(cut.id) { $0.reverseDistance = "5 mm" }
        XCTAssertEqual(try reopened.firstBody().version, result.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 6_000 - 72 * .pi, accuracy: 1e-6)
    }

    @MainActor func testConvexTaperOffsetsSlopingWallsAndStopsAtFirstCollapsedEdge() async throws {
        let service = geometry
        // A 12–16–20 triangle has inradius 4, so an inset of 2 halves each side.
        let triangle = SketchDraft.polygon([.zero, Point2(0, 12), Point2(16, 0)])
        func taper(_ draft: SketchDraft, _ inset: Double) async throws -> Solid {
            let solids = try await service.extrude(draft, frame: SketchFrame(.xy), start: 0, distance: -10,
                                                   mode: .newBody, extent: .distance, draftAngle: atan(inset / 10))
            return try XCTUnwrap(solids.first?.solid)
        }
        for inset in [2.0, -2.0] {
            let solid = try await taper(triangle, inset), properties = try await service.properties(of: solid)
            let ratio = 1 - inset / 4
            assertSolid(properties, volume: 320 * (1 + ratio + ratio * ratio), volumeAccuracy: 1e-6)
            let middle = try await service.section(of: solid, origin: SIMD3(0, 0, -5), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(middle).area, 96 * pow(1 - inset / 8, 2), accuracy: 1e-6)
        }
        let clipped = SketchDraft.polygon([.zero, Point2(30, 0), Point2(30, 19), Point2(29, 20), Point2(0, 20)])
        _ = try await taper(clipped, 1.5)
        try await assertGeometryFailure("Draft continued past the disappearance of the short diagonal.") {
            _ = try await taper(clipped, 2)
        } verify: { XCTAssertEqual($0.fields, [.extrudeDraftAngle], $0.message) }
        let concave = SketchDraft.polygon([.zero, Point2(30, 0), Point2(10, 10), Point2(30, 20), Point2(0, 20)])
        try await assertGeometryFailure("Accepted a reentrant corner as convex.") {
            _ = try await taper(concave, 1)
        } verify: { XCTAssertEqual($0.fields, [.profile], $0.message) }
    }

    @MainActor func testTaperedExtrusionKeepsExactRotatedCapsAndDownstreamSupport() async throws {
        let service = geometry, history = makeHistory(geometry: service), width = 24.0, height = 12.0, start = 2.0
        let bearing = Double.pi / 6, center = Point2(20, 18)
        let x = Point2(cos(bearing), sin(bearing)), y = Point2(-sin(bearing), cos(bearing))
        let rectangle = SketchDraft.polygon([
            center - 12 * x - 6 * y, center + 12 * x - 6 * y,
            center + 12 * x + 6 * y, center - 12 * x + 6 * y,
        ])
        let profile = Feature.sketch(rectangle)
        func inputs(depth: Int, angle: Int) throws -> [DocumentParameter] {
            [DocumentParameter(name: "height", kind: .length, formula: try .init("\(depth) mm", unit: .mm)),
             DocumentParameter(name: "taper", kind: .angle, formula: try .init("\(angle) deg", unit: .mm))]
        }
        try await setParameters(inputs(depth: 8, angle: 0), in: history)
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.setUsesStartOffset(true)
        let command = try XCTUnwrap(document.command)
        let taper = try XCTUnwrap(ModelNumericInput(.extrudeDraftAngle, for: command, sketchSpace: .datum))
        XCTAssertEqual(taper.kind, .angle)
        await document.applyCommand { $0.amount = "height"; $0.startOffset = "2 mm"; taper.setText("taper", in: &$0) }
        let extrusion = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(Set(extrusion.expressions.map(\.field)), [.amount, .extrudeDraftAngle])

        try await history.reopen(document.part.package)
        let original = try firstBody(in: history), up = SIMD3<Double>(0, 0, 1)
        let startCap = try await original.planarFace(normal: -up, offset: -start, geometry: service)
        let endCap = try await original.planarFace(normal: up, offset: start + 8, geometry: service)
        let endFrame = try await service.frame(of: endCap, on: original.scene.solid)
        let sideKeys = Set(original.scene.mesh.faceReferences.values).subtracting([startCap, endCap])
        XCTAssertEqual(sideKeys.count, 4)
        let passenger = try await add(.sketch(.init(frame: endFrame, draft: .rectangle(.zero, Point2(1, 1)))),
                                      inputs: [.face(original.version, endCap)], to: history)

        func verify(_ part: PartEvaluation, depth: Double, degrees: Double) async throws {
            let stock = try firstBody(in: part), angle = degrees * .pi / 180, inset = depth * tan(angle)
            let lineLengths = [width - 2 * inset, height - 2 * inset]
            let expectedVolume = depth * (width * height - (width + height) * inset + 4 * inset * inset / 3)
            assertValid(part, extrusion.id, passenger.id)
            XCTAssertEqual(stock.version, original.version)
            XCTAssertEqual(Set(stock.scene.mesh.faceReferences.values).subtracting([startCap, endCap]), sideKeys)
            assertSolid(stock.scene.properties, volume: expectedVolume, volumeAccuracy: 1e-6)
            let startFace = try await service.plane(ofFace: startCap, on: stock.scene.solid)
            let endFace = try await service.plane(ofFace: endCap, on: stock.scene.solid)
            XCTAssertEqual(startFace.origin.z, start, accuracy: 1e-7)
            XCTAssertEqual(endFace.origin.z, start + depth, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(part.sketches[passenger.id]?.frame.origin.z), start + depth, accuracy: 1e-7)
            for (z, dimensions) in [(start, [width, height]), (start + depth, lineLengths)] {
                let keys = stock.edgeKeys { points in !points.isEmpty && points.allSatisfy { abs($0.z - z) < 1e-6 } }
                var lengths: [Double] = []
                for key in keys { lengths.append(try await service.measure(stock.scene.solid, key: key, kind: .length).0) }
                let expected = (dimensions + dimensions).sorted()
                XCTAssertEqual(lengths.count, expected.count)
                for (actual, target) in zip(lengths.sorted(), expected) { XCTAssertEqual(actual, target, accuracy: 1e-7) }
            }
        }

        try await verify(history.current, depth: 8, degrees: 0)
        try await setParameters(inputs(depth: 12, angle: 7), in: history, checkDownstream: true)
        try await verify(history.current, depth: 12, degrees: 7)
        try await setParameters(inputs(depth: 12, angle: -4), in: history, checkDownstream: true)
        try await verify(history.current, depth: 12, degrees: -4)
        history.undo()
        try await verify(history.current, depth: 12, degrees: 7)
        history.redo()
        try await verify(history.current, depth: 12, degrees: -4)
        let reopened = try await roundTrip(history, named: "Tapered Rectangle.maccad")
        try await verify(reopened, depth: 12, degrees: -4)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == extrusion.id }?.expressions, extrusion.expressions)
    }

    @MainActor func testRoundedTaperedExtrusionReplaysNamedDepthAndAngleWithStableFaces() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let origin = Point2(-12, 5), width = 24.0, height = 16.0, radius = 4.0, start = 2.0
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: origin, width: width, height: height, radius: radius)
        let profile = Feature.sketch(draft)
        func parameters(depth: Int, angle: Int) throws -> [DocumentParameter] {
            [DocumentParameter(name: "height", kind: .length, formula: try .init("\(depth) mm", unit: .mm)),
             DocumentParameter(name: "taper", kind: .angle, formula: try .init("\(angle) deg", unit: .mm))]
        }
        try await setParameters(parameters(depth: 8, angle: 0), in: history)
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.setUsesStartOffset(true)
        let command = try XCTUnwrap(document.command)
        let taper = try XCTUnwrap(ModelNumericInput(.extrudeDraftAngle, for: command, sketchSpace: .datum))
        await document.applyCommand { $0.amount = "height"; $0.startOffset = "2 mm"; taper.setText("taper", in: &$0) }
        let extrusion = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(Set(extrusion.expressions.map(\.field)), [.amount, .extrudeDraftAngle])

        try await history.reopen(document.part.package)
        let original = try firstBody(in: history), up = SIMD3<Double>(0, 0, 1)
        let startCap = try await original.planarFace(normal: -up, offset: -start, geometry: service)
        let endCap = try await original.planarFace(normal: up, offset: start + 8, geometry: service)
        let endFrame = try await service.frame(of: endCap, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: endFrame, draft: .rectangle(.zero, Point2(1, 1)))),
                                    inputs: [.face(original.version, endCap)], to: history)
        let wall = 1.25, floor = 1.5
        let shell = try await add(.shell(try .init(thickness: wall, floorThickness: floor)),
                                  inputs: [.target(original.version), .face(original.version, endCap)], to: history)
        let shelledVersion = BodyVersion(original.id, shell.id)
        let initialShell = try XCTUnwrap(history.current.versions[shelledVersion])
        let floorKey = try await initialShell.planarFace(normal: up, offset: start + floor, geometry: service)
        let mesh = original.scene.mesh, wallKeys = Set(mesh.faceReferences.values).subtracting([startCap, endCap])
        let cornerWalls = Set(mesh.faceReferences.filter { !mesh.planarFaceKeys.contains($0.key) }.values)
        let rimKeys = Set(mesh.circularEdges.compactMap { mesh.edgeReferences[$0.key] })
        XCTAssertEqual(wallKeys.count, 8); XCTAssertEqual(cornerWalls.count, 4)
        XCTAssertEqual(rimKeys.count, 8)

        let centers = [origin + Point2(radius, radius), origin + Point2(width - radius, radius),
                       origin + Point2(radius, height - radius), origin + Point2(width - radius, height - radius)]
        func check(_ part: PartEvaluation, depth: Double, degrees: Double) async throws {
            let body = try XCTUnwrap(part.versions[original.version])
            let solid = body.scene.solid, mesh = body.scene.mesh, angle = degrees * .pi / 180, slope = tan(angle)
            let inset = depth * slope, minInset = min(0, inset)
            let expectedVolume = roundedTaperVolume(width: width, height: height, radius: radius, depth: depth, inset: inset)
            assertValid(part, extrusion.id, witness.id, shell.id)
            XCTAssertEqual(part.active, [original.id: shelledVersion])
            XCTAssertEqual(Set(mesh.faceReferences.values).subtracting([startCap, endCap]), wallKeys)
            XCTAssertEqual(Set(mesh.circularEdges.compactMap { mesh.edgeReferences[$0.key] }), rimKeys)
            assertSolid(body.scene.properties, volume: expectedVolume,
                        min: SIMD3(origin.x + minInset, origin.y + minInset, start),
                        max: SIMD3(origin.x + width - minInset, origin.y + height - minInset, start + depth),
                        volumeAccuracy: 1e-6, boundsAccuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]?.frame.origin.z), start + depth, accuracy: 1e-7)
            for (cap, z, signedInset) in [(startCap, start, 0.0), (endCap, start + depth, inset)] {
                let plane = try await service.plane(ofFace: cap, on: solid)
                let (area, _) = try await service.measure(solid, key: cap, kind: .area)
                XCTAssertEqual(plane.origin.z, z, accuracy: 1e-7)
                XCTAssertEqual(area, roundedTaperArea(width: width, height: height, radius: radius, inset: signedInset), accuracy: 1e-6)
                for center in centers {
                    let expected = SIMD3(center.x, center.y, z)
                    let arc = try XCTUnwrap(mesh.circularEdges.first { simd_distance(mesh.worldPoint($0.center), expected) < 1e-7 })
                    XCTAssertEqual(arc.radius, radius - signedInset, accuracy: 1e-7)
                    let (length, _) = try await service.measure(solid, key: "", kind: .length, meshOrdinal: arc.key)
                    XCTAssertEqual(length, (radius - signedInset) * .pi / 2, accuracy: 1e-7)
                }
            }
            for key in cornerWalls {
                let (area, _) = try await service.measure(solid, key: key, kind: .area)
                XCTAssertEqual(area, .pi / 4 * (2 * radius - inset) * hypot(depth, inset), accuracy: 1e-6)
            }
            let shelled = try XCTUnwrap(part.versions[shelledVersion])
            let floorInset = floor * slope + wall / cos(angle), cavityDepth = depth - floor
            let cavity = roundedTaperVolume(width: width - 2 * floorInset, height: height - 2 * floorInset,
                                            radius: radius - floorInset, depth: cavityDepth, inset: cavityDepth * slope)
            assertSolid(shelled.scene.properties, volume: expectedVolume - cavity, volumeAccuracy: 1e-6)
            let floorPlane = try await service.plane(ofFace: floorKey, on: shelled.scene.solid)
            let (floorArea, _) = try await service.measure(shelled.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(floorPlane.origin.z, start + floor, accuracy: 1e-7)
            XCTAssertEqual(floorArea, roundedTaperArea(width: width, height: height, radius: radius, inset: floorInset), accuracy: 1e-6)
            let shellMesh = shelled.scene.mesh
            XCTAssertEqual(Set(shellMesh.faceKeys).subtracting(shellMesh.planarFaceKeys).count, 8)
        }
        try await check(history.current, depth: 8, degrees: 0)
        try await setParameters(parameters(depth: 12, angle: 7), in: history, checkDownstream: true)
        try await check(history.current, depth: 12, degrees: 7)
        try await setParameters(parameters(depth: 12, angle: -4), in: history, checkDownstream: true)
        try await check(history.current, depth: 12, degrees: -4)
        history.undo()
        try await check(history.current, depth: 12, degrees: 7)
        history.redo()
        let reopened = try await roundTrip(history, named: "Rounded Taper.maccad")
        try await check(reopened, depth: 12, degrees: -4)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == extrusion.id }?.expressions, extrusion.expressions)
    }

    @MainActor func testReverseRoundedTaperedCutKeepsLastValidPatternAfterCornerCollapse() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(48, 34), thickness: 14)
        let width = 12.0, height = 10.0, radius = 2.0, depth = 8.0
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: Point2(6, 9), width: width, height: height, radius: radius)
        let profile = try await add(Feature.sketch(draft, offset: 14), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.setSweepDirection(.reverse)
        let command = try XCTUnwrap(document.command)
        let taper = try XCTUnwrap(ModelNumericInput(.extrudeDraftAngle, for: command, sketchSpace: .datum))
        let committed = document.part.package.manifest

        func check(_ body: EvaluatedBody, degrees: Double) {
            let inset = depth * tan(degrees * .pi / 180)
            let removal = roundedTaperVolume(width: width, height: height, radius: radius, depth: depth, inset: inset)
            XCTAssertEqual(body.id, stock.id)
            assertSolid(body.scene.properties, volume: stock.scene.properties.volume - 2 * removal, volumeAccuracy: 1e-6)
            let mesh = body.scene.mesh
            for (z, expectedRadius) in [(14.0, radius), (6.0, radius - inset)] {
                let rims = mesh.circularEdges.filter { abs(mesh.worldPoint($0.center).z - z) < 1e-7 }
                XCTAssertEqual(rims.count, 8)
                for rim in rims { XCTAssertEqual(rim.radius, expectedRadius, accuracy: 1e-7) }
            }
        }
        await document.previewCommand {
            $0.target = stock.version
            $0.amount = "8 mm"
            taper.setText("8 deg", in: &$0)
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "2"
            $0.patternRows = "1"
            $0.columnSpacing = "20 mm"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let narrowed = try document.firstPreviewBody()
        check(narrowed, degrees: 8)

        await document.changeAndWait { taper.setText("18 deg", in: &$0) }
        XCTAssertEqual(document.inputIssue?.fields, [.extrudeDraftAngle])
        XCTAssertTrue(document.inputIssue?.message.localizedCaseInsensitiveContains("collapse") == true)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === narrowed.scene.solid)
        XCTAssertEqual(document.part.package.manifest, committed)

        await document.changeAndApply { taper.setText("-6 deg", in: &$0) }
        let cut = try XCTUnwrap(document.selectedRecord), applied = try document.firstBody()
        XCTAssertEqual(applied.version, BodyVersion(stock.id, cut.id))
        check(applied, degrees: -6)
    }

    private func roundedTaperArea(width: Double, height: Double, radius: Double, inset: Double) -> Double {
        let corner = radius - inset
        return (width - 2 * inset) * (height - 2 * inset) - (4 - .pi) * corner * corner
    }

    private func roundedTaperVolume(width: Double, height: Double, radius: Double, depth: Double, inset: Double) -> Double {
        let start = roundedTaperArea(width: width, height: height, radius: radius, inset: 0)
        let middle = roundedTaperArea(width: width, height: height, radius: radius, inset: inset / 2)
        let end = roundedTaperArea(width: width, height: height, radius: radius, inset: inset)
        return depth * (start + 4 * middle + end) / 6
    }

    @MainActor func testReverseTaperedCircularCutKeepsLastValidPreviewAfterCollapse() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(48, 34), thickness: 14)
        let center = Point2(13, 17), radius = 4.0, depth = 8.0
        let profile = try await add(Feature.sketch(.circleDraft(center, radius: radius), offset: 14), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.setSweepDirection(.reverse)
        document.changeCommand { $0.target = stock.version; $0.amount = "8 mm" }
        let command = try XCTUnwrap(document.command)
        let taper = try XCTUnwrap(ModelNumericInput(.extrudeDraftAngle, for: command, sketchSpace: .datum))
        let uncut = try document.firstBody()

        func verify(_ body: EvaluatedBody, degrees: Double) async throws {
            let endRadius = radius - depth * tan(degrees * .pi / 180)
            let removal = Double.pi * depth / 3 * (radius * radius + radius * endRadius + endRadius * endRadius)
            XCTAssertEqual(body.id, stock.id)
            assertSolid(body.scene.properties, volume: stock.scene.properties.volume - removal, volumeAccuracy: 1e-6)
            for (height, rimRadius) in [(14.0, radius), (6.0, endRadius)] {
                let key = try body.holeRim(center: center, height: height, radius: rimRadius)
                let length = try await service.measure(body.scene.solid, key: key, kind: .length).0
                XCTAssertEqual(length, 2 * .pi * rimRadius, accuracy: 1e-6)
            }
        }

        await document.previewCommand { taper.setText("12 deg", in: &$0) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let narrowed = try document.firstPreviewBody()
        try await verify(narrowed, degrees: 12)
        await document.changeAndWait { taper.setText("30 deg", in: &$0) }
        XCTAssertEqual(document.inputIssue?.fields, [.extrudeDraftAngle])
        XCTAssertTrue(document.inputIssue?.message.localizedCaseInsensitiveContains("collapse") == true)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === narrowed.scene.solid)
        XCTAssertTrue(document.part.bodies.first?.scene.solid === uncut.scene.solid)
        await document.changeAndApply { taper.setText("12 deg", in: &$0) }
        let cut = try XCTUnwrap(document.selectedRecord)
        let cutBody = try document.firstBody(), up = SIMD3<Double>(0, 0, 1)
        let floor = try await cutBody.planarFace(normal: up, offset: 6, geometry: service)
        let curvedFaceKeys = cutBody.scene.mesh.faceReferences.filter { !cutBody.scene.mesh.planarFaceKeys.contains($0.key) }
        XCTAssertEqual(curvedFaceKeys.count, 1)
        let wall = try XCTUnwrap(curvedFaceKeys.values.first)
        await document.editFeatureAndApply(cut.id) { taper.setText("-12 deg", in: &$0) }
        let widened = try document.firstBody()
        XCTAssertEqual(widened.version, cutBody.version)
        try await verify(widened, degrees: -12)
        let savedFloor = try await service.plane(ofFace: floor, on: widened.scene.solid)
        XCTAssertEqual(savedFloor.origin.z, 6, accuracy: 1e-7)
        let (wallArea, _) = try await service.measure(widened.scene.solid, key: wall, kind: .area)
        let growth = depth * tan(.pi / 15)
        XCTAssertEqual(wallArea, .pi * (2 * radius + growth) * hypot(depth, growth), accuracy: 1e-6)
        let reopened = try await saveAndReopenDocument(document, named: "Tapered Pocket.maccad", geometry: service).document
        try await verify(reopened.firstBody(), degrees: -12)
    }

    @MainActor func testTaperedCutRepeatsConicalToolInRectangularAndCircularPatterns() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(48, 34), thickness: 14)
        let centers = [Point2(12, 12), Point2(28, 12)], radius = 4.0, depth = 8.0, angle = Double.pi / 15
        let profile = try await add(Feature.sketch(.circleDraft(centers[0], radius: radius), offset: 14), to: history)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 16, rowSpacing: 0))
        let cut = Feature(.extrude(.init(distance: depth, direction: .reverse, mode: .cut, pattern: pattern, draftAngle: angle)),
                          inputs: [.profile(profile.id), .target(stock.version)])
        let endRadius = radius - depth * tan(angle)
        let oneRemoval = Double.pi * depth / 3 * (radius * radius + radius * endRadius + endRadius * endRadius)

        func verify(centers: [Point2]) async throws {
            let result = try firstBody(in: history)
            XCTAssertEqual(result.version, BodyVersion(stock.id, cut.id))
            assertSolid(result.scene.properties, volume: stock.scene.properties.volume - 2 * oneRemoval, volumeAccuracy: 1e-6)
            for center in centers {
                let entry = try result.holeRim(center: center, height: 14, radius: radius)
                let floor = try result.holeRim(center: center, height: 6, radius: endRadius)
                let entryLength = try await service.measure(result.scene.solid, key: entry, kind: .length).0
                let floorLength = try await service.measure(result.scene.solid, key: floor, kind: .length).0
                XCTAssertEqual(entryLength, 2 * .pi * radius, accuracy: 1e-6)
                XCTAssertEqual(floorLength, 2 * .pi * endRadius, accuracy: 1e-6)
            }
        }

        try await append(cut, to: history)
        try await verify(centers: centers)
        let circular = CutPattern.circular(try .init(count: 2, center: Point2(24, 17), sweep: 2 * .pi))
        try await editFeature(cut.id, in: history, checkDownstream: true) {
            $0.parameters = .extrude(.init(distance: depth, direction: .reverse, mode: .cut, pattern: circular, draftAngle: angle))
        }
        try await verify(centers: [centers[0], Point2(36, 22)])
    }

    @MainActor func testExtrusionStartOffsetMovesSymmetricStockCapsAndShellTogether() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try Feature.rectSketch(.zero, Point2(40, 30))
        func elevation(_ text: String) throws -> DocumentParameter {
            .init(name: "elevation", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }
        try await edit(history, editing: profile.id) {
            $0.manifest.setParameters(try [elevation("5 mm")])
            $0.manifest.features = [profile]
        }
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        XCTAssertTrue(document.viewportExtrusionStartGuide.isEmpty)
        document.setUsesStartOffset(true)
        document.changeCommand { $0.startOffset = "elevation"; $0.direction = .symmetric; $0.amount = "12" }
        XCTAssertEqual(document.viewportExtrusionStartGuide.count, 4)
        XCTAssertTrue(document.viewportExtrusionStartGuide.allSatisfy { $0.frame.origin.z == 5 })
        document.setUsesStartOffset(false)
        XCTAssertTrue(document.viewportExtrusionStartGuide.isEmpty)
        document.setUsesStartOffset(true)
        XCTAssertEqual(document.command?.startOffset, "elevation")
        await document.previewAndAssert()
        let solid = try document.firstPreviewBody()
        XCTAssertEqual(solid.scene.properties.minimum.z, -1, accuracy: 1e-7)
        XCTAssertEqual(solid.scene.properties.maximum.z, 11, accuracy: 1e-7)
        await document.changeAndWait { $0.startOffset = "100001" }
        XCTAssertEqual(document.inputIssue?.fields, [.startOffset]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === solid.scene.solid)
        await document.changeAndApply { $0.startOffset = "elevation" }
        let extrusion = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(extrusion.expressions, try capturedTestExpressions([.init(field: .startOffset, formula: try ParameterFormula("elevation", unit: .mm))], in: document.part.package.manifest))
        document.editSelected()
        XCTAssertEqual(document.command?.usesStartOffset, true)
        XCTAssertEqual(document.command?.startOffset, "elevation")
        document.cancelEditing()
        try await history.reopen(document.part.package)
        let stock = try bodyFor(extrusion.id, in: history)
        let cap = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let capFrame = try await service.frame(of: cap, on: stock.scene.solid)
        let attached = Feature(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(stock.version, cap)])
        let shell = try Feature(.shell(.init(thickness: 2)), inputs: [.target(stock.version), .face(stock.version, cap)])
        try await append([attached, shell], to: history)
        let original = try firstBody(in: history)
        XCTAssertEqual(original.id, stock.id); XCTAssertEqual(original.scene.properties.volume, 5_040, accuracy: 1e-6)
        let floor = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 1, geometry: service)
        var edited = history.current.package
        edited.manifest.setParameters(try [elevation("-7 mm")])
        let update = try await history.prepare(edited)
        XCTAssertTrue(update.downstreamProblems.isEmpty, update.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(update)
        let shifted = try XCTUnwrap(history.current.versions[original.version])
        XCTAssertEqual(shifted.scene.properties.minimum.z, -13, accuracy: 1e-7)
        XCTAssertEqual(shifted.scene.properties.maximum.z, -1, accuracy: 1e-7)
        XCTAssertEqual(shifted.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-6)
        let shiftedFloor = try await service.plane(ofFace: floor, on: shifted.scene.solid)
        XCTAssertEqual(shiftedFloor.origin.z, -11, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[attached.id]).frame.origin.z, -1, accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.versions[original.version]?.scene.properties.minimum.z, original.scene.properties.minimum.z)
        history.redo()
        XCTAssertEqual(history.current.versions[original.version]?.scene.properties.minimum.z, shifted.scene.properties.minimum.z)
        let reopened = try await roundTrip(history, in: directory, named: "Raised Enclosure.maccad")
        XCTAssertEqual(reopened.active[original.id], original.version)
        XCTAssertEqual(reopened.states[attached.id], .valid)
        let restored = try XCTUnwrap(reopened.versions[original.version])
        let restoredFloor = try await service.plane(ofFace: floor, on: restored.scene.solid)
        XCTAssertEqual(restoredFloor.origin.z, -11, accuracy: 1e-7)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == extrusion.id })
        XCTAssertEqual(saved.parameters, .extrude(.init(distance: 12, direction: .symmetric, startOffset: -7)))
        XCTAssertEqual(saved.expressions, extrusion.expressions)
    }

    @MainActor func testPlanarFaceBoundaryDistinguishesOuterPerimeterFromBore() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        _ = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        _ = try draft.positionedCircle(center: Point2(30, 20), radius: 5)
        let sketch = Feature.sketch(draft)
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let plate = try firstBody(in: history), mesh = plate.scene.mesh, solid = plate.scene.solid
        let top = try await plate.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: geometry)

        let outer = try await geometry.faceBoundaryEdges(ofFace: top, on: solid, scope: .outer)
        let all = try await geometry.faceBoundaryEdges(ofFace: top, on: solid, scope: .all)
        XCTAssertEqual(outer.count, 4); XCTAssertEqual(all.count, 5)
        XCTAssertEqual(outer, outer.sorted()); XCTAssertEqual(all, all.sorted())
        XCTAssertTrue(Set(outer).isSubset(of: Set(all)))
        let projected = try await geometry.projectionBoundaryEdges(ofFace: top, on: solid)
        XCTAssertEqual(projected, all)

        let rim = try XCTUnwrap(all.first(where: { !outer.contains($0) }))
        XCTAssertEqual(mesh.circularEdges.first(where: { $0.key == rim })?.radius, 5)
        let keys = try all.map { try XCTUnwrap(mesh.edgeReferences[$0]) }
        XCTAssertEqual(Set(keys).count, all.count)
        var lengths: [Double] = []
        for key in keys {
            let (length, _) = try await geometry.measure(solid, key: key, kind: .length)
            lengths.append(length)
        }
        for (length, expected) in zip(lengths.sorted(), [10 * Double.pi, 40, 40, 60, 60]) {
            XCTAssertEqual(length, expected, accuracy: 1e-7)
        }

        let bore = try XCTUnwrap(mesh.faceReferences.first { !mesh.planarFaceKeys.contains($0.key) }).value
        do {
            _ = try await geometry.faceBoundaryEdges(ofFace: bore, on: solid, scope: .outer)
            XCTFail("Expected the cylindrical bore face to be rejected.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.support])
        }
    }

    @MainActor func testProjectFaceBoundaryMakesAnEditableLinkedPlateWithItsOpening() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        var sourceDraft = SketchDraft()
        let sides = try sourceDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let circle = try sourceDraft.positionedCircle(center: Point2(30, 20), radius: 5)
        let sourceSketch = Feature.sketch(sourceDraft), sourceSweep = Feature.extrude(sourceSketch.id, distance: 8)
        try await append([sourceSketch, sourceSweep], to: history)
        let source = try firstBody(in: history)
        let cap = try await source.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let side = try await source.planarFace(normal: SIMD3(0, -1, 0), geometry: service)
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.showSketch(.init(name: "Matching Plate", frame: frame, support: .datum(.xy), planeOffset: .init(value: 12)))
        XCTAssertTrue(document.canProjectSketchFaceBoundary)
        document.beginSketchProjection(faceBoundary: true)
        XCTAssertEqual(document.sketchEdgeProjection?.construction, false)
        document.previewSketchProjection(.init(kind: .face, version: source.version, key: side),
                                         generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("parallel") == true)
        XCTAssertTrue(document.viewportSketchProjections.isEmpty)
        XCTAssertTrue(document.sketch?.draft.entities.isEmpty == true)
        XCTAssertTrue(document.sketch?.projectedEdges.isEmpty == true)
        let options = document.sketchProjectionFaceOptions(for: source.version)
        let pick = try XCTUnwrap(options.first { $0.key == cap })
        document.previewSketchProjection(pick, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.viewportSketchProjections.count, 5, document.error ?? "")
        XCTAssertEqual(document.viewportSketchProjections.compactMap { $0.curve.radius }, [5])
        XCTAssertTrue(document.viewportSketchProjections.flatMap(\.extentPoints).allSatisfy { abs($0.z - 12) < 1e-8 })
        document.setSketchProjectionConstruction(true)
        document.applySketchProjection()
        let guides = try XCTUnwrap(document.sketch)
        XCTAssertEqual(guides.projectedEdges.count, 5)
        XCTAssertTrue(guides.draft.entities.allSatisfy(\.construction)); XCTAssertEqual(guides.degreesOfFreedom, 0)
        document.undo()
        XCTAssertTrue(document.sketch?.draft.entities.isEmpty == true)
        XCTAssertTrue(document.sketch?.projectedEdges.isEmpty == true)
        document.redo()
        XCTAssertEqual(document.sketch?.projectedEdges, guides.projectedEdges)
        document.editSketch { draft in for index in draft.entities.indices { draft.entities[index].construction = false } }
        await document.waitUntilSketchSolved()
        let plate = try XCTUnwrap(document.sketch)
        XCTAssertTrue(plate.draft.entities.allSatisfy { !$0.construction }, document.error ?? "")
        XCTAssertEqual(plate.projectedEdges, guides.projectedEdges)
        document.beginSketchProjection(faceBoundary: true)
        document.previewSketchProjection(pick, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("already linked") == true)
        XCTAssertNil(document.sketchEdgeProjection?.solution)
        document.cancelSketchProjection()
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")
        try await history.reopen(document.part.package)
        let sweep = try await add(Feature.extrude(plate.id, distance: 3), to: history)
        let result = try bodyFor(sweep.id, in: history)
        XCTAssertEqual(result.scene.properties.volume, (2400 - 25 * .pi) * 3, accuracy: 1e-6)
        XCTAssertEqual(result.scene.properties.minimum.z, 12, accuracy: 1e-7)
        let width = try XCTUnwrap(sourceDraft.constraints.firstIndex {
            $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)]
        })
        let radius = try XCTUnwrap(sourceDraft.constraints.firstIndex { $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)] })
        sourceDraft.constraints[width].value = .scalar(70)
        sourceDraft.constraints[radius].value = .scalar(7)
        var changed = history.current.package
        changed.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: sourceDraft))
        let preview = try await history.prepare(changed, editing: sourceSketch.id)
        XCTAssertTrue(preview.downstreamProblems.isEmpty, preview.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(preview)
        let updated = try XCTUnwrap(history.current.versions[result.version])
        XCTAssertEqual(updated.scene.properties.volume, (2800 - 49 * .pi) * 3, accuracy: 1e-6)
        XCTAssertEqual(history.current.sketches[plate.id]?.solution.sketch.entities.compactMap { $0.curve.radius }, [7])
        history.undo()
        XCTAssertEqual(history.current.versions[result.version]?.scene.properties.volume, result.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[result.version]?.scene.properties.volume, updated.scene.properties.volume)
        let reopened = try await roundTrip(history, in: directory, named: "Linked Face Boundary.maccad")
        XCTAssertEqual(reopened.active[result.id], result.version)
        let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == plate.id })
        XCTAssertEqual(restored.projectedEdgeInputs, plate.projectedEdges)
        let restoredSketch = try XCTUnwrap(reopened.sketches[plate.id]?.solution.sketch)
        XCTAssertTrue(restoredSketch.entities.allSatisfy { !$0.construction })
        XCTAssertEqual(restoredSketch.entities.map(\.id), plate.draft.entities.map(\.id))
        let restoredBody = try XCTUnwrap(reopened.versions[result.version])
        XCTAssertEqual(restoredBody.scene.properties.volume, updated.scene.properties.volume, accuracy: 1e-6)
    }

    @MainActor func testThinWallExtrudeReplaysAnEditedArcPathAndNamedThickness() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy), line = CADID(), arc = CADID()
        func path(_ length: Double) -> SketchDraft {
            SketchDraft(entities: [SketchEntity(.line(.zero, Point2(length, 0)), id: line),
                SketchEntity(.arc(center: Point2(length, 10), radius: 10, startAngle: 3 * .pi / 2, sweep: .pi / 2), id: arc)
            ])
        }
        func wall(_ value: String) throws -> DocumentParameter {
            .init(name: "wall_thickness", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }
        let sketch = Feature.sketch(path(20))
        let extrusion = Feature.extrude(sketch.id, distance: 8, direction: .symmetric, thinWallThickness: 2, expressions: [.init(field: .thinWallThickness,
                                                    formula: try ParameterFormula("wall_thickness", unit: .mm))])
        try await edit(history, editing: extrusion.id) {
            $0.manifest.setParameters(try [wall("2 mm")])
            $0.manifest.features = [sketch, extrusion]
        }
        let original = try firstBody(in: history)
        XCTAssertEqual(original.scene.properties.volume, (20 + 5 * .pi) * 16, accuracy: 1e-7)
        XCTAssertEqual(original.scene.properties.minimum.z, -4, accuracy: 1e-7)
        let cap = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: geometry)
        let capFrame = try await geometry.frame(of: cap, on: original.scene.solid)
        let attachment = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                 inputs: [.face(original.version, cap)], to: history)
        var edited = history.current.package
        edited.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: path(24)))
        edited.manifest.setParameters(try [wall("3 mm")])
        let draft = try await history.prepare(edited, editing: sketch.id)
        XCTAssertTrue(draft.downstreamProblems.isEmpty, draft.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(draft)
        let expectedVolume = (24 + 5 * Double.pi) * 24
        let editedBody = try XCTUnwrap(history.current.versions[original.version])
        XCTAssertEqual(editedBody.scene.properties.volume, expectedVolume, accuracy: 1e-7)
        XCTAssertEqual(history.current.states[attachment.id], .valid)
        history.undo()
        XCTAssertEqual(history.current.versions[original.version]?.scene.properties.volume, original.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[original.version]?.scene.properties.volume, editedBody.scene.properties.volume)
        let reopened = try await roundTrip(history, named: "Curved Rib.maccad")
        XCTAssertEqual(reopened.active[original.id], original.version)
        XCTAssertEqual(reopened.states[attachment.id], .valid)
        let reopenedBody = try XCTUnwrap(reopened.versions[original.version])
        XCTAssertEqual(reopenedBody.scene.properties.volume, expectedVolume, accuracy: 1e-7)
        let reopenedCap = try await geometry.plane(ofFace: cap, on: reopenedBody.scene.solid)
        XCTAssertEqual(reopenedCap.origin.z, 4, accuracy: 1e-7)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == extrusion.id }?.expressions, try capturedTestExpressions(extrusion.expressions, in: reopened.package.manifest))
    }

    func testThinWallDerivesMiteredAndCircularProfilesAndRejectsBranches() async throws {
        let lead = SketchEntity(.line(.zero, Point2(20, 0))), end = SketchEntity(.line(Point2(20, 10), Point2(20, 0)))
        let branch = SketchEntity(.line(Point2(20, 0), Point2(32, 0)))
        let construction = SketchEntity(branch.curve, construction: true)
        let path = SketchDraft(entities: [lead, end, construction]), section = try path.thinWallProfile(thickness: 2)
        let wider = try path.thinWallProfile(thickness: 3)
        XCTAssertEqual(Set(section.entities.map(\.id)), Set(wider.entities.map(\.id)))
        let miter = try await geometry.extrude(section, frame: SketchFrame(.xy), distance: 7)
        XCTAssertEqual(miter.count, 1)
        let miterScene = try await geometry.scene(for: XCTUnwrap(miter.first).solid)
        XCTAssertEqual(miterScene.properties.volume, 420, accuracy: 1e-7)
        let circle = SketchDraft.circleDraft(.zero, radius: 12), annulus = try circle.thinWallProfile(thickness: 2)
        XCTAssertEqual(annulus.entities.compactMap { $0.curve.radius }.sorted(), [11, 13])
        let ring = try await geometry.extrude(annulus, frame: SketchFrame(.xy), distance: 5)
        XCTAssertEqual(ring.count, 1)
        let ringScene = try await geometry.scene(for: XCTUnwrap(ring.first).solid)
        XCTAssertEqual(ringScene.properties.volume, 240 * .pi, accuracy: 1e-7)
        XCTAssertThrowsError(try circle.thinWallProfile(thickness: 24))
        XCTAssertThrowsError(try SketchDraft(entities: [lead, end, branch]).thinWallProfile(thickness: 2))
    }

    @MainActor func testThinWallThroughCutRepeatsWithTheExistingRectangularPattern() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let (body, _) = try await makeStock(in: history, thickness: 8)
        let centerline = SketchDraft(entities: [SketchEntity(.line(Point2(12, 10), Point2(42, 10)))])
        let path = try await add(.sketch(.init(frame: frame, draft: centerline, planeOffset: 8)), inputs: [.datum(.xy)], to: history)
        let grid = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 12)
        let cut = try await add(Feature.extrude(path.id, distance: 8, direction: .reverse, mode: .cut, extent: .throughAll, pattern: .rectangular(grid), extraInputs: [.target(body.version)], thinWallThickness: 3), to: history)
        let result = try firstBody(in: history)
        XCTAssertEqual(result.id, body.id); XCTAssertEqual(result.version.featureId, cut.id)
        XCTAssertEqual(result.scene.properties.volume, 17_760, accuracy: 1e-7)
    }

    @MainActor func testLinkedInstanceRebuildsNamedSourceAndPlacementThroughUndoAndReopen() async throws {
        let service = geometry
        let (history, source, stock) = try await makeStockHistory(size: Point2(8, 6), thickness: 4, geometry: service)
        func parameters(depth: Int, offset: Int) throws -> [DocumentParameter] {
            [
                .init(name: "blank_depth", kind: .length, formula: try .init("\(depth) mm", unit: .mm)),
                .init(name: "link_offset", kind: .length, formula: try .init("\(offset) mm", unit: .mm)),
                .init(name: "link_turn", kind: .angle, formula: try .init("90 deg", unit: .mm))
            ]
        }
        try await setParameters(parameters(depth: 4, offset: 30), in: history)
        try await editFeature(stock.id, in: history) {
            $0.expressions = [.init(field: .amount, formula: try .init("blank_depth", unit: .mm))]
        }
        XCTAssertTrue(try history.setBodyAppearance(.aluminum, for: source.id))
        let link = try await add(.bodyInstance(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(30, 10, 3),
                                                     pivot: .bodyCentroid)),
                                 inputs: [.target(source.version)], name: "Placed Blank",
                                 expressions: [
                                    .init(field: .translation(0), formula: try .init("link_offset", unit: .mm)),
                                    .init(field: .rotation(2), formula: try .init("link_turn", unit: .mm))
                                 ], to: history)
        let copy = try bodyFor(link.id, in: history)
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(history.current.package.manifest.bodies.first { $0.id == copy.id }?.appearance, .aluminum)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: copy.id))
        let face = try await copy.planarFace(normal: SIMD3(0, 0, 1), offset: 7, geometry: service)
        let initialSupport = try await service.frame(of: face, on: copy.scene.solid)
        let attachment = try await add(.sketch(.init(frame: initialSupport, draft: try .rectangle(.zero, Point2(2, 1)))),
                                       inputs: [.face(copy.version, face)], name: "Sketch on Instance", to: history)

        func check(_ part: PartEvaluation, depth: Double, offset: Double) throws {
            XCTAssertEqual(part.active, [source.id: source.version, copy.id: copy.version])
            XCTAssertNil(part.consumer(of: source.version))
            let stock = try XCTUnwrap(part.versions[source.version])
            let placed = try XCTUnwrap(part.versions[copy.version])
            XCTAssertEqual(stock.scene.properties.volume, 48 * depth, accuracy: 1e-7)
            XCTAssertEqual(placed.scene.properties.volume, stock.scene.properties.volume, accuracy: 1e-7)
            assertDistance(placed.scene.properties.minimum, SIMD3(offset + 1, 9, 3), accuracy: 1e-7)
            assertDistance(placed.scene.properties.maximum, SIMD3(offset + 7, 17, 3 + depth), accuracy: 1e-7)
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == link.id })
            XCTAssertEqual(feature.outputs, [.init(copy.id, .create, Feature.bodyInstanceOutputKey(for: source.id))])
            XCTAssertEqual(feature.inputs, [.target(source.version)])
            let ancestry = try XCTUnwrap(part.independentBodyCopy(copy.version, producedBy: feature))
            XCTAssertEqual(ancestry.source, source.version)
            guard case .move(let rotation, let translation) = ancestry.placement else {
                return XCTFail("Expected the evaluated rigid placement.")
            }
            assertDistance(rotation.act(SIMD3(4, 3, depth)) + translation, SIMD3(offset + 4, 13, depth + 3), accuracy: 1e-7)
            XCTAssertEqual(part.states[attachment.id], .valid)
            let frame = try XCTUnwrap(part.sketches[attachment.id]?.supportFrame)
            assertDistance(frame.normal, initialSupport.normal, accuracy: 1e-7)
            XCTAssertEqual(frame.origin.z, depth + 3, accuracy: 1e-7)
            XCTAssertEqual(part.package.manifest.bodies.first { $0.id == source.id }?.appearance, .aluminum)
            XCTAssertEqual(part.package.manifest.bodies.first { $0.id == copy.id }?.appearance, .steel)
        }
        try check(history.current, depth: 4, offset: 30)
        try await setParameters(parameters(depth: 9, offset: 50), in: history, checkDownstream: true)
        try check(history.current, depth: 9, offset: 50)
        history.undo()
        try check(history.current, depth: 4, offset: 30)
        history.redo()
        try check(history.current, depth: 9, offset: 50)
        try await check(roundTrip(history, named: "Linked Instance.maccad"), depth: 9, offset: 50)
    }

    @MainActor func testMakeInstanceIndependentCopiesMachiningAndKeepsDownstreamReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let parameters = try [
            DocumentParameter(name: "sheet_thickness", kind: .length, formula: .init("6 mm", unit: .mm)),
            DocumentParameter(name: "blank_depth", kind: .length, formula: .init("sheet_thickness + 2 mm", unit: .mm)),
            DocumentParameter(name: "bore_diameter", kind: .length, formula: .init("6 mm", unit: .mm)),
            DocumentParameter(name: "placement_x", kind: .length, formula: .init("65 mm", unit: .mm))
        ]
        try await setParameters(parameters, in: history)
        let profile = try await add(Feature.rectSketch(.zero, Point2(40, 30), dimensioned: true), to: history)
        var extrusion = Feature.extrude(profile.id, distance: 8)
        extrusion.expressions = [.init(field: .amount, formula: try .init("blank_depth", unit: .mm))]
        try await append(extrusion, to: history)
        let stock = try firstBody(in: history), support = try await stock.topFace(at: 8, geometry: service)
        let point = SIMD3<Double>(20, 15, 8) - support.frame.origin
        let center = Point2(simd_dot(point, support.frame.xDirection), simd_dot(point, support.frame.yDirection))
        let hole = try await add(.hole(.init(frame: support.frame, center: center, diameter: 6, depth: .throughAll)),
                                 inputs: [.target(stock.version), .face(stock.version, support.key)],
                                 expressions: [.init(field: .diameter, formula: .init("bore_diameter", unit: .mm))], to: history)
        let drilled = try firstBody(in: history)
        let rim = try drilled.holeRim(center: Point2(20, 15), height: 8, radius: 3)
        let finish = try await add(.fillet(0.4), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
        let source = try bodyFor(finish.id, in: history)
        let turn = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(65, 0, 4), pivot: .bodyCentroid)
        let instance = try await add(.bodyInstance(turn), inputs: [.target(source.version)], name: "Local plate",
                                     expressions: [.init(field: .translation(0), formula: .init("placement_x", unit: .mm))], to: history)
        let detached = try bodyFor(instance.id, in: history)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: detached.id))
        let attached = try await detached.topFace(at: 12, geometry: service)
        let witness = try await add(.sketch(.init(frame: attached.frame, draft: .rectangle(.zero, Point2(3, 3)))),
                                    inputs: [.face(detached.version, attached.key)], name: "Existing face sketch", to: history)
        let follower = try await add(.bodyInstance(.init(translation: SIMD3(0, 60, 0))), inputs: [.target(detached.version)], to: history)
        let followerBody = try bodyFor(follower.id, in: history)
        let followerRim = try followerBody.holeRim(center: Point2(85, 75), height: 4, radius: 3)
        let followerFinish = try await add(.fillet(0.25), inputs: [.target(followerBody.version), .edge(followerBody.version, followerRim)], to: history)
        let before = history.current

        let candidate = try await history.prepareIndependentInstance(instance.id)
        XCTAssertEqual(history.current.package.manifest, before.package.manifest, "Preparation publishes no edits.")
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        let proposed = candidate.result, oldIDs = Set(before.package.manifest.features.map(\.id))
        let cloned = proposed.package.manifest.features.filter { !oldIDs.contains($0.id) }
        XCTAssertEqual(cloned.map { $0.parameters.title }, [profile, extrusion, hole, finish].map { $0.parameters.title })
        let oldFeatures = [profile, extrusion, hole, finish, witness, follower, followerFinish]
        for feature in oldFeatures {
            XCTAssertEqual(proposed.states[feature.id], .valid, "\(feature.name) must survive the independent copy.")
        }
        for feature in cloned { XCTAssertEqual(proposed.states[feature.id], .valid, feature.name) }
        let moved = try XCTUnwrap(proposed.package.manifest.features.first { $0.id == instance.id })
        guard case .transform = moved.parameters else { return XCTFail("The original occurrence should retain an editable placement.") }
        XCTAssertEqual(proposed.active, before.active)
        XCTAssertEqual(proposed.package.manifest.bodies, before.package.manifest.bodies)
        let placed = try XCTUnwrap(proposed.versions[detached.version]), placedBounds = placed.scene.properties
        XCTAssertEqual(placedBounds.volume, detached.scene.properties.volume, accuracy: 1e-6)
        assertDistance(placedBounds.minimum, detached.scene.properties.minimum, accuracy: 1e-7)
        assertDistance(placedBounds.maximum, detached.scene.properties.maximum, accuracy: 1e-7)
        let retainedSketch = try XCTUnwrap(proposed.package.manifest.features.first { $0.id == witness.id })
        guard case .face(let supportVersion, let supportKey)? = retainedSketch.inputs.first else {
            return XCTFail("The existing sketch should keep its planar support.")
        }
        XCTAssertEqual(supportVersion, detached.version)
        let unchangedReference = try await service.frame(of: supportKey, on: placed.scene.solid)
        assertDistance(unchangedReference.origin, attached.frame.origin, accuracy: 1e-7)

        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.features, before.package.manifest.features)
        XCTAssertEqual(history.current.package.manifest.parameters, before.package.manifest.parameters)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.features, proposed.package.manifest.features)
        let clonedDefinitions = (proposed.package.manifest.parameters ?? []).filter { definition in
            !parameters.contains { $0.name == definition.name }
        }
        XCTAssertEqual(clonedDefinitions.count, parameters.count)
        let copiedExtrusion = try XCTUnwrap(cloned.first { $0.parameters.title == "Extrude" })
        let copiedDepthName = try XCTUnwrap(copiedExtrusion.expressions.first?.formula.references().first)
        let copiedDepth = try XCTUnwrap(clonedDefinitions.first { $0.name == copiedDepthName })
        let copiedThickness = try XCTUnwrap(copiedDepth.formula.references().first)
        XCTAssertTrue(clonedDefinitions.contains { $0.name == copiedThickness })
        let copiedDepthID = try XCTUnwrap(proposed.package.manifest.parameterIdentity(named: copiedDepthName))
        let copiedThicknessID = try XCTUnwrap(proposed.package.manifest.parameterIdentity(named: copiedThickness))
        XCTAssertEqual(copiedExtrusion.expressions.first?.formula.parameterBindings, [copiedDepthName: copiedDepthID])
        XCTAssertEqual(copiedDepth.formula.parameterBindings, [copiedThickness: copiedThicknessID])
        XCTAssertNotEqual(copiedThicknessID, before.package.manifest.parameterIdentity(named: "sheet_thickness"))
        XCTAssertEqual(proposed.package.manifest.parameterIdentity(named: "sheet_thickness"),
                       before.package.manifest.parameterIdentity(named: "sheet_thickness"))
        func setLengths(_ edits: [String: String]) async throws {
            let full = try XCTUnwrap(history.current.package.manifest.parameters)
            let revised = try full.map { value in
                guard let edit = edits[value.name] else { return value }
                return try DocumentParameter(name: value.name, kind: value.kind, formula: .init(edit, unit: .mm))
            }
            try await setParameters(revised, in: history, checkDownstream: true)
        }

        try await setLengths(["sheet_thickness": "10 mm", "bore_diameter": "8 mm", "placement_x": "75 mm"])
        let sourceEdited = try XCTUnwrap(history.current.versions[source.version]).scene.properties
        XCTAssertEqual(sourceEdited.maximum.z, 12, accuracy: 1e-7)
        let copyUnchanged = try XCTUnwrap(history.current.versions[detached.version]).scene.properties
        assertDistance(copyUnchanged.maximum, placedBounds.maximum, accuracy: 1e-7)
        XCTAssertEqual(copyUnchanged.volume, placedBounds.volume, accuracy: 1e-6)

        try await setLengths([copiedThickness: "7 mm"])
        let reopened = try await roundTrip(history, named: "Independent Plate.maccad")
        let modified = try XCTUnwrap(reopened.versions[detached.version]).scene.properties
        XCTAssertEqual(modified.maximum.z, 13, accuracy: 1e-7)
        XCTAssertGreaterThan(modified.volume, placedBounds.volume)
        XCTAssertEqual(try XCTUnwrap(reopened.versions[source.version]).scene.properties.volume, sourceEdited.volume, accuracy: 1e-6)
        XCTAssertEqual(reopened.states[witness.id], .valid)
        XCTAssertEqual(reopened.states[followerFinish.id], .valid)
        XCTAssertEqual(try XCTUnwrap(reopened.versions[followerBody.version]).scene.properties.volume, modified.volume, accuracy: 1e-6)
    }

    @MainActor func testMakeInstanceIndependentKeepsItsFaceFinish() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8, geometry: service)
        let turn = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(65, 0, 4), pivot: .bodyCentroid)
        let link = try await add(.bodyInstance(turn), inputs: [.target(stock.version)], to: history)
        let instance = try bodyFor(link.id, in: history), top = try await instance.topFace(at: 12, geometry: service)
        XCTAssertTrue(try history.setFaceFinish(.brass, on: instance.id, reference: top.key))

        try history.commit(await history.prepareIndependentInstance(link.id))
        let independent = try XCTUnwrap(history.current.versions[instance.version]), mesh = independent.scene.mesh
        let record = try XCTUnwrap(history.current.package.manifest.bodies.first { $0.id == instance.id })
        XCTAssertEqual(Array(record.faceFinishes.values), [.brass])
        let key = try XCTUnwrap(record.faceFinishes.keys.first)
        let ordinal = try XCTUnwrap(mesh.faceOrdinal(for: mesh.preferredFaceReference(key)))
        let center = try await service.measure(independent.scene.solid, key: "", kind: .area, meshOrdinal: ordinal).1
        let expected = try await service.measure(instance.scene.solid, key: top.key, kind: .area).1
        assertDistance(center, expected, accuracy: 1e-5)
    }

    @MainActor func testMakeStepInstanceIndependentKeepsImportedStockAfterTheSourceIsSuppressed() async throws {
        let service = geometry, document = try makeDocument(geometry: service)
        defer { document.cancelOperations() }
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        XCTAssertNil(document.error)
        let imported = try firstBody(in: document.part), source = imported.version
        let history = makeHistory(geometry: service)
        history.open(document.part)
        let originalImport = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == source.featureId })
        guard case .importSTEP(_, let originalParts) = originalImport.parameters else { return XCTFail("Expected native STEP stock.") }
        let transform = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(50, 4, 6))
        let link = try await add(.bodyInstance(transform), inputs: [.target(source)], to: history)
        let initial = try bodyFor(link.id, in: history)
        let candidate = try await history.prepareIndependentInstance(link.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try await edit(history, deletingOrSuppressing: originalImport.id, checkDownstream: true) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == originalImport.id })
            package.manifest.features[index].enabled = false
        }
        let reopened = try await roundTrip(history, named: "Independent STEP.maccad")
        XCTAssertNil(reopened.active[source.bodyId]); XCTAssertEqual(reopened.active[initial.id], initial.version)
        let independent = try XCTUnwrap(reopened.versions[initial.version])
        XCTAssertEqual(independent.scene.properties.volume, initial.scene.properties.volume, accuracy: 1e-6)
        assertDistance(independent.scene.properties.minimum, initial.scene.properties.minimum, accuracy: 1e-7)
        assertDistance(independent.scene.properties.maximum, initial.scene.properties.maximum, accuracy: 1e-7)
        XCTAssertEqual(independent.rgba, initial.rgba)
        let copy = try XCTUnwrap(reopened.package.manifest.features.first { $0.enabled && $0.parameters.title == "Import STEP" })
        guard case .importSTEP(_, let copiedParts) = copy.parameters else { return XCTFail("Expected an independent STEP import.") }
        let originalPart = try XCTUnwrap(originalParts.first), copiedPart = try XCTUnwrap(copiedParts.first)
        XCTAssertEqual(copiedPart.payloadPath, originalPart.payloadPath)
        XCTAssertEqual(copiedPart.sourceUnit, originalPart.sourceUnit)
        XCTAssertEqual(copiedPart.millimetersPerSourceUnit, 25.4, accuracy: 1e-8)
    }

    @MainActor func testMakeInstanceIndependentRejectsSharedCutterWithoutChangingTheDocument() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let (_, toolFeature) = try await makeStock(in: history, size: Point2(5, 5), origin: Point2(10, 10), thickness: 10)
        let tool = try bodyFor(toolFeature.id, in: history)
        let cut = try await add(.boolean(.cut, keepTool: true), inputs: [.target(stock.version), .tool(tool.version)],
                                name: "Shared cutter", to: history)
        let version = BodyVersion(stock.id, cut.id)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(60, 0, 0))), inputs: [.target(version)], to: history)
        let current = history.current
        do {
            _ = try await history.prepareIndependentInstance(link.id)
            XCTFail("An independent copy cannot use the original shared cutter.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Shared cutter"), error.localizedDescription)
        }
        XCTAssertEqual(history.current.package.manifest, current.package.manifest)
        XCTAssertEqual(history.current.active, current.active)
    }

    @MainActor func testLinkedInstanceInsertionRedirectsLaterReadersAndTheOriginalConsumer() async throws {
        let (history, source, _) = try await makeStockHistory(size: Point2(8, 6), thickness: 4)
        let (_, otherStock) = try await makeStock(in: history, size: Point2(2, 2), origin: Point2(-20, 0), thickness: 2)
        let other = try bodyFor(otherStock.id, in: history)
        func addLink(_ source: BodyVersion, x: Double) async throws -> (Feature, BodyVersion) {
            let feature = try await add(.bodyInstance(.init(translation: SIMD3(x, 0, 0))), inputs: [.target(source)], to: history)
            return (feature, try bodyFor(feature.id, in: history).version)
        }
        let earlier = try await addLink(source.version, x: 25), firstAfter = try await addLink(source.version, x: 55)
        let unrelated = try await addLink(other.version, x: -25)
        let secondAfter = try await addLink(source.version, x: 85)
        let consumer = try await add(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(source.version)], to: history)
        let advancedSource = BodyVersion(source.id, consumer.id)
        let downstream = try await addLink(advancedSource, x: 115)
        let inserted = Feature(.bodyScale(try .init(factor: 2)), inputs: [.target(source.version)])
        let updatedSource = BodyVersion(source.id, inserted.id)
        let strict = try await history.prepareInsertion(inserted, before: firstAfter.0.id, continuingBody: false)
        XCTAssertEqual(Set(strict.downstreamProblems.map(\.id)), [firstAfter.0.id, secondAfter.0.id, consumer.id, downstream.0.id])
        let continuation = try await history.prepareInsertion(inserted, before: firstAfter.0.id, continuingBody: true)
        XCTAssertEqual(continuation.insertionContinuation, consumer.id)
        XCTAssertTrue(continuation.downstreamProblems.isEmpty)
        try history.commit(continuation)

        func check(_ part: PartEvaluation) throws {
            func readTarget(_ feature: Feature) -> [FeatureInput]? {
                part.package.manifest.features.first { $0.id == feature.id }?.inputs
            }
            XCTAssertEqual(readTarget(earlier.0), [.target(source.version)])
            XCTAssertEqual(readTarget(unrelated.0), [.target(other.version)])
            XCTAssertEqual(readTarget(firstAfter.0), [.target(updatedSource)])
            XCTAssertEqual(readTarget(secondAfter.0), [.target(updatedSource)])
            XCTAssertEqual(readTarget(consumer), [.target(updatedSource)])
            XCTAssertEqual(readTarget(downstream.0), [.target(advancedSource)])
            XCTAssertEqual(part.active[source.id], advancedSource)
            for (feature, version, volume) in [
                (earlier.0, earlier.1, 192.0), (unrelated.0, unrelated.1, 8.0),
                (firstAfter.0, firstAfter.1, 1536.0), (secondAfter.0, secondAfter.1, 1536.0), (downstream.0, downstream.1, 1536.0)
            ] {
                XCTAssertEqual(part.states[feature.id], .valid); XCTAssertEqual(part.active[version.bodyId], version)
                XCTAssertEqual(try XCTUnwrap(part.versions[version]).scene.properties.volume, volume, accuracy: 1e-7)
            }
        }
        try check(history.current)
        history.undo()
        XCTAssertEqual(history.current.active[firstAfter.1.bodyId], firstAfter.1)
        XCTAssertEqual(try XCTUnwrap(history.current.versions[firstAfter.1]).scene.properties.volume, 192, accuracy: 1e-7)
        history.redo()
        try check(history.current)
        try await check(roundTrip(history, named: "Edited Instance Source.maccad"))
    }

    func testSolidGridAngleValidationAndLegacyArchive() throws {
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let old = Data(#"{"columns":3,"rows":2,"columnSpacing":-10,"rowSpacing":5}"#.utf8)
        let restored = try decoder.decode(CutPattern.self, from: old)
        guard case .rectangular(let original) = restored else { return XCTFail("Expected a grid.") }
        XCTAssertEqual(original.angle, 0)
        XCTAssertFalse(String(decoding: try encoder.encode(restored), as: UTF8.self).contains("angle"))
        func pattern(_ angle: Double) throws -> CutPattern {
            .rectangular(try .init(columns: 3, rows: 2, columnSpacing: -10, rowSpacing: 5, angle: angle))
        }
        for angle in [-7.0, 7, .nan, .infinity] {
            XCTAssertThrowsError(try pattern(angle)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gridAngle])
            }
        }
        for angle in [2 * Double.pi, -2 * Double.pi] {
            XCTAssertEqual(try pattern(angle).instanceTransforms, restored.instanceTransforms)
        }
        let turned = try pattern(atan2(4.0, 3.0))
        XCTAssertEqual(try decoder.decode(CutPattern.self, from: encoder.encode(turned)), turned)
        // Column = (−6, −8), row = (−4, 3). A nonzero station
        // translates an off-origin point without rotating it.
        let transform = try XCTUnwrap(turned.instanceTransforms.last)
        assertDistance(transform.apply(to: Point2(2, 6)), Point2(-14, -7))
    }

    @MainActor func testBodyGridAngleFollowsSignedXZOffsetsThroughZero() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), origin: Point2(3, 5), thickness: 3)
        let layout = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -10, rowSpacing: 5)
        let params = try BodyPatternParameters(plane: .xz, pattern: .rectangular(layout),
                                               omittedPositions: [.rectangular(row: 1, column: 2)])
        func turn(_ degrees: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "grid_turn", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
        }
        try await setParameters([turn(90)], in: history)
        let feature = try await add(.bodyPattern(params), inputs: [.target(seed.version)],
                                    expressions: [.init(field: .gridAngle, formula: .init("grid_turn", unit: .mm))], to: history)
        let initial = history.current.bodies.filter { $0.version.featureId == feature.id }
        XCTAssertEqual(initial.count, 2)
        let corner = try XCTUnwrap(initial.first { $0.scene.properties.minimum.z < -5 })
        func check(_ part: PartEvaluation, _ minimum: SIMD3<Double>) throws {
            XCTAssertEqual(part.active[seed.id], seed.version); XCTAssertEqual(part.bodies.count, 3)
            let copy = try XCTUnwrap(part.versions[corner.version])
            assertSolid(copy.scene.properties, volume: 24, min: minimum, max: minimum + SIMD3(4, 2, 3))
        }
        try check(history.current, SIMD3(-2, 5, -10))
        try await setParameters([turn(0)], in: history, checkDownstream: true)
        try check(history.current, SIMD3(-7, 5, 5))
        try await setParameters([turn(-90)], in: history, checkDownstream: true)
        try await check(roundTrip(history, named: "Turned body grid.maccad"), SIMD3(8, 5, 10))
    }

    @MainActor func testGridAngleTranslatesExtrudedAndRevolvedCuts() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 20), origin: Point2(-10, -10), thickness: 8)
        // The local negative row direction turns onto +X in both XY and XZ.
        let grid = try CutPattern.rectangular(.init(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: -14))
        let angle = FeatureExpression(field: .gridAngle, formula: try .init("90 deg", unit: .mm))
        let drill = try await add(Feature.sketch(.circleDraft(radius: 1)), to: history)
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll, pattern: grid)),
                                inputs: [.profile(drill.id), .target(stock.version)], expressions: [angle], to: history)
        let path = try await add(Feature.rectSketch(Point2(2, 6), Point2(4, 9), on: .xz), to: history)
        let grooves = try await add(.revolve(.init(angle: 2 * .pi, mode: .cut, axis: .sketchY, pattern: grid)),
                                    inputs: [.profile(path.id), .target(BodyVersion(stock.id, cut.id))],
                                    expressions: [angle], to: history)
        let body = try bodyFor(grooves.id, in: history), mesh = body.scene.mesh
        assertSolid(body.scene.properties, volume: 6400 - 64 * .pi, volumeAccuracy: 1e-6)
        for x in [0.0, 14] {
            for radius in [1.0, 2, 4] {
                let center = SIMD3(x, 0, 8)
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs($0.radius - radius) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                }, "Missing rim of radius \(radius) at \(center)")
            }
        }
    }

    @MainActor func testBodyPatternSkipRestoresTheSameCopyAfterGridResizeAndReplay() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 10, rowSpacing: -8)
        let skip = HolePatternPosition.rectangular(row: 2, column: 2)
        func parameters(_ omissions: Set<HolePatternPosition>) throws -> Feature.Parameters {
            .bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid), omittedPositions: omissions))
        }
        XCTAssertThrowsError(try parameters([.rectangular(row: 1, column: 1)]))
        XCTAssertThrowsError(try parameters([.circular(instance: 2)]))
        let feature = Feature(try parameters([]), inputs: [.target(seed.version)],
                              expressions: [.init(field: .columns, formula: try ParameterFormula("width_count", unit: .mm))])
        func dimensions(_ columns: Int) throws -> [DocumentParameter] {
            [.init(name: "width_count", kind: .number, formula: try .init(String(columns), unit: .mm))]
        }
        try await edit(history, editing: feature.id) {
            $0.manifest.setParameters(try dimensions(2))
            $0.manifest.features.append(feature)
        }
        let position = SIMD3<Double>(10, -8, 0)
        let missing = try XCTUnwrap(history.current.bodies.first { $0.scene.properties.minimum == position })
        XCTAssertTrue(try history.setBodyAppearance(.copper, for: missing.id))
        let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == feature.id })
        try await edit(history, editing: feature.id) {
            $0.manifest.features[index].parameters = try parameters([skip])
            $0.manifest.setParameters(try dimensions(3))
        }
        let replay = try await roundTrip(history, named: "Vacant Socket.maccad")
        XCTAssertNil(replay.active[missing.id]); XCTAssertEqual(replay.bodies.count, 5)
        XCTAssertTrue(replay.bodies.contains { $0.scene.properties.minimum == SIMD3(20, -8, 0) })
        XCTAssertFalse(replay.bodies.contains { $0.scene.properties.minimum == position })
        let document = try await openDocument(copyOf: replay.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.editFeature(feature.id)
        XCTAssertEqual(document.command?.omittedBodyPositions, [skip])
        await document.applyCommand { $0.omittedBodyPositions = [] }
        XCTAssertEqual(document.part.versions[missing.version]?.scene.properties.minimum, position)
        XCTAssertEqual(document.part.package.manifest.bodies.first { $0.id == missing.id }?.appearance, .copper)
    }

    @MainActor func testBodyPatternKeepsSourceAndRestoresNamedCopyAfterCountChanges() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        XCTAssertTrue(try history.setBodyAppearance(.copper, for: seed.id))
        func definitions(rows: Int, spacing: Int) throws -> [DocumentParameter] {
            [.init(name: "row_count", kind: .number, formula: try ParameterFormula("\(rows)", unit: .mm)),
                .init(name: "row_pitch", kind: .length, formula: try ParameterFormula("\(spacing) mm", unit: .mm))
            ]
        }
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -15, rowSpacing: 11)
        let pattern = Feature(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid))), inputs: [.target(seed.version)],
                              expressions: [.init(field: .rows, formula: try ParameterFormula("row_count", unit: .mm)),
                                            .init(field: .rowSpacing, formula: try ParameterFormula("row_pitch", unit: .mm))])
        try await edit(history, editing: pattern.id) {
            $0.manifest.setParameters(try definitions(rows: 2, spacing: 11))
            $0.manifest.features.append(pattern)
        }
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(copies.map { $0.scene.properties.minimum }, [SIMD3(-15, 0, 0), SIMD3(0, 11, 0), SIMD3(-15, 11, 0)])
        let namedCopy = try XCTUnwrap(copies.last), preservedCopy = try XCTUnwrap(copies.first)
        XCTAssertTrue(history.current.package.manifest.bodies.allSatisfy { $0.appearance == .copper })
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: seed.id))
        let seedMove = try await add(.transform(.init(translation: SIMD3(0, 0, 2))), inputs: [.target(seed.version)], to: history)
        XCTAssertEqual(history.current.bodies(before: seedMove.id).first?.version, seed.version)
        XCTAssertEqual(history.current.active[seed.id]?.featureId, seedMove.id)
        XCTAssertTrue(history.current.versions[preservedCopy.version]?.scene.solid === preservedCopy.scene.solid)
        let copyMove = try await add(.transform(.init(translation: SIMD3(0, 0, 6))), inputs: [.target(namedCopy.version)], to: history)
        var smaller = history.current.package
        let nameIndex = try XCTUnwrap(smaller.manifest.bodies.firstIndex { $0.id == namedCopy.id })
        let reserved = BodyRecord(id: namedCopy.id, name: "Rear fixture", visible: false, appearance: .brass)
        smaller.manifest.bodies[nameIndex] = reserved
        smaller.manifest.setParameters(try definitions(rows: 1, spacing: 17))
        let reduced = try await history.prepare(smaller)
        XCTAssertEqual(reduced.downstreamProblems.map(\.id), [copyMove.id])
        XCTAssertEqual(Set(reduced.result.active.keys), [seed.id, preservedCopy.id])
        XCTAssertTrue(reduced.result.package.manifest.bodies.contains(reserved))
        try history.commit(reduced)
        let expanded = try await prepareEdit(history) { $0.manifest.setParameters(try definitions(rows: 2, spacing: 17)) }
        XCTAssertEqual(expanded.result.states[copyMove.id], .valid)
        XCTAssertEqual(expanded.result.active[namedCopy.id]?.featureId, copyMove.id)
        XCTAssertEqual(expanded.result.versions[namedCopy.version]?.scene.properties.minimum, SIMD3(-15, 17, 0))
        XCTAssertTrue(expanded.result.package.manifest.bodies.contains(reserved))
        XCTAssertEqual(expanded.result.package.manifest.bodies.first { $0.id == preservedCopy.id }?.appearance, .copper)
        XCTAssertFalse(expanded.result.visibleBodies.contains { $0.id == namedCopy.id })
    }

    @MainActor func testBodyPatternRestoresNamedCopyOnlyForItsOriginalSourceAndLayout() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (a, _) = try await makeStock(in: history, size: Point2(8, 6), origin: Point2(2, 0), thickness: 4)
        let (_, stockB) = try await makeStock(in: history, size: Point2(6, 5), origin: Point2(20, 12), thickness: 3)
        let b = try bodyFor(stockB.id, in: history)
        let grid = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0))
        let circle = CutPattern.circular(try .init(count: 2, center: .zero, sweep: 2 * .pi))
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: grid)), inputs: [.target(a.version)], to: history)
        let original = try bodyFor(pattern.id, in: history)
        let top = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let supportKey = try await service.faceLineageReference(original.scene.solid, key: top) ?? top
        let frame = try await service.frame(of: supportKey, on: original.scene.solid)
        let support = FeatureInput.face(original.version, supportKey)
        let sketch = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                                   inputs: [support], name: "Layout on Pattern Copy", to: history)
        let named = BodyRecord(id: original.id, name: "Hidden fixture copy", visible: false)
        try await edit(history) {
            let index = try XCTUnwrap($0.manifest.bodies.firstIndex { $0.id == original.id })
            $0.manifest.bodies[index] = named
        }

        func propose(_ source: EvaluatedBody, _ layout: CutPattern) async throws -> PartHistory.Candidate {
            try await prepareFeatureEdit(pattern.id, in: history) {
                $0.inputs = [.target(source.version)]
                $0.parameters = .bodyPattern(try .init(plane: .xy, pattern: layout))
            }
        }

        func checkCopy(in part: PartEvaluation, minimum: SIMD3<Double>, maximum: SIMD3<Double>, volume: Double,
                       file: StaticString = #filePath, line: UInt = #line) throws -> BodyVersion {
            let copy = try bodyFor(pattern.id, in: part, file: file, line: line)
            XCTAssertEqual(part.active.count, 3, file: file, line: line)
            XCTAssertEqual(part.active[a.id], a.version, file: file, line: line)
            XCTAssertEqual(part.active[b.id], b.version, file: file, line: line)
            XCTAssertEqual(part.active[copy.id], copy.version, file: file, line: line)
            assertBoundsDistance(copy.scene.properties, min: minimum, max: maximum, accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(copy.scene.properties.volume, volume, accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == sketch.id }?.inputs, [support], file: file, line: line)
            XCTAssertTrue(part.package.manifest.bodies.contains(named), file: file, line: line)
            return copy.version
        }

        XCTAssertEqual(try checkCopy(in: history.current, minimum: SIMD3(32, 0, 0), maximum: SIMD3(40, 6, 4),
                                     volume: 192), original.version)
        assertValid(history.current, pattern.id, sketch.id)
        let sourceChange = try await propose(b, grid)
        let rectangularB = try checkCopy(in: sourceChange.result, minimum: SIMD3(50, 12, 0), maximum: SIMD3(56, 17, 3), volume: 90)
        XCTAssertNotEqual(rectangularB.bodyId, original.id)
        XCTAssertNil(sourceChange.result.versions[original.version])
        XCTAssertEqual(sourceChange.downstreamProblems.map(\.id), [sketch.id])
        assertBlocked(sourceChange.result, feature: sketch.id, fields: [.support])
        try history.commit(sourceChange)

        let layoutChange = try await propose(b, circle)
        let circularB = try checkCopy(in: layoutChange.result, minimum: SIMD3(-26, -17, 0), maximum: SIMD3(-20, -12, 3), volume: 90)
        let savedIDs: Set<CADID> = [original.id, rectangularB.bodyId, circularB.bodyId]
        XCTAssertEqual(savedIDs.count, 3)
        assertBlocked(layoutChange.result, feature: sketch.id, fields: [.support])
        try history.commit(layoutChange)

        history.open(try await roundTrip(history, named: "Pattern Second Source Circular.maccad"))
        XCTAssertEqual(try checkCopy(in: history.current, minimum: SIMD3(-26, -17, 0), maximum: SIMD3(-20, -12, 3),
                                     volume: 90), circularB)
        let dormantOutputs = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == pattern.id }?.outputs)
        XCTAssertEqual(Set(dormantOutputs.map(\.bodyId)), savedIDs)
        for version in [original.version, rectangularB] { XCTAssertNil(history.current.versions[version]) }
        assertBlocked(history.current, feature: sketch.id, fields: [.support])
        XCTAssertEqual(history.current.blockingReference(for: sketch.id)?.featureID, pattern.id)

        let onlySourceRestored = try await propose(a, circle)
        let circularA = try checkCopy(in: onlySourceRestored.result, minimum: SIMD3(-10, -6, 0), maximum: SIMD3(-2, 0, 4), volume: 192)
        XCTAssertFalse(savedIDs.contains(circularA.bodyId))
        assertBlocked(onlySourceRestored.result, feature: sketch.id, fields: [.support])
        XCTAssertEqual(history.current.active[circularB.bodyId], circularB)

        let originalLayoutRestored = try await propose(a, grid)
        XCTAssertTrue(originalLayoutRestored.downstreamProblems.isEmpty)
        try history.commit(originalLayoutRestored)
        let reopened = try await roundTrip(history, named: "Pattern Original Source Rectangular.maccad")
        XCTAssertEqual(try checkCopy(in: reopened, minimum: SIMD3(32, 0, 0), maximum: SIMD3(40, 6, 4), volume: 192), original.version)
        assertValid(reopened, pattern.id, sketch.id)
        let restoredFrame = try XCTUnwrap(reopened.sketches[sketch.id]?.supportFrame)
        assertDistance(restoredFrame.origin, frame.origin, accuracy: 1e-8)
        assertDistance(restoredFrame.normal, frame.normal, accuracy: 1e-8)
        XCTAssertEqual(Set(reopened.visibleBodies.map(\.id)), [a.id, b.id])
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == pattern.id }?.outputs, dormantOutputs)
        for version in [rectangularB, circularB] { XCTAssertNil(reopened.versions[version]) }
    }

    @MainActor func testCircularBodyPatternsUseSignedDatumAxesAndKeepImportedColorAfterReplay() async throws {
        let history = makeHistory(), box = try await geometry.box(width: 4, depth: 2, height: 3)
        let color = [0.2, 0.4, 0.8, 1.0]
        let (seed, _) = try await addImportedBody(box, name: "Carton", rgba: color, to: history)
        let center = Point2(10, 4), positive = try CircularCutPattern(count: 3, center: center, sweep: .pi)
        let negative = try CircularCutPattern(count: 3, center: center, sweep: -.pi)
        let xy = Feature(.bodyPattern(try .init(plane: .xy, pattern: .circular(positive))), inputs: [.target(seed)])
        let xz = Feature(.bodyPattern(try .init(plane: .xz, pattern: .circular(negative))), inputs: [.target(seed)])
        try await append([xy, xz], to: history)
        let replay = try await roundTrip(history, named: "Circular Body Patterns.maccad")
        XCTAssertEqual(replay.bodies.map(\.version), history.current.bodies.map(\.version))
        XCTAssertEqual(replay.active[seed.bodyId], seed)
        XCTAssertTrue(replay.bodies.allSatisfy { $0.rgba == color })
        for body in replay.bodies { XCTAssertEqual(body.scene.properties.volume, 24, accuracy: 1e-9) }
        let xyCopies = replay.bodies.filter { $0.version.featureId == xy.id }
        XCTAssertEqual(xyCopies.map { $0.scene.properties.minimum }, [SIMD3(12, -6, 0), SIMD3(16, 6, 0)])
        XCTAssertEqual(xyCopies.map { $0.scene.properties.maximum }, [SIMD3(14, -2, 3), SIMD3(20, 8, 3)])
        let xzCopies = replay.bodies.filter { $0.version.featureId == xz.id }
        XCTAssertEqual(xzCopies.map { $0.scene.properties.minimum }, [SIMD3(6, 0, 10), SIMD3(16, 0, 5)])
        XCTAssertEqual(xzCopies.map { $0.scene.properties.maximum }, [SIMD3(9, 2, 14), SIMD3(20, 2, 8)])
    }

    @MainActor func testParallelBodyPatternReplaysBoundsAndIndependentCopyPlacement() async throws {
        let history = makeHistory(), box = try await geometry.box(width: 4, depth: 2, height: 3)
        let (seed, _) = try await addImportedBody(box, name: "Plug", to: history)
        let orbit = try CircularCutPattern(count: 3, center: Point2(10, 4), sweep: .pi)
        let feature = Feature(.bodyPattern(try .init(plane: .xy, pattern: .circular(orbit), keepOrientation: true)),
                              inputs: [.target(seed)])
        try await append([feature], to: history)
        let replay = try await roundTrip(history, named: "Parallel Plugs.maccad")
        let copies = replay.bodies.filter { $0.version.featureId == feature.id }
        XCTAssertEqual(copies.map { $0.scene.properties.minimum }, [SIMD3(11, -5, 0), SIMD3(16, 6, 0)])
        XCTAssertEqual(copies.map { $0.scene.properties.maximum }, [SIMD3(15, -3, 3), SIMD3(20, 8, 3)])
        for copy in copies {
            let info = try XCTUnwrap(replay.independentBodyCopy(copy.version, producedBy: feature))
            guard case .move(let rotation, let translation) = info.placement else { return XCTFail("Expected a translation") }
            XCTAssertEqual(rotation.angle, 0, accuracy: 1e-10)
            XCTAssertEqual(translation, copy.scene.properties.minimum)
        }
        let document = try await openDocument(copyOf: replay.package, geometry: geometry)
        defer { document.cancelOperations() }
        document.editFeature(feature.id)
        XCTAssertTrue(document.command?.keepPatternOrientation == true)
        await document.applyCommand { $0.keepPatternOrientation = false }
        let first = try XCTUnwrap(copies.first), turned = try XCTUnwrap(document.part.versions[first.version])
        XCTAssertEqual(turned.scene.properties.minimum, SIMD3(12, -6, 0))
    }

    @MainActor func testFaceBodyPatternsFollowAnObliqueSupportThroughEditReopenAndSuppression() async throws {
        let history = makeHistory(), color = [0.15, 0.5, 0.7, 1.0]
        let box = try await geometry.box(width: 4, depth: 3, height: 5), sourceOrigin = SIMD3<Double>(11, -9, 1)
        let movedBox = try await geometry.transform(box, by: .init(translation: sourceOrigin))
        let (seed, _) = try await addImportedBody(movedBox, name: "Clamp", rgba: color, to: history)
        let (_, flange) = try await makeStock(in: history, size: Point2(8, 6), thickness: 2)
        let unposed = try bodyFor(flange.id, in: history)
        let initialPose = RigidTransform(rotation: SIMD3(.pi / 6, -.pi / 8, 0), translation: SIMD3(42, 17, 13))
        let movedPose = RigidTransform(rotation: SIMD3(-2 * .pi / 3, .pi / 7, 0), translation: SIMD3(49, 15, 11))
        let move = try await add(.transform(initialPose), inputs: [.target(unposed.version)], to: history)
        let support = try bodyFor(move.id, in: history)
        // Apply the fixture's chosen X rotation, then Y, independently of the geometry geometry.
        func rotatedSupportPoint(_ p: SIMD3<Double>, pose: RigidTransform) -> SIMD3<Double> {
            let sx = sin(pose.rotation.x), cx = cos(pose.rotation.x)
            let sy = sin(pose.rotation.y), cy = cos(pose.rotation.y), y = cx * p.y - sx * p.z, z = sx * p.y + cx * p.z
            return SIMD3(cy * p.x + sy * z, y, -sy * p.x + cy * z)
        }
        func expectedFrame(_ pose: RigidTransform, xReference: SIMD3<Double>) -> SketchFrame {
            let normal = rotatedSupportPoint(SIMD3(0, 0, 1), pose: pose)
            let x = simd_normalize(xReference - simd_dot(xReference, normal) * normal)
            let center = rotatedSupportPoint(SIMD3(4, 3, 2), pose: pose) + pose.translation
            return SketchFrame(origin: center, xDirection: x, yDirection: simd_cross(normal, x))
        }
        let initial = expectedFrame(initialPose, xReference: SIMD3(1, 0, 0))
        let moved = expectedFrame(movedPose, xReference: initial.xDirection)
        XCTAssertLessThan(simd_dot(initial.normal, moved.normal), 0)
        let faceKey = try await support.planarFace(normal: initial.normal, geometry: geometry)
        let frame = try await geometry.patternFaceFrame(of: faceKey, on: support.scene.solid)
        assertDistance(frame.origin, initial.origin, accuracy: 1e-8)
        assertDistance(frame.xDirection, initial.xDirection, accuracy: 1e-8)
        let inputs: [FeatureInput] = [.target(seed), .face(support.version, faceKey)], center = Point2(6, -4)
        let fan = try CircularCutPattern(count: 4, center: center, sweep: -3 * .pi / 2)
        let circle = Feature(.bodyPattern(try .init(faceFrame: frame, pattern: .circular(fan))), inputs: inputs)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -13, rowSpacing: 7)
        let expression = FeatureExpression(field: .rowSpacing, formula: try ParameterFormula("face_pitch", unit: .mm))
        let rectangular = Feature(.bodyPattern(try .init(faceFrame: frame, pattern: .rectangular(grid))),
                                  inputs: inputs, expressions: [expression])
        func pitch(_ value: Int) throws -> [DocumentParameter] {
            [.init(name: "face_pitch", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))]
        }
        try await self.edit(history, editing: rectangular.id) {
            $0.manifest.setParameters(try pitch(7))
            $0.manifest.features += [circle, rectangular]
        }
        let circularCopies = history.current.bodies.filter { $0.version.featureId == circle.id }.map(\.version)
        let rectangularCopies = history.current.bodies.filter { $0.version.featureId == rectangular.id }.map(\.version)
        XCTAssertEqual(circularCopies.count, 3); XCTAssertEqual(rectangularCopies.count, 3)
        let named = BodyRecord(id: try XCTUnwrap(circularCopies.last).bodyId, name: "End clamp", visible: false)
        let sourceCorners = [0.0, 4].flatMap { x in [0.0, 3].flatMap { y in [0.0, 5].map { z in sourceOrigin + SIMD3(x, y, z) } } }
        func checkBody(_ result: PartEvaluation, _ version: BodyVersion, corners: [SIMD3<Double>]) throws {
            XCTAssertEqual(result.active[version.bodyId], version)
            let body = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(body.rgba, color); XCTAssertEqual(body.scene.properties.volume, 60, accuracy: 1e-7)
            let mesh = body.scene.mesh
            let actual = mesh.corners.map { mesh.worldPoint($0) }
            XCTAssertEqual(actual.count, corners.count)
            for corner in corners {
                XCTAssertTrue(actual.contains { simd_distance($0, corner) < 1e-8 }, "Missing expected corner \(corner)")
            }
        }
        func check(_ result: PartEvaluation, expected: SketchFrame, row: Double) throws {
            try checkBody(result, seed, corners: sourceCorners)
            XCTAssertEqual(result.active[support.id], support.version)
            XCTAssertEqual(result.bodies.filter { $0.version.featureId == circle.id }.map(\.version), circularCopies)
            XCTAssertEqual(result.bodies.filter { $0.version.featureId == rectangular.id }.map(\.version), rectangularCopies)
            for id in [circle.id, rectangular.id] {
                XCTAssertEqual(result.states[id], .valid)
                let axes = try XCTUnwrap(result.bodyPatternFrames[id])
                assertFrame(axes, expected, accuracy: 1e-8)
                XCTAssertEqual(result.package.manifest.features.first { $0.id == id }?.inputs, inputs)
            }
            let pivot = expected.world(center), axis = expected.normal
            for (position, version) in circularCopies.enumerated() {
                let angle = -Double(position + 1) * .pi / 2
                // Rodrigues' rotation formula around the actual face normal through the local center.
                let corners = sourceCorners.map { point in
                    let delta = point - pivot, parallel = simd_dot(axis, delta) * axis
                    return pivot + parallel + cos(angle) * (delta - parallel) + sin(angle) * simd_cross(axis, delta)
                }
                try checkBody(result, version, corners: corners)
            }
            let columnStep = -13 * expected.xDirection, rowStep = row * expected.yDirection
            for (version, offset) in zip(rectangularCopies, [columnStep, rowStep, columnStep + rowStep]) {
                try checkBody(result, version, corners: sourceCorners.map { $0 + offset })
            }
        }
        try check(history.current, expected: initial, row: 7)
        var edit = history.current.package
        let moveIndex = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == move.id })
        let nameIndex = try XCTUnwrap(edit.manifest.bodies.firstIndex { $0.id == named.id })
        edit.manifest.features[moveIndex].parameters = .transform(movedPose)
        edit.manifest.bodies[nameIndex] = named
        edit.manifest.setParameters(try pitch(9))
        let candidate = try await history.prepare(edit, editing: move.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try check(history.current, expected: moved, row: 9)
        XCTAssertTrue(history.current.package.manifest.bodies.contains(named))
        XCTAssertFalse(history.current.visibleBodies.contains { $0.id == named.id })
        let reopened = try await roundTrip(history, named: "Pattern on Flange.maccad")
        try check(reopened, expected: moved, row: 9)
        XCTAssertTrue(reopened.package.manifest.bodies.contains(named))
        let patterned = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == rectangular.id })
        XCTAssertEqual(patterned.expressions, try capturedTestExpressions([expression], in: reopened.package.manifest))
        guard case .bodyPattern(let saved) = patterned.parameters else { return XCTFail("Expected a face-based pattern.") }
        XCTAssertNil(saved.plane); XCTAssertNotNil(saved.faceFrame)
        let blocked = try await prepareEdit(history, deletingOrSuppressing: move.id) { $0.manifest.features[moveIndex].enabled = false }
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [circle.id, rectangular.id])
        for id in [circle.id, rectangular.id] {
            assertBlocked(blocked.result, feature: id, fields: [.support])
            XCTAssertEqual(blocked.result.package.manifest.features.first { $0.id == id }?.inputs, inputs)
        }
        XCTAssertEqual(blocked.result.active, [seed.bodyId: seed, unposed.id: unposed.version])
        XCTAssertTrue(blocked.result.package.manifest.bodies.contains(named))
        try history.commit(blocked)
        history.undo()
        try check(history.current, expected: moved, row: 9)
        history.redo()
        XCTAssertEqual(history.current.states[circle.id]?.title, "Blocked")
    }

    @MainActor func testLookAtPatternPlaneFitsTheSelectedObliquePadWithoutChangingThePattern() async throws {
        let service = geometry
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 3), origin: Point2(-30, -25), thickness: 4, geometry: service)
        let plateOutline = try await add(Feature.rectSketch(.zero, Point2(400, 300)), to: history)
        let plateFeature = try await add(Feature.extrude(plateOutline.id, distance: 8, name: "Large Pattern Support"), to: history)
        let plate = try bodyFor(plateFeature.id, in: history)
        let padOutline = try await add(Feature.rectSketch(Point2(16, 16), Point2(24, 24), offset: 7), to: history)
        let pad = try await add(Feature.extrude(padOutline.id, distance: 3, mode: .join, extraInputs: [.target(plate.version)],
                                               name: "Small Pattern Pad"), to: history)
        let raised = try bodyFor(pad.id, in: history), tilt = Double.pi / 6, offset = SIMD3<Double>(42, 17, 13)
        let pose = try await add(.transform(.init(rotation: SIMD3(0, tilt, 0), translation: offset)),
                                 inputs: [.target(raised.version)], name: "Tilt Pattern Support", to: history)
        let support = try bodyFor(pose.id, in: history)

        func placed(_ point: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3(cos(tilt) * point.x + sin(tilt) * point.z, point.y, -sin(tilt) * point.x + cos(tilt) * point.z) + offset
        }
        let center = placed(SIMD3(20, 20, 10)), normal = SIMD3(sin(tilt), 0, cos(tilt))
        let corners: [SIMD3<Double>] = [placed(SIMD3(16, 16, 10)), placed(SIMD3(24, 16, 10)),
                                        placed(SIMD3(24, 24, 10)), placed(SIMD3(16, 24, 10))]
        let padFace = try await support.planarFace(normal: normal, offset: simd_dot(center, normal), geometry: service)
        let patternFaceFixture = history.current.package
        let document = try await openDocument(copyOf: patternFaceFixture, geometry: service)
        defer { document.cancelOperations() }
        document.selectBody(seed.id)
        document.beginCommand(.bodyPattern) {
            $0.patternKind = .circular; $0.patternResult = .newBody
            $0.circularCount = "3"; $0.circularSweep = "360°"; $0.circularCenterX = "2 mm"; $0.circularCenterY = "-1 mm"
        }
        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        let supportReference = FeatureInput.face(support.version, padFace)
        document.selectCurrent(.init(kind: .face, version: support.version, key: padFace))
        try await waitUntil { document.command?.patternFace == supportReference && !document.isWorking }
        XCTAssertEqual(document.command?.patternFace, supportReference)
        XCTAssertFalse(document.isPickingModelPlaneFace)
        await document.previewAndAssert()
        let command = try XCTUnwrap(document.command), guide = try XCTUnwrap(document.viewportBodyPatternGuide)
        assertDistance(guide.frame.origin, center, accuracy: 1e-7)
        XCTAssertEqual(guide.center, Point2(2, -1))
        let preview = try XCTUnwrap(document.preview?.result)
        let baseline = document.part.package.manifest, active = document.part.active, couldUndo = document.canUndo

        document.orient(.front, animated: false)
        document.lookAtPatternPlane(animated: false)
        let camera = document.camera
        assertDistance(camera.center, center, accuracy: 1e-7)
        assertDistance(SIMD3<Double>(camera.eyeDirection), normal, accuracy: 1e-6)
        let size = CGSize(width: 900, height: 620)
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let projected = try corners.map { try XCTUnwrap(camera.screenPoint($0, matrix: matrix, size: size)) }
        XCTAssertTrue(projected.allSatisfy(CGRect(origin: .zero, size: size).contains))
        let horizontal = try XCTUnwrap(projected.map(\.x).max()) - XCTUnwrap(projected.map(\.x).min())
        let vertical = try XCTUnwrap(projected.map(\.y).max()) - XCTUnwrap(projected.map(\.y).min())
        XCTAssertGreaterThan(horizontal, 100); XCTAssertGreaterThan(vertical, 100)

        XCTAssertEqual(document.command, command); XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, preview.evaluationID)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertEqual(document.part.active, active)
        XCTAssertEqual(document.canUndo, couldUndo)

        let viewport = try DrawableViewport(document: document)
        viewport.frame = CGRect(origin: .zero, size: size)
        viewport.drawableSize = size
        document.blueprintSplit = 0.5
        document.setProjection(.perspective, animated: false)
        document.orient(.left, animated: false)
        document.lookAtPatternPlane(animated: false)
        let splitCamera = document.camera
        XCTAssertEqual(splitCamera.projection, .perspective)
        assertDistance(SIMD3<Double>(splitCamera.eyeDirection), normal, accuracy: 1e-6)
        let splitMatrix = splitCamera.matrix(aspect: Float(size.width / size.height), relativeTo: splitCamera.center)
        let divider = try XCTUnwrap(ViewportDivider(document.blueprintSplit, drawableWidth: Int(viewport.drawableSize.width)))
        let shaded = divider.pane(in: CGRect(origin: .zero, size: size), blueprint: false)
        let origin = try XCTUnwrap(splitCamera.screenPoint(center, matrix: splitMatrix, size: size))
        XCTAssertEqual(origin.x, shaded.midX, accuracy: 1)
        XCTAssertTrue(try corners.map {
            try XCTUnwrap(splitCamera.screenPoint($0, matrix: splitMatrix, size: size))
        }.allSatisfy(shaded.insetBy(dx: 20, dy: 20).contains))
        document.togglePatternCenterPicking()
        XCTAssertTrue(document.isPickingPatternCenter)
        document.pickPatternCenter(at: CGPoint(x: origin.x + 3, y: origin.y + 2), size: size, matrix: splitMatrix,
                                   pane: shaded, section: nil, generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingPatternCenter)
        await document.waitUntilIdle()
        XCTAssertEqual(document.viewportBodyPatternGuide?.center, .zero)
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    func testParallelCylinderTangenciesAtRotatedGripPositions() async throws {
        let center = Point2(66, 48)
        let hub = try await geometry.extrude(.circleDraft(center, radius: 20), frame: SketchFrame(.xy), start: 34, distance: 13)
        let fixed = try XCTUnwrap(hub.first?.solid)
        func grip(_ offset: Double, z: Double = 34) async throws -> Solid {
            let rib = try await geometry.extrude(.circleDraft(Point2(87.5 + offset, 48), radius: 1.5),
                                                 frame: SketchFrame(.xy), start: z, distance: 13)
            return try XCTUnwrap(rib.first?.solid)
        }
        let seed = try await grip(0)
        for i in [3, 6, 12, 15, 21, 24, 30, 33] {
            let rib = try await geometry.rotate(seed, origin: SIMD3(66, 48, 0), normal: SIMD3(0, 0, 1),
                                                angle: Double(i) * .pi / 18)
            let volume = try await geometry.overlapVolume(between: fixed, and: rib)
            XCTAssertEqual(volume, 0)
            let clearance = try await geometry.clearance(between: rib, and: fixed)
            XCTAssertEqual(clearance.distance, 0, accuracy: 1e-8); XCTAssertEqual(clearance.overlapVolume, 0)
            XCTAssertLessThan(simd_distance(clearance.firstPoint, clearance.secondPoint), 1e-7)
        }
        let recessed = try await grip(-0.02)
        let overlap = try await geometry.overlapVolume(between: fixed, and: recessed)
        XCTAssertGreaterThan(overlap, 0)
        let separated = try await grip(0.3, z: 47.4)
        let gap = try await geometry.clearance(between: fixed, and: separated)
        XCTAssertEqual(gap.distance, 0.5, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(gap.firstPoint, gap.secondPoint), 0.5, accuracy: 1e-7)
    }

    func testClearanceMeasuresTheInnerShellOfASealedCavityAndRecognizesContainment() async throws {
        let stock = try await geometry.box(width: 30, depth: 30, height: 30)
        let hollow = try await geometry.box(width: 20, depth: 20, height: 20)
        let cutter = try await geometry.transform(hollow, by: .init(translation: SIMD3(repeating: 5)))
        let housing = try await geometry.cut(stock, with: [cutter])
        let cube = try await geometry.box(width: 2, depth: 2, height: 2)
        let inside = try await geometry.transform(cube, by: .init(translation: SIMD3(6, 12, 13)))
        let gap = try await geometry.clearance(between: housing, and: inside)
        XCTAssertEqual(gap.distance, 1, accuracy: 1e-8); XCTAssertEqual(gap.firstPoint.x, 5, accuracy: 1e-8)
        XCTAssertEqual(gap.secondPoint.x, 6, accuracy: 1e-8)
        let flush = try await geometry.transform(cube, by: .init(translation: SIMD3(5, 12, 13)))
        let touch = try await geometry.clearance(between: flush, and: housing)
        XCTAssertEqual(touch.distance, 0); XCTAssertEqual(touch.overlapVolume, 0)
        let enclosed = try await geometry.clearance(between: inside, and: stock)
        XCTAssertEqual(enclosed.distance, 0); XCTAssertEqual(enclosed.overlapVolume, 8, accuracy: 1e-8)
    }

}

final class ProfileAndHolePartCTests: XCTestCase {
    func testClearanceDistinguishesGapContactAndInterferenceWithoutChangingOperands() async throws {
        let stock = try await geometry.box(width: 4, depth: 2, height: 3)
        let first = try await geometry.transform(stock, by: .init(translation: SIMD3(99_900, -200, 10)))
        let separated = try await geometry.transform(stock, by: .init(translation: SIMD3(99_907, -200, 10)))
        let touching = try await geometry.transform(stock, by: .init(translation: SIMD3(99_904, -200, 10)))
        let overlapping = try await geometry.transform(stock, by: .init(translation: SIMD3(99_903, -200, 10)))
        let originalFirst = try await geometry.encodeBRep(first)
        let originalSecond = try await geometry.encodeBRep(overlapping)
        let gap = try await geometry.clearance(between: first, and: separated)
        XCTAssertEqual(gap.distance, 3, accuracy: 1e-9); XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(gap.firstPoint.x, 99_904, accuracy: 1e-9)
        XCTAssertEqual(gap.secondPoint.x, 99_907, accuracy: 1e-9)
        XCTAssertEqual(simd_length(gap.secondPoint - gap.firstPoint), gap.distance, accuracy: 1e-9)
        XCTAssertNil(gap.overlapMesh)
        let contact = try await geometry.clearance(between: first, and: touching)
        XCTAssertEqual(contact.distance, 0); XCTAssertEqual(contact.overlapVolume, 0)
        XCTAssertEqual(contact.firstPoint.x, 99_904, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(simd_length(contact.secondPoint - contact.firstPoint), 1e-7)
        XCTAssertNil(contact.overlapMesh)
        let interference = try await geometry.clearance(between: first, and: overlapping)
        XCTAssertEqual(interference.distance, 0); XCTAssertEqual(interference.overlapVolume, 6, accuracy: 1e-8)
        let numeric = try await geometry.clearance(between: first, and: overlapping, includeOverlapMesh: false)
        XCTAssertEqual(numeric.overlapVolume, interference.overlapVolume, accuracy: 1e-8)
        XCTAssertNil(numeric.overlapMesh)
        let mesh = try XCTUnwrap(interference.overlapMesh)
        XCTAssertFalse(mesh.indices.isEmpty)
        let x = mesh.corners.map { mesh.worldPoint($0).x }
        XCTAssertEqual(try XCTUnwrap(x.min()), 99_903, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(x.max()), 99_904, accuracy: 1e-8)
        let checkedFirst = try await geometry.encodeBRep(first)
        let checkedSecond = try await geometry.encodeBRep(overlapping)
        XCTAssertEqual(checkedFirst, originalFirst); XCTAssertEqual(checkedSecond, originalSecond)
    }

    func testRepeatedClearanceReusesOnlyTheSameSolidsAndNeverDropsARequestedOverlapMesh() async throws {
        let runs = OSAllocatedUnfairLock(initialState: 0)
        let reader = GeometryService(resources: testResources, didRelease: nil, willRun: { runs.withLock { $0 += 1 } })
        let first = try await geometry.box(width: 4, depth: 2, height: 3)
        let second = try await geometry.transform(first, by: .init(translation: SIMD3(7, 0, 0)))
        let gap = try await reader.clearance(between: first, and: second, includeOverlapMesh: false)
        let reverse = try await reader.clearance(between: second, and: first)
        XCTAssertEqual(reverse.distance, 3, accuracy: 1e-8); XCTAssertEqual(reverse.firstPoint, gap.secondPoint)
        XCTAssertEqual(reverse.secondPoint, gap.firstPoint)
        XCTAssertEqual(runs.withLock { $0 }, 1)
        let moved = try await geometry.transform(second, by: .init(translation: SIMD3(-4, 0, 0)))
        let numeric = try await reader.clearance(between: first, and: moved, includeOverlapMesh: false)
        XCTAssertEqual(numeric.overlapVolume, 6, accuracy: 1e-8); XCTAssertNil(numeric.overlapMesh)
        let detailed = try await reader.clearance(between: moved, and: first)
        XCTAssertFalse(try XCTUnwrap(detailed.overlapMesh).indices.isEmpty)
        let repeated = try await reader.clearance(between: moved, and: first, includeOverlapMesh: false)
        XCTAssertEqual(repeated.overlapVolume, numeric.overlapVolume, accuracy: 1e-8)
        XCTAssertNil(repeated.overlapMesh)
        XCTAssertEqual(runs.withLock { $0 }, 3)
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader.clearance(between: first, and: second)
        }
        do {
            _ = try await canceled.value
            XCTFail("A cached measurement must respect cancellation.")
        } catch is CancellationError {}
    }

    func testClearanceIncludesEveryDisconnectedInterferenceRegion() async throws {
        let outline = [Point2(0, 0), Point2(8, 0), Point2(8, 6), Point2(6, 6), Point2(6, 2), Point2(2, 2), Point2(2, 6), Point2(0, 6)]
        var draft = SketchDraft()
        for index in outline.indices {
            draft.entities.append(SketchEntity(.line(outline[index], outline[(index + 1) % outline.count])))
        }
        let bodies = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 3)
        XCTAssertEqual(bodies.count, 1)
        let bracket = try XCTUnwrap(bodies.first), crossbar = try await geometry.box(width: 10, depth: 2, height: 3)
        let bar = try await geometry.transform(crossbar, by: .init(translation: SIMD3(-1, 3, 0)))
        let clearance = try await geometry.clearance(between: bracket.solid, and: bar)
        XCTAssertEqual(clearance.distance, 0); XCTAssertEqual(clearance.overlapVolume, 24, accuracy: 1e-8)
        let mesh = try XCTUnwrap(clearance.overlapMesh)
        let positions = mesh.corners.map { mesh.worldPoint($0).x }
        XCTAssertTrue(positions.contains { abs($0) < 1e-8 })
        XCTAssertTrue(positions.contains { abs($0 - 8) < 1e-8 })
        XCTAssertFalse(positions.contains { $0 > 2 + 1e-8 && $0 < 6 - 1e-8 })
    }

    func testClearanceAtTheMinimumAllowsCoordinateRoundoffButRejectsRealShortfalls() {
        func status(_ distance: Double, origin: Double) -> ClearanceReport.Status {
            let gap = BodyClearance(distance: distance, overlapVolume: 0,
                                    firstPoint: SIMD3(origin, 0, 0), secondPoint: SIMD3(origin + distance, 0, 0),
                                    overlapMesh: nil)
            return ClearanceReport.Status(gap, minimum: 0.5)
        }
        XCTAssertEqual(status(0.4999999999999793, origin: 149), .clear)
        XCTAssertEqual(status(0.5 - 1e-11, origin: 99_000), .clear)
        XCTAssertEqual(status(0.5 - 1e-9, origin: 99_000), .belowMinimum)
        XCTAssertEqual(status(0.499999, origin: 149), .belowMinimum); XCTAssertEqual(status(0, origin: 149), .contact)
    }

    @MainActor func testClearanceGroupsUseActiveBodiesAndInspectTheSelectedPair() async throws {
        let history = makeHistory()
        for x in [0.0, 8, 24] {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                               draft: try SketchDraft.rectangle(Point2(x, 0), Point2(x + 10, 10)))),
                                 inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature.extrude(sketch.id, distance: 5), to: history)
        }
        let doc = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let ids = doc.part.bodies.map(\.id), original = doc.part.package.manifest
        var groups = ClearanceGroups()
        groups.assign(ids, to: .a)
        XCTAssertEqual(groups.pairCount, 3)
        let within = try await groups.check(part: doc.part, geometry: doc.geometry)
        XCTAssertEqual(within.pairs.map(\.status), [.overlap, .clear, .clear]); XCTAssertEqual(within.issueCount, 1)
        XCTAssertNil(within.pairs.first?.reading.overlapMesh)
        groups.assign([ids[2]], to: .b)
        groups.minimumText = "10 mm"
        XCTAssertEqual(groups.pairCount, 2)
        let across = try await groups.check(part: doc.part, geometry: doc.geometry)
        XCTAssertEqual(across.pairs.map(\.status), [.belowMinimum, .clear])
        XCTAssertEqual(across.pairs.map(\.reading.distance), [6, 14])
        let first = try XCTUnwrap(across.pairs.first)
        doc.measure()
        doc.setMeasurementMode(.clearance)
        doc.inspectClearancePair(first)
        XCTAssertEqual(doc.clearanceBodies, .init(first: ids[1], second: ids[2]))
        doc.finishMeasurement()
        XCTAssertEqual(doc.part.package.manifest, original)
        groups.assign([ids[1]], to: nil)
        XCTAssertEqual(groups.pairCount, 1)
        groups.assign([CADID()], to: .b)
        do {
            _ = try await groups.check(part: doc.part, geometry: doc.geometry)
            XCTFail("Do not silently skip inactive members.")
        } catch ClearanceReport.InputError.groups {}
        do {
            _ = try await ClearanceReport.check((0..<24).map { _ in CADID() }, against: nil, minimum: 0,
                                                 part: doc.part, geometry: doc.geometry)
            XCTFail("Prevent oversized scans before resolving the bodies.")
        } catch ClearanceReport.InputError.count {}
    }

    @MainActor func testInterferenceSelectionRefreshesWithoutPublishingARevision() async throws {
        let history = makeHistory()
        for x in [0.0, 8, 24] {
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                               draft: try SketchDraft.rectangle(Point2(x, 0), Point2(x + 10, 10)))),
                                  inputs: [.datum(.xy)])
            try await append(profile, to: history)
            try await append(Feature.extrude(profile.id, distance: 5), to: history)
        }
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let original = document.part.package.manifest, bodies = document.part.bodies
        func reading() async throws -> BodyClearance { try await document.waitForClearance() }
        document.measure()
        document.setMeasurementMode(.clearance)
        document.select(.init(kind: .body, version: bodies[0].version, key: ""), additive: false, generation: document.viewportGeneration)
        document.select(.init(kind: .body, version: bodies[1].version, key: ""), additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.clearanceBodies, ClearanceBodyPair(first: bodies[0].id, second: bodies[1].id))
        let overlap = try await reading()
        XCTAssertEqual(overlap.overlapVolume, 100, accuracy: 1e-8)
        XCTAssertNotNil(document.viewportClearance?.overlapMesh)
        document.setClearanceBody(bodies[0].id, for: .second)
        XCTAssertNil(document.clearanceBodies.first)
        document.setClearanceBody(bodies[1].id, for: .first)
        document.setClearanceBody(bodies[0].id, for: .first)
        document.setClearanceBody(bodies[2].id, for: .second)
        let gap = try await reading()
        XCTAssertEqual(gap.distance, 14, accuracy: 1e-8); XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(document.part.package.manifest, original)
        document.toggleBodyVisibility(bodies[2].id)
        await document.waitUntilIdle()
        XCTAssertNil(document.viewportClearance)
        guard case .clearance(let hiddenResult) = document.measurement else {
            return XCTFail("Expected the exact reading to remain available for a hidden named body.")
        }
        XCTAssertEqual(hiddenResult, gap)
        document.finishMeasurement()
        XCTAssertEqual(document.measurement, .ready); XCTAssertEqual(document.clearanceBodies, ClearanceBodyPair())
    }

    @MainActor func testMirrorDatumOffsetKeepsTheOriginalAndNamedCopyThroughReopenAndSTL() async throws {
        let history = makeHistory()
        let source = ImportedPart(bodyId: CADID(), partKey: "Fixture", payload: CADID(), rgba: [0.2, 0.4, 0.8, 1])
        let box = try await geometry.box(width: 4, depth: 2, height: 3), payload = try await geometry.encodeBRep(box)
        let sourceKey = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Fixture.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, sourceKey)])
        let seed = BodyVersion(source.bodyId, imported.id)
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("mirror_offset", unit: .mm))
        let mirror = Feature(.bodyMirror(try .init(offset: -7)), inputs: [.target(seed), .datum(.yz)], expressions: [expression])
        func offset(_ value: Int) throws -> DocumentParameter {
            .init(name: "mirror_offset", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        try await self.edit(history, editing: mirror.id) {
            $0.manifest.features += [imported, mirror]
            $0.manifest.bodies.append(BodyRecord(id: source.bodyId, name: "Original fixture", appearance: .brass))
            $0.manifest.payloads.append(PayloadRecord(path: source.payloadPath, bytes: payload))
            $0.manifest.setParameters(try [offset(-7)])
            $0.geometry[source.payloadPath] = payload
        }
        let copy = try bodyFor(mirror.id, in: history)
        XCTAssertEqual(history.current.package.manifest.bodies.first { $0.id == copy.id }?.appearance, .brass)
        XCTAssertEqual(copy.scene.properties.minimum, SIMD3(-18, 0, 0))
        XCTAssertEqual(copy.scene.properties.maximum, SIMD3(-14, 2, 3))
        XCTAssertEqual(history.current.active[seed.bodyId], seed)
        var outsideFace: String?
        for key in copy.scene.mesh.faceReferences.values {
            let face = try await geometry.plane(ofFace: key, on: copy.scene.solid)
            if face.normal.x < -0.99 { outsideFace = key; break }
        }
        let faceKey = try XCTUnwrap(outsideFace)
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.bodies.firstIndex { $0.id == copy.id })
        let namedCopy = BodyRecord(id: copy.id, name: "Mirrored fixture", visible: false)
        edit.manifest.bodies[index] = namedCopy
        edit.manifest.setParameters(try [offset(-12)])
        try history.commit(try await history.prepare(edit))
        let directory = try temporaryFolder()
        let replay = try await roundTrip(history, in: directory, named: "Mirror.maccad")
        XCTAssertEqual(replay.active, [seed.bodyId: seed, copy.id: copy.version])
        XCTAssertEqual(replay.visibleBodies.map(\.version), [seed])
        XCTAssertTrue(replay.package.manifest.bodies.contains(namedCopy))
        let savedFeature = try XCTUnwrap(replay.package.manifest.features.first { $0.id == mirror.id })
        XCTAssertEqual(savedFeature.outputs.map(\.provenanceKey), ["mirror/\(seed.bodyId)"])
        XCTAssertEqual(savedFeature.expressions, try capturedTestExpressions([expression], in: replay.package.manifest))
        let reopenedCopy = try XCTUnwrap(replay.versions[copy.version])
        XCTAssertEqual(reopenedCopy.rgba, source.rgba)
        XCTAssertEqual(reopenedCopy.scene.properties.minimum, SIMD3(-28, 0, 0))
        XCTAssertEqual(reopenedCopy.scene.properties.maximum, SIMD3(-24, 2, 3))
        XCTAssertEqual(reopenedCopy.scene.properties.volume, 24, accuracy: 1e-9)
        let outside = try await geometry.plane(ofFace: faceKey, on: reopenedCopy.scene.solid)
        XCTAssertEqual(outside.origin.x, -28, accuracy: 1e-9); XCTAssertEqual(outside.normal.x, -1, accuracy: 1e-9)
        let stl = directory.appendingPathComponent("Mirrored fixture.stl")
        try await geometry.writeSTL([.init(solid: reopenedCopy.scene.solid, name: namedCopy.name)], to: stl)
        let parsed = try BinarySTL(contentsOf: stl)
        XCTAssertEqual(parsed.facets.count, 12, "Expected twelve complete facets for the mirrored box.")
        let center = SIMD3<Double>(-26, 1, 1.5)
        var volume = 0.0
        for facet in parsed.facets {
            let cross = simd_cross(facet.b - facet.a, facet.c - facet.a)
            XCTAssertGreaterThan(simd_dot(facet.normal, cross), 0)
            XCTAssertGreaterThan(simd_dot(facet.a - center, cross), 0)
            volume += simd_dot(facet.a - center, cross) / 6
        }
        XCTAssertEqual(volume, 24, accuracy: 1e-9)
    }

    @MainActor func testMirrorFaceFollowsItsUpstreamRotationWithoutChangingTheCopyID() async throws {
        let history = makeHistory(), sourceSketch = try Feature.rectSketch(.zero, Point2(4, 2))
        let planeSketch = try Feature.rectSketch(.zero, Point2(2, 2))
        let source = Feature.extrude(sourceSketch.id, distance: 3), support = Feature.extrude(planeSketch.id, distance: 3)
        try await append([sourceSketch, source, planeSketch, support], to: history)
        let seed = try bodyFor(source.id, in: history), supportBody = try bodyFor(support.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(supportBody.version)], to: history)
        let planeBody = try bodyFor(move.id, in: history)
        var planeKey: String?
        for key in planeBody.scene.mesh.faceReferences.values {
            let face = try await geometry.plane(ofFace: key, on: planeBody.scene.solid)
            if face.normal.x > 0.99 { planeKey = key; break }
        }
        let key = try XCTUnwrap(planeKey)
        let mirror = try await add(.bodyMirror(try .init(offset: 3)), inputs: [.target(seed.version), .face(planeBody.version, key)], to: history)
        let copy = try bodyFor(mirror.id, in: history)
        XCTAssertEqual(copy.scene.properties.minimum, SIMD3(46, 0, 0))
        XCTAssertEqual(copy.scene.properties.maximum, SIMD3(50, 2, 3))
        try await editFeature(move.id, in: history, checkDownstream: true) { $0.parameters = .transform(.init(rotation: SIMD3(0, 0, .pi / 2),
                                                                       translation: SIMD3(20, 0, 0))) }
        let result = history.current
        XCTAssertEqual(result.states[mirror.id], .valid); XCTAssertEqual(result.active[seed.id], seed.version)
        XCTAssertEqual(result.active[planeBody.id], planeBody.version)
        XCTAssertEqual(result.active[copy.id], copy.version)
        let rotatedCopy = try XCTUnwrap(result.versions[copy.version])
        XCTAssertEqual(rotatedCopy.scene.properties.minimum, SIMD3(0, 8, 0))
        XCTAssertEqual(rotatedCopy.scene.properties.maximum, SIMD3(4, 10, 3))
        XCTAssertEqual(rotatedCopy.scene.properties.volume, 24, accuracy: 1e-9)
    }

    @MainActor func testJoinedMirrorKeepsSourceReferencesAndAnIndependentSupportThroughNamedEdits() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        let sides = try draft.rectangle(.zero, Point2(36, 26), dimensioned: true)
        try draft.positionedCircle(center: Point2(13, 8), radius: 3)
        let widthDimension = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)] })
        let width = FeatureExpression(field: .sketchDimension(.scalar(widthDimension.id)), formula: try .init("half_width", unit: .mm))
        let outline = Feature.sketch(draft, expressions: [width]), stock = Feature.extrude(outline.id, distance: 12)
        let supportOutline = try Feature.rectSketch(Point2(-2, 38), Point2(0, 44))
        let support = Feature.extrude(supportOutline.id, distance: 3)
        func parameters(width: Int, offset: Int) throws -> [DocumentParameter] {
            try [("half_width", width), ("mirror_offset", offset)].map { name, value in
                .init(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }
        try await edit(history) {
            $0.manifest.features = [outline, stock, supportOutline, support]
            $0.manifest.setParameters(try parameters(width: 36, offset: 0))
        }
        let half = try bodyFor(stock.id, in: history), guide = try bodyFor(support.id, in: history)
        let plane = try await guide.planarFace(normal: SIMD3(1, 0, 0), offset: 0, geometry: service)
        let outside = try await half.planarFace(normal: SIMD3(1, 0, 0), offset: 36, geometry: service)
        let top = try await half.planarFace(normal: SIMD3(0, 0, 1), offset: 12, geometry: service)
        let offset = FeatureExpression(field: .amount, formula: try .init("mirror_offset", unit: .mm))
        let mirror = try await add(.bodyMirror(try .init(offset: 0, result: .joinSource)),
                             inputs: [.target(half.version), .face(guide.version, plane)], expressions: [offset], to: history)
        let joinedVersion = BodyVersion(half.id, mirror.id)
        func rim(on body: EvaluatedBody, x: Double) throws -> String {
            let mesh = body.scene.mesh
            let rim = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 3) < 1e-8 && simd_distance(mesh.worldPoint($0.center), SIMD3(x, 8, 12)) < 1e-8
            })
            return try XCTUnwrap(mesh.edgeReferences[rim.key])
        }
        func check(_ evaluation: PartEvaluation, width: Double, offset: Double) async throws -> EvaluatedBody {
            XCTAssertEqual(evaluation.active, [half.id: joinedVersion, guide.id: guide.version])
            XCTAssertEqual(evaluation.states[mirror.id], .valid)
            let body = try XCTUnwrap(evaluation.versions[joinedVersion])
            let solid = body.scene.solid, span = 2 * (width - offset), capArea = span * 26 - 18 * .pi
            assertSolid(body.scene.properties, volume: capArea * 12, volumeAccuracy: 1e-5)
            XCTAssertEqual(body.scene.properties.minimum.x, 2 * offset - width, accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.maximum.x, width, accuracy: 1e-7)
            XCTAssertEqual(body.scene.mesh.planarFaceKeys.count, 6)
            let originalEnd = try await service.plane(ofFace: outside, on: solid)
            XCTAssertEqual(originalEnd.normal, SIMD3(1, 0, 0))
            XCTAssertEqual(originalEnd.origin.x, width, accuracy: 1e-7)
            let (mergedArea, _) = try await service.measure(solid, key: top, kind: .area)
            XCTAssertEqual(mergedArea, capArea, accuracy: 1e-6)
            return body
        }
        let flush = try await check(history.current, width: 36, offset: 0)
        XCTAssertEqual(flush.scene.properties.volume, half.scene.properties.volume * 2, accuracy: 1e-7)
        let sourceRim = try rim(on: half, x: 13), joinedSourceRim = try rim(on: flush, x: 13)
        let reflectedRim = try rim(on: flush, x: -13)
        let originalCenter = try await service.circularEdgeCenter(flush.scene.solid, key: sourceRim)
        assertDistance(originalCenter, SIMD3(13, 8, 12), accuracy: 1e-8)
        XCTAssertNotEqual(reflectedRim, joinedSourceRim)
        let capFrame = try await service.frame(of: top, on: flush.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 2)))),
                              inputs: [.face(joinedVersion, top)], name: "Joined cap reference", to: history)
        try await setParameters(try parameters(width: 40, offset: 3), in: history, checkDownstream: true)
        let overlap = try await check(history.current, width: 40, offset: 3)
        XCTAssertEqual(history.current.states[witness.id], .valid)
        XCTAssertEqual(try rim(on: overlap, x: 13), joinedSourceRim)
        XCTAssertEqual(try rim(on: overlap, x: -7), reflectedRim)
        history.undo()
        let undone = try await check(history.current, width: 36, offset: 0)
        XCTAssertEqual(try rim(on: undone, x: -13), reflectedRim)
        history.redo()
        _ = try await check(history.current, width: 40, offset: 3)
        let directory = try temporaryFolder()
        let reopened = try await roundTrip(history, in: directory, named: "Joined Mirror.maccad")
        let replay = try await check(reopened, width: 40, offset: 3)
        XCTAssertEqual(reopened.states[witness.id], .valid); XCTAssertEqual(try rim(on: replay, x: -7), reflectedRim)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == mirror.id })
        XCTAssertEqual(saved.parameters, .bodyMirror(try .init(offset: 3, result: .joinSource)))
        XCTAssertEqual(saved.outputs, [FeatureOutput(half.id, .update, "target/\(half.id)")])
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([offset], in: reopened.package.manifest))
        let step = directory.appendingPathComponent("Joined Mirror.step")
        try await service.writeSTEP([.init(solid: replay.scene.solid, name: "Joined Mirror")], to: step)
        let imported = try await service.readSTEP(step), exchanged = try await service.scene(for: imported)
        XCTAssertEqual(exchanged.properties.volume, replay.scene.properties.volume, accuracy: 1e-5)
        XCTAssertEqual(exchanged.mesh.planarFaceKeys.count, 6)
    }

    @MainActor func testMirrorResultModeRestoresCopyAndKeepsPreviousPreviewForInvalidJoin() async throws {
        let (history, half, _) = try await makeStockHistory(size: Point2(36, 26), thickness: 12)
        let mirror = try await add(.bodyMirror(try .init(offset: 0)), inputs: [.target(half.version), .datum(.yz)], to: history)
        let copy = try bodyFor(mirror.id, in: history)
        var named = history.current.package
        let copyIndex = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == copy.id })
        let namedCopy = BodyRecord(id: copy.id, name: "Spare reflected half", visible: false)
        named.manifest.bodies[copyIndex] = namedCopy
        var sourceRecord = try XCTUnwrap(named.manifest.bodies.first { $0.id == half.id })
        sourceRecord.name = "Original stock"
        let sourceIndex = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == half.id })
        named.manifest.bodies[sourceIndex] = sourceRecord
        let document = try await openDocument(copyOf: named, assertNoError: false)
        document.editFeature(mirror.id)
        XCTAssertEqual(document.command?.mirrorResult, .newBody)
        await document.previewCommand { $0.mirrorResult = .joinSource }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let version = BodyVersion(half.id, mirror.id)
        let valid = try XCTUnwrap(document.previewBodies.first { $0.version == version })
        let fullVolume = 2 * 36.0 * 26.0 * 12.0
        XCTAssertEqual(valid.scene.properties.volume, fullVolume, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), fullVolume / 2, accuracy: 1e-7)
        for bad in ["-2 mm", "18 mm"] {
            await document.changeAndWait { $0.amount = bad }
            XCTAssertFalse(document.canApplyPreview); XCTAssertNotNil(document.error)
            XCTAssertTrue(document.previewBodies.first { $0.version == version }?.scene.solid === valid.scene.solid)
        }
        await document.changeAndApply { $0.amount = "0 mm" }
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.active, [half.id: version])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(sourceRecord))
        XCTAssertTrue(document.part.package.manifest.bodies.contains(namedCopy))
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == mirror.id }?.outputs, [
            FeatureOutput(copy.id, .create, "mirror/\(half.id)"), FeatureOutput(half.id, .update, "target/\(half.id)")
        ])
        document.undo()
        XCTAssertEqual(document.part.active, [half.id: half.version, copy.id: copy.version])
        document.redo()
        XCTAssertEqual(document.part.active, [half.id: version])
        document.editFeature(mirror.id)
        XCTAssertEqual(document.command?.mirrorResult, .joinSource)
        await document.applyCommand { $0.mirrorResult = .newBody }
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.active, [half.id: half.version, copy.id: copy.version])
        XCTAssertEqual(document.part.visibleBodies.map(\.id), [half.id])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(namedCopy))
    }

    @MainActor func testMirrorSourceChangeReopensAndRecoversDormantCopyAndSupport() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (a, _) = try await makeStock(in: history, size: Point2(8, 6), origin: Point2(2, 0), thickness: 4)
        let (_, stockB) = try await makeStock(in: history, size: Point2(6, 5), origin: Point2(20, 12), thickness: 3)
        let b = try bodyFor(stockB.id, in: history)
        let mirror = try await add(.bodyMirror(try .init(offset: 0)), inputs: [.target(a.version), .datum(.yz)],
                                   name: "Reflect Stock", to: history)
        let copyA = try bodyFor(mirror.id, in: history)
        let top = try await copyA.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let supportKey = try await service.faceLineageReference(copyA.scene.solid, key: top) ?? top
        let frame = try await service.frame(of: supportKey, on: copyA.scene.solid)
        let attachment = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                                       inputs: [.face(copyA.version, supportKey)], name: "Layout on First Copy", to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        XCTAssertEqual(document.renameBody(copyA.id, to: "First reflected stock"), "First reflected stock")
        await document.waitUntilIdle()
        document.setBodyVisibility(false, for: [copyA.id])
        let baseline = document.part.package.manifest
        let recordA = try XCTUnwrap(baseline.bodies.first { $0.id == copyA.id })
        XCTAssertEqual(recordA.name, "First reflected stock"); XCTAssertFalse(recordA.visible)
        let outputA = try XCTUnwrap(baseline.features.first { $0.id == mirror.id }?.outputs.first { $0.bodyId == copyA.id })

        func checkBody(_ version: BodyVersion, in part: PartEvaluation, minimum: SIMD3<Double>, maximum: SIMD3<Double>,
                       volume: Double, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(part.active[version.bodyId], version, file: file, line: line)
            let properties = try XCTUnwrap(part.versions[version]?.scene.properties, file: file, line: line)
            XCTAssertEqual(properties.solidCount, 1, file: file, line: line)
            assertDistance(properties.minimum, minimum, accuracy: 1e-8, file: file, line: line)
            assertDistance(properties.maximum, maximum, accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(properties.volume, volume, accuracy: 1e-8, file: file, line: line)
        }

        func checkMirror(_ part: PartEvaluation, source: EvaluatedBody, activeCopy: BodyVersion,
                         dormantCopy: BodyVersion?, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(part.states[mirror.id], .valid, file: file, line: line)
            XCTAssertEqual(part.active.count, 3, file: file, line: line)
            XCTAssertEqual(Set(part.active.keys), [a.id, b.id, activeCopy.bodyId], file: file, line: line)
            try checkBody(a.version, in: part, minimum: SIMD3(2, 0, 0), maximum: SIMD3(10, 6, 4),
                          volume: 192, file: file, line: line)
            try checkBody(b.version, in: part, minimum: SIMD3(20, 12, 0), maximum: SIMD3(26, 17, 3),
                          volume: 90, file: file, line: line)
            XCTAssertTrue(part.package.manifest.bodies.contains(recordA), file: file, line: line)
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == mirror.id }, file: file, line: line)
            XCTAssertEqual(feature.inputs, [.target(source.version), .datum(.yz)], file: file, line: line)
            XCTAssertTrue(feature.outputs.contains(outputA), file: file, line: line)
            XCTAssertEqual(Set(feature.outputs.map(\.bodyId)), Set([activeCopy.bodyId] + [dormantCopy?.bodyId].compactMap { $0 }),
                           file: file, line: line)
            if let dormantCopy { XCTAssertNil(part.versions[dormantCopy], file: file, line: line) }
            let supported = try XCTUnwrap(part.package.manifest.features.first { $0.id == attachment.id }, file: file, line: line)
            XCTAssertEqual(supported.inputs, [.face(copyA.version, supportKey)], file: file, line: line)
        }

        func checkFirstCopy(in part: PartEvaluation, dormant: BodyVersion? = nil,
                            file: StaticString = #filePath, line: UInt = #line) throws {
            try checkMirror(part, source: a, activeCopy: copyA.version, dormantCopy: dormant, file: file, line: line)
            try checkBody(copyA.version, in: part, minimum: SIMD3(-10, 0, 0), maximum: SIMD3(-2, 6, 4),
                          volume: 192, file: file, line: line)
            XCTAssertEqual(Set(part.visibleBodies.map(\.id)), [a.id, b.id], file: file, line: line)
            XCTAssertEqual(part.states[attachment.id], .valid, file: file, line: line)
            let restoredFrame = try XCTUnwrap(part.sketches[attachment.id]?.supportFrame, file: file, line: line)
            assertDistance(restoredFrame.origin, frame.origin, accuracy: 1e-8, file: file, line: line)
            assertDistance(restoredFrame.normal, frame.normal, accuracy: 1e-8, file: file, line: line)
        }

        func checkSecondCopy(_ copy: BodyVersion, in part: PartEvaluation, file: StaticString = #filePath,
                             line: UInt = #line) throws {
            XCTAssertNotEqual(copy.bodyId, copyA.id, file: file, line: line)
            try checkMirror(part, source: b, activeCopy: copy, dormantCopy: copyA.version, file: file, line: line)
            try checkBody(copy, in: part, minimum: SIMD3(-26, 12, 0), maximum: SIMD3(-20, 17, 3),
                          volume: 90, file: file, line: line)
            XCTAssertEqual(Set(part.visibleBodies.map(\.id)), [a.id, b.id, copy.bodyId], file: file, line: line)
            assertBlocked(part, feature: attachment.id, fields: [.support], file: file, line: line)
            XCTAssertEqual(part.blockingReference(for: attachment.id)?.featureID, mirror.id, file: file, line: line)
            XCTAssertNil(part.sketches[attachment.id], file: file, line: line)
        }

        func proposeSecondCopy() async throws -> BodyVersion {
            document.editFeature(mirror.id)
            XCTAssertEqual(document.command?.mirrorResult, .newBody)
            XCTAssertEqual(document.command?.target, a.version)
            document.setCommandBody(b.version, for: .target)
            await document.applyAndWait()
            let review = try XCTUnwrap(document.confirmation, document.error ?? "")
            XCTAssertEqual(review.downstreamProblems.map(\.id), [attachment.id])
            let proposedCopy = try bodyFor(mirror.id, in: review.result)
            try checkSecondCopy(proposedCopy.version, in: document.displayPart)
            XCTAssertEqual(document.part.package.manifest, baseline)
            return proposedCopy.version
        }

        try checkFirstCopy(in: document.part)
        let canceledCopy = try await proposeSecondCopy()
        document.setReviewView(.current)
        try checkFirstCopy(in: document.displayPart)
        document.setReviewView(.proposed)
        try checkSecondCopy(canceledCopy, in: document.displayPart)
        document.cancelEditing()
        XCTAssertNil(document.confirmation); XCTAssertEqual(document.part.package.manifest, baseline)
        try checkFirstCopy(in: document.part)

        let copyB = try await proposeSecondCopy()
        document.keepChange()
        try checkSecondCopy(copyB, in: document.part)
        XCTAssertEqual(document.renameBody(copyB.bodyId, to: "Second reflected stock"), "Second reflected stock")
        await document.waitUntilIdle()
        let recordB = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.id == copyB.bodyId })
        XCTAssertEqual(recordB.name, "Second reflected stock"); XCTAssertTrue(recordB.visible)
        let saved = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == mirror.id })
        let outputB = try XCTUnwrap(saved.outputs.first { $0.bodyId == copyB.bodyId })
        XCTAssertNotEqual(outputB.provenanceKey, outputA.provenanceKey)

        let (reopened, _) = try await saveAndReopenDocument(document, named: "Mirror Second Source.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        try checkSecondCopy(copyB, in: reopened.part)
        XCTAssertTrue(reopened.part.package.manifest.bodies.contains(recordB)); XCTAssertFalse(reopened.canUndo)
        reopened.editFeature(mirror.id)
        XCTAssertEqual(reopened.command?.target, b.version)
        reopened.setCommandBody(a.version, for: .target)
        await reopened.previewAndAssert()
        try checkFirstCopy(in: reopened.displayPart, dormant: copyB)
        try checkSecondCopy(copyB, in: reopened.part)
        reopened.applyPreview()
        XCTAssertNil(reopened.confirmation)
        try checkFirstCopy(in: reopened.part, dormant: copyB)
        reopened.undo()
        try checkSecondCopy(copyB, in: reopened.part)
        reopened.redo()
        try checkFirstCopy(in: reopened.part, dormant: copyB)

        let (restored, _) = try await saveAndReopenDocument(reopened, named: "Mirror Restored First Source.maccad", geometry: service)
        defer { restored.cancelOperations() }
        try checkFirstCopy(in: restored.part, dormant: copyB)
        XCTAssertTrue(restored.part.package.manifest.bodies.contains(recordB))
        let restoredMirror = try XCTUnwrap(restored.part.package.manifest.features.first { $0.id == mirror.id })
        XCTAssertEqual(restoredMirror.outputs, [outputA, outputB])
    }

    @MainActor func testJoinedTilePatternPreservesCapAndBoresThroughPitchEditsAndExchange() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(20, 16), dimensioned: true)
        try draft.positionedCircle(center: Point2(10, 8), radius: 3)
        let profile = Feature.sketch(draft), stock = Feature.extrude(profile.id, distance: 8)
        func pitchParameter(_ pitch: Int) throws -> DocumentParameter {
            .init(name: "tile_pitch", kind: .length, formula: try .init("\(pitch) mm", unit: .mm))
        }
        try await edit(history) { $0.manifest.features = [profile, stock]; $0.manifest.setParameters(try [pitchParameter(20)]) }
        let tile = try firstBody(in: history)
        let top = try await tile.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let layout = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pitch = FeatureExpression(field: .columnSpacing, formula: try .init("tile_pitch", unit: .mm))
        let feature = try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(layout), result: .joinSource)),
                              inputs: [.target(tile.version)], expressions: [pitch], to: history)
        let joinedVersion = BodyVersion(tile.id, feature.id)
        func rimKeys(on body: EvaluatedBody, pitch: Double) throws -> [String] {
            let mesh = body.scene.mesh
            return try (0..<4).map { position in
                let center = SIMD3(10 + Double(position) * pitch, 8, 8)
                let rim = try XCTUnwrap(mesh.circularEdges.first {
                    abs($0.radius - 3) < 1e-8 && simd_distance(mesh.worldPoint($0.center), center) < 1e-8
                })
                return try XCTUnwrap(mesh.edgeReferences[rim.key])
            }
        }
        func check(_ evaluation: PartEvaluation, pitch: Double) async throws -> EvaluatedBody {
            XCTAssertEqual(evaluation.active, [tile.id: joinedVersion])
            XCTAssertEqual(evaluation.states[feature.id], .valid)
            let joined = try XCTUnwrap(evaluation.versions[joinedVersion])
            let length = 20 + 3 * pitch, area = 16 * length - 36 * .pi
            assertSolid(joined.scene.properties, volume: area * 8, volumeAccuracy: 1e-6)
            XCTAssertEqual(joined.scene.properties.maximum.x, length, accuracy: 1e-8)
            XCTAssertEqual(joined.scene.mesh.planarFaceKeys.count, 6)
            XCTAssertEqual(joined.scene.mesh.circularEdges.count, 8)
            let (capArea, _) = try await service.measure(joined.scene.solid, key: top, kind: .area)
            XCTAssertEqual(capArea, area, accuracy: 1e-6)
            return joined
        }
        let flush = try await check(history.current, pitch: 20)
        let originalRim = try XCTUnwrap(tile.scene.mesh.circularEdges.first { abs(tile.scene.mesh.worldPoint($0.center).z - 8) < 1e-8 })
        let originalRimKey = try XCTUnwrap(tile.scene.mesh.edgeReferences[originalRim.key])
        let retainedCenter = try await service.circularEdgeCenter(flush.scene.solid, key: originalRimKey)
        assertDistance(retainedCenter, SIMD3(10, 8, 8), accuracy: 1e-8)
        let rims = try rimKeys(on: flush, pitch: 20)
        XCTAssertEqual(Set(rims).count, 4)
        let capFrame = try await service.frame(of: top, on: flush.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 2)))),
                              inputs: [.face(joinedVersion, top)], name: "Joined cap reference", to: history)
        try await setParameters(try [pitchParameter(18)], in: history, checkDownstream: true)
        let overlap = try await check(history.current, pitch: 18)
        XCTAssertEqual(history.current.states[witness.id], .valid)
        XCTAssertEqual(try rimKeys(on: overlap, pitch: 18), rims)
        history.undo()
        let undone = try await check(history.current, pitch: 20)
        XCTAssertEqual(try rimKeys(on: undone, pitch: 20), rims)
        history.redo()
        _ = try await check(history.current, pitch: 18)
        let directory = try temporaryFolder()
        let reopened = try await roundTrip(history, in: directory, named: "Joined Tile Pattern.maccad")
        let replay = try await check(reopened, pitch: 18)
        XCTAssertEqual(reopened.states[witness.id], .valid); XCTAssertEqual(try rimKeys(on: replay, pitch: 18), rims)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == feature.id })
        let editedLayout = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 18, rowSpacing: 0)
        XCTAssertEqual(saved.parameters, .bodyPattern(try .init(plane: .xy, pattern: .rectangular(editedLayout), result: .joinSource)))
        XCTAssertEqual(saved.outputs, [FeatureOutput(tile.id, .update, "target/\(tile.id)")])
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([pitch], in: reopened.package.manifest))
        let step = directory.appendingPathComponent("Joined Tile Pattern.step")
        try await service.writeSTEP([.init(solid: replay.scene.solid, name: "Perforated strip")], to: step)
        let imported = try await service.readSTEP(step), exchanged = try await service.scene(for: imported)
        XCTAssertEqual(exchanged.properties.volume, replay.scene.properties.volume, accuracy: 1e-6)
        XCTAssertEqual(exchanged.mesh.planarFaceKeys.count, 6); XCTAssertEqual(exchanged.mesh.circularEdges.count, 8)
    }

    @MainActor func testJoinedCircularBodyPatternConnectsQuadrantsAndRetainsItsFaceSupport() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var quarter = try SketchDraft.rectangle(.zero, Point2(8, 8))
        try quarter.positionedCircle(center: Point2(4, 4), radius: 1)
        let profile = Feature.sketch(quarter), stock = Feature.extrude(profile.id, distance: 4)
        let guideProfile = try Feature.rectSketch(Point2(-1, -1), Point2(1, 1))
        let guide = Feature.extrude(guideProfile.id, distance: 2, direction: .reverse)
        try await append([profile, stock, guideProfile, guide], to: history)
        let seed = try bodyFor(stock.id, in: history), guideBody = try bodyFor(guide.id, in: history)
        let guideTop = try await guideBody.planarFace(normal: SIMD3(0, 0, 1), offset: 0, geometry: service)
        let supportFrame = try await service.patternFaceFrame(of: guideTop, on: guideBody.scene.solid)
        let ring = try CircularCutPattern(count: 4, center: .zero, sweep: -2 * .pi)
        let feature = try await add(.bodyPattern(try .init(faceFrame: supportFrame, pattern: .circular(ring), result: .joinSource)),
                              inputs: [.target(seed.version), .face(guideBody.version, guideTop)], to: history)
        let version = BodyVersion(seed.id, feature.id)
        XCTAssertEqual(history.current.active, [seed.id: version, guideBody.id: guideBody.version])
        let joined = try XCTUnwrap(history.current.versions[version])
        assertSolid(joined.scene.properties, volume: (16 * 16 - 4 * .pi) * 4, volumeAccuracy: 1e-7)
        assertDistance(joined.scene.properties.minimum, SIMD3(-8, -8, 0), accuracy: 1e-8)
        assertDistance(joined.scene.properties.maximum, SIMD3(8, 8, 4), accuracy: 1e-8)
        XCTAssertEqual(joined.scene.mesh.planarFaceKeys.count, 6)
        let mesh = joined.scene.mesh
        let centers = mesh.circularEdges.map { mesh.worldPoint($0.center) }
        for expected in [SIMD3<Double>(4, 4, 4), SIMD3(4, -4, 4), SIMD3(-4, -4, 4), SIMD3(-4, 4, 4)] {
            XCTAssertTrue(centers.contains { simd_distance($0, expected) < 1e-8 })
        }
    }

    @MainActor func testPickingCircularJoinCenterKeepsLastValidPreviewUntilRecovery() async throws {
        let history = makeHistory(), profile = try Feature.rectSketch(.zero, Point2(8, 8))
        let extrusion = Feature.extrude(profile.id, distance: 4)
        try await append([profile, extrusion], to: history)
        let source = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let baseline = document.part.package.manifest
        document.selectBody(source.id)
        document.beginCommand(.bodyPattern) {
            $0.patternKind = .circular; $0.patternPlane = .xy; $0.patternResult = .joinSource
            $0.circularCount = "4"; $0.circularSweep = "360°"; $0.circularCenterX = "0 mm"; $0.circularCenterY = "0 mm"
        }
        let command = try XCTUnwrap(document.command), output = BodyVersion(source.id, command.id)
        document.previewCommand()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a connected pattern.")
        let original = try XCTUnwrap(document.preview?.result.versions[output])
        XCTAssertEqual(original.scene.properties.volume, 1024, accuracy: 1e-7)

        document.orient(.top, animated: false)
        document.camera.fit(minimum: SIMD3(-8, -8, 0), maximum: SIMD3(28, 28, 4))
        let size = CGSize(width: 800, height: 600), pane = CGRect(origin: .zero, size: size)
        let matrix = document.camera.matrix(aspect: Float(size.width / size.height), relativeTo: document.camera.center)
        func pick(_ point: SIMD3<Double>) throws {
            let cursor = try XCTUnwrap(document.camera.screenPoint(point, matrix: matrix, size: size))
            XCTAssertTrue(pane.contains(cursor))
            document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                       generation: document.viewportGeneration)
        }

        document.togglePatternCenterPicking()
        XCTAssertNil(document.preview); XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [source.version])
        document.cancelCommand()
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.preview?.result.versions[output]?.scene.solid === original.scene.solid)

        document.togglePatternCenterPicking()
        try pick(SIMD3(20, 20, 0))
        await document.waitUntilIdle()
        XCTAssertFalse(document.isPickingPatternCenter); XCTAssertNotNil(document.error)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.preview?.result.versions[output]?.scene.solid === original.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.togglePatternCenterPicking()
        document.cancelCommand()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.preview?.result.versions[output]?.scene.solid === original.scene.solid)

        document.togglePatternCenterPicking()
        try pick(.zero)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the restored center to connect the copies.")
        XCTAssertNil(document.error)
        document.applyPreview()
        XCTAssertEqual(document.part.active[source.id], output)
        XCTAssertEqual(try XCTUnwrap(document.part.versions[output]).scene.properties.volume, 1024, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.part.active[source.id], source.version)
    }

    @MainActor func testBodyPatternResultModeRetainsPreviousPreviewAndRestoresNamedCopy() async throws {
        let history = makeHistory()
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(20, 16)))),
                              inputs: [.datum(.xy)])
        let stock = Feature.extrude(profile.id, distance: 8)
        try await append([profile, stock], to: history)
        let tile = try firstBody(in: history)
        let layout = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(layout))), inputs: [.target(tile.version)], to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        let copy = try XCTUnwrap(copies.last)
        var named = history.current.package
        let index = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == copy.id })
        let record = BodyRecord(id: copy.id, name: "Spare tile", visible: false)
        named.manifest.bodies[index] = record
        let independent = history.current.active
        let document = try await openDocument(copyOf: named, assertNoError: false)
        document.editFeature(pattern.id)
        XCTAssertEqual(document.command?.patternResult, .newBody)
        await document.previewCommand { $0.patternResult = .joinSource }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let version = BodyVersion(tile.id, pattern.id)
        let valid = try XCTUnwrap(document.previewBodies.first { $0.version == version })
        XCTAssertEqual(valid.scene.properties.volume, 7680, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), 5120, accuracy: 1e-7)
        await document.changeAndWait { $0.columnSpacing = "22 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertNotNil(document.error)
        XCTAssertTrue(document.previewBodies.first { $0.version == version }?.scene.solid === valid.scene.solid)
        await document.changeAndApply { $0.columnSpacing = "20 mm" }
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.active, [tile.id: version])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(record))
        document.undo()
        XCTAssertEqual(document.part.active, independent)
        document.redo()
        XCTAssertEqual(document.part.active, [tile.id: version])
        document.editFeature(pattern.id)
        XCTAssertEqual(document.command?.patternResult, .joinSource)
        await document.applyCommand { $0.patternResult = .newBody }
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.active, independent)
        XCTAssertTrue(document.part.package.manifest.bodies.contains(record))
        XCTAssertFalse(document.part.visibleBodies.contains { $0.id == copy.id })
    }

    @MainActor func testCutToFacePatternFollowsTheIndependentSupport() async throws {
        let history = makeHistory(), stockProfile = try Feature.rectSketch(.zero, Point2(30, 20))
        let stopProfile = try Feature.rectSketch(Point2(50, 0), Point2(54, 4))
        let pocketProfile = try Feature.rectSketch(Point2(5, 5), Point2(8, 8))
        let stock = Feature.extrude(stockProfile.id, distance: 10), stop = Feature.extrude(stopProfile.id, distance: 4)
        try await append([stockProfile, stock, stopProfile, stop, pocketProfile], to: history)
        let target = try bodyFor(stock.id, in: history), support = try bodyFor(stop.id, in: history)
        let end = try await support.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 10, rowSpacing: 0))
        let pocket = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .toFace, pattern: pattern)),
                             inputs: [.profile(pocketProfile.id), .target(target.version), .face(support.version, end)], to: history)
        let pocketVersion = BodyVersion(target.id, pocket.id)
        XCTAssertEqual(history.current.active, [target.id: pocketVersion, support.id: support.version])
        XCTAssertEqual(history.current.patternCutDiagnostics[pocket.id]?.positionsWithoutMaterial, [])
        let initial = try XCTUnwrap(history.current.versions[pocketVersion])
        XCTAssertEqual(initial.scene.properties.volume, 6_000 - 2 * 9 * 4, accuracy: 1e-7)
        try await editFeature(stop.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 6)) }
        let deeper = try XCTUnwrap(history.current.versions[pocketVersion])
        XCTAssertEqual(deeper.scene.properties.volume, 6_000 - 2 * 9 * 6, accuracy: 1e-7)
        XCTAssertEqual(history.current.active, [target.id: pocketVersion, support.id: support.version])
        history.undo()
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === initial.scene.solid)
        history.redo()
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === deeper.scene.solid)
        let blocked = try await prepareFeatureEdit(stop.id, in: history, deletingOrSuppressing: stop.id) { $0.enabled = false }
        XCTAssertEqual(blocked.result.active[target.id], target.version)
        XCTAssertEqual(blocked.result.geometryFailures[pocket.id]?.kind, .reference)
        XCTAssertEqual(blocked.result.blockedInput(for: pocket.id)?.fields, [.support])
        XCTAssertTrue(blocked.downstreamProblems.contains { $0.id == pocket.id })
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === deeper.scene.solid)
    }

    @MainActor func testRectangularReverseJoinToAnObliqueFaceKeepsTheLastValidPreview() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let (target, _) = try await makeStock(in: history, size: Point2(30, 20), thickness: 4, direction: .reverse)
        let stop = try await makeObliquePatternStop(intercept: -4, in: history, using: service)
        let rib = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(Point2(4, 4), Point2(6, 8)))),
                          inputs: [.datum(.xy)], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        document.selectFeature(rib.id)
        document.beginCommand(.extrude)
        document.changeCommand {
            $0.mode = .join
            $0.direction = .reverse
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "2"
            $0.patternRows = "1"
            $0.columnSpacing = "6 mm"
        }
        document.setCommandBody(target.version, for: .target)
        document.setSweepExtent(.toFace)
        document.setSweepEndFace(stop.body.version, key: stop.key)
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid two-rib preview.")
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.id, target.id); XCTAssertEqual(preview.scene.properties.volume, 2_464, accuracy: 1e-7)
        XCTAssertEqual(preview.scene.properties.minimum.z, -10, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), 64, accuracy: 1e-7)
        // The seed still reaches the stop. The second rib starts on the far side of it.
        await document.changeAndWait { $0.columnSpacing = "-14 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.support])
        let issue = try XCTUnwrap(document.inputIssue?.message)
        XCTAssertTrue(issue.localizedCaseInsensitiveContains("column 2"), issue)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.changeAndWait { $0.columnSpacing = "6 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the repaired preview to apply.")
        document.applyPreview()
        let join = try XCTUnwrap(document.selectedRecord), joinedVersion = BodyVersion(target.id, join.id)
        let joined = try XCTUnwrap(document.part.versions[joinedVersion])
        XCTAssertEqual(document.part.active, [target.id: joinedVersion, stop.body.id: stop.body.version])
        let outward = simd_normalize(SIMD3<Double>(-0.5, 0, -1))
        let caps = try await patternCaps(on: joined, normal: outward, using: service)
        XCTAssertEqual(caps.count, 2)
        for (cap, x) in zip(caps, [5.0, 11.0]) {
            XCTAssertEqual(cap.center.x, x, accuracy: 1e-8); XCTAssertEqual(cap.center.y, 6, accuracy: 1e-8)
            XCTAssertEqual(cap.center.z, -4 - x / 2, accuracy: 1e-8)
            XCTAssertEqual(cap.area, 8 * sqrt(1.25), accuracy: 1e-8)
        }
    }

    @MainActor func testCircularCutToAnObliqueFaceKeepsTheCopiedFloorThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let (target, _) = try await makeStock(in: history, size: Point2(30, 28), thickness: 16)
        let stop = try await makeObliquePatternStop(intercept: 12, in: history, using: service)
        var draft = SketchDraft()
        let radius = 1.5
        try draft.positionedCircle(center: Point2(14, 12), radius: radius)
        let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], to: history)
        let pattern = CutPattern.circular(try .init(count: 3, center: Point2(10, 12), sweep: -.pi / 2))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .toFace, pattern: pattern)),
                          inputs: [.profile(profile.id), .target(target.version), .face(stop.body.version, stop.key)], to: history)
        let cutVersion = BodyVersion(target.id, cut.id), active = [target.id: cutVersion, stop.body.id: stop.body.version]
        XCTAssertEqual(history.current.active, active)
        XCTAssertEqual(history.current.patternCutDiagnostics[cut.id]?.positionsWithoutMaterial, [])
        let initial = try XCTUnwrap(history.current.versions[cutVersion])
        let outward = simd_normalize(SIMD3<Double>(-0.5, 0, -1))
        let floors = try await patternCaps(on: initial, normal: outward, using: service)
        XCTAssertEqual(floors.count, 3)
        let arcOffset = 4 / sqrt(2.0), centers = [Point2(10, 8), Point2(10 + arcOffset, 12 - arcOffset), Point2(14, 12)]
        let footprint = .pi * radius * radius
        let expectedDepths = centers.map { 12 - $0.x / 2 }
        let initialVolume = 13_440 - footprint * expectedDepths.reduce(0, +)
        XCTAssertEqual(initial.scene.properties.volume, initialVolume, accuracy: 1e-7)
        for ((floor, center), depth) in zip(zip(floors, centers), expectedDepths) {
            assertDistance(floor.center, SIMD3(center.x, center.y, depth), accuracy: 1e-8)
            XCTAssertEqual(floor.area, footprint * sqrt(1.25), accuracy: 1e-8)
        }
        let copiedFloor = try XCTUnwrap(floors.first)
        let attachmentFrame = try await service.frame(of: copiedFloor.key, on: initial.scene.solid)
        let attached = try await add(.sketch(.init(frame: attachmentFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(cutVersion, copiedFloor.key)], to: history)
        var raised = history.current.package
        let moveIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == stop.move.id })
        guard case .transform(let tilt) = stop.move.parameters else { return XCTFail("Expected the rotated stop.") }
        raised.manifest.features[moveIndex].parameters = .transform(.init(rotation: tilt.rotation,
                                                                          translation: tilt.translation + SIMD3(0, 0, 2)))
        let edit = try await history.prepare(raised, editing: stop.move.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        XCTAssertEqual(history.current.active, active)
        let rebuilt = try XCTUnwrap(history.current.versions[cutVersion]), raisedVolume = initialVolume - 6 * footprint
        XCTAssertEqual(rebuilt.scene.properties.volume, raisedVolume, accuracy: 1e-7)
        let rebuiltFloor = try await service.plane(ofFace: copiedFloor.key, on: rebuilt.scene.solid)
        assertDistance(rebuiltFloor.normal, outward, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(rebuiltFloor.origin - SIMD3(10, 8, 9), outward), 0, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.versions[cutVersion]?.scene.properties.volume, initial.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[cutVersion]?.scene.properties.volume, rebuilt.scene.properties.volume)
        let reopened = try await roundTrip(history, named: "Angled Pocket Array.maccad")
        XCTAssertEqual(reopened.active, active); XCTAssertEqual(reopened.states[attached.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, attached.inputs)
        let reopenedCut = try XCTUnwrap(reopened.versions[cutVersion])
        XCTAssertEqual(reopenedCut.scene.properties.volume, raisedVolume, accuracy: 1e-7)
        let replayedFrame = try XCTUnwrap(reopened.sketches[attached.id]?.frame)
        XCTAssertEqual(simd_dot(replayedFrame.origin - SIMD3(10, 8, 9), outward), 0, accuracy: 1e-8)
    }

    @MainActor private func makeObliquePatternStop(intercept: Double, in history: PartHistory, using service: GeometryService)
        async throws -> (move: Feature, body: EvaluatedBody, key: String) {
        let outline = try SketchDraft.rectangle(Point2(60, 0), Point2(64, 4))
        let profile = Feature.sketch(outline), extrusion = Feature.extrude(profile.id, distance: 2)
        try await append([profile, extrusion], to: history)
        let stock = try bodyFor(extrusion.id, in: history), angle = atan(0.5)
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, intercept - 2 / cos(angle)))
        let move = try await add(.transform(tilt), inputs: [.target(stock.version)], to: history)
        let stop = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        let face = try await stop.planarFace(normal: SIMD3(sin(angle), 0, cos(angle)), geometry: service)
        return (move, stop, face)
    }

    private func patternCaps(on body: EvaluatedBody, normal: SIMD3<Double>, using service: GeometryService, isolation: isolated (any Actor)? = #isolation)
        async throws -> [(key: String, area: Double, center: SIMD3<Double>)] {
        let mesh = body.scene.mesh
        var caps: [(key: String, area: Double, center: SIMD3<Double>)] = []
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: body.scene.solid)
            guard simd_distance(plane.normal, normal) < 1e-8 else { continue }
            let (area, center) = try await service.measure(body.scene.solid, key: key, kind: .area)
            caps.append((key, area, center))
        }
        return caps.sorted { $0.center.x < $1.center.x }
    }

    @MainActor func testReverseJoinAndSameTargetCutToFaceKeepTheTargetIdentity() async throws {
        let history = makeHistory(), stockProfile = try Feature.rectSketch(.zero, Point2(20, 10))
        let stopProfile = try Feature.rectSketch(Point2(30, 0), Point2(34, 4))
        let ribProfile = try Feature.rectSketch(Point2(4, 4), Point2(6, 8))
        let stock = Feature.extrude(stockProfile.id, distance: 8, direction: .reverse)
        let stop = Feature.extrude(stopProfile.id, distance: 12, direction: .reverse)
        try await append([stockProfile, stock, stopProfile, stop, ribProfile], to: history)
        let target = try bodyFor(stock.id, in: history), support = try bodyFor(stop.id, in: history)
        let normal = SIMD3<Double>(0, 0, -1)
        let stopFace = try await support.planarFace(normal: normal, geometry: geometry)
        let join = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .join, extent: .toFace)),
                           inputs: [.profile(ribProfile.id), .target(target.version), .face(support.version, stopFace)], to: history)
        let joinedVersion = BodyVersion(target.id, join.id), joined = try XCTUnwrap(history.current.versions[joinedVersion])
        XCTAssertEqual(joined.scene.properties.volume, 1_600 + 8 * 4, accuracy: 1e-7)
        XCTAssertEqual(joined.scene.properties.minimum.z, -12, accuracy: 1e-8)
        let ownFace = try await joined.planarFace(normal: normal, offset: 12, geometry: geometry)
        let cut = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .toFace)),
                          inputs: [.profile(ribProfile.id), .target(joinedVersion), .face(joinedVersion, ownFace)], to: history)
        let cutVersion = BodyVersion(target.id, cut.id)
        XCTAssertEqual(history.current.active, [target.id: cutVersion, support.id: support.version])
        let result = try XCTUnwrap(history.current.versions[cutVersion])
        XCTAssertEqual(result.scene.properties.volume, 1_600 - 8 * 8, accuracy: 1e-7)
        XCTAssertEqual(result.scene.properties.minimum.z, -8, accuracy: 1e-8)
    }

    @MainActor func testObliqueExtrudeToFaceKeepsExactCapReferencesThroughEditAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let stopProfile = try Feature.rectSketch(Point2(30, 0), Point2(34, 4))
        let stop = Feature.extrude(stopProfile.id, distance: 2)
        try await append([stopProfile, stop], to: history)
        let supportStock = try firstBody(in: history)
        let tilt = RigidTransform(rotation: SIMD3(0, -.pi / 4, 0), translation: SIMD3(0, 0, 4 - 2 * sqrt(2)))
        let (support, move) = try await addBody(.transform(tilt), inputs: [.target(supportStock.version)], to: history)
        let normal = simd_normalize(SIMD3<Double>(-1, 0, 1))
        let stopFace = try await support.planarFace(normal: normal, geometry: service)
        let tangent = try await support.planarFace(normal: SIMD3(0, 1, 0), geometry: service)
        var draft = try SketchDraft.rectangle(.zero, Point2(8, 6))
        draft.entities.append(SketchEntity(.circle(center: Point2(2, 3), radius: 1)))
        try draft.rectangle(Point2(12, 0), Point2(14, 3))
        let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], to: history)
        let end = FeatureInput.face(support.version, stopFace)
        let rejected = [Feature.extrude(profile.id, distance: 8, direction: .reverse, extent: .toFace, extraInputs: [end]),
            Feature.extrude(profile.id, distance: 8, extent: .toFace, extraInputs: [.face(support.version, tangent)])
        ]
        let baseline = history.current.package.manifest
        for feature in rejected {
            try await assertGeometryFailure("The invalid termination should fail.") {
                try await append(feature, to: history)
            } verify: { error in XCTAssertTrue(error.fields.contains(.support), error.message) }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertTrue(history.current.bodies.first?.scene.solid === support.scene.solid)
        }
        let sweep = try await add(.extrude(.init(distance: 8, extent: .toFace)), inputs: [.profile(profile.id), end], to: history)
        let outputs = history.current.bodies.filter { $0.version.featureId == sweep.id }
        XCTAssertEqual(outputs.count, 2)
        let web = try XCTUnwrap(outputs.first { $0.scene.properties.minimum.x < 1 })
        let tab = try XCTUnwrap(outputs.first { $0.id != web.id })
        XCTAssertEqual(web.scene.properties.volume, 384 - 6 * .pi, accuracy: 1e-7)
        XCTAssertEqual(tab.scene.properties.volume, 102, accuracy: 1e-7)
        XCTAssertEqual(history.current.active[support.id], support.version)
        let cap = try await web.planarFace(normal: normal, offset: 4 / sqrt(2), geometry: service)
        let capFrame = try await service.frame(of: cap, on: web.scene.solid)
        let attached = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(web.version, cap)], to: history)
        var crossing = history.current.package
        let moveIndex = try XCTUnwrap(crossing.manifest.features.firstIndex { $0.id == move.id })
        crossing.manifest.features[moveIndex].parameters = .transform(.init(rotation: tilt.rotation,
                                                                            translation: tilt.translation - SIMD3(0, 0, 5)))
        let rejectedCrossing = try await history.prepare(crossing, editing: move.id)
        XCTAssertEqual(rejectedCrossing.result.geometryFailures[sweep.id]?.fields, [.support])
        XCTAssertNil(rejectedCrossing.result.active[web.id]); XCTAssertNil(rejectedCrossing.result.active[tab.id])
        XCTAssertTrue(history.current.versions[web.version]?.scene.solid === web.scene.solid)
        var raised = history.current.package
        raised.manifest.features[moveIndex].parameters = .transform(.init(rotation: tilt.rotation,
                                                                         translation: tilt.translation + SIMD3(0, 0, 2)))
        let candidate = try await history.prepare(raised, editing: move.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        let rebuilt = try XCTUnwrap(history.current.versions[web.version])
        XCTAssertEqual(rebuilt.scene.properties.volume, 480 - 8 * .pi, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(history.current.versions[tab.version]).scene.properties.volume, 114, accuracy: 1e-7)
        XCTAssertEqual(simd_dot(try XCTUnwrap(history.current.sketches[attached.id]).frame.origin, normal), 6 / sqrt(2), accuracy: 1e-8)
        let active = [support.id: support.version, web.id: web.version, tab.id: tab.version]
        var fixed = history.current.package
        let sweepIndex = try XCTUnwrap(fixed.manifest.features.firstIndex { $0.id == sweep.id })
        fixed.manifest.features[sweepIndex].parameters = .extrude(.init(distance: 10))
        fixed.manifest.features[sweepIndex].inputs = [.profile(profile.id)]
        let straight = try await history.prepare(fixed, editing: sweep.id)
        XCTAssertTrue(straight.downstreamProblems.isEmpty, straight.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(straight)
        XCTAssertEqual(history.current.active, active)
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[attached.id]).frame.origin.z, 10, accuracy: 1e-8)
        try await edit(history, editing: sweep.id) {
            $0.manifest.features[sweepIndex].parameters = sweep.parameters
            $0.manifest.features[sweepIndex].inputs = sweep.inputs
        }
        let reopened = try await roundTrip(history, named: "Oblique Termination.maccad")
        XCTAssertEqual(reopened.active, active); XCTAssertEqual(reopened.states[attached.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == sweep.id }?.inputs, sweep.inputs)
        let reopenedWeb = try XCTUnwrap(reopened.versions[web.version])
        let reopenedCap = try await service.plane(ofFace: cap, on: reopenedWeb.scene.solid)
        XCTAssertEqual(simd_dot(reopenedCap.origin, normal), 6 / sqrt(2), accuracy: 1e-8)
        assertDistance(reopenedCap.normal, normal, accuracy: 1e-8)
    }

    @MainActor func testObliqueExtrudeToFaceKeepsAParameterLinkedPerpendicularEndOffset() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let stop = try await makeObliquePatternStop(intercept: 14, in: history, using: service)
        let normal = simd_normalize(SIMD3<Double>(0.5, 0, 1)), incline = sqrt(1.25)
        // The underside has an outward normal opposed to the sweep direction.
        let face = try await stop.body.planarFace(normal: -normal, geometry: service), intercept = 14 - 2 * incline
        let profile = try await add(Feature.rectSketch(Point2(4, 2), Point2(10, 6)), to: history)
        func allowance(_ value: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "allowance", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([allowance(1.5)], in: history)
        let expression = FeatureExpression(field: .endOffset, formula: try .init("allowance", unit: .mm))
        let sweep = try await add(.extrude(.init(distance: 8, extent: .toFace, endOffset: 1.5)),
                                  inputs: [.profile(profile.id), .face(stop.body.version, face)],
                                  expressions: [expression], to: history)
        let initial = try bodyFor(sweep.id, in: history)
        let cap = try await initial.planarFace(normal: normal, offset: intercept / incline - 1.5, geometry: service)
        let frame = try await service.frame(of: cap, on: initial.scene.solid)
        let attached = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                     inputs: [.face(initial.version, cap)], to: history)

        func check(_ part: PartEvaluation, raised: Double, offset: Double) async throws {
            assertValid(part, sweep.id, attached.id)
            XCTAssertEqual(part.active[initial.id], initial.version)
            let body = try XCTUnwrap(part.versions[initial.version])
            let meanHeight = intercept + raised - 7 / 2.0 - offset * incline
            XCTAssertEqual(body.scene.properties.volume, 24 * meanHeight, accuracy: 1e-7)
            let planeOffset = (intercept + raised) / incline - offset
            let plane = try await service.plane(ofFace: cap, on: body.scene.solid)
            assertDistance(plane.normal, normal, accuracy: 1e-8)
            XCTAssertEqual(simd_dot(plane.origin, normal), planeOffset, accuracy: 1e-8)
            let attachment = try XCTUnwrap(part.sketches[attached.id]?.frame)
            XCTAssertEqual(simd_dot(attachment.origin, normal), planeOffset, accuracy: 1e-8)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            XCTAssertEqual(record.inputs, sweep.inputs)
            XCTAssertEqual(record.expressions, try capturedTestExpressions([expression], in: part.package.manifest))
            guard case .extrude(let parameters) = record.parameters else { return XCTFail("Expected an extrusion.") }
            XCTAssertEqual(parameters.endOffset, offset)
        }

        try await check(history.current, raised: 0, offset: 1.5)
        try await editFeature(stop.move.id, in: history, checkDownstream: true) { feature in
            guard case .transform(let original) = feature.parameters else { return XCTFail("Expected a transformed support.") }
            feature.parameters = .transform(.init(rotation: original.rotation, translation: original.translation + SIMD3(0, 0, 2)))
        }
        try await check(history.current, raised: 2, offset: 1.5)
        try await setParameters([allowance(-1.25)], in: history, checkDownstream: true)
        try await check(history.current, raised: 2, offset: -1.25)
        try await setParameters([allowance(0)], in: history, checkDownstream: true)
        try await check(history.current, raised: 2, offset: 0)
        history.undo()
        try await check(history.current, raised: 2, offset: -1.25)
        history.redo()
        let reopened = try await roundTrip(history, named: "Oblique End Offset.maccad")
        try await check(reopened, raised: 2, offset: 0)
    }

    @MainActor func testReverseCutToFaceEndOffsetKeepsTheLastValidPatternPreview() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(30, 20), thickness: 10)
        let bottom = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let profile = try await add(Feature.sketch(try SketchDraft.rectangle(Point2(5, 5), Point2(8, 8)), offset: 10), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let committed = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.setSweepDirection(.reverse)
        document.setCommandBody(stock.version, for: .target)
        document.setSweepExtent(.toFace)
        document.setSweepEndFace(stock.version, key: bottom)
        let command = try XCTUnwrap(document.command)
        let offset = try XCTUnwrap(ModelNumericInput(.endOffset, for: command, sketchSpace: .datum))

        func check(_ body: EvaluatedBody, floorZ: Double) async throws {
            XCTAssertEqual(body.id, stock.id)
            XCTAssertEqual(body.scene.properties.volume, 6000 - 18 * (10 - floorZ), accuracy: 1e-7)
            let floors = try await patternCaps(on: body, normal: SIMD3(0, 0, 1), using: service)
                .filter { abs($0.center.z - floorZ) < 1e-8 }
            XCTAssertEqual(floors.count, 2)
            for (floor, x) in zip(floors, [6.5, 16.5]) {
                assertDistance(floor.center, SIMD3(x, 6.5, floorZ), accuracy: 1e-8)
                XCTAssertEqual(floor.area, 9, accuracy: 1e-8)
            }
        }

        await document.previewCommand {
            offset.setText("2 mm", in: &$0)
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "2"
            $0.patternRows = "1"
            $0.columnSpacing = "10 mm"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let valid = try document.firstPreviewBody()
        try await check(valid, floorZ: 2)
        await document.changeAndWait { offset.setText("11 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.support, .endOffset])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === valid.scene.solid)
        XCTAssertEqual(document.part.package.manifest, committed)

        await document.changeAndApply { offset.setText("3 mm", in: &$0) }
        let cut = try XCTUnwrap(document.selectedRecord), applied = try document.firstBody()
        XCTAssertEqual(applied.version, BodyVersion(stock.id, cut.id))
        XCTAssertEqual(cut.inputs, [.profile(profile.id), .target(stock.version), .face(stock.version, bottom)])
        try await check(applied, floorZ: 3)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 6000, accuracy: 1e-7)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Pocket Floor Offset.maccad", geometry: service).document
        try await check(reopened.firstBody(), floorZ: 3)
    }

    @MainActor func testExtrudeToFiniteObliqueFaceFollowsItsSupportAndRejectsAnOpening() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let angle = -atan(0.5), thickness = 1.0, intercept = 14.0
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, intercept - thickness / cos(angle)))
        let normal = simd_normalize(SIMD3<Double>(-0.5, 0, 1))
        var outline = try SketchDraft.rectangle(Point2(-2, -3), Point2(16, 12))
        let hole = SketchEntity(.circle(center: Point2(13, 5), radius: 1))
        outline.entities.append(hole)
        let stopProfile = try await add(Feature.sketch(outline), to: history)
        let stop = try await add(Feature.extrude(stopProfile.id, distance: thickness), to: history)
        let stopStock = try bodyFor(stop.id, in: history)
        let (support, move) = try await addBody(.transform(tilt), inputs: [.target(stopStock.version)], to: history)
        let cap = try await support.planarFace(normal: normal, geometry: service)
        let ribProfile = try await add(Feature.rectSketch(Point2(2, 3), Point2(8, 7)), to: history)
        let endReference = FeatureInput.face(support.version, cap)
        let sweep = try await add(.extrude(.init(distance: 8, extent: .toFace, endOffset: 1, requiresEndFaceCoverage: true)),
                                  inputs: [.profile(ribProfile.id), endReference], to: history)
        let first = try bodyFor(sweep.id, in: history)

        func check(_ part: PartEvaluation, raise: Double) throws -> EvaluatedBody {
            assertValid(part, move.id, sweep.id)
            XCTAssertEqual(part.active[support.id], support.version)
            XCTAssertEqual(part.active[first.id], first.version)
            let body = try XCTUnwrap(part.versions[first.version])
            XCTAssertEqual(body.scene.properties.volume, 24 * (intercept + raise + 2.5 - 1 / cos(angle)), accuracy: 1e-7)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            XCTAssertEqual(record.inputs, [.profile(ribProfile.id), endReference])
            XCTAssertEqual(record.parameters, sweep.parameters)
            return body
        }

        _ = try check(history.current, raise: 0)
        try await editFeature(move.id, in: history, checkDownstream: true) {
            $0.parameters = .transform(.init(rotation: tilt.rotation, translation: tilt.translation + SIMD3(0, 0, 2)))
        }
        let raised = try check(history.current, raise: 2)
        try await captureFiniteEndFaceIfRequested(support: try bodyFor(move.id, in: history), rib: raised)

        let localX = (5 - sin(angle) * thickness) / cos(angle)
        let interrupted = try await prepareFeatureEdit(stopProfile.id, in: history) {
            let index = try XCTUnwrap(outline.entities.firstIndex { $0.id == hole.id })
            outline.entities[index] = SketchEntity(.circle(center: Point2(localX, 5), radius: 1), id: hole.id)
            $0.parameters = .sketch(.init(frame: SketchFrame(.xy), draft: outline))
        }
        let interruptedSupport = try XCTUnwrap(interrupted.result.versions[support.version])
        let retainedPlane = try await service.plane(ofFace: cap, on: interruptedSupport.scene.solid)
        assertDistance(retainedPlane.normal, normal, accuracy: 1e-8)
        XCTAssertTrue(interrupted.result.geometryFailures[sweep.id]?.fields.contains(.support) == true)
        XCTAssertEqual(interrupted.downstreamProblems.map(\.id), [sweep.id])
        XCTAssertNil(interrupted.result.active[first.id])
        XCTAssertTrue(history.current.versions[first.version]?.scene.solid === raised.scene.solid)
        try history.commit(interrupted)
        XCTAssertNil(history.current.active[first.id])
        history.undo()
        XCTAssertTrue(try check(history.current, raise: 2).scene.solid === raised.scene.solid)
        history.redo()
        XCTAssertNil(history.current.active[first.id])
        history.undo()
        let reopened = try await roundTrip(history, named: "Covered End Face.maccad")
        _ = try check(reopened, raise: 2)
    }

    @MainActor func testFiniteEndFaceCutPatternRetainsValidPreviewWhenACopyCrossesAnOpening() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(20, 12), thickness: 12)
        var outline = try SketchDraft.rectangle(.zero, Point2(16, 12))
        outline.entities.append(SketchEntity(.circle(center: Point2(10, 5), radius: 0.65)))
        let stopProfile = try await add(Feature.sketch(outline), to: history)
        let stop = try await add(Feature.extrude(stopProfile.id, distance: 2), to: history)
        let support = try bodyFor(stop.id, in: history)
        let cap = try await support.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let profile = try await add(Feature.sketch(try SketchDraft.rectangle(Point2(3, 4), Point2(5, 6)), offset: 12), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let committed = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.setSweepDirection(.reverse)
        document.setCommandBody(stock.version, for: .target)
        document.setSweepExtent(.toFace)
        document.setSweepEndFace(support.version, key: cap)
        await document.previewCommand {
            $0.requiresEndFaceCoverage = true
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "2"
            $0.patternRows = "1"
            $0.columnSpacing = "4 mm"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let valid = try document.firstPreviewBody()
        XCTAssertEqual(valid.scene.properties.volume, 2800, accuracy: 1e-7)
        await document.changeAndWait { $0.columnSpacing = "6 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.inputIssue?.fields.contains(.support) == true, document.error ?? "")
        XCTAssertTrue(document.inputIssue?.message.contains("Row 1, Column 2") == true, document.error ?? "")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === valid.scene.solid)
        XCTAssertEqual(document.part.package.manifest, committed)

        await document.changeAndAssertPreview { $0.requiresEndFaceCoverage = false }
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 2800, accuracy: 1e-7)
        await document.changeAndApply { $0.requiresEndFaceCoverage = true; $0.columnSpacing = "4 mm" }
        let cut = try XCTUnwrap(document.selectedRecord)
        guard case .extrude(let parameters) = cut.parameters else { return XCTFail("Expected a Cut.") }
        XCTAssertTrue(parameters.requiresEndFaceCoverage)
        XCTAssertEqual(cut.inputs, [.profile(profile.id), .target(stock.version), .face(support.version, cap)])
        let cutVersion = BodyVersion(stock.id, cut.id)
        XCTAssertEqual(document.part.active, [stock.id: cutVersion, support.id: support.version])
        document.undo()
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Covered Cut Copies.maccad", geometry: service).document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active[stock.id], cutVersion)
        reopened.editFeature(cut.id)
        XCTAssertTrue(reopened.command?.requiresEndFaceCoverage == true)
    }

    @MainActor private func captureFiniteEndFaceIfRequested(support: EvaluatedBody, rib: EvaluatedBody) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_FINITE_FACE_SCREENSHOT"] else { return }
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([support.scene.mesh, rib.scene.mesh], colors: [SIMD3(0.34, 0.58, 0.75), SIMD3(0.86, 0.52, 0.24)])
        var camera = Camera()
        camera.angles = Camera.angles(facing: SIMD3(1, -2, 1.2))
        camera.fit(minimum: simd_min(support.scene.properties.minimum, rib.scene.properties.minimum),
                   maximum: simd_max(support.scene.properties.maximum, rib.scene.properties.maximum))
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 680, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        try writePNG(image, toPath: path)
    }

    @MainActor func testCutToFaceRetainsSettledPreviewWhenReplacingItsEndFace() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(30, 20), thickness: 10)
        let bottom = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), geometry: service)
        var layout = SketchDraft()
        let contour = try layout.rectangle(Point2(5, 5), Point2(8, 8))
        layout.entities.append(SketchEntity(.line(Point2(0, 0), Point2(10, 0))))
        let sketch = try await add(Feature.sketch(layout, offset: 10, name: "Pocket Outline"), to: history)
        let end = FeatureInput.face(stock.version, bottom)
        let cut = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .toFace,
                                                 profileCurveIDs: contour.sorted(), endOffset: 2)),
                                inputs: [.profile(sketch.id), .target(stock.version), end], name: "Pocket To Face", to: history)
        let unrelatedSketch = try await add(Feature.rectSketch(Point2(500, 0), Point2(520, 10)), to: history)
        let unrelated = try await add(Feature.extrude(unrelatedSketch.id, distance: 5), to: history)
        let unrelatedBody = try bodyFor(unrelated.id, in: history)
        var package = history.current.package
        for index in package.manifest.bodies.indices { package.manifest.bodies[index].visible = false }
        let document = try await openDocument(copyOf: package, geometry: service)
        let baseline = document.part.package.manifest
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.editFeature(cut.id)
        await document.previewAndAssert()
        let original = try document.firstPreviewBody()
        XCTAssertEqual(original.scene.properties.volume, 5928, accuracy: 1e-8)

        XCTAssertTrue(document.canPickSweepEndFaceInViewport)
        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace); XCTAssertNil(document.preview)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        XCTAssertTrue(document.canFitSweepEndFaceBodies)
        document.orient(.bottom, animated: false)
        document.fitSweepEndFaceBodies()
        assertDistance(document.camera.center, SIMD3(15, 10, 5), accuracy: 1e-9)
        let camera = document.camera, size = CGSize(width: 512, height: 512), point = SIMD3<Double>(15, 10, 0)
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(point - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        guard case .solid(let bottomPick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                        bodies: document.visibleGeometry, kind: .face,
                                                                        planarFacesOnly: true, persistentFacesOnly: true)
        else { return XCTFail("The viewport did not pick the hidden target's bottom face.") }
        XCTAssertEqual(bottomPick.key, bottom)
        document.cancelCommand()
        XCTAssertFalse(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.isWorking, "Canceling the picker should restore the already evaluated preview.")
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)

        document.toggleModelPlaneFacePicking()
        document.selectCurrent(.init(kind: .face, version: stock.version, key: side))
        XCTAssertFalse(document.isPickingModelPlaneFace)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.inputIssue?.fields.contains(.support) == true)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        XCTAssertEqual(document.visibleGeometry.first?.version, original.version)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.toggleModelPlaneFacePicking()
        document.selectCurrent(bottomPick)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let recovered = try document.firstPreviewBody()
        document.toggleModelPlaneFacePicking()
        document.selectCurrent(.init(kind: .face, version: stock.version, key: bottom))
        XCTAssertFalse(document.isWorking, "Choosing the same face should leave the current preview ready to apply.")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === recovered.scene.solid)

        await document.changeAndApply { $0.endOffset = "3 mm" }
        let applied = try XCTUnwrap(document.part.versions[original.version])
        XCTAssertEqual(applied.version, original.version)
        XCTAssertEqual(applied.scene.properties.volume, 5937, accuracy: 1e-8)
        XCTAssertEqual(document.selectedRecord?.inputs, [.profile(sketch.id), .target(stock.version), end])
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.part.active[unrelatedBody.id], unrelatedBody.version)
    }

    func testExtrudeEndOffsetWireIsOptionalAndLimitedToFaceExtent() throws {
        let legacy = Data(#"{"direction":"normal","distance":8,"extent":"toFace","mode":"newBody"}"#.utf8)
        let decoder = JSONDecoder(), withoutOffset = try decoder.decode(ExtrudeParameters.self, from: legacy)
        XCTAssertNil(withoutOffset.endOffset)
        for offset in [-100_000.0, -2.125, 0, 100_000] {
            let parameters = ExtrudeParameters(distance: 8, extent: .toFace, endOffset: offset)
            let encoded = try JSONEncoder().encode(parameters)
            XCTAssertEqual(try decoder.decode(ExtrudeParameters.self, from: encoded), parameters)
        }
        for wire in [
            #"{"direction":"normal","distance":8,"extent":"toFace","mode":"newBody","endOffset":null}"#,
            #"{"direction":"normal","distance":8,"extent":"toFace","mode":"newBody","endOffset":100000.001}"#,
            #"{"direction":"normal","distance":8,"mode":"newBody","endOffset":0}"#,
            #"{"direction":"normal","distance":8,"extent":"throughAll","mode":"cut","endOffset":2}"#
        ] {
            XCTAssertThrowsError(try decoder.decode(ExtrudeParameters.self, from: Data(wire.utf8)))
        }
    }

    func testExtrudeFaceCoverageWireKeepsTheLegacyDefaultAndRequiresFaceExtent() throws {
        let decoder = JSONDecoder()
        let legacy = Data(#"{"direction":"normal","distance":8,"extent":"toFace","mode":"newBody"}"#.utf8)
        XCTAssertFalse(try decoder.decode(ExtrudeParameters.self, from: legacy).requiresEndFaceCoverage)
        let covered = ExtrudeParameters(distance: 8, extent: .toFace, requiresEndFaceCoverage: true)
        XCTAssertEqual(try decoder.decode(ExtrudeParameters.self, from: JSONEncoder().encode(covered)), covered)
        let missingEndFace = Data(#"{"direction":"normal","distance":8,"mode":"newBody","requiresEndFaceCoverage":true}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(ExtrudeParameters.self, from: missingEndFace))
    }

    @MainActor func testExtrudeToFaceCommandRepairsAnUnavailableEndFace() async throws {
        let history = makeHistory()
        func profile(from start: Point2, to end: Point2) throws -> Feature {
            try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft.rectangle(start, end))), inputs: [.datum(.xy)])
        }
        let firstOutline = try profile(from: Point2(30, 0), to: Point2(40, 10))
        let secondOutline = try profile(from: Point2(50, 0), to: Point2(60, 10))
        let firstStop = Feature.extrude(firstOutline.id, distance: 10)
        let secondStop = Feature.extrude(secondOutline.id, distance: 15), rib = try profile(from: .zero, to: Point2(10, 5))
        try await append([firstOutline, firstStop, secondOutline, secondStop, rib], to: history)
        let document = try makeDocument(), authoredStop = try bodyFor(firstStop.id, in: history)
        var package = history.current.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == authoredStop.id })
        package.manifest.bodies[hiddenIndex].visible = false
        await document.openCopy(package).value
        let first = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == firstStop.id })
        let second = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == secondStop.id })
        let firstCap = try XCTUnwrap(document.part.shellOpenings(for: first.version).end)
        let secondCap = try XCTUnwrap(document.part.shellOpenings(for: second.version).end)
        document.selectFeature(rib.id)
        document.beginCommand(.extrude)
        document.setSweepExtent(.toFace)
        document.previewCommand()
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        document.setSweepEndFace(first.version, key: firstCap)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(draft.endFace, .face(first.version, firstCap))
        let firstResult = try document.firstPreviewBody()
        XCTAssertEqual(firstResult.scene.properties.volume, 500, accuracy: 1e-6)
        document.applyPreview()
        let produced = try XCTUnwrap(document.selectedFeature)
        let id = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == produced }).id
        document.selectFeature(firstStop.id)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [produced])
        document.keepChange()
        document.selectFeature(produced)
        XCTAssertEqual(document.sweepEndFaceLabel(document.selectedRecord?.inputs.last, before: produced), "Unavailable end face")
        document.editSelected()
        XCTAssertTrue(document.isPickingModelPlaneFace); XCTAssertFalse(document.canPreviewCommand)
        document.selectFace(second, key: secondCap)
        XCTAssertFalse(document.isPickingModelPlaneFace)
        await document.applyAndWait()
        let repaired = try XCTUnwrap(document.part.bodies.first { $0.id == id })
        XCTAssertEqual(repaired.scene.properties.volume, 750, accuracy: 1e-6)
        XCTAssertEqual(document.selectedRecord?.inputs.last, .face(second.version, secondCap))
    }

    @MainActor func testHoleRepairsEndFaceUsingAnOffsetFromItsEntryPlane() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 10)
        let stopProfile = try Feature.rectSketch(Point2(65, 0), Point2(75, 10))
        let stop = Feature.extrude(stopProfile.id, distance: 6)
        try await append([stopProfile, stop], to: history)
        let stopBody = try bodyFor(stop.id, in: history)
        let stopFace = try await stopBody.topFace(at: 6, geometry: geometry)
        let entry = try await stock.topFace(at: 10, geometry: geometry)
        let entryInput = FeatureInput.face(stock.version, entry.key)
        let stopInput = FeatureInput.face(stopBody.version, stopFace.key)
        let position = SIMD3<Double>(30, 20, 10) - entry.frame.origin
        let center = Point2(simd_dot(position, entry.frame.xDirection), simd_dot(position, entry.frame.yDirection))
        let parameters = try HoleParameters(frame: entry.frame, center: center, diameter: 4, depth: .toFace)
        let hole = try await add(.hole(parameters), inputs: [.target(stock.version), entryInput, stopInput], to: history)
        let document = try await openDocument(copyOf: history.current.package)

        document.selectFeature(stop.id)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [hole.id])
        document.keepChange()
        XCTAssertEqual(document.part.blockedInput(for: hole.id)?.fields, [.endFace])

        document.selectFeature(hole.id)
        document.editSelected()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        let repairing = try XCTUnwrap(document.command)
        XCTAssertEqual(repairing.hole?.support, entryInput); XCTAssertEqual(repairing.endFace, stopInput)
        let target = try XCTUnwrap(document.sweepEndFaceBodies(for: repairing).first { $0.version == stock.version })
        let entryOrdinal = try XCTUnwrap(target.scene.mesh.faceOrdinal(for: entry.key))
        XCTAssertTrue(target.scene.mesh.persistentPlanarFaceOrdinals.contains(entryOrdinal))
        document.selectCurrent(.init(kind: .face, version: stock.version, key: entry.key))
        XCTAssertFalse(document.isPickingModelPlaneFace); XCTAssertEqual(document.command?.endFace, entryInput)
        await document.previewAndWait()
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.endFace])

        await document.changeAndAssertPreview { $0.endOffset = "-3 mm" }
        let preview = try document.firstPreviewBody(), drilled = BodyVersion(stock.id, hole.id)
        XCTAssertEqual(preview.version, drilled)
        XCTAssertEqual(preview.scene.properties.volume, 24_000 - 12 * .pi, accuracy: 1e-7)
        let floor = try await preview.topFace(at: 7, geometry: geometry)
        await document.changeAndWait { $0.endOffset = "0 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.changeAndApply { $0.endOffset = "-3 mm" }
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(stock.version), entryInput, entryInput])

        document.undo()
        XCTAssertEqual(document.part.blockedInput(for: hole.id)?.fields, [.endFace])
        document.redo()
        XCTAssertEqual(document.part.active, [stock.id: drilled])
        await document.editFeatureAndApply(extrusion.id) { $0.amount = "14 mm" }
        let reopened = try await saveAndReopenDocument(document, named: "Hole from Entry Plane.maccad").document
        XCTAssertEqual(reopened.part.active, [stock.id: drilled])
        let body = try XCTUnwrap(reopened.part.versions[drilled])
        XCTAssertEqual(body.scene.properties.volume, 33_600 - 12 * .pi, accuracy: 1e-7)
        let replayedFloor = try await geometry.plane(ofFace: floor.key, on: body.scene.solid)
        XCTAssertEqual(replayedFloor.origin.z, 11, accuracy: 1e-8)
    }

    @MainActor func testObliqueCounterboreChecksShoulderAndShaftClearanceSeparately() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 16)
        let entry = try await stock.topFace(at: 16, geometry: geometry)
        let stop = try await makeObliquePatternStop(intercept: 15.8, in: history, using: geometry)
        let displacement = SIMD3(10.0, 20, 16) - entry.frame.origin
        let center = Point2(simd_dot(displacement, entry.frame.xDirection), simd_dot(displacement, entry.frame.yDirection))
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 16, rowSpacing: 0)
        let parameters = try HoleParameters(frame: entry.frame, center: center, diameter: 8, depth: .toFace,
                                            entrance: .counterbore(diameter: 12, depth: 2), pattern: .rectangular(grid))
        let hole = try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, entry.key),
                                                             .face(stop.body.version, stop.key)], to: history)
        let version = BodyVersion(stock.id, hole.id), initial = try XCTUnwrap(history.current.versions[version])
        let floorNormal = simd_normalize(SIMD3(0.5, 0, 1))
        let floors = try await patternCaps(on: initial, normal: floorNormal, using: geometry)
        XCTAssertEqual(floors.count, 2)
        let floor = try XCTUnwrap(floors.first)
        let floorFrame = try await geometry.frame(of: floor.key, on: initial.scene.solid)
        let attached = try await add(.sketch(.init(frame: floorFrame, draft: try .rectangle(.zero, Point2(1, 1)))),
                                     inputs: [.face(version, floor.key)], to: history)
        guard case .transform(let tilt) = stop.move.parameters else { return XCTFail("Expected the rotated stop.") }
        func raisingStop(by lift: Double) async throws -> PartHistory.Candidate {
            var proposed = history.current.package
            let index = try XCTUnwrap(proposed.manifest.features.firstIndex { $0.id == stop.move.id })
            proposed.manifest.features[index].parameters = .transform(.init(rotation: tilt.rotation,
                                                                             translation: tilt.translation + SIMD3(0, 0, lift)))
            return try await history.prepare(proposed, editing: stop.move.id)
        }

        // At the seed the nearest edge of the outer shoulder has 0.0005 mm of
        // clearance; at the shaft there is still 1.0005 mm below the entrance.
        let raised = try await raisingStop(by: 0.1995)
        XCTAssertTrue(raised.downstreamProblems.isEmpty, raised.downstreamProblems.map(\.message).joined(separator: "\n"))
        let rebuilt = try XCTUnwrap(raised.result.versions[version])
        XCTAssertEqual(raised.result.active, [stock.id: version, stop.body.id: stop.body.version])
        let removedVolume = (16 * (5.0005 + 13.0005) + 2 * (36 - 16) * 2) * Double.pi
        XCTAssertEqual(rebuilt.scene.properties.volume, 38_400 - removedVolume, accuracy: 1e-7)
        let rebuiltFloor = try await geometry.plane(ofFace: floor.key, on: rebuilt.scene.solid)
        XCTAssertEqual(simd_dot(rebuiltFloor.origin - SIMD3(10, 20, 10.9995), floorNormal), 0, accuracy: 1e-8)
        try history.commit(raised)
        history.undo()
        XCTAssertTrue(history.current.versions[version]?.scene.solid === initial.scene.solid)
        history.redo()
        XCTAssertTrue(history.current.versions[version]?.scene.solid === rebuilt.scene.solid)

        let clipped = try await raisingStop(by: 0.2005)
        XCTAssertEqual(clipped.result.geometryFailures[hole.id]?.fields, [.endFace])
        XCTAssertTrue(clipped.result.geometryFailures[hole.id]?.message.hasPrefix("Column 1, Row 1:") == true)
        XCTAssertTrue(history.current.versions[version]?.scene.solid === rebuilt.scene.solid)
        let reopened = try await roundTrip(history, named: "Close Counterbore Shoulder.maccad")
        XCTAssertEqual(reopened.active, [stock.id: version, stop.body.id: stop.body.version])
        XCTAssertEqual(reopened.states[attached.id], .valid)
        let reopenedFloor = try XCTUnwrap(reopened.sketches[attached.id]?.frame)
        XCTAssertEqual(simd_dot(reopenedFloor.origin - SIMD3(10, 20, 10.9995), floorNormal), 0, accuracy: 1e-8)
    }

    @MainActor func testScaledObliqueCounterboreChecksLaterJoinsAgainstItsTransformedCavity() async throws {
        let service = geometry
        let (history, blank, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let underside = try Feature.rectSketch(Point2(6, 12), Point2(17, 28))
        try await append(underside, to: history)
        let pocket = try await add(.extrude(.init(distance: 7, mode: .cut)),
                                   inputs: [.profile(underside.id), .target(blank.version)], to: history)
        let stock = try bodyFor(pocket.id, in: history), entry = try await stock.topFace(at: 16, geometry: service)
        let stop = try await makeObliquePatternStop(intercept: 15.8, in: history, using: service)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 16)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 16, rowSpacing: 0)
        let parameters = try HoleParameters(frame: frame, center: Point2(10, 20), diameter: 8, depth: .toFace,
                                            entrance: .counterbore(diameter: 12, depth: 2), pattern: .rectangular(grid))
        let hole = try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, entry.key),
                                                             .face(stop.body.version, stop.key)], to: history)
        let drilled = try bodyFor(hole.id, in: history)
        let endPlane = try XCTUnwrap(history.current.holeEndPlanes[hole.id])
        let mouths = [SIMD3(10.0, 20, 16), SIMD3(26.0, 20, 16)], factor = 2.0, pivot = SIMD3(2.0, 4, 2)
        let scale = try await add(.bodyScale(try .init(factor: factor, pivot: .custom(pivot))),
                                  inputs: [.target(drilled.version)], to: history)
        let scaled = try bodyFor(scale.id, in: history)
        XCTAssertEqual(history.current.resolvedBodyScalePivots[scale.id], pivot)
        XCTAssertEqual(scaled.scene.properties.volume, drilled.scene.properties.volume * 8, accuracy: 1e-6)

        let scaleStep = GeometryService.HoleFaceTransition(solid: scaled.scene.solid, operation: .scale(factor: factor, pivot: pivot))
        func intact(after joins: [Solid] = []) async throws -> Bool {
            try await service.holeFacesRemainUnchanged(stock: stock.scene.solid, drilled: drilled.scene.solid, centers: mouths,
                                                       outward: SIMD3(0, 0, 1), hole: parameters, endPlane: endPlane,
                                                       transitions: [scaleStep] + joins.map { .init(solid: $0, operation: .join) })
        }
        let intactAfterScale = try await intact()
        XCTAssertTrue(intactAfterScale)

        func join(_ body: Solid, from lower: SIMD3<Double>, to upper: SIMD3<Double>) async throws -> Solid {
            let size = factor * (upper - lower)
            let block = try await service.box(width: size.x, depth: size.y, height: size.z)
            let place = try await service.transform(block, by: .init(translation: pivot + factor * (lower - pivot)))
            return try await service.cut(body, with: [place], joining: true)
        }
        // This rib projects across the first mouth when seen from above, but stays below the sloped floor.
        let ribbed = try await join(scaled.scene.solid, from: SIMD3(3, 18, 2), to: SIMD3(12, 22, 4))
        let ribbedVolume = try await service.properties(of: ribbed).volume
        XCTAssertEqual(ribbedVolume - scaled.scene.properties.volume, 6 * 4 * 2 * 8, accuracy: 1e-6)
        let intactAfterRib = try await intact(after: [ribbed])
        XCTAssertTrue(intactAfterRib)

        let support = try await join(ribbed, from: SIMD3(2, 18, 15), to: SIMD3(3, 22, 22))
        let roof = try await join(support, from: SIMD3(2, 18, 21), to: SIMD3(12, 22, 22))
        let roofJoins = [ribbed, support, roof], intactBelowRoof = try await intact(after: roofJoins)
        XCTAssertTrue(intactBelowRoof)

        // The pin ends flush at the scaled entry. It touches none of the protected faces.
        let covered = try await join(roof, from: SIMD3(9.5, 19.5, 16), to: SIMD3(10.5, 20.5, 21.5))
        let intactAtPort = try await intact(after: roofJoins + [covered])
        XCTAssertFalse(intactAtPort)
    }
}
