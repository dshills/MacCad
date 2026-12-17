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

final class LoftAndSweepTests: XCTestCase {
    @MainActor func testLoftJoinRebuildsNamedTransitionAndKeepsTargetAndCap() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        func height(_ value: Double) throws -> [DocumentParameter] {
            [.init(name: "transition_height", kind: .length, formula: try .init("\(value) mm", unit: .mm))]
        }
        try await setParameters(height(14), in: history)
        let lower = try await add(Feature.rectSketch(Point2(10, 8), Point2(22, 18), offset: 6), to: history)
        var end = try Feature.rectSketch(Point2(12, 10), Point2(20, 16), offset: 14)
        end.expressions = [.init(field: .planeOffset, formula: try .init("transition_height", unit: .mm))]
        let upper = try await add(end, to: history)
        let join = try await add(.loftOnBody(.init(mode: .join)),
                                 inputs: [.target(stock.version), .profile(lower.id), .profile(upper.id)], to: history)
        let joined = try firstBody(in: history)
        let top = try await joined.planarFace(normal: SIMD3(0, 0, 1), offset: 14, geometry: geometry)
        let capFrame = try await geometry.frame(of: top, on: joined.scene.solid)
        let cap = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                                inputs: [.face(joined.version, top)], to: history)

        func check(_ part: PartEvaluation, height: Double) async throws {
            assertValid(part, join.id, cap.id)
            XCTAssertEqual(part.active, [stock.id: joined.version])
            XCTAssertEqual(part.package.manifest.features.first { $0.id == join.id }?.inputs, join.inputs)
            let body = try XCTUnwrap(part.versions[joined.version])
            let startFraction = 2 / (height - 6)
            func area(_ fraction: Double) -> Double { (12 - 4 * fraction) * (10 - 4 * fraction) }
            let added = (height - 8) * (area(startFraction) + 4 * area((startFraction + 1) / 2) + area(1)) / 6
            XCTAssertEqual(body.scene.properties.volume, 40 * 30 * 8 + added, accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.maximum.z, height, accuracy: 1e-8)
            let plane = try await geometry.plane(ofFace: top, on: body.scene.solid)
            XCTAssertEqual(plane.origin.z, height, accuracy: 1e-8)
            XCTAssertEqual(try XCTUnwrap(part.sketches[cap.id]).frame.origin.z, height, accuracy: 1e-8)
        }
        try await check(history.current, height: 14)
        try await setParameters(height(18), in: history, checkDownstream: true)
        try await check(history.current, height: 18)
        history.undo()
        try await check(history.current, height: 14)
        history.redo()
        try await check(try await roundTrip(history, named: "Loft Join.maccad"), height: 18)
    }

    @MainActor func testHollowLoftCutUsesNamedWallAndKeepsTargetIdentity() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        func thickness(_ value: Double) throws -> [DocumentParameter] {
            [.init(name: "transition_wall", kind: .length, formula: try .init("\(value) mm", unit: .mm))]
        }
        try await setParameters(thickness(2), in: history)
        let lower = try await add(Feature.rectSketch(Point2(10, 8), Point2(24, 22), offset: 6), to: history)
        let upper = try await add(Feature.rectSketch(Point2(12, 10), Point2(22, 20), offset: 12), to: history)
        let formula = try ParameterFormula("transition_wall", unit: .mm)
        let cut = try await add(.loftOnBody(.init(mode: .cut, wallThickness: 2)),
                                inputs: [.target(stock.version), .profile(lower.id), .profile(upper.id)],
                                expressions: [.init(field: .amount, formula: formula)], to: history)
        let version = BodyVersion(stock.id, cut.id)

        func check(_ part: PartEvaluation, wall: Double) throws {
            assertValid(part, cut.id)
            XCTAssertEqual(part.active, [stock.id: version])
            let body = try XCTUnwrap(part.versions[version])
            let parameters = part.package.manifest.features.first { $0.id == cut.id }?.parameters
            XCTAssertEqual(parameters, .loftOnBody(try .init(mode: .cut, wallThickness: wall)))
            XCTAssertEqual(part.package.manifest.features.first { $0.id == cut.id }?.expressions,
                           try capturedTestExpressions([.init(field: .amount, formula: formula)], in: part.package.manifest))
            // The square annulus has area 4w(s − w). The outer side s varies linearly,
            // with mean 40/3 over the two millimeters intersecting the stock.
            let removed = 2 * 4 * wall * (40.0 / 3 - wall)
            XCTAssertEqual(body.scene.properties.volume, 40 * 30 * 8 - removed, accuracy: 1e-7)
            assertDistance(body.scene.properties.maximum, SIMD3(40, 30, 8), accuracy: 1e-8)
        }
        try check(history.current, wall: 2)
        try await setParameters(thickness(3), in: history, checkDownstream: true)
        try check(history.current, wall: 3)
        history.undo()
        try check(history.current, wall: 2)
        history.redo()
        try check(try await roundTrip(history, named: "Loft Cut.maccad"), wall: 3)
    }

    @MainActor func testTargetedLoftRejectsBuriedAndDetachedJoinsAndCutsThatSplit() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let cases: [(ExtrudeParameters.Mode, Double, Double, GeometryFailure.Kind)] = [
            (.join, 2, 4, .noMaterialEffect), (.join, 10, 14, .noMaterialEffect), (.cut, -2, 10, .multipleResults)
        ]
        for (mode, low, high, expectedFailure) in cases {
            let minimum = mode == .cut ? Point2(15, -2) : Point2(10, 8)
            let maximum = mode == .cut ? Point2(25, 32) : Point2(24, 22)
            let lower = try await add(Feature.rectSketch(minimum, maximum, offset: low), to: history)
            let upper = try await add(Feature.rectSketch(minimum, maximum, offset: high), to: history)
            let original = history.current.package.manifest
            do {
                _ = try await add(.loftOnBody(.init(mode: mode)),
                                  inputs: [.target(stock.version), .profile(lower.id), .profile(upper.id)], to: history)
                XCTFail("Expected the targeted loft to reject this result.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, expectedFailure, failure.message)
                XCTAssertFalse(failure.message.localizedCaseInsensitiveContains("sweep"))
            }
            XCTAssertEqual(history.current.package.manifest, original)
            XCTAssertEqual(history.current.active, [stock.id: stock.version])
        }
    }

    @MainActor func testRectangularLoftReplaysEditedProfileAndCapSketchThroughUndoAndReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let base = try Feature.rectSketch(.zero, Point2(20, 10), name: "Inlet")
        let end = try Feature.rectSketch(Point2(12, 8), Point2(22, 14), offset: 10, name: "Outlet")
        let loft = Feature(.loft, inputs: [.profile(base.id), .profile(end.id)])
        try await append([base, end, loft], to: history)
        let original = try firstBody(in: history), down = SIMD3<Double>(0, 0, -1), up = SIMD3<Double>(0, 0, 1)
        let bottom = try await original.planarFace(normal: down, offset: 0, geometry: geometry)
        let top = try await original.planarFace(normal: up, offset: 10, geometry: geometry)
        XCTAssertNotEqual(bottom, top)
        let capFrame = try await geometry.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, top)], to: history)
        func check(_ part: PartEvaluation, maximum: SIMD3<Double>, volume: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let body = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(simd_length(body.scene.properties.minimum), 0, accuracy: 1e-7)
            assertDistance(body.scene.properties.maximum, maximum, accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, maximum.z, accuracy: 1e-8)
            let inlet = try await geometry.plane(ofFace: bottom, on: body.scene.solid)
            let outlet = try await geometry.plane(ofFace: top, on: body.scene.solid)
            assertDistance(inlet.normal, down, accuracy: 1e-8)
            assertDistance(outlet.normal, up, accuracy: 1e-8)
            XCTAssertEqual(outlet.origin.z, maximum.z, accuracy: 1e-8)
        }
        let originalBounds = SIMD3<Double>(22, 14, 10)
        // The area is quadratic in height, so Simpson's rule is exact.
        let originalVolume = 3700.0 / 3
        try await check(history.current, maximum: originalBounds, volume: originalVolume)
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == end.id })
        edit.manifest.features[index].parameters = .sketch(.init(
            frame: frame, draft: try SketchDraft.rectangle(Point2(11, 7), Point2(23, 13)), planeOffset: 15
        ))
        let rebuilt = try await history.prepare(edit, editing: end.id)
        XCTAssertTrue(rebuilt.downstreamProblems.isEmpty, rebuilt.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(rebuilt)
        let newBounds = SIMD3<Double>(23, 13, 15), newVolume = 1960.0
        try await check(history.current, maximum: newBounds, volume: newVolume)
        history.undo()
        try await check(history.current, maximum: originalBounds, volume: originalVolume)
        history.redo()
        try await check(history.current, maximum: newBounds, volume: newVolume)
        var reverse = history.current.package
        let loftIndex = try XCTUnwrap(reverse.manifest.features.firstIndex { $0.id == loft.id })
        let reversedInputs: [FeatureInput] = [.profile(end.id), .profile(base.id)]
        reverse.manifest.features[loftIndex].inputs = reversedInputs
        let reordered = try await history.prepare(reverse, editing: loft.id)
        XCTAssertTrue(reordered.downstreamProblems.isEmpty, reordered.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(reordered)
        try await check(history.current, maximum: newBounds, volume: newVolume)
        let reopened = try await roundTrip(history, named: "Rectangular Loft.maccad")
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == loft.id }?.inputs, reversedInputs)
        try await check(reopened, maximum: newBounds, volume: newVolume)
    }

    @MainActor func testAlignedRectangularLoftReplaysMultipleOffsetSectionsAndKeepsItsCaps() async throws {
        let service = geometry, history = makeHistory(geometry: service), up = SIMD3<Double>(0, 0, 1), angle = Double.pi / 7
        let initial: [(height: Double, width: Double, depth: Double, center: Point2)] = [(0, 30, 16, Point2(-3, 2)),
            (8, 22, 12, Point2(4, -1)),
            (18, 14, 20, Point2(8, 5)),
            (30, 12, 10, Point2(1, -6))
        ]
        let formula = try ParameterFormula("throat_height", unit: .mm)
        let sketches = initial.enumerated().map { index, station in
            let profile = alignedLoftRectangle(center: station.center, width: station.width, depth: station.depth,
                                                angle: angle, edgeIDs: (0..<4).map { _ in CADID() })
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: profile, planeOffset: station.height)),
                           inputs: [.datum(.xy)], name: "Transition Section \(index + 1)",
                           expressions: index == 1 ? [.init(field: .planeOffset, formula: formula)] : [])
        }
        let loft = Feature(.loft, inputs: sketches.map { .profile($0.id) })
        func throatHeight(_ value: Int) throws -> DocumentParameter {
            .init(name: "throat_height", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        try await self.edit(history, editing: loft.id) {
            $0.manifest.setParameters(try [throatHeight(8)])
            $0.manifest.features.append(contentsOf: sketches + [loft])
        }
        let original = try firstBody(in: history)
        let inlet = try await original.planarFace(normal: -up, offset: 0, geometry: service)
        let outlet = try await original.planarFace(normal: up, offset: 30, geometry: service)
        let outletFrame = try await service.frame(of: outlet, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: outletFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, outlet)], to: history)
        func expectedVolume(throat: Double) -> Double {
            // Integrate the product of the two linearly changing side lengths on each span.
            let heights = [0, throat, 18, 30]
            return heights.indices.dropFirst().reduce(0.0) { volume, index in
                let first = initial[index - 1], last = initial[index]
                let endAreas = first.width * first.depth + last.width * last.depth
                let crossProducts = first.width * last.depth + last.width * first.depth
                let height = heights[index] - heights[index - 1]
                return volume + height * (2 * endAreas + crossProducts) / 6
            }
        }
        func check(_ part: PartEvaluation, throat: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            XCTAssertEqual(try XCTUnwrap(part.sketches[sketches[1].id]).frame.origin.z, throat, accuracy: 1e-8)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, 30, accuracy: 1e-8)
            let body = try XCTUnwrap(part.versions[original.version]), shape = body.scene.solid, mesh = body.scene.mesh
            assertSolid(body.scene.properties, volume: expectedVolume(throat: throat), volumeAccuracy: 1e-6)
            XCTAssertEqual(mesh.planarFaceKeys.count, 14)
            XCTAssertEqual(Set(mesh.faceReferences.values), Set(original.scene.mesh.faceReferences.values))
            for (key, station, normal) in [(inlet, initial[0], -up), (outlet, initial[3], up)] {
                let plane = try await service.plane(ofFace: key, on: shape)
                assertDistance(plane.normal, normal, accuracy: 1e-8)
                XCTAssertEqual(plane.origin.z, station.height, accuracy: 1e-8)
                let (area, center) = try await service.measure(shape, key: key, kind: .area)
                XCTAssertEqual(area, station.width * station.depth, accuracy: 1e-7)
                assertDistance(center, SIMD3(station.center.x, station.center.y, station.height), accuracy: 1e-8)
            }
            // The three midpoint sections have interpolated dimensions of 26×14, 18×16, and 13×15.
            let midpoints = [(throat / 2, 364.0), ((throat + 18) / 2, 288.0), (24, 195.0)]
            for (height, area) in midpoints {
                let section = try await service.section(of: shape, origin: SIMD3(0, 0, height), normal: up)
                XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
            }
        }
        try await check(history.current, throat: 8)
        try await edit(history, editing: sketches[1].id, checkDownstream: true) { $0.manifest.setParameters(try [throatHeight(12)]) }
        try await check(history.current, throat: 12)
        history.undo()
        try await check(history.current, throat: 8)
        history.redo()
        try await editFeature(loft.id, in: history, checkDownstream: true) { $0.inputs.reverse() }
        try await check(history.current, throat: 12)
        let directory = try temporaryFolder()
        let native = directory.appendingPathComponent("Multi-section Rectangular Loft.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let saved = try await NativePackage.open(native)
        let reopened = try await PartEvaluator(geometry: service).evaluate(saved)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == loft.id }?.inputs, Array(loft.inputs.reversed()))
        try await check(reopened, throat: 12)
        let result = try XCTUnwrap(reopened.versions[original.version]).scene.solid
        let imported = try await roundTripSTEP(result, in: directory, named: "Multi-section Rectangular Loft.step", geometry: service)
        let importedProperties = try await service.properties(of: imported)
        assertSolid(importedProperties, volume: expectedVolume(throat: 12), volumeAccuracy: 1e-6)
    }

    func testEightRectangularLoftSectionsKeepDistinctWallsAndReportTheMisalignedSection() async throws {
        let service = geometry
        let sharedEdges = (0..<4).map { _ in CADID() }
        let sectionIDs = (0..<8).map { _ in CADID() }
        let featureID = CADID(), angle = Double.pi / 4
        let sections = sectionIDs.enumerated().map { index, id in
            let center = Point2(Double(index), Double(index % 2) * 2)
            let profile = alignedLoftRectangle(center: center, width: 16, depth: 8, angle: angle, edgeIDs: sharedEdges)
            return (id: id, draft: profile, frame: SketchFrame(.xy).offsetAlongNormal(by: Double(index * 3)))
        }
        let forward = try await service.loft(sections, id: featureID)
        let backward = try await service.loft(Array(sections.reversed()), id: featureID)
        let forwardMesh = try await service.mesh(for: forward)
        let backwardMesh = try await service.mesh(for: backward)
        XCTAssertEqual(forwardMesh.planarFaceKeys.count, 30)
        XCTAssertEqual(Set(forwardMesh.faceReferences.values).count, 30)
        XCTAssertEqual(Set(backwardMesh.faceReferences.values), Set(forwardMesh.faceReferences.values))
        for solid in [forward, backward] {
            let properties = try await service.properties(of: solid)
            assertSolid(properties, volume: 16 * 8 * 21, volumeAccuracy: 1e-6)
        }
        var misaligned = sections
        misaligned[4].draft = alignedLoftRectangle(center: Point2(4, 0), width: 16, depth: 8,
                                                   angle: angle + .pi / 13, edgeIDs: sharedEdges)
        try await expectGeometryFailure("Accepted a rectangle whose sides do not align with the other sections.") {
            _ = try await service.loft(misaligned, id: featureID)
        } verify: { failure in XCTAssertEqual(failure.fields, [.profile]); XCTAssertEqual(failure.inputIndex, 4) }
        var outOfOrder = sections
        outOfOrder.swapAt(2, 3)
        try await expectGeometryFailure("Accepted rectangular sections whose planes backtrack.") {
            _ = try await service.loft(outOfOrder, id: featureID)
        } verify: { failure in XCTAssertEqual(failure.fields, [.profile]); XCTAssertEqual(failure.inputIndex, 3) }
        // A 2 µm outline can appear axis-aligned within the join tolerance even when its
        // slightly rotated side directions make a millimeter-scale station fail in that basis.
        let shallowAngle = 0.001
        let tapered = [(0.002, 0.002), (16.0, 8.0), (16.0, 8.0)].enumerated().map { index, size in
            let profile = alignedLoftRectangle(center: .zero, width: size.0, depth: size.1, angle: shallowAngle, edgeIDs: sharedEdges)
            let frame = SketchFrame(.xy).offsetAlongNormal(by: Double(index * 3))
            return (id: sectionIDs[index], draft: profile, frame: frame)
        }
        let fineInlet = try await service.loft(tapered, id: featureID)
        let fineProperties = try await service.properties(of: fineInlet)
        XCTAssertEqual(fineProperties.solidCount, 1)
        let middleArea = 8.001 * 4.001, taperVolume = (0.002 * 0.002 + 4 * middleArea + 128) / 2
        XCTAssertEqual(fineProperties.volume, taperVolume + 384, accuracy: 1e-6)
    }

    private func alignedLoftRectangle(center: Point2, width: Double, depth: Double, angle: Double, edgeIDs: [CADID]) -> SketchDraft {
        let x = Point2(cos(angle), sin(angle)) * (width / 2), y = Point2(-sin(angle), cos(angle)) * (depth / 2)
        let corners = [center - x - y, center + x - y, center + x + y, center - x + y]
        return SketchDraft(entities: corners.indices.map { side in
            SketchEntity(.line(corners[side], corners[(side + 1) % corners.count]), id: edgeIDs[side])
        })
    }

    @MainActor func testRectangularGuideRailTapersCurvedWallsAndRetainsHollowSectionOnReversal() async throws {
        let history = makeHistory()
        let start = try Feature.rectSketch(Point2(-6, -4), Point2(6, 4), name: "Inlet")
        let end = try Feature.rectSketch(Point2(-4, -3), Point2(4, 3), offset: 30, name: "Outlet")
        let spline = SketchEntity(.spline(start: Point2(6, 0), control1: Point2(52.0 / 3, 5),
                                           control2: Point2(50.0 / 3, 25), end: Point2(4, 30)))
        let rail = Feature.sketch(SketchDraft(entities: [spline]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [start.id, end.id]
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append([start, end, rail, loft], to: history)
        let original = try firstBody(in: history)
        // Integrate (12 - 4t)(8 - 2t) against dz/dt = 15 + 90t(1 - t).
        assertSolid(original.scene.properties, volume: 2116, volumeAccuracy: 1e-4)
        let outer = Set(original.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Curved rectangular duct.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertEqual(duct.id, original.id)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        assertSolid(duct.scene.properties, volume: 900, volumeAccuracy: 1e-4)
        let surface = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(surface)
        XCTAssertEqual(cut.area, 30, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(cut.perimeter), 60, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.y, 0, accuracy: 1e-4)
    }

    @MainActor func testRectangularGuideUsesEveryStationForBothWallsOnReversal() async throws {
        let history = makeHistory()
        let start = try Feature.rectSketch(Point2(-6, -4), Point2(6, 4), name: "Inlet")
        let middle = try Feature.rectSketch(Point2(-5, -6), Point2(15, 6), offset: 15, name: "Bulge")
        let end = try Feature.rectSketch(Point2(-6, -4), Point2(6, 4), offset: 30, name: "Outlet")
        let rail = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10), control2: Point2(18, 20), end: Point2(6, 30)))
        ]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [start.id, middle.id, end.id]
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append([start, middle, end, rail, loft], to: history)
        let solid = try firstBody(in: history)
        // Each half integrates (12 + 8t)(8 + 4t) between consecutive stations.
        assertSolid(solid.scene.properties, volume: 4880, volumeAccuracy: 1e-4)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 2)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Three rectangular sections.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        assertSolid(duct.scene.properties, volume: 1440, volumeAccuracy: 1e-4)
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 7.5), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, 48, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 4.75, accuracy: 1e-4)
    }

    func testChainedLoftGuidesJoinAtRimsAndSplitAcrossIntermediateSections() async throws {
        let service = geometry
        func span(_ x: Double, _ control: Double, _ a: Double, _ b: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(x, a), control1: Point2(control, a + (b - a) / 3),
                                 control2: Point2(control, b - (b - a) / 3), end: Point2(x, b)))
        }
        // The upper cubic crosses a fourth rim halfway along its length.
        let sections = [0.0, 30, 45, 60].map { z in
            let plane = SketchFrame(origin: SIMD3(0, 0, z), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, z == 30 ? -1 : 1, 0))
            return (CADID(), SketchDraft.circleDraft(Point2(z == 45 ? -6 : 0, 0), radius: 6), plane)
        }
        let lo = span(6, 22, 0, 30), hi = span(6, -2, 60, 30)
        let other = span(-6, -6, 30, 0), top = span(-6, -14, 30, 60)
        for paired in [false, true] {
            let guide = SketchDraft(entities: paired ? [top, hi, lo, other] : [hi, lo])
            for ordered in [sections, Array(sections.reversed())] {
                let solid = try await service.loft(ordered, id: CADID(), wallThickness: 1, rail: (guide, SketchFrame(.xz)))
                let mid = try await service.section(of: solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
                let section = try XCTUnwrap(mid)
                XCTAssertEqual(section.centroid.x, paired ? 6 : 12, accuracy: 1e-5)
                XCTAssertEqual(section.area, (paired ? 23 : 11) * .pi, accuracy: 1e-4)
                let properties = try await service.properties(of: solid)
                // The paired radius on the first span grows by 24t(1-t), averaging 4 mm.
                XCTAssertEqual(properties.volume, (paired ? 900 : 660) * .pi, accuracy: 1e-4)
            }
        }
        for invalid in [[lo, span(6.1, -2, 30, 60)], [lo, hi, span(6, 10, 30, 60)],
                        [lo, hi, other], [span(6, 15, 0, 29), hi]] {
            let rail = (SketchDraft(entities: invalid), SketchFrame(.xz))
            try await expectGeometryFailure("Accepted a broken or branched loft guide.") {
                _ = try await service.loft(sections, id: CADID(), rail: rail)
            } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
        }
    }

    func testPairedRailsSplitAtUnevenStationsAndKeepOppositeCircularQuarters() async throws {
        let rails = SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 6), control2: Point2(18, 22), end: Point2(6, 30))),
            SketchEntity(.spline(start: Point2(-6, 30), control1: Point2(-6, 22), control2: Point2(-6, 6), end: Point2(-6, 0)))
        ])
        // At t = 1/3 and 2/3 the radii are 10 and the centers are x = 4.
        // At t = 1/2 the height is 14.25, the radius is 10.5 and x = 4.5.
        let stations = [0.0, 26.0/3, 20, 30]
        for shapes in ["cccc", "rccr", "sccs", "rrrr", "ssss", "pppp"] {
            var sections = [(CADID, SketchDraft, SketchFrame)]()
            for (i, shape) in shapes.enumerated() {
                let r = i == 0 || i == 3 ? 6.0 : 10.0
                let center = Point2(r - 6, 0)
                var draft = SketchDraft()
                switch shape {
                case "r": draft = try .rectangle(Point2(-6, -4), Point2(2*r - 6, 4))
                case "s": try draft.positionedRoundedRectangle(lowerLeft: Point2(-6, -4), width: 2*r, height: 8, radius: 2)
                case "p": try draft.positionedRegularPolygon(center: center, radius: r / cos(.pi / 8), sides: 8, orientation: .flatBottom)
                default: draft = .circleDraft(center, radius: r)
                }
                sections.append((CADID(), draft, SketchFrame(.xy).offsetAlongNormal(by: stations[i])))
            }
            let rail = (rails, SketchFrame(.xz))
            let forward = try await geometry.loft(sections, id: CADID(), wallThickness: 1, rail: rail)
            let reversed = try await geometry.loft(Array(sections.reversed()), id: CADID(), wallThickness: 1, rail: rail)
            let a = try await geometry.properties(of: forward), b = try await geometry.properties(of: reversed)
            XCTAssertEqual(a.volume, b.volume, accuracy: 1e-4, shapes)
            let atMiddle = try await geometry.section(of: reversed, origin: SIMD3(0, 0, 14.25), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(atMiddle)
            let area: Double = switch shapes {
            case "rrrr": 54
            case "ssss": 54 - 3 * (4 - .pi)
            case "pppp": 20 * 8 * tan(.pi / 8)
            default: 20 * .pi
            }
            XCTAssertEqual(cut.area, area, accuracy: 1e-4, shapes)
            XCTAssertEqual(cut.centroid.x, 4.5, accuracy: 1e-5, shapes)
        }
    }

    func testPairedGuidesControlEitherRectangleSpanWithASeparateLinearTaper() async throws {
        let service = geometry
        let right = SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10), control2: Point2(18, 20), end: Point2(6, 30)))
        let left = SketchEntity(.spline(start: Point2(-6, 30), control1: Point2(-6, 20), control2: Point2(-6, 10), end: Point2(-6, 0)))
        for width in [true, false] {
            let size = width ? Point2(6, 4) : Point2(4, 6)
            let inlet = try SketchDraft.rectangle(-size, size)
            let outlet = try SketchDraft.rectangle(Point2(-6, -6), Point2(6, 6))
            var sections = [(CADID(), inlet, SketchFrame(.xy)), (CADID(), outlet, SketchFrame(.xy).offsetAlongNormal(by: 30))]
            let rail = (SketchDraft(entities: width ? [right, left] : [left, right]), SketchFrame(width ? .xz : .yz))
            let stock = try await service.loft(sections, id: CADID(), rail: rail)
            let solid = try await service.properties(of: stock)
            // The controlled span is symmetric about mid-height and averages 18 mm.
            assertSolid(solid, volume: 18 * 10 * 30, volumeAccuracy: 1e-4)
            sections.reverse()
            let duct = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: rail)
            let properties = try await service.properties(of: duct)
            assertSolid(properties, volume: 52 * 30, volumeAccuracy: 1e-4)
            let section = try await service.section(of: duct, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(section)
            XCTAssertEqual(cut.area, 58, accuracy: 1e-5)
            XCTAssertEqual(cut.centroid.x, width ? 4.5 : 0, accuracy: 1e-5)
            XCTAssertEqual(cut.centroid.y, width ? 0 : 4.5, accuracy: 1e-5)
        }
    }

    func testPairedGuidesBetweenRoundedRectangleAndCircleKeepTerminalTangencies() async throws {
        let service = geometry
        var inlet = SketchDraft()
        try inlet.positionedRoundedRectangle(lowerLeft: Point2(-6, -4), width: 12, height: 8, radius: 2)
        let outlet = SketchDraft.circleDraft(radius: 6)
        let sections = [(CADID(), inlet, SketchFrame(.xy)), (CADID(), outlet, SketchFrame(.xy).offsetAlongNormal(by: 30))]
        func guide(_ x: Double, _ u: Double, _ v: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(x, 0), control1: Point2(u, 10), control2: Point2(v, 20), end: Point2(x, 30)))
        }
        let rails = SketchDraft(entities: [guide(6, 18, 18), guide(-6, -6, -6)])
        let plane = SketchFrame(.xz)
        for order in [sections, Array(sections.reversed())] {
            let duct = try await service.loft(order, id: CADID(), wallThickness: 1, rail: (rails, plane))
            let result = try await service.properties(of: duct)
            XCTAssertEqual(result.minimum.z, 0)
            XCTAssertEqual(result.maximum.z, 30)
            for z in [30.0, 29.9] {
                let tool = try await service.extrude(.circleDraft(radius: 7), frame: SketchFrame(.xy), start: z, distance: 4)
                let stop = try XCTUnwrap(tool.first?.solid)
                let overlap = try await service.overlapVolume(between: duct, and: stop)
                if z == 30 { XCTAssertEqual(overlap, 0) }
                else { XCTAssertGreaterThan(overlap, 3) }
            }
            // Average width 18, depth 10, corner radius 4.
            assertSolid(result, volume: 30 * (52 - 7 * (4 - Double.pi)), volumeAccuracy: 1e-4)
            let cut = try await service.section(of: duct, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let slice = try XCTUnwrap(cut)
            XCTAssertEqual(slice.area, 58 - 7 * (4 - Double.pi), accuracy: 1e-4)
            XCTAssertEqual(slice.centroid.x, 4.5, accuracy: 1e-5)
            XCTAssertEqual(slice.centroid.y, 0, accuracy: 1e-5)
        }
        // Wide at mid-height, but the straight portion goes negative just before the circle.
        let crossing = SketchDraft(entities: [guide(6, 12, 4), guide(-6, -12, -4)])
        try await expectGeometryFailure("Allowed two rounded corners to cross before the circular rim.") {
            _ = try await service.loft(sections, id: CADID(), rail: (crossing, plane))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    func testPairedRoundedDuctFollowsSpanAndTaperingCornerRadius() async throws {
        let service = geometry
        func section(_ w: Double, _ d: Double, _ r: Double) throws -> SketchDraft {
            var draft = SketchDraft()
            try draft.positionedRoundedRectangle(lowerLeft: Point2(-w / 2, -d / 2), width: w, height: d, radius: r)
            return draft
        }
        func spline(_ x: Double, _ u: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(x, 0), control1: Point2(u, 10), control2: Point2(u, 20), end: Point2(x, 30)))
        }
        for width in [true, false] {
            let inlet = try section(width ? 12 : 8, width ? 8 : 12, 2)
            let outlet = try section(12, 12, 3)
            let plane = SketchFrame(width ? .xz : .yz)
            let stations = [(CADID(), inlet, SketchFrame(.xy)), (CADID(), outlet, SketchFrame(.xy).offsetAlongNormal(by: 30))]
            let rails = (SketchDraft(entities: [spline(6, 18), spline(-6, -6)]), plane)
            let stock = try await service.loft(stations, id: CADID(), rail: rails)
            let solid = try await service.properties(of: stock)
            // Mean width 18, mean perpendicular dimension 10 and mean squared radius 19/3.
            assertSolid(solid, volume: 5400 - (4 - Double.pi) * 190, volumeAccuracy: 1e-4)
            let duct = try await service.loft(Array(stations.reversed()), id: CADID(), wallThickness: 1, rail: rails)
            let result = try await service.properties(of: duct)
            assertSolid(result, volume: 30 * (52 - 4 * (4 - Double.pi)), volumeAccuracy: 1e-4)
            let slice = try await service.section(of: duct, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(slice)
            XCTAssertEqual(cut.area, 58 - 4 * (4 - Double.pi), accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.x, width ? 4.5 : 0, accuracy: 1e-5)
            XCTAssertEqual(cut.centroid.y, width ? 0 : 4.5, accuracy: 1e-5)
            // The corners fit at both ends and at t = 0.5, but cross just past the midpoint.
            let pinch = SketchDraft(entities: [spline(6, 1.35), spline(-6, -1.35)])
            try await expectGeometryFailure("Accepted overlapping rounded corners.") {
                _ = try await service.loft(stations, id: CADID(), rail: (pinch, plane))
            } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
        }
    }

    func testRectangularGuideRailRejectsInteriorAndOppositeSideEndpoints() async throws {
        let rectangle = try SketchDraft.rectangle(Point2(-6, -4), Point2(6, 4))
        let sections = [(CADID(), rectangle, SketchFrame(.xy)),
                        (CADID(), rectangle, SketchFrame(.xy).offsetAlongNormal(by: 30))]
        let service = geometry
        for (start, end) in [(3.0, 3.0), (6.0, -6.0)] {
            let rail = SketchDraft(entities: [SketchEntity(.spline(start: Point2(start, 0), control1: Point2(12, 10),
                                                                   control2: Point2(12, 20), end: Point2(end, 30)))])
            try await expectGeometryFailure("Accepted a detached or twisted rectangle rail.") {
                _ = try await service.loft(sections, id: CADID(), rail: (rail, SketchFrame(.xz)))
            } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
        }
    }

    @MainActor func testOneGuidePassesAnIntermediateCircularRimAtNonlinearHeight() async throws {
        let history = makeHistory()
        let start = Feature.sketch(.circleDraft(radius: 6))
        // At t = 1/2 this spline passes (15, 13.5), not (15, 15).
        let middle = Feature.sketch(.circleDraft(Point2(5, 0), radius: 10), offset: 13.5)
        let end = Feature.sketch(.circleDraft(radius: 6), offset: 30)
        let guide = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 30), control1: Point2(18, 20), control2: Point2(18, 6), end: Point2(6, 0)))
        ]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [start.id, middle.id, end.id]
        command.loftGuide = guide.id
        let loft = try command.feature(unit: .mm)
        try await append([start, middle, end, guide, loft], to: history)
        let solid = try firstBody(in: history)
        // Integrate πr² dz with piecewise linear r(t) = 6 + 8 min(t, 1-t).
        assertSolid(solid.scene.properties, volume: .pi * 2007.2, volumeAccuracy: 1e-4)
        XCTAssertEqual(solid.scene.properties.maximum.x, 15, accuracy: 1e-4)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 2)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Three rims.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        assertSolid(duct.scene.properties, volume: .pi * 456, volumeAccuracy: 1e-4)
    }

    func testEightGuidedCirclesRequireEveryRimToMeetTheRail() async throws {
        let service = geometry
        var sections: [(CADID, SketchDraft, SketchFrame)] = []
        for i in 0..<8 {
            let x = Double(3 * i * (7 - i))
            let circle = SketchDraft.circleDraft(Point2(x, 0), radius: 8)
            sections.append((CADID(), circle, SketchFrame(.xy).offsetAlongNormal(by: Double(i * 12))))
        }
        let rail = SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(8, 0), control1: Point2(57, 28), control2: Point2(57, 56), end: Point2(8, 84)))
        ])
        let solid = try await service.loft(sections, id: CADID(), rail: (rail, SketchFrame(.xz)))
        let properties = try await service.properties(of: solid)
        assertSolid(properties, volume: .pi * 64 * 84, volumeAccuracy: 1e-4)
        XCTAssertEqual(properties.maximum.x, 44.75, accuracy: 1e-4)
        sections[3].1 = .circleDraft(Point2(36.01, 0), radius: 8)
        let invalid = sections
        try await expectGeometryFailure("Accepted a disconnected middle rim.") {
            _ = try await service.loft(invalid, id: CADID(), rail: (rail, SketchFrame(.xz)))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    @MainActor func testGuideRailLoftFollowsSplineAndReplaysThroughReversal() async throws {
        let history = makeHistory()
        let start = Feature.sketch(.circleDraft(radius: 6))
        let end = Feature.sketch(.circleDraft(radius: 6), offset: 30)
        let path = SketchDraft(entities: [SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10),
                                                               control2: Point2(18, 20), end: Point2(6, 30)))])
        let guide = Feature.sketch(path, on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [start.id, end.id]; command.loftGuide = guide.id
        let loft = try command.feature(unit: .mm)
        try await append([start, end, guide, loft], to: history)
        let solid = try firstBody(in: history)
        assertSolid(solid.scene.properties, volume: .pi * 36 * 30, volumeAccuracy: 1e-4)
        XCTAssertEqual(solid.scene.properties.maximum.x, 15, accuracy: 1e-4)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Guided duct.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        XCTAssertEqual(duct.scene.properties.maximum.x, 15, accuracy: 1e-4)
        assertSolid(duct.scene.properties, volume: .pi * 11 * 30, volumeAccuracy: 1e-4)
    }

    @MainActor func testPairedGuidesVaryRadiusAndRetainRadialThicknessOnReversal() async throws {
        let history = makeHistory()
        let start = Feature.sketch(.circleDraft(radius: 6))
        let end = Feature.sketch(.circleDraft(radius: 6), offset: 30)
        let guide = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10), control2: Point2(18, 20), end: Point2(6, 30))),
            SketchEntity(.spline(start: Point2(-6, 30), control1: Point2(-6, 20), control2: Point2(-6, 10), end: Point2(-6, 0)))
        ]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [start.id, end.id]
        command.loftGuide = guide.id
        let loft = try command.feature(unit: .mm)
        try await append([start, end, guide, loft], to: history)
        let solid = try firstBody(in: history)
        // r(t) = 6 + 18t(1-t). Its mean square is 82.8, and mean radius is 9.
        assertSolid(solid.scene.properties, volume: .pi * 82.8 * 30, volumeAccuracy: 1e-4)
        XCTAssertEqual(solid.scene.properties.minimum.x, -6, accuracy: 1e-4)
        XCTAssertEqual(solid.scene.properties.maximum.x, 15, accuracy: 1e-4)
        XCTAssertEqual(solid.scene.properties.maximum.y, 10.5, accuracy: 1e-4)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Paired rails.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertEqual(duct.id, solid.id)
        assertSolid(duct.scene.properties, volume: .pi * 17 * 30, volumeAccuracy: 1e-4)
    }

    func testPairedGuideBoundsCatchShallowExtremumAcrossSTEPAndTranslation() async throws {
        let service = geometry
        for x in [-81.0, -27.0] {
            let rim = SketchDraft.circleDraft(Point2(x, 0), radius: 16)
            let sections = [(CADID(), rim, SketchFrame(.xy)), (CADID(), rim, SketchFrame(.xy).offsetAlongNormal(by: 90))]
            let rails = SketchDraft(entities: [-1.0, 1.0].map { sign in
                let edge = x + sign * 16, control = x + 6 + sign * 24
                return SketchEntity(.spline(start: Point2(edge, 0), control1: Point2(control, 30),
                                            control2: Point2(control, 60), end: Point2(edge, 90)))
            })
            let tube = try await service.loft(sections, id: CADID(), wallThickness: 2, rail: (rails, SketchFrame(.xz)))
            let imported = try await roundTripSTEP(tube, geometry: service)
            for body in [tube, imported] {
                let bounds = try await service.properties(of: body)
                XCTAssertEqual(bounds.minimum.x, x - 17.5, accuracy: 2e-6)
                XCTAssertEqual(bounds.maximum.x, x + 26.5, accuracy: 2e-6)
                XCTAssertEqual(bounds.maximum.y, 22, accuracy: 2e-6)
            }
        }
    }

    func testPairedGuidesRejectMismatchedStationsAndInteriorCollapse() async throws {
        let service = geometry
        let sections = [(CADID(), SketchDraft.circleDraft(radius: 6), SketchFrame(.xy)),
                        (CADID(), SketchDraft.circleDraft(radius: 6), SketchFrame(.xy).offsetAlongNormal(by: 30))]
        func spline(_ x: Double, _ control: Double, _ z: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(x, 0), control1: Point2(control, z), control2: Point2(control, 20), end: Point2(x, 30)))
        }
        let invalid: [(Double, Double, Double, ModelInputError.Field)] = [
            (6, 11, -6, .path), (6, 10, 6, .path), (-3, 10, -6, .path), (-1, 10, -6, .amount)
        ]
        for (control, height, other, field) in invalid {
            let rail = SketchDraft(entities: [spline(6, control, 10), spline(other, -control, height)])
            try await expectGeometryFailure("Accepted invalid paired guides.") {
                _ = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: (rail, SketchFrame(.xz)))
            } verify: { failure in XCTAssertEqual(failure.fields, [field]) }
        }
    }

    func testGuideRailRejectsDisconnectedAndReversingSplines() async throws {
        let service = geometry
        let sections = [(CADID(), SketchDraft.circleDraft(radius: 6), SketchFrame(.xy)),
                        (CADID(), SketchDraft.circleDraft(radius: 4), SketchFrame(.xy).offsetAlongNormal(by: 30))]
        for (endpoint, second) in [(5.0, 20.0), (4.0, 9.0)] {
            let rail = SketchDraft(entities: [SketchEntity(.spline(start: Point2(6, 0), control1: Point2(12, 10),
                                                                   control2: Point2(12, second), end: Point2(endpoint, 30)))])
            try await expectGeometryFailure("Accepted an invalid rail.") {
                _ = try await service.loft(sections, id: CADID(), rail: (rail, SketchFrame(.xz)))
            } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
        }
    }

    @MainActor func testFiveSidedGuideFollowsMiddleVertexThroughReversalAndReopen() async throws {
        let history = makeHistory()
        func station(_ radius: Double, _ x: Double, _ z: Double) throws -> Feature {
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: Point2(x, 0), radius: radius, sides: 5, orientation: .vertexRight)
            return Feature.sketch(draft, offset: z)
        }
        let stations = try [station(6, 0, 0), station(10, 5, 15), station(6, 0, 30)]
        let guide = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 10), control2: Point2(18, 20), end: Point2(6, 30)))
        ]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = stations.map(\.id)
        command.loftGuide = guide.id
        let loft = try command.feature(unit: .mm)
        try await append(stations + [guide, loft], to: history)
        let original = try firstBody(in: history)
        let factor = 5 * tan(Double.pi / 5), cosine = cos(Double.pi / 5)
        assertSolid(original.scene.properties, volume: 1960 * factor * cosine * cosine, volumeAccuracy: 1e-4)
        let outer = Set(original.scene.mesh.faceReferences.values)
        XCTAssertEqual(outer.count, 12)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 2)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Pentagonal duct.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        assertSolid(duct.scene.properties, volume: 30 * factor * (16 * cosine - 1), volumeAccuracy: 1e-4)
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 7.5), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, factor * (16 * cosine - 1), accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 4.75, accuracy: 1e-4)
    }

    @MainActor func testPolygonGuideRailBendsTaperedHexagonAndReplaysReversedDuct() async throws {
        let history = makeHistory()
        func station(_ radius: Double, _ z: Double) throws -> Feature {
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: .zero, radius: radius, sides: 6, orientation: .vertexRight)
            return Feature.sketch(draft, offset: z)
        }
        let a = try station(12, 0), b = try station(6, 30)
        let spline = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(22, 5),
                                           control2: Point2(20, 25), end: Point2(6, 30)))
        let rail = Feature.sketch(SketchDraft(entities: [spline]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [a.id, b.id]
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append([a, b, rail, loft], to: history)
        let original = try firstBody(in: history)
        let factor = 6 * tan(Double.pi / 6), cosine = cos(Double.pi / 6)
        // Integral of (12 - 6t)² against dz/dt = 15 + 90t(1 - t).
        assertSolid(original.scene.properties, volume: 2502 * factor * cosine * cosine, volumeAccuracy: 1e-4)
        let outer = Set(original.scene.mesh.faceReferences.values)
        XCTAssertEqual(outer.count, 8)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Guided hexagon.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        let midArea = factor * (18 * cosine - 1)
        assertSolid(duct.scene.properties, volume: 30 * midArea, volumeAccuracy: 1e-4)
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, midArea, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.y, 0, accuracy: 1e-4)
    }

    func testPairedPolygonGuidesDriveApothemAcrossOddAndEvenRims() async throws {
        let service = geometry
        for sides in [5, 6] {
            let angle = Double.pi / Double(sides)
            let positive = 1 / cos(angle), negative = sides == 5 ? 1 : positive
            var ring = SketchDraft()
            try ring.positionedRegularPolygon(center: .zero, radius: 6 * positive, sides: sides, orientation: .vertexRight)
            let sections = [(CADID(), ring, SketchFrame(.xy)), (CADID(), ring, SketchFrame(.xy).offsetAlongNormal(by: 30))]
            func guide(_ scale: Double, _ throat: Double) -> SketchEntity {
                let x = 6 * scale, u = 4 + throat * scale
                return SketchEntity(.spline(start: Point2(x, 0), control1: Point2(u, 10),
                                            control2: Point2(u, 20), end: Point2(x, 30)))
            }
            func pair(_ span: Double, _ back: Double) -> (SketchDraft, SketchFrame) {
                (SketchDraft(entities: [guide(positive, span), guide(-back, span)]), SketchFrame(.xz))
            }
            let rails = pair(12, negative)
            let factor = Double(sides) * tan(angle)
            // Apothem 6 + 18t(1 - t) has mean 9 and mean square 82.8.
            let stock = try await service.loft(sections, id: CADID(), rail: rails)
            let result = try await service.properties(of: stock)
            assertSolid(result, volume: factor * 2484, volumeAccuracy: 1e-4)
            let tube = try await service.loft(Array(sections.reversed()), id: CADID(), wallThickness: 1, rail: rails)
            let hollow = try await service.properties(of: tube)
            assertSolid(hollow, volume: factor * 510, volumeAccuracy: 1e-4)
            let slice = try await service.section(of: tube, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(slice)
            XCTAssertEqual(cut.area, factor * 20, accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.x, 3, accuracy: 1e-5)
            try await expectGeometryFailure("Accepted a guide off the back rim.") {
                _ = try await service.loft(sections, id: CADID(), rail: pair(12, negative + 0.1))
            } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
            try await expectGeometryFailure("Allowed the bore to close between polygon stations.") {
                _ = try await service.loft(sections, id: CADID(), wallThickness: 2, rail: pair(0, negative))
            } verify: { failure in XCTAssertEqual(failure.fields, [.amount]) }
        }
    }

    func testPolygonGuideRailMatchesOctagonEdgeMidpointsAndRejectsCrossedRail() async throws {
        var ring = SketchDraft()
        try ring.positionedRegularPolygon(center: .zero, radius: 8 / cos(.pi / 8), sides: 8, orientation: .flatBottom)
        let sections = [(CADID(), ring, SketchFrame(.xy)), (CADID(), ring, SketchFrame(.xy).offsetAlongNormal(by: 24))]
        let service = geometry
        func guide(_ end: Double) -> SketchDraft {
            SketchDraft(entities: [SketchEntity(.spline(start: Point2(8, 24), control1: Point2(20, 16),
                                                        control2: Point2(20, 8), end: Point2(end, 0)))])
        }
        let body = try await service.loft(sections, id: CADID(), rail: (guide(8), SketchFrame(.xz)))
        let section = try await service.section(of: body, origin: SIMD3(0, 0, 12), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).centroid.x, 9, accuracy: 1e-4)
        let crossed = guide(-8)
        try await expectGeometryFailure("Accepted a guide switching to the opposite edge.") {
            _ = try await service.loft(sections, id: CADID(), rail: (crossed, SketchFrame(.xz)))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    @MainActor func testPolygonLoftReplaysOffsetHexagonsAndKeepsReferencesWhenReversed() async throws {
        let history = makeHistory()
        let stations = try [12.0, 8.0, 10.0].enumerated().map { index, apothem in
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: Point2(Double(index) * 3, 0), radius: apothem / cos(.pi / 6),
                                               sides: 6, orientation: .flatBottom)
            return Feature.sketch(draft, offset: Double(index) * 10)
        }
        let loft = Feature(.loft, inputs: stations.map { .profile($0.id) })
        try await append(stations + [loft], to: history)
        let solid = try firstBody(in: history)
        let factor = 6 * tan(Double.pi / 6) * 10
        let fullVolume = factor * ((144 + 96 + 64) + (64 + 80 + 100)) / 3
        assertSolid(solid.scene.properties, volume: fullVolume, volumeAccuracy: 1e-6)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        XCTAssertEqual(outer.count, 14)
        try await editFeature(loft.id, in: history) { $0.parameters = .hollowLoft(wallThickness: 2) }
        let duct = try firstBody(in: history)
        let walls = Set(duct.scene.mesh.faceReferences.values)
        XCTAssertEqual(walls.count, 26)
        XCTAssertTrue(outer.isSubset(of: walls))
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 5), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).area, 6 * tan(Double.pi / 6) * (100 - 64), accuracy: 1e-6)
        try await editFeature(loft.id, in: history) { $0.inputs.reverse() }
        let reopened = try await roundTrip(history, named: "Hexagonal transition.maccad")
        let reverse = try firstBody(in: reopened)
        XCTAssertEqual(reverse.version, solid.version)
        XCTAssertEqual(Set(reverse.scene.mesh.faceReferences.values), walls)
        assertSolid(reverse.scene.properties, volume: factor * 2 * (18 + 16), volumeAccuracy: 1e-6)
    }

    func testPairedRailsDriveAScaleneTrapezoidAndRejectAClosedInset() async throws {
        let service = geometry
        let outline = SketchDraft.polygon([Point2(-12, -4), Point2(12, -4), Point2(12, 4), Point2(-6, 4)])
        let plane = SketchFrame(.xy)
        let sections = [(CADID(), outline, plane), (CADID(), outline, plane.offsetAlongNormal(by: 30))]
        func guides(_ x: Double, end: Double = -9) -> (SketchDraft, SketchFrame) {
            let right = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(x, 10),
                                              control2: Point2(x, 20), end: Point2(12, 30)))
            let left = SketchEntity(.spline(start: Point2(end, 30), control1: Point2(-13, 20),
                                             control2: Point2(-13, 10), end: Point2(-9, 0)))
            return (SketchDraft(entities: [right, left]), SketchFrame(.xz))
        }
        // One side is vertical, the other is a 3-4-5 slope. A 1 mm
        // inset trims the middle width by 1 + 5/4 and the height by 2.
        for hollow in [false, true] {
            let body = try await service.loft(hollow ? Array(sections.reversed()) : sections, id: CADID(),
                                               wallThickness: hollow ? 1 : nil, rail: guides(24))
            let volume = try await service.properties(of: body).volume
            XCTAssertEqual(volume, hollow ? 2145 : 6960, accuracy: 1e-4)
            let slice = try await service.section(of: body, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(slice).area, hollow ? 79.5 : 264, accuracy: 1e-4)
        }
        // At mid-height the upper outside edge still measures 0.75 mm.
        try await expectGeometryFailure("The top edge of the inset disappears between stations.") {
            _ = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: guides(-15))
        } verify: { error in XCTAssertEqual(error.fields, [.path]) }
        try await expectGeometryFailure("The left spline ends inside the outlet.") {
            _ = try await service.loft(sections, id: CADID(), rail: guides(24, end: -8))
        } verify: { error in XCTAssertEqual(error.fields, [.path]) }
    }

    func testPairedRailsStretchOnlyTheFlatsOfPointedHexagons() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        let corners = [Point2(10, 0), Point2(6, 3), Point2(-6, 3), Point2(-10, 0), Point2(-6, -3), Point2(6, -3)]
        let top = plane.offsetAlongNormal(by: 30)
        let sections = [(CADID(), SketchDraft.polygon(corners), plane),
                        (CADID(), SketchDraft.polygon(Array(corners.reversed())), top)]
        func guides(_ width: Double) -> (SketchDraft, SketchFrame) {
            let right = SketchEntity(.spline(start: Point2(10, 0), control1: Point2(width + 4, 10),
                                             control2: Point2(width + 4, 20), end: Point2(10, 30)))
            let left = SketchEntity(.spline(start: Point2(-10, 30), control1: Point2(4 - width, 20),
                                            control2: Point2(4 - width, 10), end: Point2(-10, 0)))
            return (SketchDraft(entities: [left, right]), SketchFrame(.xz))
        }
        // Each end is a 3-4-5 triangle. The 1 mm inset moves the tips
        // inward by 5/3 and leaves an area of 56 inside the 96 mm² cap.
        for hollow in [false, true] {
            let solid = try await service.loft(sections, id: CADID(), wallThickness: hollow ? 1 : nil, rail: guides(18))
            let properties = try await service.properties(of: solid)
            XCTAssertEqual(properties.volume, hollow ? 1680 : 4320, accuracy: 1e-4)
            let slice = try await service.section(of: solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let middle = try XCTUnwrap(slice)
            XCTAssertEqual(middle.area, hollow ? 64 : 168, accuracy: 1e-4)
            XCTAssertEqual(middle.centroid.x, 3, accuracy: 1e-4)
        }
        // At mid-height the outside half-width is 4.15. The outer
        // flats still exist but the two inset tips consume them.
        try await expectGeometryFailure("The inner flats collapsed between stations.") {
            _ = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: guides(2.2))
        } verify: { error in XCTAssertEqual(error.fields, [.path]) }
    }

    func testPairedRailsKeepClippedCornersAndRejectAnInteriorPinch() async throws {
        let service = geometry
        let profile = SketchDraft.polygon([Point2(10, -5), Point2(10, 5), Point2(7, 8), Point2(-7, 8),
                                           Point2(-10, 5), Point2(-10, -5), Point2(-7, -8), Point2(7, -8)])
        let plane = SketchFrame(.xy)
        let sections = [(CADID(), profile, plane), (CADID(), profile, plane.offsetAlongNormal(by: 30))]
        func guides(_ right: Double, _ left: Double) -> (SketchDraft, SketchFrame) {
            let first = SketchEntity(.spline(start: Point2(10, 0), control1: Point2(right, 10),
                                             control2: Point2(right, 20), end: Point2(10, 30)))
            let second = SketchEntity(.spline(start: Point2(-10, 30), control1: Point2(left, 20),
                                              control2: Point2(left, 10), end: Point2(-10, 0)))
            return (SketchDraft(entities: [second, first]), SketchFrame(.xz))
        }
        // At the midpoint the outer span grows from 20 to 32 mm. Over
        // the full stroke the extra width averages 8 mm.
        for hollow in [false, true] {
            let body = try await service.loft(hollow ? Array(sections.reversed()) : sections, id: CADID(),
                                               wallThickness: hollow ? 2 : nil, rail: guides(22, -14))
            let insideCut = 3 - 2 * (2 - sqrt(2.0))
            func area(_ width: Double) -> Double {
                width * 16 - 18 - (hollow ? (width - 4) * 12 - 2 * insideCut * insideCut : 0)
            }
            assertSolid(try await service.properties(of: body), volume: 30 * area(28), volumeAccuracy: 1e-4)
            let slice = try await service.section(of: body, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let section = try XCTUnwrap(slice)
            XCTAssertEqual(section.area, area(32), accuracy: 1e-4)
            XCTAssertEqual(section.centroid.x, 3, accuracy: 1e-4)
        }
        // Minimum half-width 3.25 fits the outer clip but consumes the inner flat.
        try await expectGeometryFailure("The inner bevels crossed between stations.") {
            _ = try await service.loft(sections, id: CADID(), wallThickness: 2, rail: guides(1, -1))
        } verify: { error in XCTAssertEqual(error.fields, [.path]) }
    }

    @MainActor func testTrapezoidalLoftKeepsIndependentOffsetsThroughAGuideAndReversal() async throws {
        let history = makeHistory()
        let lower = Feature.sketch(.polygon([Point2(-12, -3), Point2(12, -3), Point2(6, 3), Point2(-6, 3)]))
        let upper = Feature.sketch(.polygon([Point2(5, 2), Point2(9, -2), Point2(-9, -2), Point2(-5, 2)]), offset: 30)
        let spline = SketchEntity(.spline(start: Point2(9, 0), control1: Point2(21, 10),
                                          control2: Point2(19, 20), end: Point2(7, 30)))
        let rail = Feature.sketch(SketchDraft(entities: [spline]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [lower.id, upper.id]
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append([lower, upper, rail, loft], to: history)
        let solid = try firstBody(in: history)
        // Areas at the ends and middle are 108, 56 and 80 square mm.
        assertSolid(solid.scene.properties, volume: 2420, volumeAccuracy: 1e-5)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Trapezoid.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        let middle = 32 + 6 * sqrt(2.0)
        assertSolid(duct.scene.properties, volume: 30 * middle, volumeAccuracy: 1e-4)
        let plane = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(plane)
        XCTAssertEqual(cut.area, middle, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
    }

    func testTwistedLoftUsesTheNearestVertexAcrossTheSeamAndNarrowsBetweenRims() async throws {
        let base = SketchFrame(.xy)
        for sides in [3, 4, 5, 8, 16] {
            let n = Double(sides), pitch = 2 * Double.pi / n
            let turn = 0.4 * pitch
            var lower = SketchDraft(), upper = SketchDraft()
            try lower.positionedRegularPolygon(center: .zero, radius: 12, sides: sides, angle: 2 * .pi - turn / 2)
            // Start one whole vertex further round the rim to break any reliance on input order.
            try upper.positionedRegularPolygon(center: Point2(4, -2), radius: 8, sides: sides, angle: pitch + turn / 2)
            let sections = [(CADID(), lower, base), (CADID(), upper, base.offsetAlongNormal(by: 21))]
            let solid = try await geometry.loft(sections, id: CADID())
            // Interpolating the vertex vectors makes squared radius quadratic in height.
            let factor = n * sin(pitch) / 2
            let volume = factor * 7 * (144 + 96 * cos(turn) + 64)
            let properties = try await geometry.properties(of: solid)
            assertSolid(properties, volume: volume, volumeAccuracy: 1e-5)
            let slice = try await geometry.section(of: solid, origin: SIMD3(0, 0, 10.5), normal: SIMD3(0, 0, 1))
            let middle = try XCTUnwrap(slice)
            XCTAssertEqual(middle.area, factor * (52 + 48 * cos(turn)), accuracy: 1e-5)
            XCTAssertEqual(middle.centroid.x, 2, accuracy: 1e-6)
            XCTAssertEqual(middle.centroid.y, -1, accuracy: 1e-6)
        }
    }

    func testTwistedTriangularLoftRejectsIntersectingInnerWallsBetweenValidOpenings() async throws {
        var start = SketchDraft(), end = SketchDraft()
        try start.positionedRegularPolygon(center: .zero, radius: 5, sides: 3, orientation: .vertexRight)
        try end.positionedRegularPolygon(center: .zero, radius: 60, sides: 3, angle: 55 * .pi / 180)
        let base = SketchFrame(.xy)
        let sections = [(CADID(), start, base), (CADID(), end, base.offsetAlongNormal(by: 80))]
        // Each rim accepts a 1 mm inset, but the interpolated inner triangle
        // rotates ahead of the outside and pierces a wall partway up.
        _ = try await geometry.loft(sections, id: CADID())
        for pair in [sections, Array(sections.reversed())] {
            try await expectGeometryFailure("Accepted an opening crossing a twisted wall.") {
                _ = try await geometry.loft(pair, id: CADID(), wallThickness: 1)
            } verify: { failure in
                XCTAssertEqual(failure.fields, [.profile])
                XCTAssertEqual(failure.inputIndex, 1)
            }
        }
    }

    @MainActor func testTwistedDuctKeepsCorrespondingFacesWhenReversedAndSurvivesExchange() async throws {
        let history = makeHistory()
        let sections = try [350, 8, 26, 44, 62].enumerated().map { index, degrees in
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: .zero, radius: 12 / cos(.pi / 6), sides: 6,
                                               angle: Double(degrees) * .pi / 180)
            return Feature.sketch(draft, offset: Double(index * 12))
        }
        let loft = Feature(.hollowLoft(wallThickness: 2), inputs: sections.map { .profile($0.id) })
        try await append(sections + [loft], to: history)
        let duct = try firstBody(in: history)
        let keys = Set(duct.scene.mesh.faceReferences.values)
        XCTAssertEqual(keys.count, 50)
        let rimArea = 6 * tan(Double.pi / 6) * (144 - 100)
        let volume = rimArea * 48 * (2 + cos(Double.pi / 10)) / 3
        assertSolid(duct.scene.properties, volume: volume, volumeAccuracy: 1e-5)
        try await editFeature(loft.id, in: history) { $0.inputs.reverse() }
        let reopened = try await roundTrip(history, named: "Twisted duct.maccad")
        let reverse = try firstBody(in: reopened)
        XCTAssertEqual(Set(reverse.scene.mesh.faceReferences.values), keys)
        let imported = try await roundTripSTEP(reverse.scene.solid, geometry: geometry)
        let properties = try await geometry.properties(of: imported)
        assertSolid(properties, volume: volume, volumeAccuracy: 1e-4)
        let slice = try await geometry.section(of: imported, origin: SIMD3(0, 0, 30), normal: SIMD3(0, 0, 1))
        let halfTurn = cos(Double.pi / 20)
        XCTAssertEqual(try XCTUnwrap(slice).area, rimArea * halfTurn * halfTurn, accuracy: 1e-4)
    }

    func testPairedPolygonCircleGuidesDriveNonlinearSpanAndHeight() async throws {
        let service = geometry, plane = SketchFrame(.xy), id = CADID()
        var hex = SketchDraft()
        try hex.positionedRegularPolygon(center: .zero, radius: 6 / cos(.pi / 6), sides: 6, angle: .pi / 6)
        let disk = SketchDraft.circleDraft(Point2(2, 0), radius: 10)
        let sections = [(CADID(), hex, plane), (CADID(), disk, plane.offsetAlongNormal(by: 32))]
        let guides = SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(-8, 32), control1: Point2(-2, 12), control2: Point2(-10, 4), end: Point2(-6, 0))),
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(18, 4), control2: Point2(14, 12), end: Point2(12, 32)))
        ])
        // The unit-apothem section area is P(1−t)² + M t(1−t) + C t².
        let p = 2 * sqrt(3.0), m = 3 + 2 * Double.pi / sqrt(3.0), c = Double.pi
        // Integrate each basis term times dz/dt = 12 + 24t + 24t²
        // and h² (solid) or 4h−4 (2 mm wall), with guide half-span
        // h = 6 + 24t − 42t² + 22t³.
        let solidVolume = (62_224 * p + 53_042 * m + 148_472 * c) / 105
        let hollowVolume = (7_864 * p + 6_440 * m + 18_176 * c) / 35
        for hollow in [false, true] {
            var keys: Set<String>?
            for ordered in [sections, Array(sections.reversed())] {
                let solid = try await service.loft(ordered, id: id, wallThickness: hollow ? 2 : nil, rail: (guides, SketchFrame(.xz)))
                let scene = try await service.scene(for: solid)
                assertSolid(scene.properties, volume: hollow ? hollowVolume : solidVolume, volumeAccuracy: 0.001)
                let faces = Set(scene.mesh.faceReferences.values)
                XCTAssertEqual(faces.count, hollow ? 14 : 8)
                if let keys { XCTAssertEqual(faces, keys) }
                keys = faces
                // At t = 1/2, z = 10, x = 4, h = 10.25.
                let slice = try await service.section(of: solid, origin: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
                let cut = try XCTUnwrap(slice)
                let factor = hollow ? 37.0 : 10.25 * 10.25
                XCTAssertEqual(cut.area, factor * (p + m + c) / 4, accuracy: 0.001)
                XCTAssertEqual(cut.centroid.x, 4, accuracy: 0.0001)
                XCTAssertEqual(cut.centroid.y, 0, accuracy: 0.0001)
            }
        }
    }

    func testPairedPolygonCircleChainsCrossFlatAndRoundSpans() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        func octagon() throws -> SketchDraft {
            var rim = SketchDraft()
            try rim.positionedRegularPolygon(center: .zero, radius: 6 / cos(.pi / 8), sides: 8, angle: .pi / 8)
            return rim
        }
        let rims = try [octagon(), octagon(), SketchDraft.circleDraft(Point2(3, 0), radius: 9), SketchDraft.circleDraft(radius: 6)]
        let sections = rims.enumerated().map { (CADID(), $0.element, plane.offsetAlongNormal(by: Double(12 * $0.offset))) }
        func span(_ x: Double, _ control: Double, _ from: Double, _ to: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(x, from), control1: Point2(control, from + (to - from) / 3),
                                 control2: Point2(control, to - (to - from) / 3), end: Point2(x, to)))
        }
        // Chains join at the second octagon and cross the first circle
        // midway through their upper cubic, with x = −6 fixed throughout.
        let guide = SketchDraft(entities: [span(-6, -6, 12, 36), span(6, 14, 12, 0),
                                           span(-6, -6, 0, 12), span(6, 14, 36, 12)])
        let body = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: (guide, SketchFrame(.xz)))
        let angle = Double.pi / 8, p = 8 * tan(angle), m = 8 * (angle / cos(angle) + sin(angle))
        let midpoint = (p + m + Double.pi) / 4
        for (z, x, area) in [(6.0, 3.0, 17 * p), (18, 2.25, 15.5 * midpoint), (30, 2.25, 15.5 * Double.pi)] {
            let slice = try await service.section(of: body, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(slice)
            XCTAssertEqual(cut.area, area, accuracy: 0.001)
            XCTAssertEqual(cut.centroid.x, x, accuracy: 0.0001)
        }
    }

    func testPairedPolygonCircleGuidesRejectMisalignmentAndNarrowThroats() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        let rim = SketchDraft.circleDraft(radius: 6)
        func guide(_ start: Double, _ control: Double, _ end: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(start, 0), control1: Point2(control, 10),
                                 control2: Point2(control, 20), end: Point2(end, 30)))
        }
        func reject(_ polygon: SketchDraft, _ right: SketchEntity, _ left: SketchEntity, field: ModelInputError.Field) async throws {
            let sections = [(CADID(), polygon, plane), (CADID(), rim, plane.offsetAlongNormal(by: 30))]
            let rails = SketchDraft(entities: [right, left])
            try await expectGeometryFailure("Accepted an invalid paired transition.") {
                _ = try await service.loft(sections, id: CADID(), wallThickness: 2, rail: (rails, SketchFrame(.xz)))
            } verify: { failure in XCTAssertEqual(failure.fields, [field], failure.message) }
        }
        var hex = SketchDraft(), pointed = SketchDraft(), pentagon = SketchDraft()
        try hex.positionedRegularPolygon(center: .zero, radius: 6 / cos(.pi / 6), sides: 6, angle: .pi / 6)
        try pointed.positionedRegularPolygon(center: .zero, radius: 6, sides: 6, orientation: .vertexRight)
        let radius = 6 / cos(Double.pi / 5)
        try pentagon.positionedRegularPolygon(center: .zero, radius: radius, sides: 5, orientation: .vertexRight)
        // Opposite vertices also form a diameter but do not identify two flats.
        try await reject(pointed, guide(6, 6, 6), guide(-6, -6, -6), field: .path)
        try await reject(pentagon, guide(radius, 6, 6), guide(-6, -6, -6), field: .path)
        try await reject(hex, guide(6, 6, 6), guide(-6, -6, -5.9), field: .path)
        try await reject(hex, guide(6, -4, 6), guide(-6, 4, -6), field: .path)
        // With zero span controls, the 6 mm ends pinch to 1.5 mm midway.
        try await reject(hex, guide(6, 0, 6), guide(-6, 0, -6), field: .amount)
    }

    func testGuidedHexagonUsesProjectedChordFractionAndNonlinearHeight() async throws {
        let service = geometry, plane = SketchFrame(.xy), id = CADID()
        var hex = SketchDraft()
        try hex.positionedRegularPolygon(center: .zero, radius: 12, sides: 6, angle: .pi / 6)
        let rim = SketchDraft.circleDraft(.zero, radius: 12)
        let sections = [(CADID(), hex, plane), (CADID(), rim, plane.offsetAlongNormal(by: 32))]
        // Y = 3 cuts the +X flat three quarters of the way along its chord.
        let flat = 6 * sqrt(3.0), arc = sqrt(135.0)
        let frame = SketchFrame(.xz).offsetAlongNormal(by: -3)
        func guide(_ end: Double) -> SketchDraft {
            SketchDraft(entities: [SketchEntity(.spline(start: Point2(flat, 0), control1: Point2(26, 4),
                                                       control2: Point2(28, 12), end: Point2(end, 32)))])
        }
        let rail = (guide(arc), frame)
        let solid = try await service.loft(sections, id: id, rail: rail)
        // Equal circumradii yield linear area in t. Integrating t dz gives
        // 32 minus the average control height, or 20 mm.
        let p = 216 * sqrt(3.0), c = 144 * Double.pi
        let volume = 12 * p + 20 * c
        assertSolid(try await service.properties(of: solid), volume: volume, volumeAccuracy: 0.001)
        let reverse = try await service.loft(Array(sections.reversed()), id: id, rail: rail)
        let imported = try await roundTripSTEP(reverse, geometry: service)
        assertSolid(try await service.properties(of: imported), volume: volume, volumeAccuracy: 0.005)
        let section = try await service.section(of: imported, origin: SIMD3(0, 0, 10), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, (p + c) / 2, accuracy: 0.001)
        XCTAssertEqual(cut.centroid.x, 3 * (54 - flat - arc) / 8, accuracy: 0.0001)
        XCTAssertEqual(cut.centroid.y, 0, accuracy: 0.0001)
        let wrong = guide(-arc)
        try await expectGeometryFailure("Accepted a rail ending on the opposite sector.") {
            _ = try await service.loft(sections, id: id, rail: (wrong, frame))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    func testOneGuidePassesFlatAndRoundSpansOfAHollowTransition() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        func hexagon(_ x: Double) throws -> SketchDraft {
            var hex = SketchDraft()
            try hex.positionedRegularPolygon(center: Point2(x, 0), radius: 10 / cos(.pi / 6), sides: 6, angle: .pi / 6)
            return hex
        }
        let profiles = try [hexagon(0), hexagon(6), SketchDraft.circleDraft(Point2(6, 0), radius: 10),
                            SketchDraft.circleDraft(.zero, radius: 10)]
        let sections = profiles.enumerated().map { (CADID(), $0.element, plane.offsetAlongNormal(by: Double($0.offset * 10))) }
        let rail = SketchDraft(entities: [SketchEntity(.spline(start: Point2(10, 30), control1: Point2(19, 20),
                                                              control2: Point2(19, 10), end: Point2(10, 0)))])
        let body = try await service.loft(sections, id: CADID(), wallThickness: 1, rail: (rail, SketchFrame(.xz)))
        for (z, factor) in [(5.0, 2 * sqrt(3.0)), (25.0, Double.pi)] {
            let section = try await service.section(of: body, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(section)
            XCTAssertEqual(cut.area, factor * 19, accuracy: 0.0001)
            XCTAssertEqual(cut.centroid.x, 3.75, accuracy: 0.0001)
        }
    }

    func testRegularPolygonToCircleKeepsExactArcsAndProjectedChordSections() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        let rim = SketchDraft.circleDraft(Point2(3, -4), radius: 10)
        for count in [3, 8, 32] {
            let angle = 2 * Double.pi / Double(count)
            let corners = (0..<count).map { index in
                let bearing = Double(index) * angle + 0.27
                return Point2(10 * cos(bearing), 10 * sin(bearing))
            }
            let sections = [(CADID(), SketchDraft.polygon(corners), plane),
                            (CADID(), rim, plane.offsetAlongNormal(by: 12))]
            XCTAssertEqual(GeometryService.polygonCircleLoftSides(sections), count)
            let body = try await service.loft(sections, id: CADID())
            let scene = try await service.scene(for: body)
            // At equal radii the chord coordinate is unchanged. Each circular
            // segment therefore grows linearly from zero to its full area.
            let polygon = 50 * Double(count) * sin(angle), disk = 100 * Double.pi
            assertSolid(scene.properties, volume: 6 * (polygon + disk), volumeAccuracy: 0.001)
            let slice = try await service.section(of: body, origin: SIMD3(0, 0, 3), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(slice).area, (3 * polygon + disk) / 4, accuracy: 0.001)
            XCTAssertEqual(scene.mesh.circularEdges.count, count)
            for arc in scene.mesh.circularEdges {
                assertDistance(scene.mesh.worldPoint(arc.center), SIMD3(3, -4, 12), accuracy: 1e-6)
                XCTAssertEqual(arc.radius, 10, accuracy: 1e-6)
            }
        }
    }

    func testHollowPolygonCircleLoftPreservesWallsAcrossReversalAndSTEP() async throws {
        let service = geometry, plane = SketchFrame(.xy), id = CADID()
        var mouth = SketchDraft()
        try mouth.positionedRegularPolygon(center: Point2(3, 1), radius: 14, sides: 6, angle: 0.3)
        let throat = SketchDraft.circleDraft(.zero, radius: 8)
        let sections = [(CADID(), throat, plane), (CADID(), throat, plane.offsetAlongNormal(by: 6)),
                        (CADID(), mouth, plane.offsetAlongNormal(by: 30))]
        let duct = try await service.loft(sections, id: id, wallThickness: 2)
        let original = try await service.scene(for: duct)
        let keys = Set(original.mesh.faceReferences.values)
        XCTAssertEqual(keys.count, 26)
        let reverse = try await service.loft(Array(sections.reversed()), id: id, wallThickness: 2)
        let mesh = try await service.mesh(for: reverse)
        XCTAssertEqual(Set(mesh.faceReferences.values), keys)
        let imported = try await roundTripSTEP(reverse, geometry: service)
        assertSolid(try await service.properties(of: imported), volume: original.properties.volume, volumeAccuracy: 0.005)
        let cut = try await service.section(of: imported, origin: SIMD3(0, 0, 3), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(cut).area, 28 * .pi, accuracy: 0.001)
        try await expectGeometryFailure("Accepted a closed throat.") {
            _ = try await service.loft(sections, id: id, wallThickness: 8)
        } verify: { failure in XCTAssertEqual(failure.fields, [.amount]) }
    }

    func testPolygonLoftChecksStraightOctagonsAndRejectsIncompatibleStations() async throws {
        let service = geometry
        func polygon(_ sides: Int, orientation: SketchDraft.PolygonOrientation = .vertexRight) throws -> SketchDraft {
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: .zero, radius: 8, sides: sides, orientation: orientation)
            return draft
        }
        let lower = SketchFrame(.xy), upper = lower.offsetAlongNormal(by: 10)
        for n in [3, 8, 16] {
            let ring = try polygon(n)
            var reversed = ring
            reversed.entities.reverse()
            let body = try await service.loft([(CADID(), ring, lower), (CADID(), reversed, upper)], id: CADID())
            let volume = 320 * Double(n) * sin(2 * .pi / Double(n))
            assertSolid(try await service.properties(of: body), volume: volume, volumeAccuracy: 1e-6)
        }
        let octagon = try polygon(8)
        for invalid in [try polygon(6), try polygon(8, orientation: .flatBottom)] {
            try await expectGeometryFailure("Accepted mismatched polygon sections.") {
                _ = try await service.loft([(CADID(), octagon, lower), (CADID(), invalid, upper)], id: CADID())
            } verify: { failure in
                XCTAssertEqual(failure.fields, [.profile])
                XCTAssertEqual(failure.inputIndex, 1)
            }
        }
        try await expectGeometryFailure("Accepted a collapsed polygonal opening.") {
            _ = try await service.loft([(CADID(), octagon, lower), (CADID(), octagon, upper)], id: CADID(), wallThickness: 7.5)
        } verify: { failure in XCTAssertEqual(failure.fields, [.amount]) }
    }

    @MainActor func testCircularLoftBuildsExactCylinderAndFrustumInDescendingSectionOrder() async throws {
        let history = makeHistory(), center = Point2(3, -2)
        let stations: [(offset: Double, radius: Double)] = [(20, 4), (12, 4), (0, 8)]
        let sections = stations.map { station in
            let draft = SketchDraft.circleDraft(center, radius: station.radius)
            return Feature.sketch(draft, offset: station.offset)
        }
        let loft = Feature(.loft, inputs: sections.map { .profile($0.id) })
        try await append(sections + [loft], to: history)
        XCTAssertEqual(history.current.bodies.count, 1)
        let body = try firstBody(in: history)
        XCTAssertEqual(body.version.featureId, loft.id)
        XCTAssertEqual(body.scene.properties.volume, 576 * .pi, accuracy: 1e-6)
        assertDistance(body.scene.properties.minimum, SIMD3(-5, -10, 0), accuracy: 1e-7)
        assertDistance(body.scene.properties.maximum, SIMD3(11, 6, 20), accuracy: 1e-7)
        for (height, radius) in [(6.0, 6.0), (16.0, 4.0)] {
            let section = try await geometry.section(of: body.scene.solid, origin: SIMD3(0, 0, height), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(section).area, .pi * radius * radius, accuracy: 1e-6)
        }
    }

    func testCircularLoftPreservesShallowTaperBetweenNearlyEqualRadii() async throws {
        let outerRadius = 10.0000001
        let stations: [(height: Double, radius: Double)] = [(20, 10), (10, 10), (0, outerRadius)]
        let sections = stations.map { station in
            let frame = SketchFrame(origin: SIMD3(0, 0, station.height), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let draft = SketchDraft.circleDraft(.zero, radius: station.radius)
            return (id: CADID(), draft: draft, frame: frame)
        }
        let solid = try await geometry.loft(sections, id: CADID())
        let properties = try await geometry.properties(of: solid)
        let taperSum = 100 + 10 * outerRadius + outerRadius * outerRadius, expected = (1000 + 10 * taperSum / 3) * Double.pi
        assertSolid(properties, volume: expected, volumeAccuracy: 1e-7)
    }

    func testHollowEccentricRoundLoftPreservesExactRimsAndOpenEndsInEitherDirection() async throws {
        let service = geometry, up = SIMD3<Double>(0, 0, 1)
        let stations: [(center: Point2, height: Double, radius: Double)] = [
            (Point2(-3, 1), 0, 7), (Point2(5, -2), 12, 5), (Point2(8, 4), 23, 4)
        ]
        let sections = stations.map { station in
            let draft = SketchDraft.circleDraft(station.center, radius: station.radius)
            return (id: CADID(), draft: draft, frame: SketchFrame(.xy).offsetAlongNormal(by: station.height))
        }
        let id = CADID()
        let filled = try await service.loft(sections, id: id)
        let filledMesh = try await service.mesh(for: filled)
        let filledProperties = try await service.properties(of: filled)
        let outerKeys = Set(filledMesh.faceReferences.values)
        let filledCaps = filledMesh.planarFaceKeys.compactMap { filledMesh.faceReferences[$0] }
        XCTAssertEqual(filledCaps.count, 2)
        let forward = try await service.loft(sections, id: id, wallThickness: 1)
        let reverse = try await service.loft(Array(sections.reversed()), id: id, wallThickness: 1)
        var forwardKeys: Set<String> = []
        for (index, body) in [forward, reverse].enumerated() {
            let mesh = try await service.mesh(for: body)
            let properties = try await service.properties(of: body)
            assertSolidDistance(properties, volume: 220 * .pi, min: filledProperties.minimum, max: filledProperties.maximum, volumeAccuracy: 1e-6, boundsAccuracy: 1e-8)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            let keys = Set(mesh.faceReferences.values)
            XCTAssertTrue(outerKeys.isSubset(of: keys))
            XCTAssertEqual(keys.subtracting(outerKeys).count, 2)
            if index == 0 { forwardKeys = keys }
            else { XCTAssertEqual(keys, forwardKeys) }
            for key in filledCaps {
                let plane = try await service.plane(ofFace: key, on: body)
                let station = plane.normal.z < 0 ? stations[0] : stations[2]
                let center = SIMD3(station.center.x, station.center.y, station.height)
                XCTAssertEqual(plane.origin.z, station.height, accuracy: 1e-8)
                let (area, centroid) = try await service.measure(body, key: key, kind: .area)
                XCTAssertEqual(area, .pi * (2 * station.radius - 1), accuracy: 1e-7)
                assertDistance(centroid, center, accuracy: 1e-8)
                let coversCenter = try await service.contains(center, onPlanarFace: key, of: body)
                let coversWall = try await service.contains(center + SIMD3(station.radius - 0.5, 0, 0), onPlanarFace: key, of: body)
                XCTAssertFalse(coversCenter)
                XCTAssertTrue(coversWall)
            }
            XCTAssertEqual(mesh.circularEdges.count, 6)
            for station in stations {
                let center = SIMD3(station.center.x, station.center.y, station.height)
                let radii = mesh.circularEdges.filter { simd_distance(mesh.worldPoint($0.center), center) < 1e-8 }
                    .map(\.radius).sorted()
                XCTAssertEqual(radii.count, 2)
                for (actual, expected) in zip(radii, [station.radius - 1, station.radius]) {
                    XCTAssertEqual(actual, expected, accuracy: 1e-8)
                }
            }
            for (height, areaFactor) in [(6.0, 11.0), (17.5, 8.0)] {
                let section = try await service.section(of: body, origin: SIMD3(0, 0, height), normal: up)
                XCTAssertEqual(try XCTUnwrap(section).area, areaFactor * .pi, accuracy: 1e-5)
            }
        }
        try await expectGeometryFailure("Accepted a wall that consumes the final circular opening.") {
            _ = try await service.loft(sections, id: id, wallThickness: 4)
        } verify: { failure in XCTAssertEqual(failure.fields, [.amount]); XCTAssertEqual(failure.inputIndex, 2) }
        let imported = try await roundTripSTEP(reverse, named: "Open Reducer.step", geometry: service)
        let importedProperties = try await service.properties(of: imported)
        assertSolid(importedProperties, volume: 220 * .pi, volumeAccuracy: 1e-6)
        let importedMesh = try await service.mesh(for: imported)
        XCTAssertEqual(importedMesh.circularEdges.count, 6)
    }

    @MainActor func testHollowRectangularLoftKeepsAValidPreviewAndReplaysNamedThickness() async throws {
        let service = geometry, history = makeHistory(geometry: service), up = SIMD3<Double>(0, 0, 1)
        let stations: [(name: String, center: Point2, height: Double, width: Double, depth: Double)] = [
            ("Inlet", .zero, 0, 40, 24), ("Shoulder", Point2(6, -3), 20, 26, 18),
            ("Outlet", Point2(10, 4), 42, 18, 12)
        ]
        let sketches = try stations.map { station in
            let half = Point2(station.width / 2, station.depth / 2)
            let draft = try SketchDraft.rectangle(station.center - half, station.center + half)
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: station.height)),
                           inputs: [.datum(.xy)], name: station.name)
        }
        func ductWall(_ expression: String) throws -> DocumentParameter {
            .init(name: "duct_wall", kind: .length, formula: try ParameterFormula(expression, unit: .mm))
        }
        try await edit(history) { $0.manifest.features = sketches; $0.manifest.setParameters(try [ductWall("2 mm")]) }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.beginCommand(.loft)
        document.setLoftProfile(sketches[0].id, at: 0)
        document.addLoftSection()
        document.setLoftProfile(sketches[1].id, at: 1)
        await document.previewAndAssert()
        let filled = try document.firstPreviewBody()
        let bottom = try await filled.planarFace(normal: -up, offset: 0, geometry: service)
        let top = try await filled.planarFace(normal: up, offset: 42, geometry: service)
        let outerKeys = Set(filled.scene.mesh.faceReferences.values)
        await document.changeAndAssertPreview { $0.loftHollow = true; $0.amount = "duct_wall" }
        let hollowPreview = try document.firstPreviewBody()
        XCTAssertEqual(hollowPreview.scene.properties.volume, 6_904, accuracy: 1e-7)
        await document.changeAndWait { $0.amount = "6 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sketches[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === hollowPreview.scene.solid)
        XCTAssertTrue(document.part.bodies.isEmpty)

        let committed = document.part.package.manifest, projection = document.camera.projection
        document.focusLoftSection(0)
        XCTAssertNil(document.viewportLoftSectionOutline)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == sketches[2].id })
        XCTAssertTrue(document.canLookAtLoftSection(at: 2))
        document.lookAtLoftSection(at: 2, animated: false)
        XCTAssertEqual(document.command?.loftSectionIndex, 2)
        XCTAssertEqual(document.viewportLoftSectionOutline?.sketch, sketches[2].id)
        XCTAssertEqual(document.viewportLoftSectionOutline?.invalid, true)
        let outline = document.viewportSketches.filter { $0.reference.profile == sketches[2].id }
        XCTAssertEqual(outline.count, 4)
        XCTAssertTrue(outline.allSatisfy { abs($0.frame.origin.z - 42) < 1e-9 })
        assertDistance(document.camera.center, SIMD3(10, 4, 42), accuracy: 1e-9)
        XCTAssertEqual(document.camera.standardOrientation, .top)
        XCTAssertEqual(document.camera.projection, projection)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === hollowPreview.scene.solid)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.part.package.manifest, committed)

        document.hideLoftSectionOutline()
        XCTAssertNil(document.viewportLoftSectionOutline)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == sketches[2].id })
        document.lookAtLoftSection(at: 1, animated: false)
        XCTAssertEqual(document.viewportLoftSectionOutline?.sketch, sketches[1].id)
        XCTAssertEqual(document.viewportLoftSectionOutline?.invalid, false)
        document.focusLoftSection(2)
        XCTAssertNil(document.viewportLoftSectionOutline)
        document.lookAtLoftSection(animated: false)
        await document.changeAndApply { $0.amount = "duct_wall" }
        XCTAssertNil(document.viewportLoftSectionOutline)
        let loft = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()
        XCTAssertTrue(try XCTUnwrap(document.modelDraft(for: loft)).loftHollow)
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")
        history.open(try await history.prepareOpen(document.part.package))
        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witnessDraft = try SketchDraft.rectangle(Point2(17, 6), Point2(18, 7))
        let witness = try await add(.sketch(.init(frame: capFrame, draft: witnessDraft)), inputs: [.face(original.version, top)], to: history)
        let hollowKeys = Set(original.scene.mesh.faceReferences.values)
        XCTAssertTrue(outerKeys.isSubset(of: hollowKeys))
        XCTAssertEqual(hollowKeys.subtracting(outerKeys).count, 8)
        func check(_ part: PartEvaluation, thickness: Double, volume: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            let body = try XCTUnwrap(part.versions[original.version])
            assertSolidDistance(body.scene.properties, volume: volume, min: filled.scene.properties.minimum, max: filled.scene.properties.maximum, volumeAccuracy: 1e-7, boundsAccuracy: 1e-8)
            XCTAssertEqual(body.scene.mesh.planarFaceKeys.count, 18)
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), hollowKeys)
            for (key, station) in [(bottom, stations[0]), (top, stations[2])] {
                let center = SIMD3(station.center.x, station.center.y, station.height)
                let (area, centroid) = try await service.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, 2 * thickness * (station.width + station.depth - 2 * thickness), accuracy: 1e-7)
                assertDistance(centroid, center, accuracy: 1e-8)
                let coversCenter = try await service.contains(center, onPlanarFace: key, of: body.scene.solid)
                let coversWall = try await service.contains(center + SIMD3(station.width / 2 - thickness / 2, 0, 0),
                                                            onPlanarFace: key, of: body.scene.solid)
                XCTAssertFalse(coversCenter)
                XCTAssertTrue(coversWall)
            }
            let section = try await service.section(of: body.scene.solid, origin: SIMD3(0, 0, 10), normal: up)
            XCTAssertEqual(try XCTUnwrap(section).area, 2 * thickness * (54 - 2 * thickness), accuracy: 1e-6)
        }
        try await check(history.current, thickness: 2, volume: 6_904)
        try await edit(history, checkDownstream: true) {
            $0.manifest.setParameters(try [ductWall("3 mm")])
            try $0.manifest.renameParameter("duct_wall", to: "transition_wall")
        }
        try await check(history.current, thickness: 3, volume: 9_852)
        history.undo()
        try await check(history.current, thickness: 2, volume: 6_904)
        history.redo()
        try await check(history.current, thickness: 3, volume: 9_852)
        let reopened = try await roundTrip(history, named: "Hollow Rectangular Transition.maccad")
        try await check(reopened, thickness: 3, volume: 9_852)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == loft.id })
        XCTAssertEqual(saved.parameters, .hollowLoft(wallThickness: 3))
        XCTAssertEqual(saved.expressions.first?.formula.text, "transition_wall")
    }

    private func mixedLoftSpanVolume(width: Double, depth: Double, radius: Double, height: Double) -> Double {
        // Area is quadratic along the straight generators. Integrating the
        // quarter-circle and corresponding straight-side cross terms gives this coefficient.
        let endAreas = width * depth + Double.pi * radius * radius
        let crossTerm = sqrt(2.0) * radius * (width + depth) * (Double.pi / 4 + 0.5)
        return height * (endAreas / 3 + crossTerm / 6)
    }

    func testPairedSharpToCircleGuidesScaleTheTransitionAndItsOpening() async throws {
        let service = geometry
        let k = sqrt(2.0) * (Double.pi / 4 + 0.5)
        let rails = SketchDraft(entities: [1.0, -1.0].map { sign in
            SketchEntity(.spline(start: Point2(sign * 12, 0), control1: Point2(6 + sign * 16, 10),
                                control2: Point2(6 + sign * 14, 20), end: Point2(sign * 6, 30)))
        })
        // Half-span 12 - 6t + 18t(1-t) integrated against each basis term.
        func volume(_ inset: Double) -> Double {
            let start = (4.4 - inset / 3) * (32 - 4 * inset)
            let blend = (2.1 - inset / 6) * (28 - 4 * inset) * k
            let end = (3.4 - inset / 3) * (6 - inset) * Double.pi
            return 30 * (start + blend + end)
        }
        for width in [true, false] {
            let d = width ? Point2(12, 8) : Point2(8, 12)
            let rectangle = try SketchDraft.rectangle(Point2(-d.x, -d.y), d)
            let circle = SketchDraft.circleDraft(radius: 6)
            let sections = [(CADID(), rectangle, SketchFrame(.xy)), (CADID(), circle, SketchFrame(.xy).offsetAlongNormal(by: 30))]
            let pair = (rails, SketchFrame(width ? .xz : .yz))
            let stock = try await service.loft(sections, id: CADID(), rail: pair)
            assertSolid(try await service.properties(of: stock), volume: volume(0), volumeAccuracy: 1e-4)
            let duct = try await service.loft(Array(sections.reversed()), id: CADID(), wallThickness: 1, rail: pair)
            assertSolid(try await service.properties(of: duct), volume: volume(0) - volume(1), volumeAccuracy: 1e-4)
            let slice = try await service.section(of: duct, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(slice)
            let outside = 13.5 * (32 + 28*k + 6 * Double.pi)
            let inside = 12.5 * (28 + 24*k + 5 * Double.pi)
            XCTAssertEqual(cut.area, (outside - inside) / 4, accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.x, width ? 4.5 : 0, accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.y, width ? 0 : 4.5, accuracy: 1e-4)
        }
    }

    func testMixedGuideBendsLikeSectionsBetweenDifferentPorts() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        let rail = SketchDraft(entities: [SketchEntity(.spline(start: Point2(6, 0), control1: Point2(24, 30),
                                                               control2: Point2(24, 60), end: Point2(6, 90)))])
        let circle = SketchDraft.circleDraft(.zero, radius: 6)
        let rectangle = try SketchDraft.rectangle(Point2(-6, -4), Point2(6, 4))
        let ends = 36 + 11 * Double.pi
        let cross = sqrt(2.0) * (Double.pi / 4 + 0.5) * 40
        for roundMiddle in [false, true] {
            let end = roundMiddle ? rectangle : circle
            let mid = roundMiddle ? SketchDraft.circleDraft(Point2(12, 0), radius: 6)
                                  : try SketchDraft.rectangle(Point2(6, -4), Point2(18, 4))
            let sections = [end, mid, mid, end].enumerated().map { i, profile in
                (CADID(), profile, frame.offsetAlongNormal(by: Double(i) * 30))
            }
            let id = CADID()
            let forward = try await service.loft(sections, id: id, wallThickness: 1, rail: (rail, SketchFrame(.xz)))
            let reverse = try await service.loft(Array(sections.reversed()), id: id, wallThickness: 1, rail: (rail, SketchFrame(.xz)))
            let keys = try await service.mesh(for: forward).faceReferences
            XCTAssertEqual(Set(keys.values).count, 26)
            let middleArea = roundMiddle ? 11 * Double.pi : 36
            for solid in [forward, reverse] {
                let mesh = try await service.mesh(for: solid)
                XCTAssertEqual(Set(keys.values), Set(mesh.faceReferences.values))
                let volume = 20 * ends + 10 * cross + 30 * middleArea
                assertSolid(try await service.properties(of: solid), volume: volume, volumeAccuracy: 1e-4)
                let slice = try await service.section(of: solid, origin: SIMD3(0, 0, 45), normal: SIMD3(0, 0, 1))
                let cut = try XCTUnwrap(slice)
                XCTAssertEqual(cut.area, middleArea, accuracy: 1e-4)
                XCTAssertEqual(cut.centroid.x, 13.5, accuracy: 1e-4)
            }
        }
    }

    func testMixedGuideRailBendsAnOpenTransitionWithExactQuarterRims() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        let rectangle = try SketchDraft.rectangle(Point2(-12, -8), Point2(12, 8))
        let circle = SketchDraft.circleDraft(.zero, radius: 6)
        let sections = [(CADID(), rectangle, frame), (CADID(), circle, frame.offsetAlongNormal(by: 30))]
        let rail = SketchDraft(entities: [SketchEntity(.spline(start: Point2(6, 30), control1: Point2(20, 25),
                                                               control2: Point2(22, 5), end: Point2(12, 0)))])
        let id = CADID()
        let forward = try await service.loft(sections, id: id, wallThickness: 1, rail: (rail, SketchFrame(.xz)))
        let reverse = try await service.loft(Array(sections.reversed()), id: id, wallThickness: 1, rail: (rail, SketchFrame(.xz)))
        let original = try await service.mesh(for: forward)
        let keys = Set(original.faceReferences.values)
        XCTAssertEqual(keys.count, 10)
        // For z'(t) = 15 + 90t(1-t), the two squared weights integrate to 9.5 and the mixed weight to 5.5.
        let ends = 24.0 * 16 - 22 * 14 + 11 * Double.pi
        let cross = sqrt(2.0) * (Double.pi / 4 + 0.5) * (6 * 40 - 5 * 36)
        for solid in [forward, reverse] {
            assertSolid(try await service.properties(of: solid), volume: 9.5 * ends + 5.5 * cross, volumeAccuracy: 1e-4)
            let mesh = try await service.mesh(for: solid)
            XCTAssertEqual(Set(mesh.faceReferences.values), keys)
            XCTAssertEqual(mesh.circularEdges.count, 8)
            let slice = try await service.section(of: solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
            let cut = try XCTUnwrap(slice)
            XCTAssertEqual(cut.area, (ends + cross) / 4, accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
            XCTAssertEqual(cut.centroid.y, 0, accuracy: 1e-4)
        }
    }

    func testMixedGuideRailMatchesQuarterChordFractionAndRejectsWrongSide() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        let rectangle = try SketchDraft.rectangle(Point2(-12, -8), Point2(12, 8))
        let circle = SketchDraft.circleDraft(.zero, radius: 8 * sqrt(2))
        let sections = [(CADID(), circle, frame), (CADID(), rectangle, frame.offsetAlongNormal(by: 30))]
        let plane = SketchFrame(.xz).offsetAlongNormal(by: -4)
        func path(_ sign: Double) -> SketchDraft {
            SketchDraft(entities: [SketchEntity(.spline(start: Point2(sign * sqrt(112), 0), control1: Point2(22, 10),
                                                        control2: Point2(22, 20), end: Point2(12, 30)))])
        }
        let body = try await service.loft(sections, id: CADID(), rail: (path(1), plane))
        let expected = mixedLoftSpanVolume(width: 24, depth: 16, radius: 8 * sqrt(2), height: 30)
        assertSolid(try await service.properties(of: body), volume: expected, volumeAccuracy: 1e-4)
        let wrong = path(-1)
        try await expectGeometryFailure("Accepted a rail landing on the wrong quarter.") {
            _ = try await service.loft(sections, id: CADID(), rail: (wrong, plane))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    func testMixedLoftKeepsExactRoundStationsAndStableWallsWhenReversed() async throws {
        let service = geometry, up = SIMD3<Double>(0, 0, 1), frame = SketchFrame(.xy)
        let rectangle = alignedLoftRectangle(center: .zero, width: 60, depth: 40, angle: .pi / 7, edgeIDs: (0..<4).map { _ in CADID() })
        let circles: [(center: Point2, height: Double, radius: Double)] = [(Point2(4, -2), 18, 15), (Point2(7, 4), 36, 9)]
        var sections = [(id: CADID(), draft: rectangle, frame: frame)]
        sections += circles.map { station in
            (id: CADID(), draft: SketchDraft.circleDraft(station.center, radius: station.radius),
             frame: frame.offsetAlongNormal(by: station.height))
        }
        let id = CADID()
        let forward = try await service.loft(sections, id: id)
        let reverse = try await service.loft(Array(sections.reversed()), id: id)
        let originalMesh = try await service.mesh(for: forward)
        let originalKeys = Set(originalMesh.faceReferences.values)
        XCTAssertEqual(originalKeys.count, 10)
        let expectedVolume = mixedLoftSpanVolume(width: 60, depth: 40, radius: 15, height: 18)
            + 18 * Double.pi * (15 * 15 + 15 * 9 + 9 * 9) / 3
        for solid in [forward, reverse] {
            let properties = try await service.properties(of: solid)
            let mesh = try await service.mesh(for: solid)
            assertSolid(properties, volume: expectedVolume, volumeAccuracy: 0.002)
            XCTAssertEqual(Set(mesh.faceReferences.values), originalKeys)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            let caps = mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }
            for key in caps {
                let plane = try await service.plane(ofFace: key, on: solid)
                let (area, centroid) = try await service.measure(solid, key: key, kind: .area)
                if plane.normal.z < 0 {
                    XCTAssertEqual(area, 2_400, accuracy: 1e-6)
                    XCTAssertEqual(simd_length(centroid), 0, accuracy: 1e-7)
                } else {
                    XCTAssertEqual(area, 81 * .pi, accuracy: 1e-6)
                    assertDistance(centroid, SIMD3(7, 4, 36), accuracy: 1e-7)
                }
            }
            for station in circles {
                let center = SIMD3(station.center.x, station.center.y, station.height)
                let arcs = mesh.circularEdges.filter { simd_distance(mesh.worldPoint($0.center), center) < 1e-7 }
                XCTAssertEqual(arcs.count, 4)
                for arc in arcs {
                    XCTAssertEqual(arc.radius, station.radius, accuracy: 1e-7)
                    let (length, _) = try await service.measure(solid, key: "", kind: .length, meshOrdinal: arc.key)
                    XCTAssertEqual(length, station.radius * .pi / 2, accuracy: 1e-6)
                }
            }
            let midCircle = try await service.section(of: solid, origin: SIMD3(0, 0, 27), normal: up)
            XCTAssertEqual(try XCTUnwrap(midCircle).area, 144 * .pi, accuracy: 0.0001)
            let midTransition = try await service.section(of: solid, origin: SIMD3(0, 0, 9), normal: up)
            let mixedVolume = mixedLoftSpanVolume(width: 60, depth: 40, radius: 15, height: 18)
            let exactMidArea = (mixedVolume / 3 - 2_400 - Double.pi * 225) / 4
            XCTAssertEqual(try XCTUnwrap(midTransition).area, exactMidArea, accuracy: 0.0001)
        }
        let imported = try await roundTripSTEP(reverse, named: "Mixed Transition.step", geometry: service)
        let importedProperties = try await service.properties(of: imported)
        assertSolid(importedProperties, volume: expectedVolume, volumeAccuracy: 0.005)
        let importedMesh = try await service.mesh(for: imported)
        let outletRim = importedMesh.circularEdges.filter { simd_distance(importedMesh.worldPoint($0.center), SIMD3(7, 4, 36)) < 1e-6 }
        XCTAssertFalse(outletRim.isEmpty)
        var circumference = 0.0
        for arc in outletRim {
            XCTAssertEqual(arc.radius, 9, accuracy: 1e-6)
            let (length, _) = try await service.measure(imported, key: "", kind: .length, meshOrdinal: arc.key)
            circumference += length
        }
        XCTAssertEqual(circumference, 18 * .pi, accuracy: 1e-5)
    }

    @MainActor func testHollowMixedLoftReplaysNamedDimensionsAndPreservesItsEditableOpenEnds() async throws {
        let service = geometry, history = makeHistory(geometry: service), up = SIMD3<Double>(0, 0, 1)
        let inlet = try Feature.rectSketch(Point2(-30, -20), Point2(30, 20), name: "Rectangular Inlet")
        var outletDraft = SketchDraft()
        let circle = try outletDraft.positionedCircle(center: Point2(4, -2), radius: 15)
        let radius = try XCTUnwrap(outletDraft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)] })
        let outlet = try Feature.sketch(outletDraft, offset: 36, name: "Round Outlet", expressions: [
                                    .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("outlet_radius", unit: .mm)),
                                    .init(field: .planeOffset, formula: .init("outlet_height", unit: .mm))
                                 ])
        func parameters(radius: Int, height: Int, wall: Int) throws -> [DocumentParameter] {
            try [("outlet_radius", radius), ("outlet_height", height), ("duct_wall", wall)].map { name, length in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(length) mm", unit: .mm))
            }
        }
        try await self.edit(history) {
            $0.manifest.features = [inlet, outlet]
            $0.manifest.setParameters(try parameters(radius: 15, height: 36, wall: 2))
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.beginCommand(.loft)
        document.setLoftProfile(inlet.id, at: 0)
        document.setLoftProfile(outlet.id, at: 1)
        await document.previewAndAssert()
        let filled = try document.firstPreviewBody()
        let bottom = try await filled.planarFace(normal: -up, offset: 0, geometry: service)
        let top = try await filled.planarFace(normal: up, offset: 36, geometry: service)
        XCTAssertEqual(filled.scene.properties.volume, mixedLoftSpanVolume(width: 60, depth: 40, radius: 15, height: 36),
                       accuracy: 0.002)
        document.setLoftHollow(true)
        await document.changeAndAssertPreview { $0.amount = "duct_wall" }
        let settled = try document.firstPreviewBody()
        await document.changeAndWait { $0.amount = "15 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, outlet.id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)
        XCTAssertTrue(document.part.bodies.isEmpty)
        await document.changeAndWait { $0.amount = "duct_wall" }
        document.reverseLoftSections()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let loft = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()
        let wallKeys = Set(original.scene.mesh.faceReferences.values)
        XCTAssertTrue(Set(filled.scene.mesh.faceReferences.values).isSubset(of: wallKeys))
        XCTAssertEqual(wallKeys, Set(settled.scene.mesh.faceReferences.values))
        XCTAssertEqual(loft.inputs, [.profile(outlet.id), .profile(inlet.id)])
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")
        history.open(try await history.prepareOpen(document.part.package))
        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(original.version, top)], to: history)
        func check(_ result: PartEvaluation, radius: Double, height: Double, wall: Double) async throws {
            XCTAssertEqual(result.active, [original.id: original.version])
            assertValid(result, loft.id, witness.id)
            XCTAssertEqual(try XCTUnwrap(result.sketches[witness.id]).frame.origin.z, height, accuracy: 1e-7)
            let body = try XCTUnwrap(result.versions[original.version]), solid = body.scene.solid
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            let outside = mixedLoftSpanVolume(width: 60, depth: 40, radius: radius, height: height)
            let bore = mixedLoftSpanVolume(width: 60 - 2 * wall, depth: 40 - 2 * wall, radius: radius - wall, height: height)
            XCTAssertEqual(body.scene.properties.volume, outside - bore, accuracy: 0.002)
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), wallKeys)
            let inletArea = try await service.measure(solid, key: bottom, kind: .area).0
            let outletArea = try await service.measure(solid, key: top, kind: .area).0
            XCTAssertEqual(inletArea, 2 * wall * (100 - 2 * wall), accuracy: 1e-6)
            XCTAssertEqual(outletArea, .pi * wall * (2 * radius - wall), accuracy: 1e-6)
            let inletOpen = try await service.contains(.zero, onPlanarFace: bottom, of: solid)
            let outletOpen = try await service.contains(SIMD3(4, -2, height), onPlanarFace: top, of: solid)
            let outletWall = try await service.contains(SIMD3(4 + radius - wall / 2, -2, height), onPlanarFace: top, of: solid)
            XCTAssertFalse(inletOpen)
            XCTAssertFalse(outletOpen)
            XCTAssertTrue(outletWall)
        }
        try await check(history.current, radius: 15, height: 36, wall: 2)
        try await edit(history, checkDownstream: true) { $0.manifest.setParameters(try parameters(radius: 12, height: 42, wall: 3)) }
        try await check(history.current, radius: 12, height: 42, wall: 3)
        history.undo()
        try await check(history.current, radius: 15, height: 36, wall: 2)
        history.redo()
        try await check(history.current, radius: 12, height: 42, wall: 3)
        let reopened = try await roundTrip(history, named: "Mixed Open Loft.maccad")
        try await check(reopened, radius: 12, height: 42, wall: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == loft.id })
        XCTAssertEqual(saved.parameters, .hollowLoft(wallThickness: 3))
        XCTAssertEqual(saved.inputs, [.profile(outlet.id), .profile(inlet.id)])
        XCTAssertEqual(saved.expressions.first?.formula.text, "duct_wall")
    }

    private struct RoundedLoftStation {
        let origin: Point2
        let width: Double
        let depth: Double
        var radius: Double
        let z: Double

        static func circle(center: Point2, radius: Double, z: Double) -> Self {
            Self(origin: center - Point2(repeating: radius), width: 2 * radius, depth: 2 * radius, radius: radius, z: z)
        }

        var center: SIMD3<Double> {
            SIMD3(origin.x + width / 2, origin.y + depth / 2, z)
        }

        var isCircle: Bool { width == 2 * radius && depth == 2 * radius }

        func area(wall: Double = 0) -> Double {
            let outside = width * depth - (4 - .pi) * radius * radius
            guard wall > 0 else { return outside }
            let innerRadius = radius - wall
            let inside = (width - 2 * wall) * (depth - 2 * wall) - (4 - .pi) * innerRadius * innerRadius
            return outside - inside
        }

        func midpoint(to other: Self) -> Self {
            Self(origin: (origin + other.origin) / 2, width: (width + other.width) / 2,
                 depth: (depth + other.depth) / 2, radius: (radius + other.radius) / 2,
                 z: (z + other.z) / 2)
        }
    }

    @MainActor func testContinuousGuidePreservesBothRoundedStationsBetweenCircularPorts() async throws {
        let history = makeHistory()
        let stations: [RoundedLoftStation] = [
            .circle(center: .zero, radius: 12, z: 0),
            .init(origin: Point2(0, -10), width: 30, depth: 20, radius: 5, z: 40),
            .init(origin: Point2(-2, -8), width: 32, depth: 16, radius: 4, z: 80),
            .circle(center: .zero, radius: 12, z: 120)
        ]
        let sections = try stations.map { station -> Feature in
            if station.isCircle { return Feature.sketch(.circleDraft(radius: station.radius), offset: station.z) }
            var draft = SketchDraft()
            try draft.positionedRoundedRectangle(lowerLeft: station.origin, width: station.width,
                                                  height: station.depth, radius: station.radius)
            return Feature.sketch(draft, offset: station.z)
        }
        let rail = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(12, 0), control1: Point2(39, 40), control2: Point2(39, 80), end: Point2(12, 120)))
        ]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = sections.map(\.id)
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append(sections + [rail, loft], to: history)
        let solid = try firstBody(in: history)
        assertSolid(solid.scene.properties, volume: roundedLoftVolume(stations), volumeAccuracy: 1e-4)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 3)
            $0.inputs.swapAt(1, 2)
            $0.parameters = .hollowLoft(wallThickness: 2)
        }
        let reopened = try await roundTrip(history, named: "Shaped airway.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        assertSolid(duct.scene.properties, volume: roundedLoftVolume(stations, wall: 2), volumeAccuracy: 1e-4)
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 60), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, stations[1].midpoint(to: stations[2]).area(wall: 2), accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 32.25 - 15.5, accuracy: 1e-4)
    }

    @MainActor func testRoundedToRoundGuideRailKeepsTangentRimAndHollowPassage() async throws {
        let history = makeHistory()
        let a = RoundedLoftStation(origin: Point2(-12, -8), width: 24, depth: 16, radius: 4, z: 0)
        let b = RoundedLoftStation(origin: Point2(-6, -6), width: 12, depth: 12, radius: 6, z: 30)
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: a.origin, width: a.width, height: a.depth, radius: a.radius)
        let inlet = Feature.sketch(draft)
        let outlet = Feature.sketch(.circleDraft(radius: 6), offset: 30)
        let spline = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(22, 10),
                                           control2: Point2(20, 20), end: Point2(6, 30)))
        let rail = Feature.sketch(SketchDraft(entities: [spline]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = [inlet.id, outlet.id]
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append([inlet, outlet, rail, loft], to: history)
        let solid = try firstBody(in: history)
        assertSolid(solid.scene.properties, volume: roundedLoftVolume([a, b]), volumeAccuracy: 1e-4)
        let exterior = Set(solid.scene.mesh.faceReferences.values)
        XCTAssertEqual(exterior.count, 10)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Guided bellmouth.maccad")
        let duct = try firstBody(in: reopened)
        XCTAssertEqual(duct.id, solid.id)
        assertSolid(duct.scene.properties, volume: roundedLoftVolume([a, b], wall: 1), volumeAccuracy: 1e-4)
        XCTAssertTrue(exterior.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        for r in [3.0, 4, 5, 6] {
            XCTAssertEqual(duct.scene.mesh.circularEdges.filter { abs($0.radius - r) < 1e-6 }.count, 4)
        }
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, a.midpoint(to: b).area(wall: 1), accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.y, 0, accuracy: 1e-4)
    }

    @MainActor func testRoundedGuideRailPreservesQuarterCirclesAndHollowWallsAfterReversal() async throws {
        let history = makeHistory()
        let a = RoundedLoftStation(origin: Point2(-12, -8), width: 24, depth: 16, radius: 4, z: 0)
        let b = RoundedLoftStation(origin: Point2(-6, -5), width: 12, depth: 10, radius: 2, z: 30)
        let sections = try [a, b].map { station in
            var draft = SketchDraft()
            try draft.positionedRoundedRectangle(lowerLeft: station.origin, width: station.width,
                                                  height: station.depth, radius: station.radius)
            return Feature.sketch(draft, offset: station.z)
        }
        let spline = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(22, 10),
                                           control2: Point2(20, 20), end: Point2(6, 30)))
        let rail = Feature.sketch(SketchDraft(entities: [spline]), on: .xz)
        var command = ModelCommand(kind: .loft, amount: "")
        command.loftProfiles = sections.map(\.id)
        command.loftGuide = rail.id
        let loft = try command.feature(unit: .mm)
        try await append(sections + [rail, loft], to: history)
        let solid = try firstBody(in: history)
        assertSolid(solid.scene.properties, volume: roundedLoftVolume([a, b]), volumeAccuracy: 1e-4)
        let outer = Set(solid.scene.mesh.faceReferences.values)
        XCTAssertEqual(outer.count, 10)
        try await editFeature(loft.id, in: history) {
            $0.inputs.swapAt(0, 1)
            $0.parameters = .hollowLoft(wallThickness: 1)
        }
        let reopened = try await roundTrip(history, named: "Guided rounded duct.maccad")
        let duct = try firstBody(in: reopened)
        assertSolid(duct.scene.properties, volume: roundedLoftVolume([a, b], wall: 1), volumeAccuracy: 1e-4)
        XCTAssertTrue(outer.isSubset(of: Set(duct.scene.mesh.faceReferences.values)))
        let arcs = duct.scene.mesh.circularEdges
        XCTAssertEqual(arcs.count, 16)
        for r in [1.0, 2, 3, 4] {
            XCTAssertEqual(arcs.filter { abs($0.radius - r) < 1e-6 }.count, 4)
        }
        let section = try await geometry.section(of: duct.scene.solid, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, a.midpoint(to: b).area(wall: 1), accuracy: 1e-4)
        XCTAssertEqual(cut.centroid.x, 9, accuracy: 1e-4)
    }

    func testRoundedGuideRailAcceptsMatchingArcAnglesAndRejectsChord() async throws {
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: Point2(-13, -7), width: 26, height: 14, radius: 5)
        let sections = [(CADID(), draft, SketchFrame(.xy)), (CADID(), draft, SketchFrame(.xy).offsetAlongNormal(by: 30))]
        let frame = SketchFrame(.xz).offsetAlongNormal(by: -5)
        let service = geometry
        func spline(_ x: Double) -> SketchDraft {
            SketchDraft(entities: [SketchEntity(.spline(start: Point2(12, 0), control1: Point2(24, 10),
                                                        control2: Point2(24, 20), end: Point2(x, 30)))])
        }
        let body = try await service.loft(sections, id: CADID(), rail: (spline(12), frame))
        let cut = try await service.section(of: body, origin: SIMD3(0, 0, 15), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(cut).centroid.x, 9, accuracy: 1e-4)
        let chord = spline(4)
        try await expectGeometryFailure("Accepted an endpoint on the hidden portion of a corner circle.") {
            _ = try await service.loft(sections, id: CADID(), rail: (chord, frame))
        } verify: { failure in XCTAssertEqual(failure.fields, [.path]) }
    }

    private func roundedLoftVolume(_ stations: [RoundedLoftStation], wall: Double = 0) -> Double {
        zip(stations, stations.dropFirst()).reduce(0) { sum, pair in
            let (a, b) = pair
            let mid = a.midpoint(to: b)
            return sum + abs(b.z - a.z) * (a.area(wall: wall) + 4 * mid.area(wall: wall) + b.area(wall: wall)) / 6
        }
    }

    @MainActor func testRoundedLoftKeepsExactRimsAndNamedWallsThroughReversalAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let up = SIMD3<Double>(0, 0, 1)
        let stations: [RoundedLoftStation] = [.init(origin: Point2(-30, -20), width: 60, depth: 40, radius: 8, z: 0),
            .init(origin: Point2(-18, -16), width: 44, depth: 32, radius: 6, z: 18),
            .init(origin: Point2(-11, -8), width: 32, depth: 24, radius: 5, z: 36)
        ]
        let sections = try stations.enumerated().map { index, station in
            var draft = SketchDraft()
            let dimensions = try draft.positionedRoundedRectangle(lowerLeft: station.origin, width: station.width,
                                                                   height: station.depth, radius: station.radius)
            let expressions: [FeatureExpression] = if index == stations.count - 1 {
                try [.init(field: .sketchDimension(.scalar(dimensions.radius)), formula: .init("outlet_radius", unit: .mm))]
            } else { [] }
            return Feature.sketch(draft, offset: station.z, name: "Rounded Section \(index + 1)", expressions: expressions)
        }
        func parameters(radius: Int, wall: Int) throws -> [DocumentParameter] {
            try [("outlet_radius", radius), ("duct_wall", wall)].map { name, dimension in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(dimension) mm", unit: .mm))
            }
        }
        func checkRims(_ body: EvaluatedBody, stations: [RoundedLoftStation], wall: Double? = nil) async throws {
            let mesh = body.scene.mesh
            for station in stations {
                let rims = mesh.circularEdges.filter { abs(mesh.worldPoint($0.center).z - station.z) < 1e-7 }
                let radii = wall.map { [station.radius, station.radius - $0] } ?? [station.radius]
                XCTAssertEqual(rims.count, 4 * radii.count)
                for radius in radii {
                    let matching = rims.filter { abs($0.radius - radius) < 1e-7 }
                    XCTAssertEqual(matching.count, 4)
                    for arc in matching {
                        let (length, _) = try await service.measure(body.scene.solid, key: "", kind: .length, meshOrdinal: arc.key)
                        XCTAssertEqual(length, radius * .pi / 2, accuracy: 1e-6)
                    }
                }
            }
        }
        try await edit(history) { $0.manifest.features = sections; $0.manifest.setParameters(try parameters(radius: 5, wall: 2)) }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.beginCommand(.loft)
        document.setLoftProfile(sections[0].id, at: 0)
        document.setLoftProfile(sections[2].id, at: 1)
        document.addLoftSection()
        document.setLoftProfile(sections[1].id, at: 1)
        await document.previewAndAssert()
        let filled = try document.firstPreviewBody()
        XCTAssertEqual(filled.scene.properties.volume, roundedLoftVolume(stations), accuracy: 0.01)
        try await checkRims(filled, stations: stations)
        let bottom = try await filled.planarFace(normal: -up, offset: stations[0].z, geometry: service)
        let top = try await filled.planarFace(normal: up, offset: stations[2].z, geometry: service)
        document.setLoftHollow(true)
        await document.changeAndAssertPreview { $0.amount = "duct_wall" }
        let acceptedPreview = try document.firstPreviewBody()
        let wallKeys = Set(acceptedPreview.scene.mesh.faceReferences.values)
        XCTAssertEqual(wallKeys.count, 34)
        XCTAssertTrue(Set(filled.scene.mesh.faceReferences.values).isSubset(of: wallKeys))
        await document.changeAndWait { $0.amount = "5 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sections[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === acceptedPreview.scene.solid)
        XCTAssertTrue(document.part.bodies.isEmpty)
        await document.changeAndWait { $0.amount = "duct_wall" }
        document.reverseLoftSections()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let loft = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()
        XCTAssertEqual(loft.inputs, sections.reversed().map { .profile($0.id) })
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")
        history.open(try await history.prepareOpen(document.part.package))
        let supportedFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: supportedFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(original.version, top)], to: history)
        func check(_ part: PartEvaluation, radius: Double, wall: Double) async throws {
            var expected = stations
            expected[2].radius = radius
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            let body = try XCTUnwrap(part.versions[original.version])
            assertSolid(body.scene.properties, volume: roundedLoftVolume(expected, wall: wall), volumeAccuracy: 0.01)
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), wallKeys)
            try await checkRims(body, stations: expected, wall: wall)
            let solid = body.scene.solid
            for (key, index, normal) in [(bottom, 0, -up), (top, 2, up)] {
                let station = expected[index]
                let plane = try await service.plane(ofFace: key, on: solid)
                assertDistance(plane.normal, normal, accuracy: 1e-8)
                let (area, centroid) = try await service.measure(solid, key: key, kind: .area)
                XCTAssertEqual(area, station.area(wall: wall), accuracy: 1e-6)
                assertDistance(centroid, station.center, accuracy: 1e-7)
                let coversCenter = try await service.contains(station.center, onPlanarFace: key, of: solid)
                let coversWall = try await service.contains(station.center + SIMD3((station.width - wall) / 2, 0, 0),
                                                            onPlanarFace: key, of: solid)
                XCTAssertFalse(coversCenter)
                XCTAssertTrue(coversWall)
            }
        }
        try await check(history.current, radius: 5, wall: 2)
        try await setParameters(try parameters(radius: 7, wall: 3), in: history, checkDownstream: true)
        try await check(history.current, radius: 7, wall: 3)
        history.undo()
        try await check(history.current, radius: 5, wall: 2)
        history.redo()
        let reopened = try await roundTrip(history, named: "Rounded Transition.maccad")
        try await check(reopened, radius: 7, wall: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == loft.id })
        XCTAssertEqual(saved.parameters, .hollowLoft(wallThickness: 3))
        XCTAssertEqual(saved.inputs, loft.inputs)
        XCTAssertEqual(saved.expressions.first?.formula.text, "duct_wall")
    }

    @MainActor func testRoundToRoundedLoftKeepsExactSectionsAndReplaysAnEditableOpenTransition() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let up = SIMD3<Double>(0, 0, 1)
        let defaultStations: [RoundedLoftStation] = [.circle(center: .zero, radius: 12, z: 0),
            .circle(center: Point2(1, 1), radius: 11, z: 8),
            .init(origin: Point2(-15, -15), width: 36, depth: 26, radius: 4, z: 24),
            .circle(center: Point2(6, 2), radius: 10, z: 42)
        ]
        let sections = try defaultStations.enumerated().map { index, station in
            var draft = SketchDraft(), expressions: [FeatureExpression] = []
            if station.isCircle {
                let center = Point2(station.center.x, station.center.y)
                let circle = try draft.positionedCircle(center: center, radius: station.radius)
                if index == 3 {
                    let radius = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs == [.init(circle, .entity)] })
                    expressions = try [.init(field: .sketchDimension(.scalar(radius.id)), formula: .init("outlet_radius", unit: .mm)),
                        .init(field: .planeOffset, formula: .init("outlet_height", unit: .mm))
                    ]
                }
            } else {
                let dims = try draft.positionedRoundedRectangle(lowerLeft: station.origin, width: station.width,
                                                               height: station.depth, radius: station.radius)
                expressions = try [.init(field: .sketchDimension(.scalar(dims.radius)), formula: .init("corner_radius", unit: .mm))]
            }
            return Feature.sketch(draft, offset: station.z, name: "Transition Section \(index + 1)", expressions: expressions)
        }
        func parameters(corner: Int, outlet: Int, height: Int, wall: Int) throws -> [DocumentParameter] {
            try [("corner_radius", corner), ("outlet_radius", outlet), ("outlet_height", height), ("duct_wall", wall)].map { name, value in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }
        func checkGeometry(_ body: EvaluatedBody, stations: [RoundedLoftStation], wall: Double = 0) async throws {
            let mesh = body.scene.mesh
            assertSolid(body.scene.properties, volume: roundedLoftVolume(stations, wall: wall), volumeAccuracy: 0.005)
            // The two circle-to-rounded spans have four planar side walls
            // apiece, with the two end faces added independently.
            XCTAssertEqual(mesh.planarFaceKeys.count, wall == 0 ? 10 : 18)
            for station in stations {
                let rims = mesh.circularEdges.filter { abs(mesh.worldPoint($0.center).z - station.z) < 1e-7 }
                let radii = wall > 0 ? [station.radius, station.radius - wall] : [station.radius]
                XCTAssertEqual(rims.count, 4 * radii.count)
                for radius in radii {
                    let matching = rims.filter { abs($0.radius - radius) < 1e-7 }
                    XCTAssertEqual(matching.count, 4)
                    for arc in matching {
                        let center = mesh.worldPoint(arc.center)
                        if station.isCircle {
                            assertDistance(center, station.center, accuracy: 1e-7)
                        } else {
                            XCTAssertEqual(abs(center.x - station.center.x), station.width / 2 - station.radius, accuracy: 1e-7)
                            XCTAssertEqual(abs(center.y - station.center.y), station.depth / 2 - station.radius, accuracy: 1e-7)
                        }
                        let (length, _) = try await service.measure(body.scene.solid, key: "", kind: .length, meshOrdinal: arc.key)
                        XCTAssertEqual(length, radius * .pi / 2, accuracy: 1e-6)
                    }
                }
            }
            for (first, last) in zip(stations, stations.dropFirst()) {
                let mid = first.midpoint(to: last)
                let cut = try await service.section(of: body.scene.solid, origin: mid.center, normal: up)
                XCTAssertEqual(try XCTUnwrap(cut).area, mid.area(wall: wall), accuracy: 0.001)
            }
        }
        try await edit(history) {
            $0.manifest.features = sections
            $0.manifest.setParameters(try parameters(corner: 4, outlet: 10, height: 42, wall: 2))
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.beginCommand(.loft)
        document.setLoftProfile(sections[0].id, at: 0)
        document.setLoftProfile(sections[3].id, at: 1)
        for index in 1...2 { document.addLoftSection(); document.setLoftProfile(sections[index].id, at: index) }
        await document.previewAndAssert()
        let solid = try document.firstPreviewBody()
        try await checkGeometry(solid, stations: defaultStations)
        let inlet = try await solid.planarFace(normal: -up, offset: 0, geometry: service)
        let outlet = try await solid.planarFace(normal: up, offset: 42, geometry: service)
        document.setLoftHollow(true)
        await document.changeAndAssertPreview { $0.amount = "duct_wall" }
        let hollow = try document.firstPreviewBody()
        try await checkGeometry(hollow, stations: defaultStations, wall: 2)
        XCTAssertTrue(Set(solid.scene.mesh.faceReferences.values).isSubset(of: Set(hollow.scene.mesh.faceReferences.values)))
        await document.changeAndWait { $0.amount = "4 mm" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sections[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === hollow.scene.solid)
        await document.changeAndApply { $0.amount = "duct_wall" }
        let original = try document.firstBody(), faceKeys = Set(original.scene.mesh.faceReferences.values)
        let edgeKeys = Set(original.scene.mesh.edgeReferences.values)
        document.editSelected()
        document.reverseLoftSections()
        await document.applyAndWait()
        let loft = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(loft.inputs, sections.reversed().map { .profile($0.id) })
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")
        history.open(try await history.prepareOpen(document.part.package))
        let reversed = try XCTUnwrap(history.current.versions[original.version])
        let capFrame = try await service.frame(of: outlet, on: reversed.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(original.version, outlet)], to: history)
        func check(_ part: PartEvaluation, stations: [RoundedLoftStation], wall: Double) async throws -> EvaluatedBody {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, stations[3].z, accuracy: 1e-7)
            let body = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), faceKeys)
            XCTAssertEqual(Set(body.scene.mesh.edgeReferences.values), edgeKeys)
            try await checkGeometry(body, stations: stations, wall: wall)
            for (key, station) in [(inlet, stations[0]), (outlet, stations[3])] {
                let (area, centroid) = try await service.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, station.area(wall: wall), accuracy: 1e-6)
                assertDistance(centroid, station.center, accuracy: 1e-7)
                let coversCenter = try await service.contains(station.center, onPlanarFace: key, of: body.scene.solid)
                let coversWall = try await service.contains(station.center + SIMD3(station.radius - wall / 2, 0, 0),
                                                            onPlanarFace: key, of: body.scene.solid)
                XCTAssertFalse(coversCenter)
                XCTAssertTrue(coversWall)
            }
            return body
        }
        _ = try await check(history.current, stations: defaultStations, wall: 2)
        try await setParameters(try parameters(corner: 6, outlet: 14, height: 48, wall: 3), in: history, checkDownstream: true)
        var newStations = defaultStations
        newStations[2].radius = 6
        newStations[3] = .circle(center: Point2(6, 2), radius: 14, z: 48)
        _ = try await check(history.current, stations: newStations, wall: 3)
        history.undo()
        _ = try await check(history.current, stations: defaultStations, wall: 2)
        history.redo()
        let scratch = try temporaryFolder()
        let reopened = try await roundTrip(history, in: scratch, named: "Round to Rounded.maccad")
        let body = try await check(reopened, stations: newStations, wall: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == loft.id })
        XCTAssertEqual(saved.inputs, loft.inputs)
        XCTAssertEqual(saved.parameters, .hollowLoft(wallThickness: 3))
        XCTAssertEqual(saved.expressions, loft.expressions)
        let imported = try await roundTripSTEP(body.scene.solid, in: scratch, named: "Round to Rounded.step", geometry: service)
        let properties = try await service.properties(of: imported)
        assertSolid(properties, volume: roundedLoftVolume(newStations, wall: 3), volumeAccuracy: 0.005)
        let importedMesh = try await service.mesh(for: imported)
        let outletCenter = newStations[3].center
        for radius in [11.0, 14.0] {
            let rims = importedMesh.circularEdges.filter {
                simd_distance(importedMesh.worldPoint($0.center), outletCenter) < 1e-6 && abs($0.radius - radius) < 1e-6
            }
            var circumference = 0.0
            for rim in rims {
                let (length, _) = try await service.measure(imported, key: "", kind: .length, meshOrdinal: rim.key)
                circumference += length
            }
            XCTAssertEqual(circumference, 2 * .pi * radius, accuracy: 1e-5)
        }
    }

    func testEightRoundedLoftStationsMixCirclesAndReportInvalidSections() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        var draft = SketchDraft()
        try draft.positionedRoundedRectangle(lowerLeft: Point2(-12, -8), width: 24, height: 16, radius: 3)
        let sections = (0..<8).map { index in (id: CADID(), draft: draft, frame: frame.offsetAlongNormal(by: 4 * Double(index))) }
        let id = CADID()
        let solid = try await service.loft(sections, id: id)
        let properties = try await service.properties(of: solid)
        let mesh = try await service.mesh(for: solid)
        assertSolid(properties, volume: 28 * (384 - (4 - Double.pi) * 9), volumeAccuracy: 0.001)
        XCTAssertEqual(Set(mesh.faceReferences.values).count, 58)
        XCTAssertEqual(mesh.circularEdges.count, 32)
        let circleIndices: Set = [0, 3, 4, 7]
        var roundAndRounded = sections
        for index in circleIndices { roundAndRounded[index].draft = SketchDraft.circleDraft(.zero, radius: 6) }
        let blend = try await service.loft(Array(roundAndRounded.reversed()), id: id)
        let blendProperties = try await service.properties(of: blend)
        let stations: [RoundedLoftStation] = sections.indices.map { index in
            let z = 4 * Double(index)
            return circleIndices.contains(index) ? .circle(center: .zero, radius: 6, z: z)
                : .init(origin: Point2(-12, -8), width: 24, depth: 16, radius: 3, z: z)
        }
        assertSolid(blendProperties, volume: roundedLoftVolume(stations), volumeAccuracy: 0.001)
        var mixed = sections
        mixed[4].draft = try SketchDraft.rectangle(Point2(-12, -8), Point2(12, 8))
        try await expectGeometryFailure("Accepted a sharp rectangle in a rounded-rectangle loft.") {
            _ = try await service.loft(mixed, id: id)
        } verify: { failure in XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.profile]); XCTAssertEqual(failure.inputIndex, 4) }
        var invalid = sections
        let corner = try XCTUnwrap(draft.entities.firstIndex { $0.curve.kind == .arc })
        if case .arc(let center, let radius, let startAngle, _) = invalid[4].draft.entities[corner].curve {
            invalid[4].draft.entities[corner].curve = .arc(center: center, radius: radius, startAngle: startAngle, sweep: .pi / 3)
        }
        try await expectGeometryFailure("Accepted a corner with the wrong sweep and an open join.") {
            _ = try await service.loft(invalid, id: id)
        } verify: { failure in XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.profile]); XCTAssertEqual(failure.inputIndex, 4) }
    }

    @MainActor func testOffsetCircularLoftKeepsExactRimsAndSupportsThroughCenterEditAndExchange() async throws {
        struct Station {
            let center: Point2
            let height: Double
            let radius: Double
            var worldCenter: SIMD3<Double> { SIMD3(center.x, center.y, height) }
            func sketch(circleID: CADID) -> Feature.Parameters {
                let circle = SketchEntity(.circle(center: center, radius: radius), id: circleID)
                return .sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: [circle]), planeOffset: height))
            }
        }
        let history = makeHistory()
        let initial = [Station(center: Point2(14, -6), height: 23, radius: 3), Station(center: Point2(7, -3), height: 15, radius: 3),
                       Station(center: Point2(7, -3), height: 7, radius: 5),
                       Station(center: Point2(-3, 4), height: 0, radius: 8)]
        let circleIDs = initial.map { _ in CADID() }
        let sketches = zip(initial, circleIDs).map { station, id in Feature(station.sketch(circleID: id), inputs: [.datum(.xy)]) }
        let loft = Feature(.loft, inputs: sketches.map { .profile($0.id) })
        try await append(sketches + [loft], to: history)
        let original = try firstBody(in: history)
        func rim(at station: Station, in mesh: DisplayMesh, accuracy: Double = 1e-8) throws -> DisplayMesh.CircularEdge {
            try XCTUnwrap(mesh.circularEdges.first { simd_distance(mesh.worldPoint($0.center), station.worldCenter) < accuracy })
        }
        let originalRimKeys = try initial.map { station in
            let mesh = original.scene.mesh, circle = try rim(at: station, in: mesh)
            return try XCTUnwrap(mesh.edgeReferences[circle.key])
        }
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await original.planarFace(normal: up, offset: 23, geometry: geometry)
        let bottom = try await original.planarFace(normal: -up, offset: 0, geometry: geometry)
        let capFrame = try await geometry.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, top)], to: history)
        func expectedVolume(_ stations: [Station]) -> Double {
            zip(stations, stations.dropFirst()).reduce(0) { volume, pair in
                let (first, second) = pair
                let a = first.radius, b = second.radius
                return volume + .pi * abs(second.height - first.height) * (a * a + a * b + b * b) / 3
            }
        }
        func check(_ part: PartEvaluation, stations: [Station]) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, loft.id, witness.id)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let body = try XCTUnwrap(part.versions[original.version]), solid = body.scene.solid, mesh = body.scene.mesh
            XCTAssertEqual(body.scene.properties.volume, expectedVolume(stations), accuracy: 1e-6)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(Set(mesh.faceReferences.values), Set(original.scene.mesh.faceReferences.values))
            XCTAssertEqual(mesh.circularEdges.count, stations.count)
            XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, stations.count - 1)
            for (station, originalKey) in zip(stations, originalRimKeys) {
                let circle = try rim(at: station, in: mesh), key = try XCTUnwrap(mesh.edgeReferences[circle.key])
                XCTAssertEqual(key, originalKey)
                XCTAssertNotEqual(mesh.edges.first { $0.key == circle.key }?.role, .seam)
                let diameter = try await geometry.diameter(of: solid, key: key, source: .edge)
                XCTAssertEqual(diameter, 2 * station.radius, accuracy: 1e-8)
            }
            for (key, station, normal) in [(top, stations[0], up), (bottom, stations[3], -up)] {
                let plane = try await geometry.plane(ofFace: key, on: solid)
                assertDistance(plane.normal, normal, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(plane.origin - station.worldCenter, normal), 0, accuracy: 1e-8)
                let (area, center) = try await geometry.measure(solid, key: key, kind: .area)
                XCTAssertEqual(area, .pi * station.radius * station.radius, accuracy: 1e-7)
                assertDistance(center, station.worldCenter, accuracy: 1e-8)
            }
            let section = try await geometry.section(of: solid, origin: SIMD3(0, 0, 3.5), normal: up)
            XCTAssertEqual(try XCTUnwrap(section).area, .pi * 6.5 * 6.5, accuracy: 1e-5)
        }
        try await check(history.current, stations: initial)
        var changed = initial
        changed[0] = Station(center: initial[1].center, height: initial[0].height, radius: 4)
        try await editFeature(sketches[0].id, in: history, checkDownstream: true) { $0.parameters = changed[0].sketch(circleID: circleIDs[0]) }
        try await check(history.current, stations: changed)
        history.undo()
        try await check(history.current, stations: initial)
        history.redo()
        try await editFeature(loft.id, in: history, checkDownstream: true) { $0.inputs.reverse() }
        let directory = try temporaryFolder()
        let reopened = try await roundTrip(history, in: directory, named: "Eccentric Loft.maccad")
        try await check(reopened, stations: changed)
        let solid = try XCTUnwrap(reopened.versions[original.version]).scene.solid
        let imported = try await roundTripSTEP(solid, in: directory, named: "Eccentric Loft.step")
        let importedProperties = try await geometry.properties(of: imported)
        assertSolid(importedProperties, volume: expectedVolume(changed), volumeAccuracy: 1e-6)
        let importedMesh = try await geometry.mesh(for: imported)
        XCTAssertEqual(importedMesh.edges.filter { $0.role == .seam }.count, changed.count - 1)
        for station in changed {
            let circle = try rim(at: station, in: importedMesh, accuracy: 1e-7)
            XCTAssertEqual(circle.radius, station.radius, accuracy: 1e-7)
        }
    }

    @MainActor func testOffsetCircularLoftHandlesShallowTravelAndExactEnvelope() async throws {
        func section(_ x: Double, _ y: Double, _ z: Double, radius: Double)
            -> (id: CADID, draft: SketchDraft, frame: SketchFrame) {
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(x, y), radius: radius))])
            let frame = SketchFrame(.xy).offsetAlongNormal(by: z)
            return (CADID(), draft, frame)
        }
        let shallow = try await geometry.loft([section(40_000, 79_900, 48_000, radius: 100),
            section(20_000, 50_100, 48_000.01, radius: 20)
        ], id: CADID())
        let shallowProperties = try await geometry.properties(of: shallow)
        let depth = 48_000.01 - 48_000.0, expectedVolume = Double.pi * depth * 12_400 / 3
        XCTAssertEqual(shallowProperties.volume, expectedVolume, accuracy: 1e-6)
        let imported = try await roundTripSTEP(shallow, named: "Shallow Eccentric Loft.step")
        let importedProperties = try await geometry.properties(of: imported)
        assertSolidDistance(importedProperties, volume: expectedVolume, min: shallowProperties.minimum, max: shallowProperties.maximum, volumeAccuracy: 1e-6, boundsAccuracy: 1e-6)
        let pose = RigidTransform(rotation: SIMD3(0.15, 0.37, -0.19), translation: SIMD3(-10_000, -60_000, -40_000))
        let moved = try await geometry.transform(imported, by: pose)
        let movedProperties = try await geometry.properties(of: moved)
        assertSolid(movedProperties, volume: expectedVolume, volumeAccuracy: 1e-6)
        let end = section(99_990, 0, 1, radius: 4)
        let touching = try await geometry.loft([section(99_998, 0, 0, radius: 2), end], id: CADID())
        let touchingProperties = try await geometry.properties(of: touching)
        XCTAssertEqual(touchingProperties.maximum.x, 100_000)
        XCTAssertEqual(touchingProperties.volume, .pi * 28 / 3, accuracy: 1e-7)
        try await assertGeometryFailure("The start rim extends past the modeling envelope.") {
            _ = try await geometry.loft([section(99_998.000001, 0, 0, radius: 2), end], id: CADID())
        } verify: { failure in
            XCTAssertEqual(failure.kind, .invalidShape)
            XCTAssertEqual(failure.message, "The shape exceeds the modeling envelope.")
        }
    }

    @MainActor func testTrimmedOffsetCircularLoftMeasuresActualVolumeAfterSTEPImport() async throws {
        let frame = SketchFrame(.xy), height = 14.0, startRadius = 10.0, endRadius = 7.0
        let start = SketchDraft.circleDraft(.zero, radius: startRadius)
        let end = SketchDraft(entities: [SketchEntity(.circle(center: Point2(6, 0), radius: endRadius))])
        let loft = try await geometry.loft([(CADID(), start, frame), (CADID(), end, frame.offsetAlongNormal(by: height))], id: CADID())
        // Opening only the positive-Y half between two planes leaves both cap rims intact.
        let openingStart = 4.0, openingHeight = 6.0, opening = try SketchDraft.rectangle(Point2(-20, 0), Point2(25, 20))
        let tools = try await geometry.extrude(opening, frame: frame, start: openingStart, distance: openingHeight)
        let tool = try XCTUnwrap(tools.first?.solid)
        let trimmed = try await geometry.cut(loft, with: [tool])
        func radius(at z: Double) -> Double { startRadius + (endRadius - startRadius) * z / height }
        func volume(depth: Double, from a: Double, to b: Double) -> Double { .pi * depth * (a * a + a * b + b * b) / 3 }
        let fullVolume = volume(depth: height, from: startRadius, to: endRadius)
        let openingVolume = volume(depth: openingHeight, from: radius(at: openingStart), to: radius(at: openingStart + openingHeight)) / 2
        let expectedVolume = fullVolume - openingVolume
        let trimmedProperties = try await geometry.properties(of: trimmed)
        assertSolid(trimmedProperties, volume: expectedVolume, volumeAccuracy: 1e-6)
        let imported = try await roundTripSTEP(trimmed, named: "Trimmed Eccentric Loft.step")
        let importedProperties = try await geometry.properties(of: imported)
        assertSolid(importedProperties, volume: expectedVolume, volumeAccuracy: 1e-6)
        let mesh = try await geometry.mesh(for: imported)
        for (z, expectedRadius) in [(0.0, startRadius), (height, endRadius)] {
            let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - z) < 1e-8 })
            XCTAssertEqual(rim.radius, expectedRadius, accuracy: 1e-8)
        }
    }

    @MainActor func testLoftRejectsInvalidSectionEditsWithoutReplacingTheCommittedSolid() async throws {
        let history = makeHistory()
        func circle(_ height: Double, datum: DatumPlane = .xy) -> Feature {
            let draft = SketchDraft.circleDraft(.zero, radius: 4)
            return Feature(.sketch(.init(frame: SketchFrame(datum), draft: draft, planeOffset: height)), inputs: [.datum(datum)])
        }
        let base = circle(0), middle = circle(5), top = circle(10), coincident = circle(0)
        let tilted = circle(10, datum: .xz), corners = [Point2.zero, Point2(8, 0), Point2(4, 5)]
        let triangle = SketchDraft(entities: corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]))
        })
        let unsupported = Feature.sketch(triangle, offset: 10)
        let loft = Feature(.loft, inputs: [.profile(base.id), .profile(top.id)])
        for feature in [base, middle, top, coincident, tilted, unsupported, loft] { try await append(feature, to: history) }
        let original = history.current.package.manifest, body = try firstBody(in: history)
        let loftIndex = try XCTUnwrap(original.features.firstIndex { $0.id == loft.id })
        let invalidSections: [(label: String, features: [Feature])] = [("one section", [base]), ("duplicate section", [base, base]),
            ("coincident planes", [base, coincident]),
            ("nonparallel planes", [base, tilted]),
            ("unsupported triangle section", [base, unsupported]),
            ("backtracking section order", [base, top, middle])
        ]
        for test in invalidSections {
            var edit = history.current.package
            edit.manifest.features[loftIndex].inputs = test.features.map { .profile($0.id) }
            try await assertGeometryFailure("Accepted \(test.label).") {
                _ = try await history.prepare(edit, editing: loft.id)
            } verify: { failure in XCTAssertEqual(failure.fields, [.profile], test.label) }
            XCTAssertEqual(history.current.package.manifest, original, test.label)
            XCTAssertEqual(history.current.active[body.id], body.version, test.label)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid, test.label)
        }
    }

    @MainActor func testSweepBuildsExactStraightAndTangentSolidsFromReversedSegments() async throws {
        let history = makeHistory(), section = sweepSection(), segments = sweepElbow(), path = sweepPath(segments)
        try await append([section, path], to: history)
        let inputs: [FeatureInput] = [.profile(section.id), .profile(path.id)]
        let straight = try SweepParameters(pathEntityIds: [segments[0].id])
        let (cylinder, sweep) = try await addBody(.sweep(straight), inputs: inputs, to: history)
        let circleArea = 9 * Double.pi
        assertSolid(cylinder.scene.properties, volume: circleArea * 12, volumeAccuracy: 1e-7)
        XCTAssertEqual(cylinder.scene.properties.minimum.x, 0, accuracy: 1e-8)
        XCTAssertEqual(cylinder.scene.properties.maximum.x, 12, accuracy: 1e-8)
        let route = try SweepParameters(pathEntityIds: segments.map(\.id))
        try await editFeature(sweep.id, in: history) { $0.parameters = .sweep(route) }
        let elbow = try firstBody(in: history)
        XCTAssertEqual(elbow.version, cylinder.version)
        XCTAssertEqual(elbow.scene.properties.solidCount, 1)
        let pathLength = 27 + 10 * Double.pi
        XCTAssertEqual(elbow.scene.properties.volume, circleArea * pathLength, accuracy: 1e-7)
        XCTAssertEqual(Set(elbow.scene.mesh.faceKeys).count, 5)
        XCTAssertEqual(elbow.scene.mesh.planarFaceKeys.count, 2)
        let diagonal = 20 / sqrt(2.0), bendCenter = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let planeNormal = simd_normalize(SIMD3<Double>(1, 1, 0))
        let slice = try await geometry.section(of: elbow.scene.solid, origin: bendCenter, normal: planeNormal)
        XCTAssertEqual(try XCTUnwrap(slice).area, circleArea, accuracy: 1e-6)
        let joint = SIMD3<Double>(12, 0, 0)
        let rim = try XCTUnwrap(elbow.scene.mesh.circularEdges.first {
            simd_distance(elbow.scene.mesh.worldPoint($0.center), joint) < 1e-8
        })
        XCTAssertEqual(rim.radius, 3, accuracy: 1e-8)
        XCTAssertNotNil(elbow.scene.mesh.edgeReferences[rim.key])
    }

    @MainActor func testPolygonSweepOffsetsEveryFlatThroughABendAndReopens() async throws {
        let service = geometry, history = makeHistory(geometry: service), segments = sweepElbow()
        let path = sweepPath(segments), support = FeatureInput.pathNormal(path.id, segments[0].id, .end)
        let frame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .end, in: SketchFrame(.xy))
        var draft = SketchDraft(coordinateSpace: .planarFace)
        try draft.positionedRegularPolygon(center: .zero, radius: 6, sides: 6, orientation: .flatBottom)
        let section = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [support])
        let sweep = Feature(.sweep(try .init(pathEntityIds: segments.map(\.id), wallThickness: 1)),
                            inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let body = try firstBody(in: history)
        let flat = 6 * cos(Double.pi / 6), area = 6 * tan(Double.pi / 6) * (2 * flat - 1)
        assertSolid(body.scene.properties, volume: area * (27 + 10 * .pi), volumeAccuracy: 1e-6)
        let diagonal = 20 / sqrt(2.0), bend = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let cut = try await service.section(of: body.scene.solid, origin: bend, normal: simd_normalize(SIMD3(1, 1, 0)))
        XCTAssertEqual(try XCTUnwrap(cut).area, area, accuracy: 1e-6)
        let again = try await roundTrip(history, in: temporaryFolder(), named: "Hex Elbow.maccad")
        let mesh = try XCTUnwrap(again.versions[body.version]).scene.mesh
        XCTAssertEqual(Set(mesh.faceReferences.values), Set(body.scene.mesh.faceReferences.values))
        XCTAssertEqual(Set(mesh.faceReferences.values).count, 38)
    }

    func testUnequalPolygonSweepAccountsForTheMaterialCentroidOnBothSidesOfABend() async throws {
        let route = SketchEntity(.circle(center: .zero, radius: 20))
        let frame = SketchFrame(.xz), path = SketchFrame(.xy)
        let wall = try SweepParameters(pathEntityIds: [route.id], wallThickness: 1)
        let solid = try SweepParameters(pathEntityIds: [route.id])
        for sign in [-1.0, 1.0] {
            let a = 20 - 3 * sign, b = 20 + 3 * sign
            let draft = SketchDraft.polygon([Point2(a, -7), Point2(b, -3), Point2(b, 3), Point2(a, 7)])
            let shuffled = [0, 2, 1, 3].map { draft.entities[$0] }
            let shape = try XCTUnwrap(SweepParameters.sectionProfile(in: .init(entities: shuffled)))
            XCTAssertEqual(shape.center, Point2(20, 0))
            // Across the six mm width the height is 10 − sign × 4x/3.
            // Its first moment about the route is −sign × 24 mm³.
            let outer = try await geometry.sweep(shuffled, frame: frame, path: [route], pathFrame: path,
                                                 parameters: solid, id: CADID())
            let filled = try await geometry.properties(of: outer)
            XCTAssertEqual(filled.volume, 2 * .pi * (20 * 60 - sign * 24), accuracy: 1e-5)
            let duct = try await geometry.sweep(shuffled, frame: frame, path: [route], pathFrame: path,
                                                parameters: wall, id: CADID())
            let shell = try await geometry.properties(of: duct)
            let boreArea = 4 * (10 - 2 * sqrt(13.0) / 3)
            let removed = 2 * Double.pi * (20 * boreArea - sign * 64 / 9)
            XCTAssertEqual(shell.volume, filled.volume - removed, accuracy: 1e-5)
        }
        let crossed = SketchDraft.polygon([Point2(17, -7), Point2(23, 3), Point2(17, 7), Point2(23, -3)])
        XCTAssertNil(SweepParameters.sectionProfile(in: crossed))
        let notch = SketchDraft.polygon([Point2(0, 0), Point2(4, 0), Point2(1, 1), Point2(0, 4)])
        XCTAssertNil(SweepParameters.sectionProfile(in: notch))
    }

    func testAsymmetricDuctFollowsASplineWithVariableCurvature() async throws {
        let profile = SketchDraft.polygon([Point2(-3, -7), Point2(3, -3), Point2(3, 3), Point2(-3, 7)])
        // The degree-elevated parabola has an analytic length and total turn.
        let curve = SketchEntity(.spline(start: .zero, control1: Point2(12, 0),
                                         control2: Point2(24, 4), end: Point2(36, 12)))
        let wall = try SweepParameters(pathEntityIds: [curve.id], wallThickness: 1)
        let duct = try await geometry.sweep(profile.entities, frame: SketchFrame(.yz), path: [curve],
                                            pathFrame: SketchFrame(.xy), parameters: wall, id: CADID())
        let slope = 2.0 / 3.0, length = 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
        let area = 60 - 4 * (10 - 2 * sqrt(13.0) / 3)
        let expected = area * length + (24 - 64.0 / 9) * atan(slope)
        let properties = try await geometry.properties(of: duct)
        XCTAssertEqual(properties.volume, expected, accuracy: 1e-4)
    }

    func testPolygonSweepValidatesWallsAndTightLoopsAcrossSideCounts() async throws {
        let route = SketchEntity(.circle(center: .zero, radius: 20))
        let frame = SketchFrame(.xz), pathFrame = SketchFrame(.xy), id = CADID()
        let solid = try SweepParameters(pathEntityIds: [route.id])
        for count in [3, 8, 16] {
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: Point2(20, 0), radius: 6, sides: count, orientation: .vertexRight)
            let profile = Array(draft.entities.reversed())
            let shape = try await geometry.sweep(profile, frame: frame, path: [route], pathFrame: pathFrame,
                                                 parameters: solid, id: id)
            let properties = try await geometry.properties(of: shape)
            let area = Double(count) * 18 * sin(2 * .pi / Double(count))
            XCTAssertEqual(properties.volume, area * 40 * .pi, accuracy: 1e-5)
        }
        var large = SketchDraft()
        try large.positionedRegularPolygon(center: Point2(20, 0), radius: 20, sides: 8, orientation: .vertexRight)
        try await expectGeometryFailure("Accepted a polygon reaching the loop axis.") {
            _ = try await geometry.sweep(large.entities, frame: frame, path: [route], pathFrame: pathFrame,
                                         parameters: solid, id: id)
        } verify: { XCTAssertEqual($0.fields, [.profile], $0.message) }
        let closed = try SweepParameters(pathEntityIds: [route.id], wallThickness: 19)
        try await expectGeometryFailure("Accepted a wall thicker than the apothem.") {
            _ = try await geometry.sweep(large.entities, frame: frame, path: [route], pathFrame: pathFrame,
                                         parameters: closed, id: id)
        } verify: { XCTAssertEqual($0.fields, [.amount], $0.message) }
    }

    @MainActor func testRectangularSweepKeepsExactSolidAndHollowSectionsThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service), segments = sweepElbow()
        let path = sweepPath(segments), support = FeatureInput.pathNormal(path.id, segments[0].id, .end)
        let sectionFrame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .end, in: SketchFrame(.xy))
        var sectionDraft = SketchDraft(coordinateSpace: .planarFace)
        let sides = try sectionDraft.rectangle(Point2(-3, -5), Point2(3, 5), dimensioned: true)
        let anchor = try XCTUnwrap(sectionDraft.constraints.first { $0.kind == .fixPoint })
        let width = try XCTUnwrap(sectionDraft.constraints.first { $0.kind == .length && $0.refs == [SketchRef(sides[1], .entity)] })
        let section = Feature(.sketch(.init(frame: sectionFrame, draft: sectionDraft)), inputs: [support], expressions: [
            .init(field: .sketchDimension(.scalar(width.id)), formula: try .init("duct_width", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(anchor.id, 1)), formula: try .init("0 mm - duct_width / 2", unit: .mm))
        ])
        let pathIDs = segments.map(\.id)
        let sweep = Feature(.sweep(try .init(pathEntityIds: pathIDs)), inputs: [.profile(section.id), .profile(path.id)])
        func parameters(width: Double, wall: Double) throws -> [DocumentParameter] {
            try [.init(name: "duct_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                .init(name: "duct_wall", kind: .length, formula: .init("\(wall) mm", unit: .mm))
            ]
        }
        try await edit(history) {
            $0.manifest.setParameters(try parameters(width: 10, wall: 1))
            $0.manifest.features = [path, section, sweep]
        }
        let original = try firstBody(in: history), startNormal = SIMD3<Double>(-1, 0, 0), endNormal = SIMD3<Double>(0, 1, 0)
        let startCap = try await original.planarFace(normal: startNormal, offset: 0, geometry: service)
        let endCap = try await original.planarFace(normal: endNormal, offset: 35, geometry: service)
        let baseLength = 27 + 10 * Double.pi
        assertSolid(original.scene.properties, volume: 60 * baseLength, volumeAccuracy: 1e-6)
        let diagonal = 20 / sqrt(2.0), bendCenter = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let bendNormal = simd_normalize(SIMD3<Double>(1, 1, 0))
        let solidSlice = try await service.section(of: original.scene.solid, origin: bendCenter, normal: bendNormal)
        XCTAssertEqual(try XCTUnwrap(solidSlice).area, 60, accuracy: 1e-6)
        let solidRadii = original.scene.mesh.circularEdges.map(\.radius).sorted()
        XCTAssertEqual(solidRadii.count, 4)
        for (radius, expected) in zip(solidRadii, [15.0, 15, 25, 25]) { XCTAssertEqual(radius, expected, accuracy: 1e-8) }
        let wallFormula = try ParameterFormula("duct_wall", unit: .mm)
        let sweepIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == sweep.id })
        try await edit(history, editing: sweep.id) {
            $0.manifest.features[sweepIndex].parameters = .sweep(try .init(pathEntityIds: pathIDs, wallThickness: 1))
            $0.manifest.features[sweepIndex].expressions = [.init(field: .amount, formula: wallFormula)]
        }
        let duct = try XCTUnwrap(history.current.versions[original.version])
        let capFrame = try await service.frame(of: endCap, on: duct.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, endCap)], to: history)
        let hollowKeys = Set(duct.scene.mesh.faceReferences.values)
        func check(_ part: PartEvaluation, width: Double, wall: Double, tail: Double) async throws -> EvaluatedBody {
            assertValid(part, sweep.id, witness.id)
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(part.sketches[section.id]?.solution.degreesOfFreedom, 0)
            let result = try XCTUnwrap(part.versions[original.version])
            let ring = 6 * width - (6 - 2 * wall) * (width - 2 * wall)
            assertSolid(result.scene.properties, volume: ring * (baseLength + tail), volumeAccuracy: 1e-6)
            XCTAssertEqual(Set(result.scene.mesh.faceReferences.values), hollowKeys)
            let slice = try await service.section(of: result.scene.solid, origin: bendCenter, normal: bendNormal)
            XCTAssertEqual(try XCTUnwrap(slice).area, ring, accuracy: 1e-6)
            let radii = result.scene.mesh.circularEdges.map(\.radius).sorted(), innerAcross = width / 2 - wall
            let bends = [20 - width / 2, 20 - innerAcross, 20 + innerAcross, 20 + width / 2].flatMap { [$0, $0] }
            XCTAssertEqual(radii.count, bends.count)
            for (radius, expected) in zip(radii, bends) { XCTAssertEqual(radius, expected, accuracy: 1e-8) }
            let endCenter = SIMD3<Double>(32, 35 + tail, 0)
            for (key, center, normal) in [(startCap, .zero, startNormal), (endCap, endCenter, endNormal)] {
                let plane = try await service.plane(ofFace: key, on: result.scene.solid)
                assertDistance(plane.normal, normal, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(plane.origin - center, normal), 0, accuracy: 1e-8)
                let (area, centroid) = try await service.measure(result.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, ring, accuracy: 1e-7)
                assertDistance(centroid, center, accuracy: 1e-7)
                let boreClosed = try await service.contains(center, onPlanarFace: key, of: result.scene.solid)
                let wallExists = try await service.contains(center + SIMD3<Double>(0, 0, 2.9),
                                                            onPlanarFace: key, of: result.scene.solid)
                XCTAssertFalse(boreClosed)
                XCTAssertTrue(wallExists)
            }
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.y, 35 + tail, accuracy: 1e-8)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            XCTAssertEqual(saved.parameters, .sweep(try .init(pathEntityIds: pathIDs, wallThickness: wall)))
            XCTAssertEqual(saved.expressions.first?.formula, try wallFormula.bindingParameters(to: part.package.manifest.parameterIDsByName))
            return result
        }
        _ = try await check(history.current, width: 10, wall: 1, tail: 0)
        var changed = history.current.package
        changed.manifest.setParameters(try parameters(width: 12, wall: 1.5))
        var route = segments
        route[2].curve = .line(Point2(32, 43), Point2(32, 20))
        let pathIndex = try XCTUnwrap(changed.manifest.features.firstIndex { $0.id == path.id })
        changed.manifest.features[pathIndex].parameters = sweepPath(route).parameters
        let candidate = try await history.prepare(changed, editing: path.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        _ = try await check(history.current, width: 12, wall: 1.5, tail: 8)
        history.undo()
        _ = try await check(history.current, width: 10, wall: 1, tail: 0)
        history.redo()
        let updated = try await check(history.current, width: 12, wall: 1.5, tail: 8)
        let committed = history.current.package.manifest
        var collapsed = history.current.package
        collapsed.manifest.setParameters(try parameters(width: 12, wall: 3))
        try await assertGeometryFailure("A 3 mm wall closed the 6 mm duct.") {
            _ = try await history.prepare(collapsed, editing: sweep.id)
        } verify: { failure in XCTAssertEqual(failure.fields, [.amount]) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[original.version]?.scene.solid === updated.scene.solid)
        let directory = try temporaryFolder()
        let reopened = try await roundTrip(history, in: directory, named: "Rectangular Duct.maccad")
        let replayed = try await check(reopened, width: 12, wall: 1.5, tail: 8)
        let step = directory.appendingPathComponent("Rectangular Duct.step")
        try await service.writeSTEP([.init(solid: replayed.scene.solid, name: "Rectangular Duct")], to: step)
        let imported = try await service.readSTEP(step)
        let exchanged = try await service.scene(for: imported)
        assertSolid(exchanged.properties, volume: replayed.scene.properties.volume, volumeAccuracy: 1e-5)
        let stepSlice = try await service.section(of: imported, origin: bendCenter, normal: bendNormal)
        XCTAssertEqual(try XCTUnwrap(stepSlice).area, 45, accuracy: 1e-6)
    }

    @MainActor func testCenteredRectangleSweepsStayOnTheRouteThroughIndependentNamedEdits() async throws {
        let service = geometry
        for isRounded in [false, true] {
            let history = makeHistory(geometry: service), segments = sweepElbow(), path = sweepPath(segments)
            let support = FeatureInput.pathNormal(path.id, segments[0].id, .end)
            let frame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .end, in: SketchFrame(.xy))
            var draft = SketchDraft(coordinateSpace: .planarFace)
            let anchor: CADID
            let bindings: [(CADID, String)]
            if isRounded {
                let shape = try draft.positionedRoundedRectangle(anchor: .zero, placement: .center, width: 6, height: 10, radius: 2)
                anchor = shape.anchor
                bindings = [(shape.width, "duct_width"), (shape.height, "duct_height"), (shape.radius, "corner_radius")]
            } else {
                let shape = try draft.positionedRectangle(anchor: .zero, placement: .center, width: 6, height: 10)
                anchor = shape.anchor
                bindings = [(shape.width, "duct_width"), (shape.height, "duct_height")]
            }
            let expressions = try bindings.map { id, name in
                try FeatureExpression(field: .sketchDimension(.scalar(id)), formula: .init(name, unit: .mm))
            }
            let section = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [support], expressions: expressions)
            let sweep = Feature(.sweep(try .init(pathEntityIds: segments.map(\.id))), inputs: [.profile(section.id), .profile(path.id)])
            func parameters(_ width: Double, _ height: Double, _ radius: Double) throws -> [DocumentParameter] {
                var values = [("duct_width", width), ("duct_height", height)]
                if isRounded { values.append(("corner_radius", radius)) }
                return try values.map { name, value in try .init(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm)) }
            }
            try await edit(history) {
                $0.manifest.setParameters(try parameters(6, 10, 2))
                $0.manifest.features = [path, section, sweep]
            }
            let original = try firstBody(in: history)
            let endCap = try await original.planarFace(normal: SIMD3(0, 1, 0), offset: 35, geometry: service)
            let capFrame = try await service.frame(of: endCap, on: original.scene.solid)
            let capSketch = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                                    inputs: [.face(original.version, endCap)], to: history)
            let keys = original.scene.mesh.faceReferences.values
            func check(_ part: PartEvaluation, _ width: Double, _ height: Double, _ radius: Double) async throws {
                XCTAssertEqual(part.active, [original.id: original.version])
                assertValid(part, sweep.id, capSketch.id)
                XCTAssertEqual(part.package.manifest.features.first { $0.id == section.id }?.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
                let evaluated = try XCTUnwrap(part.sketches[section.id]), solved = evaluated.solution
                XCTAssertEqual(evaluated.supportFrame.origin, .zero)
                XCTAssertEqual(solved.status, .fullyConstrained)
                XCTAssertEqual(solved.sketch.entities.map(\.id), draft.entities.map(\.id))
                XCTAssertFalse(solved.sketch.entities.contains { $0.construction && $0.curve.kind == .circle })
                let anchorReference = try XCTUnwrap(solved.sketch.constraints.first { $0.id == anchor }?.refs.first)
                let anchorLocation = try XCTUnwrap(solved.sketch.fixPointLocation(anchorReference))
                XCTAssertEqual(simd_length(anchorLocation), 0, accuracy: 1e-7)
                let classified = try XCTUnwrap(SweepParameters.sectionProfile(in: solved.sketch))
                XCTAssertEqual(simd_length(classified.center), 0, accuracy: 1e-7)
                let points = solved.sketch.entities.filter { !$0.construction }.flatMap(\.curve.points)
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).min()), -width / 2, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).max()), width / 2, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).min()), -height / 2, accuracy: 1e-7)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).max()), height / 2, accuracy: 1e-7)
                let area = width * height - (isRounded ? (4 - Double.pi) * radius * radius : 0)
                let body = try XCTUnwrap(part.versions[original.version])
                assertSolid(body.scene.properties, volume: area * (27 + 10 * Double.pi), volumeAccuracy: 1e-5)
                XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), Set(keys))
                let (capArea, center) = try await service.measure(body.scene.solid, key: endCap, kind: .area)
                XCTAssertEqual(capArea, area, accuracy: 1e-6)
                assertDistance(center, SIMD3(32, 35, 0), accuracy: 1e-7)
            }
            try await check(history.current, 6, 10, 2)
            var sizes = [(8.0, 10.0, 2.0), (8.0, 12.0, 2.0)]
            if isRounded { sizes.append((8, 12, 3)) }
            for (width, height, radius) in sizes {
                try await edit(history, editing: section.id, checkDownstream: true) {
                    $0.manifest.setParameters(try parameters(width, height, radius))
                }
                try await check(history.current, width, height, radius)
            }
            let finalRadius = isRounded ? 3.0 : 2.0
            history.undo()
            try await check(history.current, 8, isRounded ? 12 : 10, 2)
            history.redo()
            try await check(history.current, 8, 12, finalRadius)
            let reopened = try await roundTrip(history, named: "Centered Elbow.maccad")
            try await check(reopened, 8, 12, finalRadius)
        }
    }

    func testSweepRecognizesRoundedRectangleGeometryIndependentOfEntityOrder() throws {
        var draft = SketchDraft()
        _ = try draft.positionedRoundedRectangle(lowerLeft: Point2(-3, -5), width: 6, height: 10, radius: 2)
        let angle = Double.pi / 7, xAxis = Point2(cos(angle), sin(angle)), yAxis = Point2(-sin(angle), cos(angle))
        let offset = Point2(17, -8)
        func transformed(_ point: Point2) -> Point2 { offset + point.x * xAxis + point.y * yAxis }
        let reversed = draft.entities.reversed().map { entity -> SketchEntity in
            var result = entity
            switch entity.curve {
            case let .line(start, end):
                result.curve = .line(transformed(end), transformed(start))
            case let .arc(center, radius, start, sweep):
                result.curve = .arc(center: transformed(center), radius: radius,
                                    startAngle: Curve.positiveAngle(start + sweep + angle), sweep: -sweep)
            default:
                XCTFail("A rounded rectangle must consist of straight sides and arcs.")
            }
            return result
        }
        var profile = SketchDraft(entities: reversed + [SketchEntity(.circle(center: offset, radius: 1), construction: true)])
        let shape = try XCTUnwrap(SweepParameters.sectionProfile(in: profile))
        guard case let .roundedRectangle(center, width, height, radius) = shape else {
            XCTFail("The four tangent corner arcs must be recognized as a rounded rectangle.")
            return
        }
        assertDistance(center, offset, accuracy: 1e-7)
        XCTAssertEqual(width, 6, accuracy: 1e-7)
        XCTAssertEqual(height, 10, accuracy: 1e-7)
        XCTAssertEqual(radius, 2, accuracy: 1e-7)
        let corner = try XCTUnwrap(profile.entities.firstIndex { $0.curve.kind == .arc })
        guard case let .arc(arcCenter, arcRadius, start, sweep) = profile.entities[corner].curve else { return }
        profile.entities[corner].curve = .arc(center: arcCenter + xAxis, radius: arcRadius, startAngle: start, sweep: sweep)
        XCTAssertNil(SweepParameters.sectionProfile(in: profile))
    }

    @MainActor func testRoundedRectangleSweepKeepsExactRimsAndNamedDimensionsThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service), segments = sweepElbow()
        let path = sweepPath(segments), pathIDs = segments.map(\.id)
        let support = FeatureInput.pathNormal(path.id, segments[0].id, .end)
        let frame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .end, in: SketchFrame(.xy))
        var draft = SketchDraft(coordinateSpace: .planarFace)
        let dimensions = try draft.positionedRoundedRectangle(lowerLeft: Point2(-3, -5), width: 6, height: 10, radius: 2)
        let radiusFormula = try ParameterFormula("corner_radius", unit: .mm)
        let wallFormula = try ParameterFormula("duct_wall", unit: .mm)
        let section = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [support], expressions: [
            .init(field: .sketchDimension(.scalar(dimensions.radius)), formula: radiusFormula)
        ])
        let sweep = Feature(.sweep(try .init(pathEntityIds: pathIDs)), inputs: [.profile(section.id), .profile(path.id)])
        func parameters(radius: Double, wall: Double) throws -> [DocumentParameter] {
            try [.init(name: "corner_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                .init(name: "duct_wall", kind: .length, formula: .init("\(wall) mm", unit: .mm))
            ]
        }
        try await edit(history) {
            $0.manifest.setParameters(try parameters(radius: 2, wall: 1))
            $0.manifest.features = [path, section, sweep]
        }
        let original = try firstBody(in: history), startNormal = SIMD3<Double>(-1, 0, 0), endNormal = SIMD3<Double>(0, 1, 0)
        let startCap = try await original.planarFace(normal: startNormal, offset: 0, geometry: service)
        let endCap = try await original.planarFace(normal: endNormal, offset: 35, geometry: service)
        let diagonal = 20 / sqrt(2.0), bendCenter = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let bendNormal = simd_normalize(SIMD3<Double>(1, 1, 0))
        func checkShape(_ body: EvaluatedBody, radius: Double, wall: Double?) async throws {
            let cornerFactor = 4 - Double.pi, outerArea = 60 - cornerFactor * radius * radius
            let innerArea = wall.map { thickness -> Double in
                let innerRadius = radius - thickness, innerWidth = 6 - 2 * thickness, innerHeight = 10 - 2 * thickness
                return innerWidth * innerHeight - cornerFactor * innerRadius * innerRadius
            } ?? 0
            let area = outerArea - innerArea
            assertSolid(body.scene.properties, volume: area * (27 + 10 * Double.pi), volumeAccuracy: 1e-5)
            let solid = body.scene.solid, mesh = body.scene.mesh
            let slice = try await service.section(of: solid, origin: bendCenter, normal: bendNormal)
            XCTAssertEqual(try XCTUnwrap(slice).area, area, accuracy: 1e-6)
            let outerRim = Array(repeating: radius, count: 4)
            let expectedRadii = wall.map { Array(repeating: radius - $0, count: 4) + outerRim } ?? outerRim
            let endCenter = SIMD3<Double>(32, 35, 0)
            for (key, center, normal) in [(startCap, .zero, startNormal), (endCap, endCenter, endNormal)] {
                let (capArea, centroid) = try await service.measure(solid, key: key, kind: .area)
                XCTAssertEqual(capArea, area, accuracy: 1e-6)
                assertDistance(centroid, center, accuracy: 1e-7)
                let centerIsMaterial = try await service.contains(center, onPlanarFace: key, of: solid)
                let wallIsMaterial = try await service.contains(center + SIMD3<Double>(0, 0, 2.9), onPlanarFace: key, of: solid)
                XCTAssertEqual(centerIsMaterial, wall == nil)
                XCTAssertTrue(wallIsMaterial)
                let rims = mesh.circularEdges.filter {
                    abs(simd_dot(mesh.worldPoint($0.center) - center, normal)) < 1e-7 && abs(simd_dot($0.normal, normal)) > 1 - 1e-7
                }.sorted { $0.radius < $1.radius }
                XCTAssertEqual(rims.count, expectedRadii.count)
                for (rim, expectedRadius) in zip(rims, expectedRadii) {
                    XCTAssertEqual(rim.radius, expectedRadius, accuracy: 1e-7)
                    let (length, _) = try await service.measure(solid, key: "", kind: .length, meshOrdinal: rim.key)
                    XCTAssertEqual(length, expectedRadius * Double.pi / 2, accuracy: 1e-7)
                }
            }
        }
        try await checkShape(original, radius: 2, wall: nil)
        var hollow = history.current.package
        let index = try XCTUnwrap(hollow.manifest.features.firstIndex { $0.id == sweep.id })
        hollow.manifest.features[index].parameters = .sweep(try .init(pathEntityIds: pathIDs, wallThickness: 1))
        hollow.manifest.features[index].expressions = [.init(field: .amount, formula: wallFormula)]
        try history.commit(try await history.prepare(hollow, editing: sweep.id))
        let duct = try XCTUnwrap(history.current.versions[original.version])
        let capFrame = try await service.frame(of: endCap, on: duct.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, endCap)], to: history)
        let hollowFaces = Set(duct.scene.mesh.faceReferences.values)
        let hollowEdges = Set(duct.scene.mesh.edgeReferences.values)
        func check(_ part: PartEvaluation, radius: Double, wall: Double) async throws -> EvaluatedBody {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, sweep.id, witness.id)
            XCTAssertEqual(part.package.manifest.features.last?.inputs, witness.inputs)
            let solved = try XCTUnwrap(part.sketches[section.id]?.solution)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            if case let .roundedRectangle(center, width, height, solvedRadius)? = SweepParameters.sectionProfile(in: solved.sketch) {
                XCTAssertEqual(simd_length(center), 0, accuracy: 1e-7)
                XCTAssertEqual(width, 6, accuracy: 1e-7)
                XCTAssertEqual(height, 10, accuracy: 1e-7)
                XCTAssertEqual(solvedRadius, radius, accuracy: 1e-7)
            } else { XCTFail("The solved Sweep section must retain its rounded-rectangle profile.") }
            XCTAssertEqual(part.package.manifest.features[index].parameters, .sweep(try .init(pathEntityIds: pathIDs, wallThickness: wall)))
            XCTAssertEqual(part.package.manifest.features[index].expressions.first?.formula, try wallFormula.bindingParameters(to: part.package.manifest.parameterIDsByName))
            let body = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), hollowFaces)
            XCTAssertEqual(Set(body.scene.mesh.edgeReferences.values), hollowEdges)
            try await checkShape(body, radius: radius, wall: wall)
            return body
        }
        _ = try await check(history.current, radius: 2, wall: 1)
        var changed = history.current.package
        changed.manifest.setParameters(try parameters(radius: 2.5, wall: 1.25))
        let candidate = try await history.prepare(changed, editing: section.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        _ = try await check(history.current, radius: 2.5, wall: 1.25)
        history.undo()
        _ = try await check(history.current, radius: 2, wall: 1)
        history.redo()
        let updated = try await check(history.current, radius: 2.5, wall: 1.25)
        let committed = history.current.package.manifest
        var collapsed = history.current.package
        collapsed.manifest.setParameters(try parameters(radius: 2.5, wall: 2.5))
        try await assertGeometryFailure("A wall thickness equal to the corner radius collapses the inner rounds.") {
            _ = try await history.prepare(collapsed, editing: sweep.id)
        } verify: { failure in XCTAssertEqual(failure.fields, [.amount]) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[original.version]?.scene.solid === updated.scene.solid)
        let reopened = try await roundTrip(history, named: "Rounded Elbow.maccad")
        _ = try await check(reopened, radius: 2.5, wall: 1.25)
    }

    @MainActor func testClosedSweepBuildsCaplessSolidsAndHollowProfiles() async throws {
        let history = makeHistory(), segments = sweepStadium(radius: 12, length: 34), pathIDs = segments.map(\.id)
        let path = sweepPath(segments)
        let frame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .start, in: SketchFrame(.xy))
        let support = FeatureInput.pathNormal(path.id, segments[0].id, .start)
        let circle = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 3))], coordinateSpace: .planarFace)
        var rectangle = SketchDraft(coordinateSpace: .planarFace)
        _ = try rectangle.rectangle(Point2(-3, -4), Point2(3, 4), dimensioned: true)
        var rounded = SketchDraft(coordinateSpace: .planarFace)
        _ = try rounded.positionedRoundedRectangle(lowerLeft: Point2(-3, -4), width: 6, height: 8, radius: 2)
        try await append(path, to: history)
        var section = Feature(.sketch(.init(frame: frame, draft: circle)), inputs: [support])
        try await append(section, to: history)
        let (initial, sweep) = try await addBody(.sweep(try .init(pathEntityIds: pathIDs)), inputs: [.profile(section.id), .profile(path.id)], to: history)
        let version = initial.version
        func check(_ result: EvaluatedBody, area: Double, faceCount: Int) async throws {
            XCTAssertEqual(result.version, version)
            assertSolid(result.scene.properties, volume: area * (68 + 24 * .pi), volumeAccuracy: 1e-5)
            let mesh = result.scene.mesh
            XCTAssertEqual(Set(mesh.faceKeys).count, faceCount)
            XCTAssertEqual(mesh.faceReferences.count, faceCount)
            let cut = try await geometry.section(of: result.scene.solid, origin: SIMD3(17, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(cut).area, 2 * area, accuracy: 1e-6)
        }
        try await check(initial, area: 9 * .pi, faceCount: 6)
        XCTAssertTrue(initial.scene.mesh.planarFaceKeys.isEmpty)
        let roundedArea = 48 - (4 - Double.pi) * 4, roundedCavityArea = 24 - (4 - Double.pi)
        for example: (draft: SketchDraft, wall: Double?, area: Double, faces: Int) in [
            (circle, 1, 5 * .pi, 12), (rectangle, nil, 48, 24), (rectangle, 1.2, 27.84, 48),
            (rounded, nil, roundedArea, 48), (rounded, 1, roundedArea - roundedCavityArea, 96)
        ] {
            var edit = history.current.package
            section.parameters = .sketch(.init(frame: frame, draft: example.draft))
            edit.manifest.features[1] = section
            edit.manifest.features[2].parameters = .sweep(try .init(pathEntityIds: pathIDs, wallThickness: example.wall))
            try history.commit(try await history.prepare(edit, editing: sweep.id))
            let result = try XCTUnwrap(history.current.versions[version])
            try await check(result, area: example.area, faceCount: example.faces)
            for key in result.scene.mesh.planarFaceKeys.compactMap({ result.scene.mesh.faceReferences[$0] }) {
                let plane = try await geometry.plane(ofFace: key, on: result.scene.solid)
                XCTAssertEqual(plane.normal.x, 0, accuracy: 1e-8, "A closed sweep has no cap at its start station.")
            }
        }
        // The two replacement arcs meet at a common tangent, but the second
        // ends diagonally at the start station where the line runs along +X.
        var kinked = segments
        kinked[4].curve = .arc(center: Point2(0, -4), radius: 16, startAngle: .pi / 2, sweep: .pi / 2)
        kinked[5].curve = .arc(center: Point2(-6, -4), radius: 10, startAngle: .pi, sweep: .pi - atan2(8, 6))
        let tight = zip(segments, sweepStadium(radius: 3, length: 34)).map { original, updated in
            var entity = original
            entity.curve = updated.curve
            return entity
        }
        let settled = try XCTUnwrap(history.current.versions[version]), committed = history.current.package.manifest
        for (invalid, field): ([SketchEntity], ModelInputError.Field) in [(kinked, .path), (tight, .profile)] {
            var edit = history.current.package
            edit.manifest.features[0].parameters = sweepPath(invalid).parameters
            try await assertGeometryFailure("Accepted an invalid closed sweep.") {
                _ = try await history.prepare(edit, editing: sweep.id)
            } verify: { failure in XCTAssertEqual(failure.fields, [field], failure.message) }
            XCTAssertEqual(history.current.package.manifest, committed)
            XCTAssertTrue(history.current.versions[version]?.scene.solid === settled.scene.solid)
        }
    }

    @MainActor
    func testConnectedSweepFromAnInteriorArcStationKeepsTheClosedRouteAndItsReferences() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let radius = 12.0
        let length = 34.0
        let segments = sweepStadium(radius: radius, length: length)
        let entry = segments[1]
        let reverseRoute = [1, 0, 5, 4, 3, 2].map { segments[$0].id }
        let path = sweepPath(segments)
        var sectionDraft = SketchDraft(coordinateSpace: .planarFace)
        _ = try sectionDraft.rectangle(Point2(-3, -4), Point2(3, 4), dimensioned: true)
        let startingDistance = 6.0
        let stationFormula = try ParameterFormula("loop_station", unit: .mm)
        let wallFormula = try ParameterFormula("loop_wall", unit: .mm)
        func parameters(distance: Double, wall: Double) throws -> [DocumentParameter] {
            [
                try .init(name: "loop_station", kind: .length, formula: .init("\(distance) mm", unit: .mm)),
                try .init(name: "loop_wall", kind: .length, formula: .init("\(wall) mm", unit: .mm))
            ]
        }
        let frame = try SketchFrame.perpendicularToPath(entry.curve, at: .distanceFromEnd, in: SketchFrame(.xy),
                                                        pathDistance: startingDistance)
        let section = Feature(.sketch(.init(frame: frame, draft: sectionDraft, pathDistance: startingDistance)),
                              inputs: [.pathNormal(path.id, entry.id, .distanceFromEnd)],
                              expressions: [.init(field: .pathDistance, formula: stationFormula)])
        var setup = history.current.package
        setup.manifest.setParameters(try parameters(distance: startingDistance, wall: 1))
        setup.manifest.features = [path, section]
        try history.commit(try await history.prepare(setup))

        let document = SceneDocument(geometry: service, recoveryRoot: try temporaryFolder())
        defer { document.cancelOperations() }
        await document.openCopy(history.current.package).value
        document.selectFeature(section.id)
        document.beginCommand(.sweep)
        XCTAssertEqual(document.command?.sweep.pathEntities, [entry.id])
        XCTAssertEqual(document.command?.sweep.closesAtStation, false)
        document.changeCommand {
            $0.sweep.hollow = true
            $0.amount = "loop_wall"
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let open = try XCTUnwrap(document.previewBodies.first)
        let startingArea = 24.0
        let openLength = radius * .pi / 2 - startingDistance
        XCTAssertEqual(open.scene.properties.volume, startingArea * openLength, accuracy: 1e-5)
        let endCap = try await open.planarFace(normal: SIMD3(-1, 0, 0), offset: -length, geometry: service)
        let (capArea, _) = try await service.measure(open.scene.solid, key: endCap, kind: .area)
        XCTAssertEqual(capArea, startingArea, accuracy: 1e-6)

        document.setSweepRoute(.connected)
        await waitForWorker(document)
        XCTAssertEqual(document.command?.sweep.pathEntities, reverseRoute)
        XCTAssertEqual(document.command?.sweep.closesAtStation, true)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let sweep = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(document.modelDraft(for: sweep)?.sweep.closesAtStation, true)
        let body = try XCTUnwrap(document.part.bodies.first)
        let top = try await body.planarFace(normal: SIMD3(0, 0, 1), offset: 3, geometry: service)
        let topFrame = try await service.frame(of: top, on: body.scene.solid)
        let witness = Feature(.sketch(.init(frame: topFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(body.version, top)])
        let originalFaces = Set(body.scene.mesh.faceReferences.values)
        let originalEdges = Set(body.scene.mesh.edgeReferences.values)
        history.open(document.part)
        try await append(witness, to: history)

        func check(_ part: PartEvaluation, distance: Double, wall: Double) async throws {
            XCTAssertEqual(part.active, [body.id: body.version])
            XCTAssertEqual(part.states[section.id], .valid)
            XCTAssertEqual(part.states[sweep.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertTrue(part.sweepLoopIsClosed(section: section.id, path: path.id, entities: reverseRoute))
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            XCTAssertEqual(saved.parameters, .sweep(try .init(pathEntityIds: reverseRoute, wallThickness: wall,
                                                               closesAtStation: true)))
            XCTAssertEqual(saved.expressions, try capturedTestExpressions([.init(field: .amount, formula: wallFormula)], in: part.package.manifest))
            let moved = try XCTUnwrap(part.sketches[section.id]?.frame)
            let angle = -distance / radius
            let location = SIMD3(length + radius * cos(angle), radius * sin(angle), 0)
            let tangent = SIMD3(sin(angle), -cos(angle), 0)
            XCTAssertEqual(simd_distance(moved.origin, location), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(moved.normal, tangent), 0, accuracy: 1e-8)

            let output = try XCTUnwrap(part.versions[body.version])
            let area = 48 - (6 - 2 * wall) * (8 - 2 * wall)
            XCTAssertEqual(output.scene.properties.volume, area * (2 * length + 2 * .pi * radius), accuracy: 1e-5)
            // Four sides on each of the six original spans, on both cavity and exterior.
            XCTAssertEqual(Set(output.scene.mesh.faceKeys).count, 48)
            XCTAssertEqual(Set(output.scene.mesh.faceReferences.values), originalFaces)
            XCTAssertEqual(Set(output.scene.mesh.edgeReferences.values), originalEdges)
            let slice = try await service.section(of: output.scene.solid, origin: SIMD3(length / 2, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(slice).area, 2 * area, accuracy: 1e-6)
        }

        try await check(history.current, distance: startingDistance, wall: 1)
        var adjusted = history.current.package
        adjusted.manifest.setParameters(try parameters(distance: 10, wall: 1.25))
        let edited = try await history.prepareParameterEdit(adjusted)
        XCTAssertTrue(edited.downstreamProblems.isEmpty)
        try history.commit(edited)
        try await check(history.current, distance: 10, wall: 1.25)
        history.undo()
        try await check(history.current, distance: startingDistance, wall: 1)
        history.redo()
        try await check(history.current, distance: 10, wall: 1.25)

        let url = try temporaryFolder().appendingPathComponent("Closed Station Sweep.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        try await check(reopened, distance: 10, wall: 1.25)
    }

    @MainActor
    func testSavedStationSweepRejectsAnOpenedLoopAndPreservesLegacyTrimming() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let segments = sweepStadium(radius: 12, length: 34)
        let path = sweepPath(segments)
        let ids = segments.map(\.id)
        let station = 6.0
        let frame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .distanceFromStart, in: SketchFrame(.xy),
                                                        pathDistance: station)
        let circle = SketchDraft(entities: [.init(.circle(center: .zero, radius: 2))])
        let support = FeatureInput.pathNormal(path.id, ids[0], .distanceFromStart)
        let section = Feature(.sketch(.init(frame: frame, draft: circle, pathDistance: station)), inputs: [support])
        let legacy = try SweepParameters(pathEntityIds: ids)
        let sweep = Feature(.sweep(legacy), inputs: [.profile(section.id), .profile(path.id)])
        let legacyWire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil(legacyWire["closesAtStation"])
        for feature in [path, section, sweep] { try await append(feature, to: history) }
        let open = try XCTUnwrap(history.current.bodies.first)
        let loopLength = 68 + 24 * Double.pi
        let area = 4 * Double.pi
        XCTAssertEqual(open.scene.properties.volume, area * (loopLength - station), accuracy: 1e-5)
        XCTAssertEqual(open.scene.mesh.planarFaceKeys.count, 2)

        var fullLoop = history.current.package
        fullLoop.manifest.features[2].parameters = .sweep(try .init(pathEntityIds: ids, closesAtStation: true))
        try history.commit(try await history.prepare(fullLoop, editing: sweep.id))
        let closed = try XCTUnwrap(history.current.versions[open.version])
        XCTAssertEqual(closed.scene.properties.volume, area * loopLength, accuracy: 1e-5)
        XCTAssertTrue(closed.scene.mesh.planarFaceKeys.isEmpty)

        // The station and all six identities survive. Only the final join to the original start is broken.
        var broken = history.current.package
        var shortened = segments
        shortened[0].curve = .line(Point2(2, -12), Point2(34, -12))
        broken.manifest.features[0].parameters = sweepPath(shortened).parameters
        let rejected = try await history.prepare(broken, editing: path.id)
        XCTAssertEqual(rejected.result.states[section.id], .valid)
        XCTAssertEqual(rejected.result.geometryFailures[sweep.id]?.fields, [.path])
        XCTAssertNil(rejected.result.active[open.id])
        XCTAssertEqual(rejected.downstreamProblems.map(\.id), [sweep.id])
        XCTAssertTrue(history.current.versions[open.version]?.scene.solid === closed.scene.solid)
        broken.manifest.features[2].parameters = .sweep(legacy)
        let restored = try await history.prepare(broken, editing: sweep.id)
        let restoredBody = try XCTUnwrap(restored.result.versions[open.version])
        XCTAssertEqual(restoredBody.scene.properties.volume, area * (loopLength - 2 - station), accuracy: 1e-5)
        XCTAssertEqual(restoredBody.scene.mesh.planarFaceKeys.count, 2)

        // Moving the section off the path must fail even when the underlying route still closes.
        var offset = history.current.package
        offset.manifest.features[1].parameters = .sketch(.init(frame: frame, draft: circle, planeOffset: 1,
                                                               pathDistance: station))
        let offPath = try await history.prepare(offset, editing: section.id)
        XCTAssertEqual(offPath.result.states[section.id], .valid)
        XCTAssertEqual(offPath.result.geometryFailures[sweep.id]?.message,
                       "Center the section on the distance station in the path sketch.")
        XCTAssertEqual(offPath.result.geometryFailures[sweep.id]?.fields, [.profile])
        XCTAssertNil(offPath.result.active[open.id])
    }

    @MainActor func testClosedSweepLoopReplaysAPathAndNamedWallEditWithStableFaceSupport() async throws {
        let history = makeHistory(), route = sweepStadium(radius: 12, length: 34), path = sweepPath(route)
        let pathIDs = route.map(\.id)
        let frame = try SketchFrame.perpendicularToPath(route[0].curve, at: .start, in: SketchFrame(.xy))
        let support = FeatureInput.pathNormal(path.id, route[0].id, .start)
        var sectionDraft = SketchDraft(coordinateSpace: .planarFace)
        _ = try sectionDraft.rectangle(Point2(-3, -4), Point2(3, 4), dimensioned: true)
        let section = Feature(.sketch(.init(frame: frame, draft: sectionDraft)), inputs: [support])
        let formula = try ParameterFormula("gasket_wall", unit: .mm)
        let sweep = Feature(.sweep(try .init(pathEntityIds: pathIDs, wallThickness: 1.2)),
                            inputs: [.profile(section.id), .profile(path.id)], expressions: [.init(field: .amount, formula: formula)])
        func wall(_ amount: Double) throws -> [DocumentParameter] {
            [try .init(name: "gasket_wall", kind: .length, formula: .init("\(amount) mm", unit: .mm))]
        }
        try await self.edit(history) { $0.manifest.setParameters(try wall(1.2)); $0.manifest.features = [path, section, sweep] }
        let initial = try firstBody(in: history)
        let key = try await initial.planarFace(normal: SIMD3(0, 0, 1), offset: 3, geometry: geometry)
        let plane = try await geometry.frame(of: key, on: initial.scene.solid)
        let witness = try await add(.sketch(.init(frame: plane, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(initial.version, key)], to: history)
        func check(_ part: PartEvaluation, radius: Double, length: Double, wall: Double) throws {
            XCTAssertEqual(part.active, [initial.id: initial.version])
            assertValid(part, sweep.id, witness.id)
            let output = try XCTUnwrap(part.versions[initial.version]), area = 48 - (8 - 2 * wall) * (6 - 2 * wall)
            XCTAssertEqual(output.scene.properties.volume, area * (2 * length + 2 * .pi * radius), accuracy: 1e-5)
            XCTAssertEqual(Set(output.scene.mesh.faceReferences.values), Set(initial.scene.mesh.faceReferences.values))
            XCTAssertEqual(part.sketches[section.id]?.frame.origin, SIMD3(0, -radius, 0))
            XCTAssertEqual(part.package.manifest.features[2].parameters, .sweep(try .init(pathEntityIds: pathIDs, wallThickness: wall)))
            XCTAssertEqual(part.package.manifest.features[2].expressions.first?.formula, try formula.bindingParameters(to: part.package.manifest.parameterIDsByName))
            XCTAssertEqual(part.package.manifest.features.last?.inputs, witness.inputs)
        }
        try check(history.current, radius: 12, length: 34, wall: 1.2)
        var edit = history.current.package
        edit.manifest.setParameters(try wall(1.5))
        let editedRoute = zip(route, sweepStadium(radius: 15, length: 40)).map { original, updated in
            var entity = original
            entity.curve = updated.curve
            return entity
        }
        edit.manifest.features[0].parameters = sweepPath(editedRoute).parameters
        let candidate = try await history.prepare(edit, editing: path.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        try check(history.current, radius: 15, length: 40, wall: 1.5)
        history.undo()
        try check(history.current, radius: 12, length: 34, wall: 1.2)
        history.redo()
        try check(history.current, radius: 15, length: 40, wall: 1.5)
        let reopened = try await roundTrip(history, named: "Closed Gasket.maccad")
        try check(reopened, radius: 15, length: 40, wall: 1.5)
    }

    @MainActor func testSingleCircleSweepKeepsAnExactClosedSectionAndReplaysItsNamedRadius() async throws {
        let history = makeHistory(), center = Point2(4, -3)
        var spine = SketchDraft()
        let pathID = try spine.positionedCircle(center: center, radius: 20)
        let radiusDimension = try XCTUnwrap(spine.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(pathID, .entity)] })
        let radiusFormula = try ParameterFormula("duct_radius", unit: .mm)
        let wallFormula = try ParameterFormula("duct_wall", unit: .mm)
        func parameters(radius: Double) throws -> [DocumentParameter] {
            [.init(name: "duct_radius", kind: .length, formula: try .init("\(radius) mm", unit: .mm)),
             .init(name: "duct_wall", kind: .length, formula: try .init("1 mm", unit: .mm))]
        }
        let pathFrame = SketchFrame(.xy)
        let path = Feature(.sketch(.init(frame: pathFrame, draft: spine)), inputs: [.datum(.xy)],
                           expressions: [.init(field: .sketchDimension(.scalar(radiusDimension.id)), formula: radiusFormula)])
        let curve = try XCTUnwrap(spine.entities.first(where: { $0.id == pathID })?.curve)
        let frame = try SketchFrame.perpendicularToPath(curve, at: .quarterTurn, in: pathFrame)
        let support = FeatureInput.pathNormal(path.id, pathID, .quarterTurn)
        let circle = SketchDraft(entities: [.init(.circle(center: .zero, radius: 3))], coordinateSpace: .planarFace)
        var rectangleSection = SketchDraft(coordinateSpace: .planarFace)
        _ = try rectangleSection.rectangle(Point2(-3, -4), Point2(3, 4), dimensioned: true)
        var section = Feature(.sketch(.init(frame: frame, draft: circle)), inputs: [support])
        let sweep = Feature(.sweep(try .init(pathEntityIds: [pathID])), inputs: [.profile(section.id), .profile(path.id)])
        try await self.edit(history, editing: sweep.id) {
            $0.manifest.setParameters(try parameters(radius: 20))
            $0.manifest.features = [path, section, sweep]
        }
        let initial = try firstBody(in: history), version = initial.version
        func check(_ part: PartEvaluation, radius: Double, sectionArea: Double, planar: Bool) async throws -> EvaluatedBody {
            let result = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(part.active, [initial.id: version])
            assertSolid(result.scene.properties, volume: sectionArea * 2 * .pi * radius, volumeAccuracy: 1e-5)
            let cut = try await geometry.section(of: result.scene.solid, origin: SIMD3(center.x, center.y, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(cut).area, 2 * sectionArea, accuracy: 1e-6)
            let mesh = result.scene.mesh
            XCTAssertEqual(mesh.planarFaceKeys.isEmpty, !planar)
            XCTAssertEqual(mesh.faceReferences.count, Set(mesh.faceKeys).count)
            for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
                let plane = try await geometry.plane(ofFace: key, on: result.scene.solid)
                XCTAssertEqual(abs(plane.normal.z), 1, accuracy: 1e-8, "A circular sweep has no start or end cap.")
            }
            let resolved = try XCTUnwrap(part.sketches[section.id]?.supportFrame)
            assertDistance(resolved.origin, SIMD3(center.x, center.y + radius, 0), accuracy: 1e-8)
            assertDistance(resolved.normal, SIMD3(-1, 0, 0), accuracy: 1e-8)
            return result
        }
        _ = try await check(history.current, radius: 20, sectionArea: 9 * .pi, planar: false)
        for example: (draft: SketchDraft, wall: Double?, area: Double, planar: Bool) in [
            (circle, 1, 5 * .pi, false), (rectangleSection, nil, 48, true), (rectangleSection, 1, 24, true)
        ] {
            var edit = history.current.package
            section.parameters = .sketch(.init(frame: frame, draft: example.draft))
            edit.manifest.features[1] = section
            edit.manifest.features[2].parameters = .sweep(try .init(pathEntityIds: [pathID], wallThickness: example.wall))
            if example.wall != nil { edit.manifest.features[2].expressions = [.init(field: .amount, formula: wallFormula)] }
            else { edit.manifest.features[2].expressions = [] }
            try history.commit(try await history.prepare(edit, editing: sweep.id))
            _ = try await check(history.current, radius: 20, sectionArea: example.area, planar: example.planar)
        }
        let hollow = try XCTUnwrap(history.current.versions[version])
        let caplessTop = try await hollow.planarFace(normal: SIMD3(0, 0, 1), offset: 3, geometry: geometry)
        let topFrame = try await geometry.frame(of: caplessTop, on: hollow.scene.solid)
        let witness = try await add(.sketch(.init(frame: topFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(version, caplessTop)], to: history)
        var edit = history.current.package
        edit.manifest.setParameters(try parameters(radius: 24))
        try history.commit(try await history.prepare(edit, editing: path.id))
        let revised = try await check(history.current, radius: 24, sectionArea: 24, planar: true)
        XCTAssertEqual(history.current.states[witness.id], .valid)
        XCTAssertEqual(Set(revised.scene.mesh.faceReferences.values), Set(hollow.scene.mesh.faceReferences.values))
        history.undo()
        _ = try await check(history.current, radius: 20, sectionArea: 24, planar: true)
        history.redo()
        let reopened = try await roundTrip(history, named: "Circular Duct.maccad")
        _ = try await check(reopened, radius: 24, sectionArea: 24, planar: true)
        XCTAssertEqual(reopened.states[witness.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features[1].inputs, [support])
        XCTAssertEqual(reopened.package.manifest.features[2].expressions.first?.formula, try wallFormula.bindingParameters(to: reopened.package.manifest.parameterIDsByName))
    }

    @MainActor func testSingleCircleSweepAcceptsAnArbitraryOnCircleSectionAndRejectsInvalidRoutes() async throws {
        let route = SketchEntity(.circle(center: .zero, radius: 20))
        let unrelatedLine = SketchEntity(.line(Point2(24, 24), Point2(27, 30)))
        let wire = SketchDraft(entities: [route, unrelatedLine]), radial = simd_normalize(Point2(1, 1)), start = 20 * radial
        XCTAssertEqual(try SweepParameters.connectedPath(in: wire, startingAt: route.id, near: start), [route.id])
        XCTAssertTrue(SweepParameters.pathIsClosed(in: wire, entities: [route.id], startingNear: start))
        XCTAssertFalse(SweepParameters.pathIsClosed(in: wire, entities: [route.id, unrelatedLine.id], startingNear: start))
        XCTAssertFalse(SweepParameters.pathIsClosed(in: wire, entities: [route.id], startingNear: 19 * radial))
        let frame = SketchFrame(origin: SIMD3(start.x, start.y, 0), xDirection: SIMD3(0, 0, 1),
                                yDirection: SIMD3(radial.x, radial.y, 0))
        let circle = SketchEntity(.circle(center: .zero, radius: 3)), pathFrame = SketchFrame(.xy), sweepID = CADID()
        let parameters = try SweepParameters(pathEntityIds: [route.id])
        let solid = try await geometry.sweep(circle, frame: frame, path: [route], pathFrame: pathFrame,
                                             parameters: parameters, id: sweepID)
        let analytic = try await geometry.properties(of: solid)
        XCTAssertEqual(analytic.volume, 360 * .pi * .pi, accuracy: 1e-5)
        for profile: Curve in [.circle(center: Point2(0, 1), radius: 3), .circle(center: .zero, radius: 20)] {
            var entity = circle
            entity.curve = profile
            try await assertGeometryFailure("Accepted an invalid circular sweep profile.") {
                _ = try await geometry.sweep(entity, frame: frame, path: [route], pathFrame: pathFrame,
                parameters: parameters, id: sweepID)
            } verify: { failure in XCTAssertEqual(failure.fields, [.profile], failure.message) }
        }
        try await assertGeometryFailure("Accepted a mixed route with a complete circle.") {
            let mixed = try SweepParameters(pathEntityIds: [route.id, unrelatedLine.id])
            _ = try await geometry.sweep(circle, frame: frame, path: wire.entities, pathFrame: pathFrame,
            parameters: mixed, id: sweepID)
        } verify: { failure in XCTAssertEqual(failure.fields, [.path], failure.message) }
    }

    @MainActor func testRotatedRectangularSweepCarriesAnOpenSectionAlongACubicPath() async throws {
        let service = geometry, history = makeHistory(geometry: service), pathFrame = SketchFrame(.xy)
        let segment = SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, 4), end: Point2(36, 12)))
        let path = Feature(.sketch(.init(frame: pathFrame, draft: SketchDraft(entities: [segment]), planeOffset: 7)),
                           inputs: [.datum(.xy)])
        let frame = try SketchFrame.perpendicularToPath(segment.curve, at: .start, in: pathFrame.offsetAlongNormal(by: 7))
        let angle = Double.pi / 6
        func rotate(_ point: Point2) -> Point2 {
            Point2(point.x * cos(angle) - point.y * sin(angle), point.x * sin(angle) + point.y * cos(angle))
        }
        let corners = [Point2(-3, -5), Point2(3, -5), Point2(3, 5), Point2(-3, 5)].map(rotate)
        let sides = zip(corners, corners.dropFirst() + [corners[0]]).map { SketchEntity(.line($0.0, $0.1)) }
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: sides))),
                              inputs: [.pathNormal(path.id, segment.id, .start)])
        let definition = try SweepParameters(pathEntityIds: [segment.id], wallThickness: 0.75)
        let sweep = Feature(.sweep(definition), inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let body = try firstBody(in: history)
        let slope = 2.0 / 3.0, length = 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope), ring = 60 - 8.5 * 4.5
        assertSolid(body.scene.properties, volume: ring * length, volumeAccuracy: 1e-4)
        let start = try await body.planarFace(normal: SIMD3(-1, 0, 0), offset: 0, geometry: service)
        let endNormal = simd_normalize(SIMD3<Double>(36, 24, 0)), endCenter = SIMD3<Double>(36, 12, 7)
        let end = try await body.planarFace(normal: endNormal, offset: simd_dot(endCenter, endNormal), geometry: service)
        for (key, center) in [(start, frame.origin), (end, endCenter)] {
            let face = try await service.measure(body.scene.solid, key: key, kind: .area)
            XCTAssertEqual(face.0, ring, accuracy: 1e-6)
            assertDistance(face.1, center, accuracy: 1e-6)
            let containsCenter = try await service.contains(center, onPlanarFace: key, of: body.scene.solid)
            XCTAssertFalse(containsCenter)
        }
        let cornerWall = try await service.contains(frame.world(rotate(Point2(2.8, 4.8))), onPlanarFace: start, of: body.scene.solid)
        XCTAssertTrue(cornerWall)
    }

    @MainActor func testDisplayMeshClassifiesBoxEdgesAndCylinderSeamsWithoutChangingMeasurement() async throws {
        let box = try await geometry.box(width: 10, depth: 8, height: 6)
        let boxMesh = try await geometry.mesh(for: box)
        XCTAssertEqual(boxMesh.edges.count, 12)
        XCTAssertEqual(Set(boxMesh.edges.map(\.key)), Set(UInt32(1)...12))
        XCTAssertTrue(boxMesh.edges.allSatisfy { $0.role == .feature })
        XCTAssertEqual(boxMesh.cornerRoles, Array(repeating: .feature, count: 8))
        let corners = [Point2.zero, Point2(8, 0), Point2(16, 0.0008), Point2(16, 6), Point2(0, 6)]
        let lines = zip(corners, corners.dropFirst() + [corners[0]]).map { SketchEntity(.line($0.0, $0.1)) }
        let shallowDraft = SketchDraft(entities: lines)
        let shallowSolids = try await geometry.extrude(shallowDraft, frame: SketchFrame(.xy), distance: 6)
        let shallow = try XCTUnwrap(shallowSolids.first?.solid)
        let shallowMesh = try await geometry.mesh(for: shallow)
        let crease = try XCTUnwrap(shallowMesh.edges.first { edge in
            shallowMesh.edgePoints[edge.points].allSatisfy { point in
                let world = shallowMesh.worldPoint(point)
                return abs(world.x - 8) < 1e-8 && abs(world.y) < 1e-8
            }
        })
        XCTAssertEqual(crease.role, .feature)
        let draft = SketchDraft.circleDraft(.zero, radius: 3)
        let extrusions = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 9)
        let cylinder = try XCTUnwrap(extrusions.first?.solid)
        let mesh = try await geometry.mesh(for: cylinder)
        let seam = try XCTUnwrap(mesh.edges.first { $0.role == .seam })
        XCTAssertEqual(mesh.edges.count, 3)
        XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, 1)
        XCTAssertEqual(mesh.cornerRoles, [.feature, .feature])
        XCTAssertGreaterThanOrEqual(seam.points.count, 2)
        let seamMeasure = try await geometry.measure(cylinder, key: "", kind: .length, meshOrdinal: seam.key)
        XCTAssertEqual(seamMeasure.0, 9, accuracy: 1e-8)
        XCTAssertEqual(mesh.circularEdges.count, 2)
        for rim in mesh.circularEdges {
            let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
            XCTAssertEqual(edge.role, .feature)
            let reference = try XCTUnwrap(mesh.edgeReferences[edge.key])
            let diameter = try await geometry.diameter(of: cylinder, key: reference, source: .edge)
            XCTAssertEqual(diameter, 6, accuracy: 1e-8)
        }
        let section = try await geometry.section(of: cylinder, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, 9 * .pi, accuracy: 1e-6)
        XCTAssertFalse(cut.mesh.edges.isEmpty)
        XCTAssertTrue(cut.mesh.edges.allSatisfy { $0.role == .feature })
    }

    @MainActor func testSweepMeshDistinguishesNamedTangentRimsFromCapEdgesAndPeriodicSeams() async throws {
        let history = makeHistory(), section = sweepSection(), segments = sweepElbow(), path = sweepPath(segments)
        let route = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(route), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, sweep], to: history)
        let body = try firstBody(in: history)
        func check(_ mesh: DisplayMesh, solid: Solid, start: SIMD3<Double>, joint: SIMD3<Double>) async throws {
            XCTAssertEqual(mesh.edges.filter { $0.role == .feature }.count, 2)
            XCTAssertEqual(mesh.edges.filter { $0.role == .tangent }.count, 2)
            XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, 3)
            XCTAssertEqual(Set(mesh.edges.map(\.key)).count, mesh.edges.count)
            XCTAssertEqual(mesh.cornerRoles.count, mesh.corners.count)
            XCTAssertEqual(mesh.cornerRoles.filter { $0 == .feature }.count, 2)
            XCTAssertEqual(mesh.cornerRoles.filter { $0 == .tangent }.count, 2)
            func undirected(_ first: UInt32, _ second: UInt32) -> SIMD2<UInt32> { SIMD2(min(first, second), max(first, second)) }
            var triangleEdges: Set<SIMD2<UInt32>> = []
            for offset in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.indices[offset], b = mesh.indices[offset + 1], c = mesh.indices[offset + 2]
                triangleEdges.insert(undirected(a, b))
                triangleEdges.insert(undirected(b, c))
                triangleEdges.insert(undirected(c, a))
            }
            for edge in mesh.edges where edge.role != .seam {
                XCTAssertGreaterThanOrEqual(edge.points.count, 2)
                XCTAssertLessThanOrEqual(edge.points.upperBound, mesh.edgePoints.count)
                guard edge.displayIndices.count >= 2, edge.displayIndices.upperBound <= mesh.edgeDisplayIndices.count else {
                    XCTFail("Expected a tessellated outline for sweep edge \(edge.key).")
                    continue
                }
                let outline = mesh.edgeDisplayIndices[edge.displayIndices]
                for (first, second) in zip(outline, outline.dropFirst()) {
                    XCTAssertTrue(triangleEdges.contains(undirected(first, second)), "Sweep edge \(edge.key) leaves the face triangulation.")
                }
            }
            for (center, role) in [(start, DisplayMesh.Edge.Role.feature), (joint, .tangent)] {
                let rim = try XCTUnwrap(mesh.circularEdges.first { simd_distance(mesh.worldPoint($0.center), center) < 1e-8 })
                let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
                XCTAssertEqual(edge.role, role)
                let reference = try XCTUnwrap(mesh.edgeReferences[edge.key])
                let reading = try await geometry.measure(solid, key: reference, kind: .length)
                XCTAssertEqual(reading.0, 6 * .pi, accuracy: 1e-8)
                XCTAssertLessThan(simd_distance(reading.1, center), 1e-8)
            }
        }
        try await check(body.scene.mesh, solid: body.scene.solid, start: .zero, joint: SIMD3(12, 0, 0))
        let shift = SIMD3<Double>(13, -7, 8), transform = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: shift)
        let moved = try await geometry.transform(body.scene.solid, by: transform)
        let movedMesh = try await geometry.mesh(for: moved)
        try await check(movedMesh, solid: moved, start: shift, joint: shift + SIMD3(0, 12, 0))
    }

    @MainActor func testCircularAlignmentRevealsTangentRimsOnlyWhilePicking() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let section = sweepSection(), segments = Array(sweepElbow().prefix(2)), path = sweepPath(segments)
        let sweep = Feature(.sweep(try .init(pathEntityIds: segments.map(\.id))), inputs: [.profile(section.id), .profile(path.id)])
        let cylinderProfile = Feature.sketch(try .circle(center: Point2(-20, 0), radius: 4, positioned: true))
        let cylinderExtrude = Feature.extrude(cylinderProfile.id, distance: 8)
        try await append([section, path, sweep, cylinderProfile, cylinderExtrude], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let elbow = try bodyFor(sweep.id, in: document.part), cylinder = try bodyFor(cylinderExtrude.id, in: document.part)
        let mesh = elbow.scene.mesh, joint = SIMD3<Double>(12, 0, 0)
        let rim = try XCTUnwrap(mesh.circularEdges.first { simd_distance(mesh.worldPoint($0.center), joint) < 1e-8 })
        XCTAssertEqual(mesh.edges.first { $0.key == rim.key }?.role, .tangent)
        let reference = try XCTUnwrap(mesh.edgeReferences[rim.key])
        let expected = FeatureInput.edge(elbow.version, reference)
        let size = CGSize(width: 800, height: 600), pointOnRim = joint + SIMD3(0, 0, rim.radius)
        document.orient(.top, animated: false)
        let revision = document.part.package.manifest.revision

        func pickRim(_ role: ModelCommand.AlignmentRole, file: StaticString = #filePath, line: UInt = #line) throws {
            document.toggleAlignmentReferencePicking(role)
            XCTAssertTrue(document.isPickingAlignmentReference(role), file: file, line: line)
            XCTAssertTrue(document.viewportShowsTangentEdges, file: file, line: line)
            XCTAssertFalse(document.showsTangentEdges, file: file, line: line)
            let choices = try XCTUnwrap(document.circularAlignmentPickEdges, file: file, line: line)
            XCTAssertTrue(choices.contains(.init(body: elbow.version, key: reference)), file: file, line: line)
            let cursor = document.camera.screenPoint(pointOnRim, in: size)
            guard case .solid(let pick)? = ViewportPick.findSelection(
                point: cursor, size: size, camera: document.camera, bodies: document.visibleGeometry,
                kind: .edge, persistentEdgesOnly: true, circularEdgesOnly: true, allowedEdges: choices,
                showsTangentEdges: document.viewportShowsTangentEdges
            ) else { return XCTFail("Expected the visible tangent rim.", file: file, line: line) }
            XCTAssertEqual(pick.version, elbow.version, file: file, line: line)
            XCTAssertEqual(pick.key, reference, file: file, line: line)
            document.selectCurrent(pick)
            XCTAssertEqual(document.command?.alignmentReference(for: role), expected, file: file, line: line)
            XCTAssertFalse(document.isPickingAlignmentReference(role), file: file, line: line)
            XCTAssertFalse(document.viewportShowsTangentEdges, file: file, line: line)
        }

        document.selectBody(elbow.id)
        document.beginAlignment(.circularEdges)
        XCTAssertFalse(document.viewportShowsTangentEdges)
        document.toggleAlignmentReferencePicking(.moving)
        XCTAssertTrue(document.viewportShowsTangentEdges)
        document.cancelCommand()
        XCTAssertFalse(document.isPickingAlignmentReference(.moving))
        XCTAssertFalse(document.viewportShowsTangentEdges)
        try pickRim(.moving)
        document.cancelEditing()

        document.selectBody(cylinder.id)
        document.beginAlignment(.circularEdges)
        try pickRim(.fixed)
        document.toggleTangentEdges()
        document.toggleAlignmentReferencePicking(.fixed)
        XCTAssertTrue(document.isPickingAlignmentReference(.fixed))
        document.cancelCommand()
        XCTAssertFalse(document.isPickingAlignmentReference(.fixed))
        XCTAssertTrue(document.showsTangentEdges)
        XCTAssertTrue(document.viewportShowsTangentEdges)
        XCTAssertEqual(document.command?.alignmentFixedReference, expected)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    @MainActor func testSingleArcSweepPlacesItsCapsAtBothPathEndpoints() async throws {
        let history = makeHistory(), section = sweepSection()
        let bend = SketchEntity(.arc(center: Point2(0, 20), radius: 20, startAngle: 0, sweep: -Double.pi / 2))
        let path = sweepPath([bend]), parameters = try SweepParameters(pathEntityIds: [bend.id])
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, sweep], to: history)
        let elbow = try firstBody(in: history), circleArea = 9 * Double.pi, bendLength = 10 * Double.pi
        assertSolid(elbow.scene.properties, volume: circleArea * bendLength, volumeAccuracy: 1e-7)
        XCTAssertEqual(elbow.scene.mesh.planarFaceKeys.count, 2)
        let start = try await elbow.planarFace(normal: SIMD3(-1, 0, 0), offset: 0, geometry: geometry)
        let end = try await elbow.planarFace(normal: SIMD3(0, 1, 0), offset: 20, geometry: geometry)
        XCTAssertNotEqual(start, end)
        let lastFace = try await geometry.measure(elbow.scene.solid, key: end, kind: .area)
        XCTAssertEqual(lastFace.0, circleArea, accuracy: 1e-7)
        assertDistance(lastFace.1, SIMD3(20, 20, 0), accuracy: 1e-8)
    }

    @MainActor func testSplineSweepFromEndKeepsCapsAndBoreThroughPathEditAndReopen() async throws {
        let history = makeHistory(), basis = SketchFrame(.xy), offset = 7.0, segmentID = CADID()
        func segment(height: Double) -> SketchEntity {
            // Degree-elevate the parabola x = 36t, y = height*t² to a cubic.
            SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, height / 3),
                                 end: Point2(36, height)), id: segmentID)
        }
        func pathDefinition(height: Double) -> Feature.Parameters {
            .sketch(.init(frame: basis, draft: SketchDraft(entities: [segment(height: height)]), planeOffset: offset))
        }
        let path = Feature(pathDefinition(height: 12), inputs: [.datum(.xy)])
        let support = FeatureInput.pathNormal(path.id, segmentID, .end)
        let start = try SketchFrame.perpendicularToPath(segment(height: 12).curve, at: .end, in: basis.offsetAlongNormal(by: offset))
        let section = Feature(.sketch(.init(frame: start, draft: SketchDraft.circleDraft(.zero, radius: 3))),
                              inputs: [support])
        let solid = try SweepParameters(pathEntityIds: [segmentID])
        let tube = try SweepParameters(pathEntityIds: [segmentID], wallThickness: 1)
        let sweep = Feature(.sweep(solid), inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let original = try firstBody(in: history)
        let pathIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == path.id })
        let sweepIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == sweep.id })
        let farNormal = SIMD3<Double>(-1, 0, 0), nearNormal = simd_normalize(SIMD3<Double>(36, 24, 0))
        let startKey = try await original.planarFace(normal: nearNormal, offset: simd_dot(nearNormal, start.origin), geometry: geometry)
        let endKey = try await original.planarFace(normal: farNormal, offset: 0, geometry: geometry)
        XCTAssertNotEqual(startKey, endKey)
        let capFrame = try await geometry.frame(of: startKey, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, startKey)], to: history)
        func check(_ part: PartEvaluation, height: Double, hollow: Bool) async throws {
            assertValid(part, section.id, sweep.id, witness.id)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(part.active[original.id], original.version)
            let body = try XCTUnwrap(part.versions[original.version]), placed = try XCTUnwrap(part.sketches[section.id])
            let outAtStart = simd_normalize(SIMD3<Double>(36, 2 * height, 0))
            let centerAtStart = SIMD3<Double>(36, height, offset)
            assertDistance(placed.frame.origin, centerAtStart, accuracy: 1e-9)
            assertDistance(placed.frame.normal, -outAtStart, accuracy: 1e-9)
            let area = (hollow ? 5.0 : 9.0) * Double.pi, slope = 2 * height / 36
            let length = 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
            assertSolid(body.scene.properties, volume: area * length, volumeAccuracy: 1e-4)
            let rimRadii = body.scene.mesh.circularEdges.map(\.radius).sorted()
            XCTAssertEqual(rimRadii.count, hollow ? 4 : 2)
            for (actual, expected) in zip(rimRadii, hollow ? [2.0, 2, 3, 3] : [3.0, 3]) {
                XCTAssertEqual(actual, expected, accuracy: 1e-9)
            }
            for (key, center, normal) in [(startKey, centerAtStart, outAtStart), (endKey, SIMD3<Double>(0, 0, offset), farNormal)] {
                let face = try await geometry.plane(ofFace: key, on: body.scene.solid)
                assertDistance(face.normal, normal, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(face.origin - center, normal), 0, accuracy: 1e-8)
                let (faceArea, centroid) = try await geometry.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(faceArea, area, accuracy: 1e-7)
                assertDistance(centroid, center, accuracy: 1e-7)
                let includesCenter = try await geometry.contains(center, onPlanarFace: key, of: body.scene.solid)
                let includesWall = try await geometry.contains(center + SIMD3<Double>(0, 0, 2.5), onPlanarFace: key, of: body.scene.solid)
                XCTAssertEqual(includesCenter, !hollow)
                XCTAssertTrue(includesWall)
            }
        }
        try await check(history.current, height: 12, hollow: false)
        var hollow = history.current.package
        hollow.manifest.features[sweepIndex].parameters = .sweep(tube)
        try history.commit(try await history.prepare(hollow, editing: sweep.id))
        try await check(history.current, height: 12, hollow: true)
        try await edit(history, editing: path.id, checkDownstream: true) { $0.manifest.features[pathIndex].parameters = pathDefinition(height: 18) }
        try await check(history.current, height: 18, hollow: true)
        history.undo()
        try await check(history.current, height: 12, hollow: true)
        history.redo()
        let reopened = try await roundTrip(history, named: "Spline Sweep.maccad")
        XCTAssertEqual(reopened.package.manifest.features[sweepIndex].parameters, .sweep(tube))
        try await check(reopened, height: 18, hollow: true)
    }

    func testSplinePathNormalUsesLimitingDirectionAtStationaryEndpoint() throws {
        let basis = SketchFrame(.xz).offsetAlongNormal(by: 5)
        let first = Point2(2, 3), second = Point2(6, 11), last = Point2(16, 5)
        let forward = Curve.spline(start: first, control1: first, control2: second, end: last)
        let reversed = Curve.spline(start: last, control1: second, control2: first, end: first)
        let fromStart = try SketchFrame.perpendicularToPath(forward, at: .start, in: basis)
        let fromEnd = try SketchFrame.perpendicularToPath(reversed, at: .end, in: basis)
        let normal = simd_normalize(SIMD3<Double>(4, 0, 8))
        for frame in [fromStart, fromEnd] {
            XCTAssertEqual(frame.origin, SIMD3<Double>(2, -5, 3))
            XCTAssertEqual(frame.xDirection, basis.normal)
            assertDistance(frame.normal, normal, accuracy: 1e-9)
        }
    }

    @MainActor func testSplineSweepAcceptsTangentMixedPathAndRejectsKinkOrTightBend() async throws {
        let history = makeHistory(), basis = SketchFrame(.xy), line = SketchEntity(.line(.zero, Point2(-10, 0)))
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, 4), end: Point2(36, 12)))
        let pathDraft = SketchDraft(entities: [spline, line])
        let route = try SweepParameters.connectedPath(in: pathDraft, startingAt: line.id, near: Point2(-10, 0))
        XCTAssertEqual(route, [line.id, spline.id])
        let path = Feature(.sketch(.init(frame: basis, draft: pathDraft)), inputs: [.datum(.xy)])
        let frame = try SketchFrame.perpendicularToPath(line.curve, at: .end, in: basis)
        let circle = SketchEntity(.circle(center: .zero, radius: 3))
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]))),
                              inputs: [.pathNormal(path.id, line.id, .end)])
        let sweep = Feature(.sweep(try SweepParameters(pathEntityIds: route)), inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let body = try firstBody(in: history)
        let slope = 2.0 / 3.0, length = 10 + 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
        XCTAssertEqual(body.scene.properties.volume, 9 * .pi * length, accuracy: 1e-4)
        let kink = SketchEntity(.line(.zero, Point2(-10, 1)), id: line.id)
        let tight = SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, 100), end: Point2(36, 300)),
                                 id: spline.id)
        let committed = history.current.package.manifest
        let pathIndex = try XCTUnwrap(committed.features.firstIndex { $0.id == path.id })
        for (entities, field) in [([spline, kink], ModelInputError.Field.path), ([tight, line], .profile)] {
            var edited = history.current.package
            edited.manifest.features[pathIndex].parameters = .sketch(.init(frame: basis, draft: SketchDraft(entities: entities)))
            try await assertGeometryFailure("Accepted a path that is invalid for the section radius or tangent.") { _ = try await history.prepare(edited, editing: sweep.id) } verify: { XCTAssertEqual($0.fields, [field], $0.message) }
            XCTAssertEqual(history.current.package.manifest, committed)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid)
        }
    }

    @MainActor func testHollowSweepReplaysSourceEditsAndNamedThicknessWithOriginalCap() async throws {
        let history = makeHistory(), section = sweepSection(), segments = sweepElbow(), path = sweepPath(segments)
        func wall(_ thickness: String) throws -> DocumentParameter {
            try .init(name: "tube_wall", kind: .length, formula: .init(thickness, unit: .mm))
        }
        try await setParameters(try [wall("1 mm")], in: history)
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id), wallThickness: 1)
        let formula = try ParameterFormula("tube_wall", unit: .mm)
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)],
                            expressions: [.init(field: .amount, formula: formula)])
        try await append([section, path, sweep], to: history)
        let original = try firstBody(in: history), normal = SIMD3<Double>(0, 1, 0)
        let cap = try await original.planarFace(normal: normal, offset: 35, geometry: geometry)
        let frame = try await geometry.frame(of: cap, on: original.scene.solid)
        let draft = try SketchDraft.rectangle(.zero, Point2(2, 1))
        let witness = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.face(original.version, cap)], to: history)
        func check(_ part: PartEvaluation, radius: Double, thickness: Double, extraLength: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            assertValid(part, sweep.id, witness.id)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let storedSweep = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            guard case .sweep(let definition) = storedSweep.parameters else { return XCTFail("Expected a saved sweep.") }
            XCTAssertEqual(definition.pathEntityIds, parameters.pathEntityIds)
            XCTAssertEqual(definition.wallThickness, thickness)
            XCTAssertEqual(storedSweep.expressions.first?.formula, try formula.bindingParameters(to: part.package.manifest.parameterIDsByName))
            let body = try XCTUnwrap(part.versions[original.version])
            let bore = radius - thickness, ringArea = Double.pi * (radius * radius - bore * bore)
            let length = 27 + 10 * Double.pi + extraLength
            assertSolid(body.scene.properties, volume: ringArea * length, volumeAccuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.y, 35 + extraLength, accuracy: 1e-8)
            let face = try await geometry.measure(body.scene.solid, key: cap, kind: .area)
            XCTAssertEqual(face.0, ringArea, accuracy: 1e-7)
            let plane = try await geometry.plane(ofFace: cap, on: body.scene.solid)
            assertDistance(plane.normal, normal, accuracy: 1e-8)
            XCTAssertEqual(plane.origin.y, 35 + extraLength, accuracy: 1e-8)
        }
        try await check(history.current, radius: 3, thickness: 1, extraLength: 0)
        try await edit(history, editing: sweep.id) { $0.manifest.setParameters(try [wall("1.5 mm")]) }
        try await check(history.current, radius: 3, thickness: 1.5, extraLength: 0)
        var edited = history.current.package
        let sectionIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == section.id })
        let pathIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == path.id })
        guard case .sketch(let profile) = edited.manifest.features[sectionIndex].parameters else {
            return XCTFail("Expected the source circle.")
        }
        var resized = profile.draft
        resized.entities[0].curve = .circle(center: .zero, radius: 4)
        edited.manifest.features[sectionIndex].parameters = .sketch(.init(frame: profile.frame, draft: resized))
        var extended = segments
        extended[2].curve = .line(Point2(32, 43), Point2(32, 20))
        edited.manifest.features[pathIndex].parameters = sweepPath(extended).parameters
        let updated = try await history.prepare(edited, editing: path.id)
        XCTAssertTrue(updated.downstreamProblems.isEmpty, updated.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(updated)
        try await check(history.current, radius: 4, thickness: 1.5, extraLength: 8)
        history.undo()
        try await check(history.current, radius: 3, thickness: 1.5, extraLength: 0)
        history.redo()
        try await check(history.current, radius: 4, thickness: 1.5, extraLength: 8)
        let reopened = try await roundTrip(history, named: "Hollow Sweep.maccad")
        try await check(reopened, radius: 4, thickness: 1.5, extraLength: 8)
    }

    @MainActor func testSweepRejectsInvalidGeometryWithoutReplacingTheCommittedSolid() async throws {
        let history = makeHistory(), section = sweepSection(), segments = sweepElbow(), path = sweepPath(segments)
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, sweep], to: history)
        let original = history.current.package.manifest, body = try firstBody(in: history)
        let sectionIndex = try XCTUnwrap(original.features.firstIndex { $0.id == section.id })
        let pathIndex = try XCTUnwrap(original.features.firstIndex { $0.id == path.id })
        let sweepIndex = try XCTUnwrap(original.features.firstIndex { $0.id == sweep.id })
        let disconnected = [segments[0], SketchEntity(.line(Point2(13, 0), Point2(25, 0)))]
        let corner = [segments[0], SketchEntity(.line(Point2(12, 0), Point2(12, 20)))]
        let crossingRoute = [SketchEntity(.line(.zero, Point2(20, 0))),
            SketchEntity(.arc(center: Point2(20, 5), radius: 5, startAngle: -Double.pi / 2, sweep: Double.pi / 2)),
            SketchEntity(.line(Point2(25, 5), Point2(25, 15))),
            SketchEntity(.arc(center: Point2(20, 15), radius: 5, startAngle: 0, sweep: Double.pi / 2)),
            SketchEntity(.line(Point2(20, 20), Point2(5, 20))),
            SketchEntity(.arc(center: Point2(5, 15), radius: 5, startAngle: Double.pi / 2, sweep: Double.pi / 2)),
            SketchEntity(.line(Point2(0, 15), Point2(0, -5)))
        ]
        let rejected: [(label: String, route: [SketchEntity], definition: Feature, wall: Double?, field: ModelInputError.Field)] = [
            ("section plane parallel to the path", segments, sweepSection(datum: .xz), nil, .profile),
            ("section center away from the endpoint", segments, sweepSection(center: Point2(0, 1)), nil, .profile),
            ("gapped route", disconnected, section, nil, .path),
            ("untangent join", corner, section, nil, .path),
            ("nonadjacent route collision", crossingRoute, section, nil, .path),
            ("closed bore", segments, section, 3, .amount)
        ]
        for test in rejected {
            var edit = history.current.package
            edit.manifest.features[sectionIndex].parameters = test.definition.parameters
            edit.manifest.features[sectionIndex].inputs = test.definition.inputs
            edit.manifest.features[pathIndex].parameters = sweepPath(test.route).parameters
            let parameters = try SweepParameters(pathEntityIds: test.route.map(\.id), wallThickness: test.wall)
            edit.manifest.features[sweepIndex].parameters = .sweep(parameters)
            try await assertGeometryFailure("Accepted \(test.label).") { _ = try await history.prepare(edit, editing: sweep.id) } verify: { XCTAssertEqual($0.fields, [test.field], "\(test.label): \($0.message)") }
            XCTAssertEqual(history.current.package.manifest, original, test.label)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid, test.label)
        }
    }

    @MainActor func testSweepBlocksOnDeletedPathEntityAndRepairsWithNewReference() async throws {
        let history = makeHistory(), section = sweepSection(), segments = sweepElbow(), path = sweepPath(segments)
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, sweep], to: history)
        let original = try firstBody(in: history), records = history.current.package.manifest.bodies
        var updated = history.current.package
        let pathIndex = try XCTUnwrap(updated.manifest.features.firstIndex { $0.id == path.id })
        let replacement = SketchEntity(segments[1].curve), replacementRoute = [segments[0], replacement, segments[2]]
        let branch = SketchEntity(.line(Point2(12, 0), Point2(17, 0)))
        updated.manifest.features[pathIndex].parameters = sweepPath(replacementRoute + [branch]).parameters
        let blocked = try await history.prepare(updated, editing: path.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [sweep.id])
        assertBlocked(blocked.result, feature: sweep.id, fields: [.path])
        XCTAssertNil(blocked.result.active[original.id])
        XCTAssertEqual(blocked.result.package.manifest.bodies, records)
        try history.commit(blocked)
        let reopened = try await roundTrip(history, named: "Blocked Sweep.maccad")
        XCTAssertEqual(reopened.states[sweep.id], blocked.result.states[sweep.id])
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == sweep.id }?.parameters, .sweep(parameters))
        XCTAssertEqual(reopened.blockedInputIndex(for: sweep.id), 1)
        let document = try await openDocument(copyOf: reopened.package), baseline = document.part.package.manifest
        document.editFeature(sweep.id)
        XCTAssertEqual(document.inputIssue?.subshapeKey, segments[1].id.description)
        let draft = try XCTUnwrap(document.command?.sweep)
        XCTAssertEqual(document.sweepPathReplacementOptions(for: draft, at: 1).map(\.id), [replacement.id, branch.id])
        document.setSweepStart(segments[0].id)
        XCTAssertTrue(document.command?.sweep.routeIssue?.message.contains("branches") == true)
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.editFeature(sweep.id)
        document.toggleSweepPathReplacement(at: 1)
        let reference = ViewportSketchPath.Reference(profile: path.id, entity: replacement.id, isAxis: false)
        let branchReference = ViewportSketchPath.Reference(profile: path.id, entity: branch.id, isAxis: false)
        XCTAssertEqual(document.viewportSweepPathReplacements, [reference, branchReference])
        XCTAssertFalse(document.canPreviewCommand)
        document.selectSketchPath(.init(profile: path.id, entity: segments[0].id, isAxis: false),
                                  additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.sweep.pathEntities, parameters.pathEntityIds)
        document.cancelCommand()
        XCTAssertNil(document.sweepPathReplacementIndex)
        XCTAssertEqual(document.command?.sweep.pathEntities, parameters.pathEntityIds)

        document.replaceSweepPathSegment(at: 1, with: branch.id)
        await document.previewAndWait()
        XCTAssertFalse(document.canApplyPreview, "The branch does not reach the last segment.")
        XCTAssertEqual(document.inputIssue?.fields, [.path])
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.toggleSweepPathReplacement(at: 1)
        XCTAssertEqual(document.viewportSweepPathReplacements, [reference])
        document.selectSketchPath(reference, additive: false, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertNil(document.sweepPathReplacementIndex)
        XCTAssertEqual(document.command?.sweep.pathEntities, replacementRoute.map(\.id))
        if !document.canApplyPreview { await document.previewAndAssert() }
        document.applyPreview()

        let restored = try SweepParameters(pathEntityIds: replacementRoute.map(\.id))
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == sweep.id }?.parameters, .sweep(restored))
        let repaired = try firstBody(in: document.part)
        XCTAssertEqual(repaired.version, original.version)
        XCTAssertEqual(repaired.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.part.blockedInputIndex(for: sweep.id), 1)
        document.redo()
        XCTAssertEqual(document.part.active[original.id], original.version)

        let file = try temporaryFolder().appendingPathComponent("Repaired Sweep.maccad")
        _ = try await NativePackage.save(document.part.package, to: file)
        let saved = try await openDocument(at: file)
        XCTAssertEqual(saved.part.package.manifest.features.first { $0.id == sweep.id }?.parameters, .sweep(restored))
        XCTAssertEqual(saved.part.active[original.id], original.version)
    }

    @MainActor func testSweepSectionRepairKeepsTheAuthoredRouteUntilRetrace() async throws {
        let history = makeHistory()
        let first = SketchEntity(.line(.zero, Point2(10, 0)))
        let second = SketchEntity(.line(Point2(10, 0), Point2(20, 0)))
        let extensionSegment = SketchEntity(.line(Point2(20, 0), Point2(30, 0)))
        let path = sweepPath([first, second])
        var originalSection = sweepSection(), replacement = sweepSection()
        originalSection.name = "Original Section"; replacement.name = "Compatible Section"
        let position = SketchPathEndpoint.distanceFromEnd, distance = 4.0
        let frame = try SketchFrame.perpendicularToPath(first.curve, at: position, in: SketchFrame(.xy), pathDistance: distance)
        let oppositeStation = Feature(.sketch(.init(frame: frame, draft: SketchDraft.circleDraft(.zero, radius: 3),
                                                   pathDistance: distance)),
                                      inputs: [.pathNormal(path.id, first.id, position)], name: "Opposite Station")
        let route = [first.id, second.id]
        let sweep = Feature(.sweep(try .init(pathEntityIds: route)),
                            inputs: [.profile(originalSection.id), .profile(path.id)], name: "Two-Segment Sweep")
        try await append([path, originalSection, replacement, oppositeStation, sweep], to: history)
        let bodyVersion = try firstBody(in: history).version
        let area = 9 * Double.pi

        try await editFeature(path.id, in: history, checkDownstream: true) {
            $0.parameters = sweepPath([first, second, extensionSegment]).parameters
        }
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 20 * area, accuracy: 1e-7)
        try await edit(history, deletingOrSuppressing: originalSection.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == originalSection.id })
            package.manifest.features[index].enabled = false
        }

        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        func storedSweep(in part: PartEvaluation) throws -> Feature {
            try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
        }
        func checkRepaired(_ part: PartEvaluation, route: [CADID], length: Double) throws {
            XCTAssertEqual(part.states[sweep.id], .valid)
            let saved = try storedSweep(in: part)
            XCTAssertEqual(saved.inputs, [.profile(replacement.id), .profile(path.id)])
            XCTAssertEqual(saved.parameters, .sweep(try .init(pathEntityIds: route)))
            let body = try firstBody(in: part)
            XCTAssertEqual(body.version, bodyVersion)
            XCTAssertEqual(body.scene.properties.volume, length * area, accuracy: 1e-7)
        }
        assertBlocked(document.part, feature: sweep.id, fields: [.profile])
        document.editFeature(sweep.id)
        XCTAssertEqual(document.command?.sweep.route, .connected)
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])

        document.setSweepSection(replacement.id)
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        await document.previewAndAssert()
        let proposed = try XCTUnwrap(document.preview?.result)
        try checkRepaired(proposed, route: route, length: 20)
        let displayed = try firstBody(in: proposed).scene.solid

        document.setSweepSection(oppositeStation.id)
        await document.previewAndWait()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(document.inputIssue?.fields, [.path])
        XCTAssertEqual(document.inputIssue?.subshapeKey, second.id.description)
        XCTAssertTrue(document.visibleGeometry.contains { $0.scene.solid === displayed })

        document.setSweepSection(replacement.id)
        await document.previewAndAssert()
        document.applyPreview()
        try checkRepaired(document.part, route: route, length: 20)
        document.undo()
        assertBlocked(document.part, feature: sweep.id, fields: [.profile])
        XCTAssertEqual(try storedSweep(in: document.part).inputs, sweep.inputs)
        XCTAssertFalse(document.canUndo)
        document.redo()
        try checkRepaired(document.part, route: route, length: 20)

        let reopened = try await saveAndReopenDocument(document, named: "Repaired Sweep Section.maccad").document
        defer { reopened.cancelOperations() }
        try checkRepaired(reopened.part, route: route, length: 20)
        reopened.editFeature(sweep.id)
        reopened.setSweepStart(first.id) // Retrace uses the existing start segment.
        let extended = route + [extensionSegment.id]
        XCTAssertEqual(reopened.command?.sweep.pathEntities, extended)
        await reopened.previewAndAssert()
        reopened.applyPreview()
        try checkRepaired(reopened.part, route: extended, length: 30)
    }

    @MainActor func testNewSweepTracesFromItsStartWhenTheSectionIsChosen() async throws {
        let history = makeHistory(), section = sweepSection()
        let first = SketchEntity(.line(.zero, Point2(10, 0)))
        let second = SketchEntity(.line(Point2(10, 0), Point2(20, 0)))
        let path = sweepPath([first, second])
        try await append([path, section], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectFeature(path.id)
        document.beginCommand(.sweep)
        XCTAssertEqual(document.command?.profile, section.id)
        XCTAssertEqual(document.command?.sweep.pathEntities, [first.id])
        document.setSweepSection(nil)
        document.setSweepRoute(.connected)
        XCTAssertEqual(document.command?.sweep.pathEntities, [first.id])
        document.setSweepSection(section.id)
        XCTAssertEqual(document.command?.sweep.pathEntities, [first.id, second.id])
        await document.previewAndAssert()
    }

    func testConnectedSweepDiscoversPathOrderAndRejectsBranches() throws {
        let segments = sweepElbow(), draft = SketchDraft(entities: Array(segments.reversed()))
        let route = try SweepParameters.connectedPath(in: draft, startingAt: segments[0].id, near: .zero)
        XCTAssertEqual(route, segments.map(\.id))
        let branch = SketchEntity(.line(Point2(12, 0), Point2(17, 0))), fork = SketchDraft(entities: segments + [branch])
        XCTAssertThrowsError(try SweepParameters.connectedPath(in: fork, startingAt: segments[0].id, near: .zero)) {
            XCTAssertEqual(($0 as? ModelInputError)?.fields, [.path])
        }
    }

    func testConnectedSweepTracesAClosedLoopInEitherDirectionAndRejectsABranch() throws {
        let segments = sweepStadium(radius: 12, length: 34), ids = segments.map(\.id), start = Point2(0, -12)
        let draft = SketchDraft(entities: Array(segments.reversed()))
        let forward = try SweepParameters.connectedPath(in: draft, startingAt: ids[0], near: start)
        let backward = try SweepParameters.connectedPath(in: draft, startingAt: ids[5], near: start)
        XCTAssertEqual(forward, ids)
        XCTAssertEqual(backward, Array(ids.reversed()))
        XCTAssertTrue(SweepParameters.pathIsClosed(in: draft, entities: forward, startingNear: start))
        XCTAssertTrue(SweepParameters.pathIsClosed(in: draft, entities: backward, startingNear: start))
        XCTAssertFalse(SweepParameters.pathIsClosed(in: draft, entities: Array(forward.dropLast()), startingNear: start))
        let branch = SketchEntity(.line(start, Point2(0, -20)))
        XCTAssertThrowsError(try SweepParameters.connectedPath(
            in: SketchDraft(entities: segments + [branch]), startingAt: ids[0], near: start
        )) { XCTAssertEqual(($0 as? ModelInputError)?.fields, [.path]) }
    }

    func testCustomCircleStationsResolveSignedAnglesInThePathFrame() throws {
        let path = SketchFrame(origin: SIMD3(5, -8, 12), xDirection: SIMD3(0.6, 0.8, 0), yDirection: SIMD3(0, 0, 1))
        let center = Point2(6, -3), radius = 25.0, circle = Curve.circle(center: center, radius: radius)
        for degrees in [37.0, -71.0, 307.0, -277.0] {
            let angle = degrees * .pi / 180
            let frame = try SketchFrame.perpendicularToPath(circle, at: .customAngle, in: path, circleAngle: angle)
            let radial = Point2(cos(angle), sin(angle)), tangent = -radial.y * path.xDirection + radial.x * path.yDirection
            assertDistance(frame.origin, path.world(center + radius * radial), accuracy: 1e-9)
            assertDistance(frame.normal, tangent, accuracy: 1e-9)
            XCTAssertEqual(frame.xDirection, path.normal)
            assertDistance(frame.yDirection, radial.x * path.xDirection + radial.y * path.yDirection, accuracy: 1e-9)
        }
        let cardinals: [(Double, SketchPathEndpoint)] = [
            (0, .start), (.pi / 2, .quarterTurn), (.pi, .halfTurn), (-.pi / 2, .threeQuarterTurn),
            (2 * .pi, .start), (-2 * .pi, .start)
        ]
        for (angle, preset) in cardinals {
            let expected = try SketchFrame.perpendicularToPath(circle, at: preset, in: path)
            let exact = try SketchFrame.perpendicularToPath(circle, at: .customAngle, in: path, circleAngle: angle)
            XCTAssertEqual(exact, expected)
        }
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(circle, at: .customAngle, in: path))
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(circle, at: .end, in: path))
        let line = Curve.line(.zero, Point2(10, 0))
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(line, at: .customAngle, in: path, circleAngle: .pi / 4))
        for angle in [(2 * Double.pi).nextUp, (-2 * Double.pi).nextDown, .infinity, .nan] {
            XCTAssertThrowsError(try SketchFrame.perpendicularToPath(circle, at: .customAngle, in: path, circleAngle: angle))
        }
    }

    func testOpenPathDistanceStationsUseArcLengthAndFaceTheRemainingSegment() throws {
        let basis = SketchFrame(origin: SIMD3(5, -8, 12), xDirection: SIMD3(0.6, 0.8, 0),
                                yDirection: SIMD3(0, 0, 1))

        func check(_ curve: Curve, length: Double, distance: Double, at point: Point2, toward tangent: Point2,
                   positionTolerance: Double = 1e-8) throws {
            let positions: [SketchPathEndpoint] = [.distanceFromStart, .distanceFromEnd]
            XCTAssertEqual(try SketchFrame.pathLength(curve), length, accuracy: positionTolerance)
            for position in positions {
                let fromStart = position == .distanceFromStart
                let travel = fromStart ? distance : length - distance
                let stationary = try SketchFrame.perpendicularToPath(curve, at: position, in: basis, pathDistance: travel)
                let forward = tangent.x * basis.xDirection + tangent.y * basis.yDirection
                let normal = fromStart ? forward : -forward
                XCTAssertEqual(simd_distance(stationary.origin, basis.world(point)), 0, accuracy: positionTolerance)
                XCTAssertEqual(simd_distance(stationary.normal, normal), 0, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(stationary.xDirection, basis.normal), 0, accuracy: 1e-9)

                let remaining = try SketchFrame.pathSegment(curve, at: position, distance: travel)
                let entry = try XCTUnwrap(remaining.point(fromStart ? .start : .end))
                XCTAssertEqual(simd_distance(entry, point), 0, accuracy: positionTolerance)
                let remoteEnd = fromStart ? SketchRef.Role.end : .start
                let retainedEnd = try XCTUnwrap(remaining.point(remoteEnd))
                let originalEnd = try XCTUnwrap(curve.point(remoteEnd))
                XCTAssertEqual(simd_distance(retainedEnd, originalEnd), 0, accuracy: positionTolerance)
                XCTAssertEqual(try SketchFrame.pathLength(remaining), length - travel, accuracy: positionTolerance)
            }
        }

        let line = Curve.line(Point2(3, 4), Point2(15, 20))
        try check(line, length: 20, distance: 6, at: Point2(6.6, 8.8), toward: Point2(0.6, 0.8))

        let center = Point2(6, 9)
        let radius = 10.0
        let start = Double.pi / 2
        let arc = Curve.arc(center: center, radius: radius, startAngle: start, sweep: -.pi / 2)
        let distance = 6.3
        let angle = start - distance / radius
        try check(arc, length: radius * .pi / 2, distance: distance,
                  at: center + radius * Point2(cos(angle), sin(angle)), toward: Point2(sin(angle), -cos(angle)))

        // These poles trace (10t, 12t²). Its analytic length distinguishes path length from the Bézier parameter.
        let cubic = Curve.spline(start: .zero, control1: Point2(10.0 / 3, 0),
                                 control2: Point2(20.0 / 3, 4), end: Point2(10, 12))
        func cubicLength(at t: Double) -> Double {
            let scaled = 24 * t / 10
            return (t * hypot(10, 24 * t) + (100.0 / 24) * asinh(scaled)) / 2
        }
        let t = 0.37
        let speed = simd_normalize(Point2(10, 24 * t))
        try check(cubic, length: cubicLength(at: 1), distance: cubicLength(at: t),
                  at: Point2(10 * t, 12 * t * t), toward: speed, positionTolerance: 2e-6)

        for value in [0.0, 0.0001, 19.9999, 20, 22, .infinity, .nan] {
            XCTAssertThrowsError(try SketchFrame.perpendicularToPath(line, at: .distanceFromStart,
                                                                     in: basis, pathDistance: value))
        }
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(line, at: .distanceFromEnd, in: basis))
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(line, at: .start, in: basis, pathDistance: 5))
        XCTAssertThrowsError(try SketchFrame.perpendicularToPath(.circle(center: .zero, radius: 10),
                                                                  at: .distanceFromEnd, in: basis, pathDistance: 5))
    }

    func testStraightPathStationsAcceptTheMinimumRemainingSpanInBothDirections() throws {
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let path = SketchFrame(.xy)
        let positions: [SketchPathEndpoint] = [.distanceFromStart, .distanceFromEnd]
        let segments = [(Point2(-10, 0), Point2.zero),
                        (Point2(90_000, -70_000), Point2(90_006, -69_992))]
        for (first, last) in segments {
            for (start, end) in [(first, last), (last, first)] {
                let line = Curve.line(start, end)
                let length = try SketchFrame.pathLength(line)
                let direction = simd_normalize(end - start)
                for position in positions {
                    let fromStart = position == .distanceFromStart
                    let remote = fromStart ? end : start
                    let inward = fromStart ? direction : -direction
                    let offset = length - minimum
                    let retained = try SketchFrame.pathSegment(line, at: position, distance: offset)
                    XCTAssertEqual(retained.point(fromStart ? .end : .start), remote)
                    XCTAssertEqual(try SketchFrame.pathLength(retained), minimum, accuracy: 2e-11)

                    let frame = try SketchFrame.perpendicularToPath(line, at: position, in: path, pathDistance: offset)
                    assertDistance(frame.origin, path.world(remote - inward * minimum), accuracy: 2e-11)
                    assertDistance(frame.normal, SIMD3(inward.x, inward.y, 0), accuracy: 2e-8)
                    XCTAssertThrowsError(try SketchFrame.pathSegment(line, at: position, distance: offset + 32 * length.ulp)) {
                        XCTAssertEqual(($0 as? GeometryFailure)?.fields, [.pathDistance])
                    }
                }
            }
        }
    }

    func testCurvedPathStationsAcceptTheMinimumArcLengthInBothDirections() throws {
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let scale = 0.01
        let spline = Curve.spline(start: .zero, control1: Point2(scale / 3, 0),
                                  control2: Point2(2 * scale / 3, scale / 3), end: Point2(scale, scale))
        let arc = Curve.arc(center: Point2(4, 5), radius: 10, startAngle: 0.3, sweep: -1.2)
        // The spline is (scale · t, scale · t²). Its exact arc length differs from its chord.
        func splineLength(to t: Double) -> Double {
            scale * (t * hypot(1, 2 * t) + asinh(2 * t) / 2) / 2
        }
        let basis = SketchFrame(.xy)
        for (curve, total) in [(spline, splineLength(to: 1)), (arc, 12.0)] {
            for position: SketchPathEndpoint in [.distanceFromStart, .distanceFromEnd] {
                let fromStart = position == .distanceFromStart
                let distance = total - minimum
                let retained = try SketchFrame.pathSegment(curve, at: position, distance: distance)
                let point = try XCTUnwrap(retained.point(fromStart ? .start : .end))
                let remote = try XCTUnwrap(curve.point(fromStart ? .end : .start))
                let retainedRemote = try XCTUnwrap(retained.point(fromStart ? .end : .start))
                XCTAssertEqual(simd_distance(retainedRemote, remote), 0, accuracy: 1e-12)
                let expectedNormal: SIMD3<Double>
                if curve.kind == .spline {
                    let lengthFromStart = splineLength(to: point.x / scale)
                    let span = fromStart ? total - lengthFromStart : lengthFromStart
                    XCTAssertEqual(span, minimum, accuracy: 2e-9)
                    XCTAssertLessThan(simd_distance(point, remote), minimum)
                    expectedNormal = (fromStart ? 1.0 : -1.0) * simd_normalize(SIMD3(1, 2 * point.x / scale, 0))
                } else {
                    XCTAssertEqual(try SketchFrame.pathLength(retained), minimum, accuracy: 1e-12)
                    let radial = point - Point2(4, 5)
                    expectedNormal = (fromStart ? 1.0 : -1.0) * simd_normalize(SIMD3(radial.y, -radial.x, 0))
                }
                let frame = try SketchFrame.perpendicularToPath(curve, at: position, in: basis, pathDistance: distance)
                assertDistance(frame.origin, basis.world(point), accuracy: 1e-12)
                assertDistance(frame.normal, expectedNormal, accuracy: 1e-9)
                XCTAssertThrowsError(try SketchFrame.pathSegment(curve, at: position, distance: distance + 1e-7))
            }
        }
    }

    @MainActor func testSweepReplaysTheMinimumCurvedPathStation() async throws {
        let scale = 0.01
        let radius = 0.0015
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let curve = Curve.spline(start: .zero, control1: Point2(scale / 3, 0),
                                 control2: Point2(2 * scale / 3, scale / 3), end: Point2(scale, scale))
        let segment = SketchEntity(curve)
        let path = sweepPath([segment])
        let direction = SketchPathEndpoint.distanceFromEnd
        let distance = try SketchFrame.pathLength(curve) - minimum
        let frame = try SketchFrame.perpendicularToPath(curve, at: direction, in: SketchFrame(.xy), pathDistance: distance)
        let support = FeatureInput.pathNormal(path.id, segment.id, direction)
        let profile = Feature(.sketch(.init(frame: frame, draft: SketchDraft.circleDraft(.zero, radius: radius), pathDistance: distance)),
                              inputs: [support])
        let sweep = Feature(.sweep(try .init(pathEntityIds: [segment.id])), inputs: [.profile(profile.id), .profile(path.id)])
        let history = makeHistory()
        try await edit(history, editing: sweep.id) { $0.manifest.features = [path, profile, sweep] }
        let original = try firstBody(in: history)
        let volume = Double.pi * radius * radius * minimum
        assertSolid(original.scene.properties, volume: volume, volumeAccuracy: volume * 0.02)

        let reopened = try await roundTrip(history, named: "Minimum Curved Span.maccad")
        assertValid(reopened, path.id, profile.id, sweep.id)
        let restored = try firstBody(in: reopened)
        XCTAssertEqual(restored.id, original.id)
        XCTAssertEqual(reopened.sketches[profile.id]?.supportFrame, frame)
        assertSolid(restored.scene.properties, volume: volume, volumeAccuracy: volume * 0.02)
    }

    @MainActor func testPathPlanePickerOpensAndReplaysTheMinimumRemainingStraightSpan() async throws {
        let history = makeHistory(), segment = SketchEntity(.line(Point2(-10, 0), .zero))
        let path = try await add(sweepPath([segment]), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectFeature(path.id)
        document.choosePathPlane()
        document.setPathPlaneEndpoint(.distanceFromStart)
        let midpoint = try XCTUnwrap(document.viewportPathPlane)
        document.setPathPlaneDistance("9.9991 mm")
        XCTAssertNotNil(document.pathPlane?.currentDistanceIssue)
        XCTAssertEqual(document.viewportPathPlane, midpoint)
        document.openPathPlaneSketch()
        XCTAssertNil(document.sketch)

        document.setPathPlaneDistance("9.999 mm")
        XCTAssertNil(document.pathPlane?.currentDistanceIssue)
        let guide = try XCTUnwrap(document.viewportPathPlane)
        assertDistance(guide.frame.origin, SIMD3(-0.001, 0, 0), accuracy: 1e-12)
        document.openPathPlaneSketch()
        let support = FeatureInput.pathNormal(path.id, segment.id, .distanceFromStart)
        XCTAssertEqual(document.sketch?.support, support)
        document.editSketch { $0.entities.append(.init(.circle(center: .zero, radius: 1))) }
        await waitForWorker(document)
        document.finishSketch()
        await waitForWorker(document)

        let section = try XCTUnwrap(document.selectedRecord)
        let reopened = try await saveAndReopenDocument(document, named: "Minimum Span Path Station.maccad").document
        XCTAssertEqual(reopened.part.states[section.id], .valid)
        let frame = try XCTUnwrap(reopened.part.sketches[section.id]?.frame)
        XCTAssertEqual(frame, guide.frame)
    }

    func testPathDistanceRequiresAnInteriorStationSupportInTheManifest() throws {
        let line = SketchEntity(.line(.zero, Point2(20, 0)))
        let path = sweepPath([line])
        let profile = SketchDraft(entities: [.init(.circle(center: .zero, radius: 2))])
        let basis = SketchFrame(.xy)
        let frame = try SketchFrame.perpendicularToPath(line.curve, at: .distanceFromEnd, in: basis, pathDistance: 7)
        let support = FeatureInput.pathNormal(path.id, line.id, .distanceFromEnd)
        var manifest = PartManifest(occt: geometry.version)
        let station = Feature(.sketch(.init(frame: frame, draft: profile)), inputs: [support])
        manifest.features = [path, station]
        XCTAssertThrowsError(try manifest.validate())

        manifest.features[1].parameters = .sketch(.init(frame: frame, draft: profile, pathDistance: 7))
        try manifest.validate()
        let data = try JSONEncoder().encode(manifest)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let features = try XCTUnwrap(object["features"] as? [[String: Any]])
        let parameters = try XCTUnwrap(features[1]["parameters"] as? [String: Any])
        XCTAssertEqual(parameters["pathDistance"] as? Double, 7)
        XCTAssertNil(parameters["pathAngle"])
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: data), manifest)

        for input in [FeatureInput.pathNormal(path.id, line.id, .end), .datum(.xy)] {
            manifest.features[1].inputs = [input]
            XCTAssertThrowsError(try manifest.validate())
        }
        manifest.features[1].inputs = [support]
        manifest.features[1].parameters = .sketch(.init(frame: frame, draft: profile, pathDistance: 0))
        XCTAssertThrowsError(try manifest.validate())
    }

    @MainActor
    func testDistanceFromEndSweepsTowardTheAuthoredStartAndItsContinuation() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let before = SketchEntity(.line(Point2(-8, 0), .zero))
        let lead = SketchEntity(.line(.zero, Point2(20, 0)))
        let after = SketchEntity(.line(Point2(20, 0), Point2(27, 0)))
        let path = sweepPath([before, lead, after])
        let frame = try SketchFrame.perpendicularToPath(lead.curve, at: .distanceFromEnd, in: SketchFrame(.xy),
                                                        pathDistance: 6)
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), pathDistance: 6)),
                              inputs: [.pathNormal(path.id, lead.id, .distanceFromEnd)])
        for feature in [path, section] { try await append(feature, to: history) }
        let placed = try XCTUnwrap(history.current.sketches[section.id])
        XCTAssertEqual(placed.frame.origin, SIMD3<Double>(14, 0, 0))
        XCTAssertEqual(placed.frame.normal, SIMD3<Double>(-1, 0, 0))
        let trimmed = try XCTUnwrap(history.current.sweepPathDraft(section: section.id, path: path.id, startingAt: lead.id))
        let route = try SweepParameters.connectedPath(in: trimmed, startingAt: lead.id, near: Point2(14, 0))
        XCTAssertEqual(route, [lead.id, before.id])
        let sweep = Feature(.sweep(try .init(pathEntityIds: route)), inputs: [.profile(section.id), .profile(path.id)])
        try await append(sweep, to: history)
        let body = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(body.scene.properties.volume, 22 * 4 * .pi, accuracy: 1e-7)
        let key = try await body.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
        let inlet = try await geometry.plane(ofFace: key, on: body.scene.solid)
        XCTAssertEqual(inlet.origin.x, 14, accuracy: 1e-7)
    }

    @MainActor
    func testDistanceStationKeepsTheSweepOnTheRemainingRouteThroughNamedEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let before = SketchEntity(.line(Point2(-8, 0), .zero))
        let lead = SketchEntity(.line(.zero, Point2(20, 0)))
        let arc = SketchEntity(.arc(center: Point2(20, 10), radius: 10, startAngle: -.pi / 2, sweep: .pi / 2))
        let tail = SketchEntity(.line(Point2(30, 10), Point2(30, 28)))
        let path = sweepPath([before, lead, arc, tail])
        let route = [lead.id, arc.id, tail.id]
        func parameter(_ distance: Double) throws -> DocumentParameter {
            try .init(name: "route_station", kind: .length, formula: .init("\(distance) mm", unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters([try parameter(6)])
        setup.manifest.features = [path]
        try history.commit(try await history.prepare(setup, editing: path.id))
        let document = SceneDocument(geometry: service, recoveryRoot: try temporaryFolder())
        defer { document.cancelOperations() }
        await document.openCopy(history.current.package).value
        document.selectFeature(path.id)
        document.choosePathPlane()
        let pick = ViewportSketchPath.Reference(profile: path.id, entity: lead.id, isAxis: false)
        document.selectPathPlaneSegment(pick, generation: document.viewportGeneration)
        document.setPathPlaneEndpoint(.distanceFromStart)
        XCTAssertEqual(document.pathPlane?.segmentLength, 20)
        XCTAssertEqual(document.pathPlane?.distance?.value, 10)
        document.setPathPlaneDistance("route_station")
        let guide = try XCTUnwrap(document.viewportPathPlane).frame
        XCTAssertEqual(simd_distance(guide.origin, SIMD3(6, 0, 0)), 0, accuracy: 1e-8)
        document.setPathPlaneDistance("21 mm")
        XCTAssertNotNil(document.pathPlane?.currentDistanceIssue)
        XCTAssertEqual(document.viewportPathPlane?.frame, guide)
        document.openPathPlaneSketch()
        XCTAssertNil(document.sketch)
        XCTAssertNotNil(document.pathPlane)
        document.setPathPlaneDistance("route_station")
        XCTAssertNil(document.pathPlane?.currentDistanceIssue)
        document.openPathPlaneSketch()
        let support = FeatureInput.pathNormal(path.id, lead.id, .distanceFromStart)
        XCTAssertEqual(document.sketch?.support, support)
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        document.editSketch { $0.entities.append(circle) }
        await waitForWorker(document)
        document.finishSketch()
        await waitForWorker(document)
        let section = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(section.inputs, [support])
        XCTAssertEqual(section.expressions, try capturedTestExpressions([.init(field: .pathDistance, formula: try .init("route_station", unit: .mm))], in: document.part.package.manifest))

        document.beginCommand(.sweep)
        XCTAssertEqual(document.command?.profile, section.id)
        XCTAssertEqual(document.command?.sweep.pathSketch, path.id)
        XCTAssertEqual(document.command?.sweep.pathEntities.first, lead.id)
        document.setSweepRoute(.connected)
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let sweep = try XCTUnwrap(document.selectedRecord)
        let body = try XCTUnwrap(document.part.bodies.first)
        let version = body.version
        let inlet = try await body.planarFace(normal: SIMD3(-1, 0, 0), geometry: service)
        history.open(document.part)

        func check(_ part: PartEvaluation, station: Double, from start: Double) async throws {
            XCTAssertEqual(part.active, [body.id: version])
            XCTAssertEqual(part.states[section.id], .valid)
            XCTAssertEqual(part.states[sweep.id], .valid)
            let positioned = try XCTUnwrap(part.sketches[section.id])
            let x = start + station
            XCTAssertEqual(positioned.frame.origin.x, x, accuracy: 1e-8)
            XCTAssertEqual(positioned.frame.normal, SIMD3(1, 0, 0))
            XCTAssertEqual(positioned.solution.sketch.entities, [circle])
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == section.id })
            XCTAssertEqual(saved.inputs, [support])
            XCTAssertEqual(saved.expressions, section.expressions)
            guard case .sketch(let definition) = saved.parameters else {
                XCTFail("Expected the path station to replay as a sketch.")
                return
            }
            XCTAssertEqual(definition.pathDistance, station)
            let swept = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(swept.scene.properties.volume, 4 * .pi * (20 - x + 5 * .pi + 18), accuracy: 1e-6)
            let cap = try await service.plane(ofFace: inlet, on: swept.scene.solid)
            XCTAssertEqual(cap.origin.x, x, accuracy: 1e-7)
            let storedSweep = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            guard case .sweep(let parameters) = storedSweep.parameters else {
                XCTFail("Expected a saved Sweep.")
                return
            }
            XCTAssertEqual(parameters.pathEntityIds, route)
        }
        try await check(history.current, station: 6, from: 0)
        var adjusted = history.current.package
        adjusted.manifest.setParameters([try parameter(12)])
        try history.commit(try await history.prepare(adjusted, editing: section.id))
        try await check(history.current, station: 12, from: 0)
        history.undo()
        try await check(history.current, station: 6, from: 0)
        history.redo()
        try await check(history.current, station: 12, from: 0)

        let url = try temporaryFolder().appendingPathComponent("Distance Station Sweep.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        try await check(reopened, station: 12, from: 0)

        var shortened = history.current.package
        let pathIndex = try XCTUnwrap(shortened.manifest.features.firstIndex { $0.id == path.id })
        let shorterLead = SketchEntity(.line(Point2(12, 0), Point2(20, 0)), id: lead.id)
        shortened.manifest.features[pathIndex].parameters = sweepPath([before, shorterLead, arc, tail]).parameters
        let candidate = try await history.prepare(shortened, editing: path.id)
        XCTAssertEqual(candidate.result.states[section.id]?.title, "Blocked")
        XCTAssertEqual(candidate.result.blockedInput(for: section.id)?.fields, [.pathDistance])
        XCTAssertEqual(candidate.result.states[sweep.id]?.title, "Blocked")
        XCTAssertEqual(history.current.active, [body.id: version])
        try history.commit(candidate)

        var repaired = history.current.package
        repaired.manifest.setParameters([try parameter(6)])
        try history.commit(try await history.prepare(repaired, editing: section.id))
        try await check(history.current, station: 6, from: 12)
    }

    @MainActor func testLinkedPathStationScrubRetainsValidGuideAndReplaysItsSweep() async throws {
        let history = makeHistory(), segment = SketchEntity(.line(.zero, Point2(20, 0)))
        let path = try await add(sweepPath([segment]), to: history)
        func station(_ text: String) throws -> DocumentParameter {
            try .init(name: "route_station", kind: .length, formula: .init(text, unit: .mm))
        }
        try await setParameters([station("5 mm")], in: history)
        let source = try ParameterFormula("route_station + (1 / 10)", unit: .cm)
        let adjusted = try ParameterFormula("route_station + (1 / 10) + 4 mm", unit: .cm)
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        let frame = try SketchFrame.perpendicularToPath(segment.curve, at: .distanceFromStart, in: SketchFrame(.xy), pathDistance: 6)
        let reference = FeatureInput.pathNormal(path.id, segment.id, .distanceFromStart)
        let section = try await add(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), pathDistance: 6)),
                                    inputs: [reference], expressions: [.init(field: .pathDistance, formula: source)], to: history)
        let (tube, sweep) = try await addBody(.sweep(try .init(pathEntityIds: [segment.id])),
                                             inputs: [.profile(section.id), .profile(path.id)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        let committed = document.part.package.manifest
        let bindings = committed.parameterIDsByName
        document.selectFeature(section.id)
        document.replaceSketchPathPlane()
        let original = try XCTUnwrap(document.viewportPathPlane)
        XCTAssertEqual(document.pathPlane?.distance, .init(value: 6, formula: try source.bindingParameters(to: bindings)))
        let gesture = UUID()
        func scrub(_ value: Double) { document.scrubSketchSupport(.pathDistance, to: value, gesture: gesture) }

        scrub(8)
        let intermediate = try ParameterFormula("route_station + (1 / 10) + 2 mm", unit: .cm).bindingParameters(to: bindings)
        XCTAssertEqual(document.pathPlane?.distance, .init(value: 8, formula: intermediate))
        scrub(6)
        XCTAssertEqual(document.pathPlane?.distance, .init(value: 6, formula: try source.bindingParameters(to: bindings)))
        XCTAssertEqual(document.viewportPathPlane, original)
        scrub(8)
        let valid = try XCTUnwrap(document.viewportPathPlane)
        let acceptedDistance = document.pathPlane?.distance
        XCTAssertEqual(valid.frame.origin, SIMD3(8, 0, 0))
        scrub(21)
        XCTAssertNotNil(document.pathPlane?.currentDistanceIssue)
        XCTAssertEqual(document.viewportPathPlane, valid)
        XCTAssertEqual(document.pathPlane?.distance, acceptedDistance)
        document.openPathPlaneSketch()
        XCTAssertNil(document.sketch)
        scrub(10)
        XCTAssertNil(document.pathPlane?.currentDistanceIssue)
        XCTAssertEqual(document.pathPlane?.distance, .init(value: 10, formula: try adjusted.bindingParameters(to: bindings)))
        XCTAssertEqual(document.part.package.manifest, committed)
        document.openPathPlaneSketch()
        XCTAssertEqual(document.sketch?.support, reference)
        XCTAssertEqual(document.sketch?.pathDistance, .init(value: 10, formula: try adjusted.bindingParameters(to: bindings)))
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")

        func checkPart(_ document: SceneDocument, position: Double) throws {
            let sectionRecord = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == section.id })
            XCTAssertEqual(sectionRecord.inputs, [reference])
            XCTAssertEqual(sectionRecord.expressions, try capturedTestExpressions([.init(field: .pathDistance, formula: adjusted)], in: document.part.package.manifest))
            XCTAssertEqual(document.part.sketches[section.id]?.frame.origin, SIMD3(position, 0, 0))
            XCTAssertEqual(document.part.states[sweep.id], .valid)
            let result = try document.firstBody()
            XCTAssertEqual(result.version, tube.version)
            XCTAssertEqual(result.scene.properties.volume, 4 * .pi * (20 - position), accuracy: 1e-7)
        }
        try checkPart(document, position: 10)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Scrubbed Path Station.maccad")
        try checkPart(reopened, position: 10)
        var edited = reopened.part.package.manifest
        edited.setParameters(try [station("7 mm")])
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(edited)
        XCTAssertTrue(reopened.canApplyParameterPreview(edited), reopened.error ?? "")
        reopened.applyParameterPreview(edited)
        try checkPart(reopened, position: 12)
    }

    func testCircleStationAngleRequiresACustomPathSupportInTheManifest() throws {
        let entity = SketchEntity(.circle(center: .zero, radius: 25)), path = sweepPath([entity])
        let section = SketchDraft(entities: [.init(.circle(center: .zero, radius: 3))])
        let frame = try SketchFrame.perpendicularToPath(entity.curve, at: .quarterTurn, in: SketchFrame(.xy))
        var manifest = PartManifest(occt: geometry.version)
        let legacy = Feature(.sketch(.init(frame: frame, draft: section)), inputs: [.pathNormal(path.id, entity.id, .quarterTurn)])
        manifest.features = [path, legacy]
        let legacyData = try JSONEncoder().encode(manifest)
        let legacyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        let legacyFeatures = try XCTUnwrap(legacyObject["features"] as? [[String: Any]])
        let legacyParameters = try XCTUnwrap(legacyFeatures[1]["parameters"] as? [String: Any])
        XCTAssertNil(legacyParameters["pathAngle"])
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: legacyData), manifest)
        manifest.features[1].inputs = [.pathNormal(path.id, entity.id, .customAngle)]
        XCTAssertThrowsError(try manifest.validate())
        manifest.features[1].parameters = .sketch(.init(frame: frame, draft: section, pathAngle: .pi / 2))
        try manifest.validate()
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(manifest)), manifest)
        for input in [FeatureInput.pathNormal(path.id, entity.id, .quarterTurn), .datum(.xy)] {
            manifest.features[1].inputs = [input]
            XCTAssertThrowsError(try manifest.validate())
        }
        manifest.features[1].inputs = [.pathNormal(path.id, entity.id, .customAngle)]
        manifest.features[1].parameters = .sketch(.init(frame: frame, draft: section, pathAngle: (2 * Double.pi).nextUp))
        XCTAssertThrowsError(try manifest.validate())
    }

    @MainActor func testClockedCircleSectionReplaysWithItsMovingPathAndKeepsSweepReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let guide = SketchEntity(.line(Point2(7, -3), Point2(25, 21))), rail = sweepPath([guide]), pathOffset = 7.0
        let pathBase = try SketchFrame.perpendicularToPath(guide.curve, at: .start, in: SketchFrame(.xy))
        let pathFrame = pathBase.offsetAlongNormal(by: pathOffset)
        var pathDraft = SketchDraft(coordinateSpace: .planarFace)
        let pathID = try pathDraft.positionedCircle(center: Point2(4, -2), radius: 25)
        let centerDimension = try XCTUnwrap(pathDraft.constraints.first { $0.kind == .fixPoint })
        let radiusDimension = try XCTUnwrap(pathDraft.constraints.first { $0.kind == .radius })
        let pathSupport = FeatureInput.pathNormal(rail.id, guide.id, .start)
        let path = Feature(.sketch(.init(frame: pathBase, draft: pathDraft, planeOffset: pathOffset)),
                           inputs: [pathSupport], expressions: [.init(field: .sketchDimension(.coordinate(centerDimension.id, 0)),
                                  formula: try .init("route_shift", unit: .mm)),
                            .init(field: .sketchDimension(.coordinate(centerDimension.id, 1)),
                                  formula: try .init("-route_shift / 2", unit: .mm)),
                            .init(field: .sketchDimension(.scalar(radiusDimension.id)), formula: try .init("route_radius", unit: .mm))
                           ])
        let initialAngle = 37 * Double.pi / 180
        let sectionFrame = try SketchFrame.perpendicularToPath(pathDraft.entities[0].curve, at: .customAngle,
                                                               in: pathFrame, circleAngle: initialAngle)
        var profile = SketchDraft(coordinateSpace: .planarFace)
        try profile.positionedRectangle(anchor: .zero, placement: .center, width: 6, height: 8)
        let support = FeatureInput.pathNormal(path.id, pathID, .customAngle)
        let angleFormula = try ParameterFormula("clocking", unit: .mm)
        let section = Feature(.sketch(.init(frame: sectionFrame, draft: profile, pathAngle: initialAngle)),
                              inputs: [support], expressions: [.init(field: .pathAngle, formula: angleFormula)])
        let sweep = Feature(.sweep(try .init(pathEntityIds: [pathID], wallThickness: 1)),
                            inputs: [.profile(section.id), .profile(path.id)])
        func parameters(degrees: Double, shift: Double, radius: Double) throws -> [DocumentParameter] {
            try [.init(name: "clocking", kind: .angle, formula: .init("\(degrees) deg", unit: .mm)),
                 .init(name: "route_shift", kind: .length, formula: .init("\(shift) mm", unit: .mm)),
                 .init(name: "route_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))]
        }
        try await self.edit(history, editing: sweep.id) {
            $0.manifest.setParameters(try parameters(degrees: 37, shift: 4, radius: 25))
            $0.manifest.features = [rail, path, section, sweep]
        }
        let original = try firstBody(in: history)
        let version = original.version, originalFaces = Set(original.scene.mesh.faceReferences.values)
        let originalEdges = Set(original.scene.mesh.edgeReferences.values)
        let top = try await original.planarFace(normal: pathFrame.normal, offset: simd_dot(pathFrame.origin, pathFrame.normal) + 3, geometry: service)
        let witnessFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: witnessFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(version, top)], to: history)
        func check(_ part: PartEvaluation, degrees: Double, shift: Double, radius: Double) async throws {
            let angle = degrees * Double.pi / 180, radial = Point2(cos(angle), sin(angle))
            let center = Point2(shift, -shift / 2), expectedOrigin = pathFrame.world(center + radius * radial)
            let expectedNormal = -radial.y * pathFrame.xDirection + radial.x * pathFrame.yDirection
            XCTAssertEqual(part.active, [original.id: version])
            assertValid(part, section.id, sweep.id, witness.id)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == section.id })
            XCTAssertEqual(saved.inputs, [support])
            XCTAssertEqual(saved.expressions, try capturedTestExpressions(section.expressions, in: part.package.manifest))
            guard case .sketch(let definition) = saved.parameters else {
                XCTFail("The path-normal section did not replay as a sketch.")
                return
            }
            XCTAssertEqual(try XCTUnwrap(definition.pathAngle), angle, accuracy: 1e-12)
            let placed = try XCTUnwrap(part.sketches[section.id])
            assertDistance(placed.supportFrame.origin, expectedOrigin, accuracy: 1e-7)
            assertDistance(placed.supportFrame.normal, expectedNormal, accuracy: 1e-8)
            assertDistance(placed.supportFrame.xDirection, pathFrame.normal, accuracy: 1e-8)
            XCTAssertEqual(placed.solution.sketch.entities.map(\.id), profile.entities.map(\.id))
            let swept = try XCTUnwrap(part.versions[version])
            assertSolid(swept.scene.properties, volume: 24 * 2 * .pi * radius, volumeAccuracy: 1e-5)
            XCTAssertEqual(Set(swept.scene.mesh.faceReferences.values), originalFaces)
            XCTAssertEqual(Set(swept.scene.mesh.edgeReferences.values), originalEdges)
            let cut = try await service.section(of: swept.scene.solid, origin: pathFrame.world(center), normal: pathFrame.xDirection)
            XCTAssertEqual(try XCTUnwrap(cut).area, 48, accuracy: 1e-6)
        }
        try await check(history.current, degrees: 37, shift: 4, radius: 25)
        try await edit(history, editing: section.id) { $0.manifest.setParameters(try parameters(degrees: -71, shift: 4, radius: 25)) }
        try await check(history.current, degrees: -71, shift: 4, radius: 25)
        try await edit(history, editing: path.id, checkDownstream: true) {
            $0.manifest.setParameters(try parameters(degrees: -71, shift: -6, radius: 30))
        }
        try await check(history.current, degrees: -71, shift: -6, radius: 30)
        history.undo()
        try await check(history.current, degrees: -71, shift: 4, radius: 25)
        history.redo()
        try await check(history.current, degrees: -71, shift: -6, radius: 30)
        let reopened = try await roundTrip(history, named: "Clocked Duct.maccad")
        try await check(reopened, degrees: -71, shift: -6, radius: 30)
        var changedType = history.current.package
        let pathIndex = try XCTUnwrap(changedType.manifest.features.firstIndex { $0.id == path.id })
        var replacement = pathDraft
        replacement.entities[0].curve = .line(.zero, Point2(12, 0))
        replacement.constraints.removeAll()
        changedType.manifest.features[pathIndex].parameters = .sketch(.init(frame: pathBase, draft: replacement,
                                                                           planeOffset: pathOffset))
        changedType.manifest.features[pathIndex].expressions.removeAll()
        let blocked = try await history.prepare(changedType, editing: path.id).result
        assertBlocked(blocked, feature: section.id, fields: [.support])
        XCTAssertEqual(blocked.states[sweep.id]?.title, "Blocked")
        XCTAssertEqual(blocked.package.manifest.features.first { $0.id == section.id }?.inputs, [support])
        XCTAssertEqual(history.current.active, [original.id: version])
    }

    @MainActor func testPathNormalSketchUsesTheChosenArcEndpointAndSignedOffset() async throws {
        let history = makeHistory()
        let arc = SketchEntity(.arc(center: Point2(6, 9), radius: 10, startAngle: Double.pi / 2, sweep: -Double.pi / 2))
        let basis = SketchFrame(.xz)
        let path = try await add(.sketch(.init(frame: basis, draft: SketchDraft(entities: [arc]), planeOffset: 7)),
                           inputs: [.datum(.xz)], to: history)
        let evaluatedPath = try XCTUnwrap(history.current.sketches[path.id])
        let cases: [(endpoint: SketchPathEndpoint, offset: Double, position: SIMD3<Double>, normal: SIMD3<Double>)] = [
            (.start, -3, SIMD3(6, -7, 19), SIMD3(1, 0, 0)),
            (.end, 4, SIMD3(16, -7, 9), SIMD3(0, 0, 1))
        ]
        for example in cases {
            let frame = try SketchFrame.perpendicularToPath(arc.curve, at: example.endpoint, in: evaluatedPath.frame)
            let circle = SketchEntity(.circle(center: .zero, radius: 2))
            let input = FeatureInput.pathNormal(path.id, arc.id, example.endpoint)
            let section = try await add(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), planeOffset: example.offset)),
                                  inputs: [input], to: history)
            let result = try XCTUnwrap(history.current.sketches[section.id])
            assertDistance(result.supportFrame.origin, example.position, accuracy: 1e-9)
            assertDistance(result.supportFrame.normal, example.normal, accuracy: 1e-9)
            XCTAssertEqual(result.supportFrame.xDirection, basis.normal)
            let placed = example.position + example.offset * example.normal
            assertDistance(result.frame.world(.zero), placed, accuracy: 1e-9)
            XCTAssertEqual(result.solution.sketch.entities, [circle])
            let data = try JSONEncoder().encode(input)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            XCTAssertEqual(wire, ["role": "support", "kind": "pathNormal", "featureId": path.id.description,
                                  "entityId": arc.id.description, "endpoint": example.endpoint.rawValue])
            XCTAssertEqual(try JSONDecoder().decode(FeatureInput.self, from: data), input)
        }
    }

    @MainActor func testPathNormalSectionFollowsEditedSlantedLineAndRebuildsTheSameSweep() async throws {
        let history = makeHistory(), line = SketchEntity(.line(Point2(7, -5), Point2(19, 11))), basis = SketchFrame(.xy)
        let path = Feature(.sketch(.init(frame: basis, draft: SketchDraft(entities: [line]), planeOffset: 5)), inputs: [.datum(.xy)])
        let frame = try SketchFrame.perpendicularToPath(line.curve, at: .start, in: basis.offsetAlongNormal(by: 5))
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        let support = FeatureInput.pathNormal(path.id, line.id, .start)
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]))), inputs: [support])
        let sweep = Feature(.sweep(try SweepParameters(pathEntityIds: [line.id])), inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let body = try firstBody(in: history), area = 4 * Double.pi
        func check(_ part: PartEvaluation, origin: SIMD3<Double>, normal: SIMD3<Double>, length: Double) throws {
            XCTAssertEqual(part.active[body.id], body.version)
            assertValid(part, section.id, sweep.id)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == section.id }?.inputs, [support])
            let placed = try XCTUnwrap(part.sketches[section.id])
            assertDistance(placed.frame.world(.zero), origin, accuracy: 1e-9)
            assertDistance(placed.frame.normal, normal, accuracy: 1e-9)
            XCTAssertEqual(placed.solution.sketch.entities, [circle])
            let swept = try XCTUnwrap(part.versions[body.version])
            XCTAssertEqual(swept.scene.properties.volume, area * length, accuracy: 1e-7)
        }
        let firstOrigin = SIMD3<Double>(7, -5, 5), firstNormal = SIMD3<Double>(0.6, 0.8, 0)
        try check(history.current, origin: firstOrigin, normal: firstNormal, length: 20)
        let updated = SketchEntity(.line(Point2(21, 9), Point2(13, 24)), id: line.id)
        try await editFeature(path.id, in: history, checkDownstream: true) { $0.parameters = .sketch(.init(frame: basis,
            draft: SketchDraft(entities: [updated]), planeOffset: 9)) }
        let secondOrigin = SIMD3<Double>(21, 9, 9), secondNormal = SIMD3<Double>(-8.0 / 17, 15.0 / 17, 0)
        try check(history.current, origin: secondOrigin, normal: secondNormal, length: 17)
        history.undo()
        try check(history.current, origin: firstOrigin, normal: firstNormal, length: 20)
        history.redo()
        try check(history.current, origin: secondOrigin, normal: secondNormal, length: 17)
        let reopened = try await roundTrip(history, named: "Path Normal Sweep.maccad")
        try check(reopened, origin: secondOrigin, normal: secondNormal, length: 17)
    }

    @MainActor func testLostPathNormalSupportStaysBlockedUntilExplicitlyReplaced() async throws {
        let history = makeHistory(), original = SketchEntity(.line(.zero, Point2(10, 0)))
        let substitute = SketchEntity(.line(Point2(5, 3), Point2(5, 14))), path = sweepPath([original, substitute])
        let support = FeatureInput.pathNormal(path.id, original.id, .start)
        let frame = try SketchFrame.perpendicularToPath(original.curve, at: .start, in: SketchFrame(.xy))
        let circle = SketchEntity(.circle(center: Point2(1, 2), radius: 2))
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), planeOffset: 3)), inputs: [support])
        let solid = Feature.extrude(section.id, distance: 6)
        try await append([path, section, solid], to: history)
        let originalBody = try firstBody(in: history)
        let pathIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == path.id })
        let sectionIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == section.id })
        func checkBlocked(_ part: PartEvaluation) {
            assertBlocked(part, feature: section.id, fields: [.support], downstream: [solid.id])
            XCTAssertEqual(part.package.manifest.features[sectionIndex].inputs, [support])
            XCTAssertNil(part.active[originalBody.id])
        }
        let construction = SketchEntity(original.curve, construction: true, id: original.id)
        let ineligible = try await prepareEdit(history, editing: path.id) { $0.manifest.features[pathIndex].parameters = sweepPath([construction, substitute]).parameters }
        checkBlocked(ineligible.result)
        XCTAssertEqual(history.current.active[originalBody.id], originalBody.version)
        let blocked = try await prepareEdit(history, editing: path.id) { $0.manifest.features[pathIndex].parameters = sweepPath([substitute]).parameters }
        XCTAssertEqual(Set(blocked.downstreamProblems.map(\.id)), Set([section.id, solid.id]))
        checkBlocked(blocked.result)
        try history.commit(blocked)
        let reopened = try await roundTrip(history, named: "Missing Path Normal Support.maccad")
        checkBlocked(reopened)
        let replacement = FeatureInput.pathNormal(path.id, substitute.id, .end)
        try await edit(history, editing: section.id) { $0.manifest.features[sectionIndex].inputs = [replacement] }
        let evaluated = try XCTUnwrap(history.current.sketches[section.id])
        XCTAssertEqual(evaluated.supportFrame.origin, SIMD3<Double>(5, 14, 0))
        XCTAssertEqual(evaluated.frame.origin, SIMD3<Double>(5, 11, 0))
        XCTAssertEqual(evaluated.solution.sketch.entities, [circle])
        XCTAssertEqual(history.current.active[originalBody.id], originalBody.version)
        XCTAssertEqual(history.current.package.manifest.features[sectionIndex].inputs, [replacement])
        history.undo()
        checkBlocked(history.current)
        history.redo()
        XCTAssertEqual(history.current.active[originalBody.id], originalBody.version)
    }

    private func sweepElbow() -> [SketchEntity] {
        [SketchEntity(.line(Point2(12, 0), .zero)),
            SketchEntity(.arc(center: Point2(12, 20), radius: 20, startAngle: 0, sweep: -Double.pi / 2)),
            SketchEntity(.line(Point2(32, 35), Point2(32, 20)))
        ]
    }

    private func sweepStadium(radius: Double, length: Double) -> [SketchEntity] {
        [SketchEntity(.line(Point2(0, -radius), Point2(length, -radius))),
            SketchEntity(.arc(center: Point2(length, 0), radius: radius, startAngle: -.pi / 2, sweep: .pi / 2)),
            SketchEntity(.arc(center: Point2(length, 0), radius: radius, startAngle: 0, sweep: .pi / 2)),
            SketchEntity(.line(Point2(length, radius), Point2(0, radius))),
            SketchEntity(.arc(center: .zero, radius: radius, startAngle: .pi / 2, sweep: .pi / 2)),
            SketchEntity(.arc(center: .zero, radius: radius, startAngle: .pi, sweep: .pi / 2))
        ]
    }

    private func namedHinges(on face: String, in body: EvaluatedBody,
                             with service: GeometryService, isolation: isolated (any Actor)? = #isolation) async throws -> [(key: String, hinge: SketchHinge)] {
        let ordinals = try await service.hingeEdgeOrdinals(on: face, of: body.scene.solid)
        var hinges: [(String, SketchHinge)] = []
        for ordinal in ordinals {
            let key = try XCTUnwrap(body.scene.mesh.edgeReferences[ordinal])
            let hinge = try await service.faceHinge(face: face, edge: key, on: body.scene.solid)
            hinges.append((key, hinge))
        }
        return hinges
    }

    @MainActor func testAngledSketchHingesUseExactDirectedFaceEdges() async throws {
        let history = makeHistory(), drawing = try Feature.rectSketch(.zero, Point2(10, 8))
        let stock = Feature.extrude(drawing.id, distance: 6), circle = sweepSection(datum: .xy)
        let cylinder = Feature.extrude(circle.id, distance: 4)
        try await append([drawing, stock, circle, cylinder], to: history)
        let box = try bodyFor(stock.id, in: history), round = try bodyFor(cylinder.id, in: history)
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await box.planarFace(normal: up, geometry: geometry)
        let bottom = try await box.planarFace(normal: -up, geometry: geometry)
        let topHinges = try await namedHinges(on: top, in: box, with: geometry)
        XCTAssertEqual(topHinges.count, 4)
        XCTAssertEqual(Set(topHinges.map(\.key)).count, 4)
        let front = try XCTUnwrap(topHinges.first { abs($0.hinge.start.y) < 1e-8 && abs($0.hinge.end.y) < 1e-8 })
        let direction = simd_normalize(front.hinge.end - front.hinge.start)
        XCTAssertEqual(simd_distance(front.hinge.start, front.hinge.end), 10, accuracy: 1e-8)
        XCTAssertEqual(front.hinge.normal, up)
        XCTAssertEqual(front.hinge.start.z, 6, accuracy: 1e-8)
        XCTAssertEqual(front.hinge.end.z, 6, accuracy: 1e-8)
        let quadrant = try front.hinge.frame(angle: Double.pi / 2)
        assertDistance(quadrant.origin, front.hinge.start, accuracy: 1e-8)
        assertDistance(quadrant.xDirection, direction, accuracy: 1e-8)
        assertDistance(quadrant.normal, simd_cross(direction, up), accuracy: 1e-8)
        assertDistance(quadrant.yDirection, up, accuracy: 1e-8)
        let negative = try front.hinge.frame(angle: -Double.pi / 2)
        assertDistance(negative.normal, -quadrant.normal, accuracy: 1e-8)
        let bottomHinges = try await namedHinges(on: bottom, in: box, with: geometry)
        let bottomKey = try XCTUnwrap(bottomHinges.first?.key)
        try await assertGeometryFailure("An edge from the opposite cap was accepted as a hinge.") {
            _ = try await geometry.faceHinge(face: top, edge: bottomKey, on: box.scene.solid)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.edges])
        }
        let cylinderTop = try await round.planarFace(normal: up, geometry: geometry)
        let roundOrdinals = try await geometry.hingeEdgeOrdinals(on: cylinderTop, of: round.scene.solid)
        XCTAssertTrue(roundOrdinals.isEmpty)
        let mesh = round.scene.mesh
        let circleOnCap = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 4) < 1e-8 })
        let rim = try XCTUnwrap(mesh.edgeReferences[circleOnCap.key])
        try await assertGeometryFailure("A circular cap boundary was accepted as a straight hinge.") {
            _ = try await geometry.faceHinge(face: cylinderTop, edge: rim, on: round.scene.solid)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.edges])
        }
        let translation = SIMD3<Double>(4, -3, 2)
        let move = try await add(.transform(.init(rotation: SIMD3(0, 0, Double.pi / 2), translation: translation)),
                           inputs: [.target(box.version)], to: history)
        let moved = try bodyFor(move.id, in: history)
        let movedTop = try await moved.planarFace(normal: up, geometry: geometry)
        let movedHinges = try await namedHinges(on: movedTop, in: moved, with: geometry)
        func transformed(_ point: SIMD3<Double>) -> SIMD3<Double> { SIMD3(-point.y, point.x, point.z) + translation }
        let expectedStart = transformed(front.hinge.start), expectedEnd = transformed(front.hinge.end)
        XCTAssertTrue(movedHinges.contains {
            simd_distance($0.hinge.start, expectedStart) < 1e-8 && simd_distance($0.hinge.end, expectedEnd) < 1e-8
        })
    }

    @MainActor func testNamedPlaneAngleRebuildsWhenTheHingeMovesAndSurvivesReopen() async throws {
        let history = makeHistory()
        func parameters(height: Int, angle: Int) throws -> [DocumentParameter] {
            [.init(name: "rise", kind: .length, formula: try ParameterFormula("\(height) mm", unit: .mm)),
                .init(name: "hinge_angle", kind: .angle, formula: try ParameterFormula("\(angle) deg", unit: .mm))
            ]
        }
        try await setParameters(try parameters(height: 10, angle: 30), in: history)
        let drawing = try Feature.rectSketch(.zero, Point2(16, 10))
        let stock = Feature.extrude(drawing.id, distance: 10, expressions: [.init(field: .amount, formula: try ParameterFormula("rise", unit: .mm))])
        try await append([drawing, stock], to: history)
        let original = try firstBody(in: history), up = SIMD3<Double>(0, 0, 1)
        let cap = try await original.planarFace(normal: up, geometry: geometry)
        let hinges = try await namedHinges(on: cap, in: original, with: geometry)
        let source = try XCTUnwrap(hinges.first), direction = simd_normalize(source.hinge.end - source.hinge.start)
        let profile = try SketchDraft.rectangle(Point2(1, 2), Point2(4, 6))
        let normalOffset = -1.25, initialAngle = Double.pi / 6, frame = try source.hinge.frame(angle: 0)
        let inputs: [FeatureInput] = [.face(original.version, cap), .edge(original.version, source.key)]
        let expression = FeatureExpression(field: .planeAngle, formula: try ParameterFormula("hinge_angle", unit: .mm))
        let section = Feature(.sketch(.init(frame: frame, draft: profile, planeOffset: normalOffset, planeAngle: initialAngle)),
                              inputs: inputs, expressions: [expression])
        let tab = Feature.extrude(section.id, distance: 2)
        try await append([section, tab], to: history)
        let tabVersion = try bodyFor(tab.id, in: history).version
        func check(_ part: PartEvaluation, height: Double, angle: Double) async throws {
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == section.id })
            XCTAssertTrue(record.isAngledSketch)
            XCTAssertEqual(record.inputs, inputs)
            XCTAssertEqual(record.expressions, try capturedTestExpressions([expression], in: part.package.manifest))
            guard case .sketch(let persisted) = record.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(try XCTUnwrap(persisted.planeAngle), angle, accuracy: 1e-9)
            XCTAssertEqual(persisted.planeOffset, normalOffset)
            let placed = try XCTUnwrap(part.sketches[section.id])
            let expectedOrigin = SIMD3(source.hinge.start.x, source.hinge.start.y, height)
            let expectedNormal = cos(angle) * up + sin(angle) * simd_cross(direction, up)
            let expectedPlacement = expectedOrigin + normalOffset * expectedNormal
            assertDistance(placed.supportFrame.origin, expectedOrigin, accuracy: 1e-8)
            assertDistance(placed.supportFrame.xDirection, direction, accuracy: 1e-8)
            assertDistance(placed.supportFrame.normal, expectedNormal, accuracy: 1e-8)
            assertDistance(placed.frame.origin, expectedPlacement, accuracy: 1e-8)
            XCTAssertEqual(placed.solution.sketch.entities, profile.entities)
            XCTAssertEqual(part.active[tabVersion.bodyId], tabVersion)
            let body = try XCTUnwrap(part.versions[tabVersion])
            XCTAssertEqual(body.scene.properties.volume, 24, accuracy: 1e-7)
            _ = try await body.planarFace(normal: expectedNormal, offset: simd_dot(expectedPlacement, expectedNormal) + 2, geometry: geometry)
        }
        try await check(history.current, height: 10, angle: initialAngle)
        try await setParameters(try parameters(height: 17, angle: 30), in: history, checkDownstream: true)
        try await check(history.current, height: 17, angle: initialAngle)
        try await setParameters(try parameters(height: 17, angle: -45), in: history, checkDownstream: true)
        try await check(history.current, height: 17, angle: -Double.pi / 4)
        history.undo()
        try await check(history.current, height: 17, angle: initialAngle)
        history.redo()
        try await check(history.current, height: 17, angle: -Double.pi / 4)
        try await check(try await roundTrip(history, named: "Named Angled Sketch.maccad"), height: 17, angle: -Double.pi / 4)
    }

    @MainActor func testUnavailableAngledSketchSupportBlocksUntilBothReferencesAreRepaired() async throws {
        let history = makeHistory(), drawing = try Feature.rectSketch(.zero, Point2(12, 8))
        let first = Feature.extrude(drawing.id, distance: 5), spare = Feature.extrude(drawing.id, distance: 13)
        try await append([drawing, first, spare], to: history)
        let original = try bodyFor(first.id, in: history), backup = try bodyFor(spare.id, in: history)
        let up = SIMD3<Double>(0, 0, 1)
        let cap = try await original.planarFace(normal: up, geometry: geometry)
        let spareCap = try await backup.planarFace(normal: up, geometry: geometry)
        let named = try await namedHinges(on: cap, in: original, with: geometry)
        let spareHinges = try await namedHinges(on: spareCap, in: backup, with: geometry)
        let source = try XCTUnwrap(named.first), replacement = try XCTUnwrap(spareHinges.first)
        let authoredAngle = Double.pi / 3, frame = try source.hinge.frame(angle: authoredAngle)
        let draft = try SketchDraft.rectangle(Point2(1, 1), Point2(4, 3))
        let inputs: [FeatureInput] = [.face(original.version, cap), .edge(original.version, source.key)]
        let angled = Feature(.sketch(.init(frame: frame, draft: draft, planeAngle: authoredAngle)), inputs: inputs)
        let extrude = Feature.extrude(angled.id, distance: 2)
        try await append([angled, extrude], to: history)
        let output = try bodyFor(extrude.id, in: history).version
        let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == angled.id })
        func checkBlocked(_ part: PartEvaluation) {
            assertBlocked(part, feature: angled.id, fields: [.support], downstream: [extrude.id])
            XCTAssertEqual(part.package.manifest.features[index].inputs, inputs)
            XCTAssertNil(part.active[output.bodyId])
        }
        let plan = try await prepareFeatureEdit(first.id, in: history, deletingOrSuppressing: first.id) { $0.enabled = false }
        XCTAssertEqual(plan.downstreamProblems.map(\.id), [angled.id, extrude.id])
        checkBlocked(plan.result)
        XCTAssertEqual(history.current.active[output.bodyId], output)
        try history.commit(plan)
        checkBlocked(try await roundTrip(history, named: "Missing Hinge.maccad"))
        let newInputs: [FeatureInput] = [.face(backup.version, spareCap), .edge(backup.version, replacement.key)]
        try await edit(history, editing: angled.id) { $0.manifest.features[index].inputs = newInputs }
        let moved = try XCTUnwrap(history.current.sketches[angled.id])
        let expected = try replacement.hinge.frame(angle: authoredAngle)
        assertDistance(moved.supportFrame.origin, expected.origin, accuracy: 1e-8)
        assertDistance(moved.supportFrame.normal, expected.normal, accuracy: 1e-8)
        XCTAssertEqual(moved.solution.sketch.entities, draft.entities)
        XCTAssertEqual(history.current.package.manifest.features[index].inputs, newInputs)
        XCTAssertEqual(history.current.active[output.bodyId], output)
        history.undo()
        checkBlocked(history.current)
        history.redo()
        XCTAssertEqual(history.current.active[output.bodyId], output)
    }

    @MainActor func testMidplaneBetweenOpposingCapsPreservesSavedAxesAndRejectsInvalidPairs() async throws {
        let history = makeHistory(), drawing = try Feature.rectSketch(.zero, Point2(10, 8))
        let first = Feature.extrude(drawing.id, distance: 10), other = Feature.extrude(drawing.id, distance: 10)
        try await append([drawing, first, other], to: history)
        let body = try bodyFor(first.id, in: history), otherBody = try bodyFor(other.id, in: history)
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await body.planarFace(normal: up, geometry: geometry)
        let bottom = try await body.planarFace(normal: -up, geometry: geometry)
        let side = try await body.planarFace(normal: SIMD3(-1, 0, 0), geometry: geometry)
        let coplanar = try await otherBody.planarFace(normal: up, geometry: geometry)
        let midplane = try await geometry.midplane(first: top, on: body.scene.solid, second: bottom, on: body.scene.solid)
        XCTAssertEqual(midplane.spacing, 10, accuracy: 1e-8)
        assertDistance(midplane.frame.origin, SIMD3(0, 0, 5), accuracy: 1e-8)
        assertDistance(midplane.frame.normal, up, accuracy: 1e-8)
        let reversed = try await geometry.midplane(first: bottom, on: body.scene.solid, second: top, on: body.scene.solid)
        assertDistance(reversed.frame.origin, midplane.frame.origin, accuracy: 1e-8)
        assertDistance(reversed.frame.normal, -up, accuracy: 1e-8)
        let saved = SketchFrame(origin: SIMD3(8, 3, 0), xDirection: SIMD3(0, 1, 0), yDirection: SIMD3(-1, 0, 0))
        let preserved = try await geometry.midplane(first: bottom, on: body.scene.solid, second: top,
                                                    on: body.scene.solid, preserving: saved)
        assertDistance(preserved.frame.origin, SIMD3(8, 3, 5), accuracy: 1e-8)
        assertDistance(preserved.frame.xDirection, saved.xDirection, accuracy: 1e-8)
        assertDistance(preserved.frame.yDirection, saved.yDirection, accuracy: 1e-8)
        for (key, solid) in [(side, body.scene.solid), (top, body.scene.solid), (coplanar, otherBody.scene.solid)] {
            try await assertGeometryFailure("Accepted a nonparallel or coincident midplane pair.") {
                _ = try await geometry.midplane(first: top, on: body.scene.solid, second: key, on: solid)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .reference)
                XCTAssertEqual(failure.fields, [.support])
            }
        }
    }

    @MainActor func testMidplaneFollowsBothObliqueSupportsAndPreservesTheDownstreamBody() async throws {
        let history = makeHistory(), drawing = try Feature.rectSketch(.zero, Point2(10, 8))
        let first = Feature.extrude(drawing.id, distance: 10), second = Feature.extrude(drawing.id, distance: 4)
        try await append([drawing, first, second], to: history)
        let firstStock = try bodyFor(first.id, in: history), secondStock = try bodyFor(second.id, in: history)
        let angle = Double.pi / 6, x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, cos(angle), sin(angle))
        let normal = simd_cross(x, y), rotation = SIMD3(angle, 0, 0), firstTranslation = 50 * x + 17 * y + 2 * normal
        let secondTranslation = -50 * x - 9 * y + 38 * normal
        let firstMove = Feature(.transform(.init(rotation: rotation, translation: firstTranslation)), inputs: [.target(firstStock.version)])
        let secondMove = Feature(.transform(.init(rotation: rotation, translation: secondTranslation)),
                                 inputs: [.target(secondStock.version)])
        try await append([firstMove, secondMove], to: history)
        let firstBody = try bodyFor(firstMove.id, in: history), secondBody = try bodyFor(secondMove.id, in: history)
        let face1 = try await firstBody.planarFace(normal: normal, offset: 12, geometry: geometry)
        let face2 = try await secondBody.planarFace(normal: -normal, offset: -38, geometry: geometry)
        let analytic = try await geometry.midplane(first: face1, on: firstBody.scene.solid, second: face2, on: secondBody.scene.solid)
        XCTAssertEqual(analytic.spacing, 26, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(analytic.frame.origin, normal), 25, accuracy: 1e-8)
        let inPlaneOrigin = 5 * x + 8 * y
        let saved = SketchFrame(origin: inPlaneOrigin + 25 * normal, xDirection: y, yDirection: -x), offset = -2.5
        let profile = try SketchDraft.rectangle(Point2(1, 2), Point2(4, 6))
        let inputs: [FeatureInput] = [.face(firstBody.version, face1), .face(secondBody.version, face2)]
        let midplane = Feature(.sketch(.init(frame: saved, draft: profile, planeOffset: offset)), inputs: inputs)
        XCTAssertTrue(midplane.isMidplaneSketch)
        let downstream = Feature.extrude(midplane.id, distance: 2)
        try await append([midplane, downstream], to: history)
        let version = try bodyFor(downstream.id, in: history).version
        func check(_ part: PartEvaluation, height: Double) async throws {
            XCTAssertEqual(part.active[version.bodyId], version)
            assertValid(part, midplane.id, downstream.id)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == midplane.id })
            XCTAssertTrue(record.isMidplaneSketch)
            XCTAssertEqual(record.inputs, inputs)
            guard case .sketch(let parameters) = record.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(parameters.frame, saved)
            XCTAssertEqual(parameters.planeOffset, offset)
            let placed = try XCTUnwrap(part.sketches[midplane.id]), expectedSupport = inPlaneOrigin + height * normal
            let expectedPlacement = expectedSupport + offset * normal
            assertDistance(placed.supportFrame.origin, expectedSupport, accuracy: 1e-8)
            assertDistance(placed.supportFrame.xDirection, saved.xDirection, accuracy: 1e-8)
            assertDistance(placed.supportFrame.yDirection, saved.yDirection, accuracy: 1e-8)
            assertDistance(placed.frame.origin, expectedPlacement, accuracy: 1e-8)
            XCTAssertEqual(placed.solution.sketch.entities, profile.entities)
            let body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(body.scene.properties.volume, 24, accuracy: 1e-7)
            _ = try await body.planarFace(normal: normal, offset: height + offset + 2, geometry: geometry)
        }
        func move(_ feature: Feature, to translation: SIMD3<Double>) async throws {
            try await editFeature(feature.id, in: history, checkDownstream: true) { $0.parameters = .transform(.init(rotation: rotation, translation: translation)) }
        }
        try await check(history.current, height: 25)
        try await move(firstMove, to: firstTranslation - 6 * normal)
        try await check(history.current, height: 22)
        try await move(secondMove, to: secondTranslation + 10 * normal)
        try await check(history.current, height: 27)
        history.undo()
        try await check(history.current, height: 22)
        history.redo()
        try await check(history.current, height: 27)
        try await check(try await roundTrip(history, named: "Oblique Midplane.maccad"), height: 27)
    }

    @MainActor func testUnavailableMidplaneSupportStaysBlockedUntilThePairIsRepaired() async throws {
        let history = makeHistory(), drawing = try Feature.rectSketch(.zero, Point2(20, 16))
        let first = Feature.extrude(drawing.id, distance: 4), second = Feature.extrude(drawing.id, distance: 10)
        let spare = Feature.extrude(drawing.id, distance: 18)
        try await append([drawing, first, second, spare], to: history)
        func top(_ feature: Feature) async throws -> FeatureInput {
            let body = try bodyFor(feature.id, in: history)
            let key = try await body.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
            return .face(body.version, key)
        }
        let anchor = try await top(first)
        let removed = try await top(second)
        let replacement = try await top(spare)
        let inputs = [anchor, removed], support = SketchFrame(.xy).offsetAlongNormal(by: 7)
        let profile = try SketchDraft.rectangle(Point2(2, 4), Point2(6, 10))
        let middle = Feature(.sketch(.init(frame: support, draft: profile, planeOffset: -1.25)), inputs: inputs)
        let downstream = Feature.extrude(middle.id, distance: 1)
        try await append([middle, downstream], to: history)
        let version = try bodyFor(downstream.id, in: history).version
        let middleIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == middle.id })
        func checkBlocked(_ part: PartEvaluation) {
            assertBlocked(part, feature: middle.id, fields: [.support], downstream: [downstream.id])
            XCTAssertEqual(part.package.manifest.features[middleIndex].inputs, inputs)
            XCTAssertNil(part.active[version.bodyId])
        }
        let candidate = try await prepareFeatureEdit(second.id, in: history, deletingOrSuppressing: second.id) { $0.enabled = false }
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [middle.id, downstream.id])
        checkBlocked(candidate.result)
        XCTAssertEqual(history.current.active[version.bodyId], version)
        try history.commit(candidate)
        checkBlocked(try await roundTrip(history, named: "Missing Midplane Support.maccad"))
        try await edit(history, editing: middle.id) { $0.manifest.features[middleIndex].inputs = [anchor, replacement] }
        XCTAssertEqual(history.current.package.manifest.features[middleIndex].inputs, [anchor, replacement])
        let placed = try XCTUnwrap(history.current.sketches[middle.id])
        XCTAssertEqual(placed.supportFrame.origin.z, 11, accuracy: 1e-8)
        XCTAssertEqual(placed.frame.origin.z, 9.75, accuracy: 1e-8)
        XCTAssertEqual(placed.solution.sketch.entities, profile.entities)
        XCTAssertEqual(history.current.active[version.bodyId], version)
        let body = try XCTUnwrap(history.current.versions[version])
        XCTAssertEqual(body.scene.properties.minimum.z, 9.75, accuracy: 1e-8)
        XCTAssertEqual(body.scene.properties.maximum.z, 10.75, accuracy: 1e-8)
        history.undo()
        checkBlocked(history.current)
        history.redo()
        XCTAssertEqual(history.current.active[version.bodyId], version)
    }

    @MainActor func testThreeVertexSketchReplaysAnObliquePlaneAndNamedOffsetThroughHistoryAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let stock = Feature.extrude(outline.id, distance: 10)
        try await append([outline, stock], to: history)
        let original = try firstBody(in: history)
        func offsetParameter(_ offset: Double) throws -> DocumentParameter {
            try .init(name: "stand_off", kind: .length, formula: .init("\(offset) mm", unit: .mm))
        }
        try await setParameters(try [offsetParameter(2)], in: history)
        let origin = SIMD3<Double>(30, 0, 0), xCorner = SIMD3<Double>(0, 0, 10), sideCorner = SIMD3<Double>(30, 20, 0)
        let supports = try [origin, xCorner, sideCorner].map { try persistentVertex(on: original, at: $0) }
        let initialFrame = SketchFrame(origin: origin, xDirection: simd_normalize(xCorner - origin), yDirection: SIMD3(0, 1, 0))
        let profile = try SketchDraft.rectangle(Point2(-6, 4), Point2(-2, 10))
        let expression = FeatureExpression(field: .planeOffset, formula: try ParameterFormula("stand_off", unit: .mm))
        let placed = Feature(.sketch(.init(frame: initialFrame, draft: profile, planeOffset: 2)),
                             inputs: supports, expressions: [expression])
        let extrusion = Feature.extrude(placed.id, distance: 3)
        try await append([placed, extrusion], to: history)
        let result = try bodyFor(extrusion.id, in: history).version
        func check(_ part: PartEvaluation, height: Double, offset: Double) async throws {
            assertValid(part, placed.id, extrusion.id)
            XCTAssertEqual(part.active[result.bodyId], result)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == placed.id })
            XCTAssertTrue(saved.isThreeVertexSketch)
            XCTAssertEqual(saved.inputs, supports)
            XCTAssertEqual(saved.expressions, try capturedTestExpressions([expression], in: part.package.manifest))
            guard case .sketch(let parameters) = saved.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(parameters.frame, initialFrame)
            XCTAssertEqual(parameters.planeOffset, offset)
            let evaluated = try XCTUnwrap(part.sketches[placed.id])
            let x = simd_normalize(SIMD3(-30, 0, height)), y = SIMD3<Double>(0, 1, 0), normal = simd_cross(x, y)
            let position = origin + offset * normal
            XCTAssertEqual(evaluated.supportFrame.origin, origin)
            assertDistance(evaluated.supportFrame.xDirection, x, accuracy: 1e-8)
            assertDistance(evaluated.supportFrame.yDirection, y, accuracy: 1e-8)
            assertDistance(evaluated.frame.origin, position, accuracy: 1e-8)
            XCTAssertEqual(evaluated.solution.sketch.entities, profile.entities)
            let body = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(body.scene.properties.volume, 72, accuracy: 1e-7)
            _ = try await body.planarFace(normal: normal, offset: simd_dot(position, normal) + 3, geometry: service)
        }
        try await check(history.current, height: 10, offset: 2)
        var updated = history.current.package
        let stockIndex = try XCTUnwrap(updated.manifest.features.firstIndex { $0.id == stock.id })
        updated.manifest.features[stockIndex].parameters = .extrude(.init(distance: 18))
        updated.manifest.setParameters(try [offsetParameter(-1.5)])
        let update = try await history.prepare(updated, editing: stock.id)
        XCTAssertTrue(update.downstreamProblems.isEmpty)
        try history.commit(update)
        try await check(history.current, height: 18, offset: -1.5)
        history.undo()
        try await check(history.current, height: 10, offset: 2)
        history.redo()
        try await check(history.current, height: 18, offset: -1.5)
        let file = try temporaryFolder().appendingPathComponent("Three Vertex Plane.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try await check(try await history.prepareOpen(NativePackage.open(file)), height: 18, offset: -1.5)
        let manifest = try Data(contentsOf: file.appendingPathComponent("manifest.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let inputs = try XCTUnwrap(features[2]["inputs"] as? [[String: String]])
        XCTAssertEqual(inputs.map { $0["role"] }, ["vertex", "vertex", "vertex"])
        XCTAssertEqual(inputs.map { $0["subshapeType"] }, ["vertex", "vertex", "vertex"])
    }

    @MainActor func testThreeVertexSketchRejectsInvalidInputsAndRepairsOnlyTheUnavailableSlot() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let first = Feature.extrude(outline.id, distance: 10), second = Feature.extrude(outline.id, distance: 16)
        try await append([outline, first, second], to: history)
        let stock = try bodyFor(first.id, in: history), spare = try bodyFor(second.id, in: history)
        let origin = try persistentVertex(on: stock, at: .zero), x = try persistentVertex(on: stock, at: SIMD3(0, 0, 10))
        let side = try persistentVertex(on: spare, at: SIMD3(30, 20, 16))
        let collinear = try persistentVertex(on: spare, at: SIMD3(0, 0, 16))
        let coincident = try persistentVertex(on: spare, at: .zero)
        for (invalid, invalidIndex) in [([origin, x, collinear], 2), ([origin, coincident, side], 1)] {
            try await assertGeometryFailure("Expected the vertex geometry to be rejected.") {
                _ = try await evaluator.vertexSketchFrame(supports: invalid, in: history.current)
            } verify: { failure in XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.vertices]); XCTAssertEqual(failure.inputIndex, invalidIndex) }
        }
        let missing = FeatureInput.vertex(stock.version, "shape/" + String(repeating: "0", count: 64))
        do {
            _ = try await evaluator.vertexSketchFrame(supports: [origin, missing, side], in: history.current)
            XCTFail("Expected a missing vertex to block evaluation.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.vertices])
            XCTAssertEqual(failure.inputIndex, 1)
            XCTAssertEqual(failure.blockingReference?.featureID, first.id)
            XCTAssertEqual(failure.blockingReference?.reason, .missingReference)
        }
        let originalInputs = [origin, x, side]
        let supportFrame = try await evaluator.vertexSketchFrame(supports: originalInputs, in: history.current)
        let profile = try SketchDraft.rectangle(Point2(1, 2), Point2(5, 8))
        let sketch = Feature(.sketch(.init(frame: supportFrame, draft: profile)), inputs: originalInputs)
        let extrusion = Feature.extrude(sketch.id, distance: 2)
        try await append([sketch, extrusion], to: history)
        let result = try bodyFor(extrusion.id, in: history).version
        let sketchIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == sketch.id })
        for invalid in [[origin, x], [origin, x, origin], [origin, x, .datum(.xy)],
                        [origin, x, .vertex(spare.version, "invalid key")], [origin, x, side, collinear]] {
            var manifest = history.current.package.manifest
            manifest.features[sketchIndex].inputs = invalid
            XCTAssertThrowsError(try manifest.validate())
        }
        var suppressed = history.current.package
        let secondIndex = try XCTUnwrap(suppressed.manifest.features.firstIndex { $0.id == second.id })
        suppressed.manifest.features[secondIndex].enabled = false
        let candidate = try await history.prepare(suppressed, deletingOrSuppressing: second.id)
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [sketch.id, extrusion.id])
        try history.commit(candidate)
        func checkBlocked(_ part: PartEvaluation) {
            XCTAssertEqual(part.states[sketch.id]?.title, "Blocked")
            XCTAssertEqual(part.states[extrusion.id]?.title, "Blocked")
            XCTAssertEqual(part.blockedInput(for: sketch.id)?.fields, [.vertices])
            XCTAssertEqual(part.blockedInputIndex(for: sketch.id), 2)
            XCTAssertEqual(part.blockingReference(for: sketch.id)?.featureID, second.id)
            XCTAssertEqual(part.package.manifest.features[sketchIndex].inputs, originalInputs)
            XCTAssertNil(part.active[result.bodyId])
        }
        checkBlocked(history.current)
        let file = try temporaryFolder().appendingPathComponent("Missing Plane Side.maccad")
        try await NativePackage.save(history.current.package, to: file)
        checkBlocked(try await history.prepareOpen(NativePackage.open(file)))
        let replacement = try persistentVertex(on: stock, at: SIMD3(0, 20, 0))
        try await edit(history, editing: sketch.id) {
            $0.manifest.features[sketchIndex].inputs[2] = replacement
        }
        XCTAssertEqual(history.current.package.manifest.features[sketchIndex].inputs, [origin, x, replacement])
        let plane = try XCTUnwrap(history.current.sketches[sketch.id])
        XCTAssertEqual(plane.supportFrame.normal, SIMD3(-1, 0, 0))
        XCTAssertEqual(plane.solution.sketch.entities, profile.entities)
        XCTAssertEqual(history.current.active[result.bodyId], result)
        history.undo()
        checkBlocked(history.current)
        history.redo()
        XCTAssertEqual(history.current.active[result.bodyId], result)
    }

    @MainActor func testFaceSketchPlaneOffsetUsesTheUpdatedSupportNormal() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(20, 16), thickness: 5)
        let (movedStock, transform) = try await addBody(.transform(.init()), inputs: [.target(seed.version)], to: history)
        let (face, support) = try await movedStock.planarFaceFrame(geometry: geometry) { $0.normal.z > 0.99 }
        let offset = -2.0
        let shelf = try await add(.sketch(.init(frame: support, draft: try SketchDraft.rectangle(.zero, Point2(4, 2)), planeOffset: offset)),
                            inputs: [.face(movedStock.version, face)], to: history)
        let sweep = try await add(Feature.extrude(shelf.id, distance: 2), to: history)
        let first = try bodyFor(sweep.id, in: history)
        XCTAssertEqual(history.current.sketches[shelf.id]?.frame.origin, SIMD3(0, 0, 3))
        XCTAssertEqual(first.scene.properties.minimum.z, 3, accuracy: 1e-8)
        XCTAssertEqual(first.scene.properties.maximum.z, 5, accuracy: 1e-8)
        let angle = Double.pi / 3, translation = SIMD3<Double>(13, 17, 19), normal = SIMD3(0, -sin(angle), cos(angle))
        let y = SIMD3(0, cos(angle), sin(angle)), pointOnSupport = translation + 5 * normal
        let expectedSupport = support.origin - simd_dot(support.origin - pointOnSupport, normal) * normal
        let expectedOrigin = expectedSupport + offset * normal, expectedMinimum = expectedOrigin + SIMD3(0, 2 * normal.y, 0)
        let expectedMaximum = expectedOrigin + SIMD3(4, 2 * y.y, 2 * y.z + 2 * normal.z)
        try await editFeature(transform.id, in: history, checkDownstream: true) { $0.parameters = .transform(.init(rotation: SIMD3(angle, 0, 0), translation: translation)) }
        func checkRotatedPart(_ part: PartEvaluation) throws {
            let evaluation = try XCTUnwrap(part.sketches[shelf.id])
            assertDistance(evaluation.supportFrame.origin, expectedSupport, accuracy: 1e-8)
            assertDistance(evaluation.frame.origin, expectedOrigin, accuracy: 1e-8)
            assertDistance(evaluation.frame.normal, normal, accuracy: 1e-8)
            let body = try XCTUnwrap(part.bodies.first { $0.id == first.id })
            XCTAssertEqual(body.version, first.version)
            XCTAssertEqual(body.scene.properties.volume, 16, accuracy: 1e-8)
            assertBoundsDistance(body.scene.properties, min: expectedMinimum, max: expectedMaximum, accuracy: 1e-8)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == shelf.id })
            guard case .sketch(let sketch) = record.parameters else { return XCTFail("Expected an offset sketch.") }
            XCTAssertEqual(record.inputs, shelf.inputs)
            XCTAssertEqual(sketch.frame, support)
            XCTAssertEqual(sketch.planeOffset, offset)
        }
        try checkRotatedPart(history.current)
        try checkRotatedPart(try await roundTrip(history, named: "Rotated Offset.maccad"))
    }
}

extension LoftAndSweepTests {
    @MainActor func testSurfacePinsRebuildConstrainedSweepAndSurviveReopen() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var panel = SurfaceEdit(design:SurfaceDesign(width:100,height:40,depth:3,
            patches:[.init(heights:Array(repeating:0,count:16))]))
        _ = try await panel.run(in:doc,revision:0,preview:false)
        let pin = SpatialSketch.Pin(source:panel.id,u:0.75,v:0.5,offset:3)
        var path = SpatialSketch([.init([75,20,3]),.init([75,20,40])],smooth:false,constraints:[
            .init(.fixed,stations:[1],pin:pin),.init(.fixed,stations:[2],point:[75,20,40])
        ])
        path = try path.resolvingPins(in:doc.part,owner:nil)
        let edit = SpatialEdit(.path(path))
        _ = try await edit.apply(doc,revision:doc.part.package.manifest.revision,preview:false)
        let sweep = SpatialEdit(.loft(SpatialLoft(profile:.circle,width:4)),sources:[edit.id])
        _ = try await sweep.apply(doc,revision:doc.part.package.manifest.revision,preview:false)
        let original = try XCTUnwrap(doc.part.versions.first(where:{$0.key.featureId == sweep.id})?.value)
        XCTAssertEqual(original.scene.properties.volume,4 * .pi * 37,accuracy:0.001)
        let revision = doc.part.package.manifest.revision
        panel.editing = true
        panel.design.wing = .init(sweepMM:18,riseMM:6,tipScale:0.7,twistDegrees:12,symmetric:true)
        _ = try await panel.run(in:doc,revision:revision,preview:true)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
        let unchanged = try XCTUnwrap(doc.part.versions[original.version])
        XCTAssertEqual(unchanged.scene.properties.volume,original.scene.properties.volume)
        _ = try await panel.run(in:doc,revision:revision,preview:false)
        let point = try panel.design.probe(atU:pin.u,atV:pin.v)
        let target = point.positionMM+point.normal*pin.offset
        let length = simd_distance(target,[75,20,40])
        XCTAssertGreaterThan(abs(length-37),0.1)
        let reopened = try await openDocument(copyOf:doc.part.package)
        defer { reopened.cancelOperations() }
        for part in [doc.part,reopened.part] {
            let feature = try XCTUnwrap(part.package.manifest.features.first(where:{$0.id == edit.id}))
            XCTAssertEqual(feature.inputs,[.featureSource(panel.id)])
            guard case .spatial(.path(let sketch)) = feature.parameters else { return XCTFail("Missing sketch") }
            XCTAssertEqual(simd_distance(try sketch.solved()[0],target),0,accuracy:1e-6)
            let updated = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(updated.scene.properties.volume,4 * .pi * length,accuracy:0.001)
        }
        path.constraints?[0].pin?.u = 1.5
        XCTAssertThrowsError(try path.resolvingPins(in:doc.part,owner:nil))
        XCTAssertThrowsError(try path.resolvingPins(in:doc.part,owner:CADID()))
    }
}
