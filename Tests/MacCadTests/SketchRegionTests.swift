import AppKit
import MacCadSketch
import QuartzCore
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchRegionTests: XCTestCase {
    func testCrossingDividersHaveStableRegionsWhenCurvesMoveOrReverse() throws {
        var draft = dividedRectangle(at: 20)
        let second = SketchEntity(.line(Point2(-5, 15), Point2(65, 15)))
        draft.entities.append(second)
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.map(\.area).sorted(), [300, 500, 600, 1000])
        let lowerLeft = try XCTUnwrap(regions.first { $0.contains(Point2(10, 6)) })
        XCTAssertFalse(lowerLeft.contains(Point2(20, 6)))
        XCTAssertFalse(lowerLeft.contains(Point2(10, 15)))
        XCTAssertEqual(lowerLeft.reference.spans.count, 4)
        XCTAssertEqual(try JSONDecoder().decode(SketchRegionReference.self, from: JSONEncoder().encode(lowerLeft.reference)),
                       lowerLeft.reference)

        let divider = draft.entities[4].id
        draft.entities[4] = SketchEntity(.line(Point2(30, -5), Point2(30, 45)), id: divider)
        draft.entities = draft.entities.reversed().map { entity in
            guard case .line(let a, let b) = entity.curve else { return entity }
            return SketchEntity(.line(b, a), id: entity.id)
        }
        let changed = try SketchRegions.find(in: draft)
        let sameRegion = try XCTUnwrap(changed.first { $0.reference == lowerLeft.reference })
        XCTAssertEqual(sameRegion.area, 450, accuracy: 1e-8)
        XCTAssertEqual(sameRegion.draft.entities.map(\.id), lowerLeft.draft.entities.map(\.id))
    }

    func testNestedLineLoopsKeepHolesAndRejectOverlappingEdges() throws {
        var draft = SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                                            rectangle(from: Point2(10, 10), to: Point2(20, 25)))
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.map(\.area).sorted(), [150, 2250])
        let outer = try XCTUnwrap(regions.first { $0.contains(Point2(5, 5)) })
        XCTAssertEqual(outer.boundaries.count, 2)
        XCTAssertFalse(outer.contains(Point2(15, 15)))
        XCTAssertEqual(outer.reference.spans.count, 8)

        draft.entities.append(SketchEntity(.line(Point2(5, 0), Point2(30, 0))))
        XCTAssertThrowsError(try SketchRegions.find(in: draft)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Overlapping profile lines"))
        }
    }

    func testCircleDividerKeepsTwoExactRegionsAndPicksNearTheArc() throws {
        let round = SketchEntity(.circle(center: .zero, radius: 10))
        let divider = SketchEntity(.line(Point2(-12, 0), Point2(12, 0)))
        let draft = SketchDraft(entities: [round, divider])
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(Set(regions.map(\.reference)).count, 2)
        let upper = try XCTUnwrap(regions.first { $0.contains(Point2(0, 5)) })
        XCTAssertEqual(upper.area, 50 * .pi, accuracy: 1e-8)
        XCTAssertEqual(Set(upper.draft.entities.map(\.curve.kind)), [.arc, .line])
        let direction = Point2(cos(0.17), sin(0.17))
        XCTAssertTrue(upper.contains(9.999 * direction))
        XCTAssertFalse(upper.contains(10.001 * direction))
        XCTAssertFalse(upper.contains(Point2(0, 0)))

        let rotated = SketchDraft(entities: [
            SketchEntity(.line(Point2(0, -12), Point2(0, 12)), id: divider.id), round
        ])
        let rebuilt = try XCTUnwrap(SketchRegions.find(in: rotated).first { $0.reference == upper.reference })
        XCTAssertTrue(rebuilt.contains(Point2(-5, 0)))
        XCTAssertEqual(rebuilt.draft.entities.map(\.id), upper.draft.entities.map(\.id))
    }

    func testSignedArcJoinsKeepACircularOpeningAndStableEndpointReferences() throws {
        let top = SketchEntity(.arc(center: .zero, radius: 10, startAngle: .pi, sweep: -.pi))
        let bottom = SketchEntity(.arc(center: .zero, radius: 10, startAngle: .pi, sweep: .pi))
        let hole = SketchEntity(.circle(center: .zero, radius: 2))
        let draft = SketchDraft(entities: [top, bottom, hole])
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.count, 2)
        let ring = try XCTUnwrap(regions.first { $0.contains(Point2(5, 0)) })
        XCTAssertEqual(ring.boundaries.count, 2)
        XCTAssertEqual(ring.area, 96 * .pi, accuracy: 1e-8)
        XCTAssertFalse(ring.contains(Point2(2, 0)))
        XCTAssertFalse(ring.contains(.zero))
        XCTAssertEqual(ring.draft.entities.filter { $0.curve.kind == .arc }.count, 2)
        XCTAssertEqual(ring.draft.entities.filter { $0.curve.kind == .circle }.count, 1)
        let reversed = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi), id: top.id)
        let sameRing = try XCTUnwrap(SketchRegions.find(in: SketchDraft(entities: [hole, reversed, bottom]))
            .first { $0.reference == ring.reference })
        XCTAssertEqual(sameRing.draft.entities.map(\.id), ring.draft.entities.map(\.id))
    }

    func testCircularContactsRejectTangencyAndCoincidentOverlap() throws {
        let round = SketchEntity(.circle(center: .zero, radius: 10))
        let tangent = SketchEntity(.line(Point2(-12, 10), Point2(12, 10)))
        let touching = SketchEntity(.circle(center: Point2(20, 0), radius: 10))
        let overlappingArc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi))
        for (other, message) in [(tangent, "touch tangentially"), (touching, "touch tangentially"),
                                 (overlappingArc, "Overlapping circular")] {
            XCTAssertThrowsError(try SketchRegions.find(in: SketchDraft(entities: [round, other]))) {
                XCTAssertTrue($0.localizedDescription.contains(message))
            }
        }
        let disjointTangent = SketchEntity(.line(Point2(25, 10), Point2(30, 10)))
        XCTAssertEqual(try SketchRegions.find(in: SketchDraft(entities: [round, disjointTangent])).count, 1)
    }

    @MainActor func testCircularRegionDrivesAnExactCutAndRevolveAndReportsLostBoundary() async throws {
        let round = SketchEntity(.circle(center: Point2(20, 20), radius: 8))
        let divider = SketchEntity(.line(Point2(10, 20), Point2(30, 20)))
        let draft = SketchDraft(entities: [round, divider])
        let upper = try XCTUnwrap(SketchRegions.find(in: draft).first { $0.contains(Point2(20, 25)) })
        let (history, stock, _) = try await makeStockHistory(thickness: 6)
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)], to: history)
        let cut = try await add(.extrude(.init(distance: 6, mode: .cut, profileRegion: upper.reference)),
                                inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        let cutBody = try bodyFor(cut.id, in: history)
        XCTAssertEqual(cutBody.id, stock.id)
        XCTAssertEqual(cutBody.scene.properties.volume, 6 * (2_400 - 32 * .pi), accuracy: 1e-7)
        let revolve = try await add(.revolve(.init(angle: 2 * .pi, axis: .sketchY, profileRegion: upper.reference)),
                                    inputs: [.profile(sketch.id)], to: history)
        let turned = try bodyFor(revolve.id, in: history)
        XCTAssertEqual(turned.scene.properties.volume, 1_280 * .pi * .pi, accuracy: 1e-6)

        let changed = try await prepareFeatureEdit(sketch.id, in: history) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return }
            parameters.entities.removeAll { $0.id == divider.id }
            feature.parameters = .sketch(parameters)
        }
        for operation in [cut, revolve] {
            XCTAssertEqual(changed.result.blockingReference(for: operation.id)?.featureID, sketch.id)
            XCTAssertTrue(changed.result.states[operation.id]?.message?.contains("Choose a replacement") == true)
        }
        XCTAssertEqual(history.current.active[cutBody.id], cutBody.version)
        XCTAssertEqual(history.current.active[turned.id], turned.version)
    }

    @MainActor func testNativeCurvedRegionPicksExtrudesEditsAndReopensTheLens() async throws {
        var source = SketchDraft()
        let left = try source.positionedCircle(center: Point2(15, 20), radius: 10)
        let right = try source.positionedCircle(center: Point2(25, 20), radius: 10)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == right })
        let regions = try SketchRegions.find(in: source)
        XCTAssertEqual(regions.count, 3)
        XCTAssertEqual(Set(regions.map(\.reference)).count, 3)
        let lens = try XCTUnwrap(regions.first { $0.contains(Point2(20, 20)) })
        let swapped = [left: right, right: left]
        let renamed = SketchDraft(entities: source.entities.map { SketchEntity($0.curve, id: swapped[$0.id] ?? $0.id) })
        let remapped = try XCTUnwrap(SketchRegions.find(in: renamed).first { $0.contains(Point2(20, 20)) })
        XCTAssertEqual(remapped.reference, lens.reference.remappingCurves { swapped[$0] ?? $0 })

        let history = makeHistory()
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "6" }
        document.setProfileGeometry(.region)
        document.orient(.top, animated: false)
        document.fit()
        document.toggleProfileRegionPicking()
        XCTAssertTrue(document.isPickingProfileRegion)
        try click(in: document, at: SIMD3(20, 20, 0))
        XCTAssertEqual(document.command?.profileRegion, lens.reference)
        XCTAssertEqual(document.viewportSelectedProfileContours.count, 2)
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        let beforeVolume = 6 * (200 * .pi / 3 - 50 * sqrt(3.0))
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, beforeVolume, accuracy: 1e-7)
        document.applyPreview()
        try await waitUntil { !document.editing }
        let body = try document.firstBody()

        document.editFeature(profile.id)
        XCTAssertNotNil(document.sketch)
        document.finishSketch(applying: [radius.id: .scalar(12)])
        try await waitUntil(iterations: 600) { !document.editing }
        XCTAssertNil(document.error)
        let a = acos(0.28), b = acos(0.6)
        let afterVolume = 6 * (100 * a + 144 * b - 96)
        XCTAssertEqual(try document.firstBody().version, body.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, afterVolume, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, beforeVolume, accuracy: 1e-7)
        document.redo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, afterVolume, accuracy: 1e-6)

        let reopened = try await saveAndReopenDocument(document, named: "Circular lens.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, body.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, afterVolume, accuracy: 1e-6)
        reopened.editFeature(body.version.featureId)
        XCTAssertEqual(reopened.command?.profileRegion, lens.reference)
        XCTAssertEqual(reopened.profileRegionOptions.count, 3)
        reopened.cancelEditing()
        await assertDiscardRecovery(document)
        await assertDiscardRecovery(reopened)
    }

    @MainActor func testNativeViewportPicksExtrudesAndReopensOnlyTheClickedRegion() async throws {
        let history = makeHistory()
        let source = dividedRectangle(at: 20)
        let profile = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "6" }
        document.setProfileGeometry(.region)
        document.orient(.top, animated: false)
        document.fit()
        document.toggleProfileRegionPicking()
        XCTAssertTrue(document.isPickingProfileRegion)
        try click(in: document, at: SIMD3(10, 20, 0))
        XCTAssertFalse(document.isPickingProfileRegion)
        let picked = try XCTUnwrap(document.command?.profileRegion)
        XCTAssertEqual(document.profileRegionOptions.first { $0.reference == picked }?.area, 800)
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, 4_800, accuracy: 1e-7)
        document.applyPreview()
        try await waitUntil { !document.editing }
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.maximum, SIMD3(20, 40, 6))
        XCTAssertEqual(document.part.sketches[profile.id]?.solution.sketch.entities.map(\.id), source.entities.map(\.id))
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.redo()
        XCTAssertEqual(try document.firstBody().id, body.id)

        let reopened = try await saveAndReopenDocument(document, named: "Picked region.maccad").document
        XCTAssertEqual(try reopened.firstBody().version, body.version)
        reopened.editFeature(body.version.featureId)
        XCTAssertEqual(reopened.command?.profileGeometryMode, .region)
        XCTAssertEqual(reopened.command?.profileRegion, picked)
        XCTAssertEqual(reopened.profileRegionOptions.count, 2)
        reopened.cancelEditing()
        await assertDiscardRecovery(document)
        await assertDiscardRecovery(reopened)
    }

    @MainActor func testSelectedRegionRebuildsResizesAndFailsWhenItsDividerIsRemoved() async throws {
        let history = makeHistory()
        let source = dividedRectangle(at: 20), divider = source.entities[4].id
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let original = try XCTUnwrap(SketchRegions.find(in: source).first { $0.contains(Point2(10, 20)) })
        let extrusion = try await add(.extrude(.init(distance: 6, profileRegion: original.reference)),
                                      inputs: [.profile(sketch.id)], to: history)
        let savedBody = try firstBody(in: history)
        let resized = try await editFeature(sketch.id, in: history) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return }
            parameters.entities[4] = SketchEntity(.line(Point2(30, 0), Point2(30, 40)), id: divider)
            feature.parameters = .sketch(parameters)
        }
        XCTAssertTrue(resized.downstreamProblems.isEmpty)
        let rebuilt = try firstBody(in: history)
        XCTAssertEqual(rebuilt.version, savedBody.version)
        XCTAssertEqual(rebuilt.scene.properties.volume, 7_200, accuracy: 1e-7)

        let destination = makeHistory()
        let copied = try await destination.prepareNativeInsertion(history.current, selection: .all)
        let insertedBody = try firstBody(in: copied.result)
        XCTAssertNotEqual(insertedBody.id, rebuilt.id)
        XCTAssertEqual(insertedBody.scene.properties.volume, rebuilt.scene.properties.volume, accuracy: 1e-7)

        let missing = try await prepareFeatureEdit(sketch.id, in: history) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return }
            parameters.entities.removeAll { $0.id == divider }
            feature.parameters = .sketch(parameters)
        }
        XCTAssertNotNil(missing.result.states[extrusion.id]?.message)
        XCTAssertEqual(missing.result.blockingReference(for: extrusion.id)?.featureID, sketch.id)
        XCTAssertNotNil(missing.downstreamProblems.first { $0.id == extrusion.id })
        XCTAssertEqual(history.current.active[savedBody.id], savedBody.version)
    }

    @MainActor func testSelectedRegionPreservesAnOpeningAndCanDriveARevolve() async throws {
        let withOpening = SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                                               rectangle(from: Point2(10, 10), to: Point2(20, 25)))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: withOpening)), inputs: [.datum(.xy)])
        let ring = try XCTUnwrap(SketchRegions.find(in: withOpening).first { $0.contains(Point2(5, 5)) })
        let extrusion = Feature(.extrude(.init(distance: 2, profileRegion: ring.reference)), inputs: [.profile(outline.id)])
        let history = makeHistory()
        try await append([outline, extrusion], to: history)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 4_500, accuracy: 1e-7)

        let source = dividedRectangle(at: 20)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        let right = try XCTUnwrap(SketchRegions.find(in: source).first { $0.contains(Point2(40, 20)) })
        try await append(sketch, to: history)
        let turned = try await add(.revolve(.init(angle: 2 * .pi, axis: .sketchY, profileRegion: right.reference)),
                                   inputs: [.profile(sketch.id)], to: history)
        let body = try bodyFor(turned.id, in: history)
        XCTAssertEqual(body.scene.properties.volume, 40 * (60 * 60 - 20 * 20) * .pi, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.solidCount, 1)
    }

    @MainActor func testFinishAndModelPreviewsOneOffsetSketchAndCancelKeepsItsHistory() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let draft = try SketchDraft.rectangle(.zero, Point2(24, 15), dimensioned: true)
        let session = SketchSession(name: "Side bracket", frame: SketchFrame(.xz), support: .datum(.xz),
                                    draft: draft, planeOffset: SketchDimensionInput(value: 3))
        document.showSketch(session)
        XCTAssertTrue(document.canFinishSketchAndModel)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        XCTAssertEqual(document.command?.profile, session.id)
        XCTAssertEqual(document.command?.profileGeometryMode, .whole)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [session.id])
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, 2_880, accuracy: 1e-7)
        let revision = document.part.package.manifest.revision
        document.cancelEditing()
        XCTAssertNil(document.command)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [session.id])
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertTrue(document.canUndo)

        document.editFeature(session.id)
        XCTAssertTrue(document.canFinishSketchAndModel)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        document.changeCommand { $0.amount = "5" }
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        document.applyPreview()
        try await waitUntil { !document.editing }
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.volume, 1_800, accuracy: 1e-7)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Side bracket.maccad")
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, body.version)
        document.editFeature(session.id)
        XCTAssertFalse(document.canFinishSketchAndModel)
        document.finishSketch(startModeling: true)
        try await waitUntil { !document.editing }
        XCTAssertNil(document.command)
        XCTAssertEqual(try document.firstBody().version, body.version)
    }

    @MainActor func testFinishAndModelScopesMultipleRegionsToItsSketchAndUsesTheViewportPick() async throws {
        let history = makeHistory()
        let unrelated = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: dividedRectangle(at: 40))),
                                      inputs: [.datum(.xy)], name: "Other sketch", to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let source = dividedRectangle(at: 20)
        let draft = SketchSession(name: "Divided plate", frame: SketchFrame(.xy), support: .datum(.xy), draft: source)
        document.showSketch(draft)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.isPickingProfileRegion }
        XCTAssertEqual(document.command?.profile, draft.id)
        XCTAssertEqual(document.profileRegionOptions.map(\.area).sorted(), [800, 1_600])
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [draft.id])
        XCTAssertFalse(document.viewportPickableProfileContours.isEmpty)
        XCTAssertFalse(document.canPreviewCommand)
        XCTAssertTrue(document.part.bodies.isEmpty)

        document.setCommandProfile(unrelated.id)
        XCTAssertEqual(document.command?.profile, draft.id)
        try click(in: document, at: SIMD3(10, 20, 0))
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        XCTAssertFalse(document.isPickingProfileRegion)
        let choice = try XCTUnwrap(document.command?.profileRegion)
        XCTAssertEqual(document.profileRegionOptions.first { $0.reference == choice }?.area, 800)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, 6_400, accuracy: 1e-7)
        document.cancelEditing()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [unrelated.id, draft.id])
    }

    @MainActor func testFinishAndModelOnFaceWaitsForAddOrRemoveAndKeepsItsSupportingBody() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let top = try await stock.topFace(at: 12, geometry: service)
        let offset = SIMD3<Double>(30, 20, 12) - top.frame.origin
        let center = Point2(simd_dot(offset, top.frame.xDirection), simd_dot(offset, top.frame.yDirection))
        var draft = SketchDraft(coordinateSpace: .planarFace)
        try draft.positionedCircle(center: center, radius: 4)
        let session = SketchSession(name: "Cap bore", frame: top.frame, support: .face(stock.version, top.key), draft: draft)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.showSketch(session)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.command != nil }
        XCTAssertEqual(document.command?.sketchHandoffFaceTarget, stock.version)
        XCTAssertTrue(document.command?.awaitsSketchHandoffChoice == true)
        XCTAssertFalse(document.canPreviewCommand)
        XCTAssertNil(document.preview)
        let volume = stock.scene.properties.volume

        document.setUsesStartOffset(true)
        document.changeCommand { $0.startOffset = "1" }
        document.setSketchHandoffFaceOperation(.join)
        try await waitUntil(iterations: 600) { document.canApplyPreview || document.error != nil }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.error?.contains("connected solid") == true)
        document.setUsesStartOffset(false)
        try await waitUntil(iterations: 600) { document.canApplyPreview || document.error != nil }
        XCTAssertNil(document.error)
        let addedVolume = volume + 128 * .pi
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, addedVolume, accuracy: 1e-6)
        document.applyPreview()
        try await waitUntil { !document.editing }
        let joined = try document.firstBody()
        XCTAssertEqual(joined.id, stock.id)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Added boss.maccad")
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, joined.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, addedVolume, accuracy: 1e-6)

        document.undo()
        document.editFeature(session.id)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.command != nil }
        document.setSketchHandoffFaceOperation(.cut)
        try await waitUntil(iterations: 600) { document.canApplyPreview || document.error != nil }
        XCTAssertNil(document.error)
        XCTAssertEqual(document.command?.direction, .reverse)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, volume - 128 * .pi, accuracy: 1e-6)
        document.applyPreview()
        try await waitUntil { !document.editing }
        XCTAssertEqual(try document.firstBody().id, stock.id)
    }

    @MainActor func testFinishAndModelLetsAnOpenOutlineReturnToTheSameSketchForRepair() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let closed = rectangle(from: .zero, to: Point2(12, 9))
        let sketch = SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: SketchDraft(entities: Array(closed.dropLast())))
        document.showSketch(sketch)
        document.finishSketch(startModeling: true)
        try await waitUntil(iterations: 600) { document.command != nil }
        XCTAssertEqual(document.profileRegionIssue, "This sketch has no closed regions.")
        XCTAssertFalse(document.canPreviewCommand)
        XCTAssertNil(document.preview)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.id, sketch.id)
        document.editSketch { $0.entities.append(closed[3]) }
        document.finishSketch()
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        XCTAssertEqual(document.command?.profile, sketch.id)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, 864, accuracy: 1e-7)
        document.cancelEditing()
        XCTAssertTrue(document.part.bodies.isEmpty)
    }

    @MainActor func testCancelingSketchFinishCannotOpenAStaleModelingTask() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let draft = try SketchDraft.rectangle(.zero, Point2(24, 15), dimensioned: true)
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        document.finishSketch(startModeling: true)
        document.cancelSketchEditing()
        await document.waitUntilIdle()
        await Task.yield()
        XCTAssertNil(document.sketch)
        XCTAssertNil(document.command)
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
    }

    private func dividedRectangle(at x: Double) -> SketchDraft {
        SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                              [SketchEntity(.line(Point2(x, -5), Point2(x, 45)))])
    }

    private func rectangle(from lower: Point2, to upper: Point2) -> [SketchEntity] {
        let corners = [lower, Point2(upper.x, lower.y), upper, Point2(lower.x, upper.y), lower]
        return zip(corners, corners.dropFirst()).map { SketchEntity(.line($0, $1)) }
    }

    @MainActor private func click(in document: SceneDocument, at point: SIMD3<Double>) throws {
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close() }

        viewport.update(increasedContrast: false, light: false)
        let size = viewport.bounds.size, camera = document.camera
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let screen = try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: size))
        let local = CGPoint(x: screen.x, y: viewport.isFlipped ? screen.y : size.height - screen.y)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        viewport.mouseDown(with: try event(.leftMouseDown))
        viewport.mouseUp(with: try event(.leftMouseUp))
    }
}
