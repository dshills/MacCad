import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchPlaneHoleDraftTests: XCTestCase {
    @MainActor func testSketchPlaneHoleCapturesExactStockAndKeepsThatScopeThroughReopen() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let near = try await plate("Near Plate", at: SIMD3(0, 0, -8), width: 20, height: 6, in: history, using: service)
        let far = try await plate("Offset Plate", at: SIMD3(6, 0, -14), width: 25, height: 5, in: history, using: service)
        let above = try await plate("Plate Above Layout", at: SIMD3(0, 0, 3), width: 31, height: 4, in: history, using: service)
        let points = [Point2(10, 10), Point2(25, 10)]
        let clearance = try await clearancePlate(at: points, in: history, using: service)
        let centers = points.map { SketchEntity(.point($0)) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: centers), name: "Drill Layout"), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let before = document.part.package.manifest
        document.selectFeature(layout.id)
        document.beginSketchPlaneHole()
        document.setSketchHoleStock(above)
        document.changeCommand {
            $0.hole?.sketchDirection = .reverse
            $0.hole?.depthKind = .throughAll
            $0.hole?.diameter = "4 mm"
        }

        XCTAssertEqual(document.command?.sketchHoleTargets, [above])
        try await capture(document)
        XCTAssertEqual(document.command?.sketchHoleTargets, [near, far])
        XCTAssertEqual(document.command?.target, near)
        XCTAssertEqual(document.part.package.manifest, before)

        await document.changeAndWait {
            $0.hole?.depthKind = .blind
            $0.hole?.depth = "8.5 mm"
        }
        try await capture(document)
        XCTAssertEqual(document.command?.sketchHoleTargets, [near], "The flat cutter ends before the offset plate.")
        await document.changeAndWait {
            $0.hole?.usesDrillPoint = true
            $0.hole?.drillPointAngle = "90°"
        }
        try await capture(document)
        XCTAssertEqual(document.command?.sketchHoleTargets, [near, far], "The conical tip reaches the offset plate.")
        await document.previewAndAssert()
        let proof = try XCTUnwrap(document.preview?.result.evaluationID)
        let removals = document.previewScopedCutRemovals
        XCTAssertEqual(removals.map(\.target), [near, far])
        XCTAssertEqual(try XCTUnwrap(removals.first?.removedVolume), 24 * .pi, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(removals.last?.removedVolume), 2.25 * .pi, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest, before)
        try await capturePreviewImageIfRequested(document, stocks: [near, far])

        let checking = try XCTUnwrap(document.captureIntersectingProfileTargets())
        XCTAssertFalse(document.canApplyPreview)
        document.cancelIntersectingProfileTargetCapture()
        await checking.value
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.command?.sketchHoleTargets, [near, far])
        XCTAssertEqual(document.preview?.result.evaluationID, proof)

        await document.changeAndWait {
            $0.hole?.depth = "1 mm"
            $0.hole?.usesDrillPoint = false
        }
        try await capture(document)
        XCTAssertNotNil(document.intersectingProfileTargetCaptureFeedback)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.command?.sketchHoleTargets, [near, far])
        XCTAssertEqual(document.preview?.result.evaluationID, proof)
        XCTAssertEqual(document.part.package.manifest, before)

        await document.changeAndAssertPreview {
            $0.hole?.depth = "8.5 mm"
            $0.hole?.usesDrillPoint = true
        }
        let feature = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        let expected = [near.bodyId: BodyVersion(near.bodyId, feature), far.bodyId: BodyVersion(far.bodyId, feature),
                        above.bodyId: above, clearance.bodyId: clearance]
        XCTAssertEqual(document.part.active, expected)
        let reopened = try await saveAndReopenDocument(document, named: "Captured Drill Scope.maccad", geometry: service).document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active, expected)
        let record = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == feature })
        XCTAssertEqual(record.inputs, [.target(near), .target(far), .profile(layout.id)])
        guard case .hole(let hole) = record.parameters else { return XCTFail("Expected the saved Hole.") }
        XCTAssertEqual(hole.sketchCenters, centers.map(\.id))
        XCTAssertEqual(hole.sketchDirection, .reverse)
        XCTAssertEqual(hole.depth, .blind(8.5))
        reopened.editFeature(feature)
        XCTAssertEqual(reopened.command?.sketchHoleTargets, [near, far])
        await reopened.previewAndAssert()
    }

    func testPlaneDrillingRetainsOrderedStockAndNamedPointedBlindDepth() throws {
        let layout = CADID(), first = bodyVersion(), second = bodyVersion()
        let centers = [CADID(), CADID()]
        var draft = makeDraft(layout: layout, centers: centers)
        draft.sketchHoleTargets = [second, first]
        draft.hole?.sketchDirection = .reverse
        draft.hole?.usesDrillPoint = true
        let depth = try ParameterFormula("drill_depth", unit: .inch)
        let values: [String: ParameterValue] = ["drill_depth": .init(kind: .length, value: 12)]
        draft = draft.usingParameters(values, expressions: [.init(field: .blindDepth, formula: depth)])

        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(feature.inputs, [.target(second), .target(first), .profile(layout)])
        XCTAssertEqual(feature.holeTargets, [second, first])
        XCTAssertEqual(draft.holeTargetVersions, [second, first])
        XCTAssertTrue(feature.isSketchPlaneHole)
        XCTAssertFalse(draft.isScopedHole)
        XCTAssertTrue(hole.multipleTargets)
        XCTAssertEqual(hole.sketchDirection, .reverse)
        XCTAssertEqual(hole.sketchCenters, centers)
        XCTAssertEqual(hole.depth, .blind(12))
        XCTAssertEqual(try XCTUnwrap(hole.drillPointAngle), 118 / 180 * .pi, accuracy: 1e-12)
        XCTAssertEqual(feature.expressions, [.init(field: .blindDepth, formula: depth)])

        var reopened = ModelCommand(id: feature.id, kind: .hole, amount: "")
        reopened.hole = HoleCommandDraft(hole, support: .profile(layout), unit: .inch, layoutSketch: layout)
        reopened.loadHoleScope(feature)
        reopened = reopened.usingParameters(values, expressions: feature.expressions)
        XCTAssertEqual(try reopened.feature(unit: .inch), feature)
    }

    func testSingleStockUsesNoFaceAndLayoutReplacementDiscardsOnlyOldCenters() throws {
        let layout = CADID(), center = CADID(), stock = bodyVersion()
        var draft = makeDraft(layout: layout, centers: [center])
        draft.sketchHoleTargets = [stock]
        draft.hole?.depthKind = .throughAll
        let refreshed = SketchFrame(.yz).offsetAlongNormal(by: 18)
        draft.hole?.setSketchPlaneLayout(layout, frame: refreshed)
        XCTAssertEqual(draft.hole?.sketchCenters, [center])
        let feature = try draft.feature(unit: .mm)
        guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
        XCTAssertEqual(feature.inputs, [.target(stock), .profile(layout)])
        XCTAssertEqual(hole.frame, refreshed)
        XCTAssertEqual(hole.depth, .throughAll)
        XCTAssertFalse(hole.multipleTargets)

        let replacement = CADID()
        draft.hole?.setSketchPlaneLayout(replacement, frame: SketchFrame(.xz))
        XCTAssertEqual(draft.hole?.support, .profile(replacement))
        XCTAssertEqual(draft.hole?.layoutFrame, SketchFrame(.xz))
        XCTAssertEqual(draft.hole?.sketchCenters, [])
        let replacementCenter = CADID()
        draft.hole?.sketchCenters = [replacementCenter]
        XCTAssertEqual(try draft.feature(unit: .mm).inputs, [.target(stock), .profile(replacement)])
    }

    func testSketchPlaneEntrancesKeepNamedDimensionsThroughCaptureAndEditing() throws {
        let layout = CADID(), stock = bodyVersion(), center = CADID()
        let values: [String: ParameterValue] = [
            "seat_size": .init(kind: .length, value: 10),
            "seat_depth": .init(kind: .length, value: 4),
            "seat_angle": .init(kind: .angle, value: .pi / 2)
        ]
        var draft = makeDraft(layout: layout, centers: [center])
        draft.sketchHoleTargets = [stock]
        draft.hole?.sketchDirection = .reverse
        draft.hole?.diameter = "4 mm"
        draft.hole?.depthKind = .throughAll
        draft = draft.usingParameters(values)
        draft.hole?.entranceDiameter = "seat_size"
        draft.hole?.entranceDepth = "seat_depth"
        draft.hole?.entranceAngle = "seat_angle"
        for entrance in [HoleCommandDraft.Entrance.counterbore, .countersink] {
            draft.hole?.entrance = entrance
            let recipe = try draft.sketchHoleCaptureFeature(unit: .mm)
            let feature = try draft.feature(unit: .mm)
            XCTAssertEqual(recipe.inputs, [.profile(layout)])
            XCTAssertEqual(recipe.parameters, feature.parameters)
            XCTAssertEqual(feature.inputs, [.target(stock), .profile(layout)])
            guard case .hole(let hole) = feature.parameters else { return XCTFail("Expected a Hole.") }
            XCTAssertEqual(hole.depth, .throughAll)
            XCTAssertEqual(hole.sketchDirection, .reverse)
            XCTAssertEqual(try XCTUnwrap(hole.seatDepth), entrance == .counterbore ? 4 : 3, accuracy: 1e-12)
            XCTAssertEqual(feature.expressions.map(\.formula.text), ["seat_size", entrance == .counterbore ? "seat_depth" : "seat_angle"])
            let guide = try XCTUnwrap(draft.holePlacementGuide(unit: .mm, sketchCenters: [Point2(10, 4)]))
            XCTAssertEqual(guide.radii, [2, 5])
            var reopened = ModelCommand(id: feature.id, kind: .hole, amount: "")
            reopened.hole = HoleCommandDraft(hole, support: .profile(layout), unit: .inch, layoutSketch: layout)
            reopened.loadHoleScope(feature)
            reopened = reopened.usingParameters(values, expressions: feature.expressions)
            XCTAssertEqual(try reopened.feature(unit: .inch), feature)
        }
        draft.hole?.entrance = .standard
        XCTAssertTrue(try draft.feature(unit: .mm).expressions.isEmpty)
        XCTAssertEqual(draft.holePlacementGuide(unit: .mm, sketchCenters: [Point2(10, 4)])?.radii, [2])
    }

    func testInvalidStockAndFaceOnlyModesReportFields() throws {
        let stock = bodyVersion()
        var draft = makeDraft(layout: CADID(), centers: [CADID()])
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.target])
        }
        draft.sketchHoleTargets = [stock, BodyVersion(stock.bodyId, CADID())]
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.subshapeKey, stock.bodyId.description)
        }
        draft.sketchHoleTargets = [stock]
        draft.hole?.depthKind = .toFace
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.endFace])
        }
        draft.hole?.depthKind = .blind
        draft.hole?.entrance = .counterbore
        draft.hole?.entranceDiameter = "5 mm"
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceDiameter])
        }
        draft.hole?.entranceDiameter = "10 mm"
        draft.hole?.entranceDepth = "5 mm"
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.blindDepth])
        }
        draft.hole?.entrance = .countersink
        draft.hole?.entranceAngle = "180°"
        XCTAssertThrowsError(try draft.feature(unit: .mm)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceAngle])
        }
    }

    func testGuideUsesSignedSketchPlaneAxisAndFaceGuideAddsNoArrows() throws {
        let layout = CADID(), center = Point2(6, 9)
        var draft = makeDraft(layout: layout, centers: [CADID()])
        let frame = try XCTUnwrap(draft.hole?.layoutFrame)
        let forward = try XCTUnwrap(draft.holePlacementGuide(unit: .mm, sketchCenters: [center]))
        draft.hole?.sketchDirection = .reverse
        let reverse = try XCTUnwrap(draft.holePlacementGuide(unit: .mm, sketchCenters: [center]))
        XCTAssertEqual(forward.directionLines.count, 10)
        XCTAssertEqual(forward.directionLines[0], frame.world(center))
        XCTAssertGreaterThan(simd_dot(forward.directionLines[1] - forward.directionLines[0], frame.normal), 0)
        XCTAssertLessThan(simd_dot(reverse.directionLines[1] - reverse.directionLines[0], frame.normal), 0)

        let entry = bodyVersion()
        draft.hole = HoleCommandDraft(frame: frame, support: .face(entry, "face/entry"), unit: .mm)
        let faceGuide = try XCTUnwrap(draft.holePlacementGuide(unit: .mm))
        XCTAssertTrue(faceGuide.directionLines.isEmpty)
    }

    private func bodyVersion() -> BodyVersion { BodyVersion(CADID(), CADID()) }

    @MainActor private func capturePreviewImageIfRequested(_ document: SceneDocument, stocks: [BodyVersion]) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_SKETCH_HOLE_CAPTURE_SCREENSHOT"] else { return }
        let preview = try XCTUnwrap(document.preview?.result)
        let bodies = try stocks.map { stock in
            try XCTUnwrap(preview.active[stock.bodyId].flatMap { preview.assembledBody($0) })
        }
        let first = try XCTUnwrap(bodies.first).scene.properties
        let bounds = bodies.map(\.scene.properties)
        var camera = document.camera
        camera.angles = Camera.angles(facing: SIMD3(0.65, -1.3, 2.0))
        camera.fit(minimum: bounds.map(\.minimum).reduce(first.minimum, simd_min),
                   maximum: bounds.map(\.maximum).reduce(first.maximum, simd_max))
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh))
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 680, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor private func capture(_ document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertTrue(document.canCaptureIntersectingProfileTargets, file: file, line: line)
        let operation = try XCTUnwrap(document.captureIntersectingProfileTargets(), file: file, line: line)
        await operation.value
        XCTAssertFalse(document.isCapturingIntersectingProfileTargets, file: file, line: line)
    }

    @MainActor private func plate(_ name: String, at offset: SIMD3<Double>, width: Double, height: Double,
                                  in history: PartHistory, using geometry: GeometryService) async throws -> BodyVersion {
        let blank = try await geometry.box(width: width, depth: 20, height: height)
        let moved = try await geometry.transform(blank, by: .init(translation: offset))
        return try await addImportedBody(moved, name: name, to: history, geometry: geometry).0
    }

    @MainActor private func clearancePlate(at centers: [Point2], in history: PartHistory,
                                           using geometry: GeometryService) async throws -> BodyVersion {
        let blank = try await geometry.box(width: 32, depth: 20, height: 4)
        let belowBothTargets = try await geometry.transform(blank, by: .init(translation: SIMD3(0, 0, -21)))
        let profile = SketchDraft(entities: centers.map { SketchEntity(.circle(center: $0, radius: 3.5)) })
        let tools = try await geometry.extrude(profile, frame: SketchFrame(.xy).offsetAlongNormal(by: -22), distance: 6)
        let withOpenings = try await geometry.cut(belowBothTargets, with: tools.map(\.solid))
        return try await addImportedBody(withOpenings, name: "Clearance Plate", to: history, geometry: geometry).0
    }

    private func makeDraft(layout: CADID, centers: [CADID]) -> ModelCommand {
        var draft = ModelCommand(kind: .hole, amount: "")
        draft.hole = HoleCommandDraft(sketchLayout: layout, frame: SketchFrame(.yz), unit: .mm)
        draft.hole?.sketchCenters = centers
        return draft
    }
}
