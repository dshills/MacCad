import AppKit
import CryptoKit
import Foundation
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence
import MacCadSketch
import os
import QuartzCore
import simd
import XCTest

final class PhaseThreeTests: XCTestCase {
    private var geometry: GeometryService {
        GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    }

    private func folder() throws -> URL {
        let url = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func rectangle(_ a: Point2, _ b: Point2) throws -> SketchDraft {
        var draft = SketchDraft()
        try draft.rectangle(a, b)
        return draft
    }

    @MainActor
    private func append(_ feature: Feature, to part: PartHistory) async throws {
        var package = part.current.package
        package.manifest.features.append(feature)
        try part.commit(try await part.prepare(package, editing: feature.id))
    }

    @MainActor
    func testSweepModesAndRejectedJoinPreserveRevision() async throws {
        let service = geometry
        let part = PartHistory(evaluator: PartEvaluator(geometry: service))
        func addSketch(_ draft: SketchDraft) async throws -> Feature {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: part)
            return sketch
        }
        let base = try await addSketch(rectangle(.zero, Point2(10, 10)))
        try await append(Feature(.extrude(.init(distance: 5)), inputs: [.profile(base.id)]), to: part)
        let original = try XCTUnwrap(part.current.bodies.first)
        let touching = try await addSketch(rectangle(Point2(10, 0), Point2(15, 10)))
        let before = part.current.package.manifest
        do {
            try await append(Feature(.extrude(.init(distance: 5, mode: .join)),
                                     inputs: [.profile(touching.id), .target(original.version)]), to: part)
            XCTFail("Contact along a face must not pass the common-volume check.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertTrue(failure.message.contains("overlap"))
        }
        XCTAssertEqual(part.current.package.manifest, before)
        let extensionSketch = try await addSketch(rectangle(Point2(5, 0), Point2(15, 10)))
        let join = Feature(.extrude(.init(distance: 5, mode: .join)),
                           inputs: [.profile(extensionSketch.id), .target(original.version)])
        try await append(join, to: part)
        let joined = try XCTUnwrap(part.current.bodies.first)
        XCTAssertEqual(joined.id, original.id)
        XCTAssertEqual(joined.scene.properties.volume, 750, accuracy: 1e-6)

        let cutter = try await addSketch(rectangle(Point2(7, -1), Point2(8, 11)))
        let committed = part.current.package.manifest
        do {
            try await append(Feature(.extrude(.init(distance: 10, direction: .symmetric, mode: .cut)),
                                     inputs: [.profile(cutter.id), .target(joined.version)]), to: part)
            XCTFail("A cut cannot split a target into two bodies.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
            XCTAssertTrue(failure.message.contains("one solid"))
        }
        XCTAssertEqual(part.current.package.manifest, committed)
        let enclosingSketch = try await addSketch(rectangle(Point2(-1, -1), Point2(16, 11)))
        let enclosing = Feature(.extrude(.init(distance: 7, mode: .cut)),
                                inputs: [.profile(enclosingSketch.id), .target(joined.version)])
        do {
            try await append(enclosing, to: part)
            XCTFail("A cut cannot erase the target.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .emptyResult)
            XCTAssertEqual(part.current.active[joined.id], joined.version)
        }
        try await append(Feature(.extrude(.init(distance: 2, direction: .reverse)),
                                 inputs: [.profile(cutter.id)]), to: part)
        XCTAssertEqual(part.current.bodies.count, 2)
        XCTAssertEqual(try XCTUnwrap(part.current.bodies.last).scene.properties.minimum.z, -2, accuracy: 1e-8)
        let encoded = try JSONEncoder().encode(part.current.package.manifest)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: encoded), part.current.package.manifest)
    }

    @MainActor
    func testSweepResultModeEditsRestoreCreatedBodiesAndDependentsAfterReopen() async throws {
        let service = geometry
        for isRevolve in [false, true] {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            func makeSweep(_ draft: SketchDraft, distance: Double, name: String) async throws -> Feature {
                var sketch = draft
                let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
                if isRevolve { sketch.entities.append(axis) }
                let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: sketch)), inputs: [.datum(.xy)])
                try await append(profile, to: history)
                let parameters: Feature.Parameters = isRevolve
                    ? .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id))
                    : .extrude(.init(distance: distance))
                let sweep = Feature(parameters, inputs: [.profile(profile.id)], name: name)
                try await append(sweep, to: history)
                return sweep
            }
            let stockSweep = try await makeSweep(rectangle(.zero, isRevolve ? Point2(8, 10) : Point2(20, 16)),
                                                 distance: 10, name: "Stock")
            let stock = try XCTUnwrap(history.current.bodies.first)
            let tool = try await makeSweep(isRevolve ? rectangle(Point2(6, 2), Point2(10, 8))
                : rectangle(Point2(15, 4), Point2(25, 10)), distance: 5, name: "Editable Tool")
            let original = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == tool.id })
            let move = Feature(.transform(.init(translation: SIMD3(0, 0, 2))), inputs: [.target(original.version)])
            try await append(move, to: history)
            let created = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == tool.id }?.outputs.first)
            let folder = try folder()
            let originalFile = folder.appendingPathComponent("Original.maccad")
            var package = history.current.package
            guard let index = package.manifest.bodies.firstIndex(where: { $0.id == original.id }) else {
                return XCTFail("Expected a record for the created body.")
            }
            package.manifest.bodies[index].name = "Reusable cutter"
            package.manifest.bodies[index].visible = false
            try await NativePackage.save(package, to: originalFile)
            let document = SceneDocument(geometry: service, recoveryRoot: folder)
            await document.openPart(originalFile).value

            func preview(_ mode: ExtrudeParameters.Mode, target: BodyVersion? = nil) async -> PartHistory.Candidate? {
                document.selectFeature(tool.id)
                document.editSelected()
                document.changeCommand { $0.mode = mode }
                if let target { document.setCommandBody(target, for: .target) }
                document.previewCommand()
                await waitForWorker(document)
                XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid preview.")
                return document.preview
            }

            let committed = document.part.package.manifest
            let joinedVolume = isRevolve ? 856 * Double.pi : 3_350
            let cutVolume = isRevolve ? 472 * Double.pi : 3_050
            guard let proposed = await preview(.join, target: stock.version) else { continue }
            XCTAssertEqual(proposed.downstreamProblems.map(\.id), [move.id])
            XCTAssertEqual(proposed.downstreamProblems.first?.message, "Reusable cutter is unavailable while Editable Tool uses Join.")
            XCTAssertEqual(document.removedBodyCount, 1)
            XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, joinedVolume, accuracy: 1e-6)
            XCTAssertEqual(document.part.package.manifest, committed)
            document.applyPreview()
            XCTAssertNotNil(document.confirmation)
            document.setReviewView(.current)
            XCTAssertNotNil(document.displayPart.active[original.id])
            document.setReviewView(.proposed)
            XCTAssertNil(document.displayPart.active[original.id])
            document.cancelEditing()
            XCTAssertEqual(document.part.package.manifest, committed)
            XCTAssertFalse(document.canUndo)

            guard await preview(.join, target: stock.version) != nil else { continue }
            document.applyPreview()
            document.keepChange()
            XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, tool.id))
            XCTAssertNil(document.part.active[original.id])
            XCTAssertEqual(document.part.states[move.id]?.title, "Blocked")
            document.undo()
            XCTAssertEqual(document.part.active[stock.id]?.featureId, stockSweep.id)
            XCTAssertEqual(document.part.active[original.id]?.featureId, move.id)
            document.redo()
            XCTAssertNil(document.part.active[original.id])

            guard await preview(.cut, target: stock.version) != nil else { continue }
            document.applyPreview()
            XCTAssertNil(document.confirmation)
            XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, cutVolume, accuracy: 1e-6)
            let cutFile = folder.appendingPathComponent("Temporarily Cut.maccad")
            try await NativePackage.save(document.part.package, to: cutFile)
            await document.openPart(cutFile).value
            XCTAssertEqual(document.part.states[move.id]?.title, "Blocked")
            XCTAssertNil(document.part.active[original.id])

            guard await preview(.newBody) != nil else { continue }
            document.applyPreview()
            XCTAssertNil(document.confirmation)
            XCTAssertEqual(document.part.active[stock.id], stock.version)
            XCTAssertEqual(document.part.active[original.id], BodyVersion(original.id, move.id))
            XCTAssertEqual(document.part.states[move.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.first { $0.id == tool.id }?.outputs, [created])
            let restored = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.id == original.id })
            XCTAssertEqual(restored.name, "Reusable cutter")
            XCTAssertFalse(restored.visible)
        }
    }

    func testSignedRevolveAxisContactAndCrossing() async throws {
        let service = geometry
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        var section = try rectangle(.zero, Point2(4, 5))
        section.entities.append(axis)
        let full = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let cylinder = try await service.properties(of: XCTUnwrap(full.first?.solid))
        XCTAssertEqual(cylinder.volume, 80 * .pi, accuracy: 0.0001)
        let positive = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: .pi / 2)
        let negative = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: -.pi / 2)
        let left = try await service.properties(of: XCTUnwrap(positive.first?.solid))
        let right = try await service.properties(of: XCTUnwrap(negative.first?.solid))
        XCTAssertEqual(left.volume, right.volume, accuracy: 1e-6)
        XCTAssertEqual(left.minimum.z, -4, accuracy: 1e-6)
        XCTAssertEqual(right.maximum.z, 4, accuracy: 1e-6)
        var crossed = try rectangle(Point2(-1, 1), Point2(3, 4))
        crossed.entities.append(axis)
        do {
            _ = try await service.revolve(crossed, frame: SketchFrame(.xy), axis: axis.id, angle: .pi)
            XCTFail("Crossing an axis must fail.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .unsupportedTopology)
            XCTAssertEqual(failure.fields, [.axis])
            XCTAssertTrue(failure.message.contains("crosses"))
        }
    }

    func testRevolveRejectsTinyAxisCrossingsButKeepsRotatedContact() async throws {
        let service = geometry
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)

        func rejectCrossing(_ draft: SketchDraft) async throws {
            do {
                _ = try await service.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: .pi / 6)
                XCTFail("Even a tiny axis crossing must fail before OCCT attempts the sweep.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.axis])
                XCTAssertTrue(failure.message.contains("crosses"))
            }
        }

        var crossingRectangle = try rectangle(Point2(-1e-7, 0), Point2(10, 10))
        crossingRectangle.entities.append(axis)
        try await rejectCrossing(crossingRectangle)
        // The arc endpoints lie off the axis. Its interior radial extremum crosses it.
        let arc = SketchEntity(.arc(center: Point2(1 - 1e-8, 5), radius: 1, startAngle: .pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(try XCTUnwrap(arc.curve.point(.end)), try XCTUnwrap(arc.curve.point(.start))))
        try await rejectCrossing(SketchDraft(entities: [axis, arc, chord]))

        let a = Point2(400_000, 400_000), b = a + Point2(30, 40)
        let outward = Point2(-8, 6)
        let points = [a, b, b + outward, a + outward]
        let rotatedAxis = SketchEntity(.line(a, b), construction: true)
        let edges = points.indices.map { index in SketchEntity(.line(points[index], points[(index + 1) % points.count])) }
        let contact = SketchDraft(entities: edges + [rotatedAxis], coordinateSpace: .planarFace)
        let frame = SketchFrame(origin: SIMD3(-a.x, -a.y, 0), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let solids = try await service.revolve(contact, frame: frame, axis: rotatedAxis.id, angle: 2 * .pi)
        XCTAssertEqual(solids.count, 1)
        let property = try await service.properties(of: XCTUnwrap(solids.first?.solid))
        XCTAssertEqual(property.volume, 5_000 * .pi, accuracy: 0.0001)
    }

    func testFullRevolveRejectsIsolatedAxisContactButKeepsNormalPoles() async throws {
        let service = geometry
        let frame = SketchFrame(.xy)
        let axis = SketchEntity(.line(Point2(0, -10), Point2(0, 10)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(2, 0), radius: 2))
        let arc = SketchEntity(.arc(center: Point2(2, 0), radius: 2, startAngle: .pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(Point2(2, -2), Point2(2, 2)))
        let firstCorner = SketchEntity(.line(.zero, Point2(2, 1)))
        let outer = SketchEntity(.line(Point2(2, 1), Point2(2, -1)))
        let lastCorner = SketchEntity(.line(Point2(2, -1), .zero))
        for (entities, contacts) in [([circle], [circle]), ([arc, chord], [arc]),
                                     ([firstCorner, outer, lastCorner], [firstCorner, lastCorner])] {
            let draft = SketchDraft(entities: [axis] + entities)
            for sign in [-1.0, 1.0] {
                let partial = try await service.revolve(draft, frame: frame, axis: axis.id, angle: sign * .pi)
                XCTAssertEqual(partial.count, 1)
                XCTAssertNotNil(partial.first?.sweepCaps)
                do {
                    _ = try await service.revolve(draft, frame: frame, axis: axis.id, angle: sign * 2 * .pi)
                    XCTFail("A full turn cannot collapse a neighborhood onto an isolated axis point.")
                } catch let failure as GeometryFailure {
                    XCTAssertEqual(failure.kind, .unsupportedTopology)
                    XCTAssertEqual(failure.fields, [.axis])
                    XCTAssertTrue(failure.message.contains("zero-thickness point"), failure.message)
                    XCTAssertFalse(failure.affectedSketchEntities.isDisjoint(with: Set(contacts.map { $0.id.description })))
                }
            }
        }

        let clearance = 0.000005
        let ring = SketchEntity(.circle(center: Point2(2 + clearance, 0), radius: 2))
        let sphere = [SketchEntity(.arc(center: .zero, radius: 2, startAngle: -.pi / 2, sweep: .pi)),
                      SketchEntity(.line(Point2(0, 2), Point2(0, -2)))]
        let cone = [SketchEntity(.line(.zero, Point2(2, 2))), SketchEntity(.line(Point2(2, 2), Point2(0, 2))),
                    SketchEntity(.line(Point2(0, 2), .zero))]
        for (entities, expected) in [([ring], 8 * Double.pi * .pi * (2 + clearance)),
                                     (sphere, 32 * Double.pi / 3), (cone, 8 * Double.pi / 3)] {
            let solids = try await service.revolve(SketchDraft(entities: [axis] + entities), frame: frame, axis: axis.id, angle: 2 * .pi)
            XCTAssertEqual(solids.count, 1)
            let properties = try await service.properties(of: XCTUnwrap(solids.first?.solid))
            XCTAssertEqual(properties.volume, expected, accuracy: 1e-8)
        }

        var adjacent = SketchDraft(entities: [axis])
        try adjacent.rectangle(Point2(2, 0), Point2(4, 4))
        try adjacent.rectangle(Point2(-6, 0), Point2(-4, 4))
        let separate = try await service.revolve(adjacent, frame: frame, axis: axis.id, angle: 2 * .pi)
        XCTAssertEqual(separate.count, 2)
    }

    func testSignedPartialRevolvePublishesAllFourPlanarSupports() async throws {
        let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 8)), construction: true)
        var section = try rectangle(Point2(2, 0), Point2(8, 6))
        section.entities.append(axis)
        var firstKeys: Set<String>?
        for angle in [Double.pi / 2, -.pi / 2] {
            let parts = try await geometry.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: angle)
            let solid = try XCTUnwrap(parts.first?.solid)
            let mesh = try await geometry.scene(for: solid).mesh
            let keys = Set(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] })
            XCTAssertEqual(mesh.planarFaceKeys.count, 4)
            XCTAssertEqual(keys.count, 4, "Persistent faces \(mesh.faceReferences.keys.sorted()), planar faces \(mesh.planarFaceKeys.sorted())")
            if let firstKeys { XCTAssertEqual(keys, firstKeys) }
            else { firstKeys = keys }
            var normals: [SIMD3<Double>] = []
            for key in keys { normals.append(try await geometry.frame(of: key, on: solid).normal) }
            let expected: [SIMD3<Double>] = [SIMD3(0, -1, 0), SIMD3(0, 1, 0), SIMD3(-1, 0, 0),
                                              SIMD3(0, 0, angle > 0 ? 1 : -1)]
            for normal in expected {
                XCTAssertTrue(normals.contains { simd_distance($0, normal) < 1e-8 }, "Missing outward normal \(normal) from \(normals)")
            }
        }
    }

    @MainActor
    func testRevolveCapReferencesSurviveInnerLoopsAndReturnAfterFullTurn() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 8)), construction: true)
        let frame = SketchFrame(.xy)
        var section = try rectangle(Point2(2, 0), Point2(8, 6))
        section.entities.append(axis)
        let profile = Feature(.sketch(.init(frame: frame, draft: section)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let sweep = Feature(.revolve(.init(angle: .pi / 2, axisEntityId: axis.id)), inputs: [.profile(profile.id)])
        try await append(sweep, to: history)
        let body = try XCTUnwrap(history.current.bodies.first)
        let mesh = body.scene.mesh
        var caps: [Feature] = []
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let cap = try await service.frame(of: key, on: body.scene.solid)
            if cap.normal.z > 0.99 || cap.normal.x < -0.99 {
                let detail = try rectangle(Point2(2, 2), Point2(3, 3))
                caps.append(Feature(.sketch(.init(frame: cap, draft: detail)), inputs: [.face(body.version, key)]))
            }
        }
        XCTAssertEqual(caps.count, 2)
        for dependent in caps { try await append(dependent, to: history) }

        _ = try section.positionedCircle(center: Point2(5, 3), radius: 1)
        var edit = history.current.package
        edit.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: section))
        let withOpening = try await history.prepare(edit, editing: profile.id)
        XCTAssertTrue(withOpening.downstreamProblems.isEmpty, withOpening.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(withOpening)
        let opened = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(opened.id, body.id)
        XCTAssertEqual(opened.scene.properties.volume, 90 * .pi - 2.5 * .pi * .pi, accuracy: 1e-5)

        edit = history.current.package
        edit.manifest.features[1].parameters = .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id))
        let full = try await history.prepare(edit, editing: sweep.id)
        XCTAssertEqual(Set(full.downstreamProblems.map(\.id)), Set(caps.map(\.id)))
        try history.commit(full)
        for cap in caps { XCTAssertEqual(history.current.states[cap.id]?.title, "Blocked") }

        edit = history.current.package
        edit.manifest.features[1].parameters = sweep.parameters
        let recovered = try await history.prepare(edit, editing: sweep.id)
        XCTAssertTrue(recovered.downstreamProblems.isEmpty)
        try history.commit(recovered)
        for cap in caps { XCTAssertEqual(history.current.states[cap.id], .valid) }
        XCTAssertEqual(history.current.bodies.first?.id, body.id)
    }

    func testEdgeFinishRejectsAnUnsupportedSeamEvenWithAValidEdge() async throws {
        let service = geometry
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 8))])
        let extrusion = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let source = try XCTUnwrap(extrusion.first?.solid)
        let payload = try await service.encodeBRep(source)
        let cylinder = try await service.decodeBRep(payload)
        let scene = try await service.scene(for: cylinder)
        let mesh = scene.mesh
        let seam = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points]
            guard let first = points.first, let last = points.last else { return false }
            return abs(last.z - first.z) > 9
        })
        let rim = try XCTUnwrap(mesh.edges.first { $0.points.count > 4 })
        let rimKey = try XCTUnwrap(mesh.edgeReferences[rim.key])
        let seamKey = try XCTUnwrap(mesh.edgeReferences[seam.key])
        _ = try await service.fillet(cylinder, edges: [rimKey], radius: 1)
        for chamfer in [false, true] {
            do {
                _ = try await service.fillet(cylinder, edges: [rimKey, seamKey], radius: 1, chamfer: chamfer)
                XCTFail("A seam cannot be accepted as part of an edge finish.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.edges])
                XCTAssertEqual(failure.inputIndex, 1)
            }
        }
        do {
            _ = try await service.fillet(cylinder, edges: [], radius: 1)
            XCTFail("An edge finish needs at least one edge.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .missingInput)
            XCTAssertEqual(failure.fields, [.edges])
        }
        let unchanged = try await service.properties(of: cylinder)
        XCTAssertEqual(unchanged.volume, scene.properties.volume, accuracy: 1e-6)
    }

    @MainActor
    func testRevolvedJoinAndCutKeepTheTargetBodyThroughReplay() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let history = PartHistory(evaluator: evaluator)
        func revolve(radius: Double, from low: Double, to high: Double, mode: ExtrudeParameters.Mode,
                     target: BodyVersion? = nil) async throws -> EvaluatedBody {
            var profile = try rectangle(Point2(0, low), Point2(radius, high))
            let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 12)), construction: true)
            profile.entities.append(axis)
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            var inputs: [FeatureInput] = [.profile(sketch.id)]
            if let target { inputs.append(.target(target)) }
            try await append(Feature(.revolve(.init(angle: 2 * .pi, mode: mode, axisEntityId: axis.id)),
                                     inputs: inputs), to: history)
            return try XCTUnwrap(history.current.bodies.first)
        }

        let base = try await revolve(radius: 4, from: 0, to: 5, mode: .newBody)
        XCTAssertEqual(base.scene.properties.volume, 80 * .pi, accuracy: 0.001)
        let joined = try await revolve(radius: 3, from: 3, to: 8, mode: .join, target: base.version)
        XCTAssertEqual(joined.id, base.id)
        XCTAssertEqual(joined.scene.properties.volume, 107 * .pi, accuracy: 0.001)
        let cut = try await revolve(radius: 1, from: -1, to: 9, mode: .cut, target: joined.version)
        XCTAssertEqual(cut.id, base.id)
        XCTAssertEqual(cut.scene.properties.volume, 99 * .pi, accuracy: 0.001)
        XCTAssertEqual(cut.scene.properties.solidCount, 1)
        let saved = try folder().appendingPathComponent("Turned Sleeve.maccad")
        try await NativePackage.save(history.current.package, to: saved)
        let reopened = try await evaluator.evaluate(NativePackage.open(saved))
        XCTAssertEqual(reopened.active[base.id], cut.version)
        XCTAssertTrue(reopened.states.values.allSatisfy { $0 == .valid })
        XCTAssertEqual(try XCTUnwrap(reopened.bodies.first).scene.properties.volume, 99 * .pi, accuracy: 0.001)
    }

    func testMeasurementWitnessRemainsVisibleWhenItsVertexCrossesTheCameraPlane() throws {
        let size = CGSize(width: 800, height: 600)
        let aspect = Float(size.width / size.height)
        let span = MeasurementReading.Span(first: .zero, second: SIMD3(60, 40, 50))
        var camera = Camera()
        camera.fit(minimum: span.first, maximum: span.second)
        camera.projection = .perspective
        let normalView = camera.matrix(aspect: aspect, relativeTo: camera.center)
        XCTAssertEqual(try XCTUnwrap(span.projected(camera: camera, matrix: normalView, size: size)).visibleVertices.count, 2)

        let midpoint = CGPoint(x: size.width / 2, y: size.height / 2)
        camera.zoom(4, anchoredAt: midpoint, in: size)
        let perspective = camera.matrix(aspect: aspect, relativeTo: camera.center)
        XCTAssertNil(camera.screenPoint(span.second, matrix: perspective, size: size))
        let blueprint = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        for lens in [perspective, blueprint] {
            let witness = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size))
            XCTAssertEqual(witness.start.x, 0, accuracy: 1e-5)
            XCTAssertEqual(witness.end.x, size.width, accuracy: 1e-5)
            XCTAssertTrue(witness.visibleVertices.isEmpty, "The viewport border is not a measured endpoint.")
        }

        let partial = MeasurementReading.Span(first: camera.center, second: span.second)
        let oneVertex = try XCTUnwrap(partial.projected(camera: camera, matrix: perspective, size: size))
        XCTAssertEqual(oneVertex.visibleVertices, [midpoint])
        let behind = MeasurementReading.Span(first: span.second,
                                            second: span.second + 10 * SIMD3<Double>(camera.eyeDirection))
        XCTAssertNil(behind.projected(camera: camera, matrix: perspective, size: size))
    }

    func testSectionOffsetReadoutDistinguishesValuesRoundedToTheSameFieldText() throws {
        let locale = Locale(identifier: "en_US")
        let below = SectionOffsetDisplay(offset: 4.9999999, unit: .mm, locale: locale)
        let boundary = SectionOffsetDisplay(offset: 5, unit: .mm, locale: locale)
        let above = SectionOffsetDisplay(offset: 5.00000001, unit: .mm, locale: locale)
        XCTAssertEqual(below.text, "5")
        XCTAssertEqual(below.text, boundary.text)
        XCTAssertEqual(above.text, boundary.text)
        let lowerPrecision = try XCTUnwrap(below.hiddenPrecision)
        let upperPrecision = try XCTUnwrap(above.hiddenPrecision)
        XCTAssertEqual(lowerPrecision.shownOffset, 5)
        XCTAssertEqual(upperPrecision.shownOffset, 5)
        XCTAssertEqual(lowerPrecision.description, "1E-7 mm below shown offset")
        XCTAssertEqual(upperPrecision.description, "1E-8 mm above shown offset")
        XCTAssertNil(boundary.hiddenPrecision)

        let inches = SectionOffsetDisplay(offset: 25.4, unit: .inch, locale: locale)
        XCTAssertEqual(inches.text, "1")
        XCTAssertNil(inches.hiddenPrecision)
        let preciseInches = SectionOffsetDisplay(offset: 25.4000001, unit: .inch, locale: locale)
        XCTAssertEqual(preciseInches.text, inches.text)
        XCTAssertEqual(try XCTUnwrap(preciseInches.hiddenPrecision).shownOffset, 25.4)
        XCTAssertTrue(try XCTUnwrap(preciseInches.hiddenPrecision).description.hasSuffix("in above shown offset"))

        let translated = SectionOffsetDisplay(offset: 92_001 - 0.00000001, unit: .mm, locale: locale)
        XCTAssertEqual(translated.text, "92001")
        XCTAssertTrue(try XCTUnwrap(translated.hiddenPrecision).description.hasSuffix("mm below shown offset"))
    }

    func testSectionClipsMeasurementWitnessWithoutAddingAnEndpoint() throws {
        let size = CGSize(width: 801, height: 600)
        let aspect = Float(size.width / size.height)
        let first = SIMD3(90_000.0, 30, 10)
        let second = SIMD3(90_000.006, 30.001, 10.002)
        let span = MeasurementReading.Span(first: first, second: second)
        let offset = 90_000.002
        var camera = Camera()
        camera.fit(minimum: first, maximum: second)
        camera.angles = Camera.Orientation.front.angles
        camera.projection = .perspective
        let perspective = camera.matrix(aspect: aspect, relativeTo: camera.center)
        let blueprint = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        let fraction = (offset - first.x) / (second.x - first.x)
        let crossing = SIMD3(offset, first.y + fraction * (second.y - first.y),
                            first.z + fraction * (second.z - first.z))

        for lens in [perspective, blueprint] {
            let full = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size))
            XCTAssertEqual(full.visibleVertices.count, 2)
            XCTAssertFalse(full.isSectionClipped)
            let cut = try XCTUnwrap(camera.screenPoint(crossing, matrix: lens, size: size))
            var section = ViewportSection(axis: .x, offset: offset)
            let right = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertTrue(right.isSectionClipped)
            XCTAssertEqual(right.start.x, cut.x, accuracy: 0.001)
            XCTAssertEqual(right.start.y, cut.y, accuracy: 0.001)
            XCTAssertEqual(right.end, full.end)
            XCTAssertEqual(right.visibleVertices, [full.end])

            section.keepPositive = false
            let left = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertTrue(left.isSectionClipped)
            XCTAssertEqual(left.start, full.start)
            XCTAssertEqual(left.end, right.start)
            XCTAssertEqual(left.visibleVertices, [full.start])

            section.offset = first.x
            let atPlane = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertEqual(atPlane.visibleVertices, [full.start])
            XCTAssertEqual(atPlane.start, atPlane.end)
            section.offset -= 0.001
            XCTAssertNil(span.projected(camera: camera, matrix: lens, size: size, section: section))
        }
    }

    @MainActor
    func testLiveMeasurementsUseExactGeometryAndCurrentUnits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        for x in [0.0, 50.8] {
            let draft = try rectangle(Point2(x, 0), Point2(x + 25.4, 25.4))
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature(.extrude(.init(distance: 25.4)), inputs: [.profile(sketch.id)]), to: history)
        }
        let directory = try folder()
        let file = directory.appendingPathComponent("Measurement Cubes.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        let first = try XCTUnwrap(document.part.bodies.first)
        let second = try XCTUnwrap(document.part.bodies.last)
        let baseline = document.part.package.manifest.revision
        let locale = Locale(identifier: "en_US_POSIX")

        @MainActor func reading(_ mode: MeasurementMode) async throws -> MeasurementReading {
            for _ in 0..<200 {
                if case .reading(let value) = document.measurement, value.mode == mode { return value }
                try await Task.sleep(for: .milliseconds(5))
            }
            return try XCTUnwrap(nil, "Measurement did not publish for \(mode.rawValue)")
        }
        func click(_ kind: SceneDocument.Pick.Kind, _ body: EvaluatedBody, _ key: String, additive: Bool = false) {
            document.select(.init(kind: kind, version: body.version, key: key, location: .zero),
                            additive: additive, generation: document.viewportGeneration)
        }
        func vertex(in body: EvaluatedBody, at point: SIMD3<Double>) throws -> String {
            let mesh = body.scene.mesh
            let index = try XCTUnwrap(mesh.corners.firstIndex(where: { simd_distance(mesh.worldPoint($0), point) < 1e-5 }))
            return try XCTUnwrap(mesh.vertexReferences[UInt32(index + 1)])
        }

        document.measure()
        document.setMeasurementMode(.volume)
        click(.body, first, "")
        let volume = try await reading(.volume)
        XCTAssertEqual(volume.formatted(in: .inch, locale: locale), "1 in³")

        document.setMeasurementMode(.length)
        let edge = try XCTUnwrap(first.scene.mesh.edgeReferences.values.first)
        click(.edge, first, edge)
        let length = try await reading(.length)
        XCTAssertEqual(length.formatted(in: .inch, locale: locale), "1 in")
        document.setMeasurementMode(.area)
        click(.face, first, try XCTUnwrap(first.scene.mesh.faceReferences.values.first))
        let area = try await reading(.area)
        XCTAssertEqual(area.formatted(in: .inch, locale: locale), "1 in²")

        document.setMeasurementMode(.distance)
        let start = try vertex(in: first, at: .zero)
        let end = try vertex(in: second, at: SIMD3(50.8, 25.4, 25.4))
        click(.vertex, first, start)
        click(.vertex, second, end, additive: true)
        let distance = try await reading(.distance)
        let span = try XCTUnwrap(distance.span)
        XCTAssertEqual(span.first, .zero)
        XCTAssertEqual(span.delta.x, 50.8, accuracy: 1e-8)
        XCTAssertEqual(span.delta.y, 25.4, accuracy: 1e-8)
        XCTAssertEqual(span.delta.z, 25.4, accuracy: 1e-8)
        XCTAssertEqual(distance.magnitude, sqrt(6) * 25.4, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest.revision, baseline)
        XCTAssertFalse(document.canUndo)

        document.setUnits(.inch)
        await waitForWorker(document)
        let converted = try await reading(.distance)
        XCTAssertEqual(document.picks.count, 2)
        XCTAssertEqual(converted.formatted(in: document.unit, locale: locale), "2.44949 in")
        click(.vertex, first, start, additive: true)
        XCTAssertEqual(document.picks.count, 1)
        document.cancelEditing()
        XCTAssertNil(document.measurementMode)
        XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.picks.count, 1)
    }

    @MainActor
    func testCanceledMeasurementCannotReplaceTheCurrentReading() async throws {
        let entered = expectation(description: "Edge measurement entered OCCT")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let shouldHold = hold.withLock { armed in
                defer { armed = false }
                return armed
            }
            if shouldHold {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openPart(fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")).value
        let body = try XCTUnwrap(document.part.bodies.first)
        let edge = try XCTUnwrap(body.scene.mesh.edgeReferences.values.first)
        document.measure()
        document.setMeasurementMode(.length)
        hold.withLock { $0 = true }
        document.select(.init(kind: .edge, version: body.version, key: edge), additive: false,
                        generation: document.viewportGeneration)
        await fulfillment(of: [entered], timeout: 4)
        document.setMeasurementMode(.volume)
        let expected = MeasurementState.reading(.init(mode: .volume, magnitude: body.scene.properties.volume))
        for _ in 0..<200 where document.measurement != expected { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.measurement, expected)
        release.signal()
        for _ in 0..<200 where service.isWorkerBusy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(service.isWorkerBusy)
        XCTAssertEqual(document.measurement, expected)
    }

    @MainActor
    func testPreviewReportsDisjointOutputsWithoutCountingExistingStock() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let base = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 10)))),
                           inputs: [.datum(.xy)])
        try await append(base, to: history)
        try await append(Feature(.extrude(.init(distance: 5)), inputs: [.profile(base.id)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        var outlines = SketchDraft()
        try outlines.rectangle(Point2(20, 0), Point2(30, 5))
        try outlines.rectangle(Point2(40, 0), Point2(45, 3))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: outlines)), inputs: [.datum(.xy)])
        try await append(profile, to: history)

        let directory = try folder()
        let file = directory.appendingPathComponent("Disjoint Results.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openPart(file).value
        document.selectFeature(profile.id)
        let viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        document.beginCommand(.extrude)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.previewBodies.count, 2)
        XCTAssertFalse(document.previewBodies.contains { $0.id == stock.id })
        XCTAssertEqual(document.displayPart.bodies.count, 3)
        XCTAssertEqual(document.previewBodies.reduce(0) { $0 + $1.scene.properties.volume }, 520, accuracy: 1e-6)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integersIn: 1...2))
        XCTAssertEqual(document.removedBodyCount, 0)
        viewport.update(increasedContrast: false, light: false)
        let uploads = viewport.meshUploadCount
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 3)
        let outputs = document.part.bodies.dropFirst().map(\.version)
        XCTAssertEqual(document.inspectedBodies.map(\.version), outputs)
        XCTAssertNil(document.selectedBody)
        XCTAssertNil(document.focusedBody)
        for format in [SceneDocument.ExchangeFormat.step, .stl] {
            document.chooseExport(format)
            let request = try XCTUnwrap(document.exportRequest)
            XCTAssertEqual(request.scope.initialSelection, Set(outputs.map(\.bodyId)))
            XCTAssertEqual(request.scope.visible.count, 3)
            document.exportRequest = nil
        }
        XCTAssertTrue(document.changedBodyIndices(in: document.visibleGeometry).isEmpty)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        document.beginCommand(.transform)
        XCTAssertNil(document.command?.target)
        document.cancelEditing()
        document.editSelected()
        document.changeCommand { $0.amount = "10" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertEqual(document.previewBodies.map(\.version), outputs)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integersIn: 1...2))
        document.cancelEditing()
        document.selectBody(stock.id)
        XCTAssertEqual(document.inspectedBodies.map(\.id), [stock.id])
        XCTAssertNil(document.selectedFeature)
        XCTAssertEqual(document.exportScope().initialSelection, [stock.id])
        let other = try XCTUnwrap(document.part.versions[outputs[0]])
        let stockFace = try XCTUnwrap(stock.scene.mesh.faceReferences.values.first)
        let otherFace = try XCTUnwrap(other.scene.mesh.faceReferences.values.first)
        document.select(.init(kind: .face, version: stock.version, key: stockFace),
                        additive: false, generation: document.viewportGeneration)
        document.select(.init(kind: .face, version: other.version, key: otherFace),
                        additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks.map(\.version.bodyId), [stock.id, other.id])
        XCTAssertEqual(document.exportScope().initialSelection, [stock.id, other.id])
    }

    func testBodyRenameDraftCannotFollowADifferentBodyWithTheSameName() {
        let first = BodyRenameDraft.Target(id: CADID(), name: "Stock")
        let second = BodyRenameDraft.Target(id: CADID(), name: "Stock")
        let renamed = BodyRenameDraft.Target(id: second.id, name: "Right Support")
        var draft = BodyRenameDraft()

        draft.update(first, text: "Left Support")
        XCTAssertEqual(draft.submission(for: first, selected: first), "Left Support")
        XCTAssertEqual(draft.text(for: second), "Stock")
        XCTAssertNil(draft.submission(for: first, selected: second))
        XCTAssertNil(draft.submission(for: second, selected: second))

        draft.update(second)
        XCTAssertEqual(draft.text(for: second), "Stock")
        XCTAssertNil(draft.submission(for: first, selected: second))
        draft.update(second, text: renamed.name)
        XCTAssertEqual(draft.submission(for: second, selected: second), renamed.name)

        draft.update(renamed)
        draft.update(renamed, text: "Unsubmitted Name")
        XCTAssertEqual(draft.text(for: second), "Stock", "Undo changes the committed name of the same body.")
        XCTAssertNil(draft.submission(for: renamed, selected: second))
        draft.update(second)
        XCTAssertEqual(draft.text(for: second), "Stock")
        draft.update(renamed)
        XCTAssertEqual(draft.text(for: renamed), "Right Support", "Redo restores only the committed name.")
    }

    @MainActor
    func testFeatureAndBodyRenamesEachCommitOnceAndSkipUnchangedNames() async throws {
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openPart(fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")).value
        let original = document.part.package.manifest
        let feature = try XCTUnwrap(original.features.last)
        let body = try XCTUnwrap(document.part.bodies.first)
        let bodyName = try XCTUnwrap(original.bodies.first { $0.id == body.id }?.name)
        document.selectFeature(feature.id)

        XCTAssertNil(document.renameSelected("  "))
        XCTAssertFalse(document.isWorking)
        XCTAssertEqual(document.renameSelected("  \(feature.name)\n"), feature.name)
        XCTAssertNil(document.error)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision)

        XCTAssertEqual(document.renameSelected("  Entry Radius  "), "Entry Radius")
        await waitForWorker(document)
        XCTAssertEqual(document.selectedRecord?.name, "Entry Radius")
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.renameSelected("Entry Radius"), "Entry Radius")
        XCTAssertFalse(document.isWorking)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)

        document.selectBody(body.id)
        XCTAssertNil(document.renameBody(body.id, to: String(repeating: "界", count: 129)))
        XCTAssertEqual(document.renameBody(body.id, to: " \(bodyName) "), bodyName)
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.renameBody(body.id, to: "  Pocket Plate  "), "Pocket Plate")
        await waitForWorker(document)
        XCTAssertEqual(document.selectedBodyName, "Pocket Plate")
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 2)

        document.undo()
        XCTAssertEqual(document.selectedBodyName, bodyName)
        XCTAssertEqual(document.part.package.manifest.features.last?.name, "Entry Radius")
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.name, feature.name)
        XCTAssertFalse(document.canUndo)
        document.redo()
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features.last?.name, "Entry Radius")
        XCTAssertEqual(document.selectedBodyName, "Pocket Plate")
        XCTAssertFalse(document.canRedo)
        XCTAssertEqual(document.part.bodies.first?.version, body.version)
        let properties = try XCTUnwrap(document.part.bodies.first?.scene.properties)
        XCTAssertEqual(properties.volume, body.scene.properties.volume, accuracy: 1e-8)
        XCTAssertEqual(properties.minimum, body.scene.properties.minimum)
        XCTAssertEqual(properties.maximum, body.scene.properties.maximum)
    }

    func testBodyDisplayLabelsDoNotCollideWithAnExistingHiddenSuffix() {
        var first = BodyRecord(id: CADID(), name: "Blank", visible: false)
        var second = BodyRecord(id: CADID(), name: "Blank (hidden)")
        let labels = BodyDisplayNames([first, second])
        XCTAssertEqual(labels.label(for: first.id, includingVisibility: true), "Blank · Body 1 (hidden)")
        XCTAssertEqual(labels.label(for: second.id, includingVisibility: true), "Blank (hidden) · Body 2")

        first.visible = true
        second.visible = false
        let switched = BodyDisplayNames([first, second])
        XCTAssertEqual(switched.label(for: first.id), labels.label(for: first.id))
        XCTAssertEqual(switched.label(for: second.id), labels.label(for: second.id))
        XCTAssertNotEqual(switched.label(for: first.id, includingVisibility: true),
                          switched.label(for: second.id, includingVisibility: true))
    }

    @MainActor
    func testDuplicateHiddenCuttersKeepTheirLabelsAcrossBooleanRoleFilters() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        for (start, end) in [(Point2.zero, Point2(60, 40)), (Point2(8, 5), Point2(14, 11)),
                             (Point2(30, 10), Point2(38, 16))] {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(start, end))),
                                 inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        }
        let bodies = history.current.bodies.map(\.version)
        XCTAssertEqual(bodies.count, 3)
        let stock = bodies[0], first = bodies[1], second = bodies[2]
        var package = history.current.package
        package.manifest.bodies = [BodyRecord(id: stock.bodyId, name: "Stock"),
                                   BodyRecord(id: first.bodyId, name: "Cutter", visible: false),
                                   BodyRecord(id: second.bodyId, name: "Cutter", visible: false)]
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(package).value
        let names = document.bodyDisplayNames
        let firstLabel = names.label(for: first.bodyId, includingVisibility: true)
        let secondLabel = names.label(for: second.bodyId, includingVisibility: true)
        XCTAssertEqual(firstLabel, "Cutter (1 of 2) (hidden)")
        XCTAssertEqual(secondLabel, "Cutter (2 of 2) (hidden)")

        document.selectBody(stock.bodyId)
        document.beginCommand(.boolean)
        document.changeCommand { $0.operation = .cut }
        let commandID = try XCTUnwrap(document.command?.id)
        XCTAssertFalse(document.canPickBody(for: .tool))

        document.setCommandBody(first, for: .target)
        let filtered = document.part.bodies(before: commandID).map(\.version).filter { $0 != document.command?.target }
        XCTAssertEqual(filtered.map { names.label(for: $0.bodyId, includingVisibility: true) }, ["Stock", secondLabel])

        document.setCommandBody(stock, for: .target)
        let tools = document.part.bodies(before: commandID).map(\.version).filter { $0 != document.command?.target }
        let tool = try XCTUnwrap(tools.first { names.label(for: $0.bodyId, includingVisibility: true) == secondLabel })
        XCTAssertEqual(tool, second)
        document.setCommandBody(tool, for: .tool)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the selected hidden tool to preview.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 18_816, accuracy: 1e-6)

        let alternate = try XCTUnwrap(tools.first { names.label(for: $0.bodyId, includingVisibility: true) == firstLabel })
        document.setCommandBody(alternate, for: .tool)
        await waitForWorker(document)
        XCTAssertEqual(document.command?.tool, first)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the other hidden tool to preview.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 18_912, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["Stock", "Cutter", "Cutter"])
        XCTAssertEqual(document.exportScope().bodies.map(\.item.name), ["Stock", "Cutter", "Cutter"])
        document.setCommandBody(first, for: .target)
        XCTAssertNil(document.command?.tool)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.tool])
        XCTAssertEqual(document.inputIssue?.message, "Select a tool body.")
        document.cancelEditing()
    }

    @MainActor
    func testViewportBodyRolesSelectBooleanOperandsBeforeTheFeatureAndUndo() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        for (x, height) in [(0.0, 5.0), (5, 5), (12, 8)] {
            let draft = try rectangle(Point2(x, 0), Point2(x + 10, 10))
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature(.extrude(.init(distance: height)), inputs: [.profile(sketch.id)]), to: history)
        }
        let bodies = history.current.bodies
        XCTAssertEqual(bodies.count, 3)
        let left = bodies[0].version, right = bodies[1].version, hidden = bodies[2].version
        var package = history.current.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == hidden.bodyId })
        package.manifest.bodies[hiddenIndex].visible = false
        let directory = try folder()
        let file = directory.appendingPathComponent("Overlapping Bodies.maccad")
        try await NativePackage.save(package, to: file)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(file).value
        document.orient(.top, animated: false)
        let size = CGSize(width: 512, height: 512)
        func pick(atX x: Float, kind: SceneDocument.Pick.Kind) -> SceneDocument.Pick? {
            let clip = document.camera.matrix(aspect: 1) * SIMD4(x, 5, 5, 1)
            let point = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            return ViewportPick.find(point: point, size: size, camera: document.camera,
                                     bodies: document.visibleGeometry, kind: kind, target: nil)
        }
        let leftFace = try XCTUnwrap(pick(atX: 2, kind: .face))
        let rightFace = try XCTUnwrap(pick(atX: 13, kind: .face))
        XCTAssertEqual(leftFace.version, left)
        XCTAssertEqual(rightFace.version, right)
        document.select(rightFace, additive: false, generation: document.viewportGeneration)
        document.select(leftFace, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.selectedBody, left.bodyId)
        document.select(leftFace, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [rightFace])
        XCTAssertEqual(document.selectedBody, right.bodyId)
        document.beginCommand(.transform)
        XCTAssertEqual(document.command?.target, right)
        document.cancelEditing()
        document.select(rightFace, additive: true, generation: document.viewportGeneration)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertNil(document.selectedBody)

        document.beginCommand(.boolean)
        document.changeCommand { $0.operation = .cut }
        func clickBody(_ x: Float) {
            document.select(pick(atX: x, kind: .body), additive: false, generation: document.viewportGeneration)
        }

        let stale = document.viewportGeneration
        document.toggleBodyPicking(for: .target)
        XCTAssertEqual(document.bodyPickRole, .target)
        let pickGeneration = document.viewportGeneration
        let draft = document.command
        document.cancelCommand()
        XCTAssertNil(document.bodyPickRole)
        XCTAssertEqual(document.command, draft)
        XCTAssertNotEqual(document.viewportGeneration, pickGeneration)

        document.toggleBodyPicking(for: .target)
        document.select(.init(kind: .body, version: right, key: ""), additive: false, generation: stale)
        XCTAssertEqual(document.command?.target, left)
        clickBody(13)
        XCTAssertEqual(document.command?.target, right)
        XCTAssertNil(document.command?.tool)
        XCTAssertNil(document.bodyPickRole)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])

        document.toggleBodyPicking(for: .tool)
        clickBody(13)
        XCTAssertEqual(document.inputIssue?.fields, [.tool])
        XCTAssertNil(document.command?.tool)
        clickBody(2)
        XCTAssertNil(document.inputIssue)
        XCTAssertEqual(document.command?.tool, left)
        XCTAssertNil(document.bodyPickRole)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The Boolean should preview")
        XCTAssertEqual(document.removedBodyCount, 1)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integer: 0))
        document.applyPreview()

        let boolean = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(boolean.inputs, [.target(right), .tool(left)])
        XCTAssertNil(document.part.active[left.bodyId])
        XCTAssertEqual(document.part.active[hidden.bodyId], hidden)
        XCTAssertEqual(try XCTUnwrap(document.part.visibleBodies.first).scene.properties.volume, 250, accuracy: 1e-6)
        document.selectFeature(boolean.id)
        document.editSelected()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        document.cancelEditing()
        document.undo()
        XCTAssertEqual(document.part.visibleBodies.map(\.version), [left, right])

        document.beginCommand(.boolean)
        document.changeCommand { $0.operation = .cut }
        document.setCommandBody(right, for: .target)
        document.setCommandBody(hidden, for: .tool)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.removedBodyCount, 1)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [left.bodyId, right.bodyId])
        document.cancelEditing()

        document.selectBody(left.bodyId)
        document.beginCommand(.transform)
        document.toggleBodyPicking(for: .target)
        document.select(.init(kind: .body, version: hidden, key: ""), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.target, left)
        document.setCommandBody(hidden, for: .target)
        XCTAssertEqual(document.command?.target, hidden)
        XCTAssertNil(document.bodyPickRole)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        document.changeCommand { $0.translation[2] = "5" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.visibleGeometry.map(\.id), [left.bodyId, right.bodyId, hidden.bodyId])
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integer: 2))
        document.applyPreview()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        XCTAssertEqual(document.part.package.manifest.bodies.first { $0.id == hidden.bodyId }?.visible, false)
        let applied = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(document.selectedFeature, applied.id)
        XCTAssertNil(document.selectedBody)
        XCTAssertEqual(document.focusedBody?.id, hidden.bodyId)
        XCTAssertEqual(document.inspectedBodies.map(\.id), [hidden.bodyId])
        let magnitude = try XCTUnwrap(document.focusedBody?.scene.properties.volume)
        XCTAssertEqual(magnitude, 800, accuracy: 1e-6)
        document.measure()
        let volume = MeasurementState.reading(.init(mode: .volume, magnitude: magnitude))
        for _ in 0..<200 where document.measurement != volume { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.measurement, volume)
        document.beginCommand(.transform)
        XCTAssertEqual(document.command?.target, document.part.active[hidden.bodyId])
        document.cancelEditing()
        document.undo()
        XCTAssertNil(document.selectedFeature)
        XCTAssertEqual(document.part.active[hidden.bodyId], hidden)
    }

    @MainActor
    func testCandidateReusesIndependentGeometryAndChecksThatTargetsAreStillActive() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let history = PartHistory(evaluator: evaluator)
        func stock(_ start: Point2) async throws -> (Feature, EvaluatedBody) {
            let profile = try rectangle(start, start + Point2(10, 10))
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
            try await append(extrusion, to: history)
            return (extrusion, try XCTUnwrap(history.current.bodies.last))
        }
        let (extrusion, first) = try await stock(.zero)
        let (_, independent) = try await stock(Point2(28, 0))
        let earlier = Feature(.transform(.init(translation: SIMD3(0, 0, 3))), inputs: [.target(first.version)], enabled: false)
        let later = Feature(.transform(.init(translation: SIMD3(2, 0, 0))), inputs: [.target(first.version)])
        try await append(earlier, to: history)
        try await append(later, to: history)
        let initial = history.current
        XCTAssertTrue(initial.versions[independent.version]?.scene.solid === independent.scene.solid)

        var modified = initial.package
        let stockIndex = try XCTUnwrap(modified.manifest.features.firstIndex { $0.id == extrusion.id })
        modified.manifest.features[stockIndex].parameters = .extrude(.init(distance: 11))
        let resized = try await history.prepare(modified, editing: extrusion.id)
        XCTAssertTrue(resized.downstreamProblems.isEmpty)
        XCTAssertTrue(resized.result.versions[independent.version]?.scene.solid === independent.scene.solid)
        let moved = BodyVersion(first.id, later.id)
        let rebuilt = try XCTUnwrap(resized.result.versions[moved])
        XCTAssertFalse(rebuilt.scene.solid === initial.versions[moved]?.scene.solid)
        XCTAssertEqual(rebuilt.scene.properties.maximum.z, 11, accuracy: 1e-6)

        var enabled = initial.package
        let enableIndex = try XCTUnwrap(enabled.manifest.features.firstIndex { $0.id == earlier.id })
        enabled.manifest.features[enableIndex].enabled = true
        let changed = try await history.prepare(enabled, editing: earlier.id)
        XCTAssertEqual(changed.result.active[first.id]?.featureId, earlier.id)
        XCTAssertEqual(changed.result.states[later.id]?.title, "Blocked")
        XCTAssertTrue(changed.result.upstreamFailures.isEmpty, "A subsequent result that already used the target is not fallback geometry.")
        XCTAssertEqual(changed.downstreamProblems.count, 1)
        XCTAssertTrue(changed.result.versions[independent.version]?.scene.solid === independent.scene.solid)
        try history.commit(changed)
        var renamed = history.current.package
        renamed.manifest.features[enableIndex].name = "Stock offset"
        let rename = try await history.prepare(renamed)
        XCTAssertTrue(rename.downstreamProblems.isEmpty)
        XCTAssertEqual(rename.result.states[later.id], .blocked("Stock offset already consumed the target body version."))
        try history.commit(rename)
        let invalidCut = Feature(.boolean(.cut), inputs: [.target(independent.version), .tool(first.version)])
        do {
            try await append(invalidCut, to: history)
            XCTFail("A previously consumed tool version cannot be reused.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.tool])
            XCTAssertEqual(failure.message, "Stock offset already consumed the tool body version.")
        }
    }

    @MainActor
    func testColoredSTEPUnionChamferTransformAndSTL() async throws {
        let service = geometry
        let directory = try folder()
        let step = directory.appendingPathComponent("Colors.step")
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let moved = try await service.transform(stock, by: .init(translation: SIMD3(5, 0, 0)))
        let red = [0.8, 0.1, 0.1, 1.0]
        try await service.writeSTEP([
            .init(solid: stock, name: "Red stock", rgba: red),
            .init(solid: moved, name: "Blue tool", rgba: [0.1, 0.1, 0.8, 1])
        ], to: step)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.bodies.count, 2)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["Red stock", "Blue tool"])
        let target = try XCTUnwrap(document.part.bodies.first)
        let tool = try XCTUnwrap(document.part.bodies.last)
        XCTAssertEqual(tool.scene.properties.minimum.x, 5, accuracy: 1e-6)
        let color = try XCTUnwrap(target.rgba)
        for (value, expected) in zip(color, red) { XCTAssertEqual(value, expected, accuracy: 0.002) }
        document.selectBody(target.id)
        document.beginCommand(.boolean)
        document.changeCommand { $0.tool = tool.version }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertNotNil(document.preview)
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 1)
        let union = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(union.id, target.id)
        XCTAssertEqual(union.rgba, target.rgba)
        XCTAssertEqual(union.scene.properties.volume, 1500, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.bodies.count, 2)
        document.redo()

        let edge = try XCTUnwrap(union.scene.mesh.edgeReferences.sorted(by: { $0.key < $1.key }).first?.value)
        document.beginCommand(.chamfer)
        document.changeCommand { $0.edges = [edge] }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        document.applyPreview()
        let chamfer = try XCTUnwrap(document.part.bodies.first)
        XCTAssertLessThan(chamfer.scene.properties.volume, 1500)
        document.beginCommand(.transform)
        document.changeCommand { $0.rotation = ["90", "0", "90"]; $0.translation = ["20", "5", "0"] }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        document.applyPreview()
        let transformed = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(transformed.id, target.id)
        XCTAssertEqual(transformed.scene.properties.minimum.y, 5, accuracy: 1e-6)
        XCTAssertEqual(transformed.scene.properties.maximum.y, 20, accuracy: 1e-6)
        XCTAssertEqual(transformed.scene.properties.volume, chamfer.scene.properties.volume, accuracy: 1e-6)

        let reexport = directory.appendingPathComponent("Red result.step")
        await document.exportSTEP(to: reexport)?.value
        let reopened = try await service.importSTEP(reexport)
        XCTAssertEqual(reopened.solids.first?.name, "Red stock")
        XCTAssertEqual(try XCTUnwrap(reopened.solids.first?.rgba?.first), red[0], accuracy: 0.002)

        let stl = directory.appendingPathComponent("Cube.stl")
        let inchCube = try await service.box(width: 25.4, depth: 25.4, height: 25.4)
        try await STEPDestination.write(to: stl) { try await service.writeSTL([.init(solid: inchCube, name: "Cube")], to: $0) }
        let bytes = try Data(contentsOf: stl)
        func word(_ offset: Int) -> UInt32 { bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) } }
        XCTAssertEqual(word(80), 12)
        XCTAssertEqual(bytes.count, 84 + 50 * 12)
        var volume = 0.0
        var minimum = SIMD3<Float>(repeating: .infinity)
        var maximum = -minimum
        for offset in stride(from: 84, to: bytes.count, by: 50) {
            func vector(_ position: Int) -> SIMD3<Float> {
                SIMD3(Float(bitPattern: word(position)), Float(bitPattern: word(position + 4)), Float(bitPattern: word(position + 8)))
            }
            let normal = vector(offset), a = vector(offset + 12), b = vector(offset + 24), c = vector(offset + 36)
            XCTAssertGreaterThan(simd_dot(normal, simd_cross(b - a, c - a)), 0)
            volume += Double(simd_dot(a, simd_cross(b, c))) / 6
            minimum = simd_min(minimum, simd_min(a, simd_min(b, c)))
            maximum = simd_max(maximum, simd_max(a, simd_max(b, c)))
        }
        XCTAssertEqual(volume, pow(25.4, 3), accuracy: 0.005)
        XCTAssertEqual(minimum, .zero)
        XCTAssertEqual(maximum, SIMD3(repeating: 25.4))
    }

    @MainActor
    func testSaveConflictCopyAndRecoveryLease() async throws {
        let service = geometry
        let directory = try folder()
        let native = directory.appendingPathComponent("Base.maccad")
        let copy = directory.appendingPathComponent("Copy.maccad")
        var package = PartPackage(manifest: PartManifest(occt: service.version))
        _ = try await NativePackage.save(package, to: native)
        let first = SceneDocument(geometry: service, recoveryRoot: directory)
        let second = SceneDocument(geometry: service, recoveryRoot: directory)
        await first.openPart(native).value
        await second.openPart(native).value
        second.setUnits(.cm)
        await waitForWorker(second)
        let secondSaved = await second.savePart(to: native).value
        XCTAssertTrue(secondSaved)
        first.setUnits(.inch)
        await waitForWorker(first)
        let rejected = await first.savePart(to: native).value
        XCTAssertFalse(rejected)
        XCTAssertTrue(first.saveConflict)
        XCTAssertTrue(first.dirty)
        let copied = await first.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(copied)
        XCTAssertFalse(first.dirty)
        XCTAssertEqual(first.url, copy)
        XCTAssertNotEqual(first.part.package.manifest.documentId, package.manifest.documentId)
        XCTAssertTrue(first.canUndo)
        first.undo()
        XCTAssertEqual(first.part.package.manifest.displayLengthUnit, .mm)
        XCTAssertEqual(first.url, copy)
        let currentDisk = try await NativePackage.open(native)
        XCTAssertEqual(currentDisk.manifest.displayLengthUnit, .cm)

        let root = directory.appendingPathComponent("Recovery")
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: root)
        package.manifest.revision = 10
        package.manifest.displayLengthUnit = .inch
        let saved = try await NativePackage.load(native)
        try await session?.snapshot(package, source: native, generation: saved.generation, epoch: 1)
        let activeOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(activeOffers.isEmpty)
        try await session?.clear(through: 9, epoch: 2)
        try await session?.snapshot(package, source: native, generation: saved.generation, epoch: 1)
        session = nil
        var newerSaved = saved.package
        newerSaved.manifest.revision = package.manifest.revision + 1
        try await NativePackage.save(newerSaved, to: native, expecting: .matching(saved.generation))
        let newerDisk = try await NativePackage.open(native)
        let offers = await RecoveryStore.offers(in: root)
        let offer = try XCTUnwrap(offers.first)
        XCTAssertTrue(offer.divergent)
        let claim = try RecoveryStore.claim(offer, in: root)
        let recovered = try await claim.load()
        XCTAssertEqual(recovered.manifest, package.manifest)
        XCTAssertLessThan(recovered.manifest.revision, newerDisk.manifest.revision)
        XCTAssertEqual(newerDisk.manifest.displayLengthUnit, .cm)
        let claimedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(claimedOffers.isEmpty)
        let restored = SceneDocument(geometry: service, recoveryRoot: root)
        await restored.openCopy(recovered, claim: claim).value
        XCTAssertTrue(restored.dirty)
        XCTAssertNotEqual(restored.part.package.manifest.documentId, recovered.manifest.documentId)
        let discarded = await restored.discardRecovery()
        XCTAssertTrue(discarded)
        let removedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(removedOffers.isEmpty)
    }

    @MainActor
    func testRevertClearsTheNewerRecoverySnapshotFromTheSameWindow() async throws {
        let service = geometry
        let directory = try folder()
        let native = directory.appendingPathComponent("Stock.maccad")
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 8)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let extrusion = Feature(.extrude(.init(distance: 6)), inputs: [.profile(sketch.id)])
        try await append(extrusion, to: history)
        let committed = history.current.package
        let bodyID = try XCTUnwrap(history.current.bodies.first?.id)
        let generation = try await NativePackage.save(committed, to: native)

        let otherSessionID = CADID()
        weak var closedWindow: SceneDocument?
        do {
            let document = SceneDocument(geometry: service, recoveryRoot: recovery)
            closedWindow = document
            await document.openPart(native).value
            XCTAssertFalse(document.dirty)
            document.selectFeature(extrusion.id)
            document.editSelected()
            document.changeCommand { $0.amount = "9 mm" }
            document.previewCommand()
            await waitForWorker(document)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected an extrusion preview.")
            document.applyPreview()
            document.setUnits(.cm)
            await waitForWorker(document)
            document.undo()
            XCTAssertTrue(document.dirty)
            XCTAssertTrue(document.canUndo)
            XCTAssertTrue(document.canRedo)
            let discarded = document.part.package
            XCTAssertGreaterThan(discarded.manifest.revision, committed.manifest.revision)
            XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 720, accuracy: 1e-6)

            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(40))
            while document.recoveryStatus != "Recovery snapshot saved", clock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard document.recoveryStatus == "Recovery snapshot saved" else {
                return XCTFail(document.recoveryStatus ?? "The dirty window did not write its recovery snapshot.")
            }

            // The live window holds its session lease, so the recovery picker
            // will not offer this snapshot until the window releases it.
            let activeOffers = await RecoveryStore.offers(in: recovery)
            XCTAssertTrue(activeOffers.isEmpty)
            let sessions = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
            XCTAssertEqual(sessions.count, 1)
            let session = try XCTUnwrap(sessions.first)
            let index = session.appendingPathComponent("entry.json")
            let entry = try JSONDecoder().decode(RecoveryStore.Entry.self, from: Data(contentsOf: index))
            XCTAssertEqual(entry.documentId, committed.manifest.documentId)
            XCTAssertEqual(entry.source, native)
            XCTAssertEqual(entry.generation, generation)
            XCTAssertEqual(entry.revision, discarded.manifest.revision)
            let snapshots = try FileManager.default.contentsOfDirectory(at: session, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "maccad" }
            XCTAssertEqual(snapshots.count, 1)
            let snapshotURL = try XCTUnwrap(snapshots.first)
            let snapshot = try await NativePackage.open(snapshotURL)
            XCTAssertEqual(snapshot.manifest, discarded.manifest)

            // An ended session for the same file must survive this window's Revert.
            var otherSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: otherSessionID)
            try await otherSession?.snapshot(discarded, source: native, generation: generation, epoch: 0)
            otherSession = nil

            await document.openPart(native, replacing: true).value
            XCTAssertNil(document.error)
            XCTAssertNil(document.recoveryStatus)
            XCTAssertEqual(document.url, native)
            XCTAssertFalse(document.dirty)
            XCTAssertFalse(document.canUndo)
            XCTAssertFalse(document.canRedo)
            var restored = document.part.package.manifest
            XCTAssertGreaterThan(restored.revision, discarded.manifest.revision)
            restored.revision = committed.manifest.revision
            XCTAssertEqual(restored, committed.manifest)
            let stock = try XCTUnwrap(document.part.bodies.first)
            XCTAssertEqual(stock.id, bodyID)
            XCTAssertEqual(stock.scene.properties.volume, 480, accuracy: 1e-6)
            XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
            document.cancelOperations()
        }

        XCTAssertNil(closedWindow)
        let offers = await RecoveryStore.offers(in: recovery)
        XCTAssertEqual(offers.map(\.id), [otherSessionID])
        let onDisk = try await NativePackage.load(native)
        XCTAssertEqual(onDisk.generation, generation)
        XCTAssertEqual(onDisk.package.manifest, committed.manifest)
    }

    @MainActor
    func testAbortedQuitPreservesRecoveryAndResumesTheSameDirtyRevision() async throws {
        let service = geometry
        let directory = try folder()
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        let originalID = CADID()
        var original = PartPackage(manifest: PartManifest(occt: service.version))
        original.manifest.revision = 10
        original.manifest.displayLengthUnit = .inch
        var originalSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
        try await originalSession?.snapshot(original, source: nil, generation: nil, epoch: 1)
        originalSession = nil
        let offers = await RecoveryStore.offers(in: recovery)
        let originalOffer = try XCTUnwrap(offers.first)
        let claim = try RecoveryStore.claim(originalOffer, in: recovery)
        let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
        let originalBytes = try Data(contentsOf: originalIndex)

        let restored = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .seconds(2))
        let sibling = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .seconds(2))
        await restored.openCopy(original, claim: claim).value
        sibling.setUnits(.cm)
        await waitForWorker(sibling)
        XCTAssertTrue(restored.dirty)
        XCTAssertTrue(sibling.dirty)

        let restoredIndex = try await waitForRecoveryIndex(in: recovery, matching: restored.part.package.manifest)
        let restoredBytes = try Data(contentsOf: restoredIndex)
        let siblingIndex = try await waitForRecoveryIndex(in: recovery, matching: sibling.part.package.manifest)
        let siblingBytes = try Data(contentsOf: siblingIndex)
        restored.setUnits(.cm)
        await waitForWorker(restored)
        let dirty = restored.part.package.manifest
        XCTAssertEqual(dirty.displayLengthUnit, .cm)

        XCTAssertTrue(restored.beginCloseFinalization())
        XCTAssertTrue(sibling.beginCloseFinalization())
        let restoredDiscards = try await restored.prepareRecoveryForQuit()
        let siblingDiscards = try await sibling.prepareRecoveryForQuit()
        XCTAssertEqual(restoredDiscards.count, 2)
        XCTAssertEqual(siblingDiscards.count, 1)
        do {
            try await RecoveryStore.commitQuitDiscards(restoredDiscards + siblingDiscards, in: directory)
            XCTFail("Expected the recovery commit to reject a destination outside the prepared root.")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteInvalidFileName)
        }
        XCTAssertEqual(try Data(contentsOf: restoredIndex), restoredBytes)
        XCTAssertEqual(try Data(contentsOf: siblingIndex), siblingBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        restored.abortCloseFinalization()
        sibling.abortCloseFinalization()
        XCTAssertTrue(restored.canUndo)
        XCTAssertFalse(restored.fileFinalizing)
        let stillClaimed = try await claim.load()
        XCTAssertEqual(stillClaimed.manifest, original.manifest)

        let rescheduledIndex = try await waitForRecoveryIndex(in: recovery, matching: dirty)
        XCTAssertEqual(rescheduledIndex, restoredIndex)
        XCTAssertEqual(restored.part.package.manifest, dirty)
        XCTAssertTrue(restored.beginCloseFinalization())
        XCTAssertTrue(sibling.beginCloseFinalization())
        let committedRestored = try await restored.prepareRecoveryForQuit()
        let committedSibling = try await sibling.prepareRecoveryForQuit()
        let snapshots = try FileManager.default.contentsOfDirectory(at: rescheduledIndex.deletingLastPathComponent(),
                                                                     includingPropertiesForKeys: nil)
        let snapshot = try await NativePackage.open(XCTUnwrap(snapshots.first { $0.pathExtension == "maccad" }))
        XCTAssertEqual(snapshot.manifest, dirty)

        try await RecoveryStore.commitQuitDiscards(committedRestored + committedSibling, in: recovery)
        for index in [restoredIndex, siblingIndex, originalIndex] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        }
    }

    @MainActor
    func testRejectedCloseAndRevertPreserveLiveRecoveryAndItsOriginalClaim() async throws {
        let service = geometry
        let directory = try folder()
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        let native = directory.appendingPathComponent("Restored.maccad", isDirectory: true)
        let originalID = CADID()
        var original = PartPackage(manifest: PartManifest(occt: service.version))
        original.manifest.revision = 10
        original.manifest.displayLengthUnit = .inch
        var originalSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
        try await originalSession?.snapshot(original, source: nil, generation: nil, epoch: 1)
        originalSession = nil
        let offers = await RecoveryStore.offers(in: recovery)
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: recovery)
        let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
        let originalBytes = try Data(contentsOf: originalIndex)

        let document = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .milliseconds(50))
        await document.openCopy(original, claim: claim).value
        let recovered = document.part.package.manifest
        let liveIndex = try await waitForRecoveryIndex(in: recovery, matching: recovered)
        let liveBytes = try Data(contentsOf: liveIndex)
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: recovery.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path) }

        XCTAssertTrue(document.beginCloseFinalization())
        let discarded = await document.discardRecovery()
        XCTAssertFalse(discarded)
        document.abortCloseFinalization()
        XCTAssertTrue(document.dirty)
        XCTAssertEqual(try Data(contentsOf: liveIndex), liveBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)

        let saved = await document.savePart(to: native).value
        XCTAssertTrue(saved)
        XCTAssertFalse(document.dirty)
        XCTAssertTrue(document.recoveryStatus?.contains("Recovery cleanup failed") == true)
        let savedPackage = try await NativePackage.open(native)
        XCTAssertEqual(savedPackage.manifest, recovered)
        XCTAssertEqual(try Data(contentsOf: liveIndex), liveBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)

        document.setUnits(.cm)
        await waitForWorker(document)
        document.setUnits(.m)
        await waitForWorker(document)
        document.undo()
        let edited = document.part.package.manifest
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo)
        let editedIndex = try await waitForRecoveryIndex(in: recovery, matching: edited)
        XCTAssertEqual(editedIndex, liveIndex)
        let editedBytes = try Data(contentsOf: editedIndex)

        await document.openPart(native, replacing: true).value
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.part.package.manifest, edited)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo)
        XCTAssertEqual(try Data(contentsOf: liveIndex), editedBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        let stillClaimed = try await claim.load()
        XCTAssertEqual(stillClaimed.manifest, original.manifest)

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path)
        await document.openPart(native, replacing: true).value
        XCTAssertNil(document.error)
        XCTAssertFalse(document.dirty)
        XCTAssertFalse(document.canUndo)
        XCTAssertFalse(document.canRedo)
        XCTAssertGreaterThan(document.part.package.manifest.revision, edited.revision)
        XCTAssertEqual(document.unit, .inch)
        XCTAssertFalse(files.fileExists(atPath: liveIndex.path))
        XCTAssertFalse(files.fileExists(atPath: originalIndex.path))
    }

    @MainActor
    func testSaveRecoveryCleanupRetainsANewerSnapshotAndFencesOlderWrites() async throws {
        let root = try folder()
        let originalID = CADID()
        var original = PartPackage(manifest: PartManifest(occt: geometry.version))
        original.manifest.revision = 9
        var ended: RecoveryStore.Session? = RecoveryStore.Session(root: root, id: originalID)
        try await ended?.snapshot(original, source: nil, generation: nil, epoch: 1)
        ended = nil
        let offers = await RecoveryStore.offers(in: root)
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: root)
        let originalIndex = root.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")

        var latest = PartPackage(manifest: PartManifest(occt: geometry.version))
        latest.manifest.revision = 3
        latest.manifest.displayLengthUnit = .inch
        let live = RecoveryStore.Session(root: root)
        try await live.snapshot(latest, source: nil, generation: nil, epoch: 1)
        let newestIndex = try await waitForRecoveryIndex(in: root, matching: latest.manifest)
        let newestBytes = try Data(contentsOf: newestIndex)

        let remaining = try await live.clear(through: 2, epoch: 2, claim: claim)
        XCTAssertEqual(remaining?.revision, latest.manifest.revision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalIndex.path))
        XCTAssertEqual(try Data(contentsOf: newestIndex), newestBytes)

        var stale = latest
        stale.manifest.revision = 4
        try await live.snapshot(stale, source: nil, generation: nil, epoch: 1)
        XCTAssertEqual(try Data(contentsOf: newestIndex), newestBytes)
        stale.manifest.revision = 2
        try await live.snapshot(stale, source: nil, generation: nil, epoch: 2)
        XCTAssertEqual(try Data(contentsOf: newestIndex), newestBytes)
    }

    @MainActor
    func testSavedRecoveryRetriesForCleanOpenAndClosingWindows() async throws {
        let service = geometry
        let files = FileManager.default
        for close in [false, true] {
            let directory = try folder()
            let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
            let native = directory.appendingPathComponent("Saved.maccad", isDirectory: true)
            let originalID = CADID()
            var original = PartPackage(manifest: PartManifest(occt: service.version))
            original.manifest.revision = 7
            original.manifest.displayLengthUnit = .inch
            var session: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
            try await session?.snapshot(original, source: nil, generation: nil, epoch: 1)
            session = nil
            let offers = await RecoveryStore.offers(in: recovery)
            let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: recovery)
            let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
            let document = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .seconds(1))
            await document.openCopy(original, claim: claim).value
            let liveIndex = try await waitForRecoveryIndex(in: recovery, matching: document.part.package.manifest)
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: recovery.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path) }

            let saved = await document.savePart(to: native).value
            XCTAssertTrue(saved)
            XCTAssertFalse(document.dirty)
            XCTAssertTrue(document.hasPendingSaveRecovery)
            let manifest = native.appendingPathComponent("manifest.json")
            let savedBytes = try Data(contentsOf: manifest)
            XCTAssertTrue(files.fileExists(atPath: liveIndex.path))
            XCTAssertTrue(files.fileExists(atPath: originalIndex.path))
            if close {
                XCTAssertTrue(document.beginCloseFinalization())
                await document.finishPendingSaveRecovery()
                XCTAssertTrue(document.hasPendingSaveRecovery)
                XCTAssertFalse(document.dirty)
            }

            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path)
            if close {
                await document.finishPendingSaveRecovery()
            } else {
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(5))
                while document.hasPendingSaveRecovery, clock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            XCTAssertFalse(document.hasPendingSaveRecovery)
            XCTAssertNil(document.recoveryStatus)
            XCTAssertFalse(document.dirty)
            XCTAssertFalse(files.fileExists(atPath: liveIndex.path))
            XCTAssertFalse(files.fileExists(atPath: originalIndex.path))
            XCTAssertEqual(try Data(contentsOf: manifest), savedBytes)
        }
    }

    @MainActor
    func testSaveDestinationIsClaimedUntilItBindsOrTheSaveStops() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("Original.maccad")
        let destination = directory.appendingPathComponent("Replacement.maccad")
        let source = PartPackage(manifest: PartManifest(occt: geometry.version), geometry: [:])
        try await NativePackage.save(source, to: original)
        var previous = source
        previous.manifest.reidentify(CADID())
        previous.manifest.displayLengthUnit = .inch
        try await NativePackage.save(previous, to: destination)

        let localDirectory = directory.appendingPathComponent("Real Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: false)
        let alias = directory.appendingPathComponent("Folder Alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: localDirectory)
        let aliasDestination = localDirectory.appendingPathComponent("Canceled.maccad")

        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openPart(original).value
        let originalLocation = NativeDocumentLocation(original)
        let destinationLocation = NativeDocumentLocation(destination)
        XCTAssertTrue(document.ownsNativeLocation(originalLocation))
        XCTAssertFalse(document.ownsNativeLocation(destinationLocation))

        let replacing = document.savePart(to: destination, asCopy: true)
        // A Finder Open event after the Save panel returns must find this window,
        // even while the existing destination still has its previous generation.
        XCTAssertTrue(document.ownsNativeLocation(destinationLocation))
        XCTAssertTrue(document.ownsNativeLocation(originalLocation))
        XCTAssertEqual(document.url, original)
        let replaced = await replacing.value
        XCTAssertTrue(replaced, document.error ?? "")
        XCTAssertEqual(document.url, destination)
        XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(destination)))
        XCTAssertFalse(document.ownsNativeLocation(originalLocation))
        let installed = try await NativePackage.open(destination)
        XCTAssertNotEqual(installed.manifest.documentId, previous.manifest.documentId)
        XCTAssertEqual(document.part.package.manifest.documentId, installed.manifest.documentId)

        // File identity still recognizes a live opened package renamed on disk.
        let renamed = directory.appendingPathComponent("Renamed.maccad")
        try FileManager.default.moveItem(at: destination, to: renamed)
        XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(renamed)))

        let canceledURL = alias.appendingPathComponent("Canceled.maccad")
        let canceled = document.savePart(to: canceledURL, asCopy: true)
        XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(aliasDestination)))
        if try localDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == false {
            XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(localDirectory.appendingPathComponent("CANCELED.MACCAD"))))
        }
        canceled.cancel()
        let didSaveCanceled = await canceled.value
        XCTAssertFalse(didSaveCanceled)
        XCTAssertFalse(document.ownsNativeLocation(NativeDocumentLocation(aliasDestination)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: canceledURL.path))

        let invalid = directory.appendingPathComponent("Not a Package.maccad")
        let originalBytes = Data("Keep the existing destination".utf8)
        try originalBytes.write(to: invalid)
        let invalidLocation = NativeDocumentLocation(invalid)
        let failing = document.savePart(to: invalid, asCopy: true)
        XCTAssertTrue(document.ownsNativeLocation(invalidLocation))
        let didSaveInvalid = await failing.value
        XCTAssertFalse(didSaveInvalid)
        XCTAssertFalse(document.ownsNativeLocation(invalidLocation))
        XCTAssertEqual(try Data(contentsOf: invalid), originalBytes)
        XCTAssertEqual(document.url, destination)
        XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(renamed)))
    }

    @MainActor
    func testSaveCopyRejectsAnAliasOfTheBoundDocument() async throws {
        let directory = try folder()
        let real = directory.appendingPathComponent("Real", isDirectory: true)
        let alias = directory.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let original = real.appendingPathComponent("Base.maccad", isDirectory: true)
        let aliasOfOriginal = alias.appendingPathComponent("Base.maccad", isDirectory: true)
        let distinct = alias.appendingPathComponent("Separate.maccad", isDirectory: true)
        let service = geometry
        let initial = PartPackage(manifest: PartManifest(occt: service.version))
        let originalGeneration = try await NativePackage.save(initial, to: original)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(original).value

        document.setUnits(.cm)
        await waitForWorker(document)
        let aliasedCopy = await document.savePart(to: aliasOfOriginal, asCopy: true).value
        XCTAssertFalse(aliasedCopy)
        XCTAssertTrue(document.error?.contains("different location") == true)
        let differentCase = real.appendingPathComponent("base.maccad", isDirectory: true)
        if FileManager.default.fileExists(atPath: differentCase.path) {
            let caseAliasedCopy = await document.savePart(to: differentCase, asCopy: true).value
            XCTAssertFalse(caseAliasedCopy)
            XCTAssertTrue(document.error?.contains("different location") == true)
        }
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.url, original)
        XCTAssertEqual(document.part.package.manifest.documentId, initial.manifest.documentId)
        let preserved = try await NativePackage.load(original)
        XCTAssertEqual(preserved.generation, originalGeneration)
        XCTAssertEqual(preserved.package.manifest, initial.manifest)

        let savedNormally = await document.savePart(to: aliasOfOriginal).value
        XCTAssertTrue(savedNormally)
        XCTAssertFalse(document.dirty)
        let updated = try await NativePackage.load(original)
        XCTAssertEqual(updated.package.manifest.documentId, initial.manifest.documentId)
        XCTAssertEqual(updated.package.manifest.displayLengthUnit, .cm)

        document.setUnits(.inch)
        await waitForWorker(document)
        let copied = await document.savePart(to: distinct, asCopy: true).value
        XCTAssertTrue(copied)
        XCTAssertEqual(document.url, distinct)
        XCTAssertFalse(document.dirty)
        let atSource = try await NativePackage.load(original)
        let atCopy = try await NativePackage.load(distinct)
        XCTAssertEqual(atSource.generation, updated.generation)
        XCTAssertNotEqual(atCopy.package.manifest.documentId, initial.manifest.documentId)
        XCTAssertEqual(atCopy.package.manifest.displayLengthUnit, .inch)
    }

    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    @MainActor
    func testCoincidentSTEPOccurrencesRetainTheirOwnStylesThroughRoundTrip() async throws {
        let service = geometry
        let directory = try folder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        var contents = try String(contentsOf: fixture, encoding: .utf8)
        let commonPlacement = [
            ("#20 = CARTESIAN_POINT('',(20.,-7.,0.));", "#20 = CARTESIAN_POINT('',(-6.,4.,3.));"),
            ("#24 = CARTESIAN_POINT('',(52.,15.,-2.));", "#24 = CARTESIAN_POINT('',(-6.,4.,3.));"),
            ("#26 = DIRECTION('',(0.,1.,0.));", "#26 = DIRECTION('',(1.,0.,-0.));")
        ]
        for (original, replacement) in commonPlacement {
            contents.replaceSubrange(try XCTUnwrap(contents.range(of: original)), with: replacement)
        }
        let source = directory.appendingPathComponent("Coincident Colored Occurrences.step")
        try Data(contents.utf8).write(to: source)
        let expected: [(String, [Double])] = [
            ("Definition Red", [1, 0, 0, 1]), ("Override Blue", [0, 0, 1, 1]), ("Override Green", [0, 1, 0, 1])
        ]

        func checkBodies(in document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            XCTAssertEqual(document.part.bodies.count, expected.count)
            let records = document.part.package.manifest.bodies
            for (name, color) in expected {
                let record = try XCTUnwrap(records.first { $0.name == name })
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == record.id })
                let rgba = try XCTUnwrap(body.rgba)
                XCTAssertEqual(rgba.count, color.count)
                for (actual, reference) in zip(rgba, color) { XCTAssertEqual(actual, reference, accuracy: 0.002, name) }
                XCTAssertEqual(body.scene.properties.minimum, SIMD3(-6, 4, 3), name)
                XCTAssertEqual(body.scene.properties.maximum, SIMD3(4, 12, 5), name)
                XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6, name)
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
        try checkBodies(in: document)
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .importSTEP(_, let instances) = feature.parameters else { return XCTFail("Expected a STEP import feature.") }
        XCTAssertEqual(Set(instances.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(instances.map(\.instancePath)).count, 3)

        let destination = directory.appendingPathComponent("Exported Occurrences.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(destination).value
        try checkBodies(in: reopened)
    }

    @MainActor
    func testNestedSTEPOccurrenceStylesFollowTheirOwnAssemblyPath() async throws {
        let service = geometry
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let expectedColors = [[1.0, 0, 0, 1], [0.0, 0, 1, 1], [0.0, 1, 0, 1]]
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        XCTAssertTrue(document.importIssues.isEmpty)
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .importSTEP(_, let instances) = feature.parameters else { return XCTFail("Expected a STEP import feature.") }
        XCTAssertEqual(instances.map(\.rgba), expectedColors.map(Optional.some))
        XCTAssertEqual(Set(instances.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(instances.map(\.instancePath)).count, 3)
        XCTAssertTrue(instances.allSatisfy { $0.instancePath.count == 3 })
        XCTAssertEqual(Set(instances.compactMap { $0.instancePath.last }).count, 1)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), Array(repeating: "Stock Child", count: 3))

        let destination = directory.appendingPathComponent("Nested Styles Export.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(destination).value
        XCTAssertNil(reopened.error)
        XCTAssertTrue(reopened.importIssues.isEmpty)
        XCTAssertEqual(reopened.part.bodies.count, 3)
        XCTAssertEqual(Set(reopened.part.bodies.compactMap(\.rgba)), Set(expectedColors))
        XCTAssertEqual(reopened.part.package.manifest.bodies.map(\.name), Array(repeating: "Stock Child", count: 3))
        for body in reopened.part.bodies {
            XCTAssertEqual(body.scene.properties.minimum, SIMD3(13, -6, 4))
            XCTAssertEqual(body.scene.properties.maximum, SIMD3(23, 2, 6))
            XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
        }

        var contents = try String(contentsOf: source, encoding: .utf8)
        let localizedStyle = "#432 = OVER_RIDING_STYLED_ITEM('overriding color',(#433),#66,#448);"
        let blueStyle = try XCTUnwrap(contents.range(of: "#432 = OVER_RIDING_STYLED_ITEM('overriding color',(#433),#64,#424);"))
        contents.replaceSubrange(blueStyle, with: localizedStyle)
        let endOfData = try XCTUnwrap(contents.range(of: "ENDSEC;\nEND-ISO-10303-21;"))
        contents.insert(contentsOf: "#448 = STYLED_ITEM('original face color',(#425),#66);\n", at: endOfData.lowerBound)
        let faceStyle = directory.appendingPathComponent("Nested Face Style.step")
        try Data(contents.utf8).write(to: faceStyle)
        let localized = try await service.importSTEP(faceStyle)
        XCTAssertTrue(localized.skipped.isEmpty)
        XCTAssertEqual(localized.solids.map(\.rgba), [expectedColors[0], expectedColors[0], expectedColors[2]].map(Optional.some))
    }

    @MainActor
    func testUniformAssemblyOccurrenceColorsOverrideStockDefinitionAndSurviveReopening() async throws {
        let service = geometry
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/colored-assembly-occurrences.step")
        let expected = [
            (13.0, [1.0, 0, 0, 1]),
            (25.0, [0.0, 0, 1, 1]),
            (37.0, [0.0, 1, 0, 1]),
            (49.0, [1.0, 1, 0, 1])
        ]

        func check(_ document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            let bodies = document.part.bodies.sorted { $0.scene.properties.minimum.x < $1.scene.properties.minimum.x }
            XCTAssertEqual(bodies.count, expected.count)
            XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), Array(repeating: "Stock Child", count: 4))
            for (body, expectation) in zip(bodies, expected) {
                let (position, color) = expectation
                XCTAssertEqual(body.scene.properties.minimum, SIMD3(position, -6, 4))
                XCTAssertEqual(body.scene.properties.maximum, SIMD3(position + 10, 2, 6))
                XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
                let channels = try XCTUnwrap(body.rgba)
                XCTAssertEqual(channels.count, color.count)
                for (actual, wanted) in zip(channels, color) {
                    XCTAssertEqual(actual, wanted, accuracy: 0.002, "Occurrence at \(position) mm has the wrong color.")
                }
            }
        }

        let imported = SceneDocument(geometry: service, recoveryRoot: directory)
        await imported.openSTEP(source).value
        try check(imported)
        let package = directory.appendingPathComponent("Assembly Colors.maccad")
        let saved = await imported.savePart(to: package).value
        XCTAssertTrue(saved)

        let savedDocument = SceneDocument(geometry: service, recoveryRoot: directory)
        await savedDocument.openPart(package).value
        try check(savedDocument)
        let exchange = directory.appendingPathComponent("Assembly Colors Export.step")
        await savedDocument.exportSTEP(to: exchange)?.value
        XCTAssertEqual(savedDocument.exportedName, exchange.path)

        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(exchange).value
        try check(reopened)
    }

    @MainActor
    func testColoredEmbeddedSTEPOccurrencesRoundTrip() async throws {
        let service = geometry
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let expected: [(name: String, minimum: SIMD3<Double>, maximum: SIMD3<Double>, rgba: [Double])] = [
            ("Definition Red", SIMD3(-6, 4, 3), SIMD3(4, 12, 5), [1, 0, 0, 1]),
            ("Override Blue", SIMD3(20, -7, 0), SIMD3(30, 1, 2), [0, 0, 1, 1]),
            ("Override Green", SIMD3(44, 15, -2), SIMD3(52, 25, 0), [0, 1, 0, 1])
        ]

        func checkBodies(in document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            XCTAssertEqual(document.part.bodies.count, expected.count)
            let records = document.part.package.manifest.bodies
            XCTAssertEqual(Set(records.map(\.name)), Set(expected.map { $0.name }))
            for occurrence in expected {
                let record = try XCTUnwrap(records.first { $0.name == occurrence.name })
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == record.id })
                let properties = body.scene.properties
                XCTAssertEqual(properties.solidCount, 1, occurrence.name)
                XCTAssertEqual(properties.volume, 160, accuracy: 1e-6, occurrence.name)
                for axis in 0..<3 {
                    XCTAssertEqual(properties.minimum[axis], occurrence.minimum[axis], accuracy: 1e-6, occurrence.name)
                    XCTAssertEqual(properties.maximum[axis], occurrence.maximum[axis], accuracy: 1e-6, occurrence.name)
                }
                let color = try XCTUnwrap(body.rgba, occurrence.name)
                XCTAssertEqual(color.count, occurrence.rgba.count, occurrence.name)
                for (channel, reference) in zip(color, occurrence.rgba) {
                    XCTAssertEqual(channel, reference, accuracy: 0.002, occurrence.name)
                }
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
        try checkBodies(in: document)
        let imported = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .importSTEP(_, let occurrences) = imported.parameters else { return XCTFail("Expected an import feature.") }
        XCTAssertEqual(Set(occurrences.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(occurrences.map(\.instancePath)).count, expected.count)

        document.chooseExport(.step)
        let frozen = try XCTUnwrap(document.exportRequest?.scope.visible)
        document.exportRequest = nil
        XCTAssertEqual(frozen.count, expected.count)
        let destination = directory.appendingPathComponent("Colored Plates.step")
        let operation = try XCTUnwrap(document.exportGeometry(frozen, format: .step, to: destination))
        await operation.value
        XCTAssertNil(document.error)

        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(destination).value
        try checkBodies(in: reopened)
    }

    @MainActor
    func testMultibodySTEPSolidColorsSurviveNativeSaveAndSTEPReexport() async throws {
        let service = geometry
        let directory = try folder()
        let input = fixtures.appendingPathComponent("Exchange/colored-multibody.step")
        let red = [1.0, 0, 0, 1]
        let blue = [0.0, 0, 1, 1]
        let green = [0.0, 1, 0, 1]
        let expected: [(minimum: SIMD3<Double>, name: String, rgba: [Double]?)] = [
            (SIMD3(100, 0, 0), "Source Colors", red),
            (SIMD3(120, 0, 0), "Source Colors", blue),
            (SIMD3(140, 0, 0), "Source Colors", nil),
            (SIMD3(200, 10, 0), "Occurrence Green", green),
            (SIMD3(220, 10, 0), "Occurrence Green", green),
            (SIMD3(240, 10, 0), "Occurrence Green", green)
        ]

        func checkBodies(in document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            let bodies = document.part.bodies.sorted { $0.scene.properties.minimum.x < $1.scene.properties.minimum.x }
            XCTAssertEqual(bodies.count, expected.count)
            for (body, reference) in zip(bodies, expected) {
                let record = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.id == body.id })
                XCTAssertEqual(record.name, reference.name)
                let properties = body.scene.properties
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(properties.volume, 120, accuracy: 1e-6)
                let maximum = reference.minimum + SIMD3(4, 5, 6)
                for axis in 0..<3 {
                    XCTAssertEqual(properties.minimum[axis], reference.minimum[axis], accuracy: 1e-6)
                    XCTAssertEqual(properties.maximum[axis], maximum[axis], accuracy: 1e-6)
                }
                if let rgba = reference.rgba {
                    let actual = try XCTUnwrap(body.rgba)
                    XCTAssertEqual(actual.count, rgba.count)
                    for (channel, expectedChannel) in zip(actual, rgba) {
                        XCTAssertEqual(channel, expectedChannel, accuracy: 0.002)
                    }
                } else {
                    XCTAssertNil(body.rgba, "Different face styles do not define a body color.")
                }
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(input).value
        try checkBodies(in: document)
        let imported = document.part.package.manifest
        let feature = try XCTUnwrap(imported.features.first)
        guard case .importSTEP(_, let solids) = feature.parameters else { return XCTFail("Expected a STEP import feature.") }
        XCTAssertEqual(Set(solids.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(solids.map(\.instancePath)).count, 2)
        XCTAssertEqual(solids.filter { $0.rgba == nil }.count, 1)

        let native = directory.appendingPathComponent("Multibody.maccad", isDirectory: true)
        let saved = await document.savePart(to: native).value
        XCTAssertTrue(saved)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openPart(native).value
        XCTAssertEqual(reopened.part.package.manifest, imported)
        try checkBodies(in: reopened)

        let exported = directory.appendingPathComponent("Multibody.step")
        await reopened.exportSTEP(to: exported)?.value
        XCTAssertEqual(reopened.exportedName, exported.path)
        let roundTrip = SceneDocument(geometry: service, recoveryRoot: directory)
        await roundTrip.openSTEP(exported).value
        try checkBodies(in: roundTrip)
    }

    @MainActor
    func testSTEPExportPreservesCoincidentBodiesSharingOneNativePayload() async throws {
        let service = geometry
        let directory = try folder()
        let box = try await service.box(width: 10, depth: 8, height: 2)
        let placed = try await service.transform(box, by: .init(translation: SIMD3(13, -6, 4)))
        let bytes = try await service.encodeBRep(placed)
        let payloadID = CADID()
        let first = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: payloadID,
                                 instancePath: ["First"], rgba: [1, 0, 0, 1])
        let second = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: payloadID,
                                  instancePath: ["Second"], rgba: [0, 0, 1, 1])
        let outputs = [first, second].map { part in
            FeatureOutput(part.bodyId, .create, Provenance.imported(partKey: part.partKey,
                                                                    instancePath: part.instancePath, slot: part.bodySlot))
        }
        var manifest = PartManifest(occt: service.version)
        manifest.features = [Feature(.importSTEP("Coincident Parts.step", [first, second]), inputs: [], outputs: outputs)]
        manifest.bodies = [BodyRecord(id: first.bodyId, name: "Stock A"), BodyRecord(id: second.bodyId, name: "Stock B")]
        manifest.payloads = [PayloadRecord(path: first.payloadPath, bytes: bytes)]
        let native = directory.appendingPathComponent("Coincident Stock.maccad", isDirectory: true)
        try await NativePackage.save(PartPackage(manifest: manifest, geometry: [first.payloadPath: bytes]), to: native)

        let minimum = SIMD3(13.0, -6, 4)
        let maximum = SIMD3(23.0, 2, 6)
        func checkBodies(in document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            XCTAssertEqual(document.part.bodies.count, 2)
            let bodyRecords = document.part.package.manifest.bodies
            XCTAssertEqual(Set(bodyRecords.map(\.name)), ["Stock A", "Stock B"])
            for (name, rgba) in [("Stock A", [1.0, 0, 0, 1]), ("Stock B", [0.0, 0, 1, 1])] {
                let record = try XCTUnwrap(bodyRecords.first { $0.name == name })
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == record.id })
                let properties = body.scene.properties
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(properties.volume, 160, accuracy: 1e-6)
                for axis in 0..<3 {
                    XCTAssertEqual(properties.minimum[axis], minimum[axis], accuracy: 1e-6)
                    XCTAssertEqual(properties.maximum[axis], maximum[axis], accuracy: 1e-6)
                }
                let actual = try XCTUnwrap(body.rgba)
                XCTAssertEqual(actual.count, rgba.count)
                for (channel, reference) in zip(actual, rgba) { XCTAssertEqual(channel, reference, accuracy: 0.002) }
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(native).value
        try checkBodies(in: document)
        XCTAssertEqual(document.part.package.manifest.payloads.count, 1)
        XCTAssertEqual(Set(document.part.bodies.map(\.id)), [first.bodyId, second.bodyId])
        let bodies = document.part.bodies
        XCTAssertTrue(bodies.first?.scene.solid === bodies.last?.scene.solid)
        let destination = directory.appendingPathComponent("Coincident Stock.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        XCTAssertEqual(document.part.package.manifest, manifest)

        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(destination).value
        try checkBodies(in: reopened)
        XCTAssertEqual(Set(reopened.part.bodies.map(\.id)).count, 2)
    }

    @MainActor
    func testDeletingOneImportKeepsTheSharedPayloadUntilTheLastReferenceIsRemoved() async throws {
        let service = geometry
        let directory = try folder()
        let stock = try await service.box(width: 10, depth: 8, height: 2)
        let offcut = try await service.box(width: 3, depth: 2, height: 1)
        let shared = try await service.encodeBRep(stock)
        let unique = try await service.encodeBRep(offcut)
        let sharedID = CADID()
        let first = ImportedPart(bodyId: CADID(), partKey: "Stock", payload: sharedID, instancePath: ["First Stock"])
        let second = ImportedPart(bodyId: CADID(), partKey: "Stock", payload: sharedID, instancePath: ["Second Stock"])
        let third = ImportedPart(bodyId: CADID(), partKey: "Offcut", payload: CADID(), instancePath: ["Offcut"])
        func makeImport(_ name: String, parts: [ImportedPart], enabled: Bool = true) -> Feature {
            let outputs = parts.map { part in
                FeatureOutput(part.bodyId, .create, Provenance.imported(partKey: part.partKey,
                                                                        instancePath: part.instancePath, slot: part.bodySlot))
            }
            return Feature(.importSTEP("\(name).step", parts), inputs: [], name: name, enabled: enabled, outputs: outputs)
        }
        let deleted = makeImport("Stock and Offcut", parts: [first, third])
        let retained = makeImport("Reserve Stock", parts: [second], enabled: false)
        var manifest = PartManifest(occt: service.version)
        manifest.features = [deleted, retained]
        manifest.bodies = [BodyRecord(id: first.bodyId, name: "Stock A"), BodyRecord(id: second.bodyId, name: "Stock B"),
                           BodyRecord(id: third.bodyId, name: "Offcut")]
        let expected = PayloadRecord(path: first.payloadPath, bytes: shared)
        manifest.payloads = [expected, PayloadRecord(path: third.payloadPath, bytes: unique)]
        let native = directory.appendingPathComponent("Shared Imports.maccad", isDirectory: true)
        try await NativePackage.save(.init(manifest: manifest, geometry: [first.payloadPath: shared, third.payloadPath: unique]),
                                     to: native)

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(native).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[retained.id], .suppressed)
        XCTAssertEqual(Set(document.part.bodies.map(\.id)), [first.bodyId, third.bodyId])

        document.selectFeature(deleted.id)
        document.deleteSelected()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.features, [retained])
        XCTAssertEqual(document.part.package.manifest.payloads, [expected])
        XCTAssertEqual(document.part.package.geometry, [second.payloadPath: shared])
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, manifest.features)
        XCTAssertEqual(document.part.package.manifest.payloads, manifest.payloads)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features, [retained])
        XCTAssertEqual(document.part.package.geometry, [second.payloadPath: shared])

        let saved = await document.savePart(to: native).value
        XCTAssertTrue(saved)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openPart(native).value
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.part.states[retained.id], .suppressed)
        reopened.selectFeature(retained.id)
        reopened.toggleSuppressed()
        await waitForWorker(reopened)
        XCTAssertEqual(reopened.part.states[retained.id], .valid)
        let body = try XCTUnwrap(reopened.part.bodies.first)
        XCTAssertEqual(body.id, second.bodyId)
        XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)

        reopened.deleteSelected()
        await waitForWorker(reopened)
        XCTAssertNil(reopened.error)
        XCTAssertTrue(reopened.part.package.manifest.features.isEmpty)
        XCTAssertTrue(reopened.part.package.manifest.bodies.isEmpty)
        XCTAssertTrue(reopened.part.package.manifest.payloads.isEmpty)
        XCTAssertTrue(reopened.part.package.geometry.isEmpty)
    }

    @MainActor
    func testSTEPExportsLongUnicodeAndLiteralEscapeTextAsExactBodyNames() async throws {
        let service = geometry
        let directory = try folder()
        let names = [
            #"Panel \X2\00F6\X0\ O'Rourke"#,
            String(repeating: "⚙🛠", count: 64),
            #"Wall \N\ trim and \T\ tabs"#,
            "MacCad-Body-1"
        ]
        let stock = try await service.box(width: 10, depth: 8, height: 2)
        var bodies: [GeometryService.ExchangeBody] = []
        for (index, name) in names.enumerated() {
            let moved = try await service.transform(stock, by: .init(translation: SIMD3(Double(index) * 20, 0, 0)))
            bodies.append(.init(solid: moved, name: name))
        }
        let frozenBodies = bodies
        let destination = directory.appendingPathComponent("Body Names.step")
        try await STEPDestination.write(to: destination) { try await service.writeSTEP(frozenBodies, to: $0) }
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(destination).value
        XCTAssertNil(document.error)
        XCTAssertTrue(document.importIssues.isEmpty)
        let records = document.part.package.manifest.bodies
        XCTAssertEqual(Set(records.map(\.name)), Set(names))
        for (index, name) in names.enumerated() {
            let id = try XCTUnwrap(records.first(where: { $0.name == name })?.id)
            let body = try XCTUnwrap(document.part.bodies.first { $0.id == id })
            XCTAssertEqual(body.scene.properties.minimum.x, Double(index) * 20, accuracy: 1e-6)
            XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
        }

        let exported = try Data(contentsOf: destination)
        do {
            try await STEPDestination.write(to: destination) {
                try await service.writeSTEP([.init(solid: stock, name: "Left\0Right")], to: $0)
            }
            XCTFail("A null character would silently truncate a STEP body name.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .invalidInput)
        }
        XCTAssertEqual(try Data(contentsOf: destination), exported)
    }

    @MainActor
    func testSTEPNamesPreserveArrowPrefixesAndFallBackToTheDefinition() async throws {
        let service = geometry
        let directory = try folder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let template = try await service.importSTEP(fixture)
        let definition = try XCTUnwrap(template.solids.first?.partKey)
        let explicitLinkName = "=>[\(definition)]"
        var input = try String(contentsOf: fixture, encoding: .utf8)
        let substitutions = [
            ("PRODUCT('Shared Plate','Shared Plate'", "PRODUCT('=> Shared Plate','=> Shared Plate'"),
            ("('1','Definition Red','',#5,#35,$)", "('','','',#5,#35,$)"),
            ("('2','Override Blue','',#5,#35,$)", "('2','=> Override Blue','',#5,#35,$)"),
            ("('3','Override Green','',#5,#35,$)", "('3','\(explicitLinkName)','',#5,#35,$)")
        ]
        for (original, renamed) in substitutions {
            let range = try XCTUnwrap(input.range(of: original))
            input.replaceSubrange(range, with: renamed)
        }
        let source = directory.appendingPathComponent("Named Instances.step")
        try Data(input.utf8).write(to: source)
        let expected = ["=> Shared Plate": -6.0, "=> Override Blue": 20, explicitLinkName: 44]

        func checkNames(in document: SceneDocument) throws {
            XCTAssertNil(document.error)
            let records = document.part.package.manifest.bodies
            XCTAssertEqual(records.count, expected.count)
            for (name, minimumX) in expected {
                let record = try XCTUnwrap(records.first { $0.name == name })
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == record.id })
                XCTAssertEqual(body.scene.properties.minimum.x, minimumX, accuracy: 1e-6)
                XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
        try checkNames(in: document)
        let destination = directory.appendingPathComponent("Round Trip.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openSTEP(destination).value
        try checkNames(in: reopened)
    }

    @MainActor
    func testEmbeddedInstancesInchesAndPartialImport() async throws {
        let service = geometry
        let grid = try await service.importSTEP(fixtures.appendingPathComponent("Performance/plates-100-v1.step"))
        XCTAssertEqual(grid.solids.count, 100)
        XCTAssertTrue(grid.skipped.isEmpty)
        XCTAssertEqual(Set(grid.solids.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(grid.solids.map(\.instancePath)).count, 100)
        var faceCount = 0
        for (index, item) in grid.solids.enumerated() {
            let row = index / 10, col = index % 10
            XCTAssertEqual(item.name, "Plate-r\(row)-c\(col)")
            let solid = try await service.decodeBRep(item.payload)
            let scene = try await service.scene(for: solid)
            XCTAssertEqual(scene.properties.volume, 200, accuracy: 1e-6)
            XCTAssertEqual(scene.properties.minimum.x, Double(col * 15), accuracy: 1e-6)
            XCTAssertEqual(scene.properties.minimum.y, Double(row * 15), accuracy: 1e-6)
            for key in scene.mesh.faceReferences.values { _ = try await service.frame(of: key, on: solid) }
            faceCount += scene.mesh.faceReferences.count
        }
        XCTAssertEqual(faceCount, 600)

        let inches = try await service.importSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step"))
        let plate = try XCTUnwrap(inches.solids.first)
        XCTAssertEqual(plate.sourceUnit, "in")
        XCTAssertEqual(plate.scale, 25.4)
        let solid = try await service.decodeBRep(plate.payload)
        let properties = try await service.properties(of: solid)
        XCTAssertEqual(properties.maximum.x, 25.4, accuracy: 1e-6)

        let doc = SceneDocument(geometry: service, recoveryRoot: try folder())
        let partial = fixtures.appendingPathComponent("Exchange/solid-and-surface.step")
        let opening = doc.openSTEP(partial, asNewDocument: true)
        XCTAssertFalse(doc.canDuplicate)
        await opening.value
        XCTAssertEqual(doc.validImportCount, 1)
        XCTAssertEqual(doc.importIssues.count, 1)
        XCTAssertTrue(doc.importIssues.first?.contains("Open Surface") == true)
        XCTAssertFalse(doc.canDuplicate, "Open STEP has not published any committed part.")
        doc.resolveImport(accept: false)
        XCTAssertTrue(doc.part.bodies.isEmpty)
        XCTAssertFalse(doc.canDuplicate)
        await doc.openSTEP(partial, asNewDocument: true).value
        doc.resolveImport(accept: true)
        await waitForWorker(doc)
        XCTAssertEqual(doc.part.bodies.count, 1)
        XCTAssertEqual(doc.part.package.manifest.features.count, 1)
        XCTAssertTrue(doc.canDuplicate)
        await doc.openSTEP(partial).value
        XCTAssertTrue(doc.canDuplicate, "Import STEP keeps the previously committed part available.")
        doc.resolveImport(accept: false)
        doc.undo()
        XCTAssertTrue(doc.part.bodies.isEmpty)
        XCTAssertTrue(doc.canDuplicate, "Undo after a published import can produce an intentional empty part.")
    }

    @MainActor
    func testAP214ExternalComponentsAreReportedWithoutLoadingTheirFiles() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/partial-external.step")
        let missing = "missing-maccad-sibling.step"
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)

        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.validImportCount, 1)
        XCTAssertEqual(document.importIssues, [missing + " (external reference)"])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.resolveImport(accept: false)
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertFalse(document.dirty)

        let readable = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let existingTarget = directory.appendingPathComponent("Has Real External Target.step")
        let sourceText = try String(contentsOf: source, encoding: .utf8)
        let stepName = readable.path.replacingOccurrences(of: "'", with: "''")
        let existingText = sourceText.replacingOccurrences(of: missing, with: stepName)
        XCTAssertNotEqual(existingText, sourceText)
        try Data(existingText.utf8).write(to: existingTarget)

        await document.openSTEP(existingTarget).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.validImportCount, 1)
        XCTAssertEqual(document.importIssues, [readable.path + " (external reference)"])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.resolveImport(accept: true)
        await waitForWorker(document)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate"])
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 508, accuracy: 1e-6)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)

        var embeddedAttachment = existingText
        let stub = try XCTUnwrap(embeddedAttachment.range(of: "#901 = "))
        let attachment = try XCTUnwrap(embeddedAttachment.range(of: "#907 = "))
        embeddedAttachment.removeSubrange(stub.lowerBound..<attachment.lowerBound)
        embeddedAttachment = embeddedAttachment.replacingOccurrences(of: "APPLIED_DOCUMENT_REFERENCE(#908,'',(#903))",
                                                                     with: "APPLIED_DOCUMENT_REFERENCE(#908,'',(#5))")
        let embedded = directory.appendingPathComponent("Embedded Part With Attachment.step")
        try Data(embeddedAttachment.utf8).write(to: embedded)
        await document.openSTEP(embedded).value
        XCTAssertNil(document.error)
        XCTAssertTrue(document.importIssues.isEmpty)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate"])
    }

    @MainActor
    func testZeroSolidSTEPExplainsExternalReferencesAndPreservesTheOpenPart() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/external-only.step")
        let text = try String(contentsOf: source, encoding: .utf8)
        let missing = "missing-maccad-sibling.step"
        let withoutPlaceholder = text.replacingOccurrences(of: "#906 = SHAPE_DEFINITION_REPRESENTATION(#904,#905);",
                                                           with: "#906 = SHAPE_DEFINITION_REPRESENTATION(#904,$);")
        let longName = String(repeating: "零", count: 150) + ".step"
        let cases = [
            ("External placeholder", text, missing),
            ("External without placeholder", withoutPlaceholder, missing),
            ("Long external name", text.replacingOccurrences(of: missing, with: longName), "零")
        ]
        XCTAssertNotEqual(withoutPlaceholder, text)

        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let original = document.part.package.manifest
        let stock = try XCTUnwrap(document.part.bodies.first)
        for (name, contents, expected) in cases {
            let file = directory.appendingPathComponent(name + ".step")
            try Data(contents.utf8).write(to: file)
            await document.openSTEP(file).value
            let error = try XCTUnwrap(document.error, name)
            XCTAssertTrue(error.contains(expected), name)
            XCTAssertTrue(error.contains("external reference"), name)
            XCTAssertLessThanOrEqual(error.utf8.count, 255, name)
            XCTAssertFalse(error.contains("\u{FFFD}"), name)
            XCTAssertEqual(document.part.package.manifest, original, name)
            XCTAssertTrue(document.part.bodies.first?.scene.solid === stock.scene.solid, name)
            XCTAssertTrue(document.importIssues.isEmpty, name)
        }

        let malformed = directory.appendingPathComponent("Malformed.step")
        try Data("not a STEP document".utf8).write(to: malformed)
        await document.openSTEP(malformed).value
        XCTAssertEqual(document.error, "OCCT could not read the STEP file.")
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertTrue(document.canUndo)
    }

    @MainActor
    func testSTEPReportsExternalChildrenForEveryReusedAssemblyOccurrence() async throws {
        let directory = try folder()
        let nested = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let external = fixtures.appendingPathComponent("Exchange/partial-external.step")
        var assembly = try String(contentsOf: nested, encoding: .utf8)
        let schema = try XCTUnwrap(assembly.range(of: "FILE_SCHEMA("))
        let headerEnd = try XCTUnwrap(assembly.range(of: "ENDSEC;\nDATA;"))
        assembly.replaceSubrange(schema.lowerBound..<headerEnd.lowerBound,
                                 with: "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\n")
        assembly = assembly.replacingOccurrences(of: "'ap242_managed_model_based_3d_engineering',2013",
                                                   with: "'automotive_design',2000")
        let declarations = try String(contentsOf: external, encoding: .utf8)
        let first = try XCTUnwrap(declarations.range(of: "#901 = "))
        let last = try XCTUnwrap(declarations.range(of: "ENDSEC;\nEND-ISO-10303-21;"))
        let documentReference = declarations[first.lowerBound..<last.lowerBound]
            .replacingOccurrences(of: "#905 = SHAPE_REPRESENTATION('',(#11),#345);",
                                  with: "#905 = SHAPE_REPRESENTATION('',(#11),#45);")
        let end = try XCTUnwrap(assembly.range(of: "ENDSEC;\nEND-ISO-10303-21;"))
        assembly.insert(contentsOf: documentReference + """
        #913 = NEXT_ASSEMBLY_USAGE_OCCURRENCE('9','Carrier Mount','',#35,#903,$);
        #914 = CONTEXT_DEPENDENT_SHAPE_REPRESENTATION(#915,#917);
        #915 = ( REPRESENTATION_RELATIONSHIP('','',#905,#40)
        REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION(#916)
        SHAPE_REPRESENTATION_RELATIONSHIP() );
        #916 = ITEM_DEFINED_TRANSFORMATION('','',#11,#41);
        #917 = PRODUCT_DEFINITION_SHAPE('Placement','Placement of an item',#913);

        """, at: end.lowerBound)
        let source = directory.appendingPathComponent("Repeated External Mount.step")
        try Data(assembly.utf8).write(to: source)

        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        let expected = ["Carrier A", "Carrier B", "Carrier C"].map {
            "\($0) / Carrier Mount [missing-maccad-sibling.step] (external reference)"
        }
        for accept in [false, true] {
            await document.openSTEP(source).value
            XCTAssertNil(document.error)
            XCTAssertEqual(document.validImportCount, 3)
            XCTAssertEqual(document.importIssues, expected)
            XCTAssertTrue(document.part.bodies.isEmpty)
            document.resolveImport(accept: accept)
            if !accept { XCTAssertTrue(document.part.bodies.isEmpty) }
        }
        await waitForWorker(document)
        XCTAssertEqual(document.part.bodies.count, 3)
        XCTAssertEqual(document.part.package.manifest.features.count, 1)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
    }

    @MainActor
    func testSTEPUntransferredProductRequiresPartialImportConfirmation() async throws {
        let directory = try folder()
        let service = geometry
        let fixture = fixtures.appendingPathComponent("Exchange/solid-and-surface.step")
        let original = try String(contentsOf: fixture, encoding: .utf8)
        let unlinked = original.replacingOccurrences(of: "#351 = SHAPE_DEFINITION_REPRESENTATION(#352,#358);",
                                                     with: "#351 = SHAPE_DEFINITION_REPRESENTATION(#352,$);")
        XCTAssertNotEqual(unlinked, original)
        let input = directory.appendingPathComponent("Unlinked Product.step")
        try Data(unlinked.utf8).write(to: input)

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let previous = document.part.package.manifest
        let previousBody = try XCTUnwrap(document.part.bodies.first)
        for accept in [false, true] {
            await document.openSTEP(input).value
            XCTAssertNil(document.error)
            XCTAssertEqual(document.validImportCount, 1)
            XCTAssertEqual(document.importIssues, ["Open Surface (unresolved geometry)"])
            XCTAssertEqual(document.part.package.manifest, previous)
            document.resolveImport(accept: accept)
            if accept { break }
            XCTAssertEqual(document.part.package.manifest, previous)
            XCTAssertEqual(document.part.bodies.map(\.id), [previousBody.id])
        }

        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.features.count, previous.features.count + 1)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate", "Plate"])
        XCTAssertTrue(document.part.bodies.first?.scene.solid === previousBody.scene.solid)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, previous.features)
        XCTAssertEqual(document.part.bodies.map(\.id), [previousBody.id])
    }

    @MainActor
    func testMissingEmbeddedSTEPOccurrencesRequirePartialImportConfirmation() async throws {
        let directory = try folder()
        let original = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        var text = try String(contentsOf: original, encoding: .utf8)
        let end = try XCTUnwrap(text.range(of: "ENDSEC;\nEND-ISO-10303-21;"))
        text.insert(contentsOf: """
        #501 = PRODUCT('Absent Hardware','Absent Hardware','',(#38));
        #502 = PRODUCT_DEFINITION_FORMATION('','',#501);
        #503 = PRODUCT_DEFINITION('design','',#502,#39);
        #504 = PRODUCT_RELATED_PRODUCT_CATEGORY('part',$,(#501));
        #505 = NEXT_ASSEMBLY_USAGE_OCCURRENCE('5','Missing Screw','',#35,#503,$);

        """, at: end.lowerBound)
        let source = directory.appendingPathComponent("Missing Components.step")
        try Data(text.utf8).write(to: source)

        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let originalManifest = document.part.package.manifest
        let expected = ["Carrier A", "Carrier B", "Carrier C"].map { "\($0) / Missing Screw (unresolved geometry)" }
        for accept in [false, true] {
            await document.openSTEP(source).value
            XCTAssertNil(document.error)
            XCTAssertEqual(document.validImportCount, 3)
            XCTAssertEqual(document.importIssues, expected)
            XCTAssertEqual(document.part.package.manifest, originalManifest)
            document.resolveImport(accept: accept)
            if !accept {
                XCTAssertTrue(document.importIssues.isEmpty)
                XCTAssertEqual(document.part.package.manifest, originalManifest)
            }
        }

        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.features.count, originalManifest.features.count + 1)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name),
                       ["One inch plate", "Stock Child", "Stock Child", "Stock Child"])
        let restoredSolids = Array(document.part.bodies.dropFirst())
        XCTAssertEqual(restoredSolids.count, 3)
        for solid in restoredSolids { XCTAssertEqual(solid.scene.properties.volume, 160, accuracy: 1e-6) }
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, originalManifest.features)
        XCTAssertEqual(document.part.package.manifest.bodies, originalManifest.bodies)
    }

    @MainActor
    func testMixedSTEPSourceUnitsFollowEachDefinitionThroughSaveAndReopen() async throws {
        let service = geometry
        let directory = try folder()
        let destination = directory.appendingPathComponent("Mixed Units.maccad")
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        let expected: [String: (unit: String, scale: Double, width: Double, volume: Double)] = [
            "One inch plate": ("in", 25.4, 25.4, 508),
            "Definition Red": ("mm", 1, 10, 160),
            "Override Blue": ("mm", 1, 10, 160),
            "Override Green": ("mm", 1, 8, 160),
        ]

        func check(_ document: SceneDocument) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            XCTAssertEqual(document.unit, .mm)
            let manifest = document.part.package.manifest
            XCTAssertEqual(document.part.bodies.count, expected.count)
            XCTAssertEqual(Set(manifest.bodies.map(\.name)), Set(expected.keys))
            let feature = try XCTUnwrap(manifest.features.first)
            guard case .importSTEP(_, let imports) = feature.parameters else { return XCTFail("Expected one STEP import.") }
            XCTAssertEqual(imports.count, expected.count)
            for record in manifest.bodies {
                let reference = try XCTUnwrap(expected[record.name])
                let source = try XCTUnwrap(imports.first { $0.bodyId == record.id })
                let solid = try XCTUnwrap(document.part.bodies.first { $0.id == record.id })
                let properties = solid.scene.properties
                XCTAssertEqual(source.sourceUnit, reference.unit, record.name)
                XCTAssertEqual(source.millimetersPerSourceUnit, reference.scale, accuracy: 1e-10, record.name)
                XCTAssertEqual(properties.maximum.x - properties.minimum.x, reference.width, accuracy: 1e-6, record.name)
                XCTAssertEqual(properties.volume, reference.volume, accuracy: 1e-6, record.name)
            }
        }

        await document.openSTEP(fixtures.appendingPathComponent("Exchange/mixed-units.step")).value
        try check(document)
        let saved = await document.savePart(to: destination).value
        XCTAssertTrue(saved)
        let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
        await reopened.openPart(destination).value
        try check(reopened)
    }

    @MainActor
    func testSTEPAssemblyTranslationRequiresItsOwnLengthUnit() async throws {
        let service = geometry
        let directory = try folder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let text = try String(contentsOf: fixture, encoding: .utf8)
        let millimeter = "#28 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );"
        let centimeter = "#28 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.CENTI.,.METRE.) );"
        let mixed = text.replacingOccurrences(of: millimeter, with: centimeter)
        let missing = text.replacingOccurrences(of: "(#28,#29,#30)) REPRESENTATION_CONTEXT",
                                                 with: "(#29,#30)) REPRESENTATION_CONTEXT")
        XCTAssertNotEqual(mixed, text)
        XCTAssertNotEqual(missing, text)
        let mixedFile = directory.appendingPathComponent("Centimeter Placements.step")
        let missingFile = directory.appendingPathComponent("Missing Placement Unit.step")
        try Data(mixed.utf8).write(to: mixedFile)
        try Data(missing.utf8).write(to: missingFile)
        let expected = ["Definition Red": SIMD3(-60.0, 40, 30), "Override Blue": SIMD3(200.0, -70, 0),
                        "Override Green": SIMD3(512.0, 150, -20)]

        func check(_ document: SceneDocument, bounds: [String: SIMD3<Double>]) throws {
            XCTAssertNil(document.error)
            XCTAssertTrue(document.importIssues.isEmpty)
            XCTAssertEqual(document.part.bodies.count, bounds.count)
            let records = document.part.package.manifest.bodies
            for (name, minimum) in bounds {
                let id = try XCTUnwrap(records.first { $0.name == name }?.id, name)
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == id }, name)
                for axis in 0..<3 { XCTAssertEqual(body.scene.properties.minimum[axis], minimum[axis], accuracy: 1e-6, name) }
                XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6, name)
            }
            let feature = try XCTUnwrap(document.part.package.manifest.features.first)
            guard case .importSTEP(_, let parts) = feature.parameters else { return XCTFail("Expected a STEP import.") }
            XCTAssertTrue(parts.allSatisfy { $0.sourceUnit == "mm" && $0.millimetersPerSourceUnit == 1 })
        }

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(mixedFile).value
        try check(document, bounds: expected)
        let initial = document.part.package.manifest
        await document.openSTEP(missingFile).value
        XCTAssertTrue(document.error?.contains("source length unit for assembly placement Definition Red") == true)
        XCTAssertEqual(document.part.package.manifest, initial)
        XCTAssertTrue(document.importIssues.isEmpty)
        XCTAssertTrue(document.canUndo)

        let rotated = missing.replacingOccurrences(of: "(-6.,4.,3.)", with: "(0.,0.,0.)")
            .replacingOccurrences(of: "(20.,-7.,0.)", with: "(0.,0.,0.)")
            .replacingOccurrences(of: "(52.,15.,-2.)", with: "(0.,0.,0.)")
        let rotatedFile = directory.appendingPathComponent("Rotation Without Translation.step")
        try Data(rotated.utf8).write(to: rotatedFile)
        let rotationOnly = SceneDocument(geometry: service, recoveryRoot: directory)
        await rotationOnly.openSTEP(rotatedFile).value
        try check(rotationOnly, bounds: ["Definition Red": .zero, "Override Blue": .zero, "Override Green": SIMD3(-8, 0, 0)])
    }

    func testScaledSTEPMappedSolidRetainsEvaluatedBoundsAtTheModelingLimit() async throws {
        let service = geometry
        let directory = try folder()
        let source = try String(contentsOf: fixtures.appendingPathComponent("Exchange/colored-occurrences.step"),
                                encoding: .utf8)
        let sourceProduct = try XCTUnwrap(source.range(of: "#33 = SHAPE_DEFINITION_REPRESENTATION"))
        let plate = try XCTUnwrap(source.range(of: "#40 = ADVANCED_BREP_SHAPE_REPRESENTATION"))
        let originalOccurrences = try XCTUnwrap(source.range(of: "#376 = CONTEXT_DEPENDENT_SHAPE_REPRESENTATION"))
        // Reuse the same 10 × 8 × 2 mm plate through two geometric mappings.
        let root = source[..<sourceProduct.lowerBound].replacingOccurrences(of: "(#11,#15,#19,#23),#27",
                                                                           with: "(#11,#501,#502),#27")
        let sharedPlate = source[plate.lowerBound..<originalOccurrences.lowerBound]
        let mapping = """
            #501 = MAPPED_ITEM('Half Scale',#503,#504);
            #502 = MAPPED_ITEM('Full Scale',#503,#505);
            #503 = REPRESENTATION_MAP(#11,#40);
            #504 = CARTESIAN_TRANSFORMATION_OPERATOR_3D('','','',#14,$,#16,2.,#13);
            #505 = CARTESIAN_TRANSFORMATION_OPERATOR_3D('','','',#14,$,#20,1.,#13);
            ENDSEC;
            END-ISO-10303-21;
            """
        let legal = root.replacingOccurrences(of: "(-6.,4.,3.)", with: "(199990.,4.,3.)") + sharedPlate + mapping
        let legalFile = directory.appendingPathComponent("Scaled Boundary Plate.step")
        try Data(legal.utf8).write(to: legalFile)
        let imported = try await service.importSTEP(legalFile)
        XCTAssertTrue(imported.skipped.isEmpty)
        XCTAssertEqual(imported.solids.count, 2)
        XCTAssertEqual(Set(imported.solids.map(\.name)), ["Half Scale", "Full Scale"])
        XCTAssertTrue(imported.solids.allSatisfy { $0.sourceUnit == "mm" && $0.scale == 1 })

        var evaluated: [(solid: Solid, properties: SolidProperties)] = []
        for body in imported.solids {
            let solid = try await service.decodeBRep(body.payload, requiringSingleSolid: true)
            evaluated.append((solid, try await service.properties(of: solid)))
        }
        let scaled = try XCTUnwrap(evaluated.max { $0.properties.minimum.x < $1.properties.minimum.x })
        let full = try XCTUnwrap(evaluated.min { $0.properties.minimum.x < $1.properties.minimum.x })
        XCTAssertEqual(full.properties.volume, 160, accuracy: 1e-8)
        XCTAssertEqual(full.properties.minimum, SIMD3(20, -7, 0))
        XCTAssertEqual(full.properties.maximum, SIMD3(30, 1, 2))
        XCTAssertEqual(scaled.properties.volume, 20, accuracy: 1e-8)
        XCTAssertEqual(scaled.properties.minimum, SIMD3(99_995, 2, 1.5))
        XCTAssertEqual(scaled.properties.maximum, SIMD3(100_000, 6, 2.5))

        let exported = directory.appendingPathComponent("Evaluated Plate.step")
        try await service.writeSTEP([.init(solid: scaled.solid, name: "Half Scale")], to: exported)
        let readBack = try await service.importSTEP(exported)
        XCTAssertTrue(readBack.skipped.isEmpty)
        XCTAssertEqual(readBack.solids.count, 1)
        let body = try XCTUnwrap(readBack.solids.first)
        let restored = try await service.decodeBRep(body.payload, requiringSingleSolid: true)
        let properties = try await service.properties(of: restored)
        XCTAssertEqual(properties.minimum, scaled.properties.minimum)
        XCTAssertEqual(properties.maximum, scaled.properties.maximum)
        XCTAssertEqual(properties.volume, scaled.properties.volume, accuracy: 1e-8)

        let outsideFile = directory.appendingPathComponent("Scaled Outside Plate.step")
        let outside = legal.replacingOccurrences(of: "(199990.,4.,3.)", with: "(199992.,4.,3.)")
        try Data(outside.utf8).write(to: outsideFile)
        let partial = try await service.importSTEP(outsideFile)
        XCTAssertEqual(partial.solids.map(\.name), ["Full Scale"])
        XCTAssertEqual(partial.skipped, ["Half Scale (invalid solid)"])

        let unnamedFile = directory.appendingPathComponent("Unnamed Outside Plate.step")
        let unnamed = outside.replacingOccurrences(of: "'Half Scale'", with: "''")
        try Data(unnamed.utf8).write(to: unnamedFile)
        let unnamedPartial = try await service.importSTEP(unnamedFile)
        XCTAssertEqual(unnamedPartial.solids.map(\.name), ["Full Scale"])
        XCTAssertEqual(unnamedPartial.skipped, ["STEP item 1 (invalid solid)"])

        let coincidentFile = directory.appendingPathComponent("Coincident Mapped Plates.step")
        let coincident = legal.replacingOccurrences(of: "'Full Scale',#503,#505", with: #"'\X2\00C9\X0\chelle',#503,#504"#)
        try Data(coincident.utf8).write(to: coincidentFile)
        let colocated = try await service.importSTEP(coincidentFile)
        XCTAssertTrue(colocated.skipped.isEmpty)
        XCTAssertEqual(Set(colocated.solids.map(\.name)), ["Half Scale", "Échelle"])
        XCTAssertEqual(Set(colocated.solids.map(\.instancePath)).count, 2)
    }

    @MainActor
    func testRecognizedSTEPUnitsPreserveMillimeterGeometryAndSourceMetadata() async throws {
        let service = geometry
        let directory = try folder()
        let fixture = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let original = try String(contentsOf: fixture, encoding: .utf8)
        let inchUnit = "CONVERSION_BASED_UNIT('INCH',#348) LENGTH_UNIT() NAMED_UNIT(\n  #347)"
        let cases: [(unit: String, scale: Double, source: String)] = [
            ("dm", 100, original.replacingOccurrences(of: inchUnit,
                                                      with: "LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.DECI.,.METRE.)")),
            ("yd", 914.4, original.replacingOccurrences(of: "'INCH'", with: "'YARD'")
                .replacingOccurrences(of: "25.4,#349", with: "914.4,#349")),
            ("mil", 0.0254, original.replacingOccurrences(of: "'INCH'", with: "'MIL'")
                .replacingOccurrences(of: "25.4,#349", with: "0.0254,#349"))
        ]

        for item in cases {
            XCTAssertNotEqual(item.source, original, item.unit)
            let input = directory.appendingPathComponent(item.unit + ".step")
            try Data(item.source.utf8).write(to: input)
            let native = directory.appendingPathComponent(item.unit + ".maccad", isDirectory: true)
            let expectedVolume = 508 * pow(item.scale / 25.4, 3)

            func check(_ document: SceneDocument) throws {
                XCTAssertNil(document.error, item.unit)
                XCTAssertTrue(document.importIssues.isEmpty, item.unit)
                XCTAssertEqual(document.unit, .mm)
                XCTAssertEqual(document.part.bodies.count, 1, item.unit)
                let body = try XCTUnwrap(document.part.bodies.first, item.unit)
                let properties = body.scene.properties
                XCTAssertEqual(properties.maximum.x - properties.minimum.x, item.scale, accuracy: 1e-7, item.unit)
                XCTAssertEqual(properties.volume, expectedVolume, accuracy: max(1e-12, expectedVolume * 1e-8), item.unit)
                let feature = try XCTUnwrap(document.part.package.manifest.features.first, item.unit)
                guard case .importSTEP(_, let imports) = feature.parameters else { return XCTFail("Expected a STEP import.") }
                let imported = try XCTUnwrap(imports.first, item.unit)
                XCTAssertEqual(imported.sourceUnit, item.unit)
                XCTAssertEqual(imported.millimetersPerSourceUnit, item.scale)
            }

            let document = SceneDocument(geometry: service, recoveryRoot: directory)
            await document.openSTEP(input).value
            try check(document)
            let saved = await document.savePart(to: native).value
            XCTAssertTrue(saved, document.error ?? item.unit)
            let reopened = SceneDocument(geometry: service, recoveryRoot: directory)
            await reopened.openPart(native).value
            try check(reopened)
        }
    }

    @MainActor
    func testUnresolvedSTEPSourceUnitsPreserveTheLoadedModel() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let valid = try String(contentsOf: source, encoding: .utf8)
        let unitContext = "((#346,#350,#351))"
        let cases = [
            "Conflicting": valid.replacingOccurrences(of: unitContext, with: "((#346,#349,#350,#351))"),
            "Missing": valid.replacingOccurrences(of: unitContext, with: "((#350,#351))"),
            "Inconsistent": valid.replacingOccurrences(of: "25.4,#349", with: "30.,#349"),
            "Inconsistent Yard": valid.replacingOccurrences(of: "'INCH'", with: "'YARD'"),
        ]
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        let initial = document.part.package.manifest
        let originalBody = try XCTUnwrap(document.part.bodies.first)

        for (name, input) in cases {
            XCTAssertNotEqual(input, valid, name)
            let url = directory.appendingPathComponent(name + ".step")
            try Data(input.utf8).write(to: url)
            await document.openSTEP(url).value
            XCTAssertTrue(document.error?.contains("source length unit") == true, name)
            XCTAssertEqual(document.part.package.manifest, initial, name)
            XCTAssertEqual(document.part.bodies.map(\.id), [originalBody.id], name)
        }
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
    }

    @MainActor
    func testFixed25FeaturePlate() async throws {
        let path = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        if ProcessInfo.processInfo.environment["MACCAD_WRITE_FIXTURE"] == "1" {
            let package = try await generatePlateFixture()
            _ = try await NativePackage.save(package, to: path, expecting: .absent)
        }
        let package = try await NativePackage.open(path)
        let replay = try await PartEvaluator(geometry: geometry).evaluate(package)
        XCTAssertEqual(replay.package.manifest.features.count, 25)
        XCTAssertEqual(replay.states.values.filter { $0 == .valid }.count, 25)
        let plate = try XCTUnwrap(replay.bodies.first)
        XCTAssertEqual(plate.scene.properties.maximum.x, 100, accuracy: 1e-6)
        XCTAssertEqual(plate.scene.properties.maximum.y, 80, accuracy: 1e-6)
        XCTAssertEqual(plate.scene.properties.maximum.z, 10, accuracy: 1e-6)
        let volume = 80_000 - 110 * Double.pi * 4 - 100 * (1 - Double.pi / 4)
        XCTAssertEqual(plate.scene.properties.volume, volume, accuracy: 0.01)
    }

    @MainActor
    private func generatePlateFixture() async throws -> PartPackage {
        let part = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var sequence = 0
        func id() throws -> CADID {
            sequence += 1
            let token = String(format: "4a1248ae-4d49-48ee-af98-%012d", sequence)
            return try JSONDecoder().decode(CADID.self, from: Data("\"\(token)\"".utf8))
        }
        func sketch(_ entities: [SketchEntity], name: String) async throws -> CADID {
            let feature = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: entities))),
                                  inputs: [.datum(.xy)], name: name, id: try id())
            try await append(feature, to: part)
            return feature.id
        }
        let points: [Point2] = [.zero, Point2(100, 0), Point2(100, 80), Point2(0, 80)]
        let outline = try (0..<4).map { index in
            SketchEntity(.line(points[index], points[(index + 1) % 4]), id: try id())
        }
        let profile = try await sketch(outline, name: "Plate Sketch")
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(profile)], id: try id())
        try await append(extrusion, to: part)
        let centers = [(15, 15), (35, 15), (55, 15), (75, 15), (15, 35), (35, 35),
                       (55, 35), (75, 35), (15, 55), (35, 55), (55, 55)]
        for (index, center) in centers.enumerated() {
            let circle = SketchEntity(.circle(center: Point2(Double(center.0), Double(center.1)), radius: 2), id: try id())
            let profile = try await sketch([circle], name: "Hole \(index + 1) Sketch")
            let body = try XCTUnwrap(part.current.bodies.first?.version)
            let cut = Feature(.extrude(.init(distance: 10, mode: .cut)), inputs: [.profile(profile), .target(body)],
                              name: "Hole \(index + 1)", id: try id())
            try await append(cut, to: part)
        }
        let body = try XCTUnwrap(part.current.bodies.first)
        let mesh = body.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.allSatisfy { abs($0.y) < 1e-5 && abs($0.z - 10) < 1e-5 }
                && abs((points.first?.x ?? 0) - (points.last?.x ?? 0)) > 99
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        try await append(Feature(.fillet(1), inputs: [.target(body.version), .edge(body.version, key)], id: try id()), to: part)
        var package = part.current.package
        let documentId = try id(), bodyId = try id()
        let originalBody = body.id.description
        let encoded = try JSONEncoder().encode(package.manifest)
        let remapped = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: originalBody, with: bodyId.description)
        package.manifest = try JSONDecoder().decode(PartManifest.self, from: Data(remapped.utf8))
        package.manifest.reidentify(documentId)
        return package
    }

    @MainActor
    func testCloseMenuRequiresAnActiveDocument() {
        let application = Application()
        let close = NSMenuItem(title: "Close", action: #selector(Application.closeDocument), keyEquivalent: "w")
        close.target = application
        XCTAssertFalse(application.validateMenuItem(close))
        application.closeDocument()
    }

    @MainActor
    func testSaveWithActivePreviewAndFailedReload() async throws {
        let service = geometry
        let directory = try folder()
        let doc = SceneDocument(geometry: service, recoveryRoot: directory)
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let destination = directory.appendingPathComponent("Preview.maccad")
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination).value
        doc.setUnits(.inch)
        await waitForWorker(doc)
        XCTAssertTrue(doc.dirty)
        let committed = doc.part.package.manifest
        doc.selectBody(try XCTUnwrap(doc.part.bodies.first?.id))
        doc.beginCommand(.transform)
        doc.changeCommand { $0.translation = ["1", "0", "0"] }
        doc.previewCommand()
        await waitForWorker(doc)
        XCTAssertNotNil(doc.preview)
        XCTAssertEqual(try XCTUnwrap(doc.preview?.result.bodies.first).scene.properties.minimum.x, 25.4, accuracy: 1e-6)
        XCTAssertTrue(doc.canDuplicate)
        XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: true))
        let saving = doc.savePart(to: destination)
        XCTAssertTrue(doc.saving)
        XCTAssertTrue(doc.canDuplicate)
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        let saved = await saving.value
        XCTAssertTrue(saved)
        XCTAssertNotNil(doc.preview)
        XCTAssertFalse(doc.dirty)
        XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        let other = SceneDocument(geometry: service, recoveryRoot: directory)
        await other.openPart(destination).value
        XCTAssertEqual(other.part.package.manifest, committed)
        XCTAssertEqual(try XCTUnwrap(other.part.bodies.first).scene.properties.minimum.x, 0, accuracy: 1e-6)
        doc.cancelEditing()
        doc.setUnits(.m)
        await waitForWorker(doc)
        let dirty = doc.part.package.manifest
        try Data("invalid".utf8).write(to: destination.appendingPathComponent("manifest.json"))
        await doc.openPart(destination, replacing: true).value
        XCTAssertNotNil(doc.error)
        XCTAssertEqual(doc.part.package.manifest, dirty)
        XCTAssertTrue(doc.dirty)
        XCTAssertTrue(doc.canUndo)
        XCTAssertTrue(doc.canDuplicate)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination, replacing: true).value
        XCTAssertNil(doc.error)
        XCTAssertFalse(doc.dirty)
        XCTAssertFalse(doc.canUndo)
        XCTAssertGreaterThan(doc.part.package.manifest.revision, dirty.revision)
        XCTAssertEqual(doc.unit, .mm)
        XCTAssertTrue(doc.beginCloseFinalization())
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        doc.abortCloseFinalization()
        XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
    }

    @MainActor
    func testDuplicateWaitsForNativeContentsAndCopiesIndependentHistory() async throws {
        let directory = try folder()
        let original = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let entered = expectation(description: "Native Open is replaying the fixture")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let shouldHold = hold.withLock { armed in
                defer { armed = false }
                return armed
            }
            if shouldHold {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let source = SceneDocument(geometry: service, recoveryRoot: directory)
        XCTAssertTrue(source.canDuplicate, "A deliberate new untitled part is a valid document.")

        let missing = directory.appendingPathComponent("Missing.maccad")
        await source.openPart(missing).value
        XCTAssertNotNil(source.error)
        XCTAssertFalse(source.canDuplicate, "A failed initial open leaves no loaded contents to duplicate.")

        let canceled = source.openPart(original)
        source.cancelLoad()
        await canceled.value
        XCTAssertFalse(source.canDuplicate, "Canceling the initial open must not publish a blank duplicate source.")

        hold.withLock { $0 = true }
        let open = source.openPart(original)
        await fulfillment(of: [entered], timeout: 4)
        XCTAssertTrue(source.isWorking)
        XCTAssertTrue(source.part.bodies.isEmpty)
        XCTAssertFalse(source.canDuplicate)
        release.signal()
        await open.value
        XCTAssertNil(source.error)
        XCTAssertTrue(source.canDuplicate)
        XCTAssertEqual(source.part.bodies.count, 1)
        source.setUnits(.cm)
        await waitForWorker(source)
        XCTAssertTrue(source.canUndo)

        let copy = SceneDocument(geometry: service, recoveryRoot: directory)
        let preparing = copy.openCopy(source.part.package)
        XCTAssertFalse(copy.canDuplicate)
        await preparing.value
        XCTAssertTrue(copy.canDuplicate)
        XCTAssertEqual(copy.part.bodies.count, 1)
        XCTAssertNotEqual(copy.part.package.manifest.documentId, source.part.package.manifest.documentId)
        XCTAssertNil(copy.url)
        XCTAssertFalse(copy.canUndo)
        XCTAssertFalse(copy.canRedo)
        source.undo()
        XCTAssertEqual(source.unit, .mm)
        XCTAssertEqual(copy.unit, .cm)
    }

    @MainActor
    func testSaveConflictAndReloadRefusalAfterExternalImportedPayloadChange() async throws {
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        let destination = directory.appendingPathComponent("Imported.maccad")
        let copy = directory.appendingPathComponent("Recovered Import.maccad")
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let saved = await document.savePart(to: destination).value
        XCTAssertTrue(saved)
        let generation = try XCTUnwrap(document.fileGeneration)
        let manifestURL = destination.appendingPathComponent("manifest.json")
        let savedManifest = try Data(contentsOf: manifestURL)
        let savedUnit = document.unit
        let payload = try XCTUnwrap(document.part.package.manifest.payloads.first)
        let original = try XCTUnwrap(document.part.package.geometry[payload.path])

        document.setUnits(.cm)
        await waitForWorker(document)
        XCTAssertTrue(document.dirty)
        let editedModel = document.part.package.manifest
        let editedBody = try XCTUnwrap(document.part.bodies.first)
        let recovery = directory.appendingPathComponent("Other Recovery", isDirectory: true)
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: recovery)
        try await session?.snapshot(document.part.package, source: destination, generation: generation, epoch: 1)
        session = nil
        let intactOffers = await RecoveryStore.offers(in: recovery)
        XCTAssertEqual(intactOffers.count, 1)
        XCTAssertEqual(intactOffers.first?.divergent, false)

        var corrupted = original
        let firstByte = try XCTUnwrap(corrupted.first)
        corrupted[corrupted.startIndex] = firstByte ^ 0xff
        XCTAssertEqual(corrupted.count, payload.lengthBytes)
        let payloadURL = destination.appendingPathComponent(payload.path)
        try corrupted.write(to: payloadURL)

        let observed = try await NativePackage.observedGeneration(at: destination)
        XCTAssertEqual(observed, generation)
        let divergentOffers = await RecoveryStore.offers(in: recovery)
        XCTAssertEqual(divergentOffers.map(\.id), intactOffers.map(\.id))
        XCTAssertEqual(divergentOffers.first?.divergent, true)
        let savedOverChange = await document.savePart(to: destination).value
        XCTAssertFalse(savedOverChange)
        XCTAssertTrue(document.saveConflict)
        XCTAssertNil(document.saveLocationFailure)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.part.package.manifest, editedModel)
        XCTAssertEqual(try Data(contentsOf: manifestURL), savedManifest)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted)

        await document.openPart(destination, replacing: true).value
        XCTAssertTrue(document.error?.contains("digest") == true)
        XCTAssertEqual(document.url, destination)
        XCTAssertEqual(document.part.package.manifest, editedModel)
        XCTAssertEqual(document.part.package.geometry[payload.path], original)
        XCTAssertEqual(document.part.bodies.first?.version, editedBody.version)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.unit, savedUnit)
        XCTAssertEqual(document.part.bodies.first?.version, editedBody.version)
        document.redo()
        XCTAssertEqual(document.unit, .cm)

        let savedCopy = await document.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(savedCopy)
        XCTAssertFalse(document.dirty)
        XCTAssertEqual(document.url, copy)
        let reopened = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await reopened.openPart(copy).value
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.unit, .cm)
        XCTAssertNotEqual(reopened.part.package.manifest.documentId, editedModel.documentId)
        XCTAssertEqual(reopened.part.bodies.first?.version, editedBody.version)
        XCTAssertEqual(reopened.part.package.geometry[payload.path], original)
        XCTAssertEqual(try Data(contentsOf: manifestURL), savedManifest)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted)
    }

    @MainActor
    func testSaveRejectsExternalPayloadEditAfterDestinationValidation() async throws {
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let package = document.part.package
        let payload = try XCTUnwrap(package.manifest.payloads.first)
        let destination = directory.appendingPathComponent("Imported.maccad")
        let observed = try await NativePackage.save(package, to: destination, expecting: .absent)
        let manifestURL = destination.appendingPathComponent("manifest.json")
        let originalManifest = try Data(contentsOf: manifestURL)
        let payloadURL = destination.appendingPathComponent(payload.path)
        var modifiedBytes = try Data(contentsOf: payloadURL)
        modifiedBytes[modifiedBytes.startIndex] ^= 0xff
        let externalBytes = modifiedBytes
        var capture = package
        capture.manifest.revision += 1

        do {
            _ = try await NativePackage.save(capture, to: destination, expecting: .matching(observed)) { stage in
                guard stage == .beforeReplacement else { return }
                let file = try FileHandle(forWritingTo: payloadURL)
                defer { try? file.close() }
                try file.write(contentsOf: externalBytes)
            }
            XCTFail("A late payload edit must prevent replacement even when the manifest has not changed.")
        } catch is NativePackage.Conflict {
            XCTAssertEqual(try Data(contentsOf: payloadURL), externalBytes)
            XCTAssertEqual(try Data(contentsOf: manifestURL), originalManifest)
        }
    }

    @MainActor
    func testSavePreservesUnfamiliarFilesAddedAfterDestinationValidation() async throws {
        let directory = try folder()
        let original = PartPackage(manifest: PartManifest(occt: geometry.version))
        var capture = original
        capture.manifest.revision += 1
        let noteBytes = Data("Preserve this external file.".utf8)

        for location in ["root", "geometry", "cache"] {
            let destination = directory.appendingPathComponent("\(location).maccad", isDirectory: true)
            let observed = try await NativePackage.save(original, to: destination, expecting: .absent)
            let parent = location == "root" ? destination : destination.appendingPathComponent(location, isDirectory: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let note = parent.appendingPathComponent("Notes.txt")

            do {
                _ = try await NativePackage.save(capture, to: destination, expecting: .matching(observed)) { stage in
                    if stage == .beforeReplacement { try noteBytes.write(to: note, options: .withoutOverwriting) }
                }
                XCTFail("An unfamiliar file in \(location) must prevent replacement.")
            } catch is NativePackage.Conflict {
                XCTAssertEqual(try Data(contentsOf: note), noteBytes)
                let reopened = try await NativePackage.load(destination)
                XCTAssertEqual(reopened.generation, observed)
                XCTAssertEqual(reopened.package.manifest, original.manifest)
            }
        }
    }

    func testSaveRejectsChangesToTheValidatedStagedManifestOrPayload() async throws {
        let directory = try folder()
        let stock = try await geometry.box(width: 8, depth: 6, height: 4)
        let bytes = try await geometry.encodeBRep(stock)
        let body = CADID()
        let imported = ImportedPart(bodyId: body, partKey: "stock", payload: CADID())
        let output = FeatureOutput(body, .create, Provenance.imported(partKey: "stock", instancePath: [], slot: 0))
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [Feature(.importSTEP("Stock.step", [imported]), inputs: [], outputs: [output])]
        manifest.bodies = [BodyRecord(id: body, name: "Stock")]
        manifest.payloads = [PayloadRecord(path: imported.payloadPath, bytes: bytes)]
        let original = PartPackage(manifest: manifest, geometry: [imported.payloadPath: bytes])
        manifest.revision = 1
        let captured = PartPackage(manifest: manifest, geometry: original.geometry)

        let scenarios: [(name: String, path: String, timing: NativePackage.WriteStage)] = [
            ("Manifest", "manifest.json", .staged),
            ("Geometry", imported.payloadPath, .beforeReplacement)
        ]
        for (name, path, timing) in scenarios {
            let destination = directory.appendingPathComponent("\(name).maccad")
            let observed = try await NativePackage.save(original, to: destination, expecting: .absent)
            do {
                _ = try await NativePackage.save(captured, to: destination, expecting: .matching(observed)) { stage in
                    guard stage == timing else { return }
                    let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    let staging = try XCTUnwrap(entries.first { $0.lastPathComponent.hasPrefix(".maccad-") })
                    let fileURL = staging.appendingPathComponent("package").appendingPathComponent(path)
                    let stagedBytes = try Data(contentsOf: fileURL)
                    var modified = stagedBytes
                    if path == "manifest.json" {
                        let field = try XCTUnwrap(modified.range(of: Data("\"revision\":1".utf8)))
                        modified.replaceSubrange(field, with: "\"revision\":9".utf8)
                    } else {
                        modified[modified.startIndex] ^= 0xff
                    }
                    XCTAssertNotEqual(modified, stagedBytes)
                    XCTAssertEqual(modified.count, stagedBytes.count)
                    let file = try FileHandle(forWritingTo: fileURL)
                    defer { try? file.close() }
                    try file.write(contentsOf: modified)
                }
                XCTFail("A changed stage must not replace the original package.")
            } catch is NativePackage.StagedPackageChanged {}
            let preserved = try await NativePackage.load(destination)
            XCTAssertEqual(preserved.generation, observed)
            XCTAssertEqual(preserved.package.manifest, original.manifest)
            XCTAssertEqual(preserved.package.geometry, original.geometry)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       ["Manifest.maccad", "Geometry.maccad"])
    }

    @MainActor
    func testReloadRejectsUndecodableRequiredGeometryEvenWhenImportIsSuppressed() async throws {
        let directory = try folder()
        let destination = directory.appendingPathComponent("Imported.maccad")
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let saved = await document.savePart(to: destination).value
        XCTAssertTrue(saved)
        let original = try await NativePackage.open(destination)
        let payload = try XCTUnwrap(original.manifest.payloads.first)
        let invalidBytes = Data("Invalid B-rep\n".utf8)
        var invalid = original
        invalid.manifest.payloads = [PayloadRecord(path: payload.path, bytes: invalidBytes)]
        invalid.geometry[payload.path] = invalidBytes

        document.setUnits(.cm)
        await waitForWorker(document)
        let editedModel = document.part.package.manifest
        let originalBody = try XCTUnwrap(document.part.bodies.first?.version)
        XCTAssertTrue(document.dirty)

        for enabled in [true, false] {
            invalid.manifest.features[0].enabled = enabled
            try await NativePackage.save(invalid, to: destination)
            let packageOnDisk = try await NativePackage.open(destination)
            XCTAssertEqual(packageOnDisk.geometry[payload.path], invalidBytes)

            await document.openPart(destination, replacing: true).value
            XCTAssertTrue(document.error?.contains(payload.path) == true)
            XCTAssertEqual(document.url, destination)
            XCTAssertEqual(document.part.package.manifest, editedModel)
            XCTAssertEqual(document.part.bodies.first?.version, originalBody)
            XCTAssertTrue(document.dirty)
            XCTAssertTrue(document.canUndo)
        }

        document.undo()
        XCTAssertEqual(document.unit, original.manifest.displayLengthUnit)
        XCTAssertEqual(document.part.bodies.first?.version, originalBody)
        document.redo()
        XCTAssertEqual(document.unit, .cm)
    }

    @MainActor
    func testNativeOpenAndReloadRejectMultibodyImportedPayloads() async throws {
        let directory = try folder()
        let service = geometry
        let source = directory.appendingPathComponent("Two Solids.step")
        let left = try await service.box(width: 4, depth: 5, height: 6)
        let right = try await service.transform(left, by: .init(translation: SIMD3(20, 0, 0)))
        try await service.writeSTEP([.init(solid: left, name: "Left"), .init(solid: right, name: "Right")], to: source)
        let aggregate = try await service.readSTEP(source)
        let aggregateBytes = try await service.encodeBRep(aggregate)
        let genericReplay = try await service.decodeBRep(aggregateBytes)
        let aggregateScene = try await service.scene(for: genericReplay)
        XCTAssertEqual(aggregateScene.properties.solidCount, 2)
        XCTAssertEqual(aggregateScene.properties.volume, 240, accuracy: 1e-6)

        let destination = directory.appendingPathComponent("Imported.maccad", isDirectory: true)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let saved = await document.savePart(to: destination).value
        XCTAssertTrue(saved)
        let original = try await NativePackage.open(destination)
        let payload = try XCTUnwrap(original.manifest.payloads.first)
        let originalBody = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(originalBody.scene.properties.solidCount, 1)
        var invalid = original
        invalid.manifest.payloads = [PayloadRecord(path: payload.path, bytes: aggregateBytes)]
        invalid.geometry[payload.path] = aggregateBytes

        document.setUnits(.cm)
        await waitForWorker(document)
        document.setUnits(.m)
        await waitForWorker(document)
        document.undo()
        let edited = document.part.package.manifest
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo)

        for enabled in [true, false] {
            invalid.manifest.features[0].enabled = enabled
            try await NativePackage.save(invalid, to: destination)
            let onDisk = try await NativePackage.open(destination)
            XCTAssertEqual(onDisk.geometry[payload.path], aggregateBytes)

            let newWindow = SceneDocument(geometry: service, recoveryRoot: directory)
            let empty = newWindow.part.package.manifest
            await newWindow.openPart(destination).value
            XCTAssertTrue(newWindow.error?.contains("exactly one solid") == true)
            XCTAssertEqual(newWindow.part.package.manifest, empty)
            XCTAssertNil(newWindow.url)

            await document.openPart(destination, replacing: true).value
            XCTAssertTrue(document.error?.contains("exactly one solid") == true)
            XCTAssertEqual(document.url, destination)
            XCTAssertEqual(document.part.package.manifest, edited)
            XCTAssertTrue(document.part.bodies.first?.scene.solid === originalBody.scene.solid)
            XCTAssertEqual(document.part.package.geometry[payload.path], original.geometry[payload.path])
            XCTAssertTrue(document.dirty)
            XCTAssertTrue(document.canUndo)
            XCTAssertTrue(document.canRedo)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(payload.path)), aggregateBytes)
        }

        document.redo()
        XCTAssertEqual(document.unit, .m)
        document.undo()
        XCTAssertEqual(document.unit, .cm)
        document.undo()
        XCTAssertEqual(document.unit, original.manifest.displayLengthUnit)
    }

    func testLegacyWrappedImportedSolidKeepsOriginalPayloadReferenceKeys() async throws {
        let service = geometry
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent("Exchange/legacy-wrapped-solid.brep"))
        let legacy = try await service.decodeBRep(bytes)
        let imported = try await service.decodeBRep(bytes, requiringSingleSolid: true)
        let legacyScene = try await service.scene(for: legacy)
        let scene = try await service.scene(for: imported)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()

        func keys(_ type: String, count: Int) -> Set<String> {
            Set((0..<count).map { ordinal in
                let source = "[\"import\",\"\(digest)\",\"\(type)\",\(ordinal)]"
                let hash = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
                return "shape/\(hash)"
            })
        }

        XCTAssertEqual(scene.properties.solidCount, 1)
        XCTAssertEqual(scene.properties.volume, 120, accuracy: 1e-6)
        let minimum = SIMD3(20.0, 43, 7)
        let maximum = SIMD3(25.0, 47, 13)
        for axis in 0..<3 {
            XCTAssertEqual(scene.properties.minimum[axis], minimum[axis], accuracy: 1e-6)
            XCTAssertEqual(scene.properties.maximum[axis], maximum[axis], accuracy: 1e-6)
        }
        XCTAssertEqual(scene.mesh.faceReferences, legacyScene.mesh.faceReferences)
        XCTAssertEqual(scene.mesh.edgeReferences, legacyScene.mesh.edgeReferences)
        XCTAssertEqual(scene.mesh.vertexReferences, legacyScene.mesh.vertexReferences)
        XCTAssertEqual(Set(scene.mesh.faceReferences.values), keys("face", count: 6))
        XCTAssertEqual(Set(scene.mesh.edgeReferences.values), keys("edge", count: 12))
        XCTAssertEqual(Set(scene.mesh.vertexReferences.values), keys("vertex", count: 8))
    }

    @MainActor
    func testFitSelectionFollowsCommandEdgesAndRetargetedPreview() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        for (first, last) in [(Point2.zero, Point2(60, 40)), (Point2(100, 20), Point2(120, 30))] {
            let sketch = Feature(.sketch(.init(frame: frame, draft: try rectangle(first, last))), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)]), to: history)
        }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let bodies = document.visibleGeometry
        let stock = try XCTUnwrap(bodies.first)
        let second = try XCTUnwrap(bodies.last)
        let committed = document.part.package.manifest
        let mesh = stock.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.contains(SIMD3(0, 0, 10)) && points.contains(SIMD3(60, 0, 10))
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])

        document.beginCommand(.chamfer)
        document.selectCommandEdge(key, toggling: false)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.viewportSubshapePicks.map(\.key), [key])
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(30, 0, 10)), 0, accuracy: 1e-9)
        document.cancelEditing()

        document.selectBody(stock.id)
        document.beginCommand(.transform)
        document.setCommandBody(second.version, for: .target)
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(110, 25, 5)), 0, accuracy: 1e-9)
        document.changeCommand { $0.translation[0] = "1000" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the move to preview.")
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(1110, 25, 5)), 0, accuracy: 1e-9)

        let viewport = try DrawableViewport(document: document)
        let section = ViewportSection(axis: .x, offset: 500, keepPositive: false)
        viewport.update(increasedContrast: false, light: false, section: section)
        XCTAssertFalse(document.canFitSelection, "The selected result lies on the clipped side.")
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(1110, 25, 5)), 0, accuracy: 1e-9)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: section)
        XCTAssertTrue(document.canFitSelection, "The shaded pane still shows the result.")

        document.showCommandInputs()
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(110, 25, 5)), 0, accuracy: 1e-9)
        XCTAssertEqual(document.command?.target, second.version)
        XCTAssertEqual(document.command?.translation[0], "1000")
        document.cancelEditing()
        XCTAssertEqual(document.selectedBody, stock.id)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor
    func testPreviewOfConsumedToolReportsAndFramesItsAffectedBody() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        func addBody(_ a: Point2, _ b: Point2, height: Double) async throws -> EvaluatedBody {
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(a, b))),
                                  inputs: [.datum(.xy)])
            let sweep = Feature(.extrude(.init(distance: height)), inputs: [.profile(profile.id)])
            try await append(profile, to: history)
            try await append(sweep, to: history)
            return try XCTUnwrap(history.current.bodies.first { $0.version.featureId == sweep.id })
        }
        let stock = try await addBody(.zero, Point2(60, 40), height: 10)
        let tool = try await addBody(Point2(15, 10), Point2(45, 30), height: 7)
        let move = Feature(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(tool.version)])
        try await append(move, to: history)
        let moved = BodyVersion(tool.id, move.id)
        let pocket = Feature(.boolean(.cut), inputs: [.target(stock.version), .tool(moved)])
        try await append(pocket, to: history)
        let unrelated = try await addBody(Point2(1000, 0), Point2(1010, 10), height: 5)
        let result = BodyVersion(stock.id, pocket.id)

        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let original = document.part.package.manifest
        func previewMove() async {
            document.selectFeature(move.id)
            document.editSelected()
            document.changeCommand { $0.translation[2] = "5" }
            document.previewCommand()
            await waitForWorker(document)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the tool move to preview.")
        }

        await previewMove()
        XCTAssertEqual(document.previewBodies.map(\.version), [moved])
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 4200, accuracy: 1e-6)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [result, unrelated.version])
        XCTAssertEqual(document.previewViewportBodies.map(\.version), [result])
        XCTAssertEqual(try XCTUnwrap(document.previewViewportBodies.first).scene.properties.volume, 21_000, accuracy: 1e-6)
        XCTAssertEqual(document.removedBodyCount, 0)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        XCTAssertEqual(simd_distance(document.camera.center, SIMD3(30, 20, 5)), 0, accuracy: 1e-9)
        XCTAssertEqual(document.part.package.manifest, original)

        document.applyPreview()
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 21_000, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 20_400, accuracy: 1e-6)

        document.toggleBodyVisibility(stock.id)
        await waitForWorker(document)
        await previewMove()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [unrelated.version])
        XCTAssertTrue(document.previewViewportBodies.isEmpty)
        XCTAssertFalse(document.canFitSelection)
        document.cancelEditing()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [unrelated.version])
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 20_400, accuracy: 1e-6)
    }

    @MainActor
    func testDownstreamReviewFitsTheAffectedGeometryAndRestoresFramingOnCancel() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        let sweep = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)])
        try await append(profile, to: history)
        try await append(sweep, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let pocketDraft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 20), radius: 5))])
        let pocket = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: pocketDraft)), inputs: [.datum(.xy)])
        let cut = Feature(.extrude(.init(distance: 2, mode: .cut)), inputs: [.profile(pocket.id), .target(stock.version)])
        try await append(pocket, to: history)
        try await append(cut, to: history)
        let remote = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(Point2(200, 0), Point2(230, 20)))),
                             inputs: [.datum(.xy)])
        let remoteSweep = Feature(.extrude(.init(distance: 5)), inputs: [.profile(remote.id)])
        try await append(remote, to: history)
        try await append(remoteSweep, to: history)

        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        document.orient(.top, animated: false)
        document.setProjection(.perspective, animated: false)
        let framing = document.camera.matrix(aspect: 1)
        let committed = document.part.package.manifest

        document.selectFeature(sweep.id)
        document.editSelected()
        document.changeCommand { $0.direction = .reverse }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a reversed extrusion preview.")
        document.applyPreview()
        let proposed = try XCTUnwrap(document.confirmation?.result.package.manifest)
        XCTAssertEqual(document.reviewFitView(for: cut.id), .proposed)
        document.fitReviewGeometry(for: cut.id)
        XCTAssertEqual(document.reviewView, .proposed)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, -4))
        XCTAssertEqual(document.camera.projection, .perspective)
        XCTAssertEqual(document.selectedFeature, sweep.id)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertEqual(document.confirmation?.result.package.manifest, proposed)

        let above = ViewportSection(axis: .z, offset: 2, keepPositive: true)
        XCTAssertEqual(document.reviewFitView(for: cut.id, section: above), .current)
        document.fitReviewGeometry(for: cut.id, section: above)
        XCTAssertEqual(document.reviewView, .current)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 5))

        let below = ViewportSection(axis: .z, offset: -2, keepPositive: false)
        XCTAssertEqual(document.reviewFitView(for: cut.id, section: below), .proposed)
        document.fitReviewGeometry(for: cut.id, section: below)
        XCTAssertEqual(document.reviewView, .proposed)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, -5))

        let absent = ViewportSection(axis: .z, offset: 20, keepPositive: true)
        XCTAssertNil(document.reviewFitView(for: cut.id, section: absent))
        let clippedFraming = document.camera
        document.fitReviewGeometry(for: cut.id, section: absent)
        XCTAssertEqual(document.camera, clippedFraming)
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)

        document.selectFeature(profile.id)
        document.toggleSuppressed()
        await waitForWorker(document)
        XCTAssertFalse(document.canFitSelection)
        XCTAssertEqual(document.visibleGeometry.map(\.version.featureId), [remoteSweep.id])
        XCTAssertEqual(document.reviewFitView(for: cut.id), .current)
        XCTAssertNil(document.reviewFitView(for: remoteSweep.id), "Only affected rows can focus geometry.")
        document.fitReviewGeometry(for: cut.id)
        XCTAssertEqual(document.reviewView, .current)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 4))
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertFalse(document.canUndo)

        document.toggleBodyVisibility(stock.id)
        await waitForWorker(document)
        document.toggleSuppressed()
        await waitForWorker(document)
        XCTAssertNotNil(document.confirmation)
        XCTAssertNil(document.reviewFitView(for: cut.id), "Review does not reveal hidden bodies.")
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
    }

    @MainActor
    func testDownstreamReviewComparesGeometryAndKeepsTheCommittedRevisionOnDisk() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openPart(source).value
        let original = document.part.package.manifest
        let profile = try XCTUnwrap(original.features.first)
        let body = try XCTUnwrap(document.part.bodies.first)
        let dependents = original.features.filter {
            if case .sketch = $0.parameters { return false }
            return true
        }.map(\.id)
        document.selectFeature(profile.id)

        document.editSelected()
        let line = try XCTUnwrap(document.sketch?.draft.entities.first?.id)
        document.editSketch { $0.delete(line) }
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), dependents)
        XCTAssertEqual(document.confirmation?.downstreamProblems.first?.state.title, "Failed")
        XCTAssertNotNil(document.sketch)
        XCTAssertFalse(document.showsSketchCanvas)
        XCTAssertTrue(document.showsUncommittedGeometry)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.removedBodyCount, 1)
        XCTAssertNil(document.legacyViewportScene)
        XCTAssertFalse(document.canPickInViewport)
        document.setReviewView(.current)
        XCTAssertFalse(document.showsUncommittedGeometry)
        XCTAssertEqual(document.removedBodyCount, 0)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)

        document.toggleSuppressed()
        await waitForWorker(document)
        let suppressed = try XCTUnwrap(document.confirmation)
        XCTAssertEqual(document.reviewView, .proposed)
        XCTAssertEqual(suppressed.downstreamProblems.map(\.id), dependents)
        XCTAssertTrue(suppressed.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        XCTAssertEqual(document.part.states[profile.id], .valid)
        document.cancelEditing()

        document.deleteSelected()
        await waitForWorker(document)
        document.setReviewView(.current)
        let copy = directory.appendingPathComponent("Before deleting the stock.maccad")
        let saved = await document.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(saved)
        let committed = try await NativePackage.open(copy)
        XCTAssertEqual(committed.manifest.features, original.features)
        XCTAssertNotEqual(committed.manifest.documentId, original.documentId)
        XCTAssertEqual(document.reviewView, .current)
        XCTAssertEqual(document.confirmation?.result.package.manifest.documentId, committed.manifest.documentId)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])

        document.keepChange()
        XCTAssertNil(document.confirmation)
        XCTAssertNil(document.part.states[profile.id])
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, original.features)
        XCTAssertEqual(document.part.package.manifest.documentId, committed.manifest.documentId)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])
    }

    @MainActor
    func testMoveScrubKeepsExactOffsetsThroughPreviewApplyAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 10)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let original = RigidTransform(rotation: SIMD3(0.000000003, -0.000000007, 0.1234567891),
                                      translation: SIMD3(0.000499, -0.000249, 1.234567891))
        let move = Feature(.transform(original), inputs: [.target(stock.version)])
        try await append(move, to: history)
        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let directory = try folder()
        let url = directory.appendingPathComponent("Precision Move.maccad")
        try await NativePackage.save(package, to: url)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(url).value

        func parameters(in manifest: PartManifest) throws -> RigidTransform {
            guard case .transform(let transform) = try XCTUnwrap(manifest.features.first { $0.id == move.id }).parameters else {
                throw GeometryFailure(.invalidShape, "Expected a Move / Rotate feature.")
            }
            return transform
        }

        document.selectFeature(move.id)
        document.editSelected()
        let editor = try XCTUnwrap(document.command)
        XCTAssertEqual(try Dimensions.length(editor.translation[0], unit: .m), 0)
        let initialX = try editor.dimensionValue(.translation(0), unit: .m)
        XCTAssertEqual(initialX.bitPattern, original.translation.x.bitPattern)
        document.previewCommand()
        await waitForWorker(document)
        let unchanged = try XCTUnwrap(document.preview)
        XCTAssertEqual(try parameters(in: unchanged.result.package.manifest), original)
        document.applyPreview()
        XCTAssertEqual(try parameters(in: document.part.package.manifest), original)

        document.editSelected()
        var drag = DimensionDrag(value: initialX)
        let distance = try XCTUnwrap(drag.update(distance: DimensionDrag.detent, step: 1, bounds: -100_000...100_000,
                                                 integral: false, modifiers: []))
        XCTAssertEqual(distance.bitPattern, (original.translation.x + 1).bitPattern)
        document.changeCommand(livePreview: true) { draft in
            let text = draft.exactDimensionText(distance, for: .translation(0), unit: .m)
            draft.translation[0] = text
        }
        await waitForWorker(document)
        let edited = try XCTUnwrap(document.command)
        XCTAssertEqual(try Dimensions.length(edited.translation[0], unit: .m), 1)
        let candidate = try XCTUnwrap(document.preview)
        var expected = original
        expected.translation.x = distance
        XCTAssertEqual(try parameters(in: candidate.result.package.manifest), expected)
        XCTAssertEqual(try parameters(in: document.part.package.manifest), original)

        document.applyPreview()
        XCTAssertEqual(try parameters(in: document.part.package.manifest), expected)
        XCTAssertEqual(document.part.bodies.first?.id, stock.id)
        XCTAssertEqual(document.unit, .m)
        let saved = await document.savePart(to: url).value
        XCTAssertTrue(saved)
        let reopened = try await NativePackage.open(url)
        XCTAssertEqual(reopened.manifest.displayLengthUnit, .m)
        XCTAssertEqual(try parameters(in: reopened.manifest).translation.x.bitPattern, distance.bitPattern)
    }

    func testWideSketchLengthAndDistanceScrubByOneMillimeter() throws {
        let line = SketchEntity(.line(Point2(-60_000, 0), Point2(60_000, 0)), construction: true)
        let start = SketchRef(line.id, .start)
        let end = SketchRef(line.id, .end)
        let solver = SketchSolver()
        for constraint in [SketchConstraint(.length, [.init(line.id, .entity)], .scalar(120_000)),
                           SketchConstraint(.distance, [start, end], .scalar(120_000))] {
            let bounds = try XCTUnwrap(constraint.kind.scrubBounds)
            let initial = try solver.solve(SketchDraft(entities: [line], constraints: [constraint]))
            for direction in [-1.0, 1.0] {
                var drag = DimensionDrag(value: 120_000)
                let amount = try XCTUnwrap(drag.update(distance: direction * DimensionDrag.detent, step: 1,
                                                       bounds: bounds, integral: false, modifiers: []))
                XCTAssertEqual(amount, 120_000 + direction)
                var edited = initial.sketch
                edited.constraints[0].value = .scalar(amount)
                let solved = try solver.solve(edited)
                let a = try XCTUnwrap(solved.sketch.point(start))
                let b = try XCTUnwrap(solved.sketch.point(end))
                XCTAssertEqual(simd_distance(a, b), amount, accuracy: 1e-5)
            }
        }
        XCTAssertEqual(SketchConstraint.Kind.radius.scrubBounds, 0.001...100_000)
        XCTAssertEqual(SketchConstraint.Kind.angle.scrubBounds, 1e-6...(2 * .pi - 1e-6))
    }

    func testScrubbedDimensionsKeepExactHolePatternAndSweepValues() throws {
        let unit = LengthUnit.m
        let target = BodyVersion(CADID(), CADID())
        let original = try HoleParameters(frame: SketchFrame(.xy), center: Point2(10.000499, 12.000499), diameter: 4.000123,
                                          depth: .blind(6.000345), entrance: .counterbore(diameter: 8.000567, depth: 2.000789))
        var command = ModelCommand(kind: .hole, target: target, amount: "")
        command.hole = HoleCommandDraft(original, support: .face(target, "top"), unit: unit)
        command.loadPattern(.rectangular(try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: -15.000499,
                                                                    rowSpacing: 0)), unit: unit)
        var draft = try XCTUnwrap(command.hole)
        var diameterDrag = DimensionDrag(value: try draft.dimensionValue(.diameter, unit: unit))
        let diameter = try XCTUnwrap(diameterDrag.update(distance: DimensionDrag.detent, step: 1, bounds: 0.002...100_000,
                                                        integral: false, modifiers: [.option]))
        let diameterText = draft.exactDimensionText(diameter, for: .diameter, unit: unit)
        draft.diameter = diameterText
        var spacingDrag = DimensionDrag(value: try command.dimensionValue(.columnSpacing, unit: unit))
        let spacing = try XCTUnwrap(spacingDrag.update(distance: DimensionDrag.detent, step: 1, bounds: -100_000 ... -0.001,
                                                      integral: false, modifiers: []))
        let spacingText = command.exactDimensionText(spacing, for: .columnSpacing, unit: unit)
        command.columnSpacing = spacingText
        command.hole = draft
        guard case .hole(let drilled) = try command.feature(unit: unit).parameters,
              case .rectangular(let pattern) = drilled.pattern else { return XCTFail("Expected a patterned hole.") }
        XCTAssertEqual(drilled.diameter.bitPattern, (original.diameter + 0.1).bitPattern)
        XCTAssertEqual(drilled.center, original.center)
        XCTAssertEqual(drilled.depth, original.depth)
        XCTAssertEqual(drilled.entrance, original.entrance)
        XCTAssertEqual(pattern.columnSpacing.bitPattern, (-15.000499 + 1).bitPattern)
        command.columnSpacing = "-14 mm"
        command.dimensionWasTyped(.columnSpacing)
        XCTAssertEqual(try command.dimensionValue(.columnSpacing, unit: unit), -14)

        let thickness = 0.001000123
        var extrude = ModelCommand(kind: .extrude, profile: CADID(), amount: Dimensions.format(thickness, unit: unit),
                                   storedAmount: thickness)
        var thicknessDrag = DimensionDrag(value: try extrude.dimensionValue(.amount, unit: unit))
        let shiftedThickness = try XCTUnwrap(thicknessDrag.update(distance: DimensionDrag.detent, step: 1, bounds: 0.001...100_000,
                                                                 integral: false, modifiers: []))
        let thicknessText = extrude.exactDimensionText(shiftedThickness, for: .amount, unit: unit)
        extrude.amount = thicknessText
        guard case .extrude(let extrusion) = try extrude.feature(unit: unit).parameters else { return XCTFail("Expected Extrude.") }
        XCTAssertEqual(extrusion.distance.bitPattern, (thickness + 1).bitPattern)

        let angle = 1.0001e-6
        var revolve = ModelCommand(kind: .revolve, profile: CADID(), amount: ModelCommand.angleText(angle),
                                   storedAmount: angle, axis: CADID())
        var angleDrag = DimensionDrag(value: try revolve.dimensionValue(.amount, unit: .inch))
        let lowerBound = try XCTUnwrap(angleDrag.update(distance: -DimensionDrag.detent, step: .pi / 180,
                                                       bounds: 1e-6...(2 * .pi), integral: false, modifiers: []))
        let angleText = revolve.exactDimensionText(lowerBound, for: .amount, unit: .inch)
        XCTAssertEqual(angleText, revolve.amount)
        revolve.amount = angleText
        guard case .revolve(let sweep) = try revolve.feature(unit: .inch).parameters else { return XCTFail("Expected Revolve.") }
        XCTAssertEqual(sweep.angle.bitPattern, Double(1e-6).bitPattern)
    }

    @MainActor
    func testLivePreviewCoalescesDraftsAndCannotApplyAnObsoleteSolid() async throws {
        let directory = try folder()
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 10)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(extrusion, to: history)
        let committed = history.current.package.manifest
        let destination = directory.appendingPathComponent("Live Preview.maccad")
        try await NativePackage.save(history.current.package, to: destination)

        let entered = expectation(description: "The first scrub sample reaches OCCT")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let calls = OSAllocatedUnfairLock(initialState: Optional<Int>.none)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let first = calls.withLock { value in
                guard let count = value else { return false }
                value = count + 1
                return count == 0
            }
            if first {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(destination).value
        document.selectFeature(extrusion.id)
        document.editSelected()
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview)

        calls.withLock { $0 = 0 }
        document.changeCommand(livePreview: true) { $0.amount = "9" }
        await fulfillment(of: [entered], timeout: 4)
        for amount in ["10", "11", "12"] {
            document.changeCommand(livePreview: true) { $0.amount = amount }
        }
        XCTAssertTrue(document.isPreviewing)
        XCTAssertEqual(document.command?.amount, "12")
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 8, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)
        let saved = await document.savePart(to: destination).value
        XCTAssertTrue(saved)
        let onDisk = try await NativePackage.open(destination)
        XCTAssertEqual(onDisk.manifest, committed)

        release.signal()
        await waitForWorker(document)
        // Each of the two evaluated drafts runs one sweep, one property check
        // and one tessellation. The middle drafts never enter the kernel.
        XCTAssertEqual(calls.withLock { $0 }, 6)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 12, accuracy: 1e-6)

        document.changeCommand(livePreview: true) { $0.amount = "0" }
        await waitForWorker(document)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 12, accuracy: 1e-6)
        XCTAssertEqual(calls.withLock { $0 }, 6, "Invalid input must be rejected before scheduling an OCCT job.")
        XCTAssertNotNil(document.error)
        XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)

        document.changeCommand(livePreview: true) { $0.amount = "13" }
        await waitForWorker(document)
        XCTAssertNil(document.inputIssue)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.maximum.z, 13, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.maximum.z, 8, accuracy: 1e-6)
    }

    @MainActor
    func testCanceledPreviewStaysOutOfTheReplacementCommandAndOtherDocument() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let peerFile = directory.appendingPathComponent("Independent.maccad")
        try FileManager.default.copyItem(at: source, to: peerFile)
        let entered = expectation(description: "The canceled preview is inside the worker")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let calls = OSAllocatedUnfairLock(initialState: Optional<Int>.none)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let first = calls.withLock { value in
                guard let count = value else { return false }
                value = count + 1
                return count == 0
            }
            if first {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        let peer = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(source).value
        await peer.openPart(peerFile).value
        let formerID = document.part.package.manifest.documentId
        let baseline = peer.part.package.manifest.revision

        calls.withLock { $0 = 0 }
        document.beginCommand(.transform)
        document.changeCommand(livePreview: true) { $0.translation[0] = "90" }
        await fulfillment(of: [entered], timeout: 4)
        document.cancelEditing()
        XCTAssertFalse(document.editing)
        XCTAssertNil(document.preview)
        XCTAssertTrue(service.isWorkerBusy)

        document.beginCommand(.transform)
        document.changeCommand(livePreview: true) { $0.translation[0] = "7" }
        peer.setUnits(.inch)
        await waitForWorker(peer)
        XCTAssertEqual(peer.part.package.manifest.revision, baseline + 1)
        XCTAssertTrue(service.isWorkerBusy, "Metadata-only work should complete while the canceled job is still running.")

        let copy = directory.appendingPathComponent("Rebound.maccad")
        let saved = await document.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(saved)
        XCTAssertNotEqual(document.part.package.manifest.documentId, formerID)
        XCTAssertFalse(document.canApplyPreview)
        release.signal()
        await waitForWorker(document)
        XCTAssertEqual(calls.withLock { $0 }, 4)
        XCTAssertEqual(document.preview?.result.package.manifest.documentId, document.part.package.manifest.documentId)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(peer.part.bodies.first).scene.properties.minimum.x, 0, accuracy: 1e-6)
        peer.undo()
        XCTAssertEqual(peer.unit, .mm)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
    }

    func testStagedFailureAndFileLimits() async throws {
        let directory = try folder()
        let file = directory.appendingPathComponent("Stable.maccad")
        let initial = PartPackage(manifest: PartManifest(occt: geometry.version))
        let observed = try await NativePackage.save(initial, to: file)
        var edited = initial
        edited.manifest.revision = 1
        do {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(observed)) { stage in
                if stage == .beforeReplacement { throw POSIXError(.ENOSPC) }
            }
            XCTFail("The injected pre-replacement error must propagate.")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ENOSPC)
        }
        let preserved = try await NativePackage.load(file)
        XCTAssertEqual(preserved.generation, observed)
        XCTAssertEqual(preserved.package.manifest, initial.manifest)

        let allocated = try FileHandle(forWritingTo: file.appendingPathComponent("manifest.json"))
        try allocated.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try allocated.close()
        do {
            _ = try await NativePackage.open(file)
            XCTFail("An oversized manifest must be rejected before parsing.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("32 MiB")) }

        let cube = try await geometry.box(width: 1, depth: 1, height: 1)
        let payload = try await geometry.encodeBRep(cube)
        let body = CADID()
        let record = ImportedPart(bodyId: body, partKey: "stock", payload: CADID())
        let feature = Feature(.importSTEP("Stock.step", [record]), inputs: [],
                              outputs: [.init(body, .create, Provenance.imported(partKey: "stock", instancePath: [], slot: 0))])
        edited.manifest.features = [feature]
        edited.manifest.bodies = [BodyRecord(id: body, name: "Stock")]
        edited.manifest.payloads = [PayloadRecord(path: record.payloadPath, bytes: payload)]
        edited.geometry[record.payloadPath] = payload
        let imports = directory.appendingPathComponent("Import.maccad")
        try await NativePackage.save(edited, to: imports)
        let payloadFile = try FileHandle(forWritingTo: imports.appendingPathComponent(record.payloadPath))
        try payloadFile.truncate(atOffset: 256 * 1024 * 1024 + 1)
        try payloadFile.close()
        do {
            _ = try await NativePackage.open(imports)
            XCTFail("Oversized imported geometry must be rejected before reading the B-rep.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("256 MiB")) }
    }

    @MainActor
    func testExportScopeFreezesExactlyTheChosenHiddenBodiesForSTEPAndSTL() async throws {
        let service = geometry
        let directory = try folder()
        let input = directory.appendingPathComponent("Source.step")
        let box = try await service.box(width: 3, depth: 4, height: 5)
        let layout: [(String, Double)] = [("Visible reference", -20), ("Hidden A", 0), ("Hidden B", 12), ("Hidden reference", 30)]
        var imported: [GeometryService.ExchangeBody] = []
        for (name, position) in layout {
            let solid = try await service.transform(box, by: .init(translation: SIMD3(position, 0, 0)))
            imported.append(.init(solid: solid, name: name))
        }
        try await service.writeSTEP(imported, to: input)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(input).value
        var fixture = document.part.package
        for index in fixture.manifest.bodies.indices {
            fixture.manifest.bodies[index].visible = fixture.manifest.bodies[index].name == "Visible reference"
        }
        let file = directory.appendingPathComponent("Hidden Bodies.maccad")
        try await NativePackage.save(fixture, to: file)
        await document.openPart(file).value
        let first = try XCTUnwrap(fixture.manifest.bodies.first { $0.name == "Hidden A" })
        let second = try XCTUnwrap(fixture.manifest.bodies.first { $0.name == "Hidden B" })
        document.selectBody(first.id)
        document.chooseExport(.step)
        let request = try XCTUnwrap(document.exportRequest)
        XCTAssertEqual(request.fileName, "Hidden Bodies.step")
        XCTAssertEqual(request.scope.initialSelection, [first.id])
        XCTAssertEqual(request.scope.visible.map(\.name), ["Visible reference"])
        let frozen = request.scope.chosen([first.id, second.id])
        XCTAssertEqual(Set(frozen.map(\.name)), ["Hidden A", "Hidden B"])
        XCTAssertTrue(request.scope.chosen([]).isEmpty)
        XCTAssertEqual(document.selectedBody, first.id)
        XCTAssertEqual(document.part.visibleBodies.count, 1)
        document.exportRequest = nil

        document.beginCommand(.transform)
        document.changeCommand { $0.translation[0] = "50" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let moved = try XCTUnwrap(document.part.bodies.first { $0.id == first.id })
        XCTAssertEqual(moved.scene.properties.minimum.x, 50, accuracy: 1e-6)

        let step = directory.appendingPathComponent("Chosen.step")
        let stepExport = try XCTUnwrap(document.exportGeometry(frozen, format: .step, to: step))
        await stepExport.value
        XCTAssertNil(document.error)
        let reopened = try await service.importSTEP(step)
        XCTAssertEqual(Set(reopened.solids.map(\.name)), ["Hidden A", "Hidden B"])
        XCTAssertEqual(reopened.solids.count, 2)
        for (name, position) in layout where name == "Hidden A" || name == "Hidden B" {
            let restored = try XCTUnwrap(reopened.solids.first { $0.name == name })
            let solid = try await service.decodeBRep(restored.payload)
            let properties = try await service.properties(of: solid)
            XCTAssertEqual(properties.minimum.x, position, accuracy: 1e-6)
        }

        let stl = directory.appendingPathComponent("Chosen.stl")
        let stlExport = try XCTUnwrap(document.exportGeometry(frozen, format: .stl, to: stl))
        await stlExport.value
        XCTAssertNil(document.error)
        let mesh = try Data(contentsOf: stl)
        guard mesh.count == 84 + 24 * 50 else { return XCTFail("Expected two closed boxes in the STL.") }
        let coordinates = mesh.withUnsafeBytes { bytes -> [Float] in
            let count = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 80, as: UInt32.self)))
            guard count == 24 else { return [] }
            return (0..<count).flatMap { triangle in
                (0..<3).map { corner in
                    let offset = 84 + triangle * 50 + 12 + corner * 12
                    return Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                }
            }
        }
        XCTAssertEqual(coordinates.count, 72)
        XCTAssertEqual(coordinates.min(), 0)
        XCTAssertEqual(coordinates.max(), 15)
    }

    @MainActor
    func testReloadBlocksSaveAndSaveACopyUntilValidationFinishes() async throws {
        let directory = try folder()
        let original = directory.appendingPathComponent("Original.maccad")
        let copy = directory.appendingPathComponent("Dirty Copy.maccad")
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("Performance/plate-25-v1.maccad"), to: original)
        let entered = expectation(description: "Reload starts replaying the saved geometry")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let shouldHold = hold.withLock { armed in
                defer { armed = false }
                return armed
            }
            if shouldHold {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(original).value
        let saved = try await NativePackage.load(original)
        document.setUnits(.inch)
        await waitForWorker(document)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canSave)

        hold.withLock { $0 = true }
        let reload = document.openPart(original, replacing: true)
        XCTAssertFalse(document.canSave)
        await fulfillment(of: [entered], timeout: 4)
        let overwrote = await document.savePart(to: original).value
        let copied = await document.savePart(to: copy, asCopy: true).value
        XCTAssertFalse(overwrote)
        XCTAssertFalse(copied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        release.signal()
        await reload.value

        XCTAssertNil(document.error)
        XCTAssertTrue(document.canSave)
        XCTAssertFalse(document.dirty)
        XCTAssertEqual(document.unit, saved.package.manifest.displayLengthUnit)
        XCTAssertEqual(document.url, original)
        let onDisk = try await NativePackage.load(original)
        XCTAssertEqual(onDisk.generation, saved.generation)
        XCTAssertEqual(onDisk.package.manifest, saved.package.manifest)
    }

    @MainActor
    func testCancelSTEPImportReturnsToIdleWhileTheGeometryReaderIsStillRunning() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let reached = expectation(description: "STEP reader entered the geometry worker")
        let release = DispatchSemaphore(value: 0)
        let held = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                   didRelease: nil, willRun: {
            reached.fulfill()
            _ = release.wait(timeout: .now() + 5)
        })
        let document = SceneDocument(geometry: held, recoveryRoot: directory)
        let before = document.part.package.manifest
        let importing = document.openSTEP(source)
        await fulfillment(of: [reached], timeout: 3)
        XCTAssertTrue(document.importingSTEP)
        XCTAssertTrue(held.isWorkerBusy)
        XCTAssertFalse(document.isPreviewing)

        document.cancelCommand()
        XCTAssertFalse(document.importingSTEP)
        XCTAssertFalse(document.editing)
        XCTAssertTrue(held.isWorkerBusy)

        release.signal()
        await importing.value
        XCTAssertEqual(document.part.package.manifest, before)
        XCTAssertNil(document.error)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor
    func testCancelExportAcknowledgesWhileTheGeometryWriterIsStillRunning() async throws {
        let directory = try folder()
        let destination = directory.appendingPathComponent("Existing.step")
        let previous = Data("previous STEP bytes".utf8)
        try previous.write(to: destination)
        let stock = try await geometry.box(width: 8, depth: 6, height: 4)
        let reached = expectation(description: "STEP writer entered the geometry worker")
        let release = DispatchSemaphore(value: 0)
        let held = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                   didRelease: nil, willRun: {
            reached.fulfill()
            _ = release.wait(timeout: .now() + 5)
        })
        let document = SceneDocument(geometry: held, recoveryRoot: directory)
        let bodies = [GeometryService.ExchangeBody(solid: stock, name: "Stock")]
        let export = try XCTUnwrap(document.exportGeometry(bodies, format: .step, to: destination))
        await fulfillment(of: [reached], timeout: 3)
        XCTAssertEqual(document.exportProgress, .writing)
        XCTAssertTrue(held.isWorkerBusy)

        document.cancelExport()
        XCTAssertEqual(document.exportProgress, .canceling)
        XCTAssertTrue(held.isWorkerBusy)
        XCTAssertNil(document.exportGeometry(bodies, format: .step, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), previous)

        release.signal()
        await export.value
        XCTAssertNil(document.exportProgress)
        XCTAssertNil(document.exportedName)
        XCTAssertNil(document.error)
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Existing.step"])
    }

    @MainActor
    func testCancelExportAfterReplacementPublishesSuccessAndKeepsNewBytes() async throws {
        let service = geometry
        let directory = try folder()
        let destination = directory.appendingPathComponent("Existing.step")
        let previous = Data("previous STEP bytes".utf8)
        try previous.write(to: destination)
        let stock = try await service.box(width: 8, depth: 6, height: 4)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        let installed = expectation(description: "STEP replacement completed before publication")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let export = try XCTUnwrap(document.exportGeometry([.init(solid: stock, name: "Stock")],
                                                            format: .step, to: destination) {
            installed.fulfill()
            for await _ in release.stream { break }
        })
        await fulfillment(of: [installed], timeout: 5)

        let replacement = try Data(contentsOf: destination)
        XCTAssertNotEqual(replacement, previous)
        XCTAssertNil(document.exportedName)
        document.cancelExport()
        XCTAssertEqual(document.exportProgress, .canceling)
        XCTAssertTrue(export.isCancelled)
        release.continuation.finish()
        await export.value

        XCTAssertNil(document.exportProgress)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.exportedName, destination.path)
        XCTAssertEqual(try Data(contentsOf: destination), replacement)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Existing.step"])
        let reimported = try await service.importSTEP(destination)
        XCTAssertEqual(reimported.solids.map(\.name), ["Stock"])
    }

    func testStagedExportsPreserveFilesCreatedOrChangedAtTheDestination() async throws {
        let service = geometry
        let folder = try folder()
        let original = Data("earlier bytes".utf8)
        let concurrent = Data("unexpected external file".utf8)
        let stock = try await service.box(width: 8, depth: 6, height: 4)
        let bodies = [GeometryService.ExchangeBody(solid: stock, name: "Stock")]
        let step = folder.appendingPathComponent("Initially Absent.step")
        let stl = folder.appendingPathComponent("Confirmed Existing.stl")
        try original.write(to: stl)

        for destination in [step, stl] {
            do {
                try await STEPDestination.write(to: destination, afterReplacement: {
                    XCTFail("A changed destination must never be installed.")
                }) { stage in
                    if destination == step { try await service.writeSTEP(bodies, to: stage) }
                    else { try await service.writeSTL(bodies, to: stage) }
                    try concurrent.write(to: destination, options: .atomic)
                }
                XCTFail("A staged export must not overwrite newer bytes.")
            } catch is STEPDestination.DestinationChanged {}
            XCTAssertEqual(try Data(contentsOf: destination), concurrent)
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       Set([step.lastPathComponent, stl.lastPathComponent]))
    }

    func testCancelSTLReplacementPreservesPreviousBytes() async throws {
        let service = geometry
        let file = try folder().appendingPathComponent("Existing.stl")
        let previous = Data("previous STL bytes".utf8)
        try previous.write(to: file)
        let solid = try await service.box(width: 25.4, depth: 25.4, height: 25.4)
        let signal = AsyncStream<Void>.makeStream()
        let writing = Task {
            defer { signal.continuation.finish() }
            try await STEPDestination.write(to: file) { stage in
                try await service.writeSTL([.init(solid: solid, name: "Cube")], to: stage)
                signal.continuation.yield()
                try await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in signal.stream {
            writing.cancel()
            break
        }
        signal.continuation.finish()
        do {
            try await writing.value
            XCTFail("Cancel must prevent replacement.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: file), previous)
    }

    func testRepeatedSTEPImportRespectsTheRemainingDocumentGeometryBudget() async throws {
        let service = geometry
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let baseline = try await service.importSTEP(source)
        let plate = try XCTUnwrap(baseline.solids.first)
        let size = plate.payload.count
        let maximum = ImportedGeometryBudget.maximumPayloadBytes

        func record(size: Int, purpose: PayloadRecord.Purpose) throws -> PayloadRecord {
            let folder = purpose == .importedBRep ? "geometry" : "cache"
            let cacheKey: Any = purpose == .derivedBRep ? "disposable-cache" : NSNull()
            let declaration: [String: Any] = [
                "path": "\(folder)/\(CADID()).brep", "lengthBytes": size,
                "sha256": String(repeating: "a", count: 64), "purpose": purpose.rawValue, "cacheKey": cacheKey
            ]
            return try JSONDecoder().decode(PayloadRecord.self, from: JSONSerialization.data(withJSONObject: declaration))
        }

        let cache = try record(size: ImportedGeometryBudget.maximumRequiredBytes + 1, purpose: .derivedBRep)
        var payloads = try [maximum, maximum, maximum, maximum - size].map { try record(size: $0, purpose: .importedBRep) }
        payloads.append(cache)
        let initiallyAvailable = try ImportedGeometryBudget(payloads: payloads)
        let allowed = try await service.importSTEP(source, budget: initiallyAvailable)
        XCTAssertEqual(allowed.solids.count, 1)
        XCTAssertEqual(allowed.solids.first?.payload.count, size)

        // Recheck the batch against the same committed records as SceneDocument.commitImport.
        var commitBudget = try ImportedGeometryBudget(payloads: payloads)
        for solid in allowed.solids { try commitBudget.include(bytes: solid.payload.count) }
        XCTAssertThrowsError(try commitBudget.include(bytes: 1)) { error in
            XCTAssertTrue(error.localizedDescription.contains("1 GiB"))
        }

        payloads.append(PayloadRecord(path: "geometry/\(CADID()).brep", bytes: plate.payload))
        let depleted = try ImportedGeometryBudget(payloads: payloads)
        do {
            _ = try await service.importSTEP(source, budget: depleted)
            XCTFail("The next otherwise valid STEP import must exceed the combined document limit.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .file)
            XCTAssertTrue(failure.message.contains("1 GiB"))
        }
    }

    func testNativePayloadBudgetsAndCacheFallback() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let file = directory.appendingPathComponent("Budgets.maccad")
        try FileManager.default.copyItem(at: source, to: file)
        let manifest = file.appendingPathComponent("manifest.json")
        let contents = try Data(contentsOf: manifest)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let payload: [String: Any] = [
            "path": "cache/00000000-0000-4000-8000-000000000001.brep",
            "lengthBytes": 256 * 1024 * 1024 + 1, "sha256": String(repeating: "a", count: 64),
            "purpose": "derivedBRep", "cacheKey": "other-kernel-build"
        ]
        let cache = file.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let cachedShape = file.appendingPathComponent(try XCTUnwrap(payload["path"] as? String))
        try Data().write(to: cachedShape)
        let sparse = try FileHandle(forWritingTo: cachedShape)
        try sparse.truncate(atOffset: 256 * 1024 * 1024 + 1)
        try sparse.close()
        object["payloads"] = [payload]
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        let reopened = try await NativePackage.open(file)
        let evaluation = try await PartEvaluator(geometry: geometry).evaluate(reopened)
        XCTAssertEqual(evaluation.states.values.filter { $0 == .valid }.count, 25)
        XCTAssertEqual(evaluation.bodies.count, 1)
        XCTAssertTrue(reopened.geometry.isEmpty)

        object["payloads"] = Array(repeating: payload, count: 10_001)
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("The payload count limit should apply before processing cache files.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("10,000")) }

        var records: [[String: Any]] = []
        var parts: [[String: Any]] = []
        var outputs: [[String: Any]] = []
        var bodies: [[String: Any]] = []
        for _ in 0..<5 {
            let id = CADID().description, key = CADID().description, path = "geometry/\(CADID()).brep"
            records.append(["path": path, "lengthBytes": 256 * 1024 * 1024, "sha256": String(repeating: "a", count: 64),
                            "purpose": "importedBRep", "cacheKey": NSNull()])
            parts.append(["bodyId": id, "partKey": key, "instancePath": [], "bodySlot": 0, "sourceUnit": "mm",
                          "millimetersPerSourceUnit": 1, "rgba": NSNull(), "payloadPath": path])
            outputs.append(["bodyId": id, "disposition": "create", "provenanceKey": Provenance.imported(partKey: key, instancePath: [], slot: 0)])
            bodies.append(["id": id, "name": "Stock", "visible": true])
        }
        object["features"] = [["id": CADID().description, "type": "importSTEP", "name": "Import STEP", "enabled": true,
                               "inputs": [], "parameters": ["sourceName": "Stock.step", "solids": parts], "outputs": outputs]]
        object["bodies"] = bodies
        object["sketchVisibility"] = [:]
        object["payloads"] = records
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("The aggregate budget should reject the manifest before opening geometry files.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("1 GiB"), error.localizedDescription) }
    }

    @MainActor
    func testSTLPrecisionFailurePreservesExistingDestination() async throws {
        let service = geometry
        let directory = try folder()
        let destination = directory.appendingPathComponent("Thin Stock.stl")
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        let thin = try await service.box(width: 0.001, depth: 10, height: 10)
        let moved = try await service.transform(thin, by: .init(translation: SIMD3(90_000, 0, 0)))
        let properties = try await service.properties(of: moved)
        XCTAssertEqual(properties.volume, 0.1, accuracy: 1e-8)
        XCTAssertEqual(Float(properties.minimum.x), Float(properties.maximum.x))

        let originalBody = GeometryService.ExchangeBody(solid: thin, name: "Thin Stock")
        let initialExport = try XCTUnwrap(document.exportGeometry([originalBody], format: .stl, to: destination))
        await initialExport.value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.exportedName, destination.path)
        let previous = try Data(contentsOf: destination)
        XCTAssertEqual(previous.count, 84 + 12 * 50)
        guard previous.count >= 84 else { return }
        XCTAssertEqual(previous.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }, 12)

        let translated = GeometryService.ExchangeBody(solid: moved, name: "Translated Thin Stock")
        let failedExport = try XCTUnwrap(document.exportGeometry([originalBody, translated], format: .stl, to: destination))
        await failedExport.value
        XCTAssertTrue(document.error?.contains("STL precision") == true)
        XCTAssertTrue(document.error?.contains("Export as STEP") == true)
        XCTAssertNil(document.exportedName)
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [destination.lastPathComponent])

        let step = directory.appendingPathComponent("Translated Thin Stock.step")
        let exactExport = try XCTUnwrap(document.exportGeometry([translated], format: .step, to: step))
        await exactExport.value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.exportedName, step.path)
    }

    func testSTLRejectsATriangleThatReversesDuringWorldCoordinateRounding() async throws {
        let service = geometry
        let a = Point2.zero
        let b = Point2(0.001953125, 0.0048828125)
        let c = Point2(0.0048828125, 0.0126953125)
        let draft = SketchDraft(entities: [SketchEntity(.line(a, b)), SketchEntity(.line(b, c)), SketchEntity(.line(c, a))])
        let sweep = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 2)
        let prism = try XCTUnwrap(sweep.first?.solid)
        let moved = try await service.transform(prism, by: .init(translation: SIMD3(90_000, 90_000, 0)))
        let destination = try folder().appendingPathComponent("Triangular Sliver.stl")
        do {
            try await STEPDestination.write(to: destination) { staged in
                try await service.writeSTL([.init(solid: moved, name: "Triangular Sliver")], to: staged)
            }
            XCTFail("World coordinate rounding reverses both caps of this prism.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape)
            XCTAssertTrue(failure.message.contains("STL precision"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testSTLExportsOutwardFacetsOfAFullTurnSphere() async throws {
        let service = geometry
        let axis = SketchEntity(.line(Point2(-8, 0), Point2(8, 0)), construction: true)
        let diameter = SketchEntity(.line(Point2(-5, 0), Point2(5, 0)))
        let arc = SketchEntity(.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi))
        let draft = SketchDraft(entities: [axis, diameter, arc])
        let sweep = try await service.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let sphere = try XCTUnwrap(sweep.first?.solid)
        let destination = try folder().appendingPathComponent("Sphere.stl")
        try await service.writeSTL([.init(solid: sphere, name: "Sphere")], to: destination)
        let exact = try await service.properties(of: sphere)
        let data = try Data(contentsOf: destination)
        guard data.count >= 84 else { return XCTFail("Expected a binary STL header.") }
        let facets = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }
        guard data.count == 84 + Int(facets) * 50 else { return XCTFail("Incomplete STL facet records.") }
        XCTAssertGreaterThan(facets, 12)
        var volume = 0.0
        for offset in stride(from: 84, to: data.count, by: 50) {
            func vector(_ index: Int) -> SIMD3<Double> {
                let start = offset + 12 * index
                let values = (0..<3).map { axis in
                    data.withUnsafeBytes { Double(Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                        fromByteOffset: start + 4 * axis, as: UInt32.self)))) }
                }
                return SIMD3(values)
            }
            let normal = vector(0), a = vector(1), b = vector(2), c = vector(3)
            let cross = simd_cross(b - a, c - a)
            XCTAssertGreaterThan(simd_dot(normal, cross), 0)
            XCTAssertGreaterThan(simd_dot(a, cross), 0)
            volume += simd_dot(a, cross) / 6
        }
        XCTAssertEqual(volume, exact.volume, accuracy: exact.volume * 0.05)
    }

    func testSTLResolvesInteriorCurvatureOfANURBSSphere() async throws {
        let service = geometry
        let source = fixtures.appendingPathComponent("Exchange/nurbs-unit-sphere.brep")
        let sphere = try await service.decodeBRep(Data(contentsOf: source), requiringSingleSolid: true)
        let destination = try folder().appendingPathComponent("NURBS Sphere.stl")
        try await STEPDestination.write(to: destination) { staged in
            try await service.writeSTL([.init(solid: sphere, name: "NURBS Sphere")], to: staged)
        }
        let bytes = try Data(contentsOf: destination)
        guard bytes.count >= 84 else { return XCTFail("Expected a binary STL header.") }

        func word(_ offset: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let count = Int(word(80))
        guard count > 0, bytes.count == 84 + 50 * count else { return XCTFail("Expected complete STL facets.") }
        func vertex(_ offset: Int) -> SIMD3<Double> {
            SIMD3(Double(Float(bitPattern: word(offset))), Double(Float(bitPattern: word(offset + 4))),
                  Double(Float(bitPattern: word(offset + 8))))
        }
        func isOnMeridianSeam(_ point: SIMD3<Double>) -> Bool { abs(point.y) < 1e-6 && point.x >= -1e-6 }

        var maximumAngle = 0.0
        var interiorSamples = 0
        for offset in stride(from: 84, to: bytes.count, by: 50) {
            let a = vertex(offset + 12), b = vertex(offset + 24), c = vertex(offset + 36)
            for (start, end) in [(a, b), (b, c), (c, a)] where !(isOnMeridianSeam(start) && isOnMeridianSeam(end)) {
                // The exact sphere's radial directions are its surface normals.
                let cosine = simd_dot(simd_normalize(start), simd_normalize(end))
                maximumAngle = max(maximumAngle, acos(min(1, max(-1, cosine))))
                interiorSamples += 1
            }
        }
        XCTAssertGreaterThan(interiorSamples, 0)
        // This fixture's measured bound distinguishes the requested OCCT setting
        // from its former doubled interior default, which yielded about 0.56 rad.
        XCTAssertLessThan(maximumAngle, 0.32)
    }

    func testTransformedBracketSTLHasOutwardOrientation() async throws {
        let service = geometry
        var draft = try rectangle(.zero, Point2(65, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(32.5, 20), radius: 5)))
        let sweep = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let moved = try await service.transform(XCTUnwrap(sweep.first?.solid),
                                               by: .init(rotation: SIMD3(0, 0, Double.pi / 2), translation: SIMD3(30, 0, 0)))
        let destination = try folder().appendingPathComponent("Bracket.stl")
        try await service.writeSTL([.init(solid: moved, name: "Bracket")], to: destination)
        let exact = try await service.properties(of: moved)
        let data = try Data(contentsOf: destination)
        var volume = 0.0
        for offset in stride(from: 84, to: data.count, by: 50) {
            func vertex(_ index: Int) -> SIMD3<Double> {
                let start = offset + 12 + 12 * index
                let values = (0..<3).map { axis in
                    data.withUnsafeBytes { Double(Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                        fromByteOffset: start + 4 * axis, as: UInt32.self)))) }
                }
                return SIMD3(values)
            }
            volume += simd_dot(vertex(0), simd_cross(vertex(1), vertex(2))) / 6
        }
        XCTAssertEqual(volume, exact.volume, accuracy: 5)
    }

    @MainActor
    func testNativeResponsivenessDriver() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MACCAD_NATIVE_RESPONSE_ROOT"] else {
            throw XCTSkip("Run the native input observation procedure in Tests/Acceptance/Phase-3.md.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let plate = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let release = DispatchSemaphore(value: 0)
        let remainingCalls = OSAllocatedUnfairLock(initialState: Optional<Int>.none)
        let enteredGate = OSAllocatedUnfairLock(initialState: false)
        let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT")
        let held = GeometryService(resources: resources, didRelease: nil, willRun: {
            let waitHere = remainingCalls.withLock { count in
                guard let remaining = count else { return false }
                count = remaining == 1 ? nil : remaining - 1
                return remaining == 1
            }
            if waitHere {
                enteredGate.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 100)
            }
        })
        defer { release.signal() }

        let first = SceneDocument(geometry: held, recoveryRoot: root)
        let second = SceneDocument(geometry: geometry, recoveryRoot: root)
        let firstFrames = ViewportPresentations()
        let secondFrames = ViewportPresentations()
        first.qualificationPresentations = firstFrames
        second.qualificationPresentations = secondFrames
        await first.openPart(plate).value
        XCTAssertNil(first.error)
        XCTAssertEqual(first.part.states.count, 25)
        XCTAssertTrue(first.part.states.values.allSatisfy { $0 == .valid })
        XCTAssertEqual(first.part.visibleBodies.count, 1)
        var controlPlate = first.part.package
        controlPlate.manifest.features = Array(controlPlate.manifest.features.prefix(2))
        await second.openCopy(controlPlate).value
        XCTAssertNil(second.error)
        XCTAssertEqual(second.part.visibleBodies.count, 1)
        let original = first.part.package.manifest
        let originalGeometry = try XCTUnwrap(first.part.visibleBodies.first?.scene.solid)

        let working = DocumentWindow(document: first, openSTEP: {}, exportToFile: { _, _, _ in }, save: { nil })
        let controls = DocumentWindow(document: second, openSTEP: {}, exportToFile: { _, _, _ in }, save: { nil })
        defer {
            working.close()
            controls.close()
        }
        let workingWindow = try XCTUnwrap(working.window)
        let controlWindow = try XCTUnwrap(controls.window)
        workingWindow.title = "MacCad Responsiveness — Cancel Preparation"
        controlWindow.title = "MacCad Responsiveness — Hide Body"
        working.showWindow(nil)
        controls.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        workingWindow.makeKeyAndOrderFront(nil)

        let clock = ContinuousClock()
        struct ObservationTimeout: Error { let checkpoint: String }
        func wait<T>(until deadline: ContinuousClock.Instant, checkpoint: String,
                     for value: () -> T?) async throws -> T {
            while clock.now < deadline {
                if let result = value() { return result }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw ObservationTimeout(checkpoint: checkpoint)
        }

        // Establish a drawable in each newly created hosted window.
        _ = try await wait(until: clock.now.advanced(by: .seconds(8)), checkpoint: "initial recompute window") {
            if let frame = firstFrames.first(for: first.viewportGeneration) { return frame }
            first.solidViewport?.requestQualificationFrame()
            return nil as TimeInterval?
        }
        workingWindow.orderOut(nil)
        controlWindow.makeKeyAndOrderFront(nil)
        _ = try await wait(until: clock.now.advanced(by: .seconds(8)), checkpoint: "initial control window") {
            if let frame = secondFrames.first(for: second.viewportGeneration) { return frame }
            second.solidViewport?.requestQualificationFrame()
            return nil as TimeInterval?
        }
        let priorControlGeneration = second.viewportGeneration

        struct PointerPress {
            let timestamp: TimeInterval
            let dispatch: TimeInterval
            let workerBusy: Bool
        }
        struct Timing: Encodable {
            let queueMilliseconds: Double
            let presentedMilliseconds: Double
            let workerBusyAtPress: Bool
            let workerBusyAtAcknowledgment: Bool
        }
        struct Report: Encodable {
            let hideBody: Timing
            let cancelPreparation: Timing
            let completedGeometryRequestsBeforeHold: Int
            let requestsObservedFrame: Bool
        }
        var presses: [Int: PointerPress] = [:]
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.window === workingWindow || event.window === controlWindow {
                presses[event.windowNumber] = PointerPress(timestamp: event.timestamp, dispatch: CACurrentMediaTime(),
                                                           workerBusy: held.isWorkerBusy)
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        func measure(_ press: PointerPress, presented: TimeInterval) -> Timing {
            let queue = (press.dispatch - press.timestamp) * 1_000
            let elapsed = (presented - press.timestamp) * 1_000
            XCTAssertGreaterThanOrEqual(queue, 0, "The pointer and Metal presentation must use the same host clock.")
            XCTAssertGreaterThanOrEqual(presented, press.dispatch)
            XCTAssertLessThanOrEqual(elapsed, 250)
            XCTAssertTrue(press.workerBusy)
            XCTAssertTrue(held.isWorkerBusy)
            return Timing(queueMilliseconds: queue, presentedMilliseconds: elapsed, workerBusyAtPress: press.workerBusy,
                          workerBusyAtAcknowledgment: held.isWorkerBusy)
        }

        let requestsBeforeHold = 5
        remainingCalls.withLock { $0 = requestsBeforeHold + 1 }
        let recompute = first.openPart(plate)
        _ = try await wait(until: clock.now.advanced(by: .seconds(8)), checkpoint: "background recompute") {
            enteredGate.withLock { $0 } && first.isWorking ? true : nil
        }
        let interactionDeadline = clock.now.advanced(by: .seconds(85))
        try Data().write(to: root.appendingPathComponent("hide-body-ready"), options: .withoutOverwriting)
        let hidden = try await wait(until: interactionDeadline, checkpoint: "Hide Body pointer click and frame") {
            guard second.part.visibleBodies.isEmpty, second.viewportGeneration != priorControlGeneration else { return nil as TimeInterval? }
            if let frame = secondFrames.first(for: second.viewportGeneration) { return frame }
            second.solidViewport?.requestQualificationFrame()
            return nil
        }
        let hidePress = try XCTUnwrap(presses[controlWindow.windowNumber], "Use a pointer click on the native Hide Body button.")
        let hideTiming = measure(hidePress, presented: hidden)
        XCTAssertTrue(first.isWorking)
        XCTAssertFalse(first.canUndo)
        XCTAssertTrue(second.canUndo)

        let priorCancelGeneration = first.viewportGeneration
        controlWindow.orderOut(nil)
        workingWindow.center()
        workingWindow.makeKeyAndOrderFront(nil)
        try Data().write(to: root.appendingPathComponent("cancel-ready"), options: .withoutOverwriting)
        let canceled = try await wait(until: interactionDeadline, checkpoint: "Cancel pointer click and frame") {
            guard !first.isWorking, first.viewportGeneration != priorCancelGeneration else { return nil as TimeInterval? }
            if let frame = firstFrames.first(for: first.viewportGeneration) { return frame }
            first.solidViewport?.requestQualificationFrame()
            return nil
        }
        let cancelPress = try XCTUnwrap(presses[workingWindow.windowNumber], "Use a pointer click on the native Cancel button.")
        let cancelTiming = measure(cancelPress, presented: canceled)
        release.signal()
        await recompute.value
        XCTAssertEqual(first.part.package.manifest, original)
        XCTAssertTrue(first.part.visibleBodies.first?.scene.solid === originalGeometry)
        XCTAssertTrue(second.part.visibleBodies.isEmpty)
        let report = Report(hideBody: hideTiming, cancelPreparation: cancelTiming,
                            completedGeometryRequestsBeforeHold: requestsBeforeHold, requestsObservedFrame: true)
        try JSONEncoder().encode(report).write(to: root.appendingPathComponent("report.json"), options: .withoutOverwriting)
    }

    @MainActor
    func testCommittedQuitDiscardHidesTheExactCatalogIfCleanupCannotFinish() async throws {
        let root = try folder()
        let id = CADID()
        var package = PartPackage(manifest: PartManifest(occt: geometry.version))
        package.manifest.revision = 1
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: root, id: id)
        try await session?.snapshot(package, source: nil, generation: nil, epoch: 0)
        session = nil

        let available = await RecoveryStore.offers(in: root)
        let staleOffer = try XCTUnwrap(available.first)
        var claim: RecoveryStore.Claim? = try RecoveryStore.claim(staleOffer, in: root)
        let directory = root.appendingPathComponent(id.description, isDirectory: true)
        let catalog = directory.appendingPathComponent("entry.json")
        let original = try Data(contentsOf: catalog)
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        // The root can publish the marker, but the session directory cannot remove its catalog.
        try await RecoveryStore.commitQuitDiscards([try XCTUnwrap(claim?.quitDiscard)], in: root)
        XCTAssertEqual(try Data(contentsOf: catalog), original)
        XCTAssertTrue(try files.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("discarded-") })
        claim = nil

        let afterDiscard = await RecoveryStore.offers(in: root)
        XCTAssertTrue(afterDiscard.isEmpty)
        XCTAssertThrowsError(try RecoveryStore.claim(staleOffer, in: root)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
        }

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        package.manifest.revision = 2
        session = RecoveryStore.Session(root: root, id: id)
        try await session?.snapshot(package, source: nil, generation: nil, epoch: 0)
        session = nil
        let afterNewSnapshot = await RecoveryStore.offers(in: root)
        XCTAssertEqual(afterNewSnapshot.map(\.entry.revision), [2])
    }

    @MainActor
    func testMalformedDiscardMarkerPreservesIndependentRecoverySnapshots() async throws {
        let root = try folder()
        let discardedID = CADID()
        let recoverableID = CADID()
        var discarded = PartPackage(manifest: PartManifest(occt: geometry.version))
        var recoverable = PartPackage(manifest: PartManifest(occt: geometry.version))
        discarded.manifest.revision = 1
        recoverable.manifest.revision = 2
        try await RecoveryStore.Session(root: root, id: discardedID).snapshot(discarded, source: nil, generation: nil, epoch: 0)
        try await RecoveryStore.Session(root: root, id: recoverableID).snapshot(recoverable, source: nil, generation: nil, epoch: 0)
        let initialOffers = await RecoveryStore.offers(in: root)
        XCTAssertEqual(Set(initialOffers.map(\.id)), [discardedID, recoverableID])
        let discardedOffer = try XCTUnwrap(initialOffers.first { $0.id == discardedID })

        func encodedMarker(for id: CADID) throws -> Data {
            let catalog = root.appendingPathComponent(id.description).appendingPathComponent("entry.json")
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
            let item = try XCTUnwrap(record["item"] as? String)
            return try JSONSerialization.data(withJSONObject: [["session": id.description, "item": item]])
        }
        try encodedMarker(for: discardedID).write(to: root.appendingPathComponent("discarded-\(UUID()).json"))
        try Data("[{\"session\"".utf8).write(to: root.appendingPathComponent("discarded-\(UUID()).json"))
        try Data().write(to: root.appendingPathComponent("discarded-\(UUID()).json"))
        let afterMalformedFiles = await RecoveryStore.offers(in: root)
        XCTAssertEqual(afterMalformedFiles.map(\.id), [recoverableID])

        let target = root.appendingPathComponent("unpublished-record.json")
        try encodedMarker(for: recoverableID).write(to: target)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("discarded-\(UUID()).json"),
                                                   withDestinationURL: target)
        let offers = await RecoveryStore.offers(in: root)
        XCTAssertEqual(offers.map(\.id), [recoverableID])
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: root)
        let loaded = try await claim.load()
        XCTAssertEqual(loaded.manifest, recoverable.manifest)
        XCTAssertThrowsError(try RecoveryStore.claim(discardedOffer, in: root)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }

    @MainActor
    func testNativeExchangeCancellationDriver() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MACCAD_NATIVE_EXCHANGE_ROOT"] else {
            throw XCTSkip("Run the native exchange observation procedure in Tests/Acceptance/Phase-3.md.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let plate = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let destination = root.appendingPathComponent("Existing.step")
        let previousBytes = try Data(contentsOf: source)
        try previousBytes.write(to: destination, options: .withoutOverwriting)

        let release = DispatchSemaphore(value: 0)
        let holdNext = OSAllocatedUnfairLock(initialState: false)
        let enteredGate = OSAllocatedUnfairLock(initialState: false)
        let held = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                   didRelease: nil, willRun: {
            let shouldHold = holdNext.withLock { value in
                let armed = value
                value = false
                return armed
            }
            if shouldHold {
                enteredGate.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 175)
            }
        })
        defer { release.signal() }

        struct Redraw {
            let status: ExchangeProgressStatus
            let timestamp: TimeInterval
            let workerBusy: Bool
        }

        struct Press {
            let timestamp: TimeInterval
            let dispatched: TimeInterval
            let workerBusy: Bool
        }

        struct Timing: Encodable {
            let queueMilliseconds: Double
            let appKitRedrawMilliseconds: Double
            let workerBusyAtPress: Bool
            let workerBusyAtRedraw: Bool
        }

        struct Report: Encodable {
            let cancelImport: Timing
            let cancelExport: Timing
        }

        struct ObservationTimeout: Error { let checkpoint: String }

        func wait<T>(_ checkpoint: String, timeout: Duration = .seconds(85), for observe: () -> T?) async throws -> T {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: timeout)
            while clock.now < deadline {
                if let observation = observe() { return observation }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw ObservationTimeout(checkpoint: checkpoint)
        }

        func mark(_ file: String) throws {
            try Data().write(to: root.appendingPathComponent(file), options: .withoutOverwriting)
        }

        func exists(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path)
        }

        func measure(_ press: Press, _ redraw: Redraw) -> Timing {
            let queue = (press.dispatched - press.timestamp) * 1_000
            let elapsed = (redraw.timestamp - press.timestamp) * 1_000
            XCTAssertGreaterThanOrEqual(queue, 0)
            XCTAssertGreaterThanOrEqual(redraw.timestamp, press.dispatched)
            XCTAssertLessThanOrEqual(elapsed, 250)
            XCTAssertTrue(press.workerBusy)
            XCTAssertTrue(redraw.workerBusy)
            return Timing(queueMilliseconds: queue, appKitRedrawMilliseconds: elapsed,
                          workerBusyAtPress: press.workerBusy, workerBusyAtRedraw: redraw.workerBusy)
        }

        let document = SceneDocument(geometry: held, recoveryRoot: root)
        await document.openPart(plate).value
        XCTAssertNil(document.error)
        let original = document.part.package.manifest
        let originalGeometry = try XCTUnwrap(document.part.visibleBodies.first?.scene.solid)
        var lastRedraw: Redraw?
        document.observeExchangeRedraw = { status, timestamp in
            if lastRedraw?.status != status {
                lastRedraw = Redraw(status: status, timestamp: timestamp, workerBusy: held.isWorkerBusy)
            }
        }

        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _, _, _ in }, save: { nil })
        let window = try XCTUnwrap(controller.window)
        defer { controller.close() }
        controller.showWindow(nil)
        window.title = "MacCad Exchange — Cancel Import and Export"
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        var press: Press?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.window === window {
                press = Press(timestamp: event.timestamp, dispatched: CACurrentMediaTime(), workerBusy: held.isWorkerBusy)
            }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }

        let idle = ExchangeProgressStatus(importing: false, export: nil)
        _ = try await wait("initial progress draw", timeout: .seconds(8)) {
            lastRedraw?.status == idle ? lastRedraw : nil
        }

        holdNext.withLock { $0 = true }
        let importing = document.openSTEP(source)
        _ = try await wait("import progress and held reader", timeout: .seconds(8)) {
            enteredGate.withLock { $0 } && lastRedraw?.status.importing == true ? lastRedraw : nil
        }
        try mark("cancel-import-ready")
        let canceledImport = try await wait("redraw after Cancel Import pointer press") {
            guard let press, let lastRedraw, lastRedraw.status == idle,
                  lastRedraw.timestamp >= press.dispatched else { return nil as Redraw? }
            return lastRedraw
        }
        let importTiming = measure(try XCTUnwrap(press), canceledImport)
        XCTAssertFalse(document.editing)
        XCTAssertEqual(document.part.package.manifest, original)
        try mark("cancel-import-observed")
        _ = try await wait("observe idle before moving to export") { exists("start-export") ? true : nil }
        release.signal()
        await importing.value
        XCTAssertEqual(document.part.package.manifest, original)

        press = nil
        enteredGate.withLock { $0 = false }
        holdNext.withLock { $0 = true }
        let exporting = try XCTUnwrap(document.exportSTEP(to: destination))
        _ = try await wait("export progress and held writer", timeout: .seconds(8)) {
            enteredGate.withLock { $0 } && lastRedraw?.status.export == .writing ? lastRedraw : nil
        }
        try mark("cancel-export-ready")
        let canceledExport = try await wait("redraw after Cancel Export pointer press") {
            guard let press, let lastRedraw, lastRedraw.status.export == .canceling,
                  lastRedraw.timestamp >= press.dispatched else { return nil as Redraw? }
            return lastRedraw
        }
        let exportTiming = measure(try XCTUnwrap(press), canceledExport)
        XCTAssertEqual(try Data(contentsOf: destination), previousBytes)
        try mark("cancel-export-observed")
        _ = try await wait("observe canceling export before releasing writer") { exists("finish-check") ? true : nil }
        release.signal()
        await exporting.value

        XCTAssertEqual(try Data(contentsOf: destination), previousBytes)
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertTrue(document.part.visibleBodies.first?.scene.solid === originalGeometry)
        XCTAssertNil(document.error)
        XCTAssertNil(document.exportedName)
        XCTAssertNil(document.exportProgress)
        XCTAssertFalse(document.canUndo)
        let report = Report(cancelImport: importTiming, cancelExport: exportTiming)
        try JSONEncoder().encode(report).write(to: root.appendingPathComponent("report.json"), options: .withoutOverwriting)
    }

    @MainActor
    func testFileInterruptionDriver() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["MACCAD_FILE_DRIVER_ROOT"], let phase = env["MACCAD_FILE_DRIVER_PHASE"] else {
            throw XCTSkip("Run Scripts/check-file-transactions.sh to exercise separate-process file transactions.")
        }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        if phase == "conflict" {
            try await checkConcurrentSave(in: root, role: XCTUnwrap(env["MACCAD_FILE_DRIVER_ROLE"]))
            return
        }
        if phase == "preview" {
            try await checkSaveDuringPreview(in: root, role: XCTUnwrap(env["MACCAD_FILE_DRIVER_ROLE"]))
            return
        }
        let file = root.appendingPathComponent("Test.maccad")
        let recovery = root.appendingPathComponent("Recovery")
        let ready = root.appendingPathComponent("ready")
        let before = try await NativePackage.load(file)
        if env["MACCAD_FILE_DRIVER_VERIFY"] == "1" {
            let revision: UInt64 = phase == "afterReplacement" ? 26 : 25
            XCTAssertEqual(before.package.manifest.revision, revision)
            XCTAssertEqual(before.package.manifest.features.count, 25)
            if phase == "catalog" {
                let offers = await RecoveryStore.offers(in: recovery)
                let offer = try XCTUnwrap(offers.first)
                XCTAssertEqual(offers.count, 1)
                let claim = try RecoveryStore.claim(offer, in: recovery)
                let published = try await claim.load()
                XCTAssertEqual(published.manifest.revision, 25)
            }
            return
        }

        let pause: @Sendable () throws -> Void = {
            try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: ready, options: .atomic)
            // The external driver terminates this isolated XCTest host at the selected checkpoint.
            Thread.sleep(forTimeInterval: 30)
            throw POSIXError(.ETIMEDOUT)
        }
        var edited = before.package
        edited.manifest.revision = 26
        if phase == "catalog" {
            let session = RecoveryStore.Session(root: recovery) { entry in
                if entry.revision == 26 { try pause() }
            }
            try await session.snapshot(before.package, source: nil, generation: nil, epoch: 1)
            try await session.snapshot(edited, source: nil, generation: nil, epoch: 1)
        } else {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(before.generation)) { stage in
                if stage.rawValue == phase { try pause() }
            }
        }
        XCTFail("The transaction driver did not terminate this process at \(phase).")
    }

    @MainActor
    private func checkSaveDuringPreview(in root: URL, role: String) async throws {
        struct Checkpoint: Codable {
            let manifest: PartManifest
            let generation: NativePackage.Generation
            let bodyID: CADID
        }
        guard ["writer", "reader"].contains(role) else { throw CocoaError(.fileReadCorruptFile) }
        let pid = ProcessInfo.processInfo.processIdentifier
        try Data(String(pid).utf8).write(to: root.appendingPathComponent(role + ".pid"), options: .atomic)
        let source = root.appendingPathComponent("Test.maccad", isDirectory: true)
        let recovery = root.appendingPathComponent("Recovery", isDirectory: true)
        let document = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .seconds(60))
        let saved = root.appendingPathComponent("writer.ready")
        let reopened = root.appendingPathComponent("reader.reopened")
        let preserved = root.appendingPathComponent("writer.preserved")

        func checkGeometry(_ part: PartEvaluation, bodyID: CADID, translatedBy translation: Double) throws {
            XCTAssertEqual(part.bodies.count, 1)
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.id, bodyID)
            let properties = body.scene.properties
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.minimum.x, translation, accuracy: 1e-6)
            XCTAssertEqual(properties.maximum.x, 100 + translation, accuracy: 1e-6)
            XCTAssertEqual(properties.maximum.y - properties.minimum.y, 80, accuracy: 1e-6)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, 10, accuracy: 1e-6)
            let plateVolume = 80_000 - 440 * Double.pi - 100 * (1 - Double.pi / 4)
            XCTAssertEqual(properties.volume, plateVolume, accuracy: 0.01)
        }

        if role == "reader" {
            try await waitForFileDriverMarker(root.appendingPathComponent("read"))
            let checkpoint = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: saved))
            await document.openPart(source).value
            XCTAssertNil(document.error)
            XCTAssertNil(document.preview)
            XCTAssertFalse(document.dirty)
            XCTAssertFalse(document.canUndo)
            XCTAssertEqual(document.fileGeneration, checkpoint.generation)
            XCTAssertEqual(document.part.package.manifest, checkpoint.manifest)
            XCTAssertEqual(document.part.package.manifest.revision, 26)
            XCTAssertEqual(document.part.package.manifest.features.count, 26)
            XCTAssertEqual(document.part.states.values.filter { $0 == .valid }.count, 26)
            try checkGeometry(document.part, bodyID: checkpoint.bodyID, translatedBy: 7)
            print("Preview Save reader process \(pid) reopened revision 26 with 26 valid features and X bounds 7 to 107 mm.")
            try Data(String(pid).utf8).write(to: reopened, options: .atomic)
            try await waitForFileDriverMarker(preserved)
            return
        }

        await document.openPart(source).value
        XCTAssertNil(document.error)
        XCTAssertFalse(document.dirty)
        XCTAssertEqual(document.part.package.manifest.revision, 25)
        let bodyID = try XCTUnwrap(document.part.bodies.first?.id)

        func movePreview(_ millimeters: Int) async throws -> PartHistory.Candidate {
            document.selectBody(bodyID)
            document.beginCommand(.transform)
            document.changeCommand { $0.translation[0] = "\(millimeters) mm" }
            document.previewCommand()
            await waitForWorker(document)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Move / Rotate preview.")
            return try XCTUnwrap(document.preview)
        }

        _ = try await movePreview(7)
        document.applyPreview()
        XCTAssertTrue(document.dirty)
        let committed = document.part.package.manifest
        XCTAssertEqual(committed.revision, 26)
        XCTAssertEqual(committed.features.count, 26)
        try checkGeometry(document.part, bodyID: bodyID, translatedBy: 7)
        let preview = try await movePreview(19)
        XCTAssertEqual(preview.result.package.manifest.features.count, 27)
        try checkGeometry(preview.result, bodyID: bodyID, translatedBy: 26)
        let previewSolid = try XCTUnwrap(preview.result.bodies.first?.scene.solid)

        func checkPreview() throws {
            XCTAssertTrue(document.canApplyPreview)
            XCTAssertFalse(document.dirty)
            XCTAssertEqual(document.part.package.manifest, committed)
            let retained = try XCTUnwrap(document.preview)
            XCTAssertEqual(retained.result.package.manifest, preview.result.package.manifest)
            XCTAssertTrue(retained.result.bodies.first?.scene.solid === previewSolid)
            try checkGeometry(retained.result, bodyID: bodyID, translatedBy: 26)
        }

        let installed = await document.savePart(to: source).value
        XCTAssertTrue(installed, document.error ?? "Save failed.")
        try checkPreview()
        let generation = try XCTUnwrap(document.fileGeneration)
        let checkpoint = Checkpoint(manifest: committed, generation: generation, bodyID: bodyID)
        try JSONEncoder().encode(checkpoint).write(to: saved, options: .atomic)
        try await waitForFileDriverMarker(reopened)
        let readerPID = try String(contentsOf: reopened, encoding: .utf8)
        XCTAssertNotEqual(readerPID, String(pid))
        try checkPreview()
        print("Preview Save writer process \(pid) kept the same unpublished 27-feature preview at X bounds 26 to 126 mm while reader \(readerPID) reopened its saved part.")
        try Data(String(pid).utf8).write(to: preserved, options: .atomic)
    }

    @MainActor
    private func checkConcurrentSave(in root: URL, role: String) async throws {
        guard ["first", "second"].contains(role) else { throw CocoaError(.fileReadCorruptFile) }
        let pid = ProcessInfo.processInfo.processIdentifier
        try Data(String(pid).utf8).write(to: root.appendingPathComponent(role + ".pid"), options: .atomic)
        let service = geometry
        let source = root.appendingPathComponent("Test.maccad", isDirectory: true)
        let copy = root.appendingPathComponent("Recovered.maccad", isDirectory: true)
        let recovery = root.appendingPathComponent("Recovery", isDirectory: true)
        let document = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .seconds(60))
        let offset: Double = role == "first" ? 7 : -9
        let peerOffset: Double = role == "first" ? -9 : 7
        await document.openPart(source).value
        XCTAssertNil(document.error)
        XCTAssertFalse(document.dirty)
        let original = document.part.package.manifest
        XCTAssertEqual(original.revision, 25)
        XCTAssertEqual(original.features.count, 25)
        let stock = try XCTUnwrap(document.part.bodies.first)
        let before = stock.scene.properties
        let generation = try XCTUnwrap(document.fileGeneration)

        func checkGeometry(_ part: PartEvaluation, movedBy movement: Double) throws {
            XCTAssertEqual(part.bodies.count, 1)
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.id, stock.id)
            let measured = body.scene.properties
            XCTAssertEqual(measured.volume, before.volume, accuracy: 1e-6)
            XCTAssertEqual(measured.minimum.x, before.minimum.x + movement, accuracy: 1e-6)
            XCTAssertEqual(measured.maximum.x, before.maximum.x + movement, accuracy: 1e-6)
        }

        document.selectBody(stock.id)
        document.beginCommand(.transform)
        document.changeCommand { $0.translation[0] = "\(offset) mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a Move / Rotate preview.")
        document.applyPreview()
        let edited = document.part.package.manifest
        XCTAssertEqual(edited.revision, original.revision + 1)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        try checkGeometry(document.part, movedBy: offset)

        let generationEncoder = JSONEncoder()
        generationEncoder.outputFormatting = .sortedKeys
        try generationEncoder.encode(generation).write(to: root.appendingPathComponent(role + ".ready"), options: .atomic)
        try await waitForFileDriverMarker(root.appendingPathComponent("save"))

        let saved = await document.savePart(to: source).value
        let installed = try await NativePackage.load(source)
        XCTAssertEqual(installed.package.manifest.documentId, original.documentId)
        XCTAssertEqual(installed.package.manifest.revision, edited.revision)
        XCTAssertNotEqual(installed.generation, generation)
        if saved {
            XCTAssertFalse(document.dirty)
            XCTAssertFalse(document.saveConflict)
            XCTAssertTrue(document.canUndo)
            XCTAssertEqual(installed.package.manifest, edited)
            print("Save race \(role) process \(pid) won with \(offset) mm displacement and source ID \(original.documentId).")
            try Data("won".utf8).write(to: root.appendingPathComponent(role + ".result"), options: .atomic)
            return
        }

        XCTAssertTrue(document.saveConflict)
        XCTAssertNil(document.saveLocationFailure)
        XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.url, source)
        XCTAssertEqual(document.fileGeneration, generation)
        XCTAssertEqual(document.part.package.manifest, edited)
        try checkGeometry(document.part, movedBy: offset)
        let manifestURL = source.appendingPathComponent("manifest.json")
        let winnerBytes = try Data(contentsOf: manifestURL)
        let winner = SceneDocument(geometry: service, recoveryRoot: recovery)
        await winner.openPart(source).value
        XCTAssertNil(winner.error)
        try checkGeometry(winner.part, movedBy: peerOffset)

        let copied = await document.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(copied, document.error ?? "Save a Copy failed.")
        XCTAssertFalse(document.dirty)
        XCTAssertEqual(document.url, copy)
        XCTAssertTrue(document.canUndo)
        let copyID = document.part.package.manifest.documentId
        XCTAssertNotEqual(copyID, original.documentId)
        XCTAssertEqual(try Data(contentsOf: manifestURL), winnerBytes)
        document.undo()
        try checkGeometry(document.part, movedBy: 0)
        XCTAssertEqual(document.url, copy)
        XCTAssertEqual(document.part.package.manifest.documentId, copyID)
        document.redo()
        try checkGeometry(document.part, movedBy: offset)

        let reopened = SceneDocument(geometry: service, recoveryRoot: recovery)
        await reopened.openPart(copy).value
        XCTAssertNil(reopened.error)
        XCTAssertFalse(reopened.dirty)
        XCTAssertEqual(reopened.part.package.manifest.documentId, copyID)
        XCTAssertEqual(reopened.part.package.manifest.revision, edited.revision)
        try checkGeometry(reopened.part, movedBy: offset)
        print("Save race \(role) process \(pid) retained its \(offset) mm edit and saved it as \(copyID).")
        try Data("copied".utf8).write(to: root.appendingPathComponent(role + ".result"), options: .atomic)
    }

    private func waitForFileDriverMarker(_ url: URL) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while !FileManager.default.fileExists(atPath: url.path) {
            guard clock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func waitForRecoveryIndex(in root: URL, matching manifest: PartManifest) async throws -> URL {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while clock.now < deadline {
            let sessions = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for session in sessions where UUID(uuidString: session.lastPathComponent) != nil {
                let index = session.appendingPathComponent("entry.json")
                if let data = try? Data(contentsOf: index),
                   let entry = try? JSONDecoder().decode(RecoveryStore.Entry.self, from: data),
                   entry.documentId == manifest.documentId, entry.revision == manifest.revision {
                    return index
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadNoSuchFile)
    }

    @MainActor
    private func waitForWorker(_ document: SceneDocument) async {
        for _ in 0..<500 where document.isWorking { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(document.isWorking)
    }
}
