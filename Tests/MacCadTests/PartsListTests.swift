import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class PartsListTests: XCTestCase {
    @MainActor func testOccurrenceDensitiesIncludeHiddenMembersWithoutSplittingDesigns() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 10)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(link.id, in: history)
        let (_, extrusion) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(60, 0), thickness: 5)
        let other = try bodyFor(extrusion.id, in: history)
        _ = try history.setBodyVisibility(false, for: [copy.id])
        let legacy = PartsList.build(from: history.current)
        XCTAssertFalse(legacy.hasDensities)
        XCTAssertEqual(legacy.missingDensityCount, 3)
        XCTAssertNil(legacy.totalMassKg)
        _ = try history.setBodyDensity(1000, for: [stock.id])
        _ = try history.setBodyDensity(2700, for: [other.id])
        let partial = PartsList.build(from: history.current)
        XCTAssertTrue(partial.isComplete)
        XCTAssertTrue(partial.hasDensities)
        XCTAssertEqual(partial.missingDensityCount, 1)
        XCTAssertNil(partial.totalMassKg)
        let item = try XCTUnwrap(partial.rows.first)
        XCTAssertEqual(item.memberIDs, [stock.id, copy.id])
        XCTAssertEqual(item.hiddenQuantity, 1)
        XCTAssertEqual(item.missingDensityCount, 1)
        XCTAssertFalse(item.hasMixedDensities)
        XCTAssertNil(item.densityKgM3)
        XCTAssertNil(item.unitMassKg)
        XCTAssertNil(item.totalMassKg)
        XCTAssertEqual(try XCTUnwrap(partial.rows.last?.totalMassKg), 0.0027, accuracy: 1e-12)

        _ = try history.setBodyDensity(4000, for: [copy.id])
        let mixed = PartsList.build(from: history.current)
        XCTAssertEqual(mixed.rows.map(\.design), legacy.rows.map(\.design))
        XCTAssertEqual(mixed.missingDensityCount, 0)
        XCTAssertEqual(try XCTUnwrap(mixed.totalMassKg), 0.0077, accuracy: 1e-12)
        let group = try XCTUnwrap(mixed.rows.first)
        XCTAssertTrue(group.hasMixedDensities)
        XCTAssertNil(group.densityKgM3)
        XCTAssertNil(group.unitMassKg)
        XCTAssertEqual(try XCTUnwrap(group.totalMassKg), 0.005, accuracy: 1e-12)
        _ = try history.setBodyDensity(1000, for: [copy.id])
        let uniform = PartsList.build(from: history.current)
        let shared = try XCTUnwrap(uniform.rows.first)
        XCTAssertFalse(shared.hasMixedDensities)
        XCTAssertEqual(shared.densityKgM3, 1000)
        XCTAssertEqual(try XCTUnwrap(shared.unitMassKg), 0.001, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(shared.totalMassKg), 0.002, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(uniform.totalMassKg), 0.0047, accuracy: 1e-12)
    }

    @MainActor func testPartsListNeverPublishesAnOverflowedOrUnderflowedMass() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(800, 800), thickness: 800)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(1000, 0, 0))), inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(link.id, in: history)
        _ = try history.setBodyDensity(.greatestFiniteMagnitude, for: [stock.id, copy.id])
        let overflow = PartsList.build(from: history.current)
        let row = try XCTUnwrap(overflow.rows.first)
        XCTAssertTrue(try XCTUnwrap(row.unitMassKg).isFinite)
        XCTAssertNil(row.totalMassKg)
        XCTAssertNil(overflow.totalMassKg)
        XCTAssertEqual(overflow.missingDensityCount, 0)
        let (_, extrusion) = try await makeStock(in: history, origin: Point2(2000, 0), thickness: 5)
        let other = try bodyFor(extrusion.id, in: history)
        _ = try history.setBodyDensity(.leastNonzeroMagnitude, for: [other.id])
        let underflow = try XCTUnwrap(PartsList.build(from: history.current).rows.last)
        XCTAssertEqual(underflow.memberIDs, [other.id])
        XCTAssertNil(underflow.unitMassKg)
        XCTAssertNil(underflow.totalMassKg)
    }

    @MainActor func testLinkedDesignQuantitySurvivesMoveAssemblyAndParameterEdit() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        try await setParameters([try thickness(3)], in: history)
        let sketch = try await add(Feature.rectSketch(.zero, Point2(12, 8)), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 3, expressions: [
            .init(field: .amount, formula: .init("stock_thickness", unit: .mm))
        ]), to: history)
        let stock = try bodyFor(extrusion.id, in: history)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(40, 0, 0))), inputs: [.target(stock.version)], to: history)
        let first = try bodyFor(link.id, in: history)
        let laterLink = try await add(.bodyInstance(.init(translation: SIMD3(80, 0, 0))), inputs: [.target(stock.version)], to: history)
        let second = try bodyFor(laterLink.id, in: history)
        _ = try await add(.transform(.init(rotation: SIMD3(0, 0, .pi / 3), translation: SIMD3(0, 25, 7))),
                          inputs: [.target(first.version)], to: history)
        _ = try history.setBodyVisibility(false, for: [second.id])
        try await edit(history) { $0.manifest.displayLengthUnit = .inch }

        let parentFace = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let childFace = try await second.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let parent = try AssemblyJoint.Anchor(bodyID: stock.id, faceKey: parentFace)
        let child = try AssemblyJoint.Anchor(bodyID: second.id, faceKey: childFace)
        let joint = try AssemblyJoint(name: "Lift", kind: .slider, parent: parent, child: child, position: 10, maximum: 10)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        XCTAssertNotNil(history.current.assembly.placements[second.id])

        let frozen = history.current
        let list = PartsList.build(from: frozen)
        let item = try XCTUnwrap(list.rows.first)
        XCTAssertTrue(list.isComplete, list.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(list.documentID, frozen.package.manifest.documentId)
        XCTAssertEqual(list.revision, frozen.package.manifest.revision)
        XCTAssertEqual(list.evaluationID, frozen.evaluationID)
        XCTAssertEqual(list.rows.count, 1)
        XCTAssertEqual(item.design, stock.version)
        XCTAssertEqual(item.memberIDs, [stock.id, first.id, second.id])
        XCTAssertEqual(item.quantity, 3)
        XCTAssertEqual(item.hiddenQuantity, 1)
        XCTAssertEqual(item.unitVolumeMM3, 288, accuracy: 1e-7)
        XCTAssertEqual(item.solidCount, 1)
        XCTAssertEqual(list.totalQuantity, 3)
        XCTAssertEqual(list.hiddenQuantity, 1)
        XCTAssertEqual(list.totalVolumeMM3, 864, accuracy: 1e-7)
        XCTAssertEqual(history.current.package.manifest, frozen.package.manifest)

        try await setParameters([try thickness(4)], in: history, checkDownstream: true)
        let updated = PartsList.build(from: history.current)
        XCTAssertTrue(updated.isComplete, updated.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(updated.rows.first?.id, item.id)
        XCTAssertEqual(updated.rows.first?.memberIDs, item.memberIDs)
        XCTAssertEqual(try XCTUnwrap(updated.rows.first).unitVolumeMM3, 384, accuracy: 1e-7)
        XCTAssertGreaterThan(updated.revision, list.revision)

        try history.commit(await history.prepareIndependentInstance(link.id))
        let detached = PartsList.build(from: history.current)
        XCTAssertTrue(detached.isComplete, detached.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(detached.rows.map(\.quantity), [2, 1])
        XCTAssertEqual(detached.rows.map(\.memberIDs), [[stock.id, second.id], [first.id]])
        XCTAssertEqual(detached.rows[1].design.bodyId, first.id)
        XCTAssertEqual(detached.totalVolumeMM3, 1152, accuracy: 1e-7)
    }

    @MainActor func testOlderSourceVersionAndMachinedCopiesRemainSeparateDesigns() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 4, geometry: service)
        let firstLink = try await add(.bodyInstance(.init(translation: SIMD3(40, 0, 0))), inputs: [.target(stock.version)], to: history)
        let first = try bodyFor(firstLink.id, in: history)
        let secondLink = try await add(.bodyInstance(.init(translation: SIMD3(80, 0, 0))), inputs: [.target(stock.version)], to: history)
        let second = try bodyFor(secondLink.id, in: history)
        let sourceCut = try await drill(stock, at: SIMD3(6, 4, 4), in: history, using: service)
        let otherCut = try await drill(second, at: SIMD3(86, 4, 4), in: history, using: service)
        let identical = try await makeStock(in: history, size: Point2(12, 8), origin: Point2(-30, 0), thickness: 4)
        let unrelated = try bodyFor(identical.1.id, in: history)
        try await edit(history) { package in
            for index in package.manifest.bodies.indices { package.manifest.bodies[index].name = "Plate" }
        }

        let list = PartsList.build(from: history.current)
        XCTAssertTrue(list.isComplete, list.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(list.rows.map(\.design), [sourceCut.version, stock.version, otherCut.version, unrelated.version])
        XCTAssertEqual(list.rows.map(\.memberIDs), [[stock.id], [first.id], [second.id], [unrelated.id]])
        XCTAssertEqual(list.rows.map(\.name), ["Plate", "Plate", "Plate", "Plate"])
        XCTAssertEqual(list.rows.map(\.quantity), [1, 1, 1, 1])
        XCTAssertEqual(list.rows[0].unitVolumeMM3, 384 - 4 * .pi, accuracy: 1e-6)
        XCTAssertEqual(list.rows[1].unitVolumeMM3, 384, accuracy: 1e-6)
        XCTAssertEqual(list.rows[2].unitVolumeMM3, list.rows[0].unitVolumeMM3, accuracy: 1e-6)
    }

    @MainActor func testMirrorAndScaleRemainDistinctFromTheirSource() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 3, geometry: service)
        let mirror = try await add(.bodyMirror(.init(offset: 25)), inputs: [.target(stock.version), .datum(.yz)], to: history)
        let reflected = try bodyFor(mirror.id, in: history)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(80, 0, 0))), inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(link.id, in: history)
        let scale = try await add(.bodyScale(.init(factor: 2)), inputs: [.target(copy.version)], to: history)
        let enlarged = try bodyFor(scale.id, in: history)
        let list = PartsList.build(from: history.current)
        XCTAssertTrue(list.isComplete, list.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(list.rows.map(\.design), [stock.version, reflected.version, enlarged.version])
        XCTAssertEqual(list.rows.map(\.quantity), [1, 1, 1])
        XCTAssertEqual(list.rows[2].unitVolumeMM3, 8 * list.rows[0].unitVolumeMM3, accuracy: 1e-7)
    }

    @MainActor func testUnresolvedRebuildIsIncompleteButSuppressedHoleLeavesCurrentListReady() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 3, geometry: service)
        _ = try history.setBodyDensity(2700, for: [stock.id])
        let missing = "shape/" + String(repeating: "0", count: 64)
        let hole = try HoleParameters(frame: SketchFrame(.xy), center: Point2(6, 4), diameter: 2, depth: .throughAll)
        var feature = Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, missing)])
        var package = history.current.package
        package.manifest.features.append(feature)
        let partial = try await history.prepareOpen(package)
        XCTAssertNotNil(partial.states[feature.id]?.message)
        let incomplete = PartsList.build(from: partial)
        XCTAssertFalse(incomplete.isComplete)
        XCTAssertNil(incomplete.totalMassKg)
        XCTAssertEqual(incomplete.missingDensityCount, 0)
        XCTAssertEqual(incomplete.rows.map(\.memberIDs), [[stock.id]])

        feature.enabled = false
        package.manifest.features[package.manifest.features.count - 1] = feature
        let suppressed = try await history.prepareOpen(package)
        let ready = PartsList.build(from: suppressed)
        XCTAssertTrue(ready.isComplete, ready.incompleteReasons.joined(separator: "\n"))
        XCTAssertEqual(ready.rows, incomplete.rows)
        XCTAssertEqual(ready.totalQuantity, 1)
        XCTAssertEqual(try XCTUnwrap(ready.totalMassKg), 0.0007776, accuracy: 1e-12)
    }

    private func thickness(_ mm: Double) throws -> DocumentParameter {
        try .init(name: "stock_thickness", kind: .length, formula: .init("\(mm) mm", unit: .mm))
    }

    @MainActor private func drill(_ stock: EvaluatedBody, at point: SIMD3<Double>, in history: PartHistory,
                                 using geometry: GeometryService) async throws -> EvaluatedBody {
        let top = try await stock.topFace(at: point.z, geometry: geometry)
        let delta = point - top.frame.origin
        let center = Point2(simd_dot(delta, top.frame.xDirection), simd_dot(delta, top.frame.yDirection))
        let hole = try HoleParameters(frame: top.frame, center: center, diameter: 2, depth: .throughAll)
        let cut = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        return try bodyFor(cut.id, in: history)
    }
}
