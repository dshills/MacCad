import AppKit
import SwiftUI
import simd
import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class SketchRectangleResizeTests: XCTestCase {
    func testAngledRoundedRectangleDrivesOverallDimensionsAndCornerRadiusAcrossSeam() throws {
        for placement in SketchDraft.RectanglePlacement.allCases {
            var draft = SketchDraft()
            let ids = try draft.positionedRoundedRectangle(anchor: Point2(3, -2), placement: placement, width: 18,
                                                           height: 12, radius: 2, angle: 330 * .pi / 180)
            let bearing = try XCTUnwrap(ids.angle)
            let initial = try SketchSolver().solve(draft)
            XCTAssertEqual(initial.status, .fullyConstrained)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(initial.sketch.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(initial.sketch.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let entities = draft.entities.map(\.id), ledger = draft.constraints.map(\.id)
            let edits: [(Double, Double, Double, Double)] = [
                (20, 32, 16, 4), (180, 14, 40, 6.95), (90, 60, 22, 10),
                (270, 10, 10, 1), (330, 22, 12, 0.5), (20, 22, 12, 5.5)
            ]
            for (degrees, width, height, radius) in edits {
                let anchor = Point2(2 - height, width / 3), angle = degrees * .pi / 180
                let values: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(anchor), ids.width: .scalar(width), ids.height: .scalar(height),
                    ids.radius: .scalar(radius), bearing: .scalar(angle)
                ]
                for i in draft.constraints.indices {
                    if let value = values[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained, "\(placement), \(degrees)°")
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                draft = solved.sketch
                XCTAssertEqual(draft.angledRoundedRectangles(), [ids])
                XCTAssertTrue(draft.angledRectangles().isEmpty)
                XCTAssertEqual(draft.entities.map(\.id), entities)
                XCTAssertEqual(draft.constraints.map(\.id), ledger)
                let x = Point2(cos(angle), sin(angle)), y = Point2(-x.y, x.x)
                let start = placement == .center ? anchor - (width * x + height * y) / 2 : anchor
                let directions = [x, y, -x, -y]
                let corners = [start, start + width * x, start + width * x + height * y, start + height * y]
                let curves = Dictionary(uniqueKeysWithValues: draft.entities.map { ($0.id, $0.curve) })
                XCTAssertEqual(draft.entities.filter(\.contributesToProfile).map(\.id), Array(ids.edgeIDs.reversed()))
                for i in 0..<4 {
                    let next = (i + 1) % 4
                    guard case .line(let a, let b) = curves[ids.edgeIDs[2 * i]],
                          case .arc(let c, let r, _, let turn) = curves[ids.edgeIDs[2 * i + 1]] else {
                        return XCTFail("Expected four straight edges and four tangent arcs.")
                    }
                    XCTAssertLessThan(simd_distance(a, corners[i] + radius * directions[i]), 1e-7)
                    XCTAssertLessThan(simd_distance(b, corners[next] - radius * directions[i]), 1e-7)
                    XCTAssertLessThan(simd_distance(c, b + radius * directions[next]), 1e-7)
                    XCTAssertEqual(r, radius, accuracy: 1e-8)
                    XCTAssertEqual(turn, .pi / 2, accuracy: 1e-8)
                }
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                let area = width * height - (4 - .pi) * radius * radius
                XCTAssertEqual(try XCTUnwrap(regions.first).area, area, accuracy: 1e-6)
            }
        }
    }

    func testAngledRoundedRectangleMirrorKeepsClockwiseArcsAfterBearingAndRadiusEdit() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedRoundedRectangle(anchor: Point2(22, 0), placement: .lowerLeft, width: 14,
                                                       height: 8, radius: 2, angle: .pi / 6)
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        draft.entities.append(axis)
        let mirror = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var copy = mirror.draft
        let angle = try XCTUnwrap(ids.angle)
        for (source, value) in [(angle, Double.pi / 2), (ids.radius, 1.5)] {
            let id = try XCTUnwrap(mirror.constraintIDs[source])
            let i = try XCTUnwrap(copy.constraints.firstIndex { $0.id == id })
            copy.constraints[i].value = .scalar(value)
        }
        let solved = try SketchSolver().solve(copy)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.sketch.angledRoundedRectangles().count, 2)
        let arc = try XCTUnwrap(mirror.entityIDs[ids.edgeIDs[1]])
        guard case .arc(let center, let radius, _, let turn) = solved.sketch.entities.first(where: { $0.id == arc })?.curve else {
            return XCTFail("Missing mirrored corner.")
        }
        XCTAssertLessThan(simd_distance(center, Point2(-23.5, -12.5)), 1e-7)
        XCTAssertEqual(radius, 1.5, accuracy: 1e-8)
        XCTAssertEqual(turn, -.pi / 2, accuracy: 1e-8)
        XCTAssertEqual(solved.sketch.constraints.first { $0.id == ids.radius }?.value, .scalar(2))
        XCTAssertEqual(try SketchRegions.find(in: solved.sketch).count, 2)
    }

    func testAngledRoundedRectangleRejectsCollapsedEdgesAndIgnoresDetachedGuides() throws {
        var draft = SketchDraft()
        let ordinary = try draft.positionedRoundedRectangle(lowerLeft: Point2(-30, -30), width: 10, height: 7, radius: 2)
        XCTAssertNil(ordinary.angle)
        XCTAssertTrue(draft.angledRoundedRectangles().isEmpty)
        let before = draft
        let invalid: [(Double, Double)] = [(0, 1), (2 * .pi, 1), (.nan, 1), (1, .infinity), (1, 0.0009), (1, 4.9999)]
        for (angle, radius) in invalid {
            XCTAssertThrowsError(try draft.positionedRoundedRectangle(anchor: .zero, placement: .center, width: 10,
                                                                     height: 16, radius: radius, angle: angle))
            XCTAssertEqual(draft, before)
        }
        let ids = try draft.positionedRoundedRectangle(anchor: .zero, placement: .center, width: 10,
                                                       height: 16, radius: 4, angle: .pi / 2)
        XCTAssertEqual(draft.angledRoundedRectangles(), [ids])
        let bearing = try XCTUnwrap(ids.angle)
        for (id, value) in [(bearing, 0.0), (ids.radius, 5), (ids.width, 8.0005), (ids.height, 7)] {
            var edit = draft
            let i = try XCTUnwrap(edit.constraints.firstIndex { $0.id == id })
            edit.constraints[i].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edit))
        }
        let link = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .pointOnCurve })
        draft.constraints.remove(at: link)
        XCTAssertTrue(draft.angledRoundedRectangles().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    func testAngledRectangleEditsKeepLocalSidesAnchorAndIDsAcrossQuadrants() throws {
        for placement in SketchDraft.RectanglePlacement.allCases {
            var draft = SketchDraft()
            let ids = try draft.positionedRectangle(anchor: Point2(5, 6), placement: placement,
                                                    width: 12, height: 4, angle: .pi / 7)
            let bearing = try XCTUnwrap(ids.angle)
            let original = try SketchSolver().solve(draft)
            XCTAssertEqual(original.status, .fullyConstrained)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(original.sketch.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(original.sketch.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let ledger = draft.constraints.map(\.id)
            let edits: [(Double, Double, Double)] = [
                (270, 6, 28), (90, 17, 3), (180, 15, 15), (359.75, 2, 40), (0.25, 41, 1), (132, 31, 28)
            ]
            for (degrees, width, height) in edits {
                let angle = degrees * .pi / 180
                let anchor = Point2(width - 20, 8 - height)
                let changes: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(anchor), ids.width: .scalar(width), ids.height: .scalar(height), bearing: .scalar(angle)
                ]
                for i in draft.constraints.indices {
                    if let value = changes[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                draft = solved.sketch
                XCTAssertEqual(draft.angledRectangles(), [ids])
                XCTAssertEqual(draft.constraints.map(\.id), ledger)
                let along = width * Point2(cos(angle), sin(angle)), across = height * Point2(-sin(angle), cos(angle))
                let first = placement == .center ? anchor - (along + across) / 2 : anchor
                let expected = [first, first + along, first + along + across, first + across]
                for i in ids.edgeIDs.indices {
                    let edge = ids.edgeIDs[i]
                    let a = try XCTUnwrap(draft.point(SketchRef(edge, .start)))
                    let b = try XCTUnwrap(draft.point(SketchRef(edge, .end)))
                    XCTAssertLessThan(simd_distance(a, expected[i]), 1e-7)
                    XCTAssertLessThan(simd_distance(b, expected[(i + 1) % 4]), 1e-7)
                }
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                XCTAssertEqual(try XCTUnwrap(regions.first).area, width * height, accuracy: 1e-6)
                XCTAssertThrowsError(try SketchRectangleResize.find(in: draft, selection: []))
            }
        }
    }

    func testAngledRectangleMirroredGuidePreservesHandednessAfterIndependentEdit() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedRectangle(anchor: Point2(20, 0), placement: .lowerLeft,
                                                width: 10, height: 6, angle: .pi / 6)
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        draft.entities.append(axis)
        let mirror = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = mirror.draft
        let source = try XCTUnwrap(ids.angle), copy = try XCTUnwrap(mirror.constraintIDs[source])
        let i = try XCTUnwrap(edited.constraints.firstIndex { $0.id == copy })
        edited.constraints[i].value = .scalar(.pi / 2)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.sketch.angledRectangles().count, 2)
        let end = try XCTUnwrap(mirror.entityIDs[ids.edgeIDs[1]])
        let corner = try XCTUnwrap(solved.sketch.point(SketchRef(end, .end)))
        XCTAssertLessThan(simd_distance(corner, Point2(-26, -10)), 1e-7)
        XCTAssertEqual(solved.sketch.constraints.first { $0.id == source }?.value, .scalar(.pi / 6))
        XCTAssertEqual(try SketchRegions.find(in: solved.sketch).count, 2)
    }

    func testAngledRectangleInvalidValuesAndIncompleteGuidesDoNotRelabelOrdinaryBoxes() throws {
        var draft = SketchDraft()
        for angle in [0.0, -.pi, 2 * .pi, .nan, .infinity] {
            XCTAssertThrowsError(try draft.positionedRectangle(anchor: .zero, placement: .center,
                                                              width: 12, height: 6, angle: angle))
        }
        XCTAssertThrowsError(try draft.positionedRectangle(anchor: Point2(0, 99_999), placement: .lowerLeft,
                                                          width: 12, height: 6, angle: .pi / 2))
        XCTAssertEqual(draft, SketchDraft())
        let plain = try draft.positionedRectangle(anchor: .zero, placement: .center, width: 10, height: 8)
        XCTAssertNil(plain.angle)
        XCTAssertTrue(draft.angledRectangles().isEmpty)
        let rectangle = try SketchRectangleResize.find(in: draft, selection: [])
        let resized = try rectangle.resized(draft, to: Point2(18, 12), parameterBound: [], unavailable: [])
        XCTAssertEqual(try SketchSolver().solve(resized).status, .fullyConstrained)
        let ids = try draft.positionedRectangle(anchor: Point2(24, 4), placement: .lowerLeft,
                                                width: 5, height: 16, angle: .pi / 3)
        XCTAssertEqual(draft.angledRectangles(), [ids])
        let before = draft
        XCTAssertThrowsError(try draft.positionedRectangle(anchor: Point2(24, 4), placement: .lowerLeft,
                                                          width: 5, height: 16, angle: .pi / 3))
        XCTAssertEqual(draft, before)
        let bearing = try XCTUnwrap(ids.angle)
        for (id, value) in [(bearing, 0.0), (bearing, 2 * .pi), (ids.width, 0.0009), (ids.height, 220_000)] {
            var edited = draft
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
        draft.constraints.removeAll { $0.kind == .equalLength }
        XCTAssertTrue(draft.angledRectangles().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    @MainActor func testNativeRectangleResizePreviewsAndReopensTheExtrusion() async throws {
        let fixture = try await plate()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let original = try XCTUnwrap(document.sketch?.draft)
        let manifest = document.part.package.manifest
        let stock = try document.firstBody()
        XCTAssertEqual(stock.scene.properties.volume, 3_072, accuracy: 1e-7)
        XCTAssertFalse(document.canUndo)
        document.sketchTools.replaceSelection([.init(fixture.dimensions.edgeIDs[2], .start)])

        XCTAssertTrue(document.canBeginSketchRectangleResize)
        document.beginSketchRectangleResize()
        document.updateSketchRectangleResize(width: "6 cm", height: "40 mm")
        XCTAssertFalse(document.canApplySketchRectangleResize)
        let canceled = try await resizePreview(in: document)
        XCTAssertEqual(canceled.rebuiltBodyCount, 1)
        checkResized(try XCTUnwrap(canceled.rebuiltBodies?.first), sameAs: stock)
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertFalse(document.canUndo)

        let camera = document.camera
        document.toggleSketchSolidPreview()
        XCTAssertTrue(document.sketchSolidPreviewIsCurrent)
        checkResized(try XCTUnwrap(document.visibleGeometry.first), sameAs: stock)
        document.updateSketchRectangleResize(width: "0 mm")
        XCTAssertFalse(document.canApplySketchRectangleResize)
        _ = try await waitForObservation("the invalid width is diagnosed", timeout: .seconds(5)) { document.error }
        XCTAssertFalse(document.sketchSolidPreviewIsCurrent)
        XCTAssertEqual(document.sketchGeometryPreview?.session.draft, canceled.session.draft)
        checkResized(try XCTUnwrap(document.visibleGeometry.first), sameAs: stock)
        document.cancelSketchRectangleResize()
        XCTAssertFalse(document.isShowingSketchSolidPreview)
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertFalse(document.canUndo)

        document.commandSearch = true
        let shortcut = CommandSearch.Command.search("make this rectangle 60 x 40 mm", in: document).defaultCommand
        XCTAssertEqual(shortcut, .sketchLocalRequest(.resize(width: "60 mm", height: "40 mm")))
        try XCTUnwrap(shortcut).run(in: document)
        XCTAssertFalse(document.commandSearch)
        let preview = try await resizePreview(in: document)
        let proposed = preview.session.draft
        XCTAssertEqual(proposed.entities.map(\.id), original.entities.map(\.id))
        XCTAssertEqual(proposed.constraints.map(\.id), original.constraints.map(\.id))
        XCTAssertEqual(proposed.constraints.first { $0.id == fixture.dimensions.width }?.value, .scalar(60))
        XCTAssertEqual(proposed.constraints.first { $0.id == fixture.dimensions.height }?.value, .scalar(40))
        XCTAssertEqual(proposed.constraints.first { $0.id == fixture.dimensions.anchor }, original.constraints.first { $0.id == fixture.dimensions.anchor })
        try await captureIfRequested(document)
        document.applySketchRectangleResize()
        XCTAssertEqual(document.sketch?.draft, proposed)
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, proposed)

        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, manifest.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), manifest.features.map(\.id))
        XCTAssertEqual(document.part.states[fixture.extrusion.id], .valid)
        checkResized(try document.firstBody(), sameAs: stock)

        let reopened = try await saveAndReopenDocument(document, named: "Resized Plate.maccad").document
        defer { reopened.cancelOperations() }
        checkResized(try reopened.firstBody(), sameAs: stock)
        let replayed = try XCTUnwrap(reopened.part.sketches[fixture.sketch.id]?.solution.sketch)
        XCTAssertEqual(replayed.entities.map(\.id), proposed.entities.map(\.id))
        XCTAssertEqual(replayed.constraints, proposed.constraints)

        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [stock.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let output = try temporaryFolder().appendingPathComponent("Resized Plate.stl")
        let export = try XCTUnwrap(reopened.exportSelection(job, to: output), reopened.error ?? "")
        await export.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: output)
        XCTAssertEqual(mesh.signedVolume, 19_200, accuracy: 1e-7)
        assertDistance(mesh.bounds.minimum, SIMD3<Double>(3, 5, 0))
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(63, 45, 8))
    }

    @MainActor func testCommandSearchPreviewsLocalLineRelations() async throws {
        XCTAssertEqual(SketchLocalRequest("resize selected rectangle 2,5 × 4 in.", locale: Locale(identifier: "fr_FR")),
                       .resize(width: "2,5 in", height: "4 in"))
        XCTAssertNil(SketchLocalRequest("redesign the rectangle and add holes"))
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let line = SketchEntity(.line(Point2(2, 4), Point2(12, 5)))
        document.showSketch(draft: SketchDraft(entities: [line]))
        document.commandSearch = true
        let query = "make selected lines horizontal"
        XCTAssertNil(CommandSearch.Command.search(query, in: document).defaultCommand)
        document.sketchTools.replaceSelection([line.wholeReference])
        let result = CommandSearch.Command.search(query, in: document)
        XCTAssertEqual(result.defaultCommand, .sketchLocalRequest(.align(.horizontal)))
        try XCTUnwrap(result.defaultCommand).run(in: document)
        let preview = try await waitForObservation("the local relation previews", timeout: .seconds(5)) {
            document.canApplySketchRelation ? document.sketchGeometryPreview : nil
        }
        guard case .line(let start, let end) = preview.session.draft.entities.first?.curve else { return XCTFail("Missing preview line") }
        XCTAssertEqual(start.y, end.y, accuracy: SketchSolver.linearTolerance)
        XCTAssertEqual(document.sketch?.draft.entities, [line])
        document.cancelSketchRelation()
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testRectangleResizePreservesParameterBoundWidth() async throws {
        let fixture = try await plate(linkWidth: true)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let original = try XCTUnwrap(document.sketch)
        let manifest = document.part.package.manifest
        document.sketchTools.replaceSelection([.init(fixture.dimensions.edgeIDs[0], .entity)])
        XCTAssertTrue(document.canBeginSketchRectangleResize)
        document.beginSketchRectangleResize()
        document.updateSketchRectangleResize(width: "60 mm", height: "40 mm")
        document.previewSketchRectangleResize()
        let diagnostic = try await waitForObservation("the resize reports the protected dimension", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertTrue(diagnostic.localizedCaseInsensitiveContains("parameter"), diagnostic)
        XCTAssertFalse(document.canApplySketchRectangleResize)
        XCTAssertNil(document.sketchGeometryPreview)
        document.applySketchRectangleResize()
        document.cancelSketchRectangleResize()
        XCTAssertEqual(document.sketch?.draft, original.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, original.dimensionFormulas)
        XCTAssertEqual(document.sketch?.dimensionFormulas[.scalar(fixture.dimensions.width)]?.text, "plate_width")
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 3_072, accuracy: 1e-7)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testRectangleResizeRejectsLatePreviewFromChangedSelection() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let fixture = try await plate(geometry: gate.geometry)
        let document = try await openDocument(copyOf: fixture.history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        document.editFeature(fixture.sketch.id)
        let original = try XCTUnwrap(document.sketch?.draft)
        let first = SketchRef(fixture.dimensions.edgeIDs[0], .entity)
        let other = SketchRef(fixture.dimensions.edgeIDs[1], .entity)
        document.sketchTools.replaceSelection([first])
        document.beginSketchRectangleResize()
        gate.arm()
        document.updateSketchRectangleResize(width: "60 mm", height: "40 mm")
        _ = try await waitForObservation("resize reaches the native extrusion proof", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        document.sketchTools.replaceSelection([other])
        document.sketchTools.replaceSelection([first])
        XCTAssertFalse(document.canApplySketchRectangleResize)
        gate.signal()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchRectangleResize)
        XCTAssertNil(document.sketchGeometryPreview)
        document.applySketchRectangleResize()
        document.cancelSketchRectangleResize()
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertFalse(document.canUndo)
    }

    private struct PlateFixture {
        let history: PartHistory
        let sketch: Feature
        let extrusion: Feature
        let dimensions: SketchDraft.RectangleDimensions
    }

    @MainActor private func plate(linkWidth: Bool = false, geometry: GeometryService? = nil) async throws -> PlateFixture {
        let history = makeHistory(geometry: geometry)
        var draft = SketchDraft()
        let dimensions = try draft.positionedRectangle(anchor: Point2(3, 5), placement: .lowerLeft, width: 24, height: 16)
        var expressions: [FeatureExpression] = []
        if linkWidth {
            let name = "plate_width"
            try await setParameters([.init(name: name, kind: .length, formula: try .init("24 mm", unit: .mm))], in: history)
            expressions = [.init(field: .sketchDimension(.scalar(dimensions.width)), formula: try .init(name, unit: .mm))]
        }
        let sketch = try await add(Feature.sketch(draft, name: "Plate Outline", expressions: expressions), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 8, name: "Plate"), to: history)
        return .init(history: history, sketch: sketch, extrusion: extrusion, dimensions: dimensions)
    }

    @MainActor private func resizePreview(in document: SceneDocument) async throws -> SketchGeometryPreview {
        try await waitForObservation("the rectangle resize preview is ready for Apply", timeout: .seconds(5)) {
            document.canApplySketchRectangleResize ? document.sketchGeometryPreview : nil
        }
    }

    private func checkResized(_ body: EvaluatedBody, sameAs original: EvaluatedBody,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(body.version, original.version, file: file, line: line)
        XCTAssertEqual(body.scene.properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(body.scene.properties.volume, 19_200, accuracy: 1e-7, file: file, line: line)
        assertBounds(body.scene.properties, min: SIMD3(3, 5, 0), max: SIMD3(63, 45, 8), accuracy: 1e-8, file: file, line: line)
    }

    @MainActor private func captureIfRequested(_ document: SceneDocument) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_SKETCH_RESIZE_SCREENSHOT"] else { return }
        let window = MacCadWindow(contentRect: NSRect(x: 80, y: 100, width: 1_100, height: 690),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.sceneDocument = document
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in },
            openShopDrawing: {}, openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {},
            chooseImageExport: { _ in }, completeSaveOrExport: { _, _ in }, openReusablePart: {},
            openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false }, chooseConfigurationSTLArchive: { _ in },
            chooseConfigurationFabricationPackage: { _ in }))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        document.fit()
        try await Task.sleep(for: .milliseconds(160))
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
